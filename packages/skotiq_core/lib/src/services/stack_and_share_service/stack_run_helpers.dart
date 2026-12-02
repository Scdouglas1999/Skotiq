part of '../stack_and_share_service.dart';

extension _StackRunHelpers on StackAndShareService {
  /// Total exposure time, in seconds, of the frames the engine actually
  /// integrated — summed over [integratedImageIds], not over everything the
  /// selector offered.
  ///
  /// [StackSelectionSummary.totalIntegrationSecs] is fixed before the engine
  /// runs, so it counts subs the stacker went on to refuse. Quoting it would
  /// overstate the integration on every stack that rejected anything — on the
  /// result screen, in the AstroBin sidecar, and on the Share Card the operator
  /// posts publicly. The claim has to describe the master that was built.
  ///
  /// Identical to the selection-wide total when nothing is rejected: both sum
  /// the same per-frame exposure over the same frames.
  double _integratedIntegrationSecs(
    StackSelectionSummary selection,
    Set<int> integratedImageIds,
  ) {
    var total = 0.0;
    for (final frame in selection.selected) {
      if (integratedImageIds.contains(frame.imageId)) {
        total += frame.exposureSecs;
      }
    }
    return total;
  }

  /// Mean HFR, in pixels, of the frames the engine actually integrated.
  ///
  /// The live stacker does not measure HFR, but every light already carries the
  /// focuser-grade HFR the capture pipeline measured (`captured_images.hfr`),
  /// which is the number an imager judges a stack by. Averaging those over
  /// [imageIds] is a statement about the subs in the integration — not a
  /// fabricated engine metric. Frames with no measured HFR are skipped rather
  /// than counted as zero; when none of them has one, the column stays NULL and
  /// the viewer's "Avg HFR" row correctly does not render.
  Future<double?> _averageIntegratedHfr({
    required int sessionId,
    required Set<int> imageIds,
  }) async {
    if (imageIds.isEmpty) return null;
    final images = await _imagesDaoOf().getImagesForSession(sessionId);
    var sum = 0.0;
    var count = 0;
    for (final image in images) {
      if (!imageIds.contains(image.id)) continue;
      final hfr = image.hfr;
      if (hfr == null || !hfr.isFinite || hfr <= 0) continue;
      sum += hfr;
      count++;
    }
    if (count == 0) return null;
    return sum / count;
  }

  /// Refuse, before any work, a request the build cannot honor: it
  /// integrates by its own defaults rather than live-stacking settings, and
  /// demosaics a color sensor's lights by the pattern in each light's header,
  /// with VNG (PixInsight's default).
  void _refuseUnbuildableConfig(StackAndShareConfig config) {
    final String? refused = switch (config) {
      StackAndShareConfig(:final stackingConfig)
          when stackingConfig != const LiveStackingConfig() =>
        'live-stacking settings for the run',
      StackAndShareConfig(:final String bayerPatternOverride) =>
        'a Bayer pattern set for the run ($bayerPatternOverride)',
      StackAndShareConfig(:final demosaicQuality)
          when demosaicQuality != DebayerAlgorithm.vng =>
        '${demosaicQuality.wireName} demosaicing',
      _ => null,
    };
    if (refused == null) return;
    throw StateError(
      'Stack & Share builds with the Darkroom master build, which integrates '
      "by its own defaults, reads each light's color pattern from its header "
      'and demosaics with VNG, so $refused is not offered. Run it with the '
      'default stacking settings and the sensor mode on auto.',
    );
  }

  /// Refuse a sensor mode the reference light contradicts: OSC on a light
  /// that names no color pattern would build a mono master of the mosaic, and
  /// mono on a light that names one would demosaic it anyway.
  Future<void> _refuseContradictedSensorMode(
    StackAndShareConfig config,
    String referencePath,
  ) async {
    if (config.sensorMode == SensorMode.auto) return;
    final pattern = (await _readHeader(referencePath)).string('BAYERPAT');
    final hasPattern = pattern != null && pattern.trim().isNotEmpty;
    if (config.sensorMode == SensorMode.osc && !hasPattern) {
      throw StateError(
        'Stack-and-Share is configured for OSC (color) stacking but reference '
        'frame "$referencePath" carries no FITS BAYERPAT, so its color pattern '
        'is unknown. Use auto or mono mode.',
      );
    }
    if (config.sensorMode == SensorMode.mono && hasPattern) {
      throw StateError(
        'Stack-and-Share is configured for mono stacking but reference frame '
        '"$referencePath" is from a color sensor ($pattern), and the Darkroom '
        'master build demosaics every color light. Use auto or OSC mode.',
      );
    }
  }

  /// A build that integrated no light, as the run's all-rejected failure, or
  /// null for any other error.
  StackAndShareAllFramesRejectedException? _noFrameIntegrated(
    Object error,
    int framesTotal,
  ) {
    final payload = nativeErrorPayload(error, 'noSubsIntegrated');
    if (payload == null) return null;
    final reasons = <String, int>{};
    for (final skipped in payload['skipped'] as List? ?? const []) {
      if (skipped case {'reason': final String reason}) {
        reasons[reason] = (reasons[reason] ?? 0) + 1;
      }
    }
    return StackAndShareAllFramesRejectedException(
      framesRejected: framesTotal,
      framesTotal: framesTotal,
      dominantReason: _dominantReason(reasons),
    );
  }

  /// The single filter of the stack, or null when the selection spans multiple
  /// filters (or none were recorded).
  ///
  /// An OSC (color) stack is labeled `'OSC'` — a one-shot-color integration
  /// has no single named filter (it captures R, G and B through the CFA at
  /// once), so reporting the (often `noFilterBucket`) capture filter would be
  /// misleading; `'OSC'` is the conventional AstroBin/acquisition label. A mono
  /// stack reports its one filter; a multi-filter selection reports null so the
  /// result is not mislabeled.
  String? _singleFilter(
    StackSelectionSummary selection, {
    required bool isColor,
  }) {
    if (isColor) return 'OSC';
    final named = selection.perFilterCounts.keys
        .where((f) => f != StackLightSelector.noFilterBucket)
        .toList(growable: false);
    if (named.length == 1) return named.first;
    return null;
  }
}

/// What the build reported of the master, joined to the selection by path.
class _BuiltMaster {
  const _BuiltMaster({
    required this.framesStacked,
    required this.integratedImageIds,
    required this.rejectionReasons,
    required this.avgResidual,
    required this.avgStarsMatched,
    required this.rejectedSamples,
    required this.rejection,
  });

  factory _BuiltMaster.of(
    Map<String, dynamic> reply,
    StackSelectionSummary selection,
  ) {
    final idByPath = {
      for (final frame in selection.selected) frame.filePath: frame.imageId,
    };
    final folded = [
      for (final sub in reply['folded'] as List? ?? const [])
        if (sub is Map) sub,
    ];
    final reasons = <String, int>{};
    for (final sub in reply['skipped'] as List? ?? const []) {
      if (sub case {'reason': final String reason}) {
        reasons[reason] = (reasons[reason] ?? 0) + 1;
      }
    }
    double mean(String key) {
      final values = [
        for (final sub in folded)
          if (sub[key] case final num v) v.toDouble(),
      ];
      return values.isEmpty
          ? 0
          : values.reduce((a, b) => a + b) / values.length;
    }

    return _BuiltMaster(
      framesStacked: (reply['frameCount'] as num?)?.toInt() ?? folded.length,
      integratedImageIds: {
        for (final sub in folded)
          if (idByPath[sub['path']] case final int id) id,
      },
      rejectionReasons: reasons,
      avgResidual: mean('rmsPx'),
      avgStarsMatched: mean('starsMatched'),
      rejectedSamples: (reply['rejected'] as num?)?.toInt() ?? 0,
      rejection: reply['rejection'] as String? ?? 'auto',
    );
  }

  final int framesStacked;

  /// The selected frames the master holds.
  final Set<int> integratedImageIds;

  /// Why each left-out light was left out, by count.
  final Map<String, int> rejectionReasons;

  /// Mean registration residual of the stacked subs, in pixels.
  final double avgResidual;
  final double avgStarsMatched;

  /// Samples the rejection replaced.
  final int rejectedSamples;

  /// The rejection that ran, with its parameters.
  final String rejection;
}
