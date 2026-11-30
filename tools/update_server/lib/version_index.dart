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

  /// The index over [listings], in the order the folder listed them.
  factory VersionIndex.of(List<ManifestListing> listings) {
    final offered = <String, ManifestListing>{};
    for (final listing in listings) {
      offered[channelOf(listing.version)] = listing;
    }
    final stable = offered['stable'];
    int? buildNumber;
    if (stable != null) {
      final named = listings
          .where((l) => l.fileName == '${stable.version}.json')
          .firstOrNull;
      final raw = named?.manifest['buildNumber'];
      if (raw is int) buildNumber = raw;
    }
    return VersionIndex(
      latestVersion: stable?.version ?? '0.0.0',
      latestBuildNumber: buildNumber ?? 0,
      channels: {
        for (final entry in offered.entries)
          entry.key: ChannelEntry(
            version: entry.value.version,
            manifestUrl: '/manifests/${entry.value.fileName}',
          ),
      },
    );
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
