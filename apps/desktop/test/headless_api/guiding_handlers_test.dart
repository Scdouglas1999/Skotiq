import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/database.dart' show SkotiqDatabase;
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart' show GuideCalibrationRecord;
import 'package:skotiq_core/settings.dart';
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_desktop/headless_api/handlers/guiding_handlers.dart';
import 'package:skotiq_desktop/headless_api_server/http_middleware.dart';
import 'package:shelf/shelf.dart';

import 'handler_test_helpers.dart';

class _MockBackend extends Mock implements SkotiqBackend {}

class _FixedBackendNotifier extends BackendNotifier {
  _FixedBackendNotifier(super.ref, SkotiqBackend backend) {
    state = backend;
  }
}

class _PHD2Settings extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() async => const AppSettingsState(
    phd2Host: 'localhost',
    phd2Port: 4400,
    phd2Path: '',
  );
}

const _savedSettle = GuideSettle(
  pixels: 0.8,
  seconds: 5,
  timeoutSeconds: 45,
  ditherPixels: 3,
  ditherRaOnly: true,
);

void main() {
  group('GuidingHandlers', () {
    late ProviderContainer container;
    late GuidingHandlers handlers;

    setUp(() {
      container = ProviderContainer();
      handlers = GuidingHandlers(
        container,
        savedSettle: () async => _savedSettle,
      );
    });

    tearDown(() {
      container.dispose();
    });

    test('algo param names validates axis with JSON bad request', () async {
      final response = await translateHandlerErrors(
        handlers.handlePhd2GetAlgoParamNames(
          Request(
            'GET',
            Uri.parse('http://localhost/api/phd2/algo-param-names?axis=bad'),
          ),
        ),
      );

      expect(response.statusCode, HttpStatus.badRequest);
      expect(response.headers['content-type'], 'application/json');
      final body = jsonDecode(await response.readAsString()) as Map;
      expect(body['error'], "Missing or invalid 'axis' query parameter");
    });

    test(
      'set algo param validates required value with JSON bad request',
      () async {
        final response = await translateHandlerErrors(
          handlers.handlePhd2SetAlgoParam(
            Request(
              'POST',
              Uri.parse('http://localhost/api/phd2/algo-param'),
              body: jsonEncode({'axis': 'ra', 'name': 'minMove'}),
            ),
          ),
        );

        expect(response.statusCode, HttpStatus.badRequest);
        expect(response.headers['content-type'], 'application/json');
        final body = jsonDecode(await response.readAsString()) as Map;
        expect(body['error'], 'value is required');
      },
    );

    test(
      'guider lock position validates missing coordinates as JSON',
      () async {
        final response = await translateHandlerErrors(
          handlers.handleGuiderSetLockPosition(
            Request(
              'POST',
              Uri.parse('http://localhost/api/guider/set-lock-position'),
              body: jsonEncode({'x': 10}),
            ),
          ),
        );

        expect(response.statusCode, HttpStatus.badRequest);
        expect(response.headers['content-type'], 'application/json');
        final body = jsonDecode(await response.readAsString()) as Map;
        expect(body['error'], 'y is required');
      },
    );

    test(
      'disconnected backend returns connected false without HTTP error',
      () async {
        final response = await translateHandlerErrors(
          handlers.handleGuiderGetStatus(
            Request('GET', Uri.parse('http://localhost/api/guider/status')),
          ),
        );

        expect(response.statusCode, HttpStatus.ok);
        expect(response.headers['content-type'], 'application/json');
        final body = jsonDecode(await response.readAsString()) as Map;
        expect(body['connected'], isFalse);
        expect(body['state'], 'Disconnected');
      },
    );

    test('status carries the guider pixel scale, null when unknown', () async {
      Future<Object?> scaleFor(double? pixelScale) async {
        final backend = _MockBackend();
        when(
          () => backend.eventStream,
        ).thenAnswer((_) => const Stream<SkotiqEvent>.empty());
        when(() => backend.guiderGetStatus()).thenAnswer(
          (_) async => Phd2Status(
            state: 'Guiding',
            connected: true,
            pixelScale: pixelScale,
          ),
        );
        final hostContainer = ProviderContainer(
          overrides: [
            backendProvider.overrideWith(
              (ref) => _FixedBackendNotifier(ref, backend),
            ),
          ],
        );
        addTearDown(hostContainer.dispose);
        final response =
            await GuidingHandlers(
              hostContainer,
              savedSettle: () async => _savedSettle,
            ).handleGuiderGetStatus(
              Request('GET', Uri.parse('http://localhost/api/guider/status')),
            );
        final body = jsonDecode(await response.readAsString()) as Map;
        expect(body.containsKey('pixelScale'), isTrue);
        return body['pixelScale'];
      }

      expect(await scaleFor(1.25), 1.25);
      expect(await scaleFor(null), isNull);
    });

    // Field test 2026-12-16: RMS 4.3 px with pixelScale 1.41439 and no unit
    // on either field. The pixel fields stay; arcsecond fields join them.
    test('status gives guide RMS in arcseconds beside the pixels', () async {
      Future<Map> statusWith(double? pixelScale) async {
        final backend = _MockBackend();
        when(
          () => backend.eventStream,
        ).thenAnswer((_) => const Stream<SkotiqEvent>.empty());
        when(() => backend.guiderGetStatus()).thenAnswer(
          (_) async => Phd2Status(
            state: 'Guiding',
            connected: true,
            rmsRa: 3.0,
            rmsDec: 2.81,
            rmsTotal: 4.3,
            pixelScale: pixelScale,
          ),
        );
        final hostContainer = ProviderContainer(
          overrides: [
            backendProvider.overrideWith(
              (ref) => _FixedBackendNotifier(ref, backend),
            ),
          ],
        );
        addTearDown(hostContainer.dispose);
        final response =
            await GuidingHandlers(
              hostContainer,
              savedSettle: () async => _savedSettle,
            ).handleGuiderGetStatus(
              Request('GET', Uri.parse('http://localhost/api/guider/status')),
            );
        return jsonDecode(await response.readAsString()) as Map;
      }

      final scaled = await statusWith(1.41439);
      expect(scaled['rmsTotal'], 4.3);
      expect(scaled['rmsUnit'], 'guidePixels');
      expect(scaled['rmsTotalArcsec'], closeTo(6.082, 0.001));
      expect(scaled['rmsRaArcsec'], closeTo(4.243, 0.001));
      expect(scaled['rmsDecArcsec'], closeTo(3.974, 0.001));

      final unscaled = await statusWith(null);
      expect(unscaled['rmsTotal'], 4.3);
      expect(unscaled.containsKey('rmsTotalArcsec'), isTrue);
      expect(unscaled['rmsTotalArcsec'], isNull);
    });

    // An autofocus guiding stop is not a lost star: the status says why guiding
    // is stopped.
    test('status says why the guider is stopped', () async {
      final backend = _MockBackend();
      when(
        () => backend.eventStream,
      ).thenAnswer((_) => const Stream<SkotiqEvent>.empty());
      when(() => backend.guiderGetStatus()).thenAnswer(
        (_) async => const Phd2Status(
          state: 'Stopped',
          connected: true,
          stopReason: 'autofocus',
        ),
      );
      final hostContainer = ProviderContainer(
        overrides: [
          backendProvider.overrideWith(
            (ref) => _FixedBackendNotifier(ref, backend),
          ),
        ],
      );
      addTearDown(hostContainer.dispose);
      final response =
          await GuidingHandlers(
            hostContainer,
            savedSettle: () async => _savedSettle,
          ).handleGuiderGetStatus(
            Request('GET', Uri.parse('http://localhost/api/guider/status')),
          );
      final body = jsonDecode(await response.readAsString()) as Map;
      expect(body['stopReason'], 'autofocus');
      expect(body['stopReasonText'], 'Guiding paused for autofocus');
    });

    // The built-in guider's scale, stars and calibration reach a linked
    // client through the one guider route, which names the guider answering.
    test('guider status and calibration answer for the host guider', () async {
      final backend = _MockBackend();
      when(
        () => backend.eventStream,
      ).thenAnswer((_) => const Stream<SkotiqEvent>.empty());
      when(() => backend.guiderGetStatus()).thenAnswer(
        (_) async => const Phd2Status(
          deviceId: builtinGuiderDeviceId,
          state: 'Guiding',
          connected: true,
          pixelScale: 3.22,
          trackedStars: [GuideStar(id: 0, x: 10, y: 12, snr: 18, isLock: true)],
        ),
      );
      when(() => backend.guiderGetCalibration()).thenAnswer(
        (_) async => const Phd2CalibrationData(
          isCalibrated: true,
          rotationAngle: 10.2,
          raRate: 16.0,
          decRate: 12.0,
        ),
      );
      // The calibration reply reads the host's calibration record and site.
      final database = SkotiqDatabase.forTesting(NativeDatabase.memory());
      addTearDown(database.close);
      final hostContainer = ProviderContainer(
        overrides: [
          backendProvider.overrideWith(
            (ref) => _FixedBackendNotifier(ref, backend),
          ),
          databaseProvider.overrideWithValue(database),
        ],
      );
      addTearDown(hostContainer.dispose);
      final handlers = GuidingHandlers(
        hostContainer,
        savedSettle: () async => _savedSettle,
      );

      final status =
          jsonDecode(
                await (await handlers.handleGuiderGetStatus(
                  Request(
                    'GET',
                    Uri.parse('http://localhost/api/guider/status'),
                  ),
                )).readAsString(),
              )
              as Map;
      final decoded = Phd2Status.fromJson(status.cast<String, dynamic>());
      expect(decoded.deviceId, builtinGuiderDeviceId);
      expect(decoded.pixelScale, 3.22);
      expect(decoded.trackedStars.single.isLock, isTrue);

      final calibration =
          jsonDecode(
                await (await handlers.handleGuiderGetCalibration(
                  Request(
                    'GET',
                    Uri.parse('http://localhost/api/guider/calibration'),
                  ),
                )).readAsString(),
              )
              as Map;
      expect(calibration['isCalibrated'], isTrue);
      expect(calibration['raAngle'], 10.2);
      expect(calibration['raRate'], 16.0);
      // A calibration Skotiq never saw made has no age.
      expect(calibration['standing'], {
        'recorded': false,
        'ageSeconds': null,
        'differences': <String>[],
      });

      // One it saw made has its age, and what changed since.
      await hostContainer
          .read(guideCalibrationRecordProvider.notifier)
          .write(
            GuideCalibrationRecord(
              at: DateTime.now().subtract(const Duration(days: 57)),
              raRate: 16.0,
              decRate: 12.0,
              rotationAngle: 10.2,
              pixelScale: 1.414,
            ),
          );
      await hostContainer
          .read(siteMarkedNewAtProvider.notifier)
          .write(DateTime.now().subtract(const Duration(days: 1)));
      final standing =
          (jsonDecode(
                    await (await handlers.handleGuiderGetCalibration(
                      Request(
                        'GET',
                        Uri.parse('http://localhost/api/guider/calibration'),
                      ),
                    )).readAsString(),
                  )
                  as Map)['standing']
              as Map;
      expect(standing['recorded'], isTrue);
      expect(standing['ageSeconds'] ~/ 86400, 57);
      expect(standing['differences'], ['the site was marked as new']);
    });

    test(
      'dithering a paused guider is a conflict with a plain sentence',
      () async {
        final backend = _MockBackend();
        when(
          () => backend.eventStream,
        ).thenAnswer((_) => const Stream<SkotiqEvent>.empty());
        when(
          () => backend.guiderDither(
            amount: any(named: 'amount'),
            raOnly: any(named: 'raOnly'),
            settlePixels: any(named: 'settlePixels'),
            settleTime: any(named: 'settleTime'),
            settleTimeout: any(named: 'settleTimeout'),
          ),
        ).thenThrow(
          const bridge.SkotiqError(
            kind: bridge.ErrorKind.invalidState,
            message: 'Guiding is paused. Resume guiding before dithering.',
            retryable: false,
          ),
        );
        final hostContainer = ProviderContainer(
          overrides: [
            backendProvider.overrideWith(
              (ref) => _FixedBackendNotifier(ref, backend),
            ),
          ],
        );
        addTearDown(hostContainer.dispose);

        final handlers = GuidingHandlers(
          hostContainer,
          savedSettle: () async => _savedSettle,
        );
        final response =
            await errorTranslationMiddleware(
              logError: (_, {fields}) {},
              requestIdFor: (_) => 'test-request-id',
            )(handlers.handleGuiderDither)(
              Request(
                'POST',
                Uri.parse('http://localhost/api/guider/dither'),
                body: jsonEncode({'amount': 3.0}),
              ),
            );

        expect(response.statusCode, HttpStatus.conflict);
        final body = jsonDecode(await response.readAsString()) as Map;
        expect(body['error'], 'device_error');
        expect(
          body['message'],
          'Guiding is paused. Resume guiding before dithering.',
        );
      },
    );

    test('pause and resume reach the host guider', () async {
      final backend = _MockBackend();
      when(
        () => backend.eventStream,
      ).thenAnswer((_) => const Stream<SkotiqEvent>.empty());
      when(() => backend.guiderSetPaused(any())).thenAnswer((_) async {});
      final hostContainer = ProviderContainer(
        overrides: [
          backendProvider.overrideWith(
            (ref) => _FixedBackendNotifier(ref, backend),
          ),
        ],
      );
      addTearDown(hostContainer.dispose);
      final handlers = GuidingHandlers(
        hostContainer,
        savedSettle: () async => _savedSettle,
      );

      for (final paused in [true, false]) {
        final response = await handlers.handleGuiderSetPaused(
          Request(
            'POST',
            Uri.parse('http://localhost/api/guider/pause'),
            body: jsonEncode({'paused': paused}),
          ),
        );
        expect(response.statusCode, HttpStatus.ok);
      }
      verifyInOrder([
        () => backend.guiderSetPaused(true),
        () => backend.guiderSetPaused(false),
      ]);
    });

    test('connect forwards the requested host and port to the host', () async {
      final backend = _MockBackend();
      when(
        () => backend.eventStream,
      ).thenAnswer((_) => const Stream<SkotiqEvent>.empty());
      when(
        () => backend.phd2Connect(
          host: any(named: 'host'),
          port: any(named: 'port'),
        ),
      ).thenAnswer((_) async {});
      when(() => backend.guiderGetStatus()).thenAnswer(
        (_) async => const Phd2Status(
          deviceId: kPhd2CanonicalId,
          state: 'Stopped',
          connected: true,
          rmsRa: 0,
          rmsDec: 0,
          rmsTotal: 0,
          snr: 0,
          starMass: 0,
          avgDistance: 0,
        ),
      );
      final hostContainer = ProviderContainer(
        overrides: [
          backendProvider.overrideWith(
            (ref) => _FixedBackendNotifier(ref, backend),
          ),
          appSettingsProvider.overrideWith(_PHD2Settings.new),
        ],
      );
      addTearDown(hostContainer.dispose);
      final hostHandlers = GuidingHandlers(
        hostContainer,
        savedSettle: () async => _savedSettle,
      );

      final response = await hostHandlers.handlePhd2Connect(
        Request(
          'POST',
          Uri.parse('http://localhost/api/phd2/connect'),
          body: jsonEncode({'host': '10.0.0.9', 'port': 4401}),
        ),
      );

      expect(response.statusCode, HttpStatus.ok);
      verify(() => backend.phd2Connect(host: '10.0.0.9', port: 4401)).called(1);
    });

    test(
      'start rejects impossible settle bounds before backend work',
      () async {
        final response = await translateHandlerErrors(
          handlers.handleGuiderStartGuiding(
            Request(
              'POST',
              Uri.parse('http://localhost/api/guider/start-guiding'),
              body: jsonEncode({'settlePixels': 0}),
            ),
          ),
        );

        expect(response.statusCode, HttpStatus.badRequest);
        final body = jsonDecode(await response.readAsString()) as Map;
        expect(body['field'], 'settlePixels');
      },
    );

    test('Stop is the final host command when Start was in flight', () async {
      final backend = _MockBackend();
      when(
        () => backend.eventStream,
      ).thenAnswer((_) => const Stream<SkotiqEvent>.empty());
      final startGate = Completer<void>();
      when(
        () => backend.guiderStartGuiding(
          settlePixels: any(named: 'settlePixels'),
          settleTime: any(named: 'settleTime'),
          settleTimeout: any(named: 'settleTimeout'),
        ),
      ).thenAnswer((_) => startGate.future);
      when(() => backend.guiderStopGuiding()).thenAnswer((_) async {});
      final hostContainer = ProviderContainer(
        overrides: [
          backendProvider.overrideWith(
            (ref) => _FixedBackendNotifier(ref, backend),
          ),
        ],
      );
      addTearDown(hostContainer.dispose);
      final hostHandlers = GuidingHandlers(
        hostContainer,
        savedSettle: () async => _savedSettle,
      );
      final start = hostHandlers.handleGuiderStartGuiding(
        Request(
          'POST',
          Uri.parse('http://localhost/api/guider/start-guiding'),
          body: jsonEncode(<String, Object?>{}),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      final stop = hostHandlers.handleGuiderStopGuiding(
        Request(
          'POST',
          Uri.parse('http://localhost/api/guider/stop-guiding'),
          body: jsonEncode(<String, Object?>{}),
        ),
      );

      await Future<void>.delayed(Duration.zero);
      verify(() => backend.guiderStopGuiding()).called(1);
      startGate.complete();
      await start;
      await stop;
      verify(() => backend.guiderStopGuiding()).called(1);
    });

    group('a request that omits values takes the saved guide settings', () {
      late _MockBackend backend;
      late GuidingHandlers hostHandlers;

      setUp(() {
        backend = _MockBackend();
        when(
          () => backend.eventStream,
        ).thenAnswer((_) => const Stream<SkotiqEvent>.empty());
        when(
          () => backend.guiderStartGuiding(
            settlePixels: any(named: 'settlePixels'),
            settleTime: any(named: 'settleTime'),
            settleTimeout: any(named: 'settleTimeout'),
          ),
        ).thenAnswer((_) async {});
        when(
          () => backend.guiderDither(
            amount: any(named: 'amount'),
            raOnly: any(named: 'raOnly'),
            settlePixels: any(named: 'settlePixels'),
            settleTime: any(named: 'settleTime'),
            settleTimeout: any(named: 'settleTimeout'),
          ),
        ).thenAnswer((_) async {});
        final hostContainer = ProviderContainer(
          overrides: [
            backendProvider.overrideWith(
              (ref) => _FixedBackendNotifier(ref, backend),
            ),
          ],
        );
        addTearDown(hostContainer.dispose);
        hostHandlers = GuidingHandlers(
          hostContainer,
          savedSettle: () async => _savedSettle,
        );
      });

      test('start guiding', () async {
        final response = await hostHandlers.handleGuiderStartGuiding(
          Request(
            'POST',
            Uri.parse('http://localhost/api/guider/start-guiding'),
            body: jsonEncode(<String, Object?>{}),
          ),
        );

        expect(response.statusCode, HttpStatus.ok);
        verify(
          () => backend.guiderStartGuiding(
            settlePixels: 0.8,
            settleTime: 5,
            settleTimeout: 45,
          ),
        ).called(1);
      });

      test('dither', () async {
        final response = await hostHandlers.handleGuiderDither(
          Request(
            'POST',
            Uri.parse('http://localhost/api/guider/dither'),
            body: jsonEncode(<String, Object?>{}),
          ),
        );

        expect(response.statusCode, HttpStatus.ok);
        verify(
          () => backend.guiderDither(
            amount: 3,
            raOnly: true,
            settlePixels: 0.8,
            settleTime: 5,
            settleTimeout: 45,
          ),
        ).called(1);
      });
    });
  });

  // Fail-closed semantic validation of the GET/query endpoints: a supplied but
  // malformed value must be a 400 BEFORE any backend probe, while absence keeps
  // the documented default. A capturing backend proves both the forwarded value
  // and that no probe runs on rejection.
  group('GuidingHandlers query validation (fail-closed)', () {
    late _CapturingGuidingBackend backend;
    late ProviderContainer container;
    late GuidingHandlers handlers;

    setUp(() {
      backend = _CapturingGuidingBackend();
      container = ProviderContainer(
        overrides: [
          backendProvider.overrideWith(
            (ref) => _FixedBackendNotifier(ref, backend),
          ),
        ],
      );
      handlers = GuidingHandlers(
        container,
        savedSettle: () async => _savedSettle,
      );
    });

    tearDown(() => container.dispose());

    Future<Response> isRunning(String qs) => translateHandlerErrors(
      handlers.handlePhd2IsRunning(
        Request('GET', Uri.parse('http://localhost/api/phd2/is-running$qs')),
      ),
    );

    test('is-running: absent host+port forwards localhost:4400', () async {
      final r = await isRunning('');
      expect(r.statusCode, HttpStatus.ok);
      expect(backend.isRunningHost, 'localhost');
      expect(backend.isRunningPort, 4400);
    });

    test('is-running: valid host+port forwards verbatim', () async {
      final r = await isRunning('?host=10.0.0.5&port=4402');
      expect(r.statusCode, HttpStatus.ok);
      expect(backend.isRunningHost, '10.0.0.5');
      expect(backend.isRunningPort, 4402);
    });

    test('is-running: empty port is treated as absent → 4400', () async {
      final r = await isRunning('?port=');
      expect(r.statusCode, HttpStatus.ok);
      expect(backend.isRunningPort, 4400);
    });

    test('is-running: port boundaries 1 and 65535 accepted', () async {
      expect((await isRunning('?port=1')).statusCode, HttpStatus.ok);
      expect(backend.isRunningPort, 1);
      expect((await isRunning('?port=65535')).statusCode, HttpStatus.ok);
      expect(backend.isRunningPort, 65535);
    });

    for (final badPort in ['abc', '0', '-1', '70000', '4400.5', '1e3']) {
      test('is-running: rejects port "$badPort" (400, no probe)', () async {
        final r = await isRunning('?port=$badPort');
        expect(r.statusCode, HttpStatus.badRequest);
        final body = jsonDecode(await r.readAsString()) as Map;
        expect(body['field'], 'port');
        expect(
          backend.isRunningPort,
          isNull,
          reason: 'no backend probe on an invalid port',
        );
      });
    }

    test('is-running: blank host is 400 and does no work', () async {
      final r = await isRunning('?host=%20%20');
      expect(r.statusCode, HttpStatus.badRequest);
      final body = jsonDecode(await r.readAsString()) as Map;
      expect(body['field'], 'host');
      expect(backend.isRunningHost, isNull);
    });

    Future<Response> probe(String qs) => translateHandlerErrors(
      handlers.handlePhd2Probe(
        Request('GET', Uri.parse('http://localhost/api/phd2/probe$qs')),
      ),
    );

    test(
      'probe: forwards the endpoint and returns version + profile',
      () async {
        // A remote client cannot reach the host's loopback PHD2 socket, so the
        // version/profile readout on its Settings page is only as good as this
        // endpoint.
        final r = await probe('?host=10.0.0.5&port=4402');
        expect(r.statusCode, HttpStatus.ok);
        expect(backend.probeHost, '10.0.0.5');
        expect(backend.probePort, 4402);
        final body = jsonDecode(await r.readAsString()) as Map<String, dynamic>;
        expect(body['outcome'], 'identified');
        expect(body['version'], '2.6.13');
        expect(body['profile'], 'Main rig');
      },
    );

    test('probe: absent host+port forwards localhost:4400', () async {
      expect((await probe('')).statusCode, HttpStatus.ok);
      expect(backend.probeHost, 'localhost');
      expect(backend.probePort, 4400);
    });

    test('probe: rejects a bad port (400, no probe)', () async {
      final r = await probe('?port=70000');
      expect(r.statusCode, HttpStatus.badRequest);
      expect(backend.probePort, isNull);
    });

    Future<Response> guiderStarImage(String qs) => translateHandlerErrors(
      handlers.handleGuiderGetStarImage(
        Request('GET', Uri.parse('http://localhost/api/guider/star-image$qs')),
      ),
    );

    test('guider star-image: absent size forwards default 50', () async {
      expect((await guiderStarImage('')).statusCode, HttpStatus.ok);
      expect(backend.guiderStarImageSize, 50);
    });

    test('guider star-image: valid + max-boundary sizes forward', () async {
      expect((await guiderStarImage('?size=200')).statusCode, HttpStatus.ok);
      expect(backend.guiderStarImageSize, 200);
      expect((await guiderStarImage('?size=2048')).statusCode, HttpStatus.ok);
      expect(backend.guiderStarImageSize, 2048);
    });

    for (final bad in ['abc', '0', '-1', '2049', '50.5', 'NaN']) {
      test('guider star-image: rejects size "$bad" (400, no probe)', () async {
        final r = await guiderStarImage('?size=$bad');
        expect(r.statusCode, HttpStatus.badRequest);
        expect(backend.guiderStarImageSize, isNull);
      });
    }
  });

  group('GuidingHandlers normal empty guider state', () {
    late ProviderContainer container;
    late GuidingHandlers handlers;

    setUp(() {
      final backend = _NoPHD2SelectionBackend();
      container = ProviderContainer(
        overrides: [
          backendProvider.overrideWith(
            (ref) => _FixedBackendNotifier(ref, backend),
          ),
        ],
      );
      handlers = GuidingHandlers(
        container,
        savedSettle: () async => _savedSettle,
      );
    });

    tearDown(() => container.dispose());

    test('missing lock position is a structured conflict', () async {
      final response = await translateHandlerErrors(
        handlers.handleGuiderGetLockPosition(
          Request(
            'GET',
            Uri.parse('http://localhost/api/guider/lock-position'),
          ),
        ),
      );

      expect(response.statusCode, HttpStatus.conflict);
      final body = jsonDecode(await response.readAsString()) as Map;
      expect(body['code'], 'no_lock_position');
      expect(body['error'], 'The guider has no guide-star lock position.');
    });

    test('missing selected star image is a structured conflict', () async {
      final response = await translateHandlerErrors(
        handlers.handleGuiderGetStarImage(
          Request('GET', Uri.parse('http://localhost/api/guider/star-image')),
        ),
      );

      expect(response.statusCode, HttpStatus.conflict);
      final body = jsonDecode(await response.readAsString()) as Map;
      expect(body['code'], 'no_star_selected');
      expect(body['error'], 'The guider has no guide star selected.');
    });
  });
}

/// [DisconnectedBackend] that records the forwarded host/port/size instead of
/// throwing, so tests can assert what reached the backend (and that nothing did
/// on a rejected request).
class _CapturingGuidingBackend extends DisconnectedBackend {
  String? isRunningHost;
  int? isRunningPort;
  String? probeHost;
  int? probePort;
  int? guiderStarImageSize;

  @override
  Future<bool> isPhd2Running({
    String host = 'localhost',
    int port = 4400,
  }) async {
    isRunningHost = host;
    isRunningPort = port;
    return true;
  }

  @override
  Future<Phd2ProbeResult> phd2Probe({
    String host = 'localhost',
    int port = 4400,
  }) async {
    probeHost = host;
    probePort = port;
    return const Phd2ProbeResult(
      outcome: Phd2ProbeOutcome.identified,
      version: '2.6.13',
      profile: 'Main rig',
    );
  }

  @override
  Future<Phd2StarImage> guiderGetStarImage({int size = 50}) async {
    guiderStarImageSize = size;
    return _emptyStarImage(size);
  }

  static Phd2StarImage _emptyStarImage(int size) => Phd2StarImage(
    frame: 1,
    width: size,
    height: size,
    starX: 0,
    starY: 0,
    pixels: Uint8List(0),
  );
}

class _NoPHD2SelectionBackend extends DisconnectedBackend {
  @override
  Future<(double, double)> guiderGetLockPosition() {
    throw const bridge.SkotiqError(
      kind: bridge.ErrorKind.noLockPosition,
      message:
          'Failed to get lock position: get_lock_position: expected array, got null',
      retryable: true,
    );
  }

  @override
  Future<Phd2StarImage> guiderGetStarImage({int size = 50}) {
    throw const bridge.SkotiqError(
      kind: bridge.ErrorKind.noStarSelected,
      message: 'Failed to get star image: PHD2 error: no star selected',
      retryable: true,
    );
  }
}
