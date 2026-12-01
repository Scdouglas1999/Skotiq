/// Which `app_settings` rows only a link with admin access changes.
///
/// A linked client may change the imaging host's settings, except the ones
/// declared [AdminOnly] where they are declared (`app_settings_table.dart`,
/// `store_settings.dart`). The host refuses a change to one from any lesser
/// link.
library;

import '../../settings/app_settings_table.dart';
import '../../settings/setting.dart';
import '../../settings/store_settings.dart';

const List<Setting<Object?>> _declared = [
  ...kAppSettingsTable,
  ...StoreSettings.all,
];

final Map<String, AdminOnly> _adminOnlyRows = {
  for (final setting in _declared)
    if (setting.adminOnly != null)
      for (final key in setting.keys) key: setting.adminOnly!,
};

/// Why only a link with admin access changes the row under [key], or null
/// when any link that may change settings changes it.
AdminOnly? adminOnlyRow(String key) {
  final declared = _adminOnlyRows[key];
  if (declared != null) return declared;
  for (final family in StoreSettings.families) {
    if (family.adminOnly != null && family.holds(key)) return family.adminOnly;
  }
  return null;
}

/// What a linked client shows in place of a notification transport's
/// credential that the host says is set. One that is not set shows as empty.
/// Saved back, the marker leaves the host's credential as it is.
const String credentialSetMarker = '(set on the imaging host)';
