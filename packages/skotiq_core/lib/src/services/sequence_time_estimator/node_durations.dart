part of '../sequence_time_estimator.dart';

extension _SequenceTimeEstimatorNodeDurations on SequenceTimeEstimator {
  /// Process a single node and its children, returning the time after completion.
  ///
  /// [windowEnd] is when the enclosing target's window closes (its end
  /// condition, or the dawn park): nothing under the target starts after it,
  /// and a Smart Exposure stops at it.
  DateTime _processNode({
    required SequenceNode node,
    required Sequence sequence,
    required DateTime currentTime,
    required List<NodeTiming> timings,
    required String? currentTargetHeaderId,
    required String? loopIterationNote,
    required _LocationContext? locationContext,
    DateTime? windowEnd,
  }) {
    if (!node.isEnabled) {
      return currentTime;
    }

    if (node is TargetHeaderNode) {
      final span = _targetSpan(node, currentTime, locationContext);
      // The runtime skips the target: its end condition already holds, its
      // start never comes, or the run ends first. It takes no time.
      if (span == null) return currentTime;
      currentTime = span.start;
      windowEnd = _minDate(span.end, windowEnd);
    }

    final targetId = node is TargetHeaderNode ? node.id : currentTargetHeaderId;

    var nodeDuration = _estimateNodeDuration(
      node,
      currentTime,
      locationContext,
    );
    var openEnded = false;
    if (node is SmartExposureNode && node.plans.isNotEmpty) {
      // A Smart Exposure checks its target's window between frames, so it
      // stops when the window closes. "Loop until stopped" without a budget
      // runs exactly until then; with no window to stop it the estimate has
      // one rotation and says it is open-ended.
      final left = windowEnd?.difference(currentTime);
      if (node.loopUntilStopped && node.integrationBudgetSecs <= 0) {
        if (left != null) {
          nodeDuration = left.isNegative ? Duration.zero : left;
        } else {
          openEnded = true;
        }
      } else if (left != null && nodeDuration > left) {
        nodeDuration = left.isNegative ? Duration.zero : left;
      }
    }

    if (nodeDuration.inSeconds > 0) {
      final endTime = currentTime.add(nodeDuration);
      final warnings = <String>[];

      if (loopIterationNote != null) {
        warnings.add(loopIterationNote);
      }

      timings.add(
        NodeTiming(
          nodeId: node.id,
          nodeName: node.name,
          nodeType: node.nodeType,
          estimatedStart: currentTime,
          estimatedEnd: endTime,
          duration: nodeDuration,
          warnings: warnings.isNotEmpty ? warnings : null,
          targetHeaderId: targetId,
          openEnded: openEnded,
        ),
      );

      currentTime = endTime;
    }

    if (node.childIds.isNotEmpty) {
      final children = sequence.getChildren(node.id);

      // Handle loop nodes specially - the timeline still renders detail for a
      // SINGLE iteration (with a "1 of N" warning), but the cumulative clock
      // must advance by the full loop so downstream nodes + the
      // meridian/dawn conflict checks see the real end time: advancing one
      // pass under-reports a loop by its pass count ([loopPasses]: a count, or
      // the passes an integration target takes). For loops that run by time
      // or sky the pass count is not known statically, so the single-pass
      // estimate stands and the warning note says so.
      if (node is LoopNode) {
        final loopNote = _getLoopIterationNote(node);
        if (node.conditionType == LoopConditionType.untilTime) {
          final deadline = _minDate(node.repeatUntil, windowEnd);
          if (deadline != null) {
            final loopStart = currentTime;
            if (!deadline.isAfter(loopStart)) return loopStart;
            final duration = deadline.difference(loopStart);
            timings.add(
              NodeTiming(
                nodeId: node.id,
                nodeName: node.name,
                nodeType: node.nodeType,
                estimatedStart: loopStart,
                estimatedEnd: deadline,
                duration: duration,
                warnings: [loopNote],
                targetHeaderId: targetId,
              ),
            );
            // One pass is drawn inside the loop. Its time is not added
            // past the deadline: shutdown and the next step start then.
            final drawnFrom = timings.length;
            var cursor = loopStart;
            for (final child in children) {
              if (_windowClosed(deadline, cursor)) break;
              cursor = _processNode(
                node: child,
                sequence: sequence,
                currentTime: cursor,
                timings: timings,
                currentTargetHeaderId: targetId,
                loopIterationNote: loopNote,
                locationContext: locationContext,
                windowEnd: deadline,
              );
            }
            for (var i = drawnFrom; i < timings.length; i++) {
              final timing = timings[i];
              if (!timing.estimatedEnd.isAfter(deadline)) continue;
              final clipped = deadline.difference(timing.estimatedStart);
              timings[i] = NodeTiming(
                nodeId: timing.nodeId,
                nodeName: timing.nodeName,
                nodeType: timing.nodeType,
                estimatedStart: timing.estimatedStart,
                estimatedEnd: deadline,
                duration: clipped.isNegative ? Duration.zero : clipped,
                warnings: timing.warnings,
                targetHeaderId: timing.targetHeaderId,
                openEnded: timing.openEnded,
              );
            }
            return deadline;
          }
        }
        final loopStartTime = currentTime;
        for (final child in children) {
          if (_windowClosed(windowEnd, currentTime)) break;
          currentTime = _processNode(
            node: child,
            sequence: sequence,
            currentTime: currentTime,
            timings: timings,
            currentTargetHeaderId: targetId,
            loopIterationNote: loopNote,
            locationContext: locationContext,
            windowEnd: windowEnd,
          );
        }
        final iterations = loopPasses(node, sequence.nodes) ?? 1;
        if (iterations > 1) {
          final singlePass = currentTime.difference(loopStartTime);
          // Advance the clock by the remaining (passes - 1) passes' worth of
          // body time. The first pass is already reflected in `currentTime`
          // (and rendered in the timeline).
          currentTime = currentTime.add(singlePass * (iterations - 1));
        }
        // The target's window ends a loop inside it at the next boundary.
        if (windowEnd != null && currentTime.isAfter(windowEnd)) {
          currentTime = windowEnd;
        }
      } else if (node is ParallelNode) {
        // The children run at once, so the block ends with its longest one.
        final blockStart = currentTime;
        var blockEnd = blockStart;
        if (!_windowClosed(windowEnd, blockStart)) {
          for (final child in children) {
            final childEnd = _processNode(
              node: child,
              sequence: sequence,
              currentTime: blockStart,
              timings: timings,
              currentTargetHeaderId: targetId,
              loopIterationNote: loopIterationNote,
              locationContext: locationContext,
              windowEnd: windowEnd,
            );
            if (childEnd.isAfter(blockEnd)) blockEnd = childEnd;
          }
        }
        currentTime = blockEnd;
      } else {
        for (final child in children) {
          // Past the window the target skips the rest of its children.
          if (_windowClosed(windowEnd, currentTime)) break;
          currentTime = _processNode(
            node: child,
            sequence: sequence,
            currentTime: currentTime,
            timings: timings,
            currentTargetHeaderId: targetId,
            loopIterationNote: loopIterationNote,
            locationContext: locationContext,
            windowEnd: windowEnd,
          );
        }
      }
    }

    return currentTime;
  }

  bool _windowClosed(DateTime? windowEnd, DateTime at) =>
      windowEnd != null && !at.isBefore(windowEnd);

  /// Get a note describing loop iteration limitations.
  String _getLoopIterationNote(LoopNode node) {
    switch (node.conditionType) {
      case LoopConditionType.count:
        final count = node.repeatCount ?? 1;
        if (count > 1) {
          return 'Showing 1 of $count loop iterations';
        }
        return 'Single loop iteration';
      case LoopConditionType.forever:
        return 'Unbounded loop - showing single iteration estimate';
      case LoopConditionType.whileDark:
        return 'Loop until dawn - showing single iteration estimate';
      case LoopConditionType.untilTime:
        final until = node.repeatUntil;
        if (until != null) {
          return 'Loop until ${_hm(until)} - showing single iteration';
        }
        return 'Time-based loop - showing single iteration estimate';
      case LoopConditionType.untilAltitude:
        final alt = node.repeatUntilAltitude;
        if (alt != null) {
          return 'Loop until altitude below ${alt.toStringAsFixed(0)} degrees - showing single iteration';
        }
        return 'Altitude-based loop - showing single iteration estimate';
      case LoopConditionType.altitudeAbove:
        final alt = node.repeatUntilAltitude;
        if (alt != null) {
          return 'Loop until altitude above ${alt.toStringAsFixed(0)} degrees - showing single iteration';
        }
        return 'Altitude-based loop - showing single iteration estimate';
      case LoopConditionType.integrationTime:
        final target = node.integrationTimeTarget;
        if (target != null && target > 0) {
          final mins = (target / 60).round();
          return 'Loop until ${mins}m integration time reached - showing single iteration';
        }
        return 'Integration time loop - showing single iteration estimate';
    }
  }

  /// Format [time] for display next to [reference], adding the calendar date
  /// whenever the two fall on different days. A bare "03:41" printed beside a
  /// node scheduled at "12:47" reads as a time that already passed even when
  /// it is tomorrow morning's rise.
  String _formatTimeRelativeTo(DateTime time, DateTime reference) {
    final wall = wallClock(time);
    final referenceWall = wallClock(reference);
    final sameDay =
        wall.year == referenceWall.year &&
        wall.month == referenceWall.month &&
        wall.day == referenceWall.day;
    if (sameDay) return ClockFormat.hm(wall);
    final month = wall.month.toString().padLeft(2, '0');
    final day = wall.day.toString().padLeft(2, '0');
    return '${ClockFormat.hm(wall)} on $month-$day';
  }

  /// When a wait for [twilightType] reached at [currentTime] ends: the
  /// evening twilight of the site's night under way while it is still to
  /// come, null once that night is dark (no wait), and the next evening's
  /// after that night's matching dawn. Null as well when the Sun never
  /// crosses that altitude (polar summer).
  DateTime? _calculateTwilightWaitTime(
    DateTime currentTime,
    TwilightType twilightType,
    _LocationContext locationContext,
  ) {
    TwilightTimes nightOf(NightDate date) =>
        AstronomyCalculations.calculateTwilightTimes(
          date: date,
          latitudeDeg: locationContext.latitude,
          longitudeDeg: locationContext.longitude,
        );
    (DateTime?, DateTime?) duskAndDawn(TwilightTimes t) =>
        switch (twilightType) {
          TwilightType.civil => (t.civilDusk, t.civilDawn),
          TwilightType.nautical => (t.nauticalDusk, t.nauticalDawn),
          TwilightType.astronomical => (t.astronomicalDusk, t.astronomicalDawn),
        };

    final night = AstronomyCalculations.nightDateOf(
      currentTime,
      longitudeDeg: locationContext.longitude,
    );
    final (dusk, dawn) = duskAndDawn(nightOf(night));
    if (dusk == null) return null;
    if (!dusk.isBefore(currentTime)) return dusk;
    if (dawn == null || currentTime.isBefore(dawn)) return null;
    final (nextDusk, _) = duskAndDawn(nightOf(night.addDays(1)));
    return nextDusk;
  }

  Duration _estimateNodeDuration(
    SequenceNode node,
    DateTime currentTime,
    _LocationContext? locationContext,
  ) {
    // Exhaustive switch over the sealed SequenceNode hierarchy. A new node
    // subtype will fail to compile here rather than silently fall through to
    // a zero-duration default and mis-estimate sequence timing.
    return switch (node) {
      ExposureNode() => exposureFramesDuration(node, node.count),
      // SmartExposure. Sum of (count * duration) across
      // all plans + per-frame download overhead + one filter-change penalty
      // per plan + dither-cost for each dither point. When an integration
      // budget is set and is lower than the natural duration, we clamp to
      // the budget so the Run Dashboard's "estimated total" shrinks to
      // match expected behavior.
      SmartExposureNode() => _smartExposureDuration(node),
      AutofocusNode() => AutofocusRun.ofNode(
        autofocus,
        node,
      ).duration(downloadSecs: overhead.downloadOverheadPerExposureSecs),
      DitherNode() => Duration(
        milliseconds:
            (((node.settleTime > 0 ? node.settleTime : overhead.ditherSecs)) *
                    1000)
                .round(),
      ),
      DelayNode() => Duration(milliseconds: (node.seconds * 1000).round()),
      WaitTimeNode() => _estimateWaitTimeDuration(
        node,
        currentTime,
        locationContext,
      ),
      SlewNode() => Duration(milliseconds: (overhead.slewSecs * 1000).round()),
      CenterNode() => () {
        // Centering involves multiple plate solves and slews. Estimate:
        // maxAttempts iterations of (expose + solve + slew). In practice,
        // usually succeeds in 1-3 attempts. Per-attempt cost is the node's
        // real exposure duration plus a plate-solve + half-slew overhead
        // drawn from the shared config (no magic 10 + slew/2 literal).
        final estimatedAttempts = (node.maxAttempts / 2).ceil();
        final secsPerAttempt =
            node.exposureDuration +
            overhead.plateSolveSecs +
            overhead.slewSecs / 2;
        final totalSecs = estimatedAttempts * secsPerAttempt;
        return Duration(milliseconds: (totalSecs * 1000).round());
      }(),
      MeridianFlipNode() => () {
        // Flip includes: stop guiding, slew, recenter, restart guiding.
        double totalSecs = overhead.meridianFlipSecs;
        if (node.autoCenter) {
          totalSecs += overhead.centerTargetSecs;
        }
        totalSecs += node.settleTime;
        return Duration(milliseconds: (totalSecs * 1000).round());
      }(),
      FilterChangeNode() => Duration(
        milliseconds: (overhead.filterChangeSecs * 1000).round(),
      ),
      RotatorNode() => const Duration(seconds: 15),
      ParkNode() || UnparkNode() => const Duration(seconds: 30),
      // A home is a full-length slew to the mechanical rest position.
      HomeMountNode() => const Duration(seconds: 60),
      CoolCameraNode() => Duration(
        minutes: (node.durationMins ?? _defaultCoolingMins).round(),
      ),
      WarmCameraNode() => () {
        // Estimate warming time using a typical 30 C delta (e.g., -10 to +20)
        // at the configured rate. Guard the divisor: a zero / negative
        // ratePerMin (blank field, bad import) would otherwise produce
        // Infinity / NaN and a garbage Duration. Fall back to the model's
        // default rate of 2 C/min.
        const deltaTemp = 30.0;
        final rate = node.ratePerMin > 0 ? node.ratePerMin : 2.0;
        final mins = deltaTemp / rate;
        return Duration(minutes: mins.round());
      }(),
      StartGuidingNode() => Duration(
        milliseconds: (node.settleTimeout * 1000).round(),
      ),
      StopGuidingNode() => const Duration(seconds: 2),
      OpenDomeNode() ||
      CloseDomeNode() ||
      ParkDomeNode() => const Duration(seconds: 60),
      // Mechanical cover and calibrator toggles are quick — ~5 seconds covers
      // both the dust cover motion and the EL panel power cycle.
      OpenCoverNode() ||
      CloseCoverNode() ||
      CalibratorOnNode() ||
      CalibratorOffNode() => const Duration(seconds: 5),
      PolarAlignmentNode() => const Duration(minutes: 5),
      ScriptNode() => Duration(seconds: node.effectiveTimeoutSecs),
      NotificationNode() => Duration.zero,
      // Container nodes (TargetHeaderNode, LoopNode, ParallelNode,
      // ConditionalNode, RecoveryNode, InstructionSetNode) have no intrinsic
      // duration — their cost is the sum of their children, handled by the
      // recursive walk in `_processNode`.
      TargetHeaderNode() ||
      LoopNode() ||
      ParallelNode() ||
      ConditionalNode() ||
      RecoveryNode() ||
      InstructionSetNode() ||
      // TargetScheduler — duration is the sum of its
      // selected child's runtime, accounted for by the recursive walker.
      TargetSchedulerNode() ||
      // LiveStacking — side-effect node that arms the
      // broadcast service and returns immediately. The actual wall-clock
      // cost is paid by sibling exposure nodes, which are accounted for
      // separately. Zero intrinsic duration.
      LiveStackingNode() => Duration.zero,
      // Science: SciencePhotometry — count * exposure + per-frame
      // download overhead, plus one filter change at the start. No
      // dithering during photometry runs.
      SciencePhotometryNode() => Duration(
        milliseconds:
            ((node.count * node.exposureSecs +
                        node.count * overhead.downloadOverheadPerExposureSecs +
                        overhead.filterChangeSecs) *
                    1000)
                .round(),
      ),
      // Plugin nodes execute opaque user-authored logic, whose duration
      // cannot be estimated without round-tripping into the plugin, so the
      // optional per-node timeout is the upper bound. With no timeout
      // configured the estimator returns zero, matching how it treats
      // NotificationNode and other short-running side effects.
      PluginInstructionNode() =>
        node.timeoutSecs != null && node.timeoutSecs! > 0
            ? Duration(seconds: node.timeoutSecs!)
            : Duration.zero,
    };
  }

  /// A Smart Exposure's own length, before any target window cuts it.
  ///
  /// Per frame: the exposure, the download, and a dither on each dither
  /// point; one filter change per plan. With counts, every plan runs to its
  /// count and a positive integration budget caps the integration part.
  /// "Loop until stopped" ignores the counts and rotates one frame per plan:
  /// a budget fixes how many rotations, and without one the length is the
  /// target window's, which [_processNode] applies; alone the node is one
  /// rotation.
  Duration _smartExposureDuration(SmartExposureNode node) {
    if (node.plans.isEmpty) return Duration.zero;
    final download = overhead.downloadOverheadPerExposureSecs;

    if (node.loopUntilStopped) {
      var rotationSecs = 0.0;
      var rotationIntegration = 0.0;
      for (final p in node.plans) {
        final every = p.ditherEvery ?? 0;
        rotationSecs += p.durationSecs + download;
        // One frame per visit: a cadence of N dithers every N-th visit.
        if (every > 0) rotationSecs += overhead.ditherSecs / every;
        rotationIntegration += p.durationSecs;
      }
      if (node.plans.length > 1) {
        rotationSecs += node.plans.length * overhead.filterChangeSecs;
      }
      var rotations = 1.0;
      final budget = node.integrationBudgetSecs;
      if (budget > 0 && rotationIntegration > 0) {
        rotations = budget / rotationIntegration;
      }
      return Duration(milliseconds: (rotationSecs * rotations * 1000).round());
    }

    double secs = 0.0;
    for (final p in node.plans) {
      secs += p.count * p.durationSecs;
      secs += p.count * download;
    }
    secs += _smartExposureDithers(node) * overhead.ditherSecs;
    // A rotating node changes filter at every visit, a draining one once per
    // plan (the estimator cannot tell which changes the live filter makes
    // free, so it assumes the worst case).
    final visits = node.rotateFilters && node.plans.length > 1
        ? node.plans.fold<int>(
            0,
            (sum, p) => sum + (p.count / math.max(1, node.batchSize)).ceil(),
          )
        : node.plans.length;
    secs += visits * overhead.filterChangeSecs;
    // The budget measures integration, not wall-clock, so only the
    // integration part is capped.
    if (node.integrationBudgetSecs > 0 &&
        node.totalIntegrationSecs > node.integrationBudgetSecs) {
      secs -= node.totalIntegrationSecs - node.integrationBudgetSecs;
    }
    return Duration(milliseconds: (secs * 1000).round());
  }

  /// Helper for [_estimateNodeDuration] that resolves a [WaitTimeNode] to a
  /// concrete duration, supporting both absolute wait-until timestamps and
  /// twilight-relative waits when a location context is available.
  Duration _estimateWaitTimeDuration(
    WaitTimeNode node,
    DateTime currentTime,
    _LocationContext? locationContext,
  ) {
    if (node.waitUntil != null) {
      final waitDuration = node.waitUntil!.difference(currentTime);
      if (waitDuration.isNegative) {
        return Duration.zero;
      }
      return waitDuration;
    }

    if (node.waitForTwilight != null && locationContext != null) {
      final twilightTime = _calculateTwilightWaitTime(
        currentTime,
        node.waitForTwilight!,
        locationContext,
      );
      if (twilightTime != null) {
        final waitDuration = twilightTime.difference(currentTime);
        if (waitDuration.isNegative) {
          return Duration.zero;
        }
        return waitDuration;
      }
    }
    return Duration.zero;
  }
}

/// How many dithers a counted Smart Exposure runs, by the run's rule
/// (`smart_exposure.rs`): a plan's "dither every N" counts the node's frames
/// across all its filters; a dither that falls due on the last frame of a
/// visit runs at the start of the next visit, together with the filter-change
/// dither when [SmartExposureNode.ditherOnFilterChange] asks for one, and
/// never after the node's final frame. Each visit is taken as a filter change.
int _smartExposureDithers(SmartExposureNode node) {
  final plans = node.plans;
  final done = List<int>.filled(plans.length, 0);
  int? nextPlan(int start) {
    final order = node.rotateFilters
        ? [for (var i = 0; i < plans.length; i++) (start + i) % plans.length]
        : [for (var i = start; i < plans.length; i++) i];
    for (final index in order) {
      if (plans[index].count - done[index] > 0) return index;
    }
    return null;
  }

  var dithers = 0;
  var due = false;
  var nodeDone = 0;
  var current = 0;
  int? lastVisited;
  while (true) {
    final index = nextPlan(current);
    if (index == null) break;
    final plan = plans[index];
    final remaining = plan.count - done[index];
    final batch = node.rotateFilters
        ? math.min(math.max(node.batchSize, 1), remaining)
        : remaining;
    if (lastVisited != index && node.ditherOnFilterChange) due = true;
    lastVisited = index;
    if (due) {
      dithers++;
      due = false;
    }
    final every = plan.ditherEvery;
    final cadence = every != null && every > 0 ? every : null;
    var taken = 0;
    while (taken < batch) {
      final chunk = cadence == null
          ? batch - taken
          : math.min(batch - taken, cadence - nodeDone % cadence);
      taken += chunk;
      nodeDone += chunk;
      if (cadence != null && nodeDone % cadence == 0) {
        if (taken < batch) {
          dithers++;
        } else {
          due = true;
        }
      }
    }
    done[index] += batch;
    current = index;
    if (node.rotateFilters) current = (index + 1) % plans.length;
  }
  return dithers;
}
