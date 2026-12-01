part of '../connected_device_card.dart';

extension _SafetyMonitorCard on _ConnectedDeviceCardState {
  List<_DeviceMetric> _safetyMonitorMetrics() {
    final state = ref.watch(safetyMonitorStateProvider);
    final colors = SkotiqColors.of(context);
    // The age must be driven by a CLOCK, not by the provider that sets
    // `lastChecked`. Computing it at build time only worked out to "0s ago"
    // forever: the widget rebuilt exactly when lastChecked was set to
    // DateTime.now(), so sampling the label every 3 s over 42 s produced
    // fourteen consecutive "0s ago" against a 5 s poll.
    final now = _tickNow();
    final lastChecked = state.lastChecked;
    final age = lastChecked == null ? null : now.difference(lastChecked);
    final isStale = age != null && age > _safetyStatusStaleAfter;
    return [
      // A stale reading is NOT a safe reading: once the read is older
      // than the staleness budget the card reports Stale, never Safe.
      _DeviceMetric(
        value: lastChecked == null
            ? null
            : isStale
                ? 'Stale'
                : state.isSafe
                    ? 'Safe'
                    : 'Unsafe',
        label: 'State',
        valueColor: lastChecked == null || isStale
            ? colors.warning
            : state.isSafe
                ? colors.success
                : colors.error,
      ),
      _DeviceMetric(
        value: age != null ? RelativeTime.age(age) : null,
        unit: age != null ? 'ago' : null,
        label: 'Last checked',
        valueColor: isStale ? colors.warning : null,
      ),
    ];
  }

  List<Widget> _safetyMonitorActions(SkotiqColors colors) {
    final state = ref.watch(safetyMonitorStateProvider);
    final safetyStatus = ref.watch(equipmentSafetySnoozeStatusProvider);
    return [
      if (!state.isSafe)
        _ActionButton(
          label: safetyStatus == WeatherSafetyStatus.snoozed
              ? 'Cancel Snooze'
              : 'Snooze 15m',
          onTap: state.connectionState != DeviceConnectionState.connected
              ? null
              : safetyStatus == WeatherSafetyStatus.snoozed
                  ? _handleSafetyCancelSnooze
                  : _handleSafetySnooze,
          colors: colors,
        ),
    ];
  }

  List<(String, String)> _safetyMonitorTelemetry(SkotiqColors colors) {
    final state = ref.watch(safetyMonitorStateProvider);
    final lastChecked = state.lastChecked;
    final age = lastChecked == null ? null : _tickNow().difference(lastChecked);
    final isStale = age != null && age > _safetyStatusStaleAfter;
    return [
      ('Device id', state.deviceId ?? 'Unknown'),
      (
        'Is Safe',
        lastChecked == null
            ? 'Unknown: not read yet'
            : isStale
                ? 'Unknown: reading is stale'
                : state.isSafe
                    ? 'Yes'
                    : 'No'
      ),
      if (age != null) ('Last Checked', '${RelativeTime.age(age)} ago'),
    ];
  }

  /// Route the equipment-card safety override through the same state machine
  /// as Weather and the run dashboard. That gives local and remote sessions
  /// identical duration, cancellation and failure behavior.
  void _handleSafetySnooze() {
    ref.read(equipmentSafetySnoozeActionProvider)(
      const Duration(minutes: 15),
    );
  }

  void _handleSafetyCancelSnooze() {
    ref.read(equipmentSafetyCancelSnoozeActionProvider)();
  }
}
