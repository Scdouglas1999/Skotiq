// A backup made before saved sequences' quality stops became notices (schema
// 61, 8.0.0) comes back the way an upgrade from its day would leave it; one
// made after keeps a pause the operator chose. A backup that says neither
// its schema nor the app that made it is treated as older.
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/services.dart';

import 'backup_restore_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('skotiq_quality_restore_');
    addTearDown(() => dir.delete(recursive: true));
  });

  /// A backup holding one Recovery node that pauses the run on soft stars,
  /// with its head saying [schemaVersion] and [appVersion] (null: left out).
  Future<String> backup({int? schemaVersion, String? appVersion}) async {
    final source = SkotiqDatabase.forTesting(
      NativeDatabase(File('${dir.path}/source.db')),
    );
    await source.customStatement(
      'INSERT INTO sequences (id, name, is_template) VALUES (1, ?, 0)',
      ['Night'],
    );
    await source.customStatement(
      'INSERT INTO sequence_nodes '
      '(node_id, sequence_id, node_type, specific_type, name, properties, '
      'order_index) VALUES (?, 1, ?, ?, ?, ?, 0)',
      [
        'hfr-pause',
        'logic',
        'Recovery',
        'Soft stars',
        jsonEncode({'triggerType': 'hfrDegraded', 'recoveryAction': 'pause'}),
      ],
    );
    final path = '${dir.path}/night.skbackup';
    final made = await BackupService(
      database: source,
      logger: testLogger(dir),
      backupDirectoryProvider: () async => dir,
      appVersion: '9.6.0',
    ).createBackup(customPath: path);
    expect(made.success, isTrue, reason: made.errorMessage);
    await source.close();

    final file = File(path);
    final lines = await file.readAsLines();
    final head = lines.first;
    final current = RegExp(r'"schemaVersion":\d+,?').firstMatch(head)!;
    var edited = head.replaceFirst(
      current.group(0)!,
      schemaVersion == null ? '' : '"schemaVersion":$schemaVersion,',
    );
    edited = edited.replaceFirst(
      '"appVersion":"9.6.0",',
      appVersion == null ? '' : '"appVersion":"$appVersion",',
    );
    await file.writeAsString([edited, ...lines.skip(1)].join('\n'));
    return path;
  }

  Future<String> restoredAction(String path) async {
    final restored = await replacedDatabase(dir, path, testLogger(dir));
    addTearDown(restored.close);
    final row = await restored
        .customSelect(
          "SELECT properties FROM sequence_nodes WHERE node_id = 'hfr-pause'",
        )
        .getSingle();
    return (jsonDecode(row.read<String>('properties'))
            as Map<String, dynamic>)['recoveryAction']
        as String;
  }

  test('a backup of schema 60 comes back with the stop as a notice', () async {
    expect(await restoredAction(await backup(schemaVersion: 60)), 'notify');
  });

  test('a backup of schema 61 keeps the pause', () async {
    expect(await restoredAction(await backup(schemaVersion: 61)), 'pause');
  });

  test('an undated backup of a 7.x app comes back with a notice', () async {
    expect(await restoredAction(await backup(appVersion: '7.1.0')), 'notify');
  });

  test('an undated backup of an 8.x app keeps the pause', () async {
    expect(await restoredAction(await backup(appVersion: '8.2.0')), 'pause');
  });

  test('a backup that names neither comes back with a notice', () async {
    expect(await restoredAction(await backup()), 'notify');
  });

  test('a merge restore holds the added sequence to the same rule', () async {
    final path = await backup(appVersion: '7.1.0');
    final live = SkotiqDatabase.forTesting(NativeDatabase.memory());
    addTearDown(live.close);
    final result = await BackupService(
      database: live,
      logger: testLogger(dir),
      backupDirectoryProvider: () async => dir,
    ).restoreBackup(filePath: path);
    expect(result.success, isTrue, reason: result.errorMessage);
    final row = await live
        .customSelect(
          "SELECT properties FROM sequence_nodes WHERE node_id = 'hfr-pause'",
        )
        .getSingle();
    expect(
      (jsonDecode(row.read<String>('properties'))
          as Map<String, dynamic>)['recoveryAction'],
      'notify',
    );
  });
}
