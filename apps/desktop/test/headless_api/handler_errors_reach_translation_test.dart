import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_desktop/headless_api/handlers/device_discovery_handlers.dart';
import 'package:skotiq_desktop/headless_api/handlers/planning_data_handlers.dart';
import 'package:skotiq_desktop/headless_api/handlers/scheduler_handlers.dart';
import 'package:shelf/shelf.dart';

import 'handler_test_helpers.dart';

class _Goals extends Mock implements IntegrationGoalService {}

class _Devices extends Mock implements DeviceBackend {}

const _timeout = bridge.SkotiqError(
  kind: bridge.ErrorKind.timeout,
  message: 'The driver did not answer within 10 s',
  retryable: true,
);

Future<({int status, Map<String, Object?> body})> _answer(
  Future<Response> response,
) async {
  final translated = await translateHandlerErrors(response);
  return (
    status: translated.statusCode,
    body: jsonDecode(await translated.readAsString()) as Map<String, Object?>,
  );
}

Request _get(String path) => Request('GET', Uri.parse('http://localhost$path'));

/// A failure a handler does not answer itself reaches the host's error
/// translation: a native error keeps the status its kind maps to, and every
/// failure carries the request id.
void main() {
  test(
    'a core error reaching the generic 500 answers its own sentence',
    () async {
      final goals = _Goals();
      when(goals.listAll).thenThrow(
        const ConnectionException(
          message: 'Not connected: mount',
          userMessage: 'The mount is not connected',
        ),
      );
      final container = createHeadlessTestContainer(
        overrides: [integrationGoalServiceProvider.overrideWithValue(goals)],
      );
      addTearDown(container.dispose);

      final reply = await _answer(
        PlanningDataHandlers(
          container,
        ).handleGetIntegrationGoals(_get('/api/goals')),
      );

      expect(reply.status, 500);
      expect(reply.body, {
        'error': 'internal_error',
        'message': 'The mount is not connected',
        'requestId': 'test-request',
      });
    },
  );

  test(
    'a native timeout reading goals answers 504 with the request id',
    () async {
      final goals = _Goals();
      when(goals.listAll).thenThrow(_timeout);
      final container = createHeadlessTestContainer(
        overrides: [integrationGoalServiceProvider.overrideWithValue(goals)],
      );
      addTearDown(container.dispose);

      final reply = await _answer(
        PlanningDataHandlers(
          container,
        ).handleGetIntegrationGoals(_get('/api/goals')),
      );

      expect(reply.status, 504);
      expect(reply.body, {
        'error': 'device_timeout',
        'message': 'The driver did not answer within 10 s',
        'requestId': 'test-request',
      });
    },
  );

  test(
    'a native timeout during a rescan answers 504 with the request id',
    () async {
      final devices = _Devices();
      when(devices.rescanDevices).thenThrow(_timeout);
      final container = createHeadlessTestContainer(
        overrides: [deviceBackendProvider.overrideWithValue(devices)],
      );
      addTearDown(container.dispose);

      final reply = await _answer(
        DeviceDiscoveryHandlers(container).handleRescanDevices(
          Request('POST', Uri.parse('http://localhost/api/devices/rescan')),
        ),
      );

      expect(reply.status, 504);
      expect(reply.body['error'], 'device_timeout');
      expect(reply.body['requestId'], 'test-request');
    },
  );

  test('a scheduler state that cannot be read answers 500 with the request id '
      'and the reason, not the exception text', () async {
    final container = createHeadlessTestContainer(
      overrides: [
        schedulerEngineReadyProvider.overrideWith(
          (ref) => Future.error(StateError('scheduler store is closed')),
        ),
      ],
    );
    addTearDown(container.dispose);

    final reply = await _answer(
      SchedulerHandlers(container).handleGetState(_get('/api/scheduler/state')),
    );

    expect(reply.status, 500);
    expect(reply.body, {
      'error': 'internal_error',
      'message': 'scheduler store is closed',
      'requestId': 'test-request',
    });
  });
}
