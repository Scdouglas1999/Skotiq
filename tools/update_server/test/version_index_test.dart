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
