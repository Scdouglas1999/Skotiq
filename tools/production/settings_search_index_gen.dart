// Writes the Settings search index from the settings row catalog.
//
// Every row title, description, heading and input label a Settings page shows
// is declared once in skotiq_core's settings row catalog and rendered from
// there, so the index is a plain read of it. Translated entries are resolved
// to English through the app's translation table, and Help also lists the
// guided tours from their one declaration.
//
// USAGE
//   dart run tools/production/settings_search_index_gen.dart          # write
//   dart run tools/production/settings_search_index_gen.dart --check  # verify
//
// The hand-written `keywords` of each section in settings_catalog.dart stay:
// they carry synonyms no page shows ("dark mode" for Appearance).
import 'dart:convert';
import 'dart:io';

// The catalog imports nothing, so it loads by path where tools/ was never
// resolved, like every file this tool imports.
// ignore: avoid_relative_lib_imports
import '../../packages/skotiq_core/lib/src/settings/settings_rows.dart';
import 'src/cli.dart';

const _generatedPath =
    'packages/skotiq_app/lib/screens/settings/settings_search_index.g.dart';
const _translationsPath =
    'packages/skotiq_app/lib/localization/skotiq_localizations/translations.dart';
const _toursPath = 'packages/skotiq_app/lib/tours/tour.dart';

/// The section whose page lists every tour of `Tour.workflows`.
const _toursSection = 'help';

Future<void> main(List<String> args) async {
  final checkOnly = args.contains('--check');
  final repoRoot = findRepoRoot();
  if (repoRoot == null) {
    stderr.writeln('error: could not locate repo root (no melos.yaml found)');
    exit(2);
  }

  final raw = _generate(repoRoot);
  final generated = await _formatted(repoRoot, raw);
  final target = File('$repoRoot/$_generatedPath');

  if (!checkOnly) {
    target.writeAsStringSync(generated);
    // Counted in the unformatted source, where every term of the first map
    // sits on its own line.
    final terms = RegExp(r"^\s{4}'", multiLine: true)
        .allMatches(raw.substring(0, raw.indexOf('kSettingsSearchPhoneTerms')))
        .length;
    stdout.writeln('wrote $_generatedPath ($terms search terms)');
    return;
  }

  final existing = target.existsSync() ? target.readAsStringSync() : '';
  if (existing == generated) {
    stdout.writeln('settings search index is up to date');
    return;
  }
  stderr.writeln(
    'error: $_generatedPath is stale.\n'
    'The settings row catalog changed without regenerating the search index, '
    'so the Settings search box no longer matches what the pages show.\n'
    'Fix: dart run tools/production/settings_search_index_gen.dart',
  );
  exit(1);
}

/// [source] as `dart format` writes it for the generated file's own package,
/// so the package's format gate passes over the generated file too.
Future<String> _formatted(String repoRoot, String source) async {
  final process = await Process.start(Platform.resolvedExecutable, [
    'format',
    '--stdin-name',
    _generatedPath,
  ], workingDirectory: repoRoot);
  process.stdin.write(source);
  await process.stdin.close();
  final out = await process.stdout.transform(utf8.decoder).join();
  final err = await process.stderr.transform(utf8.decoder).join();
  if (await process.exitCode != 0) {
    stderr.writeln('error: dart format rejected the generated index:\n$err');
    exit(2);
  }
  return out;
}

/// The English translation table, so translated catalog entries resolve to
/// the string a user reads.
Map<String, String> _englishStrings(String translationsSource) {
  final start = translationsSource.indexOf("'en':");
  if (start < 0) return const {};
  // The 'es' block follows; stop there so Spanish strings do not leak into the
  // index and make an English query match a Spanish-only term.
  var end = translationsSource.indexOf("'es':", start);
  if (end < 0) end = translationsSource.length;
  final block = translationsSource.substring(start, end);
  final entry = RegExp(r"'([A-Za-z0-9_]+)'\s*:\s*'((?:[^'\\]|\\.)*)'");
  final result = <String, String>{};
  for (final m in entry.allMatches(block)) {
    result.putIfAbsent(m.group(1)!, () => _unescaped(m.group(2)!));
  }
  return result;
}

/// The text of a single-quoted Dart literal's [body].
String _unescaped(String body) {
  final text = StringBuffer();
  for (var i = 0; i < body.length; i++) {
    final c = body[i];
    if (c != r'\' || i + 1 == body.length) {
      text.write(c);
      continue;
    }
    final next = body[++i];
    switch (next) {
      case 'n':
        text.write('\n');
      case 't':
        text.write('\t');
      case 'u':
        final braced = body.startsWith('{', i + 1);
        final end = braced ? body.indexOf('}', i) : i + 5;
        final hex = body.substring(braced ? i + 2 : i + 1, end);
        text.writeCharCode(int.parse(hex, radix: 16));
        i = braced ? end : end - 1;
      default:
        text.write(next);
    }
  }
  return text.toString();
}

/// The guided tours, read from their one declaration in [_toursPath].
///
/// Settings > Help lists them from that data, so their titles are not in the
/// row catalog.
class _Tours {
  _Tours(this.titles, this.workflows);

  /// Tour enum value name -> its title.
  final Map<String, String> titles;

  /// The tours `Tour.workflows` lists, in order.
  final List<String> workflows;

  static _Tours parse(String source) {
    final titles = <String, String>{};
    final enumBody = RegExp(
      r'enum Tour \{(.*?)\n  const Tour\(',
      dotAll: true,
    ).firstMatch(source)?.group(1);
    if (enumBody == null) {
      stderr.writeln('error: could not read the Tour enum in $_toursPath');
      exit(2);
    }
    for (final m in RegExp(
      r"^  (\w+)\(\s*'[^']*',\s*title:\s*'((?:[^'\\]|\\.)*)'",
      multiLine: true,
    ).allMatches(enumBody)) {
      titles[m.group(1)!] = m.group(2)!;
    }
    final list = RegExp(
      r'static const List<Tour> workflows = \[(.*?)\];',
      dotAll: true,
    ).firstMatch(source)?.group(1);
    final workflows = [
      for (final m in RegExp(r'\b(\w+)\b').allMatches(list ?? '')) m.group(1)!,
    ];
    final unknown = workflows.where((name) => !titles.containsKey(name));
    if (titles.isEmpty || workflows.isEmpty || unknown.isNotEmpty) {
      stderr.writeln(
        'error: could not read the tour titles in $_toursPath '
        '(${titles.length} titles, workflows $workflows)',
      );
      exit(2);
    }
    return _Tours(titles, workflows);
  }

  /// The titles of `Tour.workflows`, in order.
  List<String> get workflowTitles => [
    for (final name in workflows) titles[name]!,
  ];
}

/// [raw] as a search term, or null when it is not a useful, stable one.
String? _cleanTerm(String raw) {
  final text = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (text.length < 3) return null;
  // A title needs at least one word; bare punctuation or units are noise.
  if (!RegExp(r'[A-Za-z]{3}').hasMatch(text)) return null;
  return text;
}

/// Keeps only titles that are useful, stable search terms, sorted, each once.
List<String> _clean(Iterable<String> titles) {
  final seen = <String, String>{};
  for (final raw in titles) {
    final text = _cleanTerm(raw);
    if (text == null) continue;
    seen.putIfAbsent(text.toLowerCase(), () => text);
  }
  final result = seen.values.toList()
    ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  return result;
}

String _generate(String repoRoot) {
  final english = _englishStrings(
    File('$repoRoot/$_translationsPath').readAsStringSync(),
  );
  final tours = _Tours.parse(File('$repoRoot/$_toursPath').readAsStringSync());

  String shown(String text, {required bool isKey}) {
    if (!isKey) return text;
    final resolved = english[text];
    if (resolved == null) {
      stderr.writeln('error: no English translation for catalog key "$text"');
      exit(2);
    }
    return resolved;
  }

  final entries = <String, List<String>>{};
  final phoneEntries = <String, List<String>>{};
  final rowOf = <String, Map<String, String>>{};
  for (final key in kSettingsRowCatalog.keys.toList()..sort()) {
    final rawRowOf = <String, String>{};
    final found = <String>[if (key == _toursSection) ...tours.workflowTitles];
    final phoneFound = <String>[];
    for (final row in kSettingsRowCatalog[key]!) {
      if (!row.searchable) continue;
      final title = shown(row.title, isKey: row.titleIsKey);
      if (row.phoneOnly) {
        phoneFound.add(title);
        if (row.subtitle case final subtitle?) {
          phoneFound.add(shown(subtitle, isKey: row.subtitleIsKey));
        }
        continue;
      }
      found.add(title);
      final subtitle = row.subtitle;
      if (subtitle == null) continue;
      final description = shown(subtitle, isKey: row.subtitleIsKey);
      found.add(description);
      rawRowOf[description] = title;
    }
    final titles = _clean(found);
    if (titles.isNotEmpty) entries[key] = titles;
    final lowerTitles = {for (final title in titles) title.toLowerCase()};
    final phoneTitles = [
      for (final term in _clean(phoneFound))
        if (!lowerTitles.contains(term.toLowerCase())) term,
    ];
    if (phoneTitles.isNotEmpty) phoneEntries[key] = phoneTitles;
    final sectionRowOf = <String, String>{};
    for (final pair in rawRowOf.entries) {
      final description = _cleanTerm(pair.key);
      final title = _cleanTerm(pair.value);
      if (description == null || title == null) continue;
      if (description.toLowerCase() == title.toLowerCase()) continue;
      if (!titles.contains(description) || !titles.contains(title)) continue;
      sectionRowOf[description] = title;
    }
    if (sectionRowOf.isNotEmpty) {
      rowOf[key] = Map.fromEntries(
        sectionRowOf.entries.toList()
          ..sort((a, b) => a.key.toLowerCase().compareTo(b.key.toLowerCase())),
      );
    }
  }

  String quote(String term) =>
      "'${term.replaceAll(r'\', r'\\').replaceAll("'", r"\'")}'";

  final out = StringBuffer()
    ..writeln('// GENERATED FILE - DO NOT EDIT BY HAND.')
    ..writeln('//')
    ..writeln('// Regenerate with:')
    ..writeln('//   dart run tools/production/settings_search_index_gen.dart')
    ..writeln('//')
    ..writeln('// Source of truth is the settings row catalog in skotiq_core')
    ..writeln(
      '// (lib/src/settings/settings_rows.dart), which the pages render.',
    )
    ..writeln()
    ..writeln(
      '/// Settings section key -> the row titles that section renders.',
    )
    ..writeln('const Map<String, List<String>> kSettingsSearchTerms = {');
  for (final key in entries.keys) {
    out.writeln("  '$key': [");
    for (final term in entries[key]!) {
      out.writeln('    ${quote(term)},');
    }
    out.writeln('  ],');
  }
  out
    ..writeln('};')
    ..writeln()
    ..writeln(
      '/// Settings section key -> the row titles that section shows only in the',
    )
    ..writeln('/// phone app, which only the phone\'s search offers.')
    ..writeln('const Map<String, List<String>> kSettingsSearchPhoneTerms = {');
  for (final key in phoneEntries.keys) {
    out.writeln("  '$key': [");
    for (final term in phoneEntries[key]!) {
      out.writeln('    ${quote(term)},');
    }
    out.writeln('  ],');
  }
  out
    ..writeln('};')
    ..writeln()
    ..writeln(
      '/// Settings section key -> a term that is a row\'s description -> that',
    )
    ..writeln(
      '/// row\'s title. Lets a result list show a row once, under its name,',
    )
    ..writeln('/// whichever of the two the query matched.')
    ..writeln(
      'const Map<String, Map<String, String>> kSettingsSearchRowTitles = {',
    );
  for (final key in rowOf.keys) {
    out.writeln("  '$key': {");
    for (final pair in rowOf[key]!.entries) {
      out.writeln('    ${quote(pair.key)}:');
      out.writeln('        ${quote(pair.value)},');
    }
    out.writeln('  },');
  }
  out.writeln('};');
  return out.toString();
}
