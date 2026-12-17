import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart' show withCatalogObjectTypes;
import 'package:shelf/shelf.dart';

import '../response_helpers.dart';
import 'host_site.dart';
import '../validation.dart';
import 'package:skotiq_remote_protocol/wire.dart';
import '../route_table.dart';

class SuggestionHandlers implements RouteSource {
  @override
  Map<ApiEndpoint, Function> get routes => {
    SuggestionApi.getSuggestionsForTonight: handleGetSuggestionsForTonight,
    SuggestionApi.getRankedSuggestions: handleGetRankedSuggestions,
    SuggestionApi.getConfig: handleGetConfig,
    SuggestionApi.getTargetScore: handleGetTargetScore,
    SuggestionApi.scoreTargetsNow: handleScoreTargetsNow,
    SuggestionApi.scoreTargetsForNight: handleScoreTargetsForNight,
  };

  final ProviderContainer container;

  SuggestionHandlers(
    this.container, {
    this.rankingKeptFor = _rankingKeptFor,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// How long a ranking served over the API is reused for the same filters.
  /// A night's ranking takes seconds on a rig's host (14.2 s in the field
  /// test of 2026-12-16), and a client pages through it or polls it. Nothing
  /// is kept alive in between, so a run's database writes rank nothing in
  /// the background; a site or catalog change shows within this time.
  final Duration rankingKeptFor;
  static const _rankingKeptFor = Duration(minutes: 5);
  final DateTime Function() _now;

  ({
    TargetSuggestionConfig config,
    DateTime at,
    List<TargetSuggestion> ranking,
  })?
  _lastRanking;

  Future<List<TargetSuggestion>> _ranking(TargetSuggestionConfig config) async {
    final now = _now();
    final last = _lastRanking;
    if (last != null &&
        last.config == config &&
        now.difference(last.at) < rankingKeptFor) {
      return last.ranking;
    }
    final subscription = container.listen(
      localTonightSuggestionsProvider(config).future,
      (_, _) {},
    );
    try {
      final ranking = await subscription.read();
      _lastRanking = (config: config, at: now, ranking: ranking);
      return ranking;
    } finally {
      subscription.close();
    }
  }

  /// Upper bound for the `maxResults` page size. Suggestions are computed over
  /// the user's own targets and sliced with `take(maxResults)`; 1000 is far more
  /// than any "tonight" list surfaces while keeping the value sane.
  static const int _maxSuggestionResults = 1000;

  // Why: a malformed `/api/suggestions/score/{targetId}` path would otherwise
  // surface a FormatException → 500. Throw BadRequestError so the middleware
  // returns a structured 400.

  /// A linked client's TargetScheduler preview, ranked by this host's scorer.
  Future<Response> handleScoreTargetsNow(Request request) async {
    final ranking = _readScoringRequest(
      await readJsonObject(request),
      TargetScoringWire.readRankRequest,
    );
    final scores = await const NativeTargetScoring().rankSchedulerTargets(
      latitudeDeg: ranking.latitudeDeg,
      longitudeDeg: ranking.longitudeDeg,
      nowUnixMs: ranking.nowUnixMs,
      targets: ranking.targets,
      weights: ranking.weights,
      floor: ranking.floor,
    );
    return jsonOk({'scores': TargetScoringWire.rankResponse(scores)});
  }

  /// A linked client's night ranking, scored by this host's scorer.
  Future<Response> handleScoreTargetsForNight(Request request) async {
    final night = _readScoringRequest(
      await readJsonObject(request),
      TargetScoringWire.readNightRequest,
    );
    final scores = await const NativeTargetScoring().scoreTargetsForNight(
      sky: night.sky,
      targets: night.targets,
      weights: night.weights,
    );
    return jsonOk({'scores': TargetScoringWire.nightResponse(scores)});
  }

  T _readScoringRequest<T>(
    Map<String, dynamic> body,
    T Function(Map<String, dynamic>) read,
  ) {
    try {
      return read(body);
    } on FormatException catch (e) {
      throw BadRequestError(
        field: 'body',
        expected: 'object',
        message: e.message,
      );
    } on TypeError {
      throw BadRequestError(
        field: 'body',
        expected: 'object',
        message: 'The scoring request has a field of the wrong type',
      );
    }
  }

  Future<Response> handleGetSuggestionsForTonight(Request request) async {
    // Validate every query parameter BEFORE touching the database so a
    // malformed request fails closed with a 400 and does no work. Each optional
    // param keeps its documented default only when absent; a supplied but
    // invalid value (NaN, out of the service range, a bogus sort mode, a
    // non-boolean flag) is a 400 rather than silently snapping to the default.
    final query = request.url.queryParameters;

    // Score is documented 0..100 (TargetSuggestionConfig.minScore).
    final minScore =
        optionalQueryDouble(query, 'minScore', min: 0, max: 100) ?? 0.0;
    // maxResults bounds `suggestions.take(maxResults)`: a negative would throw a
    // RangeError, so require a positive, sanely-bounded whole number.
    final maxResults =
        optionalQueryInt(
          query,
          'maxResults',
          min: 1,
          max: _maxSuggestionResults,
        ) ??
        20;
    // Absent means false; a supplied non-boolean is a 400.
    final prioritizeIncomplete =
        optionalQueryBool(query, 'prioritizeIncomplete') ?? false;

    final sortMode = _parseSortMode(query['sortMode']);

    final preferredObjectTypes = _parseObjectTypes(query['objectTypes']);

    final database = container.read(databaseProvider);

    final site = await hostSite(container);
    if (site == null) return noHostSite();
    final latitude = site.latitude;
    final longitude = site.longitude;

    final rows = await database.targetsDao.getAllTargets();
    if (rows.isEmpty) {
      return jsonOk({"suggestions": []});
    }

    final loggingService = container.read(loggingServiceProvider);
    final targets = await withCatalogObjectTypes(rows, loggingService);
    final sessions = await database.sessionsDao.getAllSessions();

    final config = TargetSuggestionConfig(
      minScore: minScore,
      sortMode: sortMode,
      prioritizeIncomplete: prioritizeIncomplete,
      preferredObjectTypes: preferredObjectTypes,
    );

    final suggestionService = container.read(targetSuggestionServiceProvider);

    final suggestions = await suggestionService.getSuggestionsForTonight(
      config: config,
      latitude: latitude,
      longitude: longitude,
      targets: targets,
      sessions: sessions,
      floor: container.read(altitudeFloorProvider),
    );

    final limited = suggestions.take(maxResults).toList();

    return jsonOk({
      "suggestions": limited.map((s) => _suggestionToJson(s)).toList(),
      "totalMatching": suggestions.length,
      "location": {"latitude": latitude, "longitude": longitude},
    });
  }

  // Sort mode must be a real enum member; an unknown value is a 400 rather
  // than silently defaulting to bestScore (which would hide a client typo).
  SuggestionSortMode _parseSortMode(String? sortModeStr) {
    if (sortModeStr == null || sortModeStr.isEmpty) {
      return SuggestionSortMode.bestScore;
    }
    for (final mode in SuggestionSortMode.values) {
      if (mode.name == sortModeStr) return mode;
    }
    throw BadRequestError(
      field: 'sortMode',
      expected: SuggestionSortMode.values.map((m) => m.name).join(', '),
      message: 'Unknown sortMode "$sortModeStr"',
    );
  }

  // Split, trim, and drop blank entries so an empty or comma-only value
  // (`objectTypes=` / `objectTypes=,,`) yields [] rather than a list of empty
  // strings that would never match a target.
  List<String> _parseObjectTypes(String? raw) => raw == null
      ? <String>[]
      : raw.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();

  /// `GET /api/suggestions/ranked`: the list a linked client shows on Plan >
  /// Tonight. It is the host's own ranking (catalog candidates, the active
  /// profile's optics, the horizon and target progress), in the
  /// `TargetSuggestion` JSON shape, so the client and host list the same
  /// targets with the same scores.
  Future<Response> handleGetRankedSuggestions(Request request) async {
    final query = request.url.queryParameters;
    const defaults = TargetSuggestionConfig();
    final config = TargetSuggestionConfig(
      minScore:
          optionalQueryDouble(query, 'minScore', min: 0, max: 100) ??
          defaults.minScore,
      maxMoonDistance: optionalQueryDouble(
        query,
        'maxMoonDistance',
        min: 0,
        max: 180,
      ),
      sortMode: _parseSortMode(query['sortMode']),
      prioritizeIncomplete:
          optionalQueryBool(query, 'prioritizeIncomplete') ??
          defaults.prioritizeIncomplete,
      preferredObjectTypes: _parseObjectTypes(query['objectTypes']),
    );

    // A page of the ranking; the whole of it when neither is given.
    final offset = optionalQueryInt(query, 'offset', min: 0) ?? 0;
    final limit = optionalQueryInt(query, 'limit', min: 1, max: 100000);

    // The ranking reads the observer location from the settings.
    await container.read(appSettingsProvider.future);
    final suggestions = await _ranking(config);
    final page = suggestions.skip(offset);
    return jsonOk({
      'suggestions': [
        for (final s in limit == null ? page : page.take(limit)) s.toJson(),
      ],
      'totalMatching': suggestions.length,
      'offset': offset,
    });
  }

  Future<Response> handleGetConfig(Request request) async {
    const config = TargetSuggestionConfig();

    return jsonOk({
      "config": {
        "minScore": config.minScore,
        "maxMoonDistance": config.maxMoonDistance,
        "sortMode": config.sortMode.name,
        "prioritizeIncomplete": config.prioritizeIncomplete,
        "preferredObjectTypes": config.preferredObjectTypes,
      },
    });
  }

  Future<Response> handleGetTargetScore(
    Request request,
    String targetId,
  ) async {
    final tid = requirePathInt(targetId, 'targetId');
    final database = container.read(databaseProvider);

    final target = await database.targetsDao.getTargetById(tid);
    if (target == null) {
      return jsonNotFound({"error": "Target not found: $targetId"});
    }

    final site = await hostSite(container);
    if (site == null) return noHostSite();
    final latitude = site.latitude;
    final longitude = site.longitude;

    final sessions = await database.sessionsDao.getSessionsForTarget(tid);

    final loggingService = container.read(loggingServiceProvider);
    final typed = await withCatalogObjectTypes([target], loggingService);
    final suggestionService = container.read(targetSuggestionServiceProvider);

    const config = TargetSuggestionConfig(
      minScore: -1000, // Include all scores
    );

    final suggestions = await suggestionService.getSuggestionsForTonight(
      config: config,
      latitude: latitude,
      longitude: longitude,
      targets: typed,
      sessions: sessions,
      // Scored wherever it stands: this answers for one target, not for
      // what is worth imaging tonight.
      floor: const AltitudeFloor(horizon: null, minimumDeg: -90),
    );

    if (suggestions.isEmpty) {
      return jsonOk({
        "targetId": tid,
        "targetName": target.name,
        "belowHorizon": null,
        "message":
            "Unable to score target - target may be below horizon or not visible tonight",
      });
    }

    final suggestion = suggestions.first;

    return jsonOk({
      "targetId": tid,
      "targetName": target.name,
      "suggestion": _suggestionToJson(suggestion),
    });
  }

  Map<String, dynamic> _suggestionToJson(TargetSuggestion s) {
    return {
      'targetId': s.targetId,
      'targetName': s.targetName,
      'catalogId': s.catalogId,
      'raHours': s.raHours,
      'decDegrees': s.decDegrees,
      'totalScore': s.totalScore,
      'scoreBreakdown': s.scoreBreakdown,
      'warnings': s.warnings
          .map((w) => {'message': w.message, 'severity': w.severity.name})
          .toList(),
      'visibility': {
        'currentAltitude': s.visibility.currentAltitude,
        'currentAzimuth': s.visibility.currentAzimuth,
        'transitAltitude': s.visibility.transitAltitude,
        'riseTime': s.visibility.riseTime?.millisecondsSinceEpoch,
        'transitTime': s.visibility.transitTime?.millisecondsSinceEpoch,
        'setTime': s.visibility.setTime?.millisecondsSinceEpoch,
        'isCircumpolar': s.visibility.isCircumpolar,
        'neverRises': s.visibility.neverRises,
        'airmass': s.visibility.airmass,
        'moonDistance': s.visibility.moonDistance,
      },
      'reasoning': s.reasoning,
      'dataProgress': s.dataProgress,
      'objectType': s.objectType,
      'magnitude': s.magnitude,
      'sizeArcmin': s.sizeArcmin,
      'constellation': s.constellation,
    };
  }
}
