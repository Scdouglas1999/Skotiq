// Schema 79: the Guiding page's old dither and settle rows are dropped. The
// RA-only row and the sequencer's dither rows, which runs read, stay.
import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/database/database.dart';

import 'generated_schemas/schema.dart';

void main() {
  final verifier = SchemaVerifier(GeneratedHelper());

  const kept = {
    'dither_ra_only': 'true',
    'sequencer_dither_settle_pixels': '0.8',
    'sequencer_dither_settle_time': '20.0',
    'sequencer_dither_settle_timeout': '90.0',
  };
  const dropped = {
    'dither_scale': 'Large',
    'settle_threshold': '2.5',
    'settle_timeout': '61',
    'settle_time': '11',
  };

  Future<SkotiqDatabase> upgradeV78() async {
    final schema = await verifier.schemaAt(78);
    for (final MapEntry(:key, :value) in {...kept, ...dropped}.entries) {
      schema.rawDatabase.execute(
        'INSERT INTO app_settings (key, value) VALUES (?, ?)',
        [key, value],
      );
    }
    final db = SkotiqDatabase.forTesting(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, db.schemaVersion);
    return db;
  }

  Future<String?> row(SkotiqDatabase db, String key) async =>
      (await db
              .customSelect(
                'SELECT value FROM app_settings WHERE key = ?',
                variables: [Variable.withString(key)],
              )
              .getSingleOrNull())
          ?.read<String>('value');

  test('the old dither and settle rows are dropped', () async {
    final db = await upgradeV78();
    for (final key in dropped.keys) {
      expect(await row(db, key), isNull, reason: key);
    }
  });

  test('the RA-only row and the sequencer dither rows stay', () async {
    final db = await upgradeV78();
    for (final MapEntry(:key, :value) in kept.entries) {
      expect(await row(db, key), value, reason: key);
    }
  });

  test('a fresh database never has the dropped rows', () async {
    final db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final rows = await db.settingsDao.getAllSettings();
    expect(rows, isNotEmpty);
    for (final key in dropped.keys) {
      expect(rows, isNot(contains(key)));
    }
  });
}
