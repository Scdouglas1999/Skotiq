import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/models/settings/app_settings.dart';
import 'package:skotiq_core/src/settings/app_settings_codec.dart';
import 'package:skotiq_core/src/settings/app_settings_state.g.dart';

void main() {
  test('new profiles default to red without replacing saved accents', () {
    expect(kDefaultAccentColorHex, '#E86A6A');
    // An absent preference resolves to the theme's designed red palette.
    expect(AppSettingsCodec.readDocument(const {})['accentColor'], isEmpty);
    expect(
      AppSettingsCodec.readDocument(const {
        'accentColor': '#A48CF2',
      })['accentColor'],
      '#A48CF2',
    );
  });

  group('ObserverLocation', () {
    test('creates with required fields', () {
      const location = ObserverLocation(
        latitude: 45.5,
        longitude: -122.6,
        elevation: 100.0,
      );

      expect(location.latitude, 45.5);
      expect(location.longitude, -122.6);
      expect(location.elevation, 100.0);
    });

    test('serializes to JSON', () {
      const location = ObserverLocation(
        latitude: 45.5,
        longitude: -122.6,
        elevation: 100.0,
      );

      final json = location.toJson();
      expect(json['latitude'], 45.5);
      expect(json['longitude'], -122.6);
      expect(json['elevation'], 100.0);
    });

    test('deserializes from JSON', () {
      final json = {'latitude': 45.5, 'longitude': -122.6, 'elevation': 100.0};

      final location = ObserverLocation.fromJson(json);
      expect(location.latitude, 45.5);
      expect(location.longitude, -122.6);
      expect(location.elevation, 100.0);
    });

    test('equality works', () {
      const loc1 = ObserverLocation(
        latitude: 45.5,
        longitude: -122.6,
        elevation: 100.0,
      );
      const loc2 = ObserverLocation(
        latitude: 45.5,
        longitude: -122.6,
        elevation: 100.0,
      );
      const loc3 = ObserverLocation(
        latitude: 46.0,
        longitude: -122.6,
        elevation: 100.0,
      );

      expect(loc1, equals(loc2));
      expect(loc1, isNot(equals(loc3)));
    });
  });

  group('the settings document', () {
    test('an empty document reads as sensible defaults', () {
      final settings = AppSettingsCodec.fromWire(const {});

      expect(settings.theme, 'dark');
      expect(settings.language, 'en');
      expect(settings.autoConnectEquipment, true);
      expect(settings.indiServerHost, 'localhost');
      expect(settings.indiServerPort, 7624);
      expect(settings.alpacaServerHost, 'localhost');
      expect(settings.alpacaServerPort, 11111);
    });

    test('carries each setting by wire name', () {
      const settings = AppSettingsState(
        theme: 'dark',
        latitude: 45.5,
        longitude: -122.6,
        indiServerHost: 'localhost',
        indiServerPort: 7624,
      );

      final json = AppSettingsCodec.toWire(settings);
      expect(json['theme'], 'dark');
      expect(json['latitude'], 45.5);
      expect(json['longitude'], -122.6);
      expect(json['indiServerHost'], 'localhost');
      expect(json['indiServerPort'], 7624);
    });

    test('reads each setting by wire name', () {
      final json = {
        'theme': 'light',
        'language': 'en',
        'autoConnectEquipment': false,
        'latitude': 45.5,
        'longitude': -122.6,
        'elevation': 100.0,
        'indiServerHost': '192.168.1.100',
        'indiServerPort': 7625,
        'alpacaServerHost': 'localhost',
        'alpacaServerPort': 11111,
      };

      final settings = AppSettingsCodec.fromWire(json);
      expect(settings.theme, 'light');
      expect(settings.autoConnectEquipment, false);
      expect(settings.latitude, 45.5);
      expect(settings.longitude, -122.6);
      expect(settings.indiServerHost, '192.168.1.100');
      expect(settings.indiServerPort, 7625);
    });
  });
}
