part of '../scheduler_engine.dart';

/// Where a candidate stands at the evaluation instant and how the target
/// scorer rates its sky.
final class _CandidateSky {
  _CandidateSky(SchedulerTargetScore score)
    : altitudeDeg = score.altitudeDeg,
      azimuthDeg = score.azimuthDeg,
      altitudeScore = score.altitudeScore,
      transitProximityScore = score.transitProximityScore,
      moonDistanceScore = score.moonDistanceScore,
      moonSeparationDeg = score.moonDistanceDeg,
      moonIlluminationPercent = score.moonIlluminationPercent,
      hoursUntilBelowFloor = score.hoursUntilBelowFloor,
      nearMoon = score.skip == ApiScoreSkip.nearMoon;

  final double altitudeDeg;
  final double azimuthDeg;

  /// The scorer's axes, 0..100.
  final double altitudeScore;
  final double transitProximityScore;
  final double moonDistanceScore;

  final double moonSeparationDeg;
  final double moonIlluminationPercent;

  /// Null when the target does not sink below its floor.
  final double? hoursUntilBelowFloor;

  /// The candidate's Moon-separation constraint holds it: the Moon is up,
  /// lit and nearer than the constraint allows.
  final bool nearMoon;
}

extension _SchedulerEngineScoring on SchedulerEngine {
  /// The sky of every candidate at [now], by target id, from the target
  /// scorer: each held to the site's floor with its step horizon and to its
  /// Moon-separation constraint.
  Future<Map<int, _CandidateSky>> _skyAt(
    List<SchedulerCandidate> candidates,
    DateTime now,
  ) async {
    if (candidates.isEmpty) return const {};
    final floor = _floor;
    final w = _config.weights;
    final scores = await _scorer.rankSchedulerTargets(
      latitudeDeg: _site.latitudeDegrees,
      longitudeDeg: _site.longitudeDegrees,
      now: now,
      targets: [
        for (final c in candidates)
          SchedulerTarget(
            id: '${c.targetId}',
            name: c.name,
            raHours: c.raHours,
            decDegrees: c.decDegrees,
            floor: floor.withTargetHorizon(_stepHorizonOf(c)).asSamples(),
            minMoonSeparationDeg: _moonSeparationMinimumOf(c),
          ),
      ],
      weights: ScoringWeights(
        altitudeWeight: w.altitude,
        moonDistanceWeight: w.moon,
        transitProximityWeight: w.meridian,
        darknessWeight: 0,
        airmassWeight: 0,
      ),
      floor: floor.asSamples(),
    );
    return {for (final s in scores) int.parse(s.target.id): _CandidateSky(s)};
  }

  /// The largest separation [c]'s enabled Moon constraints ask for.
  double? _moonSeparationMinimumOf(SchedulerCandidate c) {
    double? minimum;
    for (final ct in c.constraints) {
      final sep = ct.moonSeparationMinDeg;
      if (!ct.enabled ||
          ct.kind != TargetConstraintKind.moonSeparationMin ||
          sep == null) {
        continue;
      }
      if (minimum == null || sep > minimum) minimum = sep;
    }
    return minimum;
  }

  TargetScore _scoreCandidate(
    SchedulerCandidate c,
    _CandidateSky sky,
    DateTime now,
  ) {
    final rejections = <SchedulerRejection>[];

    final alt = sky.altitudeDeg;
    final az = sky.azimuthDeg;

    // Hard constraint: the site's altitude floor in the target's direction.
    final floor = _floor;
    final floorDeg = floor.atAzimuth(az);
    if (alt < floorDeg) {
      final printedAlt = alt.toStringAsFixed(1);
      rejections.add(
        floor.followsHorizon
            ? SchedulerRejection(
                kind: SchedulerRejectionKind.behindHorizonProfile,
                reason:
                    'altitude $printedAlt° below horizon profile "Site horizon" (${floorDeg.toStringAsFixed(1)}° at az ${az.toStringAsFixed(0)}°)',
              )
            : SchedulerRejection.belowFloor(
                printedAltitude: double.parse(printedAlt),
                reason:
                    'altitude $printedAlt° below site minimum ${floorDeg.toStringAsFixed(1)}°',
              ),
      );
    }

    // Hard constraint: twilight / Sun altitude. Never image while the Sun is
    // above the configured darkness threshold. This makes the engine wait for
    // darkness at dusk and stop at dawn (the empty-eligible path in
    // _evaluateOnce stops the running sequence once every candidate is
    // rejected).
    final (sunAlt, _) = AstronomyCalculations.sunAltAz(
      dt: now,
      latitudeDeg: _site.latitudeDegrees,
      longitudeDeg: _site.longitudeDegrees,
    );
    if (sunAlt > _config.maxSunAltitudeDegrees) {
      rejections.add(
        SchedulerRejection(
          kind: SchedulerRejectionKind.other,
          reason:
              'Sun ${sunAlt.toStringAsFixed(1)}° above darkness limit ${_config.maxSunAltitudeDegrees.toStringAsFixed(1)}°: too bright to image',
        ),
      );
    }

    // Hard constraint: equipment / filter availability.
    final remainingByGoal = <IntegrationGoalProgress>[];
    for (var i = 0; i < c.goals.length; i++) {
      remainingByGoal.add(
        IntegrationGoalProgress(
          goal: c.goals[i],
          capturedCount: c.capturedCounts[i],
        ),
      );
    }
    final stillNeeded = remainingByGoal
        .where((p) => p.remainingFrames > 0)
        .toList();
    if (stillNeeded.isEmpty && c.goals.isNotEmpty) {
      rejections.add(
        const SchedulerRejection(
          kind: SchedulerRejectionKind.goalsComplete,
          reason: 'all integration goals complete',
        ),
      );
    }
    final hasUsableGoal = stillNeeded.isEmpty
        ? c
              .goals
              .isEmpty // no goals at all is fine - free-form imaging
        : stillNeeded.any((p) => _wheelTakes(p.goal, c.availableFilters));
    if (c.goals.isNotEmpty && !hasUsableGoal && stillNeeded.isNotEmpty) {
      final missingFilters = stillNeeded
          .map((p) => p.goal.filter)
          .toSet()
          .toList();
      rejections.add(
        SchedulerRejection(
          kind: SchedulerRejectionKind.filterMissing,
          reason:
              'required filter${missingFilters.length == 1 ? '' : 's'} not in '
              'equipment wheel (${missingFilters.join(", ")})',
        ),
      );
    }

    // Hard constraint: time-window / moon / horizon.
    final localTime = now.toUtc().add(_site.localOffset);
    double scheduledWindowBoost = 0.0;
    for (final ct in c.constraints.where((x) => x.enabled)) {
      switch (ct.kind) {
        case TargetConstraintKind.timeWindow:
          if (ct.timeWindow != null &&
              !ct.timeWindow!.containsLocal(localTime)) {
            rejections.add(
              SchedulerRejection(
                kind: SchedulerRejectionKind.outsideTimeWindow,
                reason:
                    'outside time window ${ct.timeWindow!.startMinutes ~/ 60}:${(ct.timeWindow!.startMinutes % 60).toString().padLeft(2, '0')}-${ct.timeWindow!.endMinutes ~/ 60}:${(ct.timeWindow!.endMinutes % 60).toString().padLeft(2, '0')}',
              ),
            );
          }
          break;
        case TargetConstraintKind.moonIlluminationMax:
          final moonLitPercent = sky.moonIlluminationPercent;
          if (ct.moonIlluminationMax != null &&
              moonLitPercent / 100.0 > ct.moonIlluminationMax!) {
            rejections.add(
              SchedulerRejection(
                kind: SchedulerRejectionKind.moonIllumination,
                reason:
                    'moon illumination ${moonLitPercent.toStringAsFixed(0)}% exceeds max ${(ct.moonIlluminationMax! * 100).toStringAsFixed(0)}%',
              ),
            );
          }
          break;
        case TargetConstraintKind.moonSeparationMin:
          final minSep = ct.moonSeparationMinDeg;
          if (minSep != null) {
            final sep = sky.moonSeparationDeg;
            if (sky.nearMoon && sep < minSep) {
              rejections.add(
                SchedulerRejection(
                  kind: SchedulerRejectionKind.moonSeparation,
                  reason:
                      'moon separation ${sep.toStringAsFixed(0)}° below minimum '
                      '${minSep.toStringAsFixed(0)}° '
                      '(moon ${sky.moonIlluminationPercent.toStringAsFixed(0)}% lit)',
                ),
              );
            }
          }
          break;
        case TargetConstraintKind.customHorizon:
          final profile = c.horizonProfiles[ct.customHorizonId];
          if (profile == null) {
            rejections.add(
              SchedulerRejection(
                kind: SchedulerRejectionKind.behindHorizonProfile,
                reason:
                    'horizon profile ${ct.customHorizonId} not loaded (orchestrator bug)',
              ),
            );
          } else {
            final minAlt = profile.minAltitudeAt(az);
            if (alt < minAlt) {
              rejections.add(
                SchedulerRejection(
                  kind: SchedulerRejectionKind.behindHorizonProfile,
                  reason:
                      'altitude ${alt.toStringAsFixed(1)}° below horizon profile "${profile.name}" (${minAlt.toStringAsFixed(1)}° at az ${az.toStringAsFixed(0)}°)',
                ),
              );
            }
          }
          break;
        case TargetConstraintKind.scheduledWindow:
          // Never a hard-fail — the window adds a score boost during its
          // active range and is silent otherwise. Selection forcing is
          // handled in _evaluateOnce via [_hasActiveScheduledWindow]. We
          // accumulate the boost here so an inactive window contributes
          // nothing.
          final sw = ct.scheduledWindow;
          if (sw != null && sw.containsUtc(now)) {
            scheduledWindowBoost += sw.priorityBoost.clamp(0.0, 1.0);
          }
          break;
      }
    }

    // Compute factors regardless so the UI can show them even on rejected
    // candidates. The target's floor is the site's with its step horizon.
    final altitudeFactor = sky.altitudeScore / 100.0;
    final meridianFactor = sky.transitProximityScore / 100.0;
    final (moonFactor, moonDetail) = _moonFactor(sky);
    final (timeFactor, timeDetail) = _timeRemainingFactor(sky);
    final filterFactor = _filterCoverageFactor(
      remainingByGoal,
      c.availableFilters,
    );
    final priorityFactor = _userPriorityFactor(c.userPriority);

    final w = _config.weights;
    final factors = <ScoreFactor>[
      ScoreFactor(
        name: 'altitude',
        value: altitudeFactor,
        weight: w.altitude,
        weighted: altitudeFactor * w.altitude,
        detail: 'alt ${alt.toStringAsFixed(1)}°',
      ),
      ScoreFactor(
        name: 'meridian',
        value: meridianFactor,
        weight: w.meridian,
        weighted: meridianFactor * w.meridian,
      ),
      ScoreFactor(
        name: 'moon',
        value: moonFactor,
        weight: w.moon,
        weighted: moonFactor * w.moon,
        detail: moonDetail,
      ),
      ScoreFactor(
        name: 'timeRemaining',
        value: timeFactor,
        weight: w.timeRemaining,
        weighted: timeFactor * w.timeRemaining,
        detail: timeDetail,
      ),
      ScoreFactor(
        name: 'filterCoverage',
        value: filterFactor,
        weight: w.filterCoverage,
        weighted: filterFactor * w.filterCoverage,
      ),
      ScoreFactor(
        name: 'userPriority',
        value: priorityFactor,
        weight: w.userPriority,
        weighted: priorityFactor * w.userPriority,
      ),
      if (scheduledWindowBoost > 0)
        ScoreFactor(
          name: 'scheduledWindow',
          value: scheduledWindowBoost.clamp(0.0, 1.0),
          weight: 1.0,
          weighted: scheduledWindowBoost.clamp(0.0, 1.0),
          detail: 'forced-window boost',
        ),
    ];
    // The sum of the weighted factors, not divided by the weight sum: a
    // heavier weight set gives a larger total.
    final total = factors.fold<double>(0, (sum, f) => sum + f.weighted);

    return TargetScore(
      targetId: c.targetId,
      targetName: c.name,
      totalScore: total,
      factors: factors,
      hardConstraintFailed: rejections.isNotEmpty,
      rejections: rejections,
    );
  }

  /// The horizon [c]'s step gives it, when an enabled constraint names a
  /// loaded one.
  HorizonProfile? _stepHorizonOf(SchedulerCandidate c) {
    for (final ct in c.constraints) {
      if (ct.enabled && ct.kind == TargetConstraintKind.customHorizon) {
        if (c.horizonProfiles[ct.customHorizonId] case final profile?) {
          return profile;
        }
      }
    }
    return null;
  }

  /// The site's altitude floor ([AltitudeFloor]): its horizon when one is
  /// set, otherwise the minimum altitude.
  AltitudeFloor get _floor => AltitudeFloor(
    horizon: _site.horizon,
    minimumDeg: _config.minAltitudeDegrees,
  );

  /// Moon factor: the scorer's Moon-distance axis, with the separation and
  /// the Moon's light as its detail.
  (double, String) _moonFactor(_CandidateSky sky) => (
    sky.moonDistanceScore / 100.0,
    'sep ${sky.moonSeparationDeg.toStringAsFixed(0)}° '
        'ill ${sky.moonIlluminationPercent.toStringAsFixed(0)}%',
  );

  /// Time-remaining factor: how many hours the target stays above the
  /// engine's min altitude tonight, divided by 10 (saturating at 1.0).
  /// Targets with <30 minutes left score very low.
  (double, String) _timeRemainingFactor(_CandidateSky sky) {
    final hours = (sky.hoursUntilBelowFloor ?? 24.0).clamp(0.0, 10.0);
    final factor = hours / 10.0;
    return (factor, 'visible ${hours.toStringAsFixed(2)} h');
  }

  /// Filter coverage factor: fraction of total goal frames still needed,
  /// gated by whether the equipment wheel can produce those filters.
  /// 1.0 when the target has the most uncaptured data available; 0.0 when
  /// fully imaged. Targets with no goals at all score a neutral 0.5 so
  /// they aren't ranked above an actively-incomplete target.
  double _filterCoverageFactor(
    List<IntegrationGoalProgress> progress,
    List<String> availableFilters,
  ) {
    if (progress.isEmpty) return 0.5;
    var totalNeeded = 0;
    var totalGoal = 0;
    for (final p in progress) {
      totalGoal += p.goal.frameCount;
      if (!_wheelTakes(p.goal, availableFilters)) continue;
      totalNeeded += p.remainingFrames;
    }
    if (totalGoal <= 0) return 0.5;
    return (totalNeeded / totalGoal).clamp(0.0, 1.0);
  }

  /// User priority factor: priority field (assumed 0..10) scaled into [0, 1].
  /// Values outside 0..10 are clamped — they're still meaningful, just
  /// saturated.
  double _userPriorityFactor(int priority) {
    final v = priority.clamp(0, 10);
    return v / 10.0;
  }
}
