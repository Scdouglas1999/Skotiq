import 'dart:io';

import 'package:test/test.dart';

import '../../production/src/ui_literals.dart';
import '../support/tool_harness.dart';

void main() {
  group('token rules', () {
    test('block literal and conditional values', () {
      for (final source in [
        'color: const Color(0xFFA48CF2)',
        'color: Colors.purple',
        'fontSize: 12',
        'fontSize: compact ? 12 : 14',
        'fontSize: compact ? token : 14',
        'BorderRadius.circular(8)',
        'Radius.circular(compact ? 12 : 16)',
        'extensions: [SkotiqColors.dark]',
        'SliderThemeData(trackHeight: 4)',
        "fontFamily: 'monospace'",
      ]) {
        expect(literalHits(source, tokenRules), isNotEmpty, reason: source);
      }
    });

    test('accept tokens, geometry and comment examples', () {
      for (final source in [
        'fontSize: SkotiqTypography.fontSize12',
        'fontSize: compact ? SkotiqTypography.fontSize12 : null',
        'fontSize: label.fontSize! * zoom.clamp(0.5, 2.0)',
        'Radius.circular(height / 2)',
        'color: Colors.transparent',
        'color: context.skotiqColors.primary',
        '// Color(0xFF000000)\n/* fontSize: 12 */',
        "final url = 'https://example.org'; // fontSize: 12",
      ]) {
        expect(literalHits(source, tokenRules), isEmpty, reason: source);
      }
    });

    test('a hit keeps its line across a block comment', () {
      expect(literalHits('/*\n\n*/\nfontSize: 12', tokenRules), [
        (4, 'literal font size'),
      ]);
    });
  });

  group('gate', () {
    late Directory root;

    setUp(() async {
      root = scratchDir('ui_tokens');
      copyAuditScope(root);
      for (final tree in tokenTrees) {
        await writeFile(root, '$tree/ok.dart', 'final a = 1;\n');
      }
    });

    Future<ProcessResult> run(List<String> args) => runTool(
      'ui_consistency_audit',
      args,
      workingDirectory: root.path,
      allowFailure: true,
    );

    test('passes a tree without literals', () async {
      final result = await run(['--tokens']);
      expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
      expect(
        result.stdout,
        contains('UI token audit: ${tokenTrees.length} files, 0 violations'),
      );
    });

    test('fails on a literal in a consumer, not in an exempt file', () async {
      await writeFile(
        root,
        'apps/desktop/lib/panel.dart',
        'final s = TextStyle(\n  fontSize: 13,\n);\n',
      );
      await writeFile(
        root,
        'packages/skotiq_ui/lib/src/theme/theme.dart',
        'final c = Colors.red;\n',
      );
      final result = await run(['--tokens']);
      expect(result.exitCode, 1);
      expect(
        result.stdout,
        contains('apps/desktop/lib/panel.dart:2: literal font size'),
      );
      expect(result.stdout, isNot(contains('theme.dart')));
    });

    test('a missing UI tree is an error', () async {
      await Directory('${root.path}/apps/mobile/lib').delete(recursive: true);
      final result = await run(['--tokens']);
      expect(result.exitCode, 2);
      expect(result.stderr, contains('Missing UI tree: apps/mobile/lib'));
    });
  });

  group('adoption tracker', () {
    late Directory root;

    setUp(() async {
      root = scratchDir('ui_adoption');
      copyAuditScope(root);
      await writeFile(
        root,
        '$defaultAdoptionRoot/a.dart',
        [
          'final r = BorderRadius.circular(8);',
          'final s = base.copyWith(',
          '  fontSize: 13,',
          ');',
          'final c = Colors.red; // Colors.blue',
          'final ok = SkotiqColors.of(context).primary;',
          '',
        ].join('\n'),
      );
    });

    Future<ProcessResult> run(List<String> args) => runTool(
      'ui_consistency_audit',
      ['--adoption', ...args],
      workingDirectory: root.path,
      allowFailure: true,
    );

    test('reports counts and exits 0 without budgets', () async {
      final result = await run([]);
      expect(result.exitCode, 0);
      expect(
        result.stdout,
        contains('TOTAL flagged: 3 (radii 1, textStyles 1, colors 1)'),
      );
    });

    test('a budget below the count fails', () async {
      final result = await run(['--max-colors=0', '--max-radii=1']);
      expect(result.exitCode, 1);
      expect(
        result.stdout,
        contains('raw Colors.* usages: 1 exceeds budget 0 (over by 1)'),
      );
      expect(result.stdout, isNot(contains('hardcoded radii:')));
    });

    test('--strict fails on any count; a bad flag is an error', () async {
      expect((await run(['--strict'])).exitCode, 1);
      expect((await run(['--max-colors=x'])).exitCode, 2);
      expect((await run(['--bogus'])).exitCode, 2);
    });
  });
}
