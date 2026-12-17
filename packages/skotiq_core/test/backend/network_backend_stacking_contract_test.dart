import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/src/backend/network_backend.dart';
import 'package:skotiq_core/src/backend/remote_host.dart';

import '../fakes/fakes.dart';

// Contract tests for the remote live-stacking client
// (`_NetworkBackendStackingOperations`). This is a protocol-authority
// boundary: a 200 response with missing/malformed fields is a protocol
// failure, NOT a legitimate idle/empty-stack signal. These tests pin that the
// client decodes complete, well-typed responses and rejects everything else
// with a `FormatException`, rather than manufacturing plausible zero/idle
// state that would show a truncated buffer or a dead host as healthy.

NetworkBackend _backend(FakeNetworkClient fake) => NetworkBackend(
  serverHost: 'example.invalid',
  serverPort: 8080,
  webSocketPort: 8080,
  httpClient: fake,
  autoConnectWebSocket: false,
);

/// A complete, well-typed stats object (all six fields, correct numeric types).
Map<String, Object?> _stats({
  Object stackedFrameCount = 3,
  Object totalFramesAttempted = 5,
  Object rejectedAlignmentFailures = 1,
  Object avgMatchedPairs = 12.5,
  Object avgAlignmentResidual = 0.42,
  Object totalSigmaRejectedPixels = 128,
}) => {
  'stackedFrameCount': stackedFrameCount,
  'totalFramesAttempted': totalFramesAttempted,
  'rejectedAlignmentFailures': rejectedAlignmentFailures,
  'avgMatchedPairs': avgMatchedPairs,
  'avgAlignmentResidual': avgAlignmentResidual,
  'totalSigmaRejectedPixels': totalSigmaRejectedPixels,
};

/// The armed-before-first-frame stats the host returns: a *complete*
/// zero-valued object (never an omission).
Map<String, Object?> _zeroStats() => _stats(
  stackedFrameCount: 0,
  totalFramesAttempted: 0,
  rejectedAlignmentFailures: 0,
  avgMatchedPairs: 0.0,
  avgAlignmentResidual: 0.0,
  totalSigmaRejectedPixels: 0,
);

/// A complete `/api/stacking/result` JSON header.
Map<String, Object?> _meta({
  Object width = 2,
  Object height = 2,
  Object channels = 1,
  Map<String, Object?>? stats,
}) => {
  'active': true,
  'width': width,
  'height': height,
  'channels': channels,
  'stats': stats ?? _stats(),
};

/// Encode [samples] as a little-endian u16 byte buffer (low byte first).
List<int> _le16(List<int> samples) {
  final out = <int>[];
  for (final s in samples) {
    out.add(s & 0xFF);
    out.add((s >> 8) & 0xFF);
  }
  return out;
}

void main() {
  test(
    'color preview carries the channel map and validates complete RGBA pixels',
    () async {
      const path = '/api/stacking/color-preview';
      const headers = {
        'x-stack-format': 'rgba8',
        'x-stack-width': '2',
        'x-stack-height': '1',
        'x-stack-origin-x': '4',
        'x-stack-origin-y': '2',
        'x-stack-reference-width': '100',
        'x-stack-reference-height': '80',
      };
      final fake = FakeNetworkClient()
        ..setBinaryResponse(
          path,
          headers: headers,
          bodyBytes: [255, 0, 2, 255, 3, 100, 4, 255],
        );
      final backend = _backend(fake);
      addTearDown(backend.dispose);
      Future<StretchedPreviewFrame> render() =>
          backend.remoteHost!.liveStack.renderColorPreview(
            red: 'S II',
            green: 'Hα',
            blue: 'O III',
            luminance: 'L',
            maxDimension: 1536,
          );
      final frame = await render();
      expect(frame.rgba, [255, 0, 2, 255, 3, 100, 4, 255]);
      expect(frame.originX, 4);
      expect(
        fake.requests.last.url.queryParameters,
        containsPair('green', 'Hα'),
      );
      expect(
        fake.requests.last.url.queryParameters,
        containsPair('luminance', 'L'),
      );
      fake.setBinaryResponse(
        path,
        headers: headers,
        bodyBytes: [255, 0, 2, 255],
      );
      await expectLater(render(), throwsFormatException);
    },
  );
  group('NetworkBackend stacking: valid decode', () {
    test(
      'valid mono result decodes dimensions, channels, stats, pixels',
      () async {
        final samples = [10, 20, 300, 65535]; // 2x2 mono
        final fake = FakeNetworkClient()
          ..setResponse('/api/stacking/result', body: jsonEncode(_meta()))
          ..setBinaryResponse(
            '/api/stacking/preview',
            bodyBytes: _le16(samples),
          );
        final backend = _backend(fake);
        addTearDown(backend.dispose);

        final result = await backend.remoteHost!.liveStack.stackingGetResult();
        expect(result.width, 2);
        expect(result.height, 2);
        expect(result.channels, 1);
        expect(result.data, samples);
        // The client takes the host's binned default; a host that sends no
        // factor sent every pixel.
        expect(fake.requests.last.url.queryParameters, isEmpty);
        expect(result.binning, 1);
        expect(result.stats.stackedFrameCount, 3);
        expect(result.stats.totalFramesAttempted, 5);
        expect(result.stats.rejectedAlignmentFailures, 1);
        expect(result.stats.avgMatchedPairs, 12.5);
        expect(result.stats.avgAlignmentResidual, 0.42);
        expect(result.stats.totalSigmaRejectedPixels, 128);
      },
    );

    // Field test 2026-12-16 (finding 35): a 32.6 MB preview per frame. The
    // host bins it and says by how much, and the stack keeps the factor so
    // the views scale the preview back onto the reference frame.
    test('a binned preview carries its factor to the stack', () async {
      final fake = FakeNetworkClient()
        ..setResponse(
          '/api/stacking/result',
          body: jsonEncode(_meta()),
        )
        ..setBinaryResponse(
          '/api/stacking/preview',
          headers: {
            'x-stack-width': '2',
            'x-stack-height': '2',
            'x-stack-origin-x': '6',
            'x-stack-origin-y': '2',
            'x-stack-reference-width': '15',
            'x-stack-reference-height': '9',
            'x-stack-binning': '4',
          },
          bodyBytes: _le16([10, 20, 300, 65535]),
        );
      final backend = _backend(fake);
      addTearDown(backend.dispose);

      final result = await backend.remoteHost!.liveStack.stackingGetResult();
      expect(result.binning, 4);
      expect(result.width, 2);
      expect(result.originX, 6);
      final slot = FilterStackSnapshot(
        filterKey: 'Ha',
        previewData: Uint16List.fromList(result.data),
        previewWidth: result.width,
        previewHeight: result.height,
        originX: result.originX,
        originY: result.originY,
        referenceWidth: result.referenceWidth,
        referenceHeight: result.referenceHeight,
        previewBinning: result.binning,
      );
      // Two binned columns cover eight stack columns. Two binned rows from
      // y = 2 would reach row 10 of a nine-row frame: the last row stands
      // for fewer rows than the factor.
      expect(slot.previewStackWidth, 8);
      expect(slot.previewStackHeight, 7);

      fake.setBinaryResponse(
        '/api/stacking/preview',
        headers: {'x-stack-binning': '0'},
        bodyBytes: _le16([10, 20, 300, 65535]),
      );
      await expectLater(
        backend.remoteHost!.liveStack.stackingGetResult(),
        throwsFormatException,
      );
    });

    // The host routes a frame by the filter the add names.
    test('an add names its filter stack and reads that stack back', () async {
      final fake = FakeNetworkClient()
        ..setResponse(
          '/api/stacking/add-frame',
          method: 'POST',
          body: jsonEncode({}),
        )
        ..setResponse(
          '/api/stacking/filters/Ha/result',
          body: jsonEncode(_meta()),
        )
        ..setBinaryResponse(
          '/api/stacking/filters/Ha/preview',
          bodyBytes: _le16([10, 20, 300, 65535]),
        );
      final backend = _backend(fake);
      addTearDown(backend.dispose);

      await backend.remoteHost!.liveStack.stackingAddFrame(
        '/host/Ha_0012.fits',
        filterKey: 'Ha',
      );
      final add = fake.requests.firstWhere(
        (r) => r.path == '/api/stacking/add-frame',
      );
      expect(jsonDecode(add.body!), {
        'imagePath': '/host/Ha_0012.fits',
        'filterKey': 'Ha',
      });
      expect(fake.requests.last.path, '/api/stacking/filters/Ha/preview');
    });

    test(
      'valid RGB result decodes 3 channels and interleaved samples',
      () async {
        final samples = [1, 2, 3, 4, 5, 6]; // 2x1 RGB = 6 samples
        final fake = FakeNetworkClient()
          ..setResponse(
            '/api/stacking/result',
            body: jsonEncode(_meta(width: 2, height: 1, channels: 3)),
          )
          ..setBinaryResponse(
            '/api/stacking/preview',
            bodyBytes: _le16(samples),
          );
        final backend = _backend(fake);
        addTearDown(backend.dispose);

        final result = await backend.remoteHost!.liveStack.stackingGetResult();
        expect(result.width, 2);
        expect(result.height, 1);
        expect(result.channels, 3);
        expect(result.data, samples);
      },
    );

    test(
      'crop headers describe the pixels when the host reframes between requests',
      () async {
        final fake = FakeNetworkClient()
          ..setResponse('/api/stacking/result', body: jsonEncode(_meta()))
          ..setBinaryResponse(
            '/api/stacking/preview',
            bodyBytes: _le16([33, 55]),
            headers: {
              'x-stack-width': '2',
              'x-stack-height': '1',
              'x-stack-origin-x': '2',
              'x-stack-origin-y': '1',
              'x-stack-reference-width': '4',
              'x-stack-reference-height': '3',
              'x-stack-revision': '18',
            },
          );
        final backend = _backend(fake);
        addTearDown(backend.dispose);
        final result = await backend.remoteHost!.liveStack.stackingGetResult();
        expect(
          [
            result.width,
            result.height,
            result.originX,
            result.originY,
            result.referenceWidth,
            result.referenceHeight,
            result.revision,
          ],
          [2, 1, 2, 1, 4, 3, 18],
        );
        expect(result.data, [33, 55]);
      },
    );

    test('no shared area still identifies the reference canvas', () async {
      final fake = FakeNetworkClient()
        ..setResponse(
          '/api/stacking/result',
          body: jsonEncode({
            ..._meta(width: 0, height: 0),
            'referenceWidth': 4,
            'referenceHeight': 3,
          }),
        )
        ..setBinaryResponse('/api/stacking/preview');
      final backend = _backend(fake);
      addTearDown(backend.dispose);
      final result = await backend.remoteHost!.liveStack.stackingGetResult();
      expect(result.data, isEmpty);
      expect(
        [
          result.width,
          result.height,
          result.referenceWidth,
          result.referenceHeight,
        ],
        [0, 0, 4, 3],
      );
    });

    test('little-endian byte order is decoded correctly', () async {
      // Raw bytes chosen so a big-endian misread would produce different
      // values: [0x02,0x01] LE = 0x0102 = 258 (BE would be 0x0201 = 513);
      // [0xFF,0x00] LE = 0x00FF = 255 (BE would be 0xFF00 = 65280).
      final fake = FakeNetworkClient()
        ..setResponse(
          '/api/stacking/result',
          body: jsonEncode(_meta(width: 2, height: 1, channels: 1)),
        )
        ..setBinaryResponse(
          '/api/stacking/preview',
          bodyBytes: const [0x02, 0x01, 0xFF, 0x00],
        );
      final backend = _backend(fake);
      addTearDown(backend.dispose);

      final result = await backend.remoteHost!.liveStack.stackingGetResult();
      expect(result.data, [258, 255]);
    });
  });

  group('NetworkBackend stacking: start/stats accept complete objects', () {
    test(
      'start accepts a complete zero-valued stats object (armed host)',
      () async {
        final fake = FakeNetworkClient()
          ..setResponse(
            '/api/stacking/start',
            method: 'POST',
            body: jsonEncode({'status': 'armed', 'stats': _zeroStats()}),
          );
        final backend = _backend(fake);
        addTearDown(backend.dispose);

        final stats = await backend.remoteHost!.liveStack.stackingStart();
        expect(stats.stackedFrameCount, 0);
        expect(stats.totalFramesAttempted, 0);
        expect(stats.avgMatchedPairs, 0.0);
        expect(stats.avgAlignmentResidual, 0.0);
        expect(stats.totalSigmaRejectedPixels, 0);
      },
    );

    test('start accepts a complete populated stats object', () async {
      final fake = FakeNetworkClient()
        ..setResponse(
          '/api/stacking/start',
          method: 'POST',
          body: jsonEncode({'status': 'started', 'stats': _stats()}),
        );
      final backend = _backend(fake);
      addTearDown(backend.dispose);

      final stats = await backend.remoteHost!.liveStack.stackingStart(
        referencePath: '/host/ref.fits',
      );
      expect(stats.stackedFrameCount, 3);
      expect(stats.avgMatchedPairs, 12.5);
    });

    test('stats endpoint accepts a complete zero object', () async {
      final fake = FakeNetworkClient()
        ..setResponse(
          '/api/stacking/stats',
          body: jsonEncode({'stats': _zeroStats()}),
        );
      final backend = _backend(fake);
      addTearDown(backend.dispose);

      final stats = await backend.remoteHost!.liveStack.stackingGetStats();
      expect(stats.stackedFrameCount, 0);
      expect(stats.totalFramesAttempted, 0);
      // A host from before stacks were kept to one filter: no filter fields.
      expect(stats.filter, isNull);
      expect(stats.otherFilterFrames, 0);
      expect(stats.otherFilterNote, isNull);
    });

    test(
      'stats carry the stack filter and the frames left out of it',
      () async {
        final fake = FakeNetworkClient()
          ..setResponse(
            '/api/stacking/stats',
            body: jsonEncode({
              'stats': {
                ..._stats(),
                'filter': 'L',
                'otherFilterFrames': 1,
                'lastOtherFilter': 'R',
              },
            }),
          );
        final backend = _backend(fake);
        addTearDown(backend.dispose);

        final stats = await backend.remoteHost!.liveStack.stackingGetStats();
        expect(stats.filter, 'L');
        expect(stats.otherFilterFrames, 1);
        expect(stats.lastOtherFilter, 'R');
        expect(
          stats.otherFilterNote,
          'It was taken with the R filter and this stack is of L frames. To '
          'stack it, stop and start a new live stack.',
        );
      },
    );
  });

  group('NetworkBackend stacking: malformed stats fail loudly', () {
    test('start with no stats field throws (not a silent zero)', () async {
      final fake = FakeNetworkClient()
        ..setResponse(
          '/api/stacking/start',
          method: 'POST',
          body: jsonEncode({'status': 'started'}),
        );
      final backend = _backend(fake);
      addTearDown(backend.dispose);
      await expectLater(
        backend.remoteHost!.liveStack.stackingStart(),
        throwsFormatException,
      );
    });

    test('stats with no stats field throws', () async {
      final fake = FakeNetworkClient()
        ..setResponse('/api/stacking/stats', body: '{}');
      final backend = _backend(fake);
      addTearDown(backend.dispose);
      await expectLater(
        backend.remoteHost!.liveStack.stackingGetStats(),
        throwsFormatException,
      );
    });

    test('stats missing a single field throws', () async {
      final fake = FakeNetworkClient()
        ..setResponse(
          '/api/stacking/stats',
          body: jsonEncode({..._statsBody()}),
        );
      final backend = _backend(fake);
      addTearDown(backend.dispose);
      await expectLater(
        backend.remoteHost!.liveStack.stackingGetStats(),
        throwsFormatException,
      );
    });

    test('stats with a wrong-typed count throws', () async {
      final fake = FakeNetworkClient()
        ..setResponse(
          '/api/stacking/stats',
          body: jsonEncode({
            'stats': {..._stats(), 'stackedFrameCount': 'three'},
          }),
        );
      final backend = _backend(fake);
      addTearDown(backend.dispose);
      await expectLater(
        backend.remoteHost!.liveStack.stackingGetStats(),
        throwsFormatException,
      );
    });

    test('stats with a negative count throws', () async {
      final fake = FakeNetworkClient()
        ..setResponse(
          '/api/stacking/stats',
          body: jsonEncode({
            'stats': {..._stats(), 'rejectedAlignmentFailures': -1},
          }),
        );
      final backend = _backend(fake);
      addTearDown(backend.dispose);
      await expectLater(
        backend.remoteHost!.liveStack.stackingGetStats(),
        throwsFormatException,
      );
    });

    test('stats with a non-integral count throws', () async {
      final fake = FakeNetworkClient()
        ..setResponse(
          '/api/stacking/stats',
          body: jsonEncode({
            'stats': {..._stats(), 'stackedFrameCount': 1.5},
          }),
        );
      final backend = _backend(fake);
      addTearDown(backend.dispose);
      await expectLater(
        backend.remoteHost!.liveStack.stackingGetStats(),
        throwsFormatException,
      );
    });

    test('stats with a negative average throws', () async {
      final fake = FakeNetworkClient()
        ..setResponse(
          '/api/stacking/stats',
          body: jsonEncode({
            'stats': {..._stats(), 'avgAlignmentResidual': -0.1},
          }),
        );
      final backend = _backend(fake);
      addTearDown(backend.dispose);
      await expectLater(
        backend.remoteHost!.liveStack.stackingGetStats(),
        throwsFormatException,
      );
    });

    test('stats given as a non-object throws', () async {
      final fake = FakeNetworkClient()
        ..setResponse('/api/stacking/stats', body: jsonEncode({'stats': 7}));
      final backend = _backend(fake);
      addTearDown(backend.dispose);
      await expectLater(
        backend.remoteHost!.liveStack.stackingGetStats(),
        throwsFormatException,
      );
    });
  });

  group('NetworkBackend stacking: status requires real fields', () {
    Map<String, Object?> status({
      Object? active = true,
      Object? frameCount = 7,
      LiveStackingConfig config = const LiveStackingConfig(),
    }) => {
      'active': ?active,
      'frameCount': ?frameCount,
      'armed': true,
      'started': true,
      'config': config.toWireJson(),
    };

    Future<void> expectRefused(Map<String, Object?> body) async {
      final fake = FakeNetworkClient()
        ..setResponse('/api/stacking/status', body: jsonEncode(body));
      final backend = _backend(fake);
      addTearDown(backend.dispose);
      await expectLater(backend.stackingStatus(), throwsFormatException);
    }

    test(
      'complete status decodes (including a legitimate idle host)',
      () async {
        final running = FakeNetworkClient()
          ..setResponse('/api/stacking/status', body: jsonEncode(status()));
        final runningBackend = _backend(running);
        addTearDown(runningBackend.dispose);
        final live = await runningBackend.stackingStatus();
        expect(live.active, isTrue);
        expect(live.frameCount, 7);

        // A host that is genuinely idle reports a COMPLETE {active:false,
        // frameCount:0}; that is accepted (the fields are present and valid) —
        // only *missing* fields are rejected.
        final idle = FakeNetworkClient()
          ..setResponse(
            '/api/stacking/status',
            body: jsonEncode(status(active: false, frameCount: 0)),
          );
        final idleBackend = _backend(idle);
        addTearDown(idleBackend.dispose);
        final rest = await idleBackend.stackingStatus();
        expect(rest.active, isFalse);
        expect(rest.frameCount, 0);
      },
    );

    test('status carries the settings the host stacks with', () async {
      const host = LiveStackingConfig(
        sigmaClipThreshold: 3.25,
        minStarCount: 40,
        autoFeedEnabled: false,
        bayerPattern: 'RGGB',
      );
      final fake = FakeNetworkClient()
        ..setResponse(
          '/api/stacking/status',
          body: jsonEncode(status(config: host)),
        );
      final backend = _backend(fake);
      addTearDown(backend.dispose);
      final read = await backend.stackingStatus();
      expect(read.config.toWireJson(), host.toWireJson());
    });

    test('status without the host settings throws', () async {
      await expectRefused(status()..remove('config'));
    });

    test('status missing active throws (not a fake idle host)', () async {
      await expectRefused(status(active: null));
    });

    test('status missing frameCount throws', () async {
      await expectRefused(status(frameCount: null));
    });

    test('status with a wrong-typed active throws', () async {
      await expectRefused(status(active: 'yes'));
    });

    test('status with a negative frameCount throws', () async {
      await expectRefused(status(frameCount: -1));
    });
  });

  group('NetworkBackend stacking: result meta is validated', () {
    test('non-positive width throws', () async {
      final backend = _resultBackend(
        meta: _meta(width: 0),
        preview: _le16([1, 2, 3, 4]),
      );
      await expectLater(
        backend.remoteHost!.liveStack.stackingGetResult(),
        throwsFormatException,
      );
    });

    test('negative height throws', () async {
      final backend = _resultBackend(
        meta: _meta(height: -3),
        preview: _le16([1, 2, 3, 4]),
      );
      await expectLater(
        backend.remoteHost!.liveStack.stackingGetResult(),
        throwsFormatException,
      );
    });

    test('missing channels throws (no absent->mono fallback)', () async {
      final backend = _resultBackend(
        meta: {..._meta()}..remove('channels'),
        preview: _le16([1, 2, 3, 4]),
      );
      await expectLater(
        backend.remoteHost!.liveStack.stackingGetResult(),
        throwsFormatException,
      );
    });

    test('unsupported channel count throws', () async {
      final backend = _resultBackend(
        meta: _meta(channels: 2),
        preview: _le16([1, 2, 3, 4]),
      );
      await expectLater(
        backend.remoteHost!.liveStack.stackingGetResult(),
        throwsFormatException,
      );
    });

    test('missing stats on result throws', () async {
      final backend = _resultBackend(
        meta: {..._meta()}..remove('stats'),
        preview: _le16([1, 2, 3, 4]),
      );
      await expectLater(
        backend.remoteHost!.liveStack.stackingGetResult(),
        throwsFormatException,
      );
    });
  });

  group('NetworkBackend stacking: preview body is size-checked', () {
    test('truncated preview throws', () async {
      // 2x2 mono needs 4 samples (8 bytes); supply only 2 samples.
      final backend = _resultBackend(meta: _meta(), preview: _le16([1, 2]));
      await expectLater(
        backend.remoteHost!.liveStack.stackingGetResult(),
        throwsFormatException,
      );
    });

    test('odd-length preview throws', () async {
      final backend = _resultBackend(
        meta: _meta(),
        preview: const [1, 2, 3], // 3 bytes: cannot form whole u16 samples
      );
      await expectLater(
        backend.remoteHost!.liveStack.stackingGetResult(),
        throwsFormatException,
      );
    });

    test('oversized preview throws', () async {
      // 2x2 mono needs 4 samples; supply 6.
      final backend = _resultBackend(
        meta: _meta(),
        preview: _le16([1, 2, 3, 4, 5, 6]),
      );
      await expectLater(
        backend.remoteHost!.liveStack.stackingGetResult(),
        throwsFormatException,
      );
    });

    test('dimension-mismatched preview throws', () async {
      // Declared 2x3 mono = 6 samples; supply a 2x2-sized 4-sample buffer.
      final backend = _resultBackend(
        meta: _meta(width: 2, height: 3, channels: 1),
        preview: _le16([1, 2, 3, 4]),
      );
      await expectLater(
        backend.remoteHost!.liveStack.stackingGetResult(),
        throwsFormatException,
      );
    });

    test('channel-mismatched preview throws', () async {
      // Declared 2x2 RGB = 12 samples; supply a mono-sized 4-sample buffer.
      final backend = _resultBackend(
        meta: _meta(width: 2, height: 2, channels: 3),
        preview: _le16([1, 2, 3, 4]),
      );
      await expectLater(
        backend.remoteHost!.liveStack.stackingGetResult(),
        throwsFormatException,
      );
    });
  });

  group('named filter operations', () {
    test(
      'a host without slot support receives no whole-stack mutation',
      () async {
        final fake = FakeNetworkClient()
          ..setDefaultResponse(status: 404, body: '{"error":"unknown route"}');
        final backend = _backend(fake);
        addTearDown(backend.dispose);
        await expectLater(
          backend.remoteHost!.liveStack.stackingStart(filterKey: 'Ha'),
          throwsException,
        );
        await expectLater(
          backend.remoteHost!.liveStack.stackingReset(filterKey: 'Ha'),
          throwsException,
        );
        await expectLater(
          backend.remoteHost!.liveStack.stackingStop(filterKey: 'Ha'),
          throwsException,
        );
        expect(fake.requests.map((r) => r.path), [
          '/api/stacking/filters/Ha/start',
          '/api/stacking/filters/Ha/reset',
          '/api/stacking/filters/Ha/stop',
        ]);
      },
    );

    test(
      'an explicit Unfiltered result fetches pixels from that slot',
      () async {
        final fake = FakeNetworkClient()
          ..setResponse(
            '/api/stacking/filters/Unfiltered/result',
            body: jsonEncode(_meta()),
          )
          ..setBinaryResponse(
            '/api/stacking/filters/Unfiltered/preview',
            bodyBytes: _le16([1, 2, 3, 4]),
          );
        final backend = _backend(fake);
        addTearDown(backend.dispose);
        final result = await backend.remoteHost!.liveStack.stackingGetResult(
          filterKey: 'Unfiltered',
        );
        expect(result.data, [1, 2, 3, 4]);
        expect(result.filterKey, 'Unfiltered');
      },
    );
    test('a missing key is omitted and a named key is sent', () async {
      final fake = FakeNetworkClient()
        ..setResponse(
          '/api/stacking/filters/Ha/reset',
          method: 'POST',
          body: '{}',
        )
        ..setResponse(
          '/api/stacking/filters/OIII/stop',
          method: 'POST',
          body: '{}',
        )
        ..setResponse(
          '/api/stacking/filters/SII/start',
          method: 'POST',
          body: jsonEncode({'status': 'started', 'stats': _zeroStats()}),
        )
        ..setResponse('/api/stacking/reset', method: 'POST', body: '{}')
        ..setResponse('/api/stacking/stop', method: 'POST', body: '{}')
        ..setResponse(
          '/api/stacking/start',
          method: 'POST',
          body: jsonEncode({'status': 'started', 'stats': _zeroStats()}),
        );
      final backend = _backend(fake);
      addTearDown(backend.dispose);

      await backend.remoteHost!.liveStack.stackingReset();
      await backend.remoteHost!.liveStack.stackingReset(filterKey: 'Ha');
      await backend.remoteHost!.liveStack.stackingReset(filterKey: '  ');
      await backend.remoteHost!.liveStack.stackingStop();
      await backend.remoteHost!.liveStack.stackingStop(filterKey: 'OIII');
      await backend.remoteHost!.liveStack.stackingStart(
        referencePath: '/host/ref.fits',
      );
      await backend.remoteHost!.liveStack.stackingStart(
        referencePath: '/host/sii.fits',
        filterKey: 'SII',
      );

      Map<String, dynamic> bodyAt(int index) =>
          jsonDecode(fake.requests[index].body!) as Map<String, dynamic>;

      expect(bodyAt(0).containsKey('filterKey'), isFalse);
      expect(fake.requests[1].path, '/api/stacking/filters/Ha/reset');
      expect(
        bodyAt(2).containsKey('filterKey'),
        isFalse,
        reason: 'a blank key keeps the whole-stack request',
      );
      expect(fake.requests[3].path, '/api/stacking/stop');
      expect(bodyAt(3).containsKey('filterKey'), isFalse);
      expect(fake.requests[4].path, '/api/stacking/filters/OIII/stop');
      expect(bodyAt(5).containsKey('filterKey'), isFalse);
      expect(bodyAt(5)['referencePath'], '/host/ref.fits');
      expect(fake.requests[6].path, '/api/stacking/filters/SII/start');
      expect(bodyAt(6)['referencePath'], '/host/sii.fits');
    });
  });
}

/// A stats body deliberately missing one required field (`totalFramesAttempted`).
Map<String, Object?> _statsBody() {
  final stats = {..._stats()}..remove('totalFramesAttempted');
  return {'stats': stats};
}

/// Register a `/result` + `/preview` pair and return a backend under test.
NetworkBackend _resultBackend({
  required Map<String, Object?> meta,
  required List<int> preview,
}) {
  final fake = FakeNetworkClient()
    ..setResponse('/api/stacking/result', body: jsonEncode(meta))
    ..setBinaryResponse('/api/stacking/preview', bodyBytes: preview);
  final backend = _backend(fake);
  addTearDown(backend.dispose);
  return backend;
}
