import 'dart:convert';

import 'app_settings_table.dart';

/// The script the host serves to its browser pages as `js/settings-keys.js`:
/// `SKOTIQ_SETTINGS`, each setting's wire name in the settings document
/// (`GET /api/settings`) by its field name in [kAppSettingsTable].
String settingsKeysJavaScript() {
  final entries = [
    for (final setting in kAppSettingsTable)
      '  ${jsonEncode(setting.field)}: ${jsonEncode(setting.wire)},',
  ].join('\n');
  return "'use strict';\n\n"
      '// Wire names of the settings document, served by the host from the\n'
      '// settings table (skotiq_core). Do not copy them.\n'
      'const SKOTIQ_SETTINGS = Object.freeze({\n$entries\n});\n';
}
