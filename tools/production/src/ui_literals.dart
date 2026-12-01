import 'dart:io';

import 'audit_scope.dart';

/// The visual literals UI code may not carry, and the two checks that look for
/// them: the token gate (`--tokens`), which fails on any literal in a UI
/// consumer, and the adoption tracker (`--adoption`), which counts the screen
/// layer's hand-rolled styles against optional budgets. The UI consistency
/// report in ui_consistency_audit.dart is the third mode of the same audit.

/// A named pattern over comment-free Dart source.
class UiLiteralRule {
  const UiLiteralRule(this.name, this.pattern);

  final String name;
  final RegExp pattern;
}

/// [source] with `//` and `/* */` comments blanked, line breaks kept, so an
/// offset into the result maps to the same line of the file. A `//` inside a
/// string literal is not a comment.
String withoutComments(String source) {
  final out = StringBuffer();
  String? quote;
  var i = 0;
  while (i < source.length) {
    final c = source[i];
    final next = i + 1 < source.length ? source[i + 1] : '';
    if (quote != null) {
      out.write(c);
      if (c == '\\' && next.isNotEmpty) {
        out.write(next);
        i += 2;
        continue;
      }
      if (c == quote || c == '\n') quote = null;
      i++;
      continue;
    }
    if (c == '/' && next == '/') {
      while (i < source.length && source[i] != '\n') {
        i++;
      }
      continue;
    }
    if (c == '/' && next == '*') {
      final end = source.indexOf('*/', i + 2);
      final stop = end < 0 ? source.length : end + 2;
      out.write('\n' * '\n'.allMatches(source.substring(i, stop)).length);
      i = stop;
      continue;
    }
    if (c == "'" || c == '"') quote = c;
    out.write(c);
    i++;
  }
  return out.toString();
}

int _lineAt(String source, int offset) =>
    '\n'.allMatches(source.substring(0, offset)).length + 1;

/// Every (line, rule) of [rules] in [source], rule by rule.
List<(int, String)> literalHits(String source, List<UiLiteralRule> rules) {
  final code = withoutComments(source);
  return [
    for (final rule in rules)
      for (final match in rule.pattern.allMatches(code))
        (_lineAt(code, match.start), rule.name),
  ];
}

// ---------------------------------------------------------------------------
// Token gate

/// The UI consumers: every visual value comes from the design definitions.
const tokenTrees = [
  'packages/skotiq_app/lib',
  'apps/desktop/lib',
  'apps/mobile/lib',
  'packages/skotiq_ui/lib',
  'packages/skotiq_planetarium/lib/src/widgets',
  'packages/skotiq_updater/lib',
];

/// Print layouts use PDF points, and the mark is approved brand artwork.
const tokenExempt = [
  'packages/skotiq_ui/lib/src/theme/',
  'packages/skotiq_ui/lib/src/components/brand/',
  'packages/skotiq_app/lib/services/observation_report_service.dart',
  'packages/skotiq_app/lib/screens/planetarium/finder_chart_service.dart',
];

final tokenRules = [
  UiLiteralRule('local slider recipe', RegExp(r'\bSliderThemeData\(')),
  UiLiteralRule('literal font family', RegExp(r'''\bfontFamily:\s*['"]''')),
  UiLiteralRule(
    'literal color',
    RegExp(
      r'\bColor\(\s*(?:0x[\dA-Fa-f]+|\d+)\s*\)|\bColors\.(?!transparent\b)\w+',
    ),
  ),
  UiLiteralRule(
    'literal corner radius',
    RegExp(r'\b(?:Border)?Radius\.circular\(\s*(?:\d|[^)\n]*[?:]\s*\d)'),
  ),
  UiLiteralRule(
    'literal font size',
    RegExp(r'\bfontSize:\s*(?:\d|[^,\n)]*\?\s*\d|[^,\n)]*\?[^,\n)]*:\s*\d)'),
  ),
  UiLiteralRule(
    'fixed palette override',
    RegExp(r'extensions:\s*(?:<[^>]+>)?\[\s*SkotiqColors\.(?:dark|light)\b'),
  ),
];

/// The token gate: prints `path:line: rule` for every literal in a UI
/// consumer and a summary line; 1 when any is found, 2 when a tree is missing.
int runTokenGate(AuditScope scope) {
  final failures = <String>[];
  var count = 0;
  for (final tree in tokenTrees) {
    if (!Directory(scope.resolve(tree)).existsSync()) {
      stderr.writeln('Missing UI tree: $tree');
      return 2;
    }
    for (final path in scope.files(
      [tree],
      extensions: const {'.dart'},
      excludeDirs: const {},
      generated: true,
    )) {
      if (tokenExempt.any(path.startsWith)) continue;
      count++;
      final source = File(scope.resolve(path)).readAsStringSync();
      for (final (line, rule) in literalHits(source, tokenRules)) {
        failures.add('$path:$line: $rule');
      }
    }
  }
  if (failures.isNotEmpty) stdout.writeln(failures.join('\n'));
  stdout.writeln('UI token audit: $count files, ${failures.length} violations');
  return failures.isEmpty ? 0 : 1;
}

// ---------------------------------------------------------------------------
// Adoption tracker

/// The screen layer's hand-rolled styles, each with what replaces it. Raw
/// Material colors do not invert under red-night mode.
final adoptionCategories = [
  (
    key: 'radii',
    label: 'hardcoded radii',
    title: 'Hardcoded BorderRadius.circular(<n>)',
    fix: 'use SkotiqTokens.radius* / SkotiqTokens.borderRadius*',
    rule: UiLiteralRule(
      'radius',
      RegExp(r'BorderRadius\.circular\(\s*\d+(?:\.\d+)?\s*\)'),
    ),
  ),
  (
    key: 'textstyles',
    label: 'inline TextStyle(fontSize:)',
    title: 'Inline TextStyle(fontSize:) and .copyWith(fontSize:)',
    fix: 'use the SkotiqTypography scale (h1..h6, body*, label*, mono*)',
    // A resized named style is the same off-scale number as a TextStyle
    // literal (docs/design/overhaul/03-tokens.md §2); `.copyWith(color:)` is
    // the sanctioned recolor. Matched over the whole file: dart format breaks
    // these calls across lines.
    rule: UiLiteralRule(
      'text style',
      RegExp(
        r'(?:TextStyle|\.copyWith)\((?:[^()]|\([^()]*\))*?fontSize:',
        dotAll: true,
      ),
    ),
  ),
  (
    key: 'colors',
    label: 'raw Colors.* usages',
    title: 'Raw Colors.<name> usages (break red-night mode)',
    fix: 'use SkotiqColors.of(context).<semantic>',
    rule: UiLiteralRule('color', RegExp(r'(?<![A-Za-z0-9_])Colors\.[a-zA-Z]')),
  ),
];

const defaultAdoptionRoot = 'packages/skotiq_app/lib/screens';

/// The adoption tracker over [root]: per-category counts and the worst files.
/// Exits 1 only when a category exceeds its budget in [budgets] (keyed by
/// category key), or with [strict] when any category is nonzero.
int runAdoptionTracker(
  AuditScope scope, {
  required String root,
  required Map<String, int> budgets,
  required bool strict,
}) {
  if (!Directory(scope.resolve(root)).existsSync()) {
    stderr.writeln('design-tokens-audit: scan root not found: $root');
    return 2;
  }
  final files = scope.files(
    [root],
    extensions: const {'.dart'},
    excludeDirs: const {},
  );
  final hits = {for (final c in adoptionCategories) c.key: <String>[]};
  for (final path in files) {
    final source = File(scope.resolve(path)).readAsStringSync();
    for (final c in adoptionCategories) {
      for (final _ in literalHits(source, [c.rule])) {
        hits[c.key]!.add(path);
      }
    }
  }

  stdout.writeln('================================================');
  stdout.writeln('Design-system token adoption tracker');
  stdout.writeln('scan root : $root');
  stdout.writeln('dart files: ${files.length}');
  stdout.writeln('================================================');
  for (final c in adoptionCategories) {
    _printCategory(c.title, hits[c.key]!, c.fix);
  }
  final counts = {
    for (final c in adoptionCategories) c.key: hits[c.key]!.length,
  };
  stdout.writeln('------------------------------------------------');
  stdout.writeln(
    'TOTAL flagged: ${counts.values.fold(0, (a, b) => a + b)} '
    '(radii ${counts['radii']}, textStyles ${counts['textstyles']}, '
    'colors ${counts['colors']})',
  );

  final failures = <String>[];
  for (final c in adoptionCategories) {
    final count = counts[c.key]!;
    if (strict) {
      if (count > 0) failures.add('${c.label}: $count (strict: expected 0)');
    } else if (budgets[c.key] case final budget? when count > budget) {
      failures.add(
        '${c.label}: $count exceeds budget $budget (over by ${count - budget})',
      );
    }
  }
  stdout.writeln('');
  if (failures.isNotEmpty) {
    stdout.writeln('design-tokens-audit: FAIL');
    for (final f in failures) {
      stdout.writeln('  - $f');
    }
    return 1;
  }
  stdout.writeln(
    'design-tokens-audit: informational only (no budget exceeded). '
    'Pass --max-radii=N / --max-textstyles=N / --max-colors=N or --strict to enforce.',
  );
  return 0;
}

void _printCategory(String title, List<String> paths, String fix) {
  stdout.writeln('');
  stdout.writeln('• $title');
  stdout.writeln('  count: ${paths.length}');
  stdout.writeln('  fix  : $fix');
  if (paths.isEmpty) return;
  final byFile = <String, int>{};
  for (final p in paths) {
    byFile[p] = (byFile[p] ?? 0) + 1;
  }
  final ranked = byFile.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  stdout.writeln('  top files:');
  for (final e in ranked.take(8)) {
    stdout.writeln('    ${e.value.toString().padLeft(4)}  ${e.key}');
  }
  if (ranked.length > 8) {
    stdout.writeln('    ... and ${ranked.length - 8} more files');
  }
}
