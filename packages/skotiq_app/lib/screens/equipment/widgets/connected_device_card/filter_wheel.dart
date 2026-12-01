part of '../connected_device_card.dart';

extension _FilterWheelCard on _ConnectedDeviceCardState {
  List<_DeviceMetric> _filterWheelMetrics() {
    final state = ref.watch(filterWheelStateProvider);
    final slots = state.filterNames.length;
    return [
      _DeviceMetric(
        value: state.currentFilterName,
        label: 'Filter',
      ),
      _DeviceMetric(
        value: state.currentPosition != null
            ? '${state.currentPosition! + 1}'
            : null,
        unit: slots > 0 ? '/$slots' : null,
        label: 'Slot',
      ),
    ];
  }

  List<Widget> _filterWheelActions(SkotiqColors colors) {
    final state = ref.watch(filterWheelStateProvider);
    final autofocusRunning = ref.watch(
      sessionStateProvider.select((session) => session.isAutofocusing),
    );
    final runRefusal = ref
        .watch(manualCommandRefusalProvider(RigActivity.filterChange))
        ?.message;
    final dropdown = _FilterDropdown(
      filterNames: state.filterNames,
      currentPosition: state.currentPosition,
      onFilterSelected: _handleFilterChange,
      enabled: state.connectionState == DeviceConnectionState.connected &&
          !state.isMoving &&
          !autofocusRunning &&
          !_deviceCommandInFlight &&
          runRefusal == null,
      colors: colors,
    );
    return [
      runRefusal == null
          ? dropdown
          : SkotiqTooltip(message: runRefusal, child: dropdown),
    ];
  }

  List<(String, String)> _filterWheelTelemetry(SkotiqColors colors) {
    final state = ref.watch(filterWheelStateProvider);
    return [
      ('Device id', state.deviceId ?? 'Unknown'),
      ('Filters', state.filterNames.join(', ')),
    ];
  }

  Future<void> _handleFilterChange(int position) async {
    final command = _beginDeviceCommand();
    if (command == null) return;
    final deviceService = ref.read(deviceServiceProvider);
    final deviceId = ref.read(filterWheelStateProvider).deviceId;
    try {
      await deviceService.setFilterWheelPosition(position);
    } catch (e) {
      if (mounted && _isCurrentDevice(command, deviceId)) {
        context.showErrorSnackBar(
            'Failed to change filter: ${userFacingError(e)}');
      }
    } finally {
      _finishCommand(command);
    }
  }
}
