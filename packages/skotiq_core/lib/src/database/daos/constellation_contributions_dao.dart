import 'package:drift/drift.dart';

import '../database.dart';
import '../tables/constellation_contributions.dart';
import '../tables/sky_atlas_tables.dart' show skyAtlasHealpixOrder;

part 'constellation_contributions_dao.g.dart';

/// Data access for [ConstellationContributions], the Constellation federation receipts.
///
/// One receipt row per `(hubKey, tileId, healpixOrder)`. The DAO exposes two
/// concerns over the same row so the federation stays idempotent and honest:
///
///   * CONTRIBUTION high-water — [getContribution] / [upsertContribution]: the
///     export anchor + remote receipt id that make repeat-contribute ship a
///     true delta instead of the whole accumulator from epoch.
///   * PULL high-water — [getPulledHighWater] / [upsertPulledHighWater]: the
///     last community depth pulled, so a re-pull with no new community frames is
///     a cheap no-op instead of re-folding the whole community stack.
///
/// Both writers funnel through [_upsert], which keys on the unique
/// `(hubKey, tileId, healpixOrder)` index and only overwrites the fields a given
/// concern owns, so a pull does not clobber a contribution receipt and vice
/// versa.
///
/// The joined shared targets ([ConstellationJoinedTargets]) live beside the
/// receipts: [joinedTargets], [saveJoinedTarget], [deleteJoinedTarget].
@DriftAccessor(tables: [ConstellationContributions, ConstellationJoinedTargets])
class ConstellationContributionsDao extends DatabaseAccessor<SkotiqDatabase>
    with _$ConstellationContributionsDaoMixin {
  ConstellationContributionsDao(super.db);

  /// The receipt for [tileId] at [hubKey], or null when none exists yet.
  Future<ConstellationContributionRow?> getContribution(
    String hubKey,
    int tileId, {
    int healpixOrder = skyAtlasHealpixOrder,
  }) {
    return _byKey(hubKey, tileId, healpixOrder).getSingleOrNull();
  }

  /// The pulled-tile high-water for [tileId] at [hubKey] (same row as the
  /// contribution receipt; null when the tile was never pulled or has no row).
  Future<ConstellationContributionRow?> getPulledHighWater(
    String hubKey,
    int tileId, {
    int healpixOrder = skyAtlasHealpixOrder,
  }) {
    return _byKey(hubKey, tileId, healpixOrder).getSingleOrNull();
  }

  /// Every receipt at [hubKey].
  Future<List<ConstellationContributionRow>> getAllForHub(String hubKey) {
    return (select(
      constellationContributions,
    )..where((c) => c.hubKey.equals(hubKey))).get();
  }

  /// The tiles this device has contributed to [hubKey] — i.e. rows carrying a
  /// remote [ConstellationContributions.contributionId] receipt. These are the
  /// exact units the privacy "Retract" action can subtract back off the hub
  /// (newest contribution first). Pull-only rows (null id) are excluded: there
  /// is nothing to retract.
  Future<List<ConstellationContributionRow>> getContributedTilesForHub(
    String hubKey,
  ) async {
    final rows = await getAllForHub(hubKey);
    final contributed = rows
        .where((r) => r.contributionId != null && r.contributionId!.isNotEmpty)
        .toList();
    contributed.sort((a, b) {
      final at = a.lastContributedAt ?? a.updatedAt;
      final bt = b.lastContributedAt ?? b.updatedAt;
      return bt.compareTo(at);
    });
    return contributed;
  }

  /// Update-or-insert the CONTRIBUTION high-water after a successful push.
  ///
  /// [lastContributedAt]/[lastContributedLabel] become the anchor for the next
  /// `exportDelta(since:)`; [contributionId] is the remote receipt id (unblocks
  /// Retract); [contributedFrames]/[contributedIntegrationSeconds] are the new
  /// cumulative own-light tallies. Pull/join fields on the row are untouched.
  Future<void> upsertContribution(
    String hubKey,
    int tileId, {
    int healpixOrder = skyAtlasHealpixOrder,
    DateTime? lastContributedAt,
    String? lastContributedLabel,
    String? contributionId,
    int? contributedFrames,
    double? contributedIntegrationSeconds,
    String? sessionId,
  }) {
    return _upsert(
      hubKey,
      tileId,
      healpixOrder,
      ConstellationContributionsCompanion(
        lastContributedAt: Value(lastContributedAt),
        lastContributedLabel: Value(lastContributedLabel),
        contributionId: Value(contributionId),
        sessionId: sessionId == null ? const Value.absent() : Value(sessionId),
        contributedFrames: contributedFrames == null
            ? const Value.absent()
            : Value(contributedFrames),
        contributedIntegrationSeconds: contributedIntegrationSeconds == null
            ? const Value.absent()
            : Value(contributedIntegrationSeconds),
      ),
    );
  }

  /// Update-or-insert the PULL high-water after a successful pull. Contribution/
  /// join fields on the row are untouched.
  Future<void> upsertPulledHighWater(
    String hubKey,
    int tileId, {
    int healpixOrder = skyAtlasHealpixOrder,
    required int lastPulledFrames,
    required double lastPulledIntegrationSeconds,
    DateTime? lastPulledAt,
  }) {
    return _upsert(
      hubKey,
      tileId,
      healpixOrder,
      ConstellationContributionsCompanion(
        lastPulledFrames: Value(lastPulledFrames),
        lastPulledIntegrationSeconds: Value(lastPulledIntegrationSeconds),
        lastPulledAt: Value(lastPulledAt ?? DateTime.now()),
      ),
    );
  }

  /// The targets joined on [hubKey], highest target id first.
  Future<List<ConstellationJoinedTargetRow>> joinedTargets(String hubKey) {
    return (select(constellationJoinedTargets)
          ..where((t) => t.hubKey.equals(hubKey))
          ..orderBy([(t) => OrderingTerm.desc(t.targetId)]))
        .get();
  }

  /// Record that [targetId] is joined on [hubKey], with what the hub said of it.
  Future<void> saveJoinedTarget(
    String hubKey,
    int targetId, {
    String? name,
    double? raDeg,
    double? decDeg,
  }) {
    return into(constellationJoinedTargets).insertOnConflictUpdate(
      ConstellationJoinedTargetsCompanion.insert(
        hubKey: hubKey,
        targetId: targetId,
        name: Value(name),
        raDeg: Value(raDeg),
        decDeg: Value(decDeg),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  /// Forget that [targetId] is joined on [hubKey].
  Future<int> deleteJoinedTarget(String hubKey, int targetId) {
    return (delete(constellationJoinedTargets)
          ..where((t) => t.hubKey.equals(hubKey) & t.targetId.equals(targetId)))
        .go();
  }

  /// Delete the receipt for [tileId] at [hubKey] (e.g. after a full retract).
  Future<int> deleteContribution(
    String hubKey,
    int tileId, {
    int healpixOrder = skyAtlasHealpixOrder,
  }) {
    return (delete(constellationContributions)..where(
          (c) =>
              c.hubKey.equals(hubKey) &
              c.tileId.equals(tileId) &
              c.healpixOrder.equals(healpixOrder),
        ))
        .go();
  }

  SimpleSelectStatement<
    $ConstellationContributionsTable,
    ConstellationContributionRow
  >
  _byKey(String hubKey, int tileId, int healpixOrder) {
    return select(constellationContributions)
      ..where(
        (c) =>
            c.hubKey.equals(hubKey) &
            c.tileId.equals(tileId) &
            c.healpixOrder.equals(healpixOrder),
      )
      ..limit(1);
  }

  /// Keyed update-or-insert that touches only the fields present in [patch],
  /// always refreshing [ConstellationContributions.updatedAt].
  Future<void> _upsert(
    String hubKey,
    int tileId,
    int healpixOrder,
    ConstellationContributionsCompanion patch,
  ) {
    return transaction(() async {
      final existing = await _byKey(
        hubKey,
        tileId,
        healpixOrder,
      ).getSingleOrNull();
      final stamped = patch.copyWith(updatedAt: Value(DateTime.now()));
      if (existing != null) {
        await (update(
          constellationContributions,
        )..where((c) => c.id.equals(existing.id))).write(stamped);
        return;
      }
      await into(constellationContributions).insert(
        stamped.copyWith(
          hubKey: Value(hubKey),
          tileId: Value(tileId),
          healpixOrder: Value(healpixOrder),
        ),
      );
    });
  }
}
