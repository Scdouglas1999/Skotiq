import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:skotiq_core/providers.dart'
    show linkedHostNotificationsProvider;
import 'package:skotiq_core/utils.dart' show Log;
import 'package:skotiq_remote_protocol/wire_models.dart'
    show DevicePushPreferences;

import 'mobile_pairing_service.dart';

/// How this phone's alert row on the linked host is read and replaced.
typedef DeviceAlertRowLink = ({
  Future<DevicePushPreferences> Function() read,
  Future<DevicePushPreferences> Function(DevicePushPreferences row) write,
});

/// This phone's row on the linked host, keyed by its paired device id; null
/// while no host is linked.
final deviceAlertRowLinkProvider = Provider<DeviceAlertRowLink?>((ref) {
  final host = ref.watch(linkedHostNotificationsProvider);
  if (host == null) return null;
  return (
    read: () async =>
        host.getDevicePushPreferences(await MobilePairingService.deviceId()),
    write: (row) async => host.updateDevicePushPreferences(
      await MobilePairingService.deviceId(),
      row,
    ),
  );
});

/// This phone's alert row as the host holds it, read on each link: null while
/// no host is linked, loading while it is read, an error when the host could
/// not be reached.
final deviceAlertRowProvider =
    StateNotifierProvider<DeviceAlertRow, AsyncValue<DevicePushPreferences>?>((
      ref,
    ) {
      final row = DeviceAlertRow(ref.watch(deviceAlertRowLinkProvider));
      unawaited(row.reload());
      return row;
    });

class DeviceAlertRow extends StateNotifier<AsyncValue<DevicePushPreferences>?> {
  DeviceAlertRow(this._link)
    : super(_link == null ? null : const AsyncLoading());

  final DeviceAlertRowLink? _link;

  /// Reads the host's row, moving this phone's old switches onto it first
  /// ([DeviceAlertSwitches.load]).
  Future<void> reload() async {
    final link = _link;
    if (link == null) return;
    state = const AsyncLoading();
    try {
      final row = await DeviceAlertSwitches(
        prefs: await SharedPreferences.getInstance(),
        read: link.read,
        write: link.write,
      ).load();
      if (mounted) state = AsyncData(row);
    } catch (e, stackTrace) {
      Log.warning(
        "Could not read this phone's alert switches from the host: $e",
        source: 'DeviceAlertRow',
      );
      if (mounted) state = AsyncError(e, stackTrace);
    }
  }

  /// Replaces the host's row with [row] and holds what the host answers it
  /// saved. A write the host refuses changes nothing here and is rethrown.
  Future<void> save(DevicePushPreferences row) async {
    final link = _link;
    if (link == null) throw StateError('This phone is not linked to a host.');
    final saved = await link.write(row);
    if (mounted) state = AsyncData(saved);
  }
}

/// This phone's alert switches on its host: the per-device row the host keeps
/// for the paired device id. The host's cellular pushes and this phone's own
/// alerts both obey it, so one row mutes an alert however it arrives.
class DeviceAlertSwitches {
  DeviceAlertSwitches({
    required SharedPreferences prefs,
    required this.read,
    required this.write,
  }) : _prefs = prefs;

  final SharedPreferences _prefs;

  /// The host's row for this device (every alert on when it has none).
  final Future<DevicePushPreferences> Function() read;

  /// Replaces the host's row for this device.
  final Future<DevicePushPreferences> Function(DevicePushPreferences) write;

  /// The phone's category switches from before the host kept them, and the
  /// host mute each one became. A category with no host mute is dropped.
  static const Map<String, String?> legacyKeys = {
    'mobile.notify.sequence': 'muteSequenceFailed',
    'mobile.notify.safety': 'muteWeatherUnsafe',
    'mobile.notify.guiding': 'muteGuidingLost',
    'mobile.notify.autofocusFailed': 'muteAutofocusFailed',
    'mobile.notify.equipmentDisconnected': 'muteEquipmentDisconnected',
    'mobile.notify.exposureFailed': null,
    'mobile.notify.meridianFlip': null,
    'mobile.notify.diskLow': null,
    'mobile.notify.targetCompleted': null,
  };

  /// Reads the host's row, first moving onto it any category this phone had
  /// switched off on its own. A mute on either side stays a mute. The phone's
  /// switches are removed once the host holds them; a host that cannot be
  /// reached leaves them for the next link.
  Future<DevicePushPreferences> load() async {
    final turnedOff = <String>{
      for (final MapEntry(:key, :value) in legacyKeys.entries)
        if (value != null && _prefs.getBool(key) == false) value,
    };
    final stored = legacyKeys.keys.where(_prefs.containsKey).toList();
    var current = await read();
    if (turnedOff.isNotEmpty) {
      bool muted(String mute, bool now) => now || turnedOff.contains(mute);
      current = await write(
        DevicePushPreferences(
          enabled: current.enabled,
          muteSequenceFailed: muted(
            'muteSequenceFailed',
            current.muteSequenceFailed,
          ),
          muteWeatherUnsafe: muted(
            'muteWeatherUnsafe',
            current.muteWeatherUnsafe,
          ),
          muteGuidingLost: muted('muteGuidingLost', current.muteGuidingLost),
          muteAutofocusFailed: muted(
            'muteAutofocusFailed',
            current.muteAutofocusFailed,
          ),
          muteEquipmentDisconnected: muted(
            'muteEquipmentDisconnected',
            current.muteEquipmentDisconnected,
          ),
        ),
      );
    }
    for (final key in stored) {
      await _prefs.remove(key);
    }
    return current;
  }
}
