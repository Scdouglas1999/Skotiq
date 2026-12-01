import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../support/tool_harness.dart';

void main() {
  test('linux release package metadata', () async {
    final script = File(toolPath('linux_release_package_metadata'));
    if (!script.existsSync()) {
      throw StateError(
        'Linux package metadata script not found: ${script.path}',
      );
    }

    final temp = await Directory.systemTemp.createTemp(
      'skotiq_linux_release_package_metadata_self_test_',
    );
    try {
      final bundle = Directory('${temp.path}/bundle');
      await bundle.create(recursive: true);
      await File('${bundle.path}/skotiq').writeAsString('binary fixture\n');
      await File(
        '${bundle.path}/data/flutter_assets/AssetManifest.json',
      ).create(recursive: true).then((file) => file.writeAsString('{}\n'));
      final smokeLog = File('${temp.path}/linux-runtime-smoke.log');
      await smokeLog.writeAsString('Linux runtime smoke passed\n');

      final metadataPath = '${temp.path}/metadata.json';
      final evidencePath = '${temp.path}/evidence.json';
      final result = await Process.run(
        'dart',
        [
          script.path,
          '--bundle-dir=${bundle.path}',
          '--output-dir=${temp.path}/out',
          '--artifact-name=fixture-linux.tar.gz',
          '--metadata-output=$metadataPath',
          '--evidence-output=$evidencePath',
          '--write-evidence',
          '--runtime-smoke-log=${smokeLog.path}',
          '--runtime-smoke-passed',
          '--native-library-note=fixture native library note',
          '--linux-permission-note=fixture udev dialout note',
        ],
        workingDirectory: temp.path,
        runInShell: Platform.isWindows,
      );
      if (result.exitCode != 0) {
        throw StateError(
          '${script.path} failed with exit ${result.exitCode}\n'
          'stdout:\n${result.stdout}\n'
          'stderr:\n${result.stderr}',
        );
      }

      final metadata =
          jsonDecode(File(metadataPath).readAsStringSync())
              as Map<String, dynamic>;
      final evidence =
          jsonDecode(File(evidencePath).readAsStringSync())
              as Map<String, dynamic>;

      expect(
        metadata['platform'] == 'linux',
        isTrue,
        reason: 'metadata platform should be linux',
      );
      expect(
        metadata['metadataSchemaVersion'] == 2,
        isTrue,
        reason: 'metadata should record schema version',
      );
      final toolVersions =
          metadata['toolVersions'] as Map<String, dynamic>? ?? const {};
      expect(
        toolVersions['operatingSystem'] != null &&
            toolVersions['dartVersion'] != null,
        isTrue,
        reason: 'metadata should record tool and OS provenance',
      );
      expect(
        metadata['fileCount'] == 2,
        isTrue,
        reason: 'metadata should list bundle files',
      );
      final files = (metadata['files'] as List).cast<Map<String, dynamic>>();
      expect(
        files.every((file) => file['sha256'].toString().length == 64),
        isTrue,
        reason: 'metadata should record per-file sha256 hashes',
      );
      expect(
        metadata['artifactSha256'].toString().length == 64,
        isTrue,
        reason: 'metadata should record artifact sha256',
      );
      expect(
        File(metadata['artifactSha256Path'] as String).existsSync(),
        isTrue,
        reason: 'metadata should record artifact sha256 sidecar path',
      );
      expect(
        metadata.containsKey('sourceGitHead'),
        isTrue,
        reason: 'metadata should include source git head field',
      );
      expect(
        (metadata['nativeLibraryNotes'] as List).contains(
          'fixture native library note',
        ),
        isTrue,
        reason: 'metadata should record native library notes',
      );
      expect(
        (metadata['linuxPermissionNotes'] as List).contains(
          'fixture udev dialout note',
        ),
        isTrue,
        reason: 'metadata should record Linux permission notes',
      );
      expect(
        File(metadata['artifactPath'] as String).existsSync(),
        isTrue,
        reason: 'metadata artifact path should exist',
      );
      expect(
        evidence['buildPassed'] == true,
        isTrue,
        reason: 'evidence build should pass',
      );
      expect(
        evidence['metadataSchemaVersion'] == 2,
        isTrue,
        reason: 'evidence should record metadata schema version',
      );
      final evidenceToolVersions =
          evidence['toolVersions'] as Map<String, dynamic>? ?? const {};
      expect(
        evidenceToolVersions['operatingSystem'] != null &&
            evidenceToolVersions['dartVersion'] != null,
        isTrue,
        reason: 'evidence should record tool and OS provenance',
      );
      expect(
        evidence['runtimeSmokePassed'] == true,
        isTrue,
        reason: 'evidence runtime smoke should pass',
      );
      expect(
        (evidence['nativeLibraryNotes'] as List).contains(
          'fixture native library note',
        ),
        isTrue,
        reason: 'evidence should record native library notes',
      );
      expect(
        (evidence['linuxPermissionNotes'] as List).contains(
          'fixture udev dialout note',
        ),
        isTrue,
        reason: 'evidence should record Linux permission notes',
      );
      final runtimeSmokeChecks =
          (evidence['runtimeSmokeChecks'] as List? ?? const [])
              .cast<Map<String, dynamic>>();
      expect(
        runtimeSmokeChecks.length == 4,
        isTrue,
        reason: 'evidence should include every required runtime smoke check',
      );
      expect(
        runtimeSmokeChecks.map((check) => check['check']).toSet().containsAll([
          'headless_process_started',
          'api_info_ok',
          'openapi_ok',
          'dashboard_asset_ok',
        ]),
        isTrue,
        reason: 'evidence should name all required runtime smoke checks',
      );
      expect(
        runtimeSmokeChecks.every(
          (check) =>
              check['passed'] == true &&
              (check['evidence']?.toString().isNotEmpty ?? false),
        ),
        isTrue,
        reason:
            'evidence should mark every runtime smoke check passed with evidence',
      );
      expect(
        evidence['packageSha256'] == metadata['artifactSha256'],
        isTrue,
        reason: 'evidence package hash should match metadata',
      );
      expect(
        File(
          evidence['packageSha256Path'] as String,
        ).readAsStringSync().contains(evidence['packageSha256'] as String),
        isTrue,
        reason: 'evidence package hash sidecar should contain the package hash',
      );

      stdout.writeln('Linux release package metadata self-test passed.');
    } finally {
      await temp.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}
