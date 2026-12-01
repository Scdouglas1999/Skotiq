// Every translations key the app asks for exists.
//
// SkotiqLocalizations.text returns the key itself on a miss, so a typo or a
// renamed enum value shows the raw key on screen. Keys are written out as
// literals (an enum carries its keys as fields or a switch), never built
// from a name, so this test can read each one.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:skotiq_app/localization/skotiq_localizations.dart';
import 'package:skotiq_app/screens/night_control/data/session/equipment_summary_provider.dart';
import 'package:skotiq_app/screens/night_control/night_control_contracts.dart';
import 'package:skotiq_app/screens/night_control/panel/overview/night_activity_provider.dart';
import 'package:skotiq_app/services/run_control/run_control.dart'
    show runHeldForKey;
import 'package:skotiq_core/models.dart';

/// The Dart sources that call into the translations table.
const _roots = <String>['lib', '../../apps/mobile/lib'];

final _call = RegExp(
  r'(?:\b(?:l10n|_english|SkotiqLocalizations\.of\(\w+\))\.text|\bNightText)\(',
);
final _literal = RegExp(r"'([^'\n]*)'");

/// One string literal written where a call to `text(...)` or `NightText(...)`
/// names its key: anywhere in the first argument, so both arms of a ternary or
/// a switch count. The `params:` that follow are not keys.
typedef _KeyLiteral = ({String path, int line, String key});

Iterable<_KeyLiteral> _keyLiterals() sync* {
  for (final root in _roots) {
    final dir = Directory(root);
    if (!dir.existsSync()) continue;
    final files = dir
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .where(
            (f) => !f.path.contains('${p.separator}localization${p.separator}'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final file in files) {
      final source = file.readAsStringSync();
      for (final call in _call.allMatches(source)) {
        final argument = _firstArgument(source, call.end);
        for (final literal in _literal.allMatches(argument)) {
          yield (
            path: p.posix.joinAll(p.split(file.path)),
            line: '\n'.allMatches(source.substring(0, call.start)).length + 1,
            key: literal.group(1)!,
          );
        }
      }
    }
  }
}

/// The text of the call that opens at [start], up to its closing parenthesis
/// or its `params:` argument, whichever comes first.
String _firstArgument(String source, int start) {
  var depth = 1;
  var i = start;
  while (i < source.length && depth > 0) {
    final c = source[i];
    if (c == "'") {
      final close = source.indexOf("'", i + 1);
      i = close < 0 ? source.length : close + 1;
      continue;
    }
    if (c == '(' || c == '[' || c == '{') depth++;
    if (c == ')' || c == ']' || c == '}') depth--;
    i++;
  }
  final call = source.substring(start, i - 1);
  final params = call.indexOf('params:');
  return params < 0 ? call : call.substring(0, params);
}

void main() {
  final values = SkotiqLocalizations.debugLocalizedValues;
  final en = values['en']!;
  final es = values['es']!;

  test('every literal key the app and the phone app ask for is translated', () {
    final literals = _keyLiterals().toList();
    expect(literals.length, greaterThan(1000),
        reason: 'the scan found too few calls to be reading the sources');
    final built = [
      for (final l in literals)
        if (l.key.contains(r'$')) '${l.path}:${l.line} ${l.key}',
    ];
    expect(built, isEmpty,
        reason: 'a key built from a name cannot be checked; write it out');
    final missing = [
      for (final l in literals)
        if (!l.key.contains(r'$') && !en.containsKey(l.key))
          '${l.path}:${l.line} ${l.key}',
    ];
    expect(missing, isEmpty);
  });

  void expectTranslated(String what, Iterable<String> keys) {
    for (final key in keys) {
      expect(en, contains(key), reason: '$what: en');
      expect(es, contains(key), reason: '$what: es');
    }
  }

  test('every manual action names its busy and failure text', () {
    expectTranslated('ManualActionId', [
      for (final id in ManualActionId.values) ...[id.busyKey, id.errorKey],
    ]);
  });

  test('every manual action a run is held for names its pill', () {
    expectTranslated('runHeldForKey', [
      runHeldForKey(null),
      for (final id in ManualActionId.values) runHeldForKey(id),
    ]);
  });

  test('every activity card kind names its title', () {
    expectTranslated('NightActivityKind', [
      for (final kind in NightActivityKind.values) kind.titleKey,
    ]);
  });

  test('every reason the guider is held names its text', () {
    expectTranslated('GuidingStopReason', [
      for (final reason in GuidingStopReason.values) reason.heldKey,
    ]);
  });

  test('every Tonight panel tab names its label', () {
    expectTranslated('NightPanelTab', [
      for (final tab in NightPanelTab.values) tab.labelKey,
    ]);
  });
}
