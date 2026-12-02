/// The running application's semantic version + build number.
///
/// Single source of truth surfaced to all packages that need to label
/// payloads (backups, manifests, OTA updates, telemetry). Composed from
/// `version.yaml` and wired into the provider container at app startup
/// via `appVersionProvider.overrideWithValue(...)`.
class AppVersionInfo {
  final String version;
  final int buildNumber;

  const AppVersionInfo({required this.version, required this.buildNumber});

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is AppVersionInfo &&
          other.version == version &&
          other.buildNumber == buildNumber);

  @override
  int get hashCode => Object.hash(version, buildNumber);

  @override
  String toString() => '$version+$buildNumber';
}
