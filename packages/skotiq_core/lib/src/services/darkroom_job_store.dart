import '../database/daos/darkroom_jobs_dao.dart';
import '../models/darkroom/darkroom_job.dart';
import 'darkroom_build_jobs.dart';
import 'night_end/night_end_run.dart';

/// Where a saved master build sits: the current build, one waiting at the
/// framing check behind it, or one of the latest finished builds.
enum DarkroomBuildPlace { current, held, recent }

/// A master build as it was saved: where it sat, and its own record
/// ([DarkroomBuildJob.toJson]).
typedef SavedDarkroomBuild = ({
  DarkroomBuildPlace place,
  Map<String, dynamic> job,
});

/// Where the master builds and the night-end runs outlive the process: rows
/// of the Darkroom job store (`darkroom_jobs`), one per build or run, each
/// carrying its own record.
class DarkroomJobStore {
  DarkroomJobStore(this._jobs);

  final DarkroomJobsDao _jobs;

  /// The saved builds, in the order they were saved.
  Future<List<SavedDarkroomBuild>> readBuilds() async => [
    for (final document in await _jobs.documentsOf(DarkroomJobKind.build))
      if (DarkroomBuildPlace.values.asNameMap()[document.payload['place']]
          case final place?)
        if (document.payload['job'] case final Map job)
          (place: place, job: Map<String, dynamic>.from(job)),
  ];

  /// Replace the saved builds.
  Future<void> saveBuilds({
    required DarkroomBuildJob? current,
    required List<DarkroomBuildJob> held,
    required List<DarkroomBuildJob> recent,
  }) => _jobs.replaceDocuments(DarkroomJobKind.build, [
    if (current != null) _build(DarkroomBuildPlace.current, current),
    for (final job in held) _build(DarkroomBuildPlace.held, job),
    for (final job in recent) _build(DarkroomBuildPlace.recent, job),
  ]);

  /// The saved night-end runs' own records, in the order they were saved.
  Future<List<Map<String, dynamic>>> readNightEndRuns() async => [
    for (final document in await _jobs.documentsOf(DarkroomJobKind.nightEnd))
      document.payload,
  ];

  /// Replace the saved night-end runs.
  Future<void> saveNightEndRuns(List<NightEndRun> runs) =>
      _jobs.replaceDocuments(DarkroomJobKind.nightEnd, [
        for (final run in runs)
          DarkroomJobDocument(
            state: run.finished
                ? DarkroomJobState.done
                : DarkroomJobState.running,
            createdAt: run.startedAt,
            startedAt: run.startedAt,
            finishedAt: run.finishedAt,
            note: run.reason,
            payload: run.toJson(),
          ),
      ]);

  /// End every saved night-end run that had not finished, as a restore leaves
  /// them: the run is finished at [at], and each step it had not reached (or
  /// was on) is skipped with [restoredNightEndStepNote]. A step held for the
  /// operator stays held. Called on a database that holds only what a backup
  /// brought, before it is merged or swapped in.
  Future<void> endRestoredNightEndRuns(DateTime at) async {
    final documents = await _jobs.documentsOf(DarkroomJobKind.nightEnd);
    if (documents.every((d) => d.payload['finishedAt'] != null)) return;
    final finishedAt = at.toUtc();
    Object? ended(Object? step) => NightEndStep.fromJson(step).state.finished
        ? step
        : const NightEndStep(
            NightEndStepState.skipped,
            restoredNightEndStepNote,
          ).toJson();
    await _jobs.replaceDocuments(DarkroomJobKind.nightEnd, [
      for (final document in documents)
        if (document.payload['finishedAt'] != null)
          document
        else
          DarkroomJobDocument(
            state: DarkroomJobState.done,
            createdAt: document.createdAt,
            startedAt: document.startedAt,
            finishedAt: finishedAt,
            note: document.note,
            errorText: document.errorText,
            payload: {
              ...document.payload,
              'finishedAt': finishedAt.toIso8601String(),
              'calibrate': ended(document.payload['calibrate']),
              'targets': [
                for (final target
                    in document.payload['targets'] is List
                        ? document.payload['targets'] as List
                        : const [])
                  target is Map
                      ? {
                          ...target,
                          'build': ended(target['build']),
                          'deliver': ended(target['deliver']),
                        }
                      : target,
              ],
              'message': ended(document.payload['message']),
            },
          ),
    ]);
  }

  static DarkroomJobDocument _build(
    DarkroomBuildPlace place,
    DarkroomBuildJob job,
  ) => DarkroomJobDocument(
    state: darkroomJobStateOf(job.stage),
    createdAt: job.startedAt,
    startedAt: job.startedAt,
    finishedAt: job.finishedAt,
    note: job.message,
    errorText: job.error,
    payload: {'place': place.name, 'job': job.toJson()},
  );
}

/// The job store's state of a build at [stage]. A build waiting at the
/// framing check is queued behind the operator; a stopped one is ended and is
/// resumed as a new build.
DarkroomJobState darkroomJobStateOf(DarkroomJobStage stage) => switch (stage) {
  DarkroomJobStage.framing ||
  DarkroomJobStage.building ||
  DarkroomJobStage.exporting => DarkroomJobState.running,
  DarkroomJobStage.awaitingReview => DarkroomJobState.queued,
  DarkroomJobStage.done => DarkroomJobState.done,
  DarkroomJobStage.failed => DarkroomJobState.failed,
  DarkroomJobStage.stopped => DarkroomJobState.cancelled,
};
