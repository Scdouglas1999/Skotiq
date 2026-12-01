import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../support/tool_harness.dart';

/// Self-test for tools/production/bridge_boundary_audit.dart.
///
/// Builds synthetic workspaces in a temp dir and asserts the audit:
///  - exempts skotiq_core / skotiq_bridge,
///  - flags an un-whitelisted importer as a violation,
///  - honours a marked import whose id is whitelisted, wherever the file is,
///  - reports unused whitelist ids, unknown ids and unmarked imports,
///  - extracts `show` and prefixed (`as`) symbols.
void main() {
  test('bridge boundary audit', () async {
    final script = File(toolPath('bridge_boundary_audit'));
    if (!script.existsSync()) {
      throw StateError('Bridge boundary audit not found: ${script.path}');
    }

    final temp = await Directory.systemTemp.createTemp(
      'skotiq_bridge_boundary_audit_self_test_',
    );
    copyAuditScope(temp);
    try {
      // --- Passing fixture: only allowed packages import the bridge. ---
      await writeFile(
        temp,
        'packages/skotiq_core/lib/src/backend/ffi_backend.dart',
        "import 'package:skotiq_bridge/skotiq_bridge.dart';\n",
      );
      await writeFile(
        temp,
        'packages/skotiq_bridge/lib/skotiq_bridge.dart',
        'class NativeBridge {}\n',
      );
      // A bridge-importing app/test file that must be ignored (under test/).
      await writeFile(
        temp,
        'apps/desktop/test/some_test.dart',
        "import 'package:skotiq_bridge/skotiq_bridge.dart';\n",
      );

      await _runAudit(script, temp);
      var report = _readJson(temp);
      expect(
        report['passed'] == true,
        isTrue,
        reason: 'allowed-only fixture should pass',
      );
      expect(
        report['violationCount'] == 0,
        isTrue,
        reason: 'allowed-only fixture should have no violations',
      );
      expect(
        report['importerCount'] == 0,
        isTrue,
        reason:
            'core/bridge/test importers must be exempt from the importer list',
      );

      // --- Failing fixture: a UI file imports the bridge, not whitelisted. ---
      await writeFile(
        temp,
        'packages/skotiq_app/lib/screens/stack_result/stack_result_screen.dart',
        "import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;\n"
            'void build() { bridge.apiAutoStretchImage(); }\n',
      );
      // A UI file using `show` for a single data type.
      await writeFile(
        temp,
        'packages/skotiq_app/lib/widgets/guide_health_card.dart',
        "import 'package:skotiq_bridge/skotiq_bridge.dart' show Phd2State;\n"
            'Phd2State? state;\n',
      );

      final failing = await _runAudit(script, temp, allowFailure: true);
      expect(
        failing.exitCode == 1,
        isTrue,
        reason: 'un-whitelisted importer should fail',
      );
      report = _readJson(temp);
      expect(
        report['passed'] == false,
        isTrue,
        reason: 'failing report should not pass',
      );
      expect(
        report['violationCount'] == 2,
        isTrue,
        reason: 'should report two violations',
      );
      final violations = (report['violations'] as List).cast<Map>();
      final byFile = {for (final v in violations) v['file'] as String: v};
      expect(
        byFile.containsKey(
          'packages/skotiq_app/lib/screens/stack_result/stack_result_screen.dart',
        ),
        isTrue,
        reason: 'stack_result_screen should be a violation',
      );
      final stackSymbols =
          (byFile['packages/skotiq_app/lib/screens/stack_result/stack_result_screen.dart']!['symbols']
                  as List)
              .cast<String>();
      expect(
        stackSymbols.contains('bridge.apiAutoStretchImage'),
        isTrue,
        reason:
            'prefixed function symbol should be extracted, got $stackSymbols',
      );
      final guideSymbols =
          (byFile['packages/skotiq_app/lib/widgets/guide_health_card.dart']!['symbols']
                  as List)
              .cast<String>();
      expect(
        guideSymbols.contains('Phd2State'),
        isTrue,
        reason: 'show symbol should be extracted, got $guideSymbols',
      );

      // --- Whitelist honoured: mark the guide_health_card import and list
      // its id. The exception is attached to the import, not the path. ---
      await writeFile(
        temp,
        'packages/skotiq_app/lib/widgets/guide_health_card.dart',
        '// bridge-boundary: guide_health\n'
            "import 'package:skotiq_bridge/skotiq_bridge.dart' show Phd2State;\n"
            'Phd2State? state;\n',
      );
      await writeFile(temp, 'wl.json', '''
  {
    "allow": [
      {"id": "guide_health", "reason": "thin UI data type"},
      {"id": "nobody_uses_this", "reason": "left behind"}
    ]
  }
  ''');
      final withWhitelist = await _runAudit(
        script,
        temp,
        allowFailure: true,
        extraArgs: ['--whitelist', 'wl.json'],
      );
      // stack_result still violates, so exit is still 1.
      expect(
        withWhitelist.exitCode == 1,
        isTrue,
        reason: 'remaining un-whitelisted importer should still fail',
      );
      report = _readJson(temp);
      expect(
        report['violationCount'] == 1,
        isTrue,
        reason: 'whitelisted file should drop out of violations',
      );
      expect(
        report['whitelistedCount'] == 1,
        isTrue,
        reason: 'whitelisted file should be counted as an exception',
      );

      expect(
        (report['unusedWhitelistIds'] as List).single == 'nobody_uses_this',
        isTrue,
        reason: 'an id no import carries should be reported as prunable',
      );

      // --- Moving the marked file keeps its exception with no whitelist
      // edit. ---
      final moved = File(
        '${temp.path}/packages/skotiq_app/lib/widgets/guide_health_card.dart',
      );
      await writeFile(
        temp,
        'packages/skotiq_ui/lib/src/guide/health_card.dart',
        moved.readAsStringSync(),
      );
      moved.deleteSync();
      await _runAudit(
        script,
        temp,
        allowFailure: true,
        extraArgs: ['--whitelist', 'wl.json'],
      );
      report = _readJson(temp);
      expect(
        report['violationCount'] == 1 && report['whitelistedCount'] == 1,
        isTrue,
        reason: 'a moved file should keep its exception',
      );

      // --- A marker with an id the whitelist does not hold is a violation,
      // and so is a second, unmarked bridge import in a marked file. ---
      await writeFile(
        temp,
        'packages/skotiq_ui/lib/src/guide/health_card.dart',
        '// bridge-boundary: guide_health\n'
            "import 'package:skotiq_bridge/skotiq_bridge.dart' show Phd2State;\n"
            "import 'package:skotiq_bridge/src/api.dart' as api;\n",
      );
      await writeFile(
        temp,
        'packages/skotiq_app/lib/widgets/other_card.dart',
        '// bridge-boundary: not_reviewed\n'
            "import 'package:skotiq_bridge/skotiq_bridge.dart' show Phd2State;\n",
      );
      await _runAudit(
        script,
        temp,
        allowFailure: true,
        extraArgs: ['--whitelist', 'wl.json'],
      );
      report = _readJson(temp);
      expect(
        report['violationCount'] == 3 && report['whitelistedCount'] == 0,
        isTrue,
        reason: 'unknown ids and unmarked imports should be violations',
      );

      stdout.writeln('Bridge boundary audit self-test passed.');
    } finally {
      await temp.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}

Future<ProcessResult> _runAudit(
  File script,
  Directory root, {
  bool allowFailure = false,
  List<String> extraArgs = const [],
}) async {
  final result = await Process.run(
    'dart',
    [script.path, '--root', root.path, ...extraArgs],
    workingDirectory: root.path,
    runInShell: Platform.isWindows,
  );
  if (!allowFailure && result.exitCode != 0) {
    throw StateError(
      '${script.path} failed with exit ${result.exitCode}\n'
      'stdout:\n${result.stdout}\n'
      'stderr:\n${result.stderr}',
    );
  }
  return result;
}

Map<String, dynamic> _readJson(Directory root) {
  final file = File(
    '${root.path}/docs/production-readiness/bridge-boundary.json',
  );
  if (!file.existsSync()) {
    throw StateError('Expected report was not written: ${file.path}');
  }
  return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
}
