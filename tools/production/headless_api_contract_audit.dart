// Checks the browser pages against the declared route table
// (packages/skotiq_remote_protocol/lib/routes.dart).
//
// The pages name routes ('SequencerApi.status') and take method and path from
// the js/routes.js the host builds from that table, so a path cannot drift.
// What can still go wrong is a name the table does not declare, which fails
// only when the page calls it, or a path written by hand past the table.
//
//   dart run tools/production/headless_api_contract_audit.dart [--no-fail-on-drift]
import 'dart:convert';
import 'dart:io';

// ignore: avoid_relative_lib_imports
import '../../packages/skotiq_remote_protocol/lib/routes.dart';

/// The browser code: the shared client, both pages and the inline /pair page.
const _browserSources = [
  'apps/desktop/web_common',
  'apps/desktop/web_dashboard/js',
  'apps/desktop/web_run_watch/js',
  'apps/desktop/lib/headless_api/handlers/system_pair_page_handler.dart',
];
const _jsonOutputPath =
    'docs/production-readiness/headless-api-contract-audit.json';
const _markdownOutputPath =
    'docs/production-readiness/headless-api-contract-audit.md';

void main(List<String> args) {
  final failOnDrift = !args.contains('--no-fail-on-drift');
  final declared = {
    for (final (area, group) in apiRouteAreas)
      for (final endpoint in group) '$area.${(endpoint as Enum).name}',
  };
  final scan = _scanBrowserSources();
  final undeclared = [
    for (final name in scan.routeNames)
      if (!declared.contains(name)) name,
  ]..sort();
  final passed =
      scan.routeNames.isNotEmpty &&
      undeclared.isEmpty &&
      scan.handWrittenPaths.isEmpty;

  final report = {
    'generatedAt': DateTime.now().toUtc().toIso8601String(),
    'passed': passed,
    'registeredRouteCount': apiEndpoints.length,
    'advertisedRouteCount': advertisedApiEndpoints.length,
    'browserRouteNameCount': scan.routeNames.length,
    'browserUndeclaredRouteNames': undeclared,
    'browserHandWrittenPaths': scan.handWrittenPaths,
  };
  File(_jsonOutputPath).parent.createSync(recursive: true);
  File(
    _jsonOutputPath,
  ).writeAsStringSync(const JsonEncoder.withIndent('  ').convert(report));
  File(_markdownOutputPath).writeAsStringSync(
    [
      '# Headless API contract audit',
      '',
      'Passed: $passed',
      '',
      '- Declared routes: ${apiEndpoints.length} '
          '(${advertisedApiEndpoints.length} advertised by `/api/info`)',
      '- Route names the browser code uses: ${scan.routeNames.length}, '
          '${undeclared.length} not declared',
      '- Paths written by hand in browser code: '
          '${scan.handWrittenPaths.length}',
      '',
      for (final name in undeclared)
        '- The browser code names `$name`, which the route table does not '
            'declare.',
      for (final site in scan.handWrittenPaths)
        '- `$site` writes an API path; name the route instead.',
      '',
    ].join('\n'),
  );

  stdout.writeln('Headless API contract audit complete.');
  stdout.writeln('Passed: $passed');
  stdout.writeln('Declared routes: ${apiEndpoints.length}');
  stdout.writeln('Browser route names: ${scan.routeNames.length}');
  stdout.writeln('Browser route names not declared: ${undeclared.length}');
  for (final name in undeclared) {
    stdout.writeln('  Undeclared: $name');
  }
  stdout.writeln(
    'Browser paths written by hand: ${scan.handWrittenPaths.length}',
  );
  for (final site in scan.handWrittenPaths) {
    stdout.writeln('  Hand-written: $site');
  }
  if (failOnDrift && !passed) exit(1);
}

/// A quoted route name: `'SequencerApi.status'`.
final _routeName = RegExp(
  r'''['"]([A-Z][A-Za-z]*Api\.[a-z][A-Za-z0-9]*)['"]''',
);

/// A quoted string or template that starts with an API path.
final _apiPath = RegExp(r'''['"`]/api/''');

/// A comment line, or the comment that ends a line of code.
final _commentLine = RegExp(r'^\s*(//|/\*|\*)');
final _trailingComment = RegExp(r'\s//\s.*$');

({Set<String> routeNames, List<String> handWrittenPaths})
_scanBrowserSources() {
  final routeNames = <String>{};
  final handWritten = <String>[];
  for (final source in _browserSources) {
    final files = FileSystemEntity.isDirectorySync(source)
        ? Directory(source)
              .listSync(recursive: true)
              .whereType<File>()
              .where((file) => file.path.endsWith('.js'))
        : [File(source)];
    for (final file in files) {
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (_commentLine.hasMatch(lines[i])) continue;
        final code = lines[i].replaceFirst(_trailingComment, '');
        for (final match in _routeName.allMatches(code)) {
          routeNames.add(match.group(1)!);
        }
        if (_apiPath.hasMatch(code)) handWritten.add('${file.path}:${i + 1}');
      }
    }
  }
  return (routeNames: routeNames, handWrittenPaths: handWritten);
}
