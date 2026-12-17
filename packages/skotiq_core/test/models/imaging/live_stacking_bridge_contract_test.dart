// The live stack's engine settings and tally against the FRB types: built
// with named arguments (a required field Rust adds or drops stops this
// compiling) and compared with the generated field lists, so an engine field
// reaches the model, the bridge and the host's wire body together.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/src/models/imaging/live_stacking_models.dart';

import '../../harness/frb_contract.dart';

const _config = LiveStackingConfig(
  sigmaClipEnabled: false,
  sigmaClipThreshold: 3.25,
  maxMatchStars: 150,
  matchRadiusPx: 42.5,
  matchFluxTolerance: 0.55,
  minMatchedPairs: 7,
  maxAlignmentResidualPx: 1.25,
  maxAlignmentResidualHfr: 0.6,
  starDetectionSigma: 3.5,
  starDetectionMinSnr: 6.5,
  separateByFilter: false,
  framing: LiveStackFraming.reference,
  temporalFlatsEnabled: false,
  autoFeedEnabled: false,
  maxHfrPx: 4.5,
  minStarCount: 30,
  sensorMode: SensorMode.osc,
  bayerPattern: 'GRBG',
  demosaicQuality: DebayerAlgorithm.vng,
);

void main() {
  test('every engine setting reaches the bridge config', () {
    expect(
      _config.toBridge(temporalFlatReference: '/host/reference.fits'),
      const bridge.ApiLiveStackingConfig(
        temporalFlatReference: '/host/reference.fits',
        framing: 'reference',
        sigmaClipEnabled: false,
        sigmaClipThreshold: 3.25,
        maxMatchStars: 150,
        matchRadiusPx: 42.5,
        matchFluxTolerance: 0.55,
        minMatchedPairs: 7,
        maxAlignmentResidualPx: 1.25,
        maxAlignmentResidualHfr: 0.6,
        starDetectionSigma: 3.5,
        starDetectionMinSnr: 6.5,
        sensorMode: SensorMode.osc,
        bayerPattern: 'GRBG',
        demosaicQuality: DebayerAlgorithm.vng,
      ),
    );
  });

  // The engine's settings, and the feeder's gates the host applies to the
  // frames of its run.
  test('the host wire body carries the engine settings and the feeder '
      'gates', () {
    expect(_config.toWireJson().keys.toSet(), {
      // The host resolves its master path from each light; only the switch travels.
      ...frbFields(
        'api/live_stacking.dart',
        'ApiLiveStackingConfig',
      ).difference({'temporalFlatReference'}),
      'temporalFlatsEnabled',
      'separateByFilter',
      'autoFeedEnabled',
      'maxHfrPx',
      'minStarCount',
    });
  });

  test('the engine tally reaches the model and its JSON', () {
    final stats = LiveStackingStats.fromBridge(
      bridge.ApiLiveStackingStats(
        stackedFrameCount: 12,
        totalFramesAttempted: 15,
        rejectedAlignmentFailures: 2,
        avgMatchedPairs: 31.5,
        avgAlignmentResidual: 0.42,
        totalSigmaRejectedPixels: BigInt.from(98765),
        totalIntegrationSecs: 3600.5,
        filter: 'Ha',
        otherFilterFrames: 1,
        lastOtherFilter: 'OIII',
      ),
    );
    final json = {
      'stackedFrameCount': 12,
      'totalFramesAttempted': 15,
      'rejectedAlignmentFailures': 2,
      'avgMatchedPairs': 31.5,
      'avgAlignmentResidual': 0.42,
      'totalSigmaRejectedPixels': 98765,
      'totalIntegrationSecs': 3600.5,
      'filter': 'Ha',
      'otherFilterFrames': 1,
      'lastOtherFilter': 'OIII',
      'flat': null,
      'lastRejectReason': null,
      'lastRejectedAt': null,
    };
    expect(stats.toJson(), json);
    expect(LiveStackingStats.fromJson(json).toJson(), json);
    // The flat and the latest frame left out are the host's own records,
    // added beside the engine's tally.
    expect(
      frbFields('api/live_stacking.dart', 'ApiLiveStackingStats'),
      json.keys.toSet().difference({
        'flat',
        'lastRejectReason',
        'lastRejectedAt',
      }),
    );
    final rejected = stats.withLastReject(
      'Alignment residual too high: 2.77px (max 2.00px)',
      DateTime.utc(2026, 12, 17, 3, 28, 41),
    );
    expect(rejected.toJson(), {
      ...json,
      'lastRejectReason': 'Alignment residual too high: 2.77px (max 2.00px)',
      'lastRejectedAt': '2026-12-17T03:28:41.000Z',
    });
    final read = LiveStackingStats.fromJson(rejected.toJson());
    expect(read.lastRejectReason, rejected.lastRejectReason);
    expect(read.lastRejectedAt, DateTime.utc(2026, 12, 17, 3, 28, 41));
  });
}
