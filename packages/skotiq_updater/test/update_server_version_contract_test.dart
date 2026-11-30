// The self-hosted update server's /api/version body
// (test_fixtures/update_server/version_response.json, answered by the server
// and pinned by tools/update_server/test) decodes as installed releases
// decode it.
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_updater/skotiq_updater.dart';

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
    expect(
      info.channels['beta']!.manifestUrl,
      '/manifests/9.6.0-beta.1.json',
    );
  });
}
