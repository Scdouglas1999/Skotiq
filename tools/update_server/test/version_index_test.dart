import 'dart:convert';
import 'dart:io';

import 'package:skotiq_update_server/version_index.dart';
import 'package:test/test.dart';

/// `test_fixtures/update_server/version_response.json`: the body the 9.5
/// server answered for [_listings], and what installed releases decode.
String _fixture() {
  var dir = Directory.current.absolute;
  while (!File('${dir.path}/test_fixtures/update_server/version_response.json')
      .existsSync()) {
    dir = dir.parent;
  }
  return File(
    '${dir.path}/test_fixtures/update_server/version_response.json',
  ).readAsStringSync().trim();
}

ManifestListing _listing(String version, int build, {String? fileName}) =>
    ManifestListing(
      fileName: fileName ?? '$version.json',
      manifest: {'version': version, 'buildNumber': build},
    );

final _listings = [
  _listing('9.4.0', 940),
  _listing('9.5.0', 950),
  _listing('9.6.0-beta.1', 961),
];

void main() {
  test('the body is the one installed releases already read', () {
    expect(jsonEncode(VersionIndex.of(_listings).toJson()), _fixture());
  });

  test('channels follow the prerelease word', () {
    expect(channelOf('9.5.0'), 'stable');
    expect(channelOf('9.6.0-beta.1'), 'beta');
    expect(channelOf('9.6.0-alpha.2'), 'alpha');
  });

  test('a channel offers its highest version whatever the listing order', () {
    for (final order in [_listings, _listings.reversed.toList()]) {
      final index = VersionIndex.of([
        ...order,
        _listing('9.10.0-beta.1', 9101),
        _listing('9.6.0-beta.2', 962),
      ]);
      expect(index.latestVersion, '9.5.0');
      expect(index.latestBuildNumber, 950);
      expect(index.channels['stable']!.manifestUrl, '/manifests/9.5.0.json');
      expect(index.channels['beta']!.version, '9.10.0-beta.1');
    }
  });

  test('a rebuild of the same version wins by build number', () {
    final index = VersionIndex.of([
      _listing('9.5.0', 951, fileName: '9.5.0-rebuild.json'),
      _listing('9.5.0', 950),
    ]);
    expect(index.latestBuildNumber, 951);
    expect(
      index.channels['stable']!.manifestUrl,
      '/manifests/9.5.0-rebuild.json',
    );
  });

  test('the build number is the offered manifest\'s own', () {
    final index = VersionIndex.of([
      _listing('9.5.0', 950, fileName: 'skotiq-9.5.0.json'),
    ]);
    expect(index.latestVersion, '9.5.0');
    expect(index.latestBuildNumber, 950);
    expect(
      index.channels['stable']!.manifestUrl,
      '/manifests/skotiq-9.5.0.json',
    );
  });

  test('a manifest whose version is not a version is not offered', () {
    final index = VersionIndex.of([
      _listing('9.5.0', 950),
      _listing('latest', 999),
    ]);
    expect(index.latestVersion, '9.5.0');
    expect(index.channels.keys, ['stable']);
  });

  test('versions order as the updater orders them', () {
    expect(compareVersions('9.5.0', '9.5.0-rc.1'), greaterThan(0));
    expect(compareVersions('2.0', '2.0.5'), lessThan(0));
    expect(compareVersions('1.0.0-alpha.1', '1.0.0-alpha.beta'), lessThan(0));
    expect(compareVersions('1.0.0-beta.11', '1.0.0-beta.2'), greaterThan(0));
    expect(compareVersions('1.0.0-rc.1', '1.0.0-rc.1.1'), lessThan(0));
    expect(compareVersions('1.0.0+7', '1.0.0+3'), 0);
  });

  test('no manifests offer nothing', () {
    expect(VersionIndex.of(const []).toJson(), {
      'latestVersion': '0.0.0',
      'latestBuildNumber': 0,
      'channels': <String, dynamic>{},
      'minSupportedVersion': '2.0.0',
      'serverVersion': '1.0.0',
    });
  });
}
