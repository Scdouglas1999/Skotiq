import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_app/screens/settings/widgets/settings_widgets.dart'
    show SettingRow, SettingsSection, SettingsSwitch;
import 'package:skotiq_core/errors.dart' show userFacingError;
import 'package:skotiq_remote_protocol/wire_models.dart'
    show DevicePushPreferences, DevicePushPreferencesBody;
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../services/device_alert_switches.dart';

/// One switch of the host's row for this phone, by its wire name. A mute
/// shows as "reaches this phone", so every switch reads the same way: on lets
/// the alert through.
typedef _Switch = ({String key, String title, bool isMute});

const List<_Switch> _switches = [
  (key: 'enabled', title: 'Alerts from the host', isMute: false),
  (key: 'muteSequenceFailed', title: 'Run or exposure failed', isMute: true),
  (key: 'muteWeatherUnsafe', title: 'Unsafe weather', isMute: true),
  (key: 'muteGuidingLost', title: 'Guiding lost', isMute: true),
  (key: 'muteAutofocusFailed', title: 'Autofocus failed', isMute: true),
  (
    key: 'muteEquipmentDisconnected',
    title: 'Equipment disconnected',
    isMute: true,
  ),
];

/// The key of the switch for [wireKey], a field of the host's row.
@visibleForTesting
Key phoneAlertSwitchKey(String wireKey) => ValueKey('phone-alert-$wireKey');

/// The row's wire body needs a device id; the fields alone are used here.
const String _anyDevice = 'this-phone';

Map<String, Object?> _fields(DevicePushPreferences row) =>
    DevicePushPreferencesBody(deviceId: _anyDevice, preferences: row).toJson()
      ..remove('deviceId');

DevicePushPreferences _withField(
  DevicePushPreferences row,
  String key,
  bool value,
) => DevicePushPreferencesBody.fromJson({
  ..._fields(row),
  'deviceId': _anyDevice,
  key: value,
}).preferences;

/// Settings > Notifications on the phone: which of the host's alerts reach
/// this phone. The host keeps these switches for this phone, so they apply to
/// its pushes and to this phone's own alerts alike.
class PhoneAlertSwitchesSection extends ConsumerWidget {
  const PhoneAlertSwitchesSection({super.key});

  static const String title = 'Alerts on this phone';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final row = ref.watch(deviceAlertRowProvider);
    return SettingsSection(
      title: title,
      children: switch (row) {
        null => const [
          SettingRow(
            title: 'Not linked to a host',
            subtitle:
                'Link this phone to a host to choose which of its alerts '
                'reach this phone.',
            trailing: SizedBox.shrink(),
          ),
        ],
        AsyncData(:final value) => _rows(ref, value),
        AsyncError(:final error) => [
          SettingRow(
            title: "Could not read this phone's switches from the host",
            subtitle: userFacingError(error),
            trailing: SkotiqButton(
              label: 'Try again',
              variant: ButtonVariant.secondary,
              size: ButtonSize.small,
              onPressed: () =>
                  ref.read(deviceAlertRowProvider.notifier).reload(),
            ),
          ),
        ],
        _ => const [
          SettingRow(
            title: "Reading this phone's switches from the host",
            trailing: SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        ],
      },
    );
  }

  List<Widget> _rows(WidgetRef ref, DevicePushPreferences row) {
    final fields = _fields(row);
    final anyAlert = row.enabled;
    return [
      for (final s in _switches)
        SettingRow(
          title: s.title,
          subtitle: s.isMute
              ? null
              : 'The host keeps these switches for this phone. Off: no alert '
                    'from the host reaches this phone.',
          trailing: SettingsSwitch(
            key: phoneAlertSwitchKey(s.key),
            value: s.isMute ? fields[s.key] != true : fields[s.key] == true,
            enabled: !s.isMute || anyAlert,
            onChanged: (on) {
              final current =
                  ref.read(deviceAlertRowProvider)?.valueOrNull ?? row;
              return ref
                  .read(deviceAlertRowProvider.notifier)
                  .save(_withField(current, s.key, s.isMute ? !on : on));
            },
          ),
        ),
    ];
  }
}
