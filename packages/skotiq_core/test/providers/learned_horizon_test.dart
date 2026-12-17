// Obstructions a run met are learned per site and merged into the horizon the
// planners use, without changing the operator's own profile, and the current
// site's points travel to the native frame watch in the run configuration.

import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

import 'package:skotiq_core/src/providers/sequence/sequence_executor/sequence_serializer.dart';

import '../mocks/mock_backend.dart';
import 'package:skotiq_core/src/models/backend/backend_types.dart'
    as bridge_event;

class _TestBackendNotifier extends BackendNotifier {
  _TestBackendNotifier(super.ref, SkotiqBackend backend) {
    state = backend;
  }
}

LearnedObstructionPoint _point({
  double az = 286.2,
  double alt = 64.0,
  double lat = 43.1,
  double lon = -77.6,
  String? target = 'NGC 891',
}) => LearnedObstructionPoint(
  azimuthDeg: az,
  altitudeDeg: alt,
  latitude: lat,
  longitude: lon,
  recordedAt: DateTime.utc(2026, 10, 24, 7, 28),
  targetName: target,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(registerMocktailFallbackValues);

  group('SiteHorizonProfile with learned obstructions', () {
    final user = SiteHorizonProfile.fromJson(
      '{"N":10,"NE":10,"E":10,"SE":10,"S":10,"SW":10,"W":20,"NW":20}',
    );

    test('blocks a band of +/-6 deg up to the point altitude + 1 deg', () {
      final merged = user.withLearnedObstructions([_point()]);
      expect(merged.altitudeAtAzimuth(286.2), closeTo(65.0, 1e-9));
      expect(merged.altitudeAtAzimuth(280.3), closeTo(65.0, 1e-9));
      expect(merged.altitudeAtAzimuth(292.1), closeTo(65.0, 1e-9));
      expect(merged.altitudeAtAzimuth(293.0), user.altitudeAtAzimuth(293.0));
      expect(merged.altitudeAtAzimuth(90), user.altitudeAtAzimuth(90));
      expect(merged.isAboveHorizon(64.5, 286), isFalse);
      expect(merged.isAboveHorizon(65.5, 286), isTrue);
    });

    test('never lowers the operator profile and leaves its editor values', () {
      final high = SiteHorizonProfile.fromJson(
        '{"N":0,"NE":0,"E":0,"SE":0,"S":0,"SW":0,"W":70,"NW":70}',
      );
      final merged = high.withLearnedObstructions([_point(alt: 30)]);
      expect(merged.altitudeAtAzimuth(286), high.altitudeAtAzimuth(286));
      expect(merged.altitudeAt('W'), 70);
      expect(merged.toJson(), high.toJson());
    });

    test('a learned point makes a flat profile not flat', () {
      final flat = SiteHorizonProfile.fromJson(
        '{"N":0,"NE":0,"E":0,"SE":0,"S":0,"SW":0,"W":0,"NW":0}',
      );
      expect(flat.isFlat, isTrue);
      expect(flat.withLearnedObstructions([_point()]).isFlat, isFalse);
    });

    test('dense samples keep the band edges sharp', () {
      final merged = user.withLearnedObstructions([_point(az: 3)]);
      final samples = merged.denseSamples();
      double at(double az) =>
          samples.firstWhere((s) => (s.azimuth - az).abs() < 1e-9).altitude;
      expect(at(357), closeTo(65, 1e-9));
      expect(at(9), closeTo(65, 1e-9));
      expect(at(356.99), closeTo(user.altitudeAtAzimuth(356.99), 1e-9));
      expect(at(9.01), closeTo(user.altitudeAtAzimuth(9.01), 1e-9));
    });
  });

  group('learned points per site', () {
    test('a point belongs to a site within 0.05 deg', () {
      final p = _point();
      expect(p.belongsToSite(43.14, -77.56), isTrue);
      expect(p.belongsToSite(43.2, -77.6), isFalse);
      expect(
        _point(lon: 179.99).belongsToSite(43.1, -179.98),
        isTrue,
        reason: 'longitudes compare across the date line',
      );
    });

    test('round-trips through the stored JSON', () {
      final points = [_point(), _point(az: 120, target: null)];
      final decoded = decodeLearnedObstructionPoints(
        encodeLearnedObstructionPoints(points),
      );
      expect(decoded, points);
      expect(decodeLearnedObstructionPoints('not json'), isEmpty);
    });
  });

  group('providers', () {
    late SkotiqDatabase db;
    late MockBackend backend;
    late StreamController<bridge_event.SkotiqEvent> events;

    setUp(() {
      db = SkotiqDatabase.forTesting(NativeDatabase.memory());
      backend = MockBackend();
      events = StreamController<bridge_event.SkotiqEvent>.broadcast();
      when(() => backend.eventStream).thenAnswer((_) => events.stream);
      when(
        () => backend.polarAlignmentEvents,
      ).thenAnswer((_) => const Stream.empty());
    });

    tearDown(() async {
      await events.close();
      await db.close();
    });

    Future<ProviderContainer> container() async {
      final c = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          backendProvider.overrideWith(
            (ref) => _TestBackendNotifier(ref, backend),
          ),
        ],
      );
      addTearDown(c.dispose);
      await c.read(appSettingsProvider.future);
      final settings = c.read(appSettingsProvider.notifier);
      await settings.setLatitude(43.1);
      await settings.setLongitude(-77.6);
      await c.read(frameWatchSettingsProvider.future);
      return c;
    }

    test('the planning horizon merges only the current site\'s points; the '
        'user profile stays as entered', () async {
      final c = await container();
      final notifier = c.read(frameWatchSettingsProvider.notifier);
      await notifier.addLearnedPoint(_point());
      await notifier.addLearnedPoint(_point(az: 90, lat: 10, lon: 10));

      final merged = c.read(horizonProfileProvider);
      expect(merged.learnedObstructionCount, 1);
      expect(merged.altitudeAtAzimuth(286), closeTo(65, 1e-9));
      expect(merged.altitudeAtAzimuth(90), 0);
      expect(c.read(userHorizonProfileProvider).isFlat, isTrue);
    });

    test('a point seen again replaces the old one; clear forgets only this '
        'site', () async {
      final c = await container();
      final notifier = c.read(frameWatchSettingsProvider.notifier);
      await notifier.addLearnedPoint(_point());
      await notifier.addLearnedPoint(_point(az: 286.8, alt: 63.5));
      await notifier.addLearnedPoint(_point(az: 90, lat: 10, lon: 10));
      var settings = c.read(frameWatchSettingsProvider).value!;
      expect(settings.pointsForSite(43.1, -77.6), hasLength(1));
      expect(
        settings.pointsForSite(43.1, -77.6).single.azimuthDeg,
        closeTo(286.8, 1e-9),
      );

      await notifier.clearLearnedPointsForSite(43.1, -77.6);
      settings = c.read(frameWatchSettingsProvider).value!;
      expect(settings.pointsForSite(43.1, -77.6), isEmpty);
      expect(settings.learnedPoints, hasLength(1));
    });

    test('overlapping threshold and enable edits both survive', () async {
      final c = await container();
      final notifier = c.read(frameWatchSettingsProvider.notifier);
      await Future.wait([
        notifier.setDriftLimitArcsec(45),
        notifier.setRecenterEnabled(false),
      ]);
      final settings = c.read(frameWatchSettingsProvider).value!;
      expect(settings.driftLimitArcsec, 45);
      expect(settings.recenterEnabled, isFalse);
      c.invalidate(frameWatchSettingsProvider);
      final reloaded = await c.read(frameWatchSettingsProvider.future);
      expect(reloaded.driftLimitArcsec, 45);
      expect(reloaded.recenterEnabled, isFalse);
    });

    test('drift limit is clamped to 10-600 arcseconds and persists', () async {
      final c = await container();
      final notifier = c.read(frameWatchSettingsProvider.notifier);
      expect(c.read(frameWatchSettingsProvider).value!.driftLimitArcsec, 30);
      await notifier.setDriftLimitArcsec(800);
      expect(c.read(frameWatchSettingsProvider).value!.driftLimitArcsec, 600);
      await notifier.setDriftLimitArcsec(45);
      await notifier.setObstructionDetection(false);
      c.invalidate(frameWatchSettingsProvider);
      final reloaded = await c.read(frameWatchSettingsProvider.future);
      expect(reloaded.driftLimitArcsec, 45);
      expect(reloaded.obstructionDetection, isFalse);
    });

    test('recenter can be disabled without losing its threshold', () async {
      final c = await container();
      final notifier = c.read(frameWatchSettingsProvider.notifier);
      await notifier.setDriftLimitArcsec(45);
      await notifier.setRecenterEnabled(false);
      c.invalidate(frameWatchSettingsProvider);
      final saved = await c.read(frameWatchSettingsProvider.future);
      expect(saved.recenterEnabled, isFalse);
      expect(saved.driftLimitArcsec, 45);
      expect(
        saved.runConfig(latitude: null, longitude: null)['drift_limit_arcsec'],
        0,
      );
      await notifier.setRecenterEnabled(true);
      expect(
        c
            .read(frameWatchSettingsProvider)
            .value!
            .runConfig(latitude: null, longitude: null)['drift_limit_arcsec'],
        45,
      );
    });

    test('a new drift reference after autofocus is saved and sent', () async {
      final c = await container();
      await c
          .read(frameWatchSettingsProvider.notifier)
          .setRebaselineAfterAutofocus(true);
      expect(
        c
            .read(frameWatchSettingsProvider)
            .value!
            .runConfig(
              latitude: null,
              longitude: null,
            )['rebaseline_after_autofocus'],
        isTrue,
      );
      final reread = await container();
      expect(
        reread.read(frameWatchSettingsProvider).value!.rebaselineAfterAutofocus,
        isTrue,
      );
    });

    test('old percent values are not interpreted as arcseconds', () async {
      await db.settingsDao.setSetting('frame_watch_drift_limit_percent', '10');
      final c = await container();
      expect(c.read(frameWatchSettingsProvider).value!.driftLimitArcsec, 30);
    });

    test(
      'the run configuration carries the frame watch for this site',
      () async {
        final c = await container();
        final notifier = c.read(frameWatchSettingsProvider.notifier);
        await notifier.setDriftLimitArcsec(90);
        await notifier.addLearnedPoint(_point());
        await notifier.addLearnedPoint(_point(az: 90, lat: 10, lon: 10));

        final serializer = Provider(
          (ref) => SequenceSerializer(ref: ref, warn: (_) {}),
        );
        final frameWatch = c.read(serializer).frameWatchRunConfig();
        expect(frameWatch['drift_limit_arcsec'], 90);
        // Finding 40 of 2026-12-16: off by default, so every frame past the
        // drift limit stops counting as before; set, it is a percent of the
        // field's short side.
        expect(frameWatch['exclude_offset_percent'], 0);
        await notifier.setExcludeOffsetPercent(10);
        expect(
          c.read(serializer).frameWatchRunConfig()['exclude_offset_percent'],
          10,
        );
        await notifier.setExcludeOffsetPercent(500);
        expect(
          c.read(frameWatchSettingsProvider).value!.excludeOffsetPercent,
          frameWatchExcludeOffsetMaxPercent,
        );
        expect(frameWatch['use_first_frame_reference'], isTrue);
        // Off until the operator turns it on; once on, it only notifies.
        expect(frameWatch['obstruction_detection'], isFalse);
        expect(frameWatch['obstruction_action'], 'notify');
        // Off until the operator turns it on.
        expect(frameWatch['rebaseline_after_autofocus'], isFalse);
        expect(frameWatch['learned_horizon'], [
          {'azimuth_deg': 286.2, 'altitude_deg': 64.0},
        ]);
      },
    );
  });
}
