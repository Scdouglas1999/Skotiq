import 'dart:io';

import '../../database/daos/darkroom_jobs_dao.dart';
import '../../database/daos/integrated_masters_dao.dart';
import '../../database/daos/narrator_events_dao.dart';
import '../../database/daos/sequence_runs_dao.dart';
import '../../database/daos/sessions_dao.dart';
import '../../database/database.dart';
import '../../database/session_orphan_sweep.dart';
import '../../models/darkroom/darkroom_job.dart';
import '../../models/imaging/session_status.dart';
import '../../utils/logging_service.dart';
import 'interrupted_darkroom_job.dart';
import 'interrupted_pass_report.dart';

const String _source = 'CrashRecovery';

/// Puts right what a previous process left unfinished when it died: sequence
/// runs and imaging sessions still marked live, Darkroom jobs still marked
/// running, a post-session pass interrupted part-way, and session statistics
/// that were only ever held in memory.
///
/// Every record it closes is identified by "marked live at start-up": runs,
/// sessions and Darkroom jobs are live only while an executor of the process
/// that wrote them holds them, and that state lives in memory. So [run] is
/// called once per process, after the database opens and before anything in
/// the process starts or reads a run, a session or a Darkroom job; a second
/// call would close the process's own work.
class CrashRecoveryService {
  CrashRecoveryService({
    required SequenceRunsDao runs,
    required SessionsDao sessions,
    required DarkroomJobsDao darkroomJobs,
    required NarratorEventsDao narratorEvents,
    required IntegratedMastersDao masters,
    required Future<Directory?> Function() databaseDirectory,
  }) : _runs = runs,
       _sessions = sessions,
       _jobs = darkroomJobs,
       _report = InterruptedPassReport(
         sessions: sessions,
         darkroomJobs: darkroomJobs,
         narratorEvents: narratorEvents,
         masters: masters,
         databaseDirectory: databaseDirectory,
       );

  /// The service over [db]'s own DAOs.
  factory CrashRecoveryService.of(SkotiqDatabase db) => CrashRecoveryService(
    runs: db.sequenceRunsDao,
    sessions: db.sessionsDao,
    darkroomJobs: db.darkroomJobsDao,
    narratorEvents: db.narratorEventsDao,
    masters: db.integratedMastersDao,
    databaseDirectory: db.databaseDirectory,
  );

  final SequenceRunsDao _runs;
  final SessionsDao _sessions;
  final DarkroomJobsDao _jobs;
  final InterruptedPassReport _report;

  /// Run the recovery. A failure of the run, session or Darkroom-job sweeps
  /// propagates; the post-session report never throws.
  Future<void> run() async {
    final interrupted = await _runs.markLiveRunsInterrupted();
    if (interrupted > 0) {
      Log.info(
        "Marked $interrupted sequence run${interrupted == 1 ? '' : 's'} left "
        "live by a previous process as 'interrupted'.",
        source: _source,
      );
    }

    // Before the statistics rebuild, so a night closed here gets its counters
    // rebuilt in the same start-up.
    await _closeOrphanedSessions();

    final interruptedJobs = await _recoverInterruptedDarkroomJobs();

    // The report is a post-mortem keyed to session and job ids from a marker a
    // dead process left, which the database may no longer hold. Its failure
    // must not stop the start-up, and the marker that caused it is discarded so
    // it cannot fail the same way at every launch.
    try {
      final reportedSession = await _report.reportInterruptedIntegration(
        interruptedJobs,
      );
      await _report.supersedeRetryPromiseForCappedJobs(
        interruptedJobs,
        reportedSessionId: reportedSession,
      );
    } catch (error, stackTrace) {
      Log.warning(
        'Reporting an interrupted post-session pass failed; start-up goes on. '
        'Discarding the marker that drove it so the failure cannot repeat at '
        'every launch.',
        source: _source,
        error: error,
        stackTrace: stackTrace,
      );
      await _report.discardIntegrationMarkerAfterFailedReport();
    }

    final stats = await _sessions.rebuildStatisticsFromFrames();
    if (stats.corrected > 0) {
      Log.info(
        'Took the rejected frames of ${stats.corrected} imaging '
        "session${stats.corrected == 1 ? '' : 's'} back out of the integration "
        'an earlier start had counted them into.',
        source: _source,
      );
    }
    if (stats.rebuilt > 0) {
      Log.info(
        'Rebuilt statistics for ${stats.rebuilt} imaging '
        "session${stats.rebuilt == 1 ? '' : 's'} from the frames actually on "
        'record.',
        source: _source,
      );
    }
  }

  /// Close imaging sessions a previous process left `active`. One standing
  /// `active` row makes `SessionsDao.startSession` refuse every later night.
  Future<void> _closeOrphanedSessions() async {
    final closed = await _sessions.closeOrphanedSessions(
      cause: kInterruptedBySessionShutdownCause,
    );
    if (closed.isEmpty) return;
    Log.info(
      "Imaging session${closed.length == 1 ? '' : 's'} left open by a previous "
      "process, now recorded as '${SessionStatus.interrupted.token}': "
      '${closed.map((id) => '#$id').join(', ')}.',
      source: _source,
    );
  }

  /// Re-queue the Darkroom passes a previous process left `running`, or fail
  /// the ones that already used [kDarkroomJobMaxAttempts] starts so a job that
  /// kills the process cannot re-queue itself forever. Deliveries are ended
  /// instead (see [_endInterruptedDeliveries]). Builds and night-end runs are
  /// their owners' to restore: a build left running comes back stopped, and a
  /// night-end run carries on.
  ///
  /// A re-queued row keeps its progress (the report states how far the dead
  /// attempt got) and its attempts (they count starts; the restart adds one).
  /// A failed row's note is replaced too: the step the dead attempt was on, or
  /// an earlier re-queue line, would read on a failed row as work still going.
  ///
  /// Returns the passes as found before either write: they tell the
  /// post-session report which stage of the night the process died in.
  Future<List<InterruptedDarkroomJob>> _recoverInterruptedDarkroomJobs() async {
    final residue = await _jobs.listByState(DarkroomJobState.running);
    await _endInterruptedDeliveries(residue);
    final interrupted = [
      for (final job in residue)
        if (job.id != null && job.kind.isPass) InterruptedDarkroomJob.of(job),
    ];
    var failed = 0;
    var requeued = 0;
    for (final job in interrupted) {
      if (job.willRetry) {
        await _jobs.requeueAfterProcessExit(
          job.jobId,
          note:
              'Re-queued: the previous process exited while this job was '
              'running.',
        );
        requeued++;
      } else {
        await _jobs.markFailed(
          job.jobId,
          'Interrupted by a process exit on attempt ${job.attempts}; the limit '
          'is $kDarkroomJobMaxAttempts starts, so it is not retried.',
          note: 'Stopped at the retry limit; this job is not re-queued.',
        );
        failed++;
      }
    }
    if (failed > 0 || requeued > 0) {
      Log.info(
        'Darkroom jobs left running by a previous process: re-queued '
        '$requeued, failed $failed at the attempt limit.',
        source: _source,
      );
    }
    return interrupted;
  }

  /// End the guided-build deliveries a previous process left unfinished. A
  /// delivery row is live only while its delivery call runs, so none is run
  /// again from its row: the delivery retry re-attempts every file whose
  /// attempt was recorded, and a night-end run that still owes the delivery
  /// sends only the files no earlier delivery of the build started.
  Future<void> _endInterruptedDeliveries(List<DarkroomJob> running) async {
    var ended = 0;
    for (final job in running) {
      final id = job.id;
      if (id == null || job.kind != DarkroomJobKind.delivery) continue;
      await _jobs.markFailed(
        id,
        'Interrupted when the previous process exited during the delivery. '
        'It is not run again from this row: the delivery retry re-attempts '
        'every file it had started.',
      );
      ended++;
    }
    for (final job in await _jobs.listByState(DarkroomJobState.queued)) {
      final id = job.id;
      if (id == null || job.kind != DarkroomJobKind.delivery) continue;
      await _jobs.markCancelled(
        id,
        reason:
            'The previous process exited before this delivery started; it is '
            'not run from this row.',
      );
      ended++;
    }
    if (ended > 0) {
      Log.info(
        'Ended $ended guided-build deliver${ended == 1 ? 'y' : 'ies'} left '
        'unfinished by a previous process.',
        source: _source,
      );
    }
  }
}

/// Run [CrashRecoveryService] over [db]'s DAOs.
Future<void> recoverFromPreviousProcessExit(SkotiqDatabase db) =>
    CrashRecoveryService.of(db).run();
