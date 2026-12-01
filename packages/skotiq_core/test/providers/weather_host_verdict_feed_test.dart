// A linked client has one feed of the host's safety verdict: its runtime
// channel. The host is read once when the client's safety state is created;
// the link's health, not a poll, marks the verdict unavailable.

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

import '../harness/in_memory_database.dart';

class _MockNetworkBackend extends Mock implements NetworkBackend {}

class _PinnedBackend extends BackendNotifier {
  _PinnedBackend(super.ref, SkotiqBackend backend) {
    state = backend;
  }
}

WeatherSafetyState _verdict(String reason) => WeatherSafetyState(
  status: WeatherSafetyStatus.unsafe,
  actions: WeatherSafetyActions(shouldPause: true, reason: reason),
  currentAlertLevel: AlertLevel.values.last,
  lastEvaluation: DateTime.utc(2026, 11, 30, 3),
);

typedef _Client = ({
  ProviderContainer container,
  _MockNetworkBackend backend,
  StreamController<BackendConnectionState> link,
  void Function(BackendConnectionState) setLink,
  void Function(bool) setRejected,
});

_Client _client({Future<Map<String, dynamic>> Function()? answer}) {
  final backend = _MockNetworkBackend();
  final link = StreamController<BackendConnectionState>.broadcast();
  addTearDown(link.close);
  var connection = BackendConnectionState.connected;
  var rejected = false;
  when(() => backend.connectionState).thenAnswer((_) => connection);
  when(() => backend.connectionStateStream).thenAnswer((_) => link.stream);
  when(() => backend.isAuthTokenRejected).thenAnswer((_) => rejected);
  when(() => backend.getSafetyStatus()).thenAnswer(
    (_) => answer?.call() ?? Future.value(_verdict('host says rain').toJson()),
  );
  final container = ProviderContainer(
    overrides: [
      inMemoryDatabaseOverride(),
      backendProvider.overrideWith((ref) => _PinnedBackend(ref, backend)),
    ],
  );
  addTearDown(container.dispose);
  return (
    container: container,
    backend: backend,
    link: link,
    setLink: (state) {
      connection = state;
      link.add(state);
    },
    setRejected: (value) => rejected = value,
  );
}

void main() {
  test('the host is read once, not polled', () {
    fakeAsync((async) {
      final c = _client();
      c.container.read(weatherSafetyProvider);
      async.flushMicrotasks();
      expect(
        c.container.read(weatherSafetyProvider).actions.reason,
        'host says rain',
      );

      async.elapse(const Duration(minutes: 1));

      verify(() => c.backend.getSafetyStatus()).called(1);
    });
  });

  test('a dropped link marks the verdict unavailable at once', () async {
    final c = _client();
    c.container.read(weatherSafetyProvider);
    await Future<void>.delayed(Duration.zero);
    expect(
      c.container.read(weatherSafetyProvider).hostVerdictUnavailable,
      isFalse,
    );

    c.setLink(BackendConnectionState.reconnecting);
    await Future<void>.delayed(Duration.zero);

    final shown = c.container.read(weatherSafetyProvider);
    expect(shown.hostVerdictUnavailable, isTrue);
    expect(shown.isSafe, isFalse);
    expect(shown.failModeWarning, contains('not connected'));
  });

  test('a refused token says so at once', () async {
    final c = _client();
    c.container.read(weatherSafetyProvider);
    await Future<void>.delayed(Duration.zero);

    c.setRejected(true);
    c.setLink(BackendConnectionState.disconnected);
    await Future<void>.delayed(Duration.zero);

    final shown = c.container.read(weatherSafetyProvider);
    expect(shown.hostVerdictUnavailable, isTrue);
    expect(shown.failModeWarning, contains('access token'));
  });

  test('the first read does not replace a verdict the channel already '
      'delivered', () async {
    final answer = Completer<Map<String, dynamic>>();
    final c = _client(answer: () => answer.future);
    c.container.read(weatherSafetyProvider);

    c.container
        .read(weatherSafetyProvider.notifier)
        .applyHostVerdict(_verdict('channel says clouds'));
    answer.complete(_verdict('older answer').toJson());
    await Future<void>.delayed(Duration.zero);

    expect(
      c.container.read(weatherSafetyProvider).actions.reason,
      'channel says clouds',
    );
  });

  test('after a reconnect the host verdict shows again', () async {
    final c = _client();
    c.container.read(weatherSafetyProvider);
    await Future<void>.delayed(Duration.zero);
    c.setLink(BackendConnectionState.reconnecting);
    await Future<void>.delayed(Duration.zero);

    c.setLink(BackendConnectionState.connected);
    c.container
        .read(weatherSafetyProvider.notifier)
        .applyHostVerdict(_verdict('host says rain'));

    final shown = c.container.read(weatherSafetyProvider);
    expect(shown.hostVerdictUnavailable, isFalse);
    expect(shown.actions.reason, 'host says rain');
  });
}
