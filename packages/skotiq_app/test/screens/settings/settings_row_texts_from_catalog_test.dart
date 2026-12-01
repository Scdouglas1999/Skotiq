// A settings row or section heading reads its text from the settings row
// catalog, which the search index is generated from. A string literal written
// into the page instead shows one thing while the search knows another (or
// nothing), so this fails on any fixed literal given to SettingRow or
// SettingsSection as its title or subtitle.
//
// A string with a `$` stays allowed: an interpolation renders a state, and a
// `${placeholder}` shown as is is not a search term.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _roots = ['lib/screens/settings', 'lib/screens/equipment'];

final _literal = RegExp(
  r"""r?(?:'(?:[^'\\\n]|\\.)*'|"(?:[^"\\\n]|\\.)*")""",
);

/// The fixed literal titles and subtitles handed straight to a SettingRow or
/// SettingsSection in [source], as `name: literal`.
List<String> literalRowTexts(String source) {
  final found = <String>[];
  for (final call
      in RegExp(r'\b(?:SettingRow|SettingsSection)\(').allMatches(source)) {
    var depth = 0;
    String? quote;
    for (var i = call.end; i < source.length; i++) {
      final c = source[i];
      if (quote != null) {
        if (c == r'\') {
          i++;
        } else if (c == quote) {
          quote = null;
        }
        continue;
      }
      if (c == "'" || c == '"') {
        quote = c;
        continue;
      }
      if (c == '(' || c == '[' || c == '{') depth++;
      if (c == ')' || c == ']' || c == '}') {
        if (depth == 0) break;
        depth--;
      }
      if (depth != 0) continue;
      final arg = RegExp(
        r'(?<![A-Za-z0-9_])(title|subtitle):\s*',
      ).matchAsPrefix(source, i);
      if (arg == null) continue;
      final value = _literal.matchAsPrefix(source, arg.end);
      if (value == null) continue;
      final text = value.group(0)!;
      if (!text.contains(r'$')) found.add('${arg.group(1)}: $text');
    }
  }
  return found;
}

void main() {
  test('the guard sees a literal title and subtitle, not an interpolation', () {
    expect(
      literalRowTexts('''
SettingRow(
  title: 'Shown',
  subtitle: "Also shown",
  trailing: Text('control', style: x),
),
SettingsSection(title: 'Heading', children: [SettingRow(title: X.y.title)]),
SettingRow(title: '\$name (\${count})', trailing: w),
'''),
      ["title: 'Shown'", 'subtitle: "Also shown"', "title: 'Heading'"],
    );
  });

  test('settings rows and headings read their text from the catalog', () {
    final offenders = <String>[];
    for (final root in _roots) {
      for (final file in Directory(root).listSync(recursive: true)) {
        if (file is! File || !file.path.endsWith('.dart')) continue;
        for (final text in literalRowTexts(file.readAsStringSync())) {
          offenders.add('${file.path}: $text');
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason: 'put these in the settings row catalog '
          '(packages/skotiq_core/lib/src/settings/settings_rows/) and '
          'regenerate the search index',
    );
  });
}
