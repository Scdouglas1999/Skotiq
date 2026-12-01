// A section's scope says where its values live on a linked client. These
// tests check it against the settings table, reading each section's page
// the way the search index does: from the catalog to the widget's source.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/router/settings_sections.dart';
import 'package:skotiq_core/settings.dart';

final Map<String, Setting<Object?>> _byField = {
  for (final setting in kAppSettingsTable) setting.field: setting,
};

bool _deviceLocal(Setting<Object?> setting) =>
    setting.sync == SettingSync.thisComputer || setting.clientKeepsOwn;

/// The source of the library declaring each section's page widget.
Map<SettingsSectionId, String> _pageSources() {
  final catalog =
      File('lib/screens/settings/settings_catalog.dart').readAsStringSync();
  final widgetOf = {
    for (final m in RegExp(
      r'SettingsSectionId\.(\w+)\s*=>\s*page\((?:.*?)build:\s*\(context\)\s*=>\s*(?:const\s+)?(\w+)',
      dotAll: true,
    ).allMatches(catalog))
      m.group(1)!: m.group(2)!,
  };
  final sources = [
    for (final file in Directory('lib/screens').listSync(recursive: true))
      if (file is File && file.path.endsWith('.dart')) file.readAsStringSync(),
  ];
  return {
    for (final section in SettingsSectionId.values)
      section: sources.firstWhere(
        (source) => source.contains('class ${widgetOf[section.name]} '),
        orElse: () => '',
      ),
  };
}

void main() {
  final pages = _pageSources();

  test('every section page is found', () {
    for (final entry in pages.entries) {
      expect(entry.value, isNotEmpty, reason: entry.key.name);
    }
  });

  test('a section kept on this device shows only this device\'s settings', () {
    for (final section in SettingsSectionId.values) {
      if (section.scope != SettingsScope.thisDevice) continue;
      for (final m
          in RegExp(r'\bsettings\.(\w+)').allMatches(pages[section]!)) {
        final setting = _byField[m.group(1)];
        if (setting == null) continue;
        expect(
          _deviceLocal(setting),
          isTrue,
          reason: '${section.key} shows ${setting.key}, the imaging host\'s',
        );
      }
    }
  });

  test('a bound row sits in a section stored where its setting is', () {
    final bound = RegExp(r'SettingsNumberInput\.of\(\s*AppSettingDefs\.(\w+)');
    for (final section in SettingsSectionId.values) {
      for (final m in bound.allMatches(pages[section]!)) {
        final setting = _byField[m.group(1)]!;
        if (section.scope == SettingsScope.eachGroup) continue;
        expect(
          _deviceLocal(setting),
          section.scope == SettingsScope.thisDevice,
          reason: '${section.key} edits ${setting.key}',
        );
      }
    }
  });
}
