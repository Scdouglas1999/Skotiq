import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../support/tool_harness.dart';

void main() {
  test('oversized file audit', () async {
    final script = File(toolPath('oversized_file_audit'));
    if (!script.existsSync()) {
      throw StateError('Oversized file audit script not found: ${script.path}');
    }

    final temp = await Directory.systemTemp.createTemp(
      'skotiq_oversized_file_audit_self_test_',
    );
    copyAuditScope(temp);
    try {
      await _writeFixture(temp);

      final jsonPath =
          '${temp.path}/docs/production-readiness/oversized-file-audit.json';
      final markdownPath =
          '${temp.path}/docs/production-readiness/oversized-file-audit.md';
      final result = await Process.run(
        'dart',
        [
          script.path,
          '--root',
          temp.path,
          '--warning-lines',
          '5',
          '--critical-lines',
          '8',
          '--json-out',
          jsonPath,
          '--md-out',
          markdownPath,
        ],
        workingDirectory: repoRoot,
        runInShell: Platform.isWindows,
      );
      expect(
        result.exitCode == 0,
        isTrue,
        reason: 'audit should pass without fail flag',
      );

      final report =
          jsonDecode(File(jsonPath).readAsStringSync()) as Map<String, dynamic>;
      expect(
        report['scannedFileCount'] == 5,
        isTrue,
        reason: 'should scan 5 hand-authored files',
      );
      expect(
        report['warningFileCount'] == 3,
        isTrue,
        reason: 'should report 3 warning files',
      );
      expect(
        report['criticalFileCount'] == 1,
        isTrue,
        reason: 'should report 1 critical file',
      );
      expect(
        report['prioritySplitCandidateCount'] == 1,
        isTrue,
        reason: 'should report 1 priority split candidate',
      );
      expect(
        report['modularizedSourceFamilyCount'] == 1,
        isTrue,
        reason: 'should report 1 modularized source family',
      );

      final criticalFiles = (report['criticalFiles'] as List)
          .cast<Map<String, dynamic>>();
      expect(
        criticalFiles.single['path'] ==
            'packages/example/lib/src/critical_file.dart',
        isTrue,
        reason: 'critical file path should be normalized relative path',
      );

      final largestFiles = (report['largestFiles'] as List)
          .cast<Map<String, dynamic>>();
      expect(
        largestFiles.every(
          (entry) =>
              !entry['path'].toString().contains('.g.dart') &&
              !entry['path'].toString().contains('vendor') &&
              !entry['path'].toString().contains('generated_bridge_api'),
        ),
        isTrue,
        reason:
            'generated-header, generated-name, and vendor files should be excluded',
      );
      final priorityCandidates = (report['prioritySplitCandidates'] as List)
          .cast<Map<String, dynamic>>();
      expect(
        priorityCandidates.single['path'] ==
                'packages/skotiq_remote_protocol/lib/src/web_server.dart' &&
            priorityCandidates.single['reason'].toString().contains('WebRTC'),
        isTrue,
        reason:
            'priority split candidates should preserve backend split rationale',
      );
      final modularizedFamilies = (report['modularizedSourceFamilies'] as List)
          .cast<Map<String, dynamic>>();
      expect(
        modularizedFamilies.single['path'] ==
                'packages/skotiq_core/lib/src/backend/network_backend.dart' &&
            modularizedFamilies.single['reason'].toString().contains(
              'transport',
            ),
        isTrue,
        reason: 'modularized source families should preserve facade rationale',
      );

      final failing = await Process.run(
        'dart',
        [
          script.path,
          '--root',
          temp.path,
          '--warning-lines',
          '5',
          '--critical-lines',
          '8',
          '--json-out',
          jsonPath,
          '--md-out',
          markdownPath,
          '--fail-on-critical',
        ],
        workingDirectory: repoRoot,
        runInShell: Platform.isWindows,
      );
      expect(
        failing.exitCode != 0,
        isTrue,
        reason:
            'audit should fail with --fail-on-critical when critical files exist',
      );

      stdout.writeln('Oversized file audit self-test passed.');
    } finally {
      await temp.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}

Future<void> _writeFixture(Directory root) async {
  await _writeLines(root, 'packages/example/lib/src/small.dart', 3);
  await _writeLines(root, 'packages/example/lib/src/warning_file.dart', 5);
  await _writeLines(root, 'packages/example/lib/src/critical_file.dart', 8);
  await _writeLines(
    root,
    'packages/skotiq_core/lib/src/backend/network_backend.dart',
    6,
  );
  await _writeLines(
    root,
    'packages/skotiq_remote_protocol/lib/src/web_server.dart',
    6,
  );
  await _writeLines(root, 'packages/example/lib/src/critical_file.g.dart', 20);
  await _writeLines(
    root,
    'packages/example/lib/vendor/critical_vendor.dart',
    20,
  );
  await writeFile(
    root,
    'packages/example/lib/src/generated_bridge_api.dart',
    '''
// This file is automatically generated, so please do not edit it.
// @generated by `flutter_rust_bridge`@ 2.11.1.

${List.generate(20, (index) => 'void generated$index() {}').join('\n')}
''',
  );
}

Future<void> _writeLines(
  Directory root,
  String relativePath,
  int lineCount,
) async {
  final file = File('${root.path}/$relativePath');
  await file.parent.create(recursive: true);
  await file.writeAsString(
    List.generate(lineCount, (index) => 'void f$index() {}').join('\n'),
  );
}
