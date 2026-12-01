import '../database.dart'
    show
        DbEquipmentProfile,
        ImagingSession,
        DbSequence,
        SequenceRun,
        DbTarget,
        TargetsCompanion;

/// The equipment profiles saved in the imaging host's database.
abstract interface class EquipmentProfileLibrary {
  Stream<List<DbEquipmentProfile>> watchAllProfiles();

  /// The profile marked active, or null when none is.
  Stream<DbEquipmentProfile?> watchActiveProfile();
}

/// The targets saved in the imaging host's database.
abstract interface class TargetLibrary {
  Stream<List<DbTarget>> watchAllTargets();

  Stream<List<DbTarget>> watchFavoriteTargets();

  Future<List<DbTarget>> getAllTargets();

  /// Targets whose name or catalog id contains [query].
  Future<List<DbTarget>> searchTargets(String query);

  /// Adds [target] and returns its id.
  Future<int> createTarget(TargetsCompanion target);

  /// How many targets nothing refers to: no goal, no frames, no session, not
  /// a favorite.
  Future<int> countUntrackedTargets();

  /// Deletes those targets and returns how many went.
  Future<int> deleteUntrackedTargets();
}

/// The sequences saved in the imaging host's database.
abstract interface class SequenceLibrary {
  /// Every saved sequence that is not a template.
  Stream<List<DbSequence>> watchAllSequences();
}

/// The imaging sessions recorded in the imaging host's database.
abstract interface class SessionHistory {
  /// Every session, newest first.
  Stream<List<ImagingSession>> watchAllSessions();
}

/// The sequence runs recorded in the imaging host's database.
///
/// A linked host does not serve the snapshot of the sequence a run executed,
/// so `sequenceSnapshotJson` is null on rows read from one.
abstract interface class RunHistory {
  /// Every run, newest first.
  Stream<List<SequenceRun>> watchAllRuns();

  Stream<List<SequenceRun>> watchRunsForSequence(int sequenceId);

  /// Every run, newest first.
  Future<List<SequenceRun>> getAllRuns();
}
