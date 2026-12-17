// Schema 81: Blind solve means "blind backup allowed" and is on by default. A
// row the install seed wrote is not a choice and takes the new default; a row
// the operator changed is kept.
import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/database/database.dart';

import 'generated_schemas/schema.dart';

void main() {
  final verifier = SchemaVerifier(GeneratedHelper());

  /// The rows around `blind_solve` as the seed wrote them on this machine's
  /// install: ids 22 to 26, all at the same second.
  const seededAt = 1787074082;

  Future<SkotiqDatabase> upgradeV80({
    required String blindSolve,
    required int blindSolveUpdatedAt,
  }) async {
    final schema = await verifier.schemaAt(80);
    for (final (id, key, value, at) in [
      (22, 'plate_solve_timeout', '60', seededAt),
      (23, 'plate_solve_search_radius', '30.0', seededAt),
      (24, 'blind_solve', blindSolve, blindSolveUpdatedAt),
      (25, 'centering_sync_mount', 'true', seededAt),
      (26, 'phd2_path', '', seededAt),
    ]) {
      schema.rawDatabase.execute(
        'INSERT INTO app_settings (id, key, value, updated_at) '
        'VALUES (?, ?, ?, ?)',
        [id, key, value, at],
      );
    }
    final db = SkotiqDatabase.forTesting(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, db.schemaVersion);
    return db;
  }

  Future<String?> blindSolve(SkotiqDatabase db) async =>
      (await db
              .customSelect(
                'SELECT value FROM app_settings WHERE key = ?',
                variables: [Variable.withString('blind_solve')],
              )
              .getSingleOrNull())
          ?.read<String>('value');

  test('a false the install seed wrote becomes the new default, on', () async {
    final db = await upgradeV80(
      blindSolve: 'false',
      blindSolveUpdatedAt: seededAt,
    );
    expect(await blindSolve(db), 'true');
  });

  test('a false the operator set after install is kept', () async {
    final db = await upgradeV80(
      blindSolve: 'false',
      blindSolveUpdatedAt: seededAt + 86400,
    );
    expect(await blindSolve(db), 'false');
  });

  test('a true is kept', () async {
    final db = await upgradeV80(
      blindSolve: 'true',
      blindSolveUpdatedAt: seededAt + 86400,
    );
    expect(await blindSolve(db), 'true');
  });

  test('a fresh database starts with Blind solve on', () async {
    final db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    expect(await blindSolve(db), 'true');
  });
}
