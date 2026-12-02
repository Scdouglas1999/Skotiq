import '../../models/imaging/session_status.dart';
import 'package:drift/drift.dart';

import '../stores/host_records.dart';
import '../database.dart';
import '../rows/frame_type_record.dart';
import '../session_orphan_sweep.dart';
import '../tables/imaging_sessions.dart';
import '../tables/equipment_profiles.dart';
import '../tables/sequences.dart';
import '../tables/targets.dart';

part 'sessions_dao.g.dart';

class ActiveImagingSessionException implements Exception {
  final int sessionId;

  const ActiveImagingSessionException(this.sessionId);

  @override
  String toString() => 'Imaging session $sessionId is already active';
}

@DriftAccessor(tables: [ImagingSessions, EquipmentProfiles, Sequences, Targets])
class SessionsDao extends DatabaseAccessor<SkotiqDatabase>
    with _$SessionsDaoMixin
    implements SessionHistory {
  SessionsDao(super.db);

  Future<List<ImagingSession>> getAllSessions() {
    return (select(
      imagingSessions,
    )..orderBy([(s) => OrderingTerm.desc(s.startTime)])).get();
  }

  @override
  Stream<List<ImagingSession>> watchAllSessions() {
    return (select(
      imagingSessions,
    )..orderBy([(s) => OrderingTerm.desc(s.startTime)])).watch();
  }

  Future<List<ImagingSession>> getRecentSessions({int limit = 10}) {
    return (select(imagingSessions)
          ..orderBy([(s) => OrderingTerm.desc(s.startTime)])
          ..limit(limit))
        .get();
  }

  Future<ImagingSession?> getSessionById(int id) {
    return (select(
      imagingSessions,
    )..where((s) => s.id.equals(id))).getSingleOrNull();
  }

  Future<List<ImagingSession>> getSessionsForTarget(int targetId) {
    return (select(imagingSessions)
          ..where((s) => s.targetId.equals(targetId))
          ..orderBy([(s) => OrderingTerm.desc(s.startTime)]))
        .get();
  }

  Future<List<ImagingSession>> getSessionsInRange(
    DateTime start,
    DateTime end,
  ) {
    return (select(imagingSessions)
          ..where(
            (s) =>
                s.startTime.isBiggerOrEqualValue(start) &
                s.startTime.isSmallerOrEqualValue(end),
          )
          ..orderBy([(s) => OrderingTerm.desc(s.startTime)]))
        .get();
  }

  Future<int> createSession(ImagingSessionsCompanion session) {
    return into(imagingSessions).insert(session);
  }

  Future<int> startSession({
    String? name,
    int? profileId,
    int? targetId,
    int? sequenceId,
  }) async {
    return transaction(() async {
      final active = await getActiveSessions();
      if (active.isNotEmpty) {
        throw ActiveImagingSessionException(active.first.id);
      }
      return into(imagingSessions).insert(
        ImagingSessionsCompanion.insert(
          startTime: DateTime.now(),
          name: Value(name),
          profileId: Value(profileId),
          targetId: Value(targetId),
          sequenceId: Value(sequenceId),
          status: Value(SessionStatus.active.token),
        ),
      );
    });
  }

  /// Close every session still `active`, and return the ids that were closed.
  ///
  /// The start-up crash recovery calls it for rows a dead process left, and
  /// [SessionService] at sequence start for a row stranded within a process (a
  /// run that failed after opening its session and could not finalize it).
  ///
  /// **The caller owns the liveness claim.** This method cannot tell a row a
  /// dead process left from the row a live run is filling; it closes whatever
  /// is `active`. Only call it having established that no session is live:
  /// the crash recovery runs before anything in the process opens one, and
  /// [SessionService] checks `_currentSessionId`, which is set for the whole
  /// life of a session it owns.
  Future<List<int>> closeOrphanedSessions({required String cause}) {
    return transaction(() async {
      final orphans = await customSelect(
        kSelectOrphanedSessionsSql,
        readsFrom: {imagingSessions},
      ).get();
      if (orphans.isEmpty) return const <int>[];

      final found = DateTime.now();
      final note = interruptedSessionNote(cause: cause, found: found);
      await customUpdate(
        kCloseOrphanedSessionsSql,
        variables: [
          Variable<int>(found.toUtc().millisecondsSinceEpoch ~/ 1000),
          Variable<String>(note),
          Variable<String>(note),
        ],
        updates: {imagingSessions},
        updateKind: UpdateKind.update,
      );
      return [for (final row in orphans) row.data['id'] as int];
    });
  }

  /// Re-open a session the sweep closed, so a recovery resumes the night it
  /// names.
  ///
  /// Without this the recovered session would keep reading `interrupted` with
  /// an `end_time` in the past while frames were landing on it — the row would
  /// be saying the night is over while it is running.
  ///
  /// The interruption note is appended to, never replaced: the gap really
  /// happened, and a resumed night that shows no sign of it is the History card
  /// that made a two-part night look continuous.
  Future<void> reopenSession(int id) async {
    final note = Variable(resumedSessionNote(DateTime.now()));
    final notes = imagingSessions.notes;
    await (update(imagingSessions)..where((s) => s.id.equals(id))).write(
      ImagingSessionsCompanion.custom(
        status: Constant(SessionStatus.active.token),
        endTime: const Constant(null),
        notes: CaseWhenExpression(
          cases: [CaseWhen(notes.isNull() | notes.equals(''), then: note)],
          orElse: notes + const Constant('\n') + note,
        ),
      ),
    );
  }

  Future<void> endSession(
    int id, {
    SessionStatus status = SessionStatus.completed,
  }) {
    return (update(imagingSessions)..where((s) => s.id.equals(id))).write(
      ImagingSessionsCompanion(
        endTime: Value(DateTime.now()),
        status: Value(status.token),
      ),
    );
  }

  /// Close a session that was left `active` — a crash, a kill, a sequencer
  /// reset — stamping `end_time` at the session's LAST ACTUAL ACTIVITY rather
  /// than at the wall clock of the recovery.
  ///
  /// Wall-clock closure is what [endSession] does, and it is right when a run
  /// really did just finish. Here it would stretch a session abandoned on
  /// Wednesday and recovered on Friday to a 60-hour night, in its History
  /// card and every efficiency figure derived from it.
  ///
  /// The last frame's timestamp is the only durable record of when imaging
  /// actually stopped. With no frames at all the session produced nothing, so
  /// it collapses to `start_time` (zero duration) rather than inventing one.
  /// Clamped to `[start_time, now]` so a bad clock or a future-dated frame
  /// cannot produce a negative or still-growing duration.
  Future<void> abortSession(int id) async {
    final session = await getSessionById(id);
    if (session == null) return;
    final frames = attachedDatabase.capturedImages;
    final lastCapturedAt = frames.capturedAt.max();
    final lastAt =
        await (selectOnly(frames)
              ..addColumns([lastCapturedAt])
              ..where(frames.sessionId.equals(id)))
            .map((row) => row.read(lastCapturedAt))
            .getSingle();
    final now = DateTime.now();
    var endTime = lastAt ?? session.startTime;
    if (endTime.isBefore(session.startTime)) endTime = session.startTime;
    if (endTime.isAfter(now)) endTime = now;

    await (update(imagingSessions)..where((s) => s.id.equals(id))).write(
      ImagingSessionsCompanion(
        endTime: Value(endTime),
        status: Value(SessionStatus.aborted.token),
      ),
    );
  }

  Future<void> updateSessionStats(
    int id, {
    int? totalExposures,
    int? successfulExposures,
    int? failedExposures,
    double? totalIntegrationSecs,
    double? avgHfr,
    double? avgGuidingRms,
    int? autofocusCount,
  }) async {
    final updates = ImagingSessionsCompanion(
      totalExposures: totalExposures != null
          ? Value(totalExposures)
          : const Value.absent(),
      successfulExposures: successfulExposures != null
          ? Value(successfulExposures)
          : const Value.absent(),
      failedExposures: failedExposures != null
          ? Value(failedExposures)
          : const Value.absent(),
      totalIntegrationSecs: totalIntegrationSecs != null
          ? Value(totalIntegrationSecs)
          : const Value.absent(),
      avgHfr: avgHfr != null ? Value(avgHfr) : const Value.absent(),
      avgGuidingRms: avgGuidingRms != null
          ? Value(avgGuidingRms)
          : const Value.absent(),
      autofocusCount: autofocusCount != null
          ? Value(autofocusCount)
          : const Value.absent(),
    );

    await (update(
      imagingSessions,
    )..where((s) => s.id.equals(id))).write(updates);
  }

  /// Rebuild the frame counters of sessions a dead process never flushed, from
  /// the frames on record. Returns how many sessions were rebuilt and how many
  /// had rejected frames taken back out of their integration.
  ///
  /// `total_exposures`, `successful_exposures` and `total_integration_secs` are
  /// accumulated in memory by `SessionService` and written when the session
  /// ends, so a session that never ended cleanly keeps zeros. Only accepted
  /// frames count toward `successful_exposures`, and only accepted light
  /// frames toward `total_integration_secs`.
  /// Only sessions that under-report and have the frames are touched, so a
  /// richer count written by a clean end (which also counts failed exposures,
  /// which leave no frame) is never overwritten; `failed_exposures` is left
  /// alone for the same reason.
  ///
  /// The second statement undoes an earlier rebuild that counted every frame
  /// regardless of acceptance: a session with no accepted frame whose counters
  /// equal "every frame on record and all their seconds" got them from there.
  Future<({int rebuilt, int corrected})> rebuildStatisticsFromFrames() async {
    const frames =
        'FROM captured_images c WHERE c.session_id = imaging_sessions.id';
    final rebuilt = await customUpdate(
      'UPDATE imaging_sessions SET '
      'total_exposures = MAX(total_exposures, (SELECT COUNT(*) $frames)), '
      'successful_exposures = '
      '(SELECT COUNT(*) $frames AND c.is_accepted = 1), '
      'total_integration_secs = '
      '(SELECT IFNULL(SUM(c.exposure_duration), 0) $frames '
      'AND $acceptedLightFrameSql) '
      'WHERE (total_exposures = 0 AND EXISTS (SELECT 1 $frames)) '
      'OR (successful_exposures = 0 '
      'AND EXISTS (SELECT 1 $frames AND c.is_accepted = 1))',
      updates: {imagingSessions},
      updateKind: UpdateKind.update,
    );
    final corrected = await customUpdate(
      'UPDATE imaging_sessions SET successful_exposures = 0, '
      'total_integration_secs = 0 '
      'WHERE successful_exposures > 0 '
      'AND NOT EXISTS (SELECT 1 $frames AND c.is_accepted = 1) '
      'AND successful_exposures = (SELECT COUNT(*) $frames) '
      'AND ABS(total_integration_secs - '
      '(SELECT IFNULL(SUM(c.exposure_duration), 0) $frames)) < 0.001',
      updates: {imagingSessions},
      updateKind: UpdateKind.update,
    );
    return (rebuilt: rebuilt, corrected: corrected);
  }

  /// Append [line] to the session's notes on a line of its own.
  Future<void> appendNote(int id, String line) {
    final notes = imagingSessions.notes;
    return (update(imagingSessions)..where((s) => s.id.equals(id))).write(
      ImagingSessionsCompanion.custom(
        notes: CaseWhenExpression(
          cases: [
            CaseWhen(notes.isNull() | notes.equals(''), then: Variable(line)),
          ],
          orElse: notes + const Constant('\n') + Variable(line),
        ),
      ),
    );
  }

  Future<void> updateNotes(int id, String notes) {
    return (update(imagingSessions)..where((s) => s.id.equals(id))).write(
      ImagingSessionsCompanion(notes: Value(notes)),
    );
  }

  Future<int> deleteSession(int id) {
    return (delete(imagingSessions)..where((s) => s.id.equals(id))).go();
  }

  /// Get total statistics using SQL aggregation.
  Future<Map<String, dynamic>> getTotalStatistics() async {
    final countExp = imagingSessions.id.count();
    final sumExposures = imagingSessions.totalExposures.sum();
    final sumIntegration = imagingSessions.totalIntegrationSecs.sum();

    final query = selectOnly(imagingSessions)
      ..addColumns([countExp, sumExposures, sumIntegration]);

    final row = await query.getSingle();
    final totalSessions = row.read(countExp) ?? 0;
    final totalExposures = row.read(sumExposures) ?? 0;
    final totalIntegration = row.read(sumIntegration) ?? 0.0;

    return {
      'totalSessions': totalSessions,
      'totalExposures': totalExposures,
      'totalIntegrationHours': totalIntegration / 3600,
    };
  }

  /// Get all active sessions (for recovery)
  Future<List<ImagingSession>> getActiveSessions() {
    return (select(imagingSessions)
          ..where((s) => s.status.equals(SessionStatus.active.token))
          ..orderBy([(s) => OrderingTerm.desc(s.startTime)]))
        .get();
  }

  Stream<List<ImagingSession>> watchActiveSessions() {
    return (select(imagingSessions)
          ..where((s) => s.status.equals(SessionStatus.active.token))
          ..orderBy([(s) => OrderingTerm.desc(s.startTime)]))
        .watch();
  }

  Future<void> updateSessionStatus(int id, SessionStatus status) {
    return (update(imagingSessions)..where((s) => s.id.equals(id))).write(
      ImagingSessionsCompanion(status: Value(status.token)),
    );
  }

  Future<List<ImagingSession>> getSessionsByStatus(SessionStatus status) {
    return (select(imagingSessions)
          ..where((s) => s.status.equals(status.token))
          ..orderBy([(s) => OrderingTerm.desc(s.startTime)]))
        .get();
  }

  /// Get session statistics for a specific target using SQL aggregation.
  Future<Map<String, dynamic>> getTargetStatistics(int targetId) async {
    final countExp = imagingSessions.id.count();
    final sumExposures = imagingSessions.successfulExposures.sum();
    final sumIntegration = imagingSessions.totalIntegrationSecs.sum();
    final avgHfrExp = imagingSessions.avgHfr.avg();

    final query = selectOnly(imagingSessions)
      ..addColumns([countExp, sumExposures, sumIntegration, avgHfrExp])
      ..where(imagingSessions.targetId.equals(targetId));

    final row = await query.getSingle();
    final totalSessions = row.read(countExp) ?? 0;
    final totalExposures = row.read(sumExposures) ?? 0;
    final totalIntegration = row.read(sumIntegration) ?? 0.0;
    final avgHfr = row.read(avgHfrExp);

    return {
      'totalSessions': totalSessions,
      'totalExposures': totalExposures,
      'totalIntegrationHours': totalIntegration / 3600,
      'avgHfr': avgHfr,
    };
  }

  Future<void> updateWeatherConditions(
    int id, {
    double? avgTemperature,
    double? avgHumidity,
    double? avgSeeing,
  }) async {
    final updates = ImagingSessionsCompanion(
      avgTemperature: avgTemperature != null
          ? Value(avgTemperature)
          : const Value.absent(),
      avgHumidity: avgHumidity != null
          ? Value(avgHumidity)
          : const Value.absent(),
      avgSeeing: avgSeeing != null ? Value(avgSeeing) : const Value.absent(),
    );

    await (update(
      imagingSessions,
    )..where((s) => s.id.equals(id))).write(updates);
  }

  /// Every session a previous process left unfinished, newest first — the
  /// nights the Continue Session handoff exists for.
  ///
  /// Reads `interrupted`, not `active`. The boot sweep
  /// closes abandoned rows at open, which leaves `active` meaning only
  /// "this process is driving it right now" — and a night still in progress is
  /// not a night to hand off from.
  Future<List<ImagingSession>> getInterruptedSessions() =>
      getSessionsByStatus(SessionStatus.interrupted);

  Future<bool> hasIncompleteSessions() async {
    final interrupted = await getInterruptedSessions();
    return interrupted.isNotEmpty;
  }

  /// Get the most recent session for Quick Start (within last 7 days)
  Future<ImagingSession?> getMostRecentSession() async {
    final cutoff = DateTime.now().subtract(const Duration(days: 7));
    return (select(imagingSessions)
          ..where((s) => s.startTime.isBiggerOrEqualValue(cutoff))
          ..orderBy([(s) => OrderingTerm.desc(s.startTime)])
          ..limit(1))
        .getSingleOrNull();
  }

  Future<void> updateEquipmentSnapshot(int id, String snapshotJson) {
    return (update(imagingSessions)..where((s) => s.id.equals(id))).write(
      ImagingSessionsCompanion(equipmentSnapshot: Value(snapshotJson)),
    );
  }

  Future<void> updateSequenceId(int id, int sequenceId) {
    return (update(imagingSessions)..where((s) => s.id.equals(id))).write(
      ImagingSessionsCompanion(sequenceId: Value(sequenceId)),
    );
  }
}
