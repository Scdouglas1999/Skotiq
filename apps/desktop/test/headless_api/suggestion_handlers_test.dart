import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/backend.dart' show TargetScoring;
import 'package:skotiq_core/services.dart' show TargetScorer;
import 'package:skotiq_core/settings.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart'
    show
        ApiFloorSample,
        ApiNightScore,
        ApiNightSky,
        ApiNightTarget,
        ApiSchedulerTarget,
        ApiScoringWeights,
        ApiTargetScoreNow;
import 'package:skotiq_desktop/headless_api/handlers/suggestion_handlers.dart';
import 'package:shelf/shelf.dart';

import 'handler_test_helpers.dart';

class _LocatedSettings extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() async =>
      const AppSettingsState(latitude: 39.97, longitude: -75.36);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SuggestionHandlers', () {
    late ProviderContainer container;
    late SuggestionHandlers handlers;

    setUp(() {
      container = ProviderContainer();
      handlers = SuggestionHandlers(container);
    });

    tearDown(() {
      container.dispose();
    });

    test('get config returns JSON default config', () async {
      final response = await translateHandlerErrors(
        handlers.handleGetConfig(
          Request('GET', Uri.parse('http://localhost/api/suggestions/config')),
        ),
      );

      expect(response.statusCode, HttpStatus.ok);
      expect(response.headers['content-type'], 'application/json');
      final body = jsonDecode(await response.readAsString()) as Map;
      expect(body['config'], isA<Map>());
    });

    test('invalid target ID returns JSON internal error', () async {
      final response = await translateHandlerErrors(
        handlers.handleGetTargetScore(
          Request(
            'GET',
            Uri.parse('http://localhost/api/suggestions/score/not-an-id'),
          ),
          'not-an-id',
        ),
      );

      expect(
        response.statusCode,
        anyOf(HttpStatus.badRequest, HttpStatus.internalServerError),
      );
      expect(response.headers['content-type'], 'application/json');
      final body = jsonDecode(await response.readAsString()) as Map;
      expect(body['error'], isA<String>());
    });
  });

  // Fail-closed validation of GET /api/suggestions/tonight. A supplied but
  // invalid query param must be a 400 raised BEFORE the databaseProvider is
  // read — so these run against a bare container with no DB override, proving
  // no work happens on rejection.
  group('SuggestionHandlers tonight query validation (fail-closed)', () {
    late ProviderContainer container;
    late SuggestionHandlers handlers;

    setUp(() {
      container = ProviderContainer();
      handlers = SuggestionHandlers(container);
    });
    tearDown(() => container.dispose());

    Future<Response> tonight(String qs) => translateHandlerErrors(
      handlers.handleGetSuggestionsForTonight(
        Request(
          'GET',
          Uri.parse('http://localhost/api/suggestions/tonight$qs'),
        ),
      ),
    );

    Future<void> expectBadField(String qs, String field) async {
      final r = await tonight(qs);
      expect(r.statusCode, HttpStatus.badRequest, reason: qs);
      final body = jsonDecode(await r.readAsString()) as Map;
      expect(body['field'], field, reason: qs);
    }

    test('minScore: malformed / NaN / out-of-range → 400', () async {
      await expectBadField('?minScore=abc', 'minScore');
      await expectBadField('?minScore=NaN', 'minScore');
      await expectBadField('?minScore=-1', 'minScore');
      await expectBadField('?minScore=101', 'minScore');
    });

    test(
      'maxResults: zero / negative / over-bound / non-integer → 400',
      () async {
        await expectBadField('?maxResults=0', 'maxResults');
        await expectBadField('?maxResults=-5', 'maxResults');
        await expectBadField('?maxResults=1001', 'maxResults');
        await expectBadField('?maxResults=5.5', 'maxResults');
        await expectBadField('?maxResults=abc', 'maxResults');
      },
    );

    test('sortMode: unknown value → 400 (not a silent bestScore)', () async {
      await expectBadField('?sortMode=bogus', 'sortMode');
    });

    test('prioritizeIncomplete: non-boolean → 400', () async {
      await expectBadField(
        '?prioritizeIncomplete=maybe',
        'prioritizeIncomplete',
      );
    });
  });

  // Valid params must flow through to the service (200) — the defaults on
  // absence and the accepted boundary values.
  group('SuggestionHandlers tonight valid forwarding', () {
    late SkotiqDatabase db;
    late ProviderContainer container;
    late SuggestionHandlers handlers;

    setUp(() async {
      db = SkotiqDatabase.forTesting(NativeDatabase.memory());
      // A configured location is a precondition; without it the handler returns
      // a *different* 400 that would mask the validation behavior under test.
      await db.settingsDao.write(AppSettingDefs.latitude, 40.0);
      await db.settingsDao.write(AppSettingDefs.longitude, -74.0);
      container = ProviderContainer(
        overrides: [databaseProvider.overrideWithValue(db)],
      );
      handlers = SuggestionHandlers(container);
    });
    tearDown(() async {
      container.dispose();
      await db.close();
    });

    Future<Response> tonight(String qs) => translateHandlerErrors(
      handlers.handleGetSuggestionsForTonight(
        Request(
          'GET',
          Uri.parse('http://localhost/api/suggestions/tonight$qs'),
        ),
      ),
    );

    test('absent params use defaults and return 200', () async {
      final r = await tonight('');
      expect(r.statusCode, HttpStatus.ok);
      final body = jsonDecode(await r.readAsString()) as Map;
      expect(body['suggestions'], isEmpty); // no targets seeded
    });

    test(
      'valid boundary + enum + normalized values are accepted (200)',
      () async {
        for (final qs in [
          '?minScore=0&maxResults=1',
          '?minScore=100&maxResults=1000',
          '?sortMode=leastDataCollected&prioritizeIncomplete=false',
          '?sortMode=nearestTransit&prioritizeIncomplete=true',
          '?objectTypes=Galaxy,,Nebula', // blank entries are normalized away
        ]) {
          final r = await tonight(qs);
          expect(r.statusCode, HttpStatus.ok, reason: qs);
        }
      },
    );
  });

  // POST /api/suggestions/score-now and /score-night: a linked client's
  // requests to the host's target scorer.
  group('SuggestionHandlers scorer routes', () {
    test('a malformed scoring request is a 400 naming the field', () async {
      final handlers = SuggestionHandlers(ProviderContainer());
      for (final (handle, body) in [
        (handlers.handleScoreTargetsForNight, {'latitudeDeg': 'x'}),
        (handlers.handleScoreTargetsNow, {'latitudeDeg': 40}),
      ]) {
        final r = await translateHandlerErrors(
          handle(
            Request(
              'POST',
              Uri.parse('http://localhost/api/suggestions/score'),
              body: jsonEncode(body),
            ),
          ),
        );
        expect(r.statusCode, HttpStatus.badRequest);
        expect(await r.readAsString(), contains('must be'));
      }
    });
  });

  // GET /api/suggestions/ranked serves the host's own Plan > Tonight ranking
  // to linked clients in the TargetSuggestion shape they read back.
  group('SuggestionHandlers ranked', () {
    late SkotiqDatabase db;
    late ProviderContainer container;
    late SuggestionHandlers handlers;

    setUp(() async {
      db = SkotiqDatabase.forTesting(NativeDatabase.memory());
      await db.targetsDao.createTarget(
        TargetsCompanion.insert(name: 'Polaris field', ra: 2.53, dec: 89.26),
      );
      container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          appSettingsProvider.overrideWith(_LocatedSettings.new),
          targetScorerProvider.overrideWithValue(
            const TargetScorer(_EveryTargetUsable()),
          ),
        ],
      );
      handlers = SuggestionHandlers(container);
    });
    tearDown(() async {
      container.dispose();
      await db.close();
    });

    Future<Response> ranked(String qs) => translateHandlerErrors(
      handlers.handleGetRankedSuggestions(
        Request('GET', Uri.parse('http://localhost/api/suggestions/ranked$qs')),
      ),
    );

    test(
      'returns the ranking the host screen shows, readable by a client',
      () async {
        final r = await ranked('?minScore=0');
        expect(r.statusCode, HttpStatus.ok);
        final body = jsonDecode(await r.readAsString()) as Map<String, dynamic>;
        final rows = (body['suggestions'] as List).cast<Map<String, dynamic>>();
        expect(body['totalMatching'], rows.length);

        final local = await container.read(
          localTonightSuggestionsProvider(
            const TargetSuggestionConfig(minScore: 0),
          ).future,
        );
        final decoded = rows.map(TargetSuggestion.fromJson).toList();
        expect(decoded.map((s) => s.targetName), ['Polaris field']);
        expect(local.map((s) => s.targetName), ['Polaris field']);
        expect(
          decoded.single.totalScore,
          closeTo(local.single.totalScore, 0.5),
        );
        expect(decoded.single.visibility.hoursAboveMinAlt, isNotNull);
      },
    );

    // Field test 2026-12-16: the ranking took 14.2 s and 3.7 MB on every
    // call. A page of it is asked for, and the next call reuses the ranking.
    test('pages the ranking and ranks once for calls close together', () async {
      for (final name in ['M42', 'M78', 'NGC 2024']) {
        await db.targetsDao.createTarget(
          TargetsCompanion.insert(name: name, ra: 5.6, dec: -2.0),
        );
      }
      _EveryTargetUsable.nightRankings = 0;

      final whole =
          jsonDecode(await (await ranked('?minScore=0')).readAsString())
              as Map<String, dynamic>;
      expect(whole['totalMatching'], 4);
      expect(whole['suggestions'], hasLength(4));

      final page =
          jsonDecode(
                await (await ranked(
                  '?minScore=0&offset=1&limit=2',
                )).readAsString(),
              )
              as Map<String, dynamic>;
      expect(page['totalMatching'], 4);
      expect(page['offset'], 1);
      expect(
        (page['suggestions'] as List).map((s) => (s as Map)['targetName']),
        (whole['suggestions'] as List)
            .skip(1)
            .take(2)
            .map((s) => (s as Map)['targetName']),
      );
      expect(_EveryTargetUsable.nightRankings, 1);
    });

    test('ranks again once the kept ranking is old', () async {
      var now = DateTime.utc(2026, 12, 17, 3, 30);
      final timed = SuggestionHandlers(
        container,
        rankingKeptFor: const Duration(minutes: 5),
        now: () => now,
      );
      Future<void> ask() => timed.handleGetRankedSuggestions(
        Request(
          'GET',
          Uri.parse('http://localhost/api/suggestions/ranked?minScore=0'),
        ),
      );
      _EveryTargetUsable.nightRankings = 0;
      await ask();
      now = now.add(const Duration(minutes: 4));
      await ask();
      expect(_EveryTargetUsable.nightRankings, 1);
      now = now.add(const Duration(minutes: 2));
      // Minutes pass on a host; here the dropped ranking is let go first.
      await pumpEventQueue();
      await ask();
      expect(_EveryTargetUsable.nightRankings, 2);
    });

    test('refuses a page size of zero', () async {
      final r = await ranked('?limit=0');
      expect(r.statusCode, HttpStatus.badRequest);
    });

    test('rejects a malformed filter before ranking', () async {
      final r = await ranked('?maxMoonDistance=500');
      expect(r.statusCode, HttpStatus.badRequest);
      final body = jsonDecode(await r.readAsString()) as Map;
      expect(body['field'], 'maxMoonDistance');
    });
  });
}

/// A target scorer for the host's ranking route: the scoring itself is the
/// native sequencer's; every target here is usable for six hours.
class _EveryTargetUsable implements TargetScoring {
  const _EveryTargetUsable();

  static int nightRankings = 0;

  @override
  Future<List<ApiNightScore>> scoreTargetsForNight({
    required ApiNightSky sky,
    required List<ApiNightTarget> targets,
    required ApiScoringWeights weights,
  }) async => [
    if (++nightRankings > 0)
      for (final t in targets)
        ApiNightScore(
          targetId: t.id,
          totalScore: 60,
          altitudeScore: 60,
          moonDistanceScore: 60,
          transitProximityScore: 60,
          darknessScore: 60,
          airmassScore: 60,
          currentAltitudeDeg: 50,
          currentAzimuthDeg: 0,
          peakAltitudeDeg: 50,
          peakAzimuthDeg: 0,
          peakUnixMs: sky.nightStartUnixMs,
          hoursAboveFloor: 6,
          aboveFloorFromUnixMs: sky.nightStartUnixMs,
          aboveFloorUntilUnixMs: sky.nightStartUnixMs + 6 * 3600000,
          bestAirmass: 1.3,
          moonDistanceDeg: 90,
        ),
  ];

  @override
  Future<List<ApiTargetScoreNow>> rankSchedulerTargets({
    required double latitudeDeg,
    required double longitudeDeg,
    required int nowUnixMs,
    required List<ApiSchedulerTarget> targets,
    required ApiScoringWeights weights,
    required List<ApiFloorSample> floor,
  }) async => const [];
}
