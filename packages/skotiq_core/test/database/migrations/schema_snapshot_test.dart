// `drift_schemas/` holds one snapshot per schema version from 73 on, written
// by `dart run drift_dev schema dump lib/src/database/database.dart
// drift_schemas/`; `test/database/generated_schemas/` is generated from them
// by `dart run drift_dev schema generate drift_schemas/
// test/database/generated_schemas/`. A schema step adds the next snapshot and
// a test that upgrades the one before it.
import 'package:drift/native.dart';
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/database/database.dart';

import '../generated_schemas/schema.dart';

void main() {
  final verifier = SchemaVerifier(GeneratedHelper());

  test('the newest snapshot is the schema this build creates', () async {
    final db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    expect(GeneratedHelper.versions.last, db.schemaVersion);
    await verifier.migrateAndValidate(db, db.schemaVersion);
  });
}
