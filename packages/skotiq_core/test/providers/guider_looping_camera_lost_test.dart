// Looping without frames reaches the app as the guider's own state word, and
// every control rule stays that of looping.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/utils.dart';

import '../harness/event_wire.dart';
import '../harness/in_memory_database.dart';

class _EventBackend extends Fake implements FfiBackend {
  _EventBackend(this._events);

  final Stream<SkotiqEvent> _events;

  @override
  Stream<SkotiqEvent> get eventStream => _events;

  @override
  void dispose() {}

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.memberName.toString());
}

class _FixedBackendNotifier extends BackendNotifier {
  _FixedBackendNotifier(super.ref, SkotiqBackend backend) : super() {
    state = backend;
  }
}

class _MockNetwork extends Mock implements NetworkBackend {}

void main() {
  test(
    'looping that loses its frames says so, and looping again clears it',
    () async {
      final events = StreamController<SkotiqEvent>.broadcast();
      addTearDown(events.close);
      final container = ProviderContainer(
        overrides: [
          backendProvider.overrideWith(
            (ref) => _FixedBackendNotifier(ref, _EventBackend(events.stream)),
          ),
          loggingServiceProvider.overrideWithValue(LoggingService()),
        ],
      );
      addTearDown(container.dispose);
      container.read(phd2ControllerProvider);

      Future<void> send(String word) async {
        events.add(
          ffiWireEvent(
            bridge.EventPayload.guiding(
              bridge.GuidingEvent.appState(state: word),
            ),
          ),
        );
        await Future<void>.delayed(Duration.zero);
      }

      await send('LoopingCameraLost');
      expect(container.read(phd2StateProvider), Phd2State.looping);
      expect(container.read(guiderLoopingCameraLostProvider), isTrue);
      expect(container.read(phd2StateProvider).inGuideSession, isFalse);

      await send('Looping');
      expect(container.read(phd2StateProvider), Phd2State.looping);
      expect(container.read(guiderLoopingCameraLostProvider), isFalse);
    },
  );

  test('a linked client shows looping without frames from the host status', () {
    final link = _MockNetwork();
    when(
      () => link.eventStream,
    ).thenAnswer((_) => const Stream<SkotiqEvent>.empty());
    final viewer = ProviderContainer(
      overrides: [
        inMemoryDatabaseOverride(),
        backendProvider.overrideWith((ref) => _FixedBackendNotifier(ref, link)),
      ],
    );
    addTearDown(viewer.dispose);

    const GuiderStatusChannel().apply(
      RuntimeApplyContext(viewer, networkBackend: link),
      const {'state': 'looping', 'loopingCameraLost': true},
    );
    expect(viewer.read(phd2StateProvider), Phd2State.looping);
    expect(viewer.read(guiderLoopingCameraLostProvider), isTrue);

    const GuiderStatusChannel().apply(
      RuntimeApplyContext(viewer, networkBackend: link),
      const {'state': 'looping', 'loopingCameraLost': false},
    );
    expect(viewer.read(guiderLoopingCameraLostProvider), isFalse);
  });
}
