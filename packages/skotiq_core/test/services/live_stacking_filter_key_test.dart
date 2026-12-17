import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart'
    show
        ApiLiveStackingConfig,
        ApiLiveStackingStats,
        ApiStretchedPreview,
        RustLib,
        RustLibApi;
import 'package:skotiq_core/src/models/calibration/flat_reference.dart';
import 'package:skotiq_core/src/models/imaging/live_stacking_models.dart';
import 'package:skotiq_core/src/services/live_stacking_service.dart';
import 'package:skotiq_core/src/utils/logging_service.dart';

final _stats = ApiLiveStackingStats(
  stackedFrameCount: 1,
  totalFramesAttempted: 1,
  rejectedAlignmentFailures: 0,
  avgMatchedPairs: 0,
  avgAlignmentResidual: 0,
  totalSigmaRejectedPixels: BigInt.zero,
  totalIntegrationSecs: 0,
  otherFilterFrames: 0,
);

/// The native stacker, recording the slot each call named.
class _Native extends Mock implements RustLibApi {
  final keys = <String, String?>{};

  /// The flat each start was given.
  final flats = <String?>[];

  @override
  Future<ApiLiveStackingStats> crateApiLiveStackingApiStackingStart({
    String? filterKey,
    required String referenceImagePath,
    String? temporalDarkReference,
    required ApiLiveStackingConfig config,
  }) async {
    keys['start'] = filterKey;
    flats.add(config.temporalFlatReference);
    return _stats;
  }

  @override
  Future<ApiLiveStackingStats> crateApiLiveStackingApiStackingGetStats({
    String? filterKey,
  }) async {
    keys['stats'] = filterKey;
    return _stats;
  }

  @override
  Future<ApiStretchedPreview> crateApiLiveStackingApiStackingRenderPreviewRgba({
    String? filterKey,
    required int maxDimension,
  }) async {
    keys['preview'] = filterKey;
    return ApiStretchedPreview(
      originX: 0,
      originY: 0,
      referenceWidth: 1,
      referenceHeight: 1,
      width: 1,
      height: 1,
      channels: 1,
      rgba: Uint8List(4),
    );
  }

  @override
  Future<void> crateApiLiveStackingApiStackingReset({String? filterKey}) async {
    keys['reset'] = filterKey;
  }

  @override
  Future<void> crateApiLiveStackingApiStackingStop({String? filterKey}) async {
    keys['stop'] = filterKey;
  }
}

void main() {
  final native = _Native();
  setUpAll(() => RustLib.initMock(api: native));
  setUp(native.keys.clear);

  final service = LocalLiveStackingService(LoggingService());

  test('a dash or blank selection reaches the stacker as no filter', () async {
    for (final selection in ['—', '  ']) {
      await service.getStats(filterKey: selection);
      await service.reset(filterKey: selection);
      await service.renderStackPreviewRgba(filterKey: selection);
      expect(native.keys, {
        'stats': null,
        'reset': null,
        'preview': null,
      }, reason: selection);
    }
  });

  test('a start with a dash selection fills the unfiltered slot', () async {
    await service.start(referenceImagePath: '/ref.fits', filterKey: '—');
    expect(native.keys['start'], 'Unfiltered');
    await service.start(referenceImagePath: '/ref.fits');
    expect(native.keys['start'], isNull);
  });

  test('a named filter reaches the stacker as named', () async {
    await service.start(referenceImagePath: '/ref.fits', filterKey: 'Ha');
    await service.getStats(filterKey: 'Ha');
    await service.stop(filterKey: 'Ha');
    expect(native.keys, {'start': 'Ha', 'stats': 'Ha', 'stop': 'Ha'});
    await service.stop();
    expect(native.keys['stop'], isNull);
  });

  // Flats from 2026-11-08 on a light from 2026-12-17 need saying, so the
  // stats name the flat.
  test(
    'the stats of a stack name the flat its frames are corrected with',
    () async {
      final flat = FlatReference(
        path: '/flats/2026-11-08/Ha/MasterFlat_Ha.fits',
        takenFrom: DateTime.utc(2026, 11, 8, 23, 10),
        takenTo: DateTime.utc(2026, 11, 8, 23, 12),
        lightTakenAt: DateTime.utc(2026, 12, 17, 3, 28, 7),
      );
      final withFlats = LocalLiveStackingService(
        LoggingService(),
        findFlatForLight: (path, filter) async => flat,
      );

      final started = await withFlats.start(
        referenceImagePath: '/M42_Ha_0001.fits',
        filterKey: 'Ha',
      );
      expect(native.flats.last, flat.path);
      expect(started.flat, flat);
      expect(started.flat!.ageAtLight!.inDays, 38);
      expect((await withFlats.getStats(filterKey: 'Ha')).flat, flat);
      expect((await withFlats.getStats()).flat, flat);

      // Flats off: no flat is looked up or named.
      await withFlats.start(
        referenceImagePath: '/M42_OIII_0001.fits',
        filterKey: 'OIII',
        config: const LiveStackingConfig(temporalFlatsEnabled: false),
      );
      expect(native.flats.last, isNull);
      expect((await withFlats.getStats(filterKey: 'OIII')).flat, isNull);
      expect((await withFlats.getStats(filterKey: 'Ha')).flat, flat);
    },
  );
}
