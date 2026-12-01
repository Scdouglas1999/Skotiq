import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Both web pages take their colors from the generated design tokens
/// (`web_common/tokens.css`), so they show the app's palette in every theme.
void main() {
  final tokensCss = File('web_common/tokens.css').readAsStringSync();
  final declaredTokens = {
    for (final m in RegExp(r'--([\w-]+):').allMatches(tokensCss)) m.group(1)!,
  };
  final darkBg =
      ((jsonDecode(
                    File(
                      '../../docs/design/overhaul/design-tokens.json',
                    ).readAsStringSync(),
                  )
                  as Map<String, dynamic>)['palettes']
              as Map<String, dynamic>)['dark']['bg']
          as String;

  const pages = {
    'web_dashboard': ('/dashboard/css/', 'css/dashboard.css'),
    'web_run_watch': ('/run-watch/css/', 'css/style.css'),
  };

  for (final page in pages.entries) {
    final (prefix, sheet) = page.value;
    final html = File('${page.key}/index.html').readAsStringSync();
    final css = File('${page.key}/$sheet').readAsStringSync();

    test('${page.key} loads the tokens before its own sheet', () {
      final tokens = html.indexOf('href="${prefix}tokens.css"');
      final own = html.indexOf('href="$prefix${sheet.split('/').last}"');
      expect(tokens, isNonNegative);
      expect(own, greaterThan(tokens));
    });

    test('${page.key} colors read the tokens', () {
      final colors = RegExp(
        r'--color-[\w-]+:\s*([^;]+);',
      ).allMatches(css).map((m) => m.group(1)!.trim()).toList();
      expect(colors, isNotEmpty);
      for (final value in colors) {
        final token = RegExp(r'^var\(--([\w-]+)\)$').firstMatch(value);
        expect(token, isNotNull, reason: '$value is not a token');
        expect(
          declaredTokens.contains(token!.group(1)) ||
              css.contains('--${token.group(1)}:'),
          isTrue,
          reason: '--${token.group(1)} is declared nowhere',
        );
      }
    });

    test('${page.key} browser chrome takes the token background', () {
      expect(html, contains('name="theme-color" content="$darkBg"'));
    });
  }

  test('the run-watch app manifest takes the token background', () {
    final manifest =
        jsonDecode(File('web_run_watch/manifest.json').readAsStringSync())
            as Map<String, dynamic>;
    expect(manifest['background_color'], darkBg);
    expect(manifest['theme_color'], darkBg);
  });

  test('the run-watch offline shell caches the tokens', () {
    expect(
      File('web_run_watch/sw.js').readAsStringSync(),
      contains("'/run-watch/css/tokens.css'"),
    );
  });
}
