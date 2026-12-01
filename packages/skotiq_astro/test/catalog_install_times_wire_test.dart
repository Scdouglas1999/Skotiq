import 'package:skotiq_astro/skotiq_astro.dart';
import 'package:test/test.dart';

void main() {
  // A wall-clock time read from an install record written by an older build.
  final wallClock = DateTime(2026, 11, 12, 1, 9, 15);

  test('a catalog status answer names the instant with its offset', () {
    final json = CatalogStatus(
      catalog: SkyCatalog.values.first,
      state: CatalogInstallStatus.installed,
      installedAt: wallClock,
      lastVerified: wallClock,
    ).toJson();
    for (final key in ['installedAt', 'lastVerified']) {
      final sent = DateTime.parse(json[key]! as String);
      expect(sent.isUtc, isTrue, reason: '$key: ${json[key]}');
      expect(sent.isAtSameMomentAs(wallClock), isTrue, reason: key);
    }
  });

  test('an install result names the instant with its offset', () {
    final json = CatalogInstallResult(
      catalog: SkyCatalog.values.first,
      sha256: 'ab',
      sizeBytes: 1,
      objectCount: 1,
      version: '1',
      installedAt: wallClock,
    ).toJson();
    final sent = DateTime.parse(json['installedAt']! as String);
    expect(sent.isUtc, isTrue, reason: '${json['installedAt']}');
    expect(sent.isAtSameMomentAs(wallClock), isTrue);
  });
}
