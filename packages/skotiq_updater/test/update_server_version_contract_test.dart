// The self-hosted update server's /api/version body
// (test_fixtures/update_server/version_response.json, answered by the server
// and pinned by tools/update_server/test) decodes as installed releases
// decode it.
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_updater/skotiq_updater.dart';

// The update server ships on its own (Docker), so it is not a dependency.
// ignore: avoid_relative_lib_imports
import '../../../tools/update_server/lib/version_index.dart' as server;
import '../../skotiq_core/test/harness/fixture.dart';

void main() {
  test('the update server body decodes as VersionInfo', () {
    final info = VersionInfo.fromJson(
      fixture('update_server/version_response.json') as Map<String, dynamic>,
    );
    expect(info.latestVersion, '9.5.0');
    expect(info.latestBuildNumber, 950);
    expect(info.minSupportedVersion, '2.0.0');
    expect(info.serverVersion, '1.0.0');
    expect(info.channels.keys, unorderedEquals(['stable', 'beta']));
    expect(info.channels['stable']!.version, '9.5.0');
    expect(info.channels['stable']!.manifestUrl, '/manifests/9.5.0.json');
    expect(info.channels['beta']!.version, '9.6.0-beta.1');
    expect(info.channels['beta']!.manifestUrl, '/manifests/9.6.0-beta.1.json');
  });

  test(
    'the server picks a channel\'s newest version by the updater\'s order',
    () {
      const versions = [
        '2.0',
        '2.0.5',
        '9.5.0-alpha',
        '9.5.0-alpha.1',
        '9.5.0-alpha.beta',
        '9.5.0-beta.2',
        '9.5.0-beta.11',
        '9.5.0-rc.1',
        '9.5.0-rc.1.1',
        '9.5.0',
        '9.5.0+7',
        '9.10.0',
      ];
      for (final a in versions) {
        for (final b in versions) {
          expect(
            server.compareVersions(a, b) > 0,
            UpdateManifest.buildSupersedes(a, 0, b, 0),
            reason: '$a against $b',
          );
        }
      }
    },
  );
}
