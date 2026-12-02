import 'dart:io';

import 'package:drift/drift.dart' show Value;

import '../../database/daos/darkroom_jobs_dao.dart';
import '../../database/daos/integrated_masters_dao.dart';
import '../../database/daos/narrator_events_dao.dart';
import '../../database/daos/sessions_dao.dart';
import '../../database/database.dart' show NarratorEventsCompanion;
import '../../database/integration_stage_marker.dart';
import '../../models/darkroom/darkroom_job.dart';
import '../../utils/logging_service.dart';
import 'interrupted_darkroom_job.dart';

const String _source = 'CrashRecovery';

/// The start-up post-mortem for a post-session pass a previous process died
/// inside: a line on the session's notes and a `warning` Night Narrator event,
/// read by Session Review and the morning feed.
class InterruptedPassReport {
  InterruptedPassReport({
    required SessionsDao sessions,
    required DarkroomJobsDao darkroomJobs,
    required NarratorEventsDao narratorEvents,
    required IntegratedMastersDao masters,
    required Future<Directory?> Function() databaseDirectory,
  }) : _sessions = sessions,
       _jobs = darkroomJobs,
       _narrator = narratorEvents,
       _masters = masters,
       _databaseDirectory = databaseDirectory;

  final SessionsDao _sessions;
  final DarkroomJobsDao _jobs;
  final NarratorEventsDao _narrator;
  final IntegratedMastersDao _masters;
  final Future<Directory?> Function() _databaseDirectory;

  /// Consume the integration marker after the report it feeds failed, naming
  /// what it said in the log first. Discarding the marker costs one night's
  /// warning; keeping it repeats the failure at every launch.
  Future<void> discardIntegrationMarkerAfterFailedReport() async {
    try {
      final directory = await _databaseDirectory();
      if (directory == null) return;
      final interrupted = await readIntegrationMarker(directory);
      if (interrupted != null) {
        Log.warning(
          'The discarded marker recorded: session ${interrupted.sessionId}, '
          'stage ${interrupted.stage.name}, started '
          '${interrupted.startedAtUtc.toIso8601String()} UTC, intended masters '
          '${_paths(interrupted.intendedMasterPaths)}.',
          source: _source,
        );
      }
      await clearIntegrationMarker(directory);
    } catch (error) {
      Log.warning(
        'The interrupted-pass marker could not be discarded either ($error). '
        'It will be read again at the next start; delete '
        '$kIntegrationMarkerName beside the database by hand if start-up keeps '
        'failing.',
        source: _source,
      );
    }
  }

  /// Report a post-session pass that a previous process died in the middle of,
  /// then clear its marker. Returns the session it reported on, or null when
  /// there was nothing to report.
  ///
  /// The integrate leaves no `darkroom_jobs` row (the Darkroom job is enqueued
  /// only after the masters exist), so the marker written by
  /// `markIntegrationStarted` is the whole record that the night was
  /// interrupted.
  ///
  /// Each intended master is measured against its own header before it is
  /// described: a FITS truncated by a kill is present, non-empty and looks
  /// finished, while the masters written before the kill are whole.
  ///
  /// Re-running the integration is never automatic: the subs are still on
  /// disk and graded, and a pass that re-launches itself at every start is how
  /// a crash-on-integrate takes the app down repeatedly. A Darkroom pass that
  /// was owed (the integrate finished, the pass was never queued) is enqueued
  /// as a `queued` dawn job, which the dawn autopilot's drain runs.
  ///
  /// Which stage the kill landed in has two sources. [interruptedJobs] (the
  /// rows the recovery found `running`) answers "was a Darkroom pass in
  /// flight?". [InterruptedIntegration.stage] answers "had the masters
  /// finished?", which no row can: the marker's window covers the integrate
  /// and the pass that follows, and the masters are finalized before the job
  /// row is inserted.
  ///
  /// The owed pass is enqueued before the report and the marker is deleted
  /// last, so a process that dies in between finds the marker again, sees the
  /// job it already inserted, and does not insert a second one.
  Future<int?> reportInterruptedIntegration(
    List<InterruptedDarkroomJob> interruptedJobs,
  ) async {
    final directory = await _databaseDirectory();
    if (directory == null) return null;
    final interrupted = await readIntegrationMarker(directory);
    if (interrupted == null) return null;

    // The session can be gone (deleted, a quarantined file replaced by a fresh
    // one, a restore); a narrator event against it would fail its foreign key.
    if (await _sessions.getSessionById(interrupted.sessionId) == null) {
      Log.warning(
        'A post-session pass was interrupted for session '
        '${interrupted.sessionId} (started '
        '${interrupted.startedAtUtc.toIso8601String()} UTC), but that session '
        'is no longer in the database, so there is no night to report it on. '
        'Discarding the marker. Master files it intended to write: '
        '${_paths(interrupted.intendedMasterPaths)}.',
        source: _source,
      );
      await clearIntegrationMarker(directory);
      return null;
    }

    InterruptedDarkroomJob? darkroomPass;
    for (final job in interruptedJobs) {
      if (job.isPassFor(interrupted.sessionId, interrupted.startedAtUtc)) {
        darkroomPass = job;
        break;
      }
    }

    // A row the machine died inside is a pass that had started, whatever the
    // marker last managed to write.
    final integrateFinished =
        darkroomPass == null &&
        interrupted.stage != PostSessionPassStage.integrating;

    final present = await interrupted.presentMasterFiles();
    final incomplete = present.where((file) => !file.complete).toList();
    final whole = present.where((file) => file.complete).toList();
    // Before the integrate finished, an absent path is one the pass had not
    // reached; after, it is a file that went missing since.
    final absent = integrateFinished
        ? [
            for (final path in interrupted.intendedMasterPaths)
              if (!present.any((file) => file.path == path)) path,
          ]
        : const <String>[];
    final sentences = <String>[];
    if (present.isEmpty && darkroomPass == null && !integrateFinished) {
      // Only the integrate can leave a master half-written.
      sentences.add(
        'No master file had been written yet, so nothing on disk is '
        'half-finished.',
      );
    }
    if (incomplete.isNotEmpty) {
      sentences.add(
        'These master files are incomplete. Delete them before re-running: '
        '${incomplete.map((f) => '${f.path} (${f.detail})').join('; ')}.',
      );
    }
    if (absent.isNotEmpty) {
      sentences.add(
        'These master files finished and are no longer on disk, so whatever '
        'the library still says about them, they are gone: '
        '${absent.join('; ')}.',
      );
    }
    for (final file in whole) {
      final registered = await _masters.hasMasterAtPath(file.path);
      sentences.add(
        registered
            ? '${file.path} is a complete FITS (${file.detail}) and the master '
                  'library already holds a row for it, so that one arrived '
                  'intact.'
            : '${file.path} is a complete FITS (${file.detail}) but no master '
                  'row records it, so it is finished on disk and missing from '
                  'the library. Re-running the integration writes it again; '
                  'nothing here says it is damaged.',
      );
    }
    final orphanText = sentences.join(' ');
    final startedAt = interrupted.startedAtUtc.toIso8601String();

    // The pass that was owed and the pass that had already been queued share
    // one marker stage; the row says which of the two happened.
    final queuedJobId = integrateFinished
        ? (await _jobs.newestForSessionSince(
            interrupted.sessionId,
            interrupted.startedAtUtc,
          ))?.id
        : null;
    final passIsOwed =
        integrateFinished &&
        interrupted.stage == PostSessionPassStage.darkroomPassOwed &&
        queuedJobId == null;

    // Nothing is outstanding and nothing on disk moved: consume the marker
    // without a warning.
    if (integrateFinished &&
        !passIsOwed &&
        incomplete.isEmpty &&
        absent.isEmpty) {
      Log.info(
        'Session ${interrupted.sessionId}: the post-session integration had '
        'finished when the previous process exited '
        '${queuedJobId == null ? 'and no Darkroom pass was owed' : '(Darkroom '
                  'job #$queuedJobId carries the pass)'}; nothing is outstanding.',
        source: _source,
      );
      await clearIntegrationMarker(directory);
      return null;
    }

    final owedJobId = passIsOwed
        ? await _enqueueOwedDarkroomPass(interrupted.sessionId)
        : null;

    final mosaicName = interrupted.mosaicProject;
    final mosaic = mosaicName == null
        ? null
        : mosaicName.isEmpty
        ? 'a mosaic project'
        : 'the mosaic project "$mosaicName"';
    final String headline;
    if (darkroomPass != null) {
      headline = 'The Darkroom pass was interrupted before it finished.';
    } else if (integrateFinished) {
      headline = passIsOwed
          ? 'The Darkroom pass for this night never started.'
          : 'The post-session integration finished, but its master files no '
                'longer match the library.';
    } else if (mosaic != null) {
      headline =
          'The mosaic panel integration was interrupted before it finished.';
    } else {
      headline =
          'The post-session integration was interrupted before it '
          'finished.';
    }

    final body = <String>[
      if (darkroomPass != null)
        'Skotiq closed while Darkroom job #${darkroomPass.jobId} was '
            'drafting this session, '
            '${(darkroomPass.progress * 100).round()}% of the way through (the '
            'pass started at $startedAt UTC). The integration itself had '
            'already finished. The Darkroom job is queued only once the '
            'masters exist.'
      else if (integrateFinished)
        'The integration finished: every master it set out to write was on '
            'disk and in the library when Skotiq closed (the pass started '
            'at $startedAt UTC).'
      else if (mosaic != null)
        'Skotiq closed while integrating '
            '${interrupted.targetName ?? 'a panel'} of $mosaic (started '
            '$startedAt UTC).'
      else
        'Skotiq closed while integrating this session (started '
            '$startedAt UTC).',
      if (passIsOwed)
        'What had not happened yet is the Darkroom pass: the drafts, the '
            'night report, the delivery and the morning message. It had not '
            'been queued when the process exited.',
      if (orphanText.isNotEmpty) orphanText,
      if (darkroomPass != null && darkroomPass.willRetry)
        'The job is re-queued, so the drafts, the night report and the '
            'delivery it owes are still owed; re-running the integration is '
            'not what this night needs.'
      else if (darkroomPass != null)
        'That was start ${darkroomPass.attempts} of at most '
            '$kDarkroomJobMaxAttempts, so the job is marked failed rather than '
            're-queued: the drafts, the night report and the delivery are not '
            'coming from this pass; build the target\'s masters in the '
            'Darkroom instead. The masters are untouched.'
      else if (passIsOwed && owedJobId != null)
        'It is queued now as Darkroom job #$owedJobId and runs at this '
            'startup. Do not run the integration again. It is the one part of '
            'this night that did finish.'
      else if (passIsOwed)
        'It could not be queued here either, so the drafts, the night report '
            'and the delivery are not coming from this pass; build the '
            'target\'s masters in the Darkroom instead. Do not run the '
            'integration again. It is the one part of this night that did '
            'finish.'
      else if (integrateFinished)
        'The subs are all still on disk and still graded, so re-run the '
            'integration only for the masters named above; the rest of the '
            'library is untouched.'
      else if (mosaic != null)
        'The subs are all still on disk and still graded, so integrate the '
            "mosaic's panels again when you are ready."
      else
        'The subs are all still on disk and still graded, so run the '
            'integration again when you are ready.',
    ].join(' ');

    // One interruption, one record: the marker delete below can fail or be
    // cut off by a kill, so the key is checked, not only written.
    final dedupeKey = '$kInterruptedPassEventType:$startedAt';
    if (await _narrator.hasDedupeKey(interrupted.sessionId, dedupeKey)) {
      Log.info(
        'Session ${interrupted.sessionId}: this interruption is already on '
        'record ($dedupeKey); consuming the marker without repeating the '
        'warning.',
        source: _source,
      );
      await clearIntegrationMarker(directory);
      return interrupted.sessionId;
    }

    await _record(
      sessionId: interrupted.sessionId,
      headline: headline,
      body: body,
      dedupeKey: dedupeKey,
    );
    await clearIntegrationMarker(directory);
    return interrupted.sessionId;
  }

  /// Correct the interruption record of every job the recovery just ended at
  /// the retry limit.
  ///
  /// The record is written once, from the marker the first death left, when
  /// the job still had starts left and the record said it was re-queued. When
  /// a later death reaches the cap, a second `warning` event of the same type
  /// states the terminal truth (readers take the newest), and the same
  /// sentence is appended to the session's notes. The earlier record stays: it
  /// was true when written.
  ///
  /// A session [reportInterruptedIntegration] just reported is skipped: that
  /// report took the same terminal branch.
  Future<void> supersedeRetryPromiseForCappedJobs(
    List<InterruptedDarkroomJob> interruptedJobs, {
    required int? reportedSessionId,
  }) async {
    for (final job in interruptedJobs) {
      if (job.willRetry) continue;
      final sessionId = job.sessionId;
      if (sessionId == null) continue;
      if (sessionId == reportedSessionId) continue;

      final dedupeKey =
          '$kInterruptedPassEventType:job:${job.jobId}:retry-limit';
      if (await _narrator.hasDedupeKey(sessionId, dedupeKey)) continue;

      final feed = await _narrator.getFeedForSession(sessionId);
      final hadPromise = feed.any(
        (event) => event.eventType == kInterruptedPassEventType,
      );

      const headline =
          'The Darkroom pass for this night stopped at the retry limit.';
      final body = <String>[
        'Darkroom job #${job.jobId} has now been started ${job.attempts} '
            'times, which is the limit of $kDarkroomJobMaxAttempts, so it is '
            'marked failed and is not re-queued.',
        if (hadPromise)
          'The earlier notice on this night said the job was re-queued; that '
              're-queue is over.',
        'The drafts, the night report and the delivery this pass owes are not '
            'coming from this pass; build the target\'s masters in the '
            'Darkroom instead. The subs and any masters already integrated '
            'are untouched.',
      ].join(' ');

      await _record(
        sessionId: sessionId,
        headline: headline,
        body: body,
        dedupeKey: dedupeKey,
      );
    }
  }

  Future<void> _record({
    required int sessionId,
    required String headline,
    required String body,
    required String dedupeKey,
  }) async {
    await _sessions.appendNote(sessionId, '$headline $body');
    await _narrator.insertEvent(
      NarratorEventsCompanion.insert(
        sessionId: Value(sessionId),
        timestamp: Value(DateTime.now()),
        eventType: kInterruptedPassEventType,
        category: 'quality',
        severity: 'warning',
        headline: headline,
        body: Value(body),
        dedupeKey: dedupeKey,
      ),
    );
    Log.info('Session $sessionId: $headline $body', source: _source);
  }

  /// Queue the Darkroom pass this night was owed, as `dawn` because the kind
  /// decides whether the morning message goes out. Returns the new job id, or
  /// null when the insert did not land; the report then says the pass is owed
  /// and was not queued.
  Future<int?> _enqueueOwedDarkroomPass(int sessionId) async {
    try {
      return await _jobs.enqueue(
        sessionId: sessionId,
        kind: DarkroomJobKind.dawn,
        note:
            'Queued at startup: the integration finished but the previous '
            'process exited before this pass was queued.',
      );
    } catch (error) {
      Log.warning(
        'Session $sessionId: the owed Darkroom pass could not be queued '
        '($error); the night report says so.',
        source: _source,
      );
      return null;
    }
  }

  static String _paths(List<String> paths) =>
      paths.isEmpty ? '(none recorded)' : paths.join('; ');
}
