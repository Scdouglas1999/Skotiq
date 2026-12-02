import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_desktop/headless_api/handlers/device_handlers.dart';
import 'package:shelf/shelf.dart';

import 'handler_test_helpers.dart';
import 'package:skotiq_desktop/headless_api/job_manager.dart';

void main() {
  group('DeviceHandlers live view', () {
    late ProviderContainer container;
    late DeviceHandlers handlers;

    setUp(() {
      container = ProviderContainer();
      handlers = DeviceHandlers(
        container,
        jobManager: JobManager(emitEvent: (_) {}),
      );
    });

    tearDown(() {
      container.dispose();
    });

    test('live view missing deviceId returns JSON bad request', () async {
      final response = await translateHandlerErrors(
        handlers.handleCameraLiveViewFrame(
          Request(
            'GET',
            Uri.parse('http://localhost/api/camera/live-view/frame'),
          ),
        ),
      );

      expect(response.statusCode, HttpStatus.badRequest);
    });

    test('live view unknown camera returns JSON not found', () async {
      final response = await translateHandlerErrors(
        handlers.handleCameraLiveViewFrame(
          Request(
            'GET',
            Uri.parse(
              'http://localhost/api/camera/live-view/frame?deviceId=missing-camera',
            ),
          ),
        ),
      );

      expect(response.statusCode, HttpStatus.notFound);
    });

    // The driver names no device for an unsupported call; the camera is the
    // one the request named.
    for (final unnamed in <String?>[null, '']) {
      test('a camera without live view is named in the reply '
          '(driver id ${unnamed == null ? 'absent' : 'empty'})', () async {
        final container = ProviderContainer(
          overrides: [
            deviceBackendProvider.overrideWithValue(
              _NoLiveViewBackend(unnamed),
            ),
          ],
        );
        addTearDown(container.dispose);
        final handlers = DeviceHandlers(
          container,
          jobManager: JobManager(emitEvent: (_) {}),
        );

        final response = await translateHandlerErrors(
          handlers.handleCameraLiveViewFrame(
            Request(
              'GET',
              Uri.parse(
                'http://localhost/api/camera/live-view/frame?deviceId=cam-1',
              ),
            ),
          ),
        );

        expect(response.statusCode, HttpStatus.serviceUnavailable);
        final body = jsonDecode(await response.readAsString()) as Map;
        expect(
          body['message'],
          'Live view is not supported for cam-1 (live view)',
        );
      });
    }
  });
}

class _NoLiveViewBackend implements DeviceBackend {
  _NoLiveViewBackend(this.driverDeviceId);

  final String? driverDeviceId;

  @override
  Future<List<DeviceInfo>> getConnectedDevices() async => const [
    DeviceInfo(
      id: 'cam-1',
      name: 'Camera 1',
      deviceType: DeviceType.camera,
      driverType: DriverType.simulator,
      description: 'test camera',
      driverVersion: '1.0',
    ),
  ];

  @override
  Future<Uint8List> cameraLiveViewFrame(String deviceId) async =>
      throw bridge.SkotiqError(
        kind: bridge.ErrorKind.notSupported,
        message: 'live view',
        deviceId: driverDeviceId,
        retryable: false,
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
