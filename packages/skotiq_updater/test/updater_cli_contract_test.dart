// The command lines the app starts the updater with and the documents it hands
// over, against test_fixtures/updater_cli/contract.json, which the updater's
// own tests read too (native/skotiq_native/updater/src/main.rs, cli_contract
// tests). The updater ships separately from the app that calls it, so these
// command lines, the file layout and the documents are a compatibility surface.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_updater/skotiq_updater.dart';

import '../../skotiq_core/test/harness/fixture.dart';

void main() {
  final contract = fixture('updater_cli/contract.json') as Map<String, dynamic>;
  final values = contract['values'] as Map<String, dynamic>;
  final relaunch = (values['relaunch'] as List).cast<String>();
  final relaunchFlags = [for (final a in relaunch) '--relaunch-arg=$a'];

  List<String> expected(String key) => [
    for (final arg in (contract[key] as List).cast<String>())
      arg.replaceAllMapped(RegExp(r'\{(\w+)\}'), (m) => values[m[1]] as String),
  ];

  test('apply', () {
    expect(
      updaterApplyArguments(
        parentPid: int.parse(values['pid'] as String),
        stagingDir: values['staging'] as String,
        installDir: values['install'] as String,
        backupDir: values['backup'] as String,
        pendingFile: values['pending'] as String,
        expectedHashesFile: values['hashes'] as String,
        relaunchFlags: relaunchFlags,
      ),
      expected('apply'),
    );
  });

  test('rollback', () {
    expect(
      updaterRollbackArguments(
        parentPid: int.parse(values['pid'] as String),
        installDir: values['install'] as String,
        backupDir: values['backup'] as String,
        pendingFile: values['pending'] as String,
        relaunchFlags: relaunchFlags,
      ),
      expected('rollback'),
    );
  }, testOn: '!windows');

  test('the expected hashes the updater verifies against', () {
    final sample =
        (contract['documents'] as Map<String, dynamic>)['expectedHashes']
            as Map<String, dynamic>;
    final files = (sample['files'] as Map).cast<String, String>();
    expect(updaterExpectedHashes(files), sample);
    expect(
      updaterExpectedHashes({
        for (final entry in files.entries)
          entry.key.replaceAll('/', r'\'): entry.value,
      }),
      sample,
    );
  });

  test('the restore point the app looks for', () {
    final layout = contract['layout'] as Map<String, dynamic>;
    expect(updaterRollbackLogFile, layout['rollbackLogFile']);
  });
}
