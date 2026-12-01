import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// `web_common/tokens.css` is generated from the design tokens by
/// `docs/design/overhaul/tools/check_tokens.py`; these hold it to the JSON so
/// the web pages cannot keep an old palette after the app's changes.
void main() {
  final tokens =
      jsonDecode(
            File(
              '../../docs/design/overhaul/design-tokens.json',
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;
  final css = File('web_common/tokens.css').readAsStringSync();

  /// The declarations of the first block whose selector is [selector].
  Map<String, String> block(String selector) {
    final start = css.indexOf('$selector {');
    expect(start, isNonNegative, reason: 'no $selector block');
    final body = css.substring(start, css.indexOf('}', start));
    return {
      for (final m in RegExp(r'--([\w-]+):\s*([^;]+);').allMatches(body))
        m.group(1)!: m.group(2)!.trim(),
    };
  }

  test('every palette color is declared for its theme', () {
    final palettes = tokens['palettes'] as Map<String, dynamic>;
    for (final entry in palettes.entries) {
      final selector = entry.key == 'dark'
          ? ':root'
          : '[data-theme="${entry.key}"]';
      final declared = block(selector);
      final palette = entry.value as Map<String, dynamic>;
      for (final color in palette.entries.where((e) => e.value is String)) {
        expect(
          declared[color.key],
          color.value,
          reason: '${entry.key}.${color.key}',
        );
      }
      final bands = palette['bands'] as Map<String, dynamic>;
      for (final band in bands.entries) {
        expect(declared['band-${band.key}'], band.value);
      }
    }
  });

  test('the web pages and the mockups read the same generated file', () {
    expect(
      css,
      File('../../docs/design/overhaul/mockups/tokens.css').readAsStringSync(),
    );
  });
}
