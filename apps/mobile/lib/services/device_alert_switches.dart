import 'package:shared_preferences/shared_preferences.dart';
import 'package:skotiq_remote_protocol/wire_models.dart'
    show DevicePushPreferences;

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
