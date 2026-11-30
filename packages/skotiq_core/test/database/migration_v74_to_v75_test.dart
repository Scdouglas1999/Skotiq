// Schema 75: joined shared targets leave `constellation_contributions` (where
// they were rows at `tile_id = -targetId - 1`) for a table of their own. The
// service reads a migrated schema-74 database's joined targets exactly as the
// old rows read, and the tile receipts keep every value.
import 'dart:convert';

import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/src/services/constellation/constellation_hub_key.dart';
import 'package:skotiq_core/utils.dart';
import 'package:sqlite3/sqlite3.dart' as raw;

import 'generated_schemas/schema.dart';

const _hubUrl = 'https://hub.example.org/';
const _otherHub = 'https://other.example.org';

class _Seam implements SkyAtlasSeam {
  @override
  Future<Map<String, dynamic>> dispatch(Map<String, dynamic> args) async => {
    'ok': true,
  };

  @override
  Future<Map<String, dynamic>> mergeDelta(Map<String, dynamic> args) async => {
    'ok': true,
  };

  @override
  Future<Map<String, dynamic>> queryCutout(Map<String, dynamic> args) async => {
    'ok': true,
  };

  @override
  Future<Map<String, dynamic>> regionInfo(Map<String, dynamic> args) async => {
    'ok': true,
  };

  @override
  Future<Map<String, dynamic>> growth(Map<String, dynamic> args) async => {
    'ok': true,
  };
}

/// A schema-74 `constellation_contributions` row.
void _insert(
  raw.Database db, {
  required String hub,
  required int tileId,
  int order = 9,
  String? contributionId,
  int frames = 0,
  double seconds = 0,
  int? pulledFrames,
  String? sessionId,
  bool joined = false,
  String? name,
  double? ra,
  double? dec,
  int updatedAt = 1795000000,
}) {
  db.execute(
    'INSERT INTO constellation_contributions (hub_key, tile_id, '
    'healpix_order, last_contributed_at, last_contributed_label, '
    'contribution_id, contributed_frames, contributed_integration_seconds, '
    'last_pulled_frames, last_pulled_integration_seconds, last_pulled_at, '
    'session_id, joined, target_name, target_ra_deg, target_dec_deg, '
    'updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
    [
      hub,
      tileId,
      order,
      contributionId == null ? null : 1794990000,
      contributionId == null ? null : '2026-11-20T03:00:00.000',
      contributionId,
      frames,
      seconds,
      pulledFrames,
      pulledFrames == null ? null : pulledFrames * 120.0,
      pulledFrames == null ? null : 1794995000,
      sessionId,
      joined ? 1 : 0,
      name,
      ra,
      dec,
      updatedAt,
    ],
  );
}

/// The joined targets the service built from schema-74 rows, by the query the
/// old DAO ran: every joined row of [hub] at a negative tile id, in the order
/// SQLite returned them, first one of a target kept; a missing name or
/// position read as a placeholder name and 0.
List<(int, String, double, double)> _readBefore75(raw.Database db, String hub) {
  final out = <int, (int, String, double, double)>{};
  for (final row in db.select(
    'SELECT * FROM constellation_contributions WHERE hub_key = ?',
    [hub],
  )) {
    if (row['joined'] != 1) continue;
    final tile = row['tile_id'] as int;
    if (tile >= 0) continue;
    final id = -tile - 1;
    out.putIfAbsent(
      id,
      () => (
        id,
        (row['target_name'] as String?) ?? 'Target #$id',
        (row['target_ra_deg'] as double?) ?? 0.0,
        (row['target_dec_deg'] as double?) ?? 0.0,
      ),
    );
  }
  return out.values.toList();
}

void main() {
  final verifier = SchemaVerifier(GeneratedHelper());
  final hub = constellationHubKey(Uri.parse(_hubUrl));

  ConstellationService service(SkotiqDatabase db) => ConstellationService(
    atlas: SkyAtlasService(
      dao: db.skyAtlasDao,
      seam: _Seam(),
      logger: LoggingService(),
      atlasRootResolver: () async => '/tmp/constellation_v75_test',
      order: ConstellationService.defaultHealpixOrder,
    ),
    logger: LoggingService(),
    contributionsDao: db.constellationContributionsDao,
    credentialsResolver: () async => ConstellationCredentials(
      hubBaseUrl: Uri.parse(_hubUrl),
      bearerToken: 'tok',
    ),
    localTargetsResolver: () async => const [],
    clientFactory: (creds) => ConstellationClient(
      hubBaseUrl: creds.hubBaseUrl,
      bearerToken: creds.bearerToken,
      client: MockClient((_) async => http.Response(jsonEncode({}), 200)),
    ),
  );

  test('joined targets read the same, receipts keep every value', () async {
    final schema = await verifier.schemaAt(74);
    final old = schema.rawDatabase;
    _insert(
      old,
      hub: hub,
      tileId: 4242,
      contributionId: 'receipt-1',
      frames: 12,
      seconds: 1440,
      pulledFrames: 99,
      sessionId: 'session-a',
    );
    _insert(
      old,
      hub: hub,
      tileId: -8,
      joined: true,
      name: 'Orion',
      ra: 83.6,
      dec: -5.4,
    );
    _insert(old, hub: hub, tileId: -1, joined: true);
    _insert(old, hub: hub, tileId: -13, name: 'Left', ra: 1, dec: 2);
    _insert(
      old,
      hub: hub,
      tileId: -3,
      joined: true,
      name: 'M 51',
      ra: 202.5,
      dec: 47.2,
      order: 10,
    );
    _insert(
      old,
      hub: hub,
      tileId: -3,
      joined: true,
      name: 'M 51 (order 8)',
      ra: 202.4,
      dec: 47.1,
      order: 8,
    );
    _insert(old, hub: hub, tileId: 17, joined: true, name: 'not a join row');
    _insert(old, hub: _otherHub, tileId: -5, joined: true, name: 'Elsewhere');
    final expected = _readBefore75(old, hub);
    final receiptsBefore = old
        .select(
          'SELECT id, hub_key, tile_id, healpix_order, last_contributed_at, '
          'last_contributed_label, contribution_id, contributed_frames, '
          'contributed_integration_seconds, last_pulled_frames, '
          'last_pulled_integration_seconds, last_pulled_at, session_id, updated_at '
          'FROM constellation_contributions WHERE tile_id >= 0 ORDER BY id',
        )
        .map((r) => Map.of(r))
        .toList();

    final db = SkotiqDatabase.forTesting(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, db.schemaVersion);

    final svc = service(db);
    await svc.rehydrateJoined();
    expect([
      for (final t in svc.joinedTargets)
        (t.targetId, t.name, t.raDeg, t.decDeg),
    ], expected);
    expect(expected.map((t) => t.$1), [7, 2, 0]);
    expect(expected[1].$2, 'M 51 (order 8)');

    final receiptsAfter =
        (await db
                .customSelect(
                  'SELECT * FROM constellation_contributions ORDER BY id',
                )
                .get())
            .map((r) => r.data)
            .toList();
    expect(receiptsAfter, receiptsBefore);

    final elsewhere = await db.constellationContributionsDao.joinedTargets(
      _otherHub,
    );
    expect(elsewhere.map((t) => (t.targetId, t.name)), [(4, 'Elsewhere')]);
  });

  test('a target joined and left after the upgrade', () async {
    final schema = await verifier.schemaAt(74);
    final db = SkotiqDatabase.forTesting(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, db.schemaVersion);
    const orion = SharedTarget(
      targetId: 7,
      name: 'Orion',
      raDeg: 83.6,
      decDeg: -5.4,
      contributors: 3,
      integrationSeconds: 7200.0,
      activeTileId: 1234,
    );

    service(db).joinSharedTarget(orion);
    await Future<void>.delayed(Duration.zero);
    final joined = service(db);
    await joined.rehydrateJoined();
    expect(joined.joinedTargets.map((t) => t.targetId), [7]);

    joined.leaveSharedTarget(7);
    await Future<void>.delayed(Duration.zero);
    final left = service(db);
    await left.rehydrateJoined();
    expect(left.joinedTargets, isEmpty);
    expect(
      await db.customSelect('SELECT * FROM constellation_contributions').get(),
      isEmpty,
    );
  });
}
