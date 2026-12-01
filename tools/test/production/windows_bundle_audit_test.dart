import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../support/tool_harness.dart';

void main() {
  test('windows bundle audit', () async {
    final script = File(toolPath('windows_bundle_audit'));
    if (!script.existsSync()) {
      throw StateError('Windows bundle audit not found: ${script.path}');
    }

    final temp = await Directory.systemTemp.createTemp(
      'skotiq_windows_bundle_audit_self_test_',
    );
    try {
      final missingBundle = await _runAudit(
        script,
        temp,
        '${temp.path}/missing-bundle',
        allowFailure: true,
      );
      expect(
        missingBundle.exitCode == 2,
        isTrue,
        reason: 'missing bundle fixture should exit 2',
      );
      final missingBundleReport = _readJson(
        temp,
        'docs/production-readiness/windows-bundle-audit.json',
      );
      expect(
        missingBundleReport['passed'] == false &&
            missingBundleReport['bundleExists'] == false,
        isTrue,
        reason:
            'missing bundle fixture should replace stale evidence with a failure report',
      );
      expect(
        missingBundleReport['missingRequiredFileCount'] ==
            _requiredFiles.length,
        isTrue,
        reason: 'missing bundle report should list every required artifact',
      );

      final passingBundle = Directory('${temp.path}/passing-bundle');
      await _writePassingBundle(passingBundle);
      await _runAudit(script, temp, passingBundle.path);
      final passing = _readJson(
        temp,
        'docs/production-readiness/windows-bundle-audit.json',
      );
      expect(
        passing['passed'] == true,
        isTrue,
        reason: 'passing fixture should pass',
      );
      expect(
        passing['missingRequiredFileCount'] == 0,
        isTrue,
        reason: 'passing fixture should have all required files',
      );
      expect(
        passing['disallowedFileCount'] == 0,
        isTrue,
        reason: 'passing fixture should have no disallowed files',
      );

      final failingBundle = Directory('${temp.path}/failing-bundle');
      await _writeFailingBundle(failingBundle);
      final failingResult = await _runAudit(
        script,
        temp,
        failingBundle.path,
        allowFailure: true,
      );
      expect(
        failingResult.exitCode == 1,
        isTrue,
        reason: 'failing fixture should fail',
      );
      final failing = _readJson(
        temp,
        'docs/production-readiness/windows-bundle-audit.json',
      );
      expect(
        failing['passed'] == false,
        isTrue,
        reason: 'failing report should not pass',
      );
      final missing = failing['missingRequiredFiles'] as List? ?? const [];
      final disallowed = failing['disallowedFiles'] as List? ?? const [];
      expect(
        missing.contains('sqlite3.dll') &&
            missing.contains('skotiq_bridge.dll (empty)'),
        isTrue,
        reason:
            'failing fixture should identify missing and empty required files',
      );
      expect(
        disallowed.contains('skotiq.pdb') &&
            disallowed.contains('data/flutter_assets/test/fixture.txt'),
        isTrue,
        reason: 'failing fixture should identify disallowed files and segments',
      );

      stdout.writeln('Windows bundle audit self-test passed.');
    } finally {
      await temp.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}

Future<void> _writePassingBundle(Directory bundle) async {
  if (bundle.existsSync()) {
    await bundle.delete(recursive: true);
  }

  for (final path in _requiredFiles) {
    await writeFile(bundle, path, 'fixture');
  }
}

Future<void> _writeFailingBundle(Directory bundle) async {
  await _writePassingBundle(bundle);
  await File('${bundle.path}/sqlite3.dll').delete();
  await File('${bundle.path}/skotiq_bridge.dll').writeAsString('');
  await writeFile(bundle, 'skotiq.pdb', 'debug symbols');
  await writeFile(
    bundle,
    'data/flutter_assets/test/fixture.txt',
    'test fixture',
  );
}

Future<ProcessResult> _runAudit(
  File script,
  Directory root,
  String bundlePath, {
  bool allowFailure = false,
}) async {
  final result = await Process.run(
    'dart',
    [script.path, bundlePath],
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

Map<String, dynamic> _readJson(Directory root, String relativePath) {
  final file = File('${root.path}/$relativePath');
  if (!file.existsSync()) {
    throw StateError('Expected report was not written: ${file.path}');
  }
  return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
}

const _requiredFiles = <String>[
  'skotiq.exe',
  'skotiq_bridge.dll',
  'flutter_windows.dll',
  'sqlite3.dll',
  'libraw.dll',
  'libwebrtc.dll',
  'data/app.so',
  'data/icudtl.dat',
  'data/flutter_assets/AssetManifest.bin',
  'data/flutter_assets/FontManifest.json',
  'data/flutter_assets/NativeAssetsManifest.json',
  'data/flutter_assets/web_dashboard/index.html',
  'data/flutter_assets/web_dashboard/css/dashboard.css',
  'data/flutter_assets/web_dashboard/js/api.js',
  'data/flutter_assets/web_dashboard/js/app.js',
  'data/flutter_assets/web_common/client.js',
  'data/flutter_assets/web_common/tokens.css',
];
