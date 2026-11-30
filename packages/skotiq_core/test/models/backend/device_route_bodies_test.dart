import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart'
    show
        CameraRecommendedSettings,
        MountSite,
        MountSiteCapabilities,
        MountTimeInfo;
import 'package:skotiq_core/models.dart';

Map<String, dynamic> _overTheWire(Map<String, Object?> body) =>
    jsonDecode(jsonEncode(body)) as Map<String, dynamic>;

void main() {
  test('mount site capabilities read back as the host wrote them', () {
    const caps = MountSiteCapabilities(
      canReadSite: true,
      canWriteSite: false,
      canReadTime: true,
      canWriteTime: false,
    );
    expect(mountSiteCapabilitiesFromJson(_overTheWire(caps.toJson())), caps);
  });

  test('a mount site reads back, unknown elevation staying unknown', () {
    for (final site in const [
      MountSite(latitudeDeg: 41.5, longitudeDeg: -72.75, elevationM: 120.0),
      MountSite(latitudeDeg: -33.9, longitudeDeg: 18.4),
    ]) {
      expect(mountSiteFromJson(_overTheWire(site.toJson())), site);
    }
  });

  test('a mount clock reads back', () {
    const time = MountTimeInfo(
      utcUnixSeconds: 1796083200,
      utcOffsetHours: -5.0,
    );
    expect(mountTimeInfoFromJson(_overTheWire(time.toJson())), time);
  });

  test('recommended settings read back, unreported values as null', () {
    for (final settings in const [
      CameraRecommendedSettings(
        unityGain: 100,
        defaultOffset: 50,
        notes: 'From the ZWO SDK',
      ),
      CameraRecommendedSettings(notes: ''),
    ]) {
      expect(
        cameraRecommendedSettingsFromJson(_overTheWire(settings.toJson())),
        settings,
      );
    }
  });

  test('a body missing a field is refused, not read as false or zero', () {
    expect(
      () => mountSiteCapabilitiesFromJson({'canReadSite': true}),
      throwsFormatException,
    );
    expect(
      () => mountSiteFromJson({'latitudeDeg': 41.5}),
      throwsFormatException,
    );
  });
}
