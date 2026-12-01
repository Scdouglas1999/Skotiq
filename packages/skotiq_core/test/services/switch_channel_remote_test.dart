import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/src/providers/device_control_ports.dart';
import 'package:skotiq_core/src/backend/skotiq_backend.dart';
import 'package:skotiq_core/src/providers/backend_provider.dart';
import 'package:skotiq_core/src/providers/equipment_provider.dart';
import 'package:skotiq_core/src/services/switch_channel_service.dart';
import 'package:skotiq_remote_protocol/wire_models.dart';
import '../harness/linked_host.dart';

class _MockNetworkBackend extends MockLinkedBackend {}

class _FixedBackendNotifier extends BackendNotifier {
  _FixedBackendNotifier(super.ref, SkotiqBackend backend) : super() {
    state = backend;
  }
}

ProviderContainer _container(_MockNetworkBackend backend) => ProviderContainer(
  overrides: [
    backendProvider.overrideWith((ref) => _FixedBackendNotifier(ref, backend)),
  ],
);

Provider<SwitchChannelService> _serviceProvider(_MockNetworkBackend backend) =>
    Provider<SwitchChannelService>(
      (ref) => SwitchChannelService(
        ports: deviceControlPortsOf(ref),
        backend: backend,
        hostDevices: backend.host.devices,
      ),
    );

SwitchDeviceStatus _oneChannel(
  String deviceId,
  String name, {
  required bool on,
}) => SwitchDeviceStatus(
  deviceId: deviceId,
  deviceName: 'Power Box',
  switchCount: 1,
  switches: [
    SwitchChannelReading(
      id: 0,
      name: name,
      description: '',
      isBoolean: true,
      reading: on ? 1 : 0,
      canWrite: true,
    ),
  ],
);

void main() {
  test(
    'remote refresh preserves capabilities and numeric write stays remote',
    () async {
      final backend = _MockNetworkBackend();
      when(
        () => backend.host.devices.getSwitchStatus(deviceId: 'remote:switch:1'),
      ).thenAnswer(
        (_) async => const SwitchDeviceStatus(
          deviceId: 'remote:switch:1',
          deviceName: 'Power Box',
          switchCount: 2,
          switches: [
            SwitchChannelReading(
              id: 0,
              name: 'Mount Power',
              description: '12V relay',
              isBoolean: true,
              reading: 1,
              canWrite: false,
            ),
            SwitchChannelReading(
              id: 1,
              name: 'Dew Heater',
              description: 'PWM output',
              isBoolean: false,
              reading: 35,
              minValue: 0,
              maxValue: 100,
              step: 5,
              canWrite: true,
            ),
          ],
        ),
      );
      when(
        () => backend.host.devices.setSwitch(
          deviceId: 'remote:switch:1',
          switchId: 1,
          value: 60.0,
        ),
      ).thenAnswer((_) async {});

      final serviceProvider = _serviceProvider(backend);
      final container = _container(backend);
      addTearDown(container.dispose);
      final notifier = container.read(switchStateProvider.notifier);
      notifier.setConnecting('remote:switch:1', 'Power Box');
      notifier.setConnected();

      final service = container.read(serviceProvider);
      await service.refreshChannels();

      var state = container.read(switchStateProvider);
      expect(state.channelNames, ['Mount Power', 'Dew Heater']);
      expect(state.channelDescriptions, ['12V relay', 'PWM output']);
      expect(state.channelIsBoolean, [true, false]);
      expect(state.channelValues, [1.0, 35.0]);
      expect(state.channelMinValues, [0.0, 0.0]);
      expect(state.channelMaxValues, [1.0, 100.0]);
      expect(state.channelSteps, [1.0, 5.0]);
      expect(state.channelCanWrite, [false, true]);

      await service.setChannelValue(1, 60);

      verify(
        () => backend.host.devices.setSwitch(
          deviceId: 'remote:switch:1',
          switchId: 1,
          value: 60.0,
        ),
      ).called(1);
      state = container.read(switchStateProvider);
      expect(state.channelValues, [1.0, 60.0]);
      expect(state.channelStates, [true, true]);
    },
  );

  test('a late refresh cannot overwrite a newer connected switch', () async {
    final backend = _MockNetworkBackend();
    final oldResponse = Completer<SwitchDeviceStatus>();
    when(
      () => backend.host.devices.getSwitchStatus(deviceId: 'remote:switch:old'),
    ).thenAnswer((_) => oldResponse.future);
    when(
      () => backend.host.devices.getSwitchStatus(deviceId: 'remote:switch:new'),
    ).thenAnswer(
      (_) async =>
          _oneChannel('remote:switch:new', 'New host channel', on: true),
    );

    final container = _container(backend);
    addTearDown(container.dispose);
    final service = container.read(_serviceProvider(backend));
    final notifier = container.read(switchStateProvider.notifier);
    notifier.setConnecting('remote:switch:old', 'Old');
    notifier.setConnected();

    final staleRefresh = service.refreshChannels();
    await pumpEventQueue();
    notifier.setConnecting('remote:switch:new', 'New');
    notifier.setConnected();
    await service.refreshChannels();

    oldResponse.complete(
      _oneChannel('remote:switch:old', 'Stale host channel', on: false),
    );
    await staleRefresh;

    final state = container.read(switchStateProvider);
    expect(state.deviceId, 'remote:switch:new');
    expect(state.channelNames, ['New host channel']);
    expect(state.channelStates, [true]);
  });

  test(
    'a completed write cannot mutate a replacement switch snapshot',
    () async {
      final backend = _MockNetworkBackend();
      final write = Completer<void>();
      when(
        () => backend.host.devices.setSwitch(
          deviceId: 'remote:switch:old',
          switchId: 0,
          value: true,
        ),
      ).thenAnswer((_) => write.future);

      final container = _container(backend);
      addTearDown(container.dispose);
      final service = container.read(_serviceProvider(backend));
      final notifier = container.read(switchStateProvider.notifier);
      notifier.setConnecting('remote:switch:old', 'Old');
      notifier.setConnected();
      notifier.setChannels(count: 1, names: ['Old'], states: [false]);

      final pending = service.setChannel(0, true);
      await pumpEventQueue();
      notifier.setConnecting('remote:switch:new', 'New');
      notifier.setConnected();
      notifier.setChannels(count: 1, names: ['New'], states: [false]);
      write.complete();
      await pending;

      final state = container.read(switchStateProvider);
      expect(state.deviceId, 'remote:switch:new');
      expect(state.channelNames, ['New']);
      expect(state.channelStates, [false]);
    },
  );

  test(
    'authoritative refresh failures remain observable to the caller',
    () async {
      final backend = _MockNetworkBackend();
      when(
        () => backend.host.devices.getSwitchStatus(deviceId: 'remote:switch:1'),
      ).thenThrow(StateError('host offline'));
      final container = _container(backend);
      addTearDown(container.dispose);
      final notifier = container.read(switchStateProvider.notifier);
      notifier.setConnecting('remote:switch:1', 'Power Box');
      notifier.setConnected();

      await expectLater(
        container.read(_serviceProvider(backend)).refreshChannels(),
        throwsStateError,
      );
    },
  );

  test('a channel the host could not read keeps its last reading', () async {
    final backend = _MockNetworkBackend();
    final container = _container(backend);
    addTearDown(container.dispose);
    final service = container.read(_serviceProvider(backend));
    final notifier = container.read(switchStateProvider.notifier);
    notifier.setConnecting('remote:switch:1', 'Power Box');
    notifier.setConnected();

    SwitchDeviceStatus status({required double? heater}) => SwitchDeviceStatus(
      deviceId: 'remote:switch:1',
      deviceName: 'Power Box',
      switchCount: 2,
      switches: [
        const SwitchChannelReading(
          id: 0,
          name: 'Flat panel',
          description: '',
          isBoolean: true,
          reading: null,
          canWrite: true,
        ),
        SwitchChannelReading(
          id: 1,
          name: 'Dew Heater',
          description: '',
          isBoolean: false,
          reading: heater,
          minValue: 0,
          maxValue: 100,
          step: 5,
          canWrite: true,
        ),
      ],
    );

    when(
      () => backend.host.devices.getSwitchStatus(deviceId: 'remote:switch:1'),
    ).thenAnswer((_) async => status(heater: 80));
    notifier.setChannels(
      count: 2,
      names: ['Flat panel', 'Dew Heater'],
      states: [true, false],
      values: [1, 0],
    );
    await service.refreshChannels();
    var state = container.read(switchStateProvider);
    expect(state.channelValues, [1.0, 80.0]);
    expect(state.channelStates, [true, true]);

    when(
      () => backend.host.devices.getSwitchStatus(deviceId: 'remote:switch:1'),
    ).thenAnswer((_) async => status(heater: null));
    await service.refreshChannels();
    state = container.read(switchStateProvider);
    expect(state.channelValues, [1.0, 80.0]);
    expect(state.channelStates, [true, true]);
  });
}
