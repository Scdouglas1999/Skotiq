import 'dart:math';

import 'package:flutter/foundation.dart' show compute;
import 'package:skotiq_astro/skotiq_astro.dart';

import '../database/database.dart';
import '../models/optical_config.dart';
import '../models/planning/target_suggestion.dart';
import '../models/site/altitude_floor.dart';
import 'target_scorer.dart';
import 'tonight_dark_window.dart';
import '../utils/logging_service.dart';

/// Service for generating target suggestions for tonight's imaging session.
///
/// Scores targets over the night with the app's [TargetScorer] (altitude,
/// moon distance, transit timing, usable hours and airmass).
/// Also factors in data collection progress to prioritize incomplete targets:
/// a target with integration goals reports its goal progress.
class TargetSuggestionService {
  final LoggingService _logging;
  final TargetScorer _scorer;
  final GoalProgressReader? _goalProgress;

  static const String _source = 'TargetSuggestionService';

  TargetSuggestionService({
    required LoggingService loggingService,
    required TargetScorer scorer,
    GoalProgressReader? goalProgress,
  }) : _logging = loggingService,
       _scorer = scorer,
       _goalProgress = goalProgress;

  /// Generate target suggestions for tonight based on the full night window.
  ///
  /// Instead of scoring at a single moment, this evaluates each target across
  /// the entire upcoming or current night (astronomical dusk to dawn). Targets
  /// are scored on their peak altitude, best airmass, transit timing relative
  /// to the night, and total imaging hours available.
  ///
  /// Parameters:
  /// - [config]: Configuration for filtering and sorting suggestions
  /// - [latitude]: Observer latitude in degrees
  /// - [longitude]: Observer longitude in degrees
  /// - [targets]: List of database targets to score
  /// - [sessions]: List of imaging sessions for progress calculation
  /// - [observationTime]: Time to calculate positions for (defaults to now)
  ///
  /// Returns a sorted list of [TargetSuggestion] objects matching the config criteria.
  Future<List<TargetSuggestion>> getSuggestionsForTonight({
    required TargetSuggestionConfig config,
    required double latitude,
    required double longitude,
    required List<DbTarget> targets,
    required List<ImagingSession> sessions,
    DateTime? observationTime,
    OpticalConfig? opticalConfig,
    required AltitudeFloor floor,
  }) async {
    if (targets.isEmpty) return [];
    final elapsed = Stopwatch()..start();
    _logging.debug(
      'Generating suggestions for ${targets.length} targets at lat=$latitude, lon=$longitude',
      source: _source,
    );
    final tonight = _TonightSuggestionScorer();
    final goalProgress = await _goalProgress?.call(targets) ?? const {};
    final suggestions = await tonight.score(
      scorer: _scorer,
      config: config,
      latitude: latitude,
      longitude: longitude,
      targets: targets,
      sessions: sessions,
      goalProgress: goalProgress,
      observationTime: observationTime ?? DateTime.now(),
      opticalConfig: opticalConfig,
      floor: floor,
    );
    for (final warning in tonight.warnings) {
      _logging.warning(warning, source: _source);
    }
    _logging.info(
      'Generated ${suggestions.length} suggestions from ${targets.length} '
      'targets in ${elapsed.elapsedMilliseconds}ms',
      source: _source,
    );
    return suggestions;
  }

  /// One catalog or library object as tonight's suggestion, scored and
  /// described like every suggestion of [getSuggestionsForTonight] but never
  /// filtered out. An object that never clears the floor tonight comes back
  /// with score 0 and no hours above it; one that could not be scored (no
  /// scorer on an unlinked phone) with score 0 and its time above the floor
  /// from [AltitudeFloor.windowAbove]. Null under midnight sun, when there is
  /// no night to plan.
  Future<TargetSuggestion?> forCatalogObject({
    required DbTarget target,
    required double latitude,
    required double longitude,
    required DateTime observationTime,
    required AltitudeFloor floor,
  }) async {
    final tonight = _TonightSuggestionScorer();
    final suggestion = await tonight.scoreOne(
      scorer: _scorer,
      target: target,
      goalProgress: await _goalProgress?.call([target]) ?? const {},
      latitude: latitude,
      longitude: longitude,
      observationTime: observationTime,
      floor: floor,
    );
    for (final warning in tonight.warnings) {
      _logging.warning(warning, source: _source);
    }
    return suggestion;
  }
}

/// The goal progress (0 to 1) of each of the given targets that has
/// integration goals, by target id.
typedef GoalProgressReader =
    Future<Map<int, double>> Function(List<DbTarget> targets);

/// Tonight's window with the Moon at its middle, in the catalog's J2000
/// frame like the targets it is measured from.
typedef _NightSky = ({
  _NightWindow night,
  DateTime middle,
  (double, double) moonJ2000,
  double moonIllumination,
});

typedef _SuggestionBuild = ({
  List<({DbTarget target, TargetScore score})> scored,
  TargetSuggestionConfig config,
  List<ImagingSession> sessions,
  Map<int, double> goalProgress,
  _NightWindow night,
  DateTime center,
  double latitude,
  double longitude,
  double moonIllumination,
  OpticalConfig? opticalConfig,
});

// A top-level callback keeps UI services and logging handles out of the worker.
({List<TargetSuggestion> suggestions, List<String> warnings}) _buildSuggestions(
  _SuggestionBuild request,
) {
  final builder = _TonightSuggestionScorer();
  final suggestions = builder.build(
    scored: request.scored,
    config: request.config,
    sessions: request.sessions,
    goalProgress: request.goalProgress,
    nightWindow: request.night,
    nightMid: request.center,
    latitude: request.latitude,
    longitude: request.longitude,
    moonIllumination: request.moonIllumination,
    opticalConfig: request.opticalConfig,
  );
  return (suggestions: suggestions, warnings: builder.warnings);
}

class _TonightSuggestionScorer {
  final warnings = <String>[];
  static const double _typicalExposureSecs = 300.0;

  Future<List<TargetSuggestion>> score({
    required TargetScorer scorer,
    required TargetSuggestionConfig config,
    required double latitude,
    required double longitude,
    required List<DbTarget> targets,
    required List<ImagingSession> sessions,
    required Map<int, double> goalProgress,
    required DateTime observationTime,
    OpticalConfig? opticalConfig,
    required AltitudeFloor floor,
  }) async {
    final now = observationTime;

    final sky = _nightSky(now, latitude, longitude);
    if (sky == null) return const [];
    final (
      night: nightWindow,
      middle: nightMid,
      :moonJ2000,
      :moonIllumination,
    ) = sky;

    final dbTargetOf = Map<CelestialObject, DbTarget>.identity();
    for (final target in targets) {
      dbTargetOf[_targetToCelestialObject(target)] = target;
    }
    // Only targets above the floor at some point of the night come back.
    final scores = await scorer.scoreForNight(
      NightScoringRequest(
        latitudeDeg: latitude,
        longitudeDeg: longitude,
        now: now,
        nightStart: nightWindow.start,
        nightEnd: nightWindow.end,
        moon: moonJ2000,
        moonIlluminationPercent: moonIllumination,
        floor: floor.asSamples(),
        targets: dbTargetOf.keys.toList(growable: false),
      ),
    );
    // Building a suggestion (rise and set, progress, reasoning) for thousands
    // of catalog targets would stall the UI, so it runs in the background.
    final built = await compute(_buildSuggestions, (
      scored: [
        for (final score in scores)
          if (dbTargetOf[score.target] case final target?)
            (target: target, score: score),
      ],
      config: config,
      sessions: sessions,
      goalProgress: goalProgress,
      night: nightWindow,
      center: nightMid,
      latitude: latitude,
      longitude: longitude,
      moonIllumination: moonIllumination,
      opticalConfig: opticalConfig,
    ), debugLabel: 'tonight-suggestions');
    warnings.addAll(built.warnings);
    return built.suggestions;
  }

  Future<TargetSuggestion?> scoreOne({
    required TargetScorer scorer,
    required DbTarget target,
    required Map<int, double> goalProgress,
    required double latitude,
    required double longitude,
    required DateTime observationTime,
    required AltitudeFloor floor,
  }) async {
    final sky = _nightSky(observationTime, latitude, longitude);
    if (sky == null) return null;
    final object = _targetToCelestialObject(target);
    List<TargetScore>? scores;
    try {
      scores = await scorer.scoreForNight(
        NightScoringRequest(
          latitudeDeg: latitude,
          longitudeDeg: longitude,
          now: observationTime,
          nightStart: sky.night.start,
          nightEnd: sky.night.end,
          moon: sky.moonJ2000,
          moonIlluminationPercent: sky.moonIllumination,
          floor: floor.asSamples(),
          targets: [object],
        ),
      );
    } catch (error) {
      warnings.add('Could not score ${target.name} for tonight: $error');
    }
    TargetScore unscored({AltitudeFloor? floor}) => _unscored(
      object,
      sky,
      now: observationTime,
      latitude: latitude,
      longitude: longitude,
      floor: floor,
    );
    final score = switch (scores) {
      [final scored, ...] => scored,
      // The scorer leaves out an object that never clears the floor.
      [] => unscored(),
      null => unscored(floor: floor),
    };
    return build(
      scored: [(target: target, score: score)],
      config: const TargetSuggestionConfig(),
      sessions: const [],
      goalProgress: goalProgress,
      nightWindow: sky.night,
      nightMid: sky.middle,
      latitude: latitude,
      longitude: longitude,
      moonIllumination: sky.moonIllumination,
      filtered: false,
    ).single;
  }

  _NightSky? _nightSky(DateTime now, double latitude, double longitude) {
    final night = _calculateNightWindow(now, latitude, longitude);
    if (night == null) return null;
    // The Moon at the middle of the night: it moves slowly.
    final middle = night.start.add(
      Duration(seconds: night.end.difference(night.start).inSeconds ~/ 2),
    );
    final (moonRaOfDate, moonDecOfDate, _) = AstronomyCalculations.moonPosition(
      middle,
    );
    return (
      night: night,
      middle: middle,
      moonJ2000: AstronomyCalculations.precessFromDateToJ2000(
        raDeg: moonRaOfDate,
        decDeg: moonDecOfDate,
        dt: middle,
      ),
      moonIllumination: AstronomyCalculations.moonIllumination(middle),
    );
  }

  /// [object] with score 0: where it stands now, its highest point of the
  /// night (its culmination when that falls in the night, else the higher end
  /// of the night) and, given the [floor], its longest stretch above it in
  /// the night; with no floor, no time above it.
  TargetScore _unscored(
    CelestialObject object,
    _NightSky sky, {
    required DateTime now,
    required double latitude,
    required double longitude,
    AltitudeFloor? floor,
  }) {
    final raDeg = object.coordinates.raDegrees;
    final decDeg = object.coordinates.dec;
    double altitudeAt(DateTime t) => AstronomyCalculations.objectAltAz(
      raDeg: raDeg,
      decDeg: decDeg,
      dt: t,
      latitudeDeg: latitude,
      longitudeDeg: longitude,
    ).$1;
    final (altitude, azimuth) = AstronomyCalculations.objectAltAz(
      raDeg: raDeg,
      decDeg: decDeg,
      dt: now,
      latitudeDeg: latitude,
      longitudeDeg: longitude,
    );
    final pass = AstronomyCalculations.calculateObjectVisibilityAround(
      raDeg: raDeg,
      decDeg: decDeg,
      center: sky.middle,
      latitudeDeg: latitude,
      longitudeDeg: longitude,
    );
    final transit = pass.transitTime;
    final peak =
        transit != null &&
            !transit.isBefore(sky.night.start) &&
            !transit.isAfter(sky.night.end)
        ? altitudeAt(transit)
        : max(altitudeAt(sky.night.start), altitudeAt(sky.night.end));
    final above = floor?.windowAbove(
      raDeg: raDeg,
      decDeg: decDeg,
      from: sky.night.start,
      until: sky.night.end,
      latitudeDeg: latitude,
      longitudeDeg: longitude,
    );
    return TargetScore(
      target: object,
      totalScore: 0,
      altitudeScore: 0,
      moonDistanceScore: 0,
      transitProximityScore: 0,
      darknessScore: 0,
      airmassScore: 0,
      warnings: const [],
      visibility: TargetVisibilityInfo(
        currentAltitude: altitude,
        currentAzimuth: azimuth,
        airmass: AstronomyCalculations.airmass(altitude),
        moonDistance: AstronomyCalculations.angularSeparation(
          ra1Deg: raDeg,
          dec1Deg: decDeg,
          ra2Deg: sky.moonJ2000.$1,
          dec2Deg: sky.moonJ2000.$2,
        ),
        peakAltitude: peak,
        hoursAboveMinAlt: above == null
            ? 0
            : above.end.difference(above.start).inSeconds / 3600,
        aboveFloorFrom: above?.start,
        aboveFloorUntil: above?.end,
      ),
    );
  }

  List<TargetSuggestion> build({
    required List<({DbTarget target, TargetScore score})> scored,
    required TargetSuggestionConfig config,
    required List<ImagingSession> sessions,
    required Map<int, double> goalProgress,
    required _NightWindow nightWindow,
    required DateTime nightMid,
    required double latitude,
    required double longitude,
    required double moonIllumination,
    OpticalConfig? opticalConfig,
    bool filtered = true,
  }) {
    double? fovShortAxisArcmin;
    final fov = opticalConfig?.fieldOfView;
    if (fov != null) {
      fovShortAxisArcmin = min(fov.$1, fov.$2) * 60.0;
    }

    final suggestions = <TargetSuggestion>[];

    for (final (:target, :score) in scored) {
      if (filtered && score.totalScore < config.minScore) {
        continue;
      }

      // A star with no angular size is a point source, not a deep-sky
      // imaging subject; it is only offered when the user asked for stars.
      final type = DsoType.parse(target.objectType);
      if (filtered &&
          config.preferredObjectTypes.isEmpty &&
          (type == DsoType.star || type == DsoType.doubleStar) &&
          (target.sizeArcmin == null || target.sizeArcmin! <= 0)) {
        continue;
      }

      if (filtered && config.preferredObjectTypes.isNotEmpty) {
        // A preferred type names an object type ("Galaxy Pair") or a kind
        // ("Cluster"); either selects every target of that kind. A target
        // type no catalog names ("Spiral galaxy") matches by its text.
        final kind = type?.kind;
        final freeText = target.objectType?.toLowerCase();
        final matches = config.preferredObjectTypes.any(
          (wanted) => kind == null
              ? freeText != null && freeText.contains(wanted.toLowerCase())
              : (DsoType.parse(wanted)?.kind ?? DsoKind.parse(wanted)) == kind,
        );
        if (!matches) {
          continue;
        }
      }

      final dataProgress =
          goalProgress[target.id] ??
          _calculateDataProgress(target.id, target, sessions);
      final shown = _withRiseSetAndWarnings(
        score,
        nightWindow,
        center: nightMid,
        latitude: latitude,
        longitude: longitude,
        moonIllumination: moonIllumination,
      );

      double adjustedTotalScore = score.totalScore;
      double? framingFitScore;
      final tags = <String>[];

      if (fovShortAxisArcmin != null && fovShortAxisArcmin > 0) {
        framingFitScore = _scoreFramingFit(
          target.sizeArcmin,
          fovShortAxisArcmin,
        );
        const framingWeight = 0.08;
        const scaleFactor = 1.0 / (1.0 + framingWeight);
        adjustedTotalScore =
            (score.totalScore + framingFitScore * framingWeight) * scaleFactor;

        // Tag targets that overflow the FOV as mosaic candidates
        if (target.sizeArcmin != null && target.sizeArcmin! > 0) {
          final fillRatio = target.sizeArcmin! / fovShortAxisArcmin;
          if (fillRatio > 1.0) {
            tags.add('Mosaic recommended');
          }
        }
      }

      final reasoning = _generateNightReasoning(
        shown,
        dataProgress,
        nightWindow,
        moonIllumination: moonIllumination,
        framingFitScore: framingFitScore,
        targetSizeArcmin: target.sizeArcmin,
        fovShortAxisArcmin: fovShortAxisArcmin,
      );

      final scoreBreakdown = <String, double>{
        'altitude': score.altitudeScore,
        'moonDistance': score.moonDistanceScore,
        'transitProximity': score.transitProximityScore,
        'darkness': score.darknessScore,
        'airmass': score.airmassScore,
        if (framingFitScore != null) 'framingFit': framingFitScore,
      };

      final suggestion = TargetSuggestion(
        targetId: target.id,
        targetName: target.name,
        catalogId: target.catalogId,
        raHours: target.ra,
        decDegrees: target.dec,
        totalScore: adjustedTotalScore,
        scoreBreakdown: scoreBreakdown,
        warnings: shown.warnings,
        visibility: shown.visibility,
        reasoning: reasoning,
        dataProgress: dataProgress,
        objectType: target.objectType,
        magnitude: target.magnitude,
        sizeArcmin: target.sizeArcmin,
        constellation: target.constellation,
        tags: tags,
      );

      suggestions.add(suggestion);
    }

    _sortSuggestions(suggestions, config.sortMode, config.prioritizeIncomplete);

    return suggestions;
  }

  /// [score] with the rise, culmination and set nearest [center] by the app's
  /// visibility rule, and the warnings they and the night's figures call for.
  TargetScore _withRiseSetAndWarnings(
    TargetScore score,
    _NightWindow night, {
    required DateTime center,
    required double latitude,
    required double longitude,
    required double moonIllumination,
  }) {
    final figures = score.visibility;
    final pass = AstronomyCalculations.calculateObjectVisibilityAround(
      raDeg: score.target.coordinates.raDegrees,
      decDeg: score.target.coordinates.dec,
      center: center,
      latitudeDeg: latitude,
      longitudeDeg: longitude,
    );
    final peak = figures.peakAltitude ?? figures.currentAltitude;
    return TargetScore(
      target: score.target,
      totalScore: score.totalScore,
      altitudeScore: score.altitudeScore,
      moonDistanceScore: score.moonDistanceScore,
      transitProximityScore: score.transitProximityScore,
      darknessScore: score.darknessScore,
      airmassScore: score.airmassScore,
      warnings: nightWarnings(
        peakAlt: peak,
        bestAirmass: figures.bestAirmass ?? double.infinity,
        moonDist: figures.moonDistance,
        moonIllumination: moonIllumination,
        visibility: pass,
        // Night scores always carry their hours above the floor.
        hoursAboveMin: figures.hoursAboveMinAlt!,
        nightStart: night.start,
        nightEnd: night.end,
        firstObservableTime: figures.aboveFloorFrom,
      ),
      visibility: TargetVisibilityInfo(
        currentAltitude: figures.currentAltitude,
        currentAzimuth: figures.currentAzimuth,
        transitAltitude: pass.transitAltitude,
        riseTime: pass.riseTime,
        transitTime: pass.transitTime,
        setTime: pass.setTime,
        isCircumpolar: pass.isCircumpolar,
        neverRises: pass.neverRises,
        airmass: figures.airmass,
        moonDistance: figures.moonDistance,
        peakAltitude: figures.peakAltitude,
        peakAzimuth: figures.peakAzimuth,
        peakAltitudeTime: figures.peakAltitudeTime,
        hoursAboveMinAlt: figures.hoursAboveMinAlt,
        aboveFloorFrom: figures.aboveFloorFrom,
        aboveFloorUntil: figures.aboveFloorUntil,
        bestAirmass: figures.bestAirmass,
      ),
    );
  }

  CelestialObject _targetToCelestialObject(DbTarget target) {
    // Target.ra is in decimal hours, Target.dec is in decimal degrees
    final coordinate = CelestialCoordinate(ra: target.ra, dec: target.dec);

    final dsoType = DsoType.parse(target.objectType) ?? DsoType.other;

    return DeepSkyObject(
      id: target.id.toString(),
      name: target.name,
      coordinates: coordinate,
      type: dsoType,
      magnitude: target.magnitude,
      sizeArcMin: target.sizeArcmin,
      constellation: target.constellation,
      catalogIds: target.catalogId != null ? [target.catalogId!] : [],
    );
  }

  /// Calculate data collection progress for a target.
  ///
  /// Returns a value from 0.0 (no data) to 1.0 (complete).
  double _calculateDataProgress(
    int targetId,
    DbTarget target,
    List<ImagingSession> sessions,
  ) {
    double totalIntegrationSecs = 0;
    for (final session in sessions) {
      if (session.targetId == targetId) {
        totalIntegrationSecs += session.totalIntegrationSecs;
      }
    }

    // Also include any integration time already stored on the target itself
    totalIntegrationSecs += target.totalIntegrationSecs;

    final plannedSubs = target.totalPlannedSubs;
    if (plannedSubs <= 0) {
      if (totalIntegrationSecs > 0) {
        // We have data but no plan - show as partially complete
        return 0.1; // 10% to indicate some data exists
      }
      return 0.0;
    }

    final expectedTotalSecs = plannedSubs * _typicalExposureSecs;
    final progress = totalIntegrationSecs / expectedTotalSecs;

    return progress.clamp(0.0, 1.0);
  }

  /// The night window (astronomical dusk to dawn) at [now]: the night in
  /// progress, or once its dark has ended, the coming one
  /// ([AstronomyCalculations.nightAt]), falling back to nautical or civil
  /// twilight at high latitudes. Polar night takes the planners' clock window
  /// ([polarNightClockWindow]); under midnight sun there is none, and Smart
  /// Night refuses the same night.
  _NightWindow? _calculateNightWindow(
    DateTime now,
    double latitude,
    double longitude,
  ) {
    final night = planningNight(
      now: now,
      latitudeDeg: latitude,
      longitudeDeg: longitude,
    );
    if (night == null) {
      warnings.add(midnightSunNotice);
      return null;
    }
    return _NightWindow(start: night.start, end: night.end);
  }

  /// Extract the best available night bounds from twilight times.
  /// Prefers astronomical darkness, falls back to nautical then civil.
  String _generateNightReasoning(
    TargetScore score,
    double dataProgress,
    _NightWindow nightWindow, {
    required double moonIllumination,
    double? framingFitScore,
    double? targetSizeArcmin,
    double? fovShortAxisArcmin,
  }) {
    final parts = <String>[];

    final peakAlt =
        score.visibility.peakAltitude ?? score.visibility.currentAltitude;
    if (peakAlt >= 60) {
      parts.add('Excellent peak altitude (${peakAlt.toStringAsFixed(0)}°)');
    } else if (peakAlt >= 45) {
      parts.add('High peak altitude (${peakAlt.toStringAsFixed(0)}°)');
    } else if (peakAlt >= 30) {
      parts.add('Good peak altitude (${peakAlt.toStringAsFixed(0)}°)');
    } else {
      parts.add('Low peak altitude (${peakAlt.toStringAsFixed(0)}°)');
    }

    // Moon: separation AND illumination. Separation alone reads as good news
    // on a full-moon night ("far from moon (101°)") when the whole sky is
    // washed out, so the phase is always stated alongside it.
    final moonDist = score.visibility.moonDistance;
    final illum = moonIllumination.clamp(0.0, 100.0);
    final moonPhase = '${illum.toStringAsFixed(0)}% moon';
    if (moonDist >= 90) {
      parts.add('far from the $moonPhase (${moonDist.toStringAsFixed(0)}°)');
    } else if (moonDist >= 60) {
      parts.add(
        'good separation from the $moonPhase (${moonDist.toStringAsFixed(0)}°)',
      );
    } else if (moonDist >= 30) {
      parts.add('$moonPhase nearby (${moonDist.toStringAsFixed(0)}°)');
    } else {
      parts.add('close to the $moonPhase (${moonDist.toStringAsFixed(0)}°)');
    }

    // Transit timing relative to the night
    final transitTime = score.visibility.transitTime;
    if (transitTime != null) {
      if (transitTime.isAfter(nightWindow.start) &&
          transitTime.isBefore(nightWindow.end)) {
        final hour = transitTime.hour.toString().padLeft(2, '0');
        final minute = transitTime.minute.toString().padLeft(2, '0');
        parts.add('transits at $hour:$minute tonight');
      }
    }

    var reasoning = parts.join(', ');
    if (reasoning.isNotEmpty) {
      reasoning = '${reasoning[0].toUpperCase()}${reasoning.substring(1)}.';
    }

    final hoursAbove = score.visibility.hoursAboveMinAlt;
    if (hoursAbove != null && hoursAbove > 0) {
      reasoning +=
          ' ${hoursAbove.toStringAsFixed(1)} hours above the altitude floor.';
    }

    // Bright-moon disclosure, independent of separation. A wide separation does
    // not rescue a broadband target under a bright moon: the sky background is
    // elevated across the whole sky. Saying nothing at all made a full-moon
    // night read exactly like a new-moon night.
    if (illum >= 65) {
      reasoning +=
          ' Sky background is elevated by the '
          '${illum.toStringAsFixed(0)}%-illuminated moon; narrowband filters '
          'will fare much better than broadband tonight.';
    }

    if (dataProgress > 0) {
      final pct = (dataProgress * 100).toStringAsFixed(0);
      reasoning += ' $pct% of planned data collected.';
    } else {
      reasoning += ' No data collected yet.';
    }

    // Framing fit note
    if (framingFitScore != null && fovShortAxisArcmin != null) {
      if (targetSizeArcmin != null && targetSizeArcmin > 0) {
        final fillPct = (targetSizeArcmin / fovShortAxisArcmin * 100)
            .toStringAsFixed(0);
        if (framingFitScore >= 80) {
          reasoning += ' Well-framed at $fillPct% of FOV.';
        } else if (framingFitScore >= 50) {
          reasoning += ' Fills $fillPct% of FOV.';
        } else {
          reasoning += ' May not frame ideally ($fillPct% of FOV).';
        }
      }
    }

    final criticalWarnings = score.warnings
        .where(
          (w) =>
              w.severity == WarningSeverity.critical ||
              w.severity == WarningSeverity.warning,
        )
        .toList();
    if (criticalWarnings.isNotEmpty) {
      final warningMsg = criticalWarnings.first.message;
      reasoning += ' Note: $warningMsg';
    }

    return reasoning;
  }

  /// Score how well a target's angular size fits the field of view.
  ///
  /// Returns a score from 1-100 based on the fill ratio
  /// (target size / FOV short axis). The curve is intentionally asymmetric:
  /// overflow targets (larger than FOV) are penalized gently because
  /// imaging a portion of a large nebula is common and produces great
  /// results. Undersized targets are penalized more heavily because a
  /// tiny speck genuinely isn't a good match for the setup.
  ///
  /// The curve is continuous with many brackets for smooth transitions:
  ///
  /// Overflow side (gentle):
  /// - >200% fill: 50 (neutral — no penalty for huge targets)
  /// - 100-200% fill: 50→60 (overflows but imageable)
  /// - 90-100% fill: 60→70 (barely fits)
  ///
  /// Upper ideal zone:
  /// - 75-90% fill: 70→80 (tight)
  /// - 60-75% fill: 80→100 (good)
  ///
  /// Sweet spot:
  /// - 40-60% fill: 100 (ideal framing)
  ///
  /// Lower zone (steeper penalty):
  /// - 30-40% fill: 85→100 (good but slightly small)
  /// - 20-30% fill: 75→85 (decent but small)
  /// - 10-20% fill: 45→75 (small for the setup)
  /// - 5-10% fill: 20→45 (very small)
  /// - <5% fill: 1→20 (tiny speck)
  ///
  /// - No size data: 50 (neutral)
  double _scoreFramingFit(double? targetSizeArcmin, double fovShortAxisArcmin) {
    if (targetSizeArcmin == null || targetSizeArcmin <= 0) return 50; // neutral

    final fillRatio = targetSizeArcmin / fovShortAxisArcmin;

    // Sweet spot
    if (fillRatio >= 0.40 && fillRatio <= 0.60) return 100;

    // Above sweet spot (tight side, gentle dropoff)
    if (fillRatio > 0.60 && fillRatio <= 0.75) {
      // 100→80
      return 100 - ((fillRatio - 0.60) / 0.15) * 20;
    }
    if (fillRatio > 0.75 && fillRatio <= 0.90) {
      // 80→70
      return 80 - ((fillRatio - 0.75) / 0.15) * 10;
    }
    if (fillRatio > 0.90 && fillRatio <= 1.0) {
      // 70→60
      return 70 - ((fillRatio - 0.90) / 0.10) * 10;
    }

    // Overflow side (gentle — large targets are still great)
    if (fillRatio > 1.0 && fillRatio <= 2.0) {
      // 60→50
      return 60 - ((fillRatio - 1.0) / 1.0) * 10;
    }
    if (fillRatio > 2.0) {
      // Neutral — no meaningful penalty for huge targets
      return 50;
    }

    // Below sweet spot (steeper penalty — small targets)
    if (fillRatio >= 0.30 && fillRatio < 0.40) {
      // 85→100
      return 85 + ((fillRatio - 0.30) / 0.10) * 15;
    }
    if (fillRatio >= 0.20 && fillRatio < 0.30) {
      // 75→85
      return 75 + ((fillRatio - 0.20) / 0.10) * 10;
    }
    if (fillRatio >= 0.10 && fillRatio < 0.20) {
      // 45→75
      return 45 + ((fillRatio - 0.10) / 0.10) * 30;
    }
    if (fillRatio >= 0.05 && fillRatio < 0.10) {
      // 20→45
      return 20 + ((fillRatio - 0.05) / 0.05) * 25;
    }

    // Tiny speck
    // 1→20
    return 1 + (fillRatio / 0.05) * 19;
  }

  void _sortSuggestions(
    List<TargetSuggestion> suggestions,
    SuggestionSortMode sortMode,
    bool prioritizeIncomplete,
  ) {
    suggestions.sort((a, b) {
      // If prioritizing incomplete, put targets with less data first
      if (prioritizeIncomplete) {
        // Only prioritize if one is significantly more complete than the other
        if ((a.dataProgress - b.dataProgress).abs() > 0.2) {
          // Less complete targets get priority
          final progressComparison = a.dataProgress.compareTo(b.dataProgress);
          if (progressComparison != 0) {
            return progressComparison;
          }
        }
      }

      switch (sortMode) {
        case SuggestionSortMode.bestScore:
          return b.totalScore.compareTo(a.totalScore);

        case SuggestionSortMode.highestAltitude:
          // Use peak altitude (night-aware) if available, else current altitude
          final aAlt =
              a.visibility.peakAltitude ?? a.visibility.currentAltitude;
          final bAlt =
              b.visibility.peakAltitude ?? b.visibility.currentAltitude;
          return bAlt.compareTo(aAlt);

        case SuggestionSortMode.nearestTransit:
          // Sort by transit time (earlier transits first for planning)
          final aTransit = a.visibility.transitTime;
          final bTransit = b.visibility.transitTime;
          if (aTransit == null && bTransit == null) return 0;
          if (aTransit == null) return 1;
          if (bTransit == null) return -1;
          return aTransit.compareTo(bTransit);

        case SuggestionSortMode.leastDataCollected:
          return a.dataProgress.compareTo(b.dataProgress);
      }
    });
  }
}

/// Internal representation of the night window for scoring.
class _NightWindow {
  final DateTime start;
  final DateTime end;

  const _NightWindow({required this.start, required this.end});
}
