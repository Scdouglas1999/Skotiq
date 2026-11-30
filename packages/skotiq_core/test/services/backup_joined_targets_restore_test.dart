// A backup written before schema 75 holds joined shared targets as
// `constellation_contributions` rows at `tile_id = -targetId - 1`. Restored,
// they come back as joined targets, as the schema-75 upgrade moves them.
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/services.dart';

import 'backup_restore_support.dart';

const _columns = [
  'id', 'hub_key', 'tile_id', 'healpix_order', 'last_contributed_at',
  'last_contributed_label', 'contribution_id', 'contributed_frames',
  'contributed_integration_seconds', 'last_pulled_frames',
  'last_pulled_integration_seconds', 'last_pulled_at', 'session_id', 'joined',
  'target_name', 'target_ra_deg', 'target_dec_deg', 'updated_at', //
];

const _hub = 'https://hub.example.org';

const _rows = [
  [
    1,
    _hub,
    4242,
    9,
    1794990000,
    '2026-11-20T03:00:00.000',
    'receipt-1',
    12,
    1440.0,
    99,
    11880.0,
    1794995000,
    null,
    0,
    null,
    null,
    null,
    1795000000,
  ],
  [
    2,
    _hub,
    -8,
    9,
    null,
    null,
    null,
    0,
    0.0,
    null,
    null,
    null,
    null,
    1,
    'Orion',
    83.6,
    -5.4,
    1795000100,
  ],
  [
    3,
    _hub,
    -13,
    9,
    null,
    null,
    null,
    0,
    0.0,
    null,
    null,
    null,
    null,
    0,
    'Left',
    1.0,
    2.0,
    1795000200,
  ],
  [
    4,
    _hub,
    -1,
    9,
    null,
    null,
    null,
    0,
    0.0,
    null,
    null,
    null,
    null,
    true,
    null,
    null,
    null,
    1795000300,
  ],
];

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('skotiq_joined_restore_');
    addTearDown(() => dir.delete(recursive: true));
  });

  Future<String> schema74Backup() async {
    final file = File('${dir.path}/v74.skbackup');
    await file.writeAsString(
      jsonEncode({
        'version': '3.1',
        'schemaVersion': 74,
        'createdAt': '2026-11-29T12:00:00.000Z',
        'settings': <String, String>{},
        'tables': {
          'constellation_contributions': {'columns': _columns, 'rows': _rows},
        },
      }),
    );
    return file.path;
  }

  Future<void> expectMoved(SkotiqDatabase db) async {
    final dao = db.constellationContributionsDao;
    final receipts = await dao.getAllForHub(_hub);
    expect(receipts.map((r) => (r.tileId, r.contributionId)), [
      (4242, 'receipt-1'),
    ]);
    final joined = await dao.joinedTargets(_hub);
    expect(joined.map((t) => (t.targetId, t.name, t.raDeg, t.decDeg)), [
      (7, 'Orion', 83.6, -5.4),
      (0, null, null, null),
    ]);
  }

  test('a merge brings the joined targets back as joined targets', () async {
    final db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final result = await BackupService(
      database: db,
      logger: testLogger(dir),
      backupDirectoryProvider: () async => Directory('${dir.path}/backups'),
    ).restoreBackup(filePath: await schema74Backup());
    expect(result.success, isTrue, reason: result.errorMessage);
    await expectMoved(db);
  });

  test('a replace brings the joined targets back as joined targets', () async {
    final db = await replacedDatabase(
      dir,
      await schema74Backup(),
      testLogger(dir),
    );
    addTearDown(db.close);
    await expectMoved(db);
  });

  test('a backup file a schema-74 build wrote, line by line', () async {
    final source = SkotiqDatabase.forTesting(
      NativeDatabase(File('${dir.path}/source.db')),
    );
    await source.constellationContributionsDao.upsertContribution(
      _hub,
      4242,
      contributionId: 'receipt-1',
    );
    final written = '${dir.path}/written.skbackup';
    final made = await BackupService(
      database: source,
      logger: testLogger(dir),
      backupDirectoryProvider: () async => dir,
    ).createBackup(customPath: written);
    expect(made.success, isTrue, reason: made.errorMessage);
    await source.close();

    final out = <String>[];
    var replacing = false;
    for (final line in File(written).readAsLinesSync()) {
      if (line.startsWith('"constellation_contributions":{"columns":')) {
        replacing = true;
        out.add(
          '"constellation_contributions":{"columns":${jsonEncode(_columns)},'
          '"rows":[',
        );
        out.add(_rows.map(jsonEncode).join(',\n'));
        continue;
      }
      if (replacing) {
        if (!line.startsWith(']')) continue;
        replacing = false;
      }
      out.add(
        out.isEmpty
            ? line.replaceFirst(
                RegExp(r'"schemaVersion":\d+'),
                '"schemaVersion":74',
              )
            : line,
      );
    }
    final old = File('${dir.path}/v74-lines.skbackup')
      ..writeAsStringSync(out.join('\n'));
    expect(old.readAsStringSync(), contains('"layout":"lines"'));
    expect(old.readAsStringSync(), contains('"schemaVersion":74'));

    final db = await replacedDatabase(dir, old.path, testLogger(dir));
    addTearDown(db.close);
    await expectMoved(db);
  });
}
