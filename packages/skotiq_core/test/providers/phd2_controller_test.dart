// Behavioural tests for Phd2Controller's trust/reliability hardening:
//   * command gate (double-tap → one native call or deterministic rejection),
//   * Stop can pre-empt an in-flight Start (safe abort),
//   * async command failure is caught and does NOT clear live state,
//   * unrecognised PHD2 AppState → `unknown` (never a false `stopped`),
//   * explicit Disconnect cancels the crash-relaunch path and stays down,
//   * a NON-user link loss still auto-relaunches,
//   * local/FFI connect honours the requested host/port instead of silently
//     discarding it.
import 'dart:async';

import 'package:drift/native.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart';
import 'package:skotiq_core/utils.dart';

class _MockBackend extends Mock implements SkotiqBackend {}

class _MockFfiBackend extends Mock implements FfiBackend {}

class _FixedBackendNotifier extends BackendNotifier {
  _FixedBackendNotifier(super.ref, SkotiqBackend backend) : super() {
    state = backend;
  }
}

/// Settings with a NON-local PHD2 host so the auto-launch branch
/// (`Phd2Launcher.ensureRunning`, which would try to spawn a process / probe a
/// socket) is skipped in tests — only the TCP connect is exercised.
class _SettingsNotifier extends AppSettingsNotifier {
  _SettingsNotifier([this._settings = _remotePhd2]);

  static const _remotePhd2 = AppSettingsState(
    phd2Host: '10.0.0.9',
    phd2Port: 4400,
    phd2Path: '',
  );

  final AppSettingsState _settings;

  @override
  Future<AppSettingsState> build() async => _settings;
}

const _connectedStatus = Phd2Status(
  deviceId: kPhd2CanonicalId,
  state: 'Guiding',
  connected: true,
  rmsRa: 0,
  rmsDec: 0,
  rmsTotal: 0,
  snr: 0,
  starMass: 0,
  avgDistance: 0,
);

SkotiqEvent _guidingEvent(String eventType, [Map<String, dynamic>? data]) =>
    SkotiqEvent(
      timestamp: 0,
      severity: EventSeverity.info,
      category: EventCategory.guiding,
      eventType: eventType,
      data: data ?? const {},
    );

ProviderContainer _container(
  SkotiqBackend backend, {
  DateTime Function()? now,
  AppSettingsState? settings,
}) {
  return ProviderContainer(
    overrides: [
      guideSettleProvider.overrideWithValue(
        SequencerDefaults.initial.guideSettle,
      ),
      backendProvider.overrideWith(
        (ref) => _FixedBackendNotifier(ref, backend),
      ),
      appSettingsProvider.overrideWith(
        () => settings == null
            ? _SettingsNotifier()
            : _SettingsNotifier(settings),
      ),
      loggingServiceProvider.overrideWithValue(LoggingService()),
      if (now != null)
        phd2ControllerProvider.overrideWith(
          (ref) => Phd2Controller(ref, backend, now: now),
        ),
    ],
  );
}

/// A container whose stored rows are [rows], for the settle every guiding
/// command reads from them.
Future<ProviderContainer> _storedContainer(
  SkotiqBackend backend, {
  required Map<String, String> rows,
  AppSettingsState? settings,
}) async {
  final db = SkotiqDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  await db.settingsDao.setSettings(rows);
  final container = ProviderContainer(
    overrides: [
      databaseProvider.overrideWithValue(db),
      backendProvider.overrideWith(
        (ref) => _FixedBackendNotifier(ref, backend),
      ),
      appSettingsProvider.overrideWith(
        () => settings == null
            ? _SettingsNotifier()
            : _SettingsNotifier(settings),
      ),
      loggingServiceProvider.overrideWithValue(LoggingService()),
    ],
  );
  await container.read(sequencerDefaultsProvider.notifier).ensureLoaded();
  return container;
}

void _markConnected(ProviderContainer container) {
  container.read(guiderStateProvider.notifier)
    ..setConnecting('phd2_guider', 'PHD2')
    ..setConnected();
}

void main() {
  setUpAll(() {
    registerFallbackValue(const Stream<SkotiqEvent>.empty());
  });

  test(
    'repeated star loss warnings are bounded and do not drop events',
    () async {
      final events = StreamController<SkotiqEvent>.broadcast();
      addTearDown(events.close);
      final backend = _MockBackend();
      when(() => backend.eventStream).thenAnswer((_) => events.stream);
      final container = _container(backend);
      addTearDown(container.dispose);
      _markConnected(container);
      container.read(phd2ControllerProvider);
      for (var i = 0; i < 20; i++) {
        events.add(_guidingEvent('StarLost'));
      }
      await Future<void>.delayed(Duration.zero);
      final warnings = container
          .read(loggingServiceProvider)
          .getRecentLogs()
          .where((entry) => entry.message.contains('Guide star lost'));
      expect(warnings.length, 1);
      expect(container.read(phd2StateProvider), Phd2State.lostLock);
      expect(container.read(starLostEventProvider), isNotNull);
    },
  );

  // A PHD2 settle that ran out of time while it held the star read as
  // "Guide star lost — guiding suspended" on 2026-10-25.
  test('a settle timeout is not a lost star', () async {
    final events = StreamController<SkotiqEvent>.broadcast();
    addTearDown(events.close);
    final backend = _MockBackend();
    when(() => backend.eventStream).thenAnswer((_) => events.stream);
    final container = _container(backend);
    addTearDown(container.dispose);
    _markConnected(container);
    container.read(phd2ControllerProvider);
    container.read(phd2StateProvider.notifier).state = Phd2State.guiding;

    events.add(
      _guidingEvent('SettleTimedOut', {
        'error': 'timed-out waiting for guider to settle',
      }),
    );
    await Future<void>.delayed(Duration.zero);

    final logs = container.read(loggingServiceProvider).getRecentLogs();
    expect(logs.where((e) => e.message.contains('Guide star lost')), isEmpty);
    expect(
      logs.where((e) => e.message.contains('did not settle in time')),
      hasLength(1),
    );
    expect(container.read(starLostEventProvider), isNull);
    expect(container.read(phd2StateProvider), Phd2State.guiding);
    expect(
      container.read(guiderSettleTimeoutProvider)?.error,
      'timed-out waiting for guider to settle',
    );
  });

  // The rig on 2026-11-16 at 03:12:49: the run's Center stopped the guider
  // while it settled, PHD2 ended the settle with "Guiding stopped", and the
  // log said the settle ran out of time and "the guider keeps guiding".
  test(
    'a settle that a stop ended is not a settle that ran out of time',
    () async {
      final events = StreamController<SkotiqEvent>.broadcast();
      addTearDown(events.close);
      final backend = _MockBackend();
      when(() => backend.eventStream).thenAnswer((_) => events.stream);
      final container = _container(backend);
      addTearDown(container.dispose);
      _markConnected(container);
      container.read(phd2ControllerProvider);
      container.read(phd2StateProvider.notifier).state = Phd2State.settling;

      events
        ..add(_guidingEvent('GuidingStopped'))
        ..add(_guidingEvent('SettleTimedOut', {'error': 'Guiding stopped'}));
      await Future<void>.delayed(Duration.zero);

      final logs = container.read(loggingServiceProvider).getRecentLogs();
      expect(logs.where((e) => e.message.contains('keeps guiding')), isEmpty);
      expect(logs.where((e) => e.message.contains('in time')), isEmpty);
      expect(
        logs.where((e) => e.message.contains('guiding was stopped')),
        hasLength(1),
      );
      expect(container.read(guiderSettleTimeoutProvider), isNull);
    },
  );

  test('the reason guiding is stopped follows the guider', () async {
    final events = StreamController<SkotiqEvent>.broadcast();
    addTearDown(events.close);
    final backend = _MockFfiBackend();
    when(() => backend.eventStream).thenAnswer((_) => events.stream);
    final container = _container(backend);
    addTearDown(container.dispose);
    _markConnected(container);
    container.read(phd2ControllerProvider);
    container.listen(guidingStopReasonProvider, (_, _) {});

    events
      ..add(_guidingEvent('StopReason', {'reason': 'autofocus'}))
      ..add(_guidingEvent('GuidingStopped'));
    await Future<void>.delayed(Duration.zero);
    expect(container.read(guidingStopReasonProvider), 'autofocus');
    expect(
      guidingStopReasonText(container.read(guidingStopReasonProvider)),
      'Guiding paused for autofocus',
    );
    expect(container.read(starLostEventProvider), isNull);

    events.add(_guidingEvent('GuidingStarted'));
    await Future<void>.delayed(Duration.zero);
    expect(container.read(guidingStopReasonProvider), isNull);
  });

  test('star loss reminders are bounded until sustained recovery', () async {
    var now = DateTime(2026, 10, 8);
    final events = StreamController<SkotiqEvent>.broadcast();
    addTearDown(events.close);
    final backend = _MockBackend();
    when(() => backend.eventStream).thenAnswer((_) => events.stream);
    final container = _container(backend, now: () => now);
    addTearDown(container.dispose);
    _markConnected(container);
    container.read(guideStatsProvider);
    container.read(phd2ControllerProvider);
    Future<void> emit(String type, [Map<String, dynamic>? data]) async {
      events.add(_guidingEvent(type, data));
      await Future<void>.delayed(Duration.zero);
    }

    int logs(String text) => container
        .read(loggingServiceProvider)
        .getRecentLogs()
        .where((entry) => entry.message.contains(text))
        .length;
    const goodStep = {'RADistanceRaw': 0.3, 'DECDistanceRaw': 0.4};
    await emit('StarLost');
    now = now.add(const Duration(seconds: 59));
    await emit('StarLost');
    expect(logs('Guide star lost'), 1);
    now = now.add(const Duration(seconds: 1));
    await emit('StarLost');
    expect(logs('Guide star lost'), 2);
    await emit('GuideStep', goodStep);
    now = now.add(const Duration(seconds: 9));
    await emit('GuideStep', goodStep);
    expect(logs('Guide star recovered'), 0);
    // A fresh loss resets the stability interval without another warning.
    await emit('StarLost');
    for (var i = 0; i <= 10; i++) {
      await emit('GuideStep', goodStep);
      now = now.add(const Duration(seconds: 1));
    }
    expect(logs('Guide star recovered'), 1);
    expect(container.read(guideStatsProvider).frameCount, 13);
    await emit('StarLost');
    expect(logs('Guide star lost'), 3);
  });

  // qa-surfaces S38: guiding started on a mount that reported "Not
  // tracking", with no word.
  test('starting guiding on a mount that is not tracking warns', () async {
    final events = StreamController<SkotiqEvent>.broadcast();
    addTearDown(events.close);
    final backend = _MockBackend();
    when(() => backend.eventStream).thenAnswer((_) => events.stream);
    when(
      () => backend.guiderStartGuiding(
        settlePixels: any(named: 'settlePixels'),
        settleTime: any(named: 'settleTime'),
        settleTimeout: any(named: 'settleTimeout'),
      ),
    ).thenAnswer((_) async {});
    final container = _container(backend);
    addTearDown(container.dispose);
    _markConnected(container);
    final mount = container.read(mountStateProvider.notifier);
    mount.setConnecting('sim_mount_1', 'Simulated Mount');
    mount.setConnected();
    mount.setParked(false);

    await container.read(phd2ControllerProvider).startGuiding();

    expect(
      container
          .read(uiNotificationProvider)
          .map((n) => n.title)
          .contains('Guiding a mount that is not tracking'),
      isTrue,
    );
  });

  // Phone check 9.4: a guider started on a parked mount was warned about as
  // "not tracking".
  test('starting guiding on a parked mount says it is parked', () async {
    final events = StreamController<SkotiqEvent>.broadcast();
    addTearDown(events.close);
    final backend = _MockBackend();
    when(() => backend.eventStream).thenAnswer((_) => events.stream);
    when(
      () => backend.guiderStartGuiding(
        settlePixels: any(named: 'settlePixels'),
        settleTime: any(named: 'settleTime'),
        settleTimeout: any(named: 'settleTimeout'),
      ),
    ).thenAnswer((_) async {});
    final container = _container(backend);
    addTearDown(container.dispose);
    _markConnected(container);
    final mount = container.read(mountStateProvider.notifier);
    mount.setConnecting('sim_mount_1', 'Simulated Mount');
    mount.setConnected();
    mount.setParked(true);

    await container.read(phd2ControllerProvider).startGuiding();

    final titles = container
        .read(uiNotificationProvider)
        .map((n) => n.title)
        .toList();
    expect(titles, contains('The mount is parked'));
    expect(titles, isNot(contains('Guiding a mount that is not tracking')));
  });

  group('command gate', () {
    test(
      'rapid double Start fires one native call; the second is rejected',
      () async {
        final events = StreamController<SkotiqEvent>.broadcast();
        addTearDown(events.close);
        final backend = _MockBackend();
        when(() => backend.eventStream).thenAnswer((_) => events.stream);
        final startGate = Completer<void>();
        when(
          () => backend.guiderStartGuiding(
            settlePixels: any(named: 'settlePixels'),
            settleTime: any(named: 'settleTime'),
            settleTimeout: any(named: 'settleTimeout'),
          ),
        ).thenAnswer((_) => startGate.future);

        final container = _container(backend);
        addTearDown(container.dispose);
        _markConnected(container);
        final controller = container.read(phd2ControllerProvider);

        final first = controller.startGuiding();
        final second = controller.startGuiding();

        await expectLater(second, throwsA(isA<GuidingCommandBusyException>()));
        startGate.complete();
        await first;

        verify(
          () => backend.guiderStartGuiding(
            settlePixels: any(named: 'settlePixels'),
            settleTime: any(named: 'settleTime'),
            settleTimeout: any(named: 'settleTimeout'),
          ),
        ).called(1);
      },
    );

    test(
      'rapid double Stop fires one native call; the second is rejected',
      () async {
        final events = StreamController<SkotiqEvent>.broadcast();
        addTearDown(events.close);
        final backend = _MockBackend();
        when(() => backend.eventStream).thenAnswer((_) => events.stream);
        final stopGate = Completer<void>();
        when(
          () => backend.guiderStopGuiding(),
        ).thenAnswer((_) => stopGate.future);

        final container = _container(backend);
        addTearDown(container.dispose);
        _markConnected(container);
        final controller = container.read(phd2ControllerProvider);

        final first = controller.stopGuiding();
        final second = controller.stopGuiding();

        await expectLater(second, throwsA(isA<GuidingCommandBusyException>()));
        stopGate.complete();
        await first;

        verify(() => backend.guiderStopGuiding()).called(1);
      },
    );

    test('Stop interrupts Start and fences it with a final Stop', () async {
      final events = StreamController<SkotiqEvent>.broadcast();
      addTearDown(events.close);
      final backend = _MockBackend();
      when(() => backend.eventStream).thenAnswer((_) => events.stream);
      final startGate = Completer<void>();
      when(
        () => backend.guiderStartGuiding(
          settlePixels: any(named: 'settlePixels'),
          settleTime: any(named: 'settleTime'),
          settleTimeout: any(named: 'settleTimeout'),
        ),
      ).thenAnswer((_) => startGate.future);
      when(() => backend.guiderStopGuiding()).thenAnswer((_) async {});

      final container = _container(backend);
      addTearDown(container.dispose);
      _markConnected(container);
      final controller = container.read(phd2ControllerProvider);

      final start = controller.startGuiding();
      final stop = controller.stopGuiding();
      await Future<void>.delayed(Duration.zero);
      // The first Stop is issued immediately to interrupt settling.
      verify(() => backend.guiderStopGuiding()).called(1);

      // Once Start drains, a second Stop becomes the terminal command.
      startGate.complete();
      await start;
      await stop;
      verify(() => backend.guiderStopGuiding()).called(1);
    });

    test('Stop works from the paused state', () async {
      final events = StreamController<SkotiqEvent>.broadcast();
      addTearDown(events.close);
      final backend = _MockBackend();
      when(() => backend.eventStream).thenAnswer((_) => events.stream);
      when(() => backend.guiderStopGuiding()).thenAnswer((_) async {});

      final container = _container(backend);
      addTearDown(container.dispose);
      _markConnected(container);
      container.read(phd2StateProvider.notifier).state = Phd2State.paused;
      final controller = container.read(phd2ControllerProvider);

      await controller.stopGuiding();
      verify(() => backend.guiderStopGuiding()).called(1);
    });

    test(
      'async command failure is caught and does not clear live state',
      () async {
        final events = StreamController<SkotiqEvent>.broadcast();
        addTearDown(events.close);
        final backend = _MockBackend();
        when(() => backend.eventStream).thenAnswer((_) => events.stream);
        when(
          () => backend.guiderStartGuiding(
            settlePixels: any(named: 'settlePixels'),
            settleTime: any(named: 'settleTime'),
            settleTimeout: any(named: 'settleTimeout'),
          ),
        ).thenThrow(StateError('driver rejected start'));

        final container = _container(backend);
        addTearDown(container.dispose);
        _markConnected(container);
        container.read(phd2StateProvider.notifier).state = Phd2State.guiding;
        final controller = container.read(phd2ControllerProvider);

        await expectLater(
          controller.startGuiding(),
          throwsA(isA<StateError>()),
        );
        // The controller must not optimistically flip to an idle state on failure.
        expect(container.read(phd2StateProvider), Phd2State.guiding);
      },
    );
  });

  group('settle semantics', () {
    test(
      'start and dither send the settle a run uses, whoever calls them',
      () async {
        final events = StreamController<SkotiqEvent>.broadcast();
        addTearDown(events.close);
        final backend = _MockBackend();
        when(() => backend.eventStream).thenAnswer((_) => events.stream);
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

        // The Guiding page's old rows hold other values: a command that
        // read them would show here.
        final container = await _storedContainer(
          backend,
          rows: const {
            'sequencer_dither_pixels': '3.0',
            'sequencer_dither_ra_only': 'true',
            'sequencer_dither_settle_pixels': '0.8',
            'sequencer_dither_settle_time': '20.0',
            'sequencer_dither_settle_timeout': '90.0',
          },
          settings: const AppSettingsState(
            settleThreshold: 2.5,
            settleTime: 11,
            settleTimeout: 61,
            ditherScale: 'Large',
            ditherRaOnly: false,
          ),
        );
        addTearDown(container.dispose);
        _markConnected(container);
        await container.read(appSettingsProvider.future);
        final controller = container.read(phd2ControllerProvider);

        await controller.startGuiding();
        verify(
          () => backend.guiderStartGuiding(
            settlePixels: 0.8,
            settleTime: 20,
            settleTimeout: 90,
          ),
        ).called(1);

        container.read(guiderStateProvider.notifier).setGuiding(true);
        await controller.dither();
        verify(
          () => backend.guiderDither(
            amount: 3,
            raOnly: true,
            settlePixels: 0.8,
            settleTime: 20,
            settleTimeout: 90,
          ),
        ).called(1);
      },
    );

    test(
      'a stored settle out of range is held to a Dither step\'s bounds',
      () async {
        final events = StreamController<SkotiqEvent>.broadcast();
        addTearDown(events.close);
        final backend = _MockBackend();
        when(() => backend.eventStream).thenAnswer((_) => events.stream);
        when(
          () => backend.guiderStartGuiding(
            settlePixels: any(named: 'settlePixels'),
            settleTime: any(named: 'settleTime'),
            settleTimeout: any(named: 'settleTimeout'),
          ),
        ).thenAnswer((_) async {});
        final container = await _storedContainer(
          backend,
          rows: const {
            'sequencer_dither_settle_pixels': '-1.0',
            'sequencer_dither_settle_time': '-1.0',
            'sequencer_dither_settle_timeout': '9000.0',
          },
        );
        addTearDown(container.dispose);
        _markConnected(container);
        await container.read(phd2ControllerProvider).startGuiding();
        verify(
          () => backend.guiderStartGuiding(
            settlePixels: NodeFieldLimits.settlePixels.min,
            settleTime: NodeFieldLimits.settleSecs.min,
            settleTimeout: NodeFieldLimits.settleTimeoutSecs.max,
          ),
        ).called(1);
      },
    );

    test('start normalizes an impossible settleTimeout < settleTime', () async {
      final events = StreamController<SkotiqEvent>.broadcast();
      addTearDown(events.close);
      final backend = _MockBackend();
      when(() => backend.eventStream).thenAnswer((_) => events.stream);
      double? sentTimeout;
      double? sentTime;
      when(
        () => backend.guiderStartGuiding(
          settlePixels: any(named: 'settlePixels'),
          settleTime: any(named: 'settleTime'),
          settleTimeout: any(named: 'settleTimeout'),
        ),
      ).thenAnswer((invocation) async {
        sentTime = invocation.namedArguments[#settleTime] as double;
        sentTimeout = invocation.namedArguments[#settleTimeout] as double;
      });

      // settleTime (45) > settleTimeout (30): the settle could never complete.
      final container = await _storedContainer(
        backend,
        rows: const {
          'sequencer_dither_settle_time': '45.0',
          'sequencer_dither_settle_timeout': '30.0',
        },
      );
      addTearDown(container.dispose);
      _markConnected(container);
      final controller = container.read(phd2ControllerProvider);
      await container.read(appSettingsProvider.future);

      await controller.startGuiding();

      // Timeout is lifted to at least the required stable duration.
      expect(sentTime, 45);
      expect(sentTimeout, greaterThanOrEqualTo(sentTime!));
    });
  });

  group('guider capabilities', () {
    test('pause and resume reach the built-in guider too', () async {
      final events = StreamController<SkotiqEvent>.broadcast();
      addTearDown(events.close);
      final backend = _MockBackend();
      when(() => backend.eventStream).thenAnswer((_) => events.stream);
      when(() => backend.guiderSetPaused(any())).thenAnswer((_) async {});

      final container = _container(backend);
      addTearDown(container.dispose);
      container.read(guiderStateProvider.notifier)
        ..setConnecting(builtinGuiderDeviceId, 'Built-in Guider')
        ..setConnected();
      final controller = container.read(phd2ControllerProvider);

      await controller.pauseGuiding();
      await controller.resumeGuiding();

      verifyInOrder([
        () => backend.guiderSetPaused(true),
        () => backend.guiderSetPaused(false),
      ]);
    });
  });

  group('state classification', () {
    test(
      'an unrecognized PHD2 AppState maps to unknown, not stopped',
      () async {
        final events = StreamController<SkotiqEvent>.broadcast();
        addTearDown(events.close);
        final backend = _MockBackend();
        when(() => backend.eventStream).thenAnswer((_) => events.stream);

        final container = _container(backend);
        addTearDown(container.dispose);
        // Create the controller so it subscribes to the event stream.
        container.read(phd2ControllerProvider);

        events.add(_guidingEvent('AppState', {'State': 'SomeFutureState'}));
        await Future<void>.delayed(Duration.zero);

        expect(container.read(phd2StateProvider), Phd2State.unknown);
      },
    );
  });

  group('disconnect authority', () {
    test(
      'backend cleanup Disconnected event cannot recursively clean up again',
      () {
        fakeAsync((async) {
          final events = StreamController<SkotiqEvent>.broadcast();
          final backend = _MockBackend();
          when(() => backend.eventStream).thenAnswer((_) => events.stream);
          when(() => backend.phd2Disconnect()).thenAnswer((_) async {
            events.add(_guidingEvent('Disconnected'));
          });

          final container = _container(backend);
          _markConnected(container);
          // With auto-reconnect off, a link loss tells the backend to stop
          // reconnecting.
          container.read(guiderStateProvider.notifier).setAutoReconnect(false);
          container.read(phd2ControllerProvider);
          async.flushMicrotasks();

          events.add(_guidingEvent('Disconnected'));
          async.flushMicrotasks();

          verify(() => backend.phd2Disconnect()).called(1);
          expect(
            container.read(guiderStateProvider).connectionState,
            DeviceConnectionState.disconnected,
          );

          // Further duplicate terminal events belong to the same link-loss
          // episode and must remain inert.
          events.add(_guidingEvent('Disconnected'));
          async.flushMicrotasks();
          verifyNever(() => backend.phd2Disconnect());

          events.close();
          container.dispose();
        });
      },
    );

    test('explicit Disconnect cancels relaunch and never auto-reconnects', () {
      fakeAsync((async) {
        final events = StreamController<SkotiqEvent>.broadcast();
        final backend = _MockBackend();
        when(() => backend.eventStream).thenAnswer((_) => events.stream);
        when(() => backend.phd2Disconnect()).thenAnswer((_) async {});
        when(() => backend.guiderStopGuiding()).thenAnswer((_) async {});
        when(
          () => backend.phd2Connect(
            host: any(named: 'host'),
            port: any(named: 'port'),
          ),
        ).thenAnswer((_) async {});
        when(
          () => backend.guiderGetStatus(),
        ).thenAnswer((_) async => _connectedStatus);

        final container = _container(backend);
        _markConnected(container);
        container.read(guiderStateProvider.notifier).setAutoReconnect(true);
        final controller = container.read(phd2ControllerProvider);
        async.flushMicrotasks();

        // User taps Disconnect, then the bridge publishes the Disconnected
        // event the teardown produced.
        controller.disconnect();
        async.flushMicrotasks();
        events.add(_guidingEvent('Disconnected'));
        async.flushMicrotasks();

        // Wait out the entire relaunch backoff ladder.
        async.elapse(const Duration(seconds: 60));
        async.flushMicrotasks();

        verifyNever(
          () => backend.phd2Connect(
            host: any(named: 'host'),
            port: any(named: 'port'),
          ),
        );

        events.close();
        container.dispose();
      });
    });

    group('Disconnect stops only a guider that is capturing', () {
      const words = <String, bool>{
        'Connected': false,
        'Stopped': false,
        'Selected': false,
        'Looping': true,
        'Calibrating': true,
        'Guiding': true,
        'Settling': true,
        'Paused': true,
        'LostLock': true,
        'SomethingNew': true,
      };
      for (final MapEntry(key: word, value: stops) in words.entries) {
        test('$word: ${stops ? 'stop' : 'no stop'}', () {
          fakeAsync((async) {
            final events = StreamController<SkotiqEvent>.broadcast();
            final backend = _MockBackend();
            when(() => backend.eventStream).thenAnswer((_) => events.stream);
            when(() => backend.phd2Disconnect()).thenAnswer((_) async {});
            when(() => backend.guiderStopGuiding()).thenAnswer((_) async {});
            when(() => backend.guiderGetStatus()).thenAnswer(
              (_) async => Phd2Status(
                deviceId: kPhd2CanonicalId,
                state: word,
                connected: true,
                rmsRa: 0,
                rmsDec: 0,
                rmsTotal: 0,
                snr: 0,
                starMass: 0,
                avgDistance: 0,
              ),
            );

            final container = _container(backend);
            _markConnected(container);
            final controller = container.read(phd2ControllerProvider);
            async.flushMicrotasks();

            controller.disconnect();
            async.flushMicrotasks();

            if (stops) {
              verify(() => backend.guiderStopGuiding()).called(1);
            } else {
              verifyNever(() => backend.guiderStopGuiding());
            }

            events.close();
            container.dispose();
          });
        });
      }
    });

    // PHD2 restarted (or crashed) on the rig and nothing reconnected it. The
    // native layer now reconnects to PHD2 on its own, for as long as it
    // takes; this controller must leave that alone (a disconnect or connect
    // of its own ends it) and only puts PHD2 back in the guider slot when
    // the native layer reports it connected again.
    test('a non-user link loss leaves the reconnect to the native layer', () {
      fakeAsync((async) {
        final events = StreamController<SkotiqEvent>.broadcast();
        final backend = _MockBackend();
        when(() => backend.eventStream).thenAnswer((_) => events.stream);
        when(() => backend.phd2Disconnect()).thenAnswer((_) async {});
        when(
          () => backend.phd2Connect(
            host: any(named: 'host'),
            port: any(named: 'port'),
          ),
        ).thenAnswer((_) async {});
        when(
          () => backend.guiderGetStatus(),
        ).thenAnswer((_) async => _connectedStatus);

        final container = _container(backend);
        _markConnected(container);
        container.read(guiderStateProvider.notifier).setAutoReconnect(true);
        container.read(phd2ControllerProvider);
        container.read(appSettingsProvider);
        async.flushMicrotasks();

        // PHD2 dies externally (no user Disconnect), and is away for long
        // past the relaunch backoff.
        events.add(_guidingEvent('Disconnected'));
        async.flushMicrotasks();
        async.elapse(const Duration(minutes: 5));
        async.flushMicrotasks();

        verifyNever(() => backend.phd2Disconnect());
        verifyNever(
          () => backend.phd2Connect(
            host: any(named: 'host'),
            port: any(named: 'port'),
          ),
        );
        expect(
          container.read(guiderStateProvider).connectionState,
          DeviceConnectionState.disconnected,
        );

        // The native layer reached PHD2 again.
        events.add(_guidingEvent('Connected'));
        async.flushMicrotasks();
        final state = container.read(guiderStateProvider);
        expect(state.connectionState, DeviceConnectionState.connected);
        expect(state.deviceId, kPhd2CanonicalId);

        events.close();
        container.dispose();
      });
    });
  });

  test('losing the built-in guider never disconnects or relaunches PHD2', () {
    fakeAsync((async) {
      final events = StreamController<SkotiqEvent>.broadcast();
      final backend = _MockBackend();
      when(() => backend.eventStream).thenAnswer((_) => events.stream);
      when(() => backend.phd2Disconnect()).thenAnswer((_) async {});
      when(
        () => backend.phd2Connect(
          host: any(named: 'host'),
          port: any(named: 'port'),
        ),
      ).thenAnswer((_) async {});

      final container = _container(backend);
      container.read(guiderStateProvider.notifier)
        ..setConnecting(builtinGuiderDeviceId, 'Built-in Multi-Star Guider')
        ..setConnected()
        ..setAutoReconnect(true);
      container.read(phd2ControllerProvider);
      container.read(appSettingsProvider);
      async.flushMicrotasks();

      // The built-in guider's task ended; the device service clears the
      // guider state before this controller sees the event.
      container.read(guiderStateProvider.notifier).setDisconnected();
      events.add(_guidingEvent('Disconnected'));
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 60));
      async.flushMicrotasks();

      verifyNever(() => backend.phd2Disconnect());
      verifyNever(
        () => backend.phd2Connect(
          host: any(named: 'host'),
          port: any(named: 'port'),
        ),
      );

      events.close();
      container.dispose();
    });
  });

  group('connect serialization', () {
    test('a duplicate concurrent connect joins the same outcome', () async {
      final events = StreamController<SkotiqEvent>.broadcast();
      addTearDown(events.close);
      final backend = _MockBackend();
      when(() => backend.eventStream).thenAnswer((_) => events.stream);
      final connectGate = Completer<void>();
      when(
        () => backend.phd2Connect(
          host: any(named: 'host'),
          port: any(named: 'port'),
        ),
      ).thenAnswer((_) => connectGate.future);
      when(
        () => backend.guiderGetStatus(),
      ).thenAnswer((_) async => _connectedStatus);

      final container = _container(backend);
      addTearDown(container.dispose);
      final controller = container.read(phd2ControllerProvider);

      final first = controller.connect('imaging.local', 4400);
      final second = controller.connect('imaging.local', 4400);
      expect(identical(first, second), isTrue);

      connectGate.complete();
      await first;
      await second;

      verify(
        () => backend.phd2Connect(
          host: any(named: 'host'),
          port: any(named: 'port'),
        ),
      ).called(1);
    });
  });

  group('configured endpoint', () {
    test('local FFI connect honors the requested host/port', () async {
      final events = StreamController<SkotiqEvent>.broadcast();
      addTearDown(events.close);
      final backend = _MockFfiBackend();
      when(() => backend.eventStream).thenAnswer((_) => events.stream);
      when(
        () => backend.phd2Connect(
          host: any(named: 'host'),
          port: any(named: 'port'),
        ),
      ).thenAnswer((_) async {});
      when(
        () => backend.guiderGetStatus(),
      ).thenAnswer((_) async => _connectedStatus);

      final container = _container(backend);
      addTearDown(container.dispose);
      final controller = container.read(phd2ControllerProvider);

      await controller.connect('192.168.5.5', 4444);

      verify(
        () => backend.phd2Connect(host: '192.168.5.5', port: 4444),
      ).called(1);
      expect(
        container.read(guiderStateProvider).connectionState,
        DeviceConnectionState.connected,
      );
    });
  });
}
