/// The `/api/version` body: which manifest each channel offers.
///
/// Installed releases read this with `VersionInfo.fromJson`
/// (`packages/skotiq_updater/lib/src/models/update_manifest.dart`), so the
/// keys and value types here are that model's; the shared fixture
/// `test_fixtures/update_server/version_response.json` pins both ends.
library;

/// One manifest file in the manifests folder.
class ManifestListing {
  const ManifestListing({required this.fileName, required this.manifest});

  /// The file's name in the manifests folder, e.g. `9.5.0.json`.
  final String fileName;

  /// The decoded manifest.
  final Map<String, dynamic> manifest;

  String get version => manifest['version'] as String;

  /// The manifest's build number, when it carries one.
  int? get buildNumber {
    final value = manifest['buildNumber'];
    return value is int ? value : null;
  }
}

/// The channel a release version belongs to.
String channelOf(String version) {
  if (version.contains('beta')) return 'beta';
  if (version.contains('alpha')) return 'alpha';
  return 'stable';
}

/// What a channel offers: the version and where its manifest is served.
class ChannelEntry {
  const ChannelEntry({required this.version, required this.manifestUrl});

  final String version;
  final String manifestUrl;

  Map<String, dynamic> toJson() => {
        'version': version,
        'manifestUrl': manifestUrl,
      };
}

/// The `/api/version` body.
class VersionIndex {
  const VersionIndex({
    required this.latestVersion,
    required this.latestBuildNumber,
    required this.channels,
    this.minSupportedVersion = '2.0.0',
    this.serverVersion = '1.0.0',
  });

  /// The stable channel's version, or `0.0.0` without one.
  final String latestVersion;

  /// The stable release's build number, or 0 when unknown.
  final int latestBuildNumber;
  final Map<String, ChannelEntry> channels;
  final String minSupportedVersion;
  final String serverVersion;

  /// The index over [listings]: each channel offers its highest version,
  /// a higher build of the same version first, as the updater orders them.
  /// A listing whose version is not a semantic version is left out.
  factory VersionIndex.of(List<ManifestListing> listings) {
    final offered = <String, ManifestListing>{};
    for (final listing in listings) {
      if (!isSemanticVersion(listing.version)) continue;
      final channel = channelOf(listing.version);
      final current = offered[channel];
      if (current == null || _newer(listing, current)) {
        offered[channel] = listing;
      }
    }
    final stable = offered['stable'];
    return VersionIndex(
      latestVersion: stable?.version ?? '0.0.0',
      latestBuildNumber: stable?.buildNumber ?? 0,
      channels: {
        for (final entry in offered.entries)
          entry.key: ChannelEntry(
            version: entry.value.version,
            manifestUrl: '/manifests/${entry.value.fileName}',
          ),
      },
    );
  }

  static bool _newer(ManifestListing a, ManifestListing b) {
    final order = compareVersions(a.version, b.version);
    if (order != 0) return order > 0;
    return (a.buildNumber ?? 0) > (b.buildNumber ?? 0);
  }

  Map<String, dynamic> toJson() => {
        'latestVersion': latestVersion,
        'latestBuildNumber': latestBuildNumber,
        'channels': {
          for (final entry in channels.entries) entry.key: entry.value.toJson(),
        },
        'minSupportedVersion': minSupportedVersion,
        'serverVersion': serverVersion,
      };
}

final RegExp _versionPattern = RegExp(
  r'^[0-9]+(?:\.[0-9]+)*(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?$',
);

/// Whether [version] is a semantic version the updater can compare.
bool isSemanticVersion(String version) => _versionPattern.hasMatch(version);

/// The updater's version order (`UpdateManifest` in skotiq_updater): numeric
/// core parts first, shorter lists zero-padded; on equal cores a release
/// outranks a prerelease, and prereleases compare part by part (numbers
/// numerically and below words, words lexically), a longer list winning a
/// tie. Positive when [a] is newer.
int compareVersions(String a, String b) {
  final aCore = _core(a);
  final bCore = _core(b);
  for (var i = 0; i < aCore.length || i < bCore.length; i++) {
    final x = i < aCore.length ? aCore[i] : 0;
    final y = i < bCore.length ? bCore[i] : 0;
    if (x != y) return x > y ? 1 : -1;
  }
  final aPre = _prerelease(a);
  final bPre = _prerelease(b);
  if (aPre.isEmpty && bPre.isEmpty) return 0;
  if (aPre.isEmpty) return 1;
  if (bPre.isEmpty) return -1;
  for (var i = 0; i < aPre.length && i < bPre.length; i++) {
    final order = _comparePart(aPre[i], bPre[i]);
    if (order != 0) return order;
  }
  return aPre.length.compareTo(bPre.length);
}

int _comparePart(String a, String b) {
  final x = int.tryParse(a);
  final y = int.tryParse(b);
  if (x != null && y != null) return x.compareTo(y);
  if (x != null) return -1;
  if (y != null) return 1;
  return a.compareTo(b);
}

List<int> _core(String version) => version
    .split('+')
    .first
    .split('-')
    .first
    .split('.')
    .map(int.parse)
    .toList();

List<String> _prerelease(String version) {
  final withoutBuild = version.split('+').first;
  final dash = withoutBuild.indexOf('-');
  return dash < 0 ? const [] : withoutBuild.substring(dash + 1).split('.');
}
