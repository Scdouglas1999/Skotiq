part of '../scheduler_engine.dart';

/// Where a candidate stands at the evaluation instant and what the sky
/// around it is like.
final class _CandidateSky {
  const _CandidateSky({
    required this.altitudeDeg,
    required this.azimuthDeg,
    required this.hourAngleHours,
    required this.moonSeparationDeg,
    required this.moonIlluminationPercent,
    required this.hoursUntilBelowFloor,
  });

  final double altitudeDeg;
  final double azimuthDeg;
  final double hourAngleHours;
  final double moonSeparationDeg;
  final double moonIlluminationPercent;

  /// Null when the target does not sink below its floor.
  final double? hoursUntilBelowFloor;
}

extension _SchedulerEngineScoring on SchedulerEngine {
  /// The sky of every candidate at [now], by target id.
  Future<Map<int, _CandidateSky>> _skyAt(
    List<SchedulerCandidate> candidates,
    DateTime now,
  ) async {
    final floor = _floor;
    final moonIllumination = AstronomyCalculations.moonIllumination(now);
    final sky = <int, _CandidateSky>{};
    for (final c in candidates) {
      final (alt, az) = AstronomyCalculations.objectAltAz(
        raDeg: c.raHours * 15.0,
        decDeg: c.decDegrees,
        dt: now,
        latitudeDeg: _site.latitudeDegrees,
        longitudeDeg: _site.longitudeDegrees,
      );
      final left = floor
          .withTargetHorizon(_stepHorizonOf(c))
          .timeUntilBelow(
            raDeg: c.raHours * 15.0,
            decDeg: c.decDegrees,
            now: now,
            latitudeDeg: _site.latitudeDegrees,
            longitudeDeg: _site.longitudeDegrees,
          );
      sky[c.targetId] = _CandidateSky(
        altitudeDeg: alt,
        azimuthDeg: az,
        hourAngleHours: _hourAngleHours(c.raHours, now),
        moonSeparationDeg: _moonSeparationDegrees(
          raHours: c.raHours,
          decDegrees: c.decDegrees,
          now: now,
        ),
        moonIlluminationPercent: moonIllumination,
        hoursUntilBelowFloor: left == null ? null : left.inSeconds / 3600.0,
      );
    }
    return sky;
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
            if (sep < minSep) {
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
    final targetFloor = floor.withTargetHorizon(_stepHorizonOf(c));
    final altitudeFactor = _altitudeFactor(alt, targetFloor.atAzimuth(az));
    final meridianFactor = _meridianFactor(sky.hourAngleHours);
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

  double _hourAngleHours(double raHours, DateTime now) =>
      AstronomyCalculations.hourAngleHours(
        raHours,
        AstronomyCalculations.localSiderealTime(now, _site.longitudeDegrees),
      );

  /// Separation between a J2000 position and the Moon, both taken to the
  /// equinox of [now].
  double _moonSeparationDegrees({
    required double raHours,
    required double decDegrees,
    required DateTime now,
  }) {
    final (moonRa, moonDec, _) = AstronomyCalculations.moonPosition(now);
    final (ra, dec) = AstronomyCalculations.precessFromJ2000ToDate(
      raDeg: raHours * 15.0,
      decDeg: decDegrees,
      dt: now,
    );
    return AstronomyCalculations.angularSeparation(
      ra1Deg: ra,
      dec1Deg: dec,
      ra2Deg: moonRa,
      dec2Deg: moonDec,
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

  /// Altitude factor: 0 at the floor, 1 at 90°, sin² ramp between.
  double _altitudeFactor(double altDeg, double minAlt) {
    if (altDeg <= minAlt) return 0.0;
    if (altDeg >= 90.0) return 1.0;
    final normalized = (altDeg - minAlt) / (90.0 - minAlt);
    final s = math.sin(normalized * math.pi / 2);
    return s * s;
  }

  /// Meridian-proximity factor: 1 at the meridian, falling linearly to 0
  /// when hour angle reaches ±6h.
  double _meridianFactor(double hourAngleHours) {
    final absH = hourAngleHours.abs();
    if (absH >= 6.0) return 0.0;
    return 1.0 - (absH / 6.0);
  }

  /// Moon factor: penalty for being close to the moon, weighted by lunar
  /// illumination. Returns 1.0 when target is outside the avoidance
  /// radius OR the moon is dark (illumination ~0).
  (double, String) _moonFactor(_CandidateSky sky) {
    final sep = sky.moonSeparationDeg;
    final moonLit = sky.moonIlluminationPercent / 100.0;
    final radius = _config.moonAvoidanceRadiusDegrees;
    if (sep >= radius) {
      return (
        1.0,
        'sep ${sep.toStringAsFixed(0)}° ill ${(moonLit * 100).toStringAsFixed(0)}%',
      );
    }
    final closeness = 1.0 - (sep / radius);
    final penalty = closeness * moonLit;
    final factor = (1.0 - penalty).clamp(0.0, 1.0);
    return (
      factor,
      'sep ${sep.toStringAsFixed(0)}° ill ${(moonLit * 100).toStringAsFixed(0)}%',
    );
  }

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
