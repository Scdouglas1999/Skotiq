import 'package:drift/drift.dart';

import '../stores/host_records.dart';
import '../../models/sequence/sequence_run_status.dart';
import '../database.dart';
import '../tables/sequence_runs.dart';

part 'sequence_runs_dao.g.dart';

@DriftAccessor(tables: [SequenceRuns])
class SequenceRunsDao extends DatabaseAccessor<SkotiqDatabase>
    with _$SequenceRunsDaoMixin
    implements RunHistory {
  SequenceRunsDao(super.db);

  /// Start a new run record. Returns the row ID.
  ///
  /// [sequenceSnapshotJson] persists the exact sequence JSON used for this
  /// run so a later "diff vs previous run" compares real snapshots rather
  /// than the live (possibly since-edited) sequence. Null for resumed runs
  /// that have no Dart-side sequence to capture.
  Future<int> startRun({
    required int? sequenceId,
    required String sequenceName,
    String? sequenceSnapshotJson,
  }) {
    return into(sequenceRuns).insert(
      SequenceRunsCompanion.insert(
        sequenceId: Value(sequenceId),
        sequenceName: sequenceName,
        startedAt: DateTime.now(),
        sequenceSnapshotJson: Value(sequenceSnapshotJson),
      ),
    );
  }

  /// The sequence snapshot JSON of the most recent COMPLETED run of
  /// [sequenceId] that started strictly before [before] (when supplied —
  /// pass the current run's `startedAt` so the run diffs against the run
  /// before it, not itself).
  ///
  /// Returns null when there is no earlier completed run, or when the earlier
  /// run predates the snapshot column (legacy rows store null). Only
  /// completed runs are considered — diffing against an aborted
  /// or failed run's partial state would mislead the operator.
  Future<String?> previousCompletedRunSnapshot(
    int sequenceId, {
    DateTime? before,
  }) async {
    final query = select(sequenceRuns)
      ..where(
        (r) =>
            r.sequenceId.equals(sequenceId) &
            r.status.equals(SequenceRunStatus.completed.token) &
            r.sequenceSnapshotJson.isNotNull(),
      )
      ..orderBy([(r) => OrderingTerm.desc(r.startedAt)])
      ..limit(1);
    if (before != null) {
      query.where((r) => r.startedAt.isSmallerThanValue(before));
    }
    final row = await query.getSingleOrNull();
    return row?.sequenceSnapshotJson;
  }

  /// Snapshot JSON of the most recent run named [sequenceName] that captured
  /// one, regardless of how that run ended.
  ///
  /// This is the resume path's only route back to the sequence tree. A
  /// checkpoint stores the Rust-side definition and a name, not a Dart DB id,
  /// so a resumed run had no `Sequence` at all: frames registered with no
  /// exposure length, gain, binning or target, the Dashboard read "no sequence
  /// loaded" while the run was imaging, and the run's own history entry had no
  /// tree to show. The interrupted run itself stored a snapshot, so the tree is
  /// already on disk — it just needs looking up.
  ///
  /// Unlike [previousCompletedRunSnapshot] this deliberately does NOT filter on
  /// completed runs: the run being resumed was interrupted, so its
  /// status is precisely NOT completed, and it is the run whose tree we want.
  Future<String?> latestSnapshotForSequenceName(String sequenceName) async {
    final row =
        await (select(sequenceRuns)
              ..where(
                (r) =>
                    r.sequenceName.equals(sequenceName) &
                    r.sequenceSnapshotJson.isNotNull(),
              )
              ..orderBy([(r) => OrderingTerm.desc(r.startedAt)])
              ..limit(1))
            .getSingleOrNull();
    return row?.sequenceSnapshotJson;
  }

  /// Move an in-flight run between the live statuses
  /// ([SequenceRunStatus.isLive]).
  ///
  /// `ended_at` and `stats_json` are deliberately untouched — this is not a
  /// finish. Without it the row said 'running' throughout a pause, so every
  /// non-GUI consumer (headless API, web dashboard, phone) believed the rig
  /// was still exposing while the desktop showed PAUSED and frame progress
  /// sat frozen.
  Future<void> setLiveStatus(int runId, SequenceRunStatus status) async {
    assert(status.isLive, '$status is not a live status');
    await (update(sequenceRuns)..where((r) => r.id.equals(runId))).write(
      SequenceRunsCompanion(status: Value(status.token)),
    );
  }

  /// Mark every run still in a live status as interrupted and return how many
  /// were. `ended_at` stays null: when such a run stopped is unknown.
  ///
  /// The caller owns the liveness claim: only the start-up crash recovery,
  /// before any executor in the process holds a run, may call it.
  Future<int> markLiveRunsInterrupted() {
    final live = [
      for (final status in SequenceRunStatus.values)
        if (status.isLive) status.token,
    ];
    return (update(sequenceRuns)..where((r) => r.status.isIn(live))).write(
      SequenceRunsCompanion(status: Value(SequenceRunStatus.interrupted.token)),
    );
  }

  Future<void> finishRun(
    int runId,
    SequenceRunStatus status,
    String statsJson,
  ) async {
    assert(!status.isLive, '$status does not finish a run');
    await (update(sequenceRuns)..where((r) => r.id.equals(runId))).write(
      SequenceRunsCompanion(
        endedAt: Value(DateTime.now()),
        status: Value(status.token),
        statsJson: Value(statsJson),
      ),
    );
  }

  /// Update stats during execution (for live tracking).
  Future<void> updateStats(int runId, String statsJson) async {
    await (update(sequenceRuns)..where((r) => r.id.equals(runId))).write(
      SequenceRunsCompanion(statsJson: Value(statsJson)),
    );
  }

  /// Get all runs ordered by most recent first.
  @override
  Future<List<SequenceRun>> getAllRuns() {
    return (select(
      sequenceRuns,
    )..orderBy([(r) => OrderingTerm.desc(r.startedAt)])).get();
  }

  @override
  Stream<List<SequenceRun>> watchAllRuns() {
    return (select(
      sequenceRuns,
    )..orderBy([(r) => OrderingTerm.desc(r.startedAt)])).watch();
  }

  Future<List<SequenceRun>> getRunsForSequence(int sequenceId) {
    return (select(sequenceRuns)
          ..where((r) => r.sequenceId.equals(sequenceId))
          ..orderBy([(r) => OrderingTerm.desc(r.startedAt)]))
        .get();
  }

  @override
  Stream<List<SequenceRun>> watchRunsForSequence(int sequenceId) {
    return (select(sequenceRuns)
          ..where((r) => r.sequenceId.equals(sequenceId))
          ..orderBy([(r) => OrderingTerm.desc(r.startedAt)]))
        .watch();
  }

  Future<SequenceRun?> getRunById(int id) {
    return (select(
      sequenceRuns,
    )..where((r) => r.id.equals(id))).getSingleOrNull();
  }

  Future<int> deleteRun(int id) {
    return (delete(sequenceRuns)..where((r) => r.id.equals(id))).go();
  }

  Future<int> deleteRunsOlderThan(DateTime cutoff) {
    return (delete(
      sequenceRuns,
    )..where((r) => r.startedAt.isSmallerThanValue(cutoff))).go();
  }

  /// Paginated listing for the remote read API. Newest-first by
  /// `startedAt` so the phone always sees the most recent run at index 0.
  /// Callers MUST validate and clamp [limit] / [offset] before delegating.
  Future<List<SequenceRun>> listPaginated({
    int? sequenceId,
    int limit = 200,
    int offset = 0,
  }) {
    final query = select(sequenceRuns)
      ..orderBy([(r) => OrderingTerm.desc(r.startedAt)])
      ..limit(limit, offset: offset);
    if (sequenceId != null) {
      query.where((r) => r.sequenceId.equals(sequenceId));
    }
    return query.get();
  }

  /// Roll-up of run history for a single sequence: the total number of
  /// runs and the most recent `startedAt`. Returns `(0, null)` for a
  /// sequence that has never run. One grouped query rather than fetching
  /// every row, so the library card can show "N runs · last DATE" cheaply.
  Future<({int runCount, DateTime? lastRunAt})> runSummaryForSequence(
    int sequenceId,
  ) async {
    final countExpr = sequenceRuns.id.count();
    final maxExpr = sequenceRuns.startedAt.max();
    final query = selectOnly(sequenceRuns)
      ..addColumns([countExpr, maxExpr])
      ..where(sequenceRuns.sequenceId.equals(sequenceId));
    final row = await query.getSingle();
    return (runCount: row.read(countExpr) ?? 0, lastRunAt: row.read(maxExpr));
  }

  /// [runSummaryForSequence] for a whole library page, as ONE grouped query.
  ///
  /// The sequence-library list needs a roll-up per row; asking per sequence
  /// costs one serialized round trip per card. Sequences with no runs are
  /// absent from the result — callers substitute `(0, null)`.
  Future<Map<int, ({int runCount, DateTime? lastRunAt})>>
  runSummariesForSequences(Iterable<int> sequenceIds) async {
    final ids = sequenceIds.toSet();
    if (ids.isEmpty) return const {};
    final countExpr = sequenceRuns.id.count();
    final maxExpr = sequenceRuns.startedAt.max();
    final query = selectOnly(sequenceRuns)
      ..addColumns([sequenceRuns.sequenceId, countExpr, maxExpr])
      ..where(sequenceRuns.sequenceId.isIn(ids))
      ..groupBy([sequenceRuns.sequenceId]);
    final rows = await query.get();
    return {
      for (final row in rows)
        row.read(sequenceRuns.sequenceId)!: (
          runCount: row.read(countExpr) ?? 0,
          lastRunAt: row.read(maxExpr),
        ),
    };
  }

  /// Row count for the same filter set [listPaginated] uses; the
  /// handler returns this in the `total` field so the phone can render a
  /// progress indicator.
  Future<int> countFiltered({int? sequenceId}) async {
    final countExpr = sequenceRuns.id.count();
    final query = selectOnly(sequenceRuns)..addColumns([countExpr]);
    if (sequenceId != null) {
      query.where(sequenceRuns.sequenceId.equals(sequenceId));
    }
    final row = await query.getSingle();
    return row.read(countExpr) ?? 0;
  }
}

extension SequenceRunStatusOfRow on SequenceRun {
  /// The row's status, or null for a value this build does not know.
  SequenceRunStatus? get runStatus => SequenceRunStatus.tryParse(status);
}
