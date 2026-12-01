import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../support/tool_harness.dart';

/// Self-test for tools/production/version_consistency_audit.dart.
///
/// Exercises the gate against temporary fixtures: it must pass when the
/// version sources (version.yaml, desktop pubspec, mobile pubspec,
/// installer.iss) and the OTA builder all agree, and fail closed (exit 1) when
/// versions disagree, when build numbers disagree, or when the OTA builder
/// stops sourcing its version from version.yaml.
void main() {
  test('version consistency audit', () async {
    final script = File(toolPath('version_consistency_audit'));
    if (!script.existsSync()) {
      throw StateError('Version consistency audit not found: ${script.path}');
    }

    final temp = await Directory.systemTemp.createTemp(
      'skotiq_version_consistency_audit_self_test_',
    );
    try {
      // --- Aligned: all three sources + OTA builder agree on 5.0.0 / build 23.
      await _writeFixture(
        temp,
        versionYamlVersion: '5.0.0',
        versionYamlBuild: 23,
        desktopVersion: '5.0.0+23',
        mobileVersion: '5.0.0+23',
        otaReadsVersionYaml: true,
      );
      final aligned = await _runAudit(temp, jsonOut: 'report.json');
      expect(
        aligned.exitCode == 0,
        isTrue,
        reason:
            'aligned fixture should pass (exit 0), got ${aligned.exitCode}\n'
            '${aligned.stdout}\n${aligned.stderr}',
      );
      final alignedReport = _readJson(temp, 'report.json');
      expect(
        alignedReport['passed'] == true,
        isTrue,
        reason: 'aligned report should pass',
      );
      expect(
        alignedReport['issueCount'] == 0,
        isTrue,
        reason: 'aligned report should have no issues',
      );
      expect(
        (alignedReport['distinctVersions'] as List).length == 1,
        isTrue,
        reason: 'aligned report should collapse to a single distinct version',
      );

      // --- Version-string disagreement: mobile lags behind.
      await _writeFixture(
        temp,
        versionYamlVersion: '5.0.0',
        versionYamlBuild: 23,
        desktopVersion: '5.0.0+23',
        mobileVersion: '4.3.0+22',
        otaReadsVersionYaml: true,
      );
      final versionMismatch = await _runAudit(
        temp,
        jsonOut: 'report.json',
        allowFailure: true,
      );
      expect(
        versionMismatch.exitCode == 1,
        isTrue,
        reason:
            'version mismatch should fail (exit 1), got ${versionMismatch.exitCode}',
      );
      final versionReport = _readJson(temp, 'report.json');
      expect(
        versionReport['passed'] == false,
        isTrue,
        reason: 'mismatch report should fail',
      );
      expect(
        (versionReport['issues'] as List)
            .join('\n')
            .contains('Version strings disagree'),
        isTrue,
        reason: 'mismatch report should surface the version-disagreement issue',
      );

      // --- Build-number disagreement (versions match, builds differ).
      await _writeFixture(
        temp,
        versionYamlVersion: '5.0.0',
        versionYamlBuild: 21,
        desktopVersion: '5.0.0+23',
        mobileVersion: '5.0.0+22',
        otaReadsVersionYaml: true,
      );
      final buildMismatch = await _runAudit(
        temp,
        jsonOut: 'report.json',
        allowFailure: true,
      );
      expect(
        buildMismatch.exitCode == 1,
        isTrue,
        reason:
            'build-number mismatch should fail (exit 1), got ${buildMismatch.exitCode}',
      );
      final buildReport = _readJson(temp, 'report.json');
      expect(
        (buildReport['issues'] as List)
            .join('\n')
            .contains('Build numbers disagree'),
        isTrue,
        reason:
            'build mismatch report should surface the build-disagreement issue',
      );

      // --- OTA builder no longer derives its version from version.yaml.
      await _writeFixture(
        temp,
        versionYamlVersion: '5.0.0',
        versionYamlBuild: 23,
        desktopVersion: '5.0.0+23',
        mobileVersion: '5.0.0+23',
        otaReadsVersionYaml: false,
      );
      final otaDrift = await _runAudit(
        temp,
        jsonOut: 'report.json',
        allowFailure: true,
      );
      expect(
        otaDrift.exitCode == 1,
        isTrue,
        reason:
            'OTA version-source drift should fail (exit 1), got ${otaDrift.exitCode}',
      );
      final otaReport = _readJson(temp, 'report.json');
      expect(
        (otaReport['issues'] as List)
            .join('\n')
            .contains('no longer derives its version from version.yaml'),
        isTrue,
        reason: 'OTA drift report should surface the version-source issue',
      );

      // --- The installer still names the previous release.
      await _writeFixture(
        temp,
        versionYamlVersion: '5.0.0',
        versionYamlBuild: 23,
        desktopVersion: '5.0.0+23',
        mobileVersion: '5.0.0+23',
        installerVersion: '4.3.0',
        otaReadsVersionYaml: true,
      );
      final installerDrift = await _runAudit(
        temp,
        jsonOut: 'report.json',
        allowFailure: true,
      );
      expect(
        installerDrift.exitCode == 1,
        isTrue,
        reason:
            'installer version drift should fail (exit 1), got '
            '${installerDrift.exitCode}',
      );
      expect(
        (_readJson(temp, 'report.json')['issues'] as List)
            .join('\n')
            .contains('installer.iss=4.3.0'),
        isTrue,
        reason: 'installer drift report should name the installer version',
      );

      // --- The release a linked client compares still names the previous one.
      await _writeFixture(
        temp,
        versionYamlVersion: '5.0.0',
        versionYamlBuild: 23,
        desktopVersion: '5.0.0+23',
        mobileVersion: '5.0.0+23',
        linkRelease: '4.3.0',
        otaReadsVersionYaml: true,
      );
      final linkDrift = await _runAudit(
        temp,
        jsonOut: 'report.json',
        allowFailure: true,
      );
      expect(
        linkDrift.exitCode == 1,
        isTrue,
        reason:
            'link release drift should fail (exit 1), got ${linkDrift.exitCode}',
      );
      expect(
        (_readJson(temp, 'report.json')['issues'] as List)
            .join('\n')
            .contains('link_version.dart=4.3.0'),
        isTrue,
        reason: 'link release drift report should name the link release',
      );

      stdout.writeln('Version consistency audit self-test passed.');
    } finally {
      await temp.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}

Future<void> _writeFixture(
  Directory root, {
  required String versionYamlVersion,
  required int versionYamlBuild,
  required String desktopVersion,
  required String mobileVersion,
  required bool otaReadsVersionYaml,
  String? installerVersion,
  String? linkRelease,
}) async {
  await writeFile(root, 'version.yaml', '''
version: "$versionYamlVersion"
build_number: $versionYamlBuild
channel: "stable"
''');
  await writeFile(root, 'apps/desktop/installer/installer.iss', '''
#define MyAppName "Skotiq"
#define MyAppVersion "${installerVersion ?? versionYamlVersion}"
''');
  await writeFile(
    root,
    'packages/skotiq_remote_protocol/lib/src/link_version.dart',
    "const String skotiqRelease = '${linkRelease ?? versionYamlVersion}';\n",
  );
  await writeFile(root, 'apps/desktop/pubspec.yaml', '''
name: skotiq_desktop
publish_to: 'none'
version: $desktopVersion

environment:
  sdk: ">=3.8.0 <4.0.0"
''');
  await writeFile(root, 'apps/mobile/pubspec.yaml', '''
name: skotiq_mobile
publish_to: 'none'
version: $mobileVersion

environment:
  sdk: ">=3.8.0 <4.0.0"
''');
  // Minimal OTA builder: either it reads version.yaml's `version:` field
  // (the production behavior) or it hardcodes a version (the drift case).
  final otaBody = otaReadsVersionYaml
      ? r'''
    $versionYaml = Get-Content "version.yaml" -Raw
    $version = [regex]::Match($versionYaml, '(?m)^version:[ \t]*"?([^"\s#]+)"?').Groups[1].Value
'''
      : r'''
    $version = "9.9.9"
''';
  await writeFile(root, 'scripts/build_update_package.ps1', otaBody);
}

Future<ProcessResult> _runAudit(
  Directory root, {
  String? jsonOut,
  bool allowFailure = false,
}) async {
  final script =
      '${Directory(repoRoot).path}/tools/production/version_consistency_audit.dart';
  final result = await Process.run(
    'dart',
    [
      script,
      '--root',
      root.path,
      if (jsonOut != null) ...['--json-out', jsonOut],
    ],
    workingDirectory: root.path,
    runInShell: Platform.isWindows,
  );
  if (!allowFailure && result.exitCode != 0) {
    throw StateError(
      '$script failed with exit ${result.exitCode}\n'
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
