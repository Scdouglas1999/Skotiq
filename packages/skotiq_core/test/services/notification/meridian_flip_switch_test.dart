// Settings → Notifications "Meridian flip" is the one switch for flip notices:
// a run's flip is silenced by it as well as the flip monitor's.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/src/settings/app_settings_state.g.dart';

import 'recording_router.dart';

SkotiqEvent _flipSucceeded() => SkotiqEvent(
  timestamp: DateTime.now().millisecondsSinceEpoch,
  severity: EventSeverity.info,
  category: EventCategory.sequencer,
  eventType: 'MeridianFlipOutcome',
  data: const {
    'outcome': 'success',
    'target_name': 'M31',
    'new_pier_side': 'West',
    'duration_secs': 41.2,
    'attempts': 1,
    'failed_steps': <String>[],
    'error': null,
    'action_taken': null,
  },
);

Future<List<NotificationMessage>> _toldForRunFlip(
  AppSettingsState? settings,
) async {
  final transport = RecordingTransport(NotificationTransportKind.inApp);
  final router = NotificationRouter(
    transports: [transport],
    matrix: NotificationRoutingMatrix(
      rules: {
        for (final category in NotificationCategory.values)
          category: const NotificationRoutingRule(),
      },
    ),
    readSettings: () => settings,
  );
  final events = StreamController<SkotiqEvent>();
  router.attachEventStream(events.stream);
  events.add(_flipSucceeded());
  await Future<void>.delayed(Duration.zero);
  await events.close();
  await router.dispose();
  return transport.sent;
}

void main() {
  test(
    'a run\'s flip is not told while the Meridian flip switch is off',
    () async {
      final sent = await _toldForRunFlip(
        const AppSettingsState(notifyOnMeridianFlip: false),
      );
      expect(sent, isEmpty);
    },
  );

  test('a run\'s flip is told while the Meridian flip switch is on', () async {
    final sent = await _toldForRunFlip(
      const AppSettingsState(notifyOnMeridianFlip: true),
    );
    expect(sent.map((m) => m.category), [
      NotificationCategory.meridianFlipPerformed,
    ]);
  });

  test('a run\'s flip is told before the switches have loaded', () async {
    final sent = await _toldForRunFlip(null);
    expect(sent, hasLength(1));
  });

  test('the phone push is not offered for a flip while the switch is off', () {
    final router = NotificationRouter(
      transports: [RecordingTransport(NotificationTransportKind.systemPush)],
      readSettings: () => const AppSettingsState(notifyOnMeridianFlip: false),
    );
    expect(
      router.wouldPush(
        NotificationCategory.meridianFlipPerformed,
        severity: EventSeverity.info,
      ),
      isFalse,
    );
  });

  test('the Darkroom draft follows the End of the night switch', () {
    final transport = RecordingTransport(NotificationTransportKind.inApp);
    final router = NotificationRouter(
      transports: [transport],
      readSettings: () =>
          const AppSettingsState(notifyOnSequenceComplete: false),
    );
    final outcome = router.routeRendered(
      category: NotificationCategory.darkroomDraftReady,
      title: 'Your draft is ready',
      body: 'Open it.',
    );
    expect(outcome.anyDispatched, isFalse);
    expect(transport.sent, isEmpty);
  });
}
