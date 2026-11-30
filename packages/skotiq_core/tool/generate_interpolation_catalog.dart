/// Writes `lib/src/models/sequence/interpolation_variables.g.dart` from the
/// sequencer's variable catalog as pinned in
/// `test_fixtures/interpolation_catalog/catalog.json`. From
/// `packages/skotiq_core`:
///
///     dart run tool/generate_interpolation_catalog.dart
///
/// `--check` writes nothing and exits 1 when the file is stale.
library;

import 'dart:convert';
import 'dart:io';

const String kFixturePath =
    '../../test_fixtures/interpolation_catalog/catalog.json';
const String kGeneratedPath =
    'lib/src/models/sequence/interpolation_variables.g.dart';

String _literal(String value) {
  final escaped = value
      .replaceAll(r'\', r'\\')
      .replaceAll("'", r"\'")
      .replaceAll(r'$', r'\$');
  return "'$escaped'";
}

String generateInterpolationCatalog(String fixtureJson) {
  final fixture = jsonDecode(fixtureJson) as Map<String, dynamic>;
  final out = StringBuffer()
    ..writeln(
      '// GENERATED from test_fixtures/interpolation_catalog/catalog.json',
    )
    ..writeln(
      '// by tool/generate_interpolation_catalog.dart. Do not edit: change',
    )
    ..writeln(
      '// the sequencer catalog (expressions/catalog.rs) and regenerate.',
    )
    ..writeln()
    ..writeln('// dart format off')
    ..writeln()
    ..writeln("part of 'interpolation_catalog.dart';")
    ..writeln()
    ..writeln('/// The variable catalog, entry for entry as the sequencer\'s.')
    ..writeln('const List<InterpolationVariable> interpolationCatalog = [');
  for (final entry
      in (fixture['variables'] as List).cast<Map<String, dynamic>>()) {
    out
      ..writeln('  InterpolationVariable(')
      ..writeln('    name: ${_literal(entry['name'] as String)},')
      ..writeln('    description: ${_literal(entry['description'] as String)},')
      ..writeln('    group: InterpolationVariableGroup.${entry['group']},')
      ..writeln('    example: ${_literal(entry['example'] as String)},')
      ..writeln('    supportsFormat: ${entry['supportsFormat']},')
      ..writeln('  ),');
  }
  out.writeln('];');
  return out.toString();
}

void main(List<String> args) {
  final expected = generateInterpolationCatalog(
    File(kFixturePath).readAsStringSync(),
  );
  if (args.contains('--check')) {
    final file = File(kGeneratedPath);
    if (!file.existsSync() || file.readAsStringSync() != expected) {
      stderr.writeln('$kGeneratedPath is stale; run without --check.');
      exitCode = 1;
    }
    return;
  }
  File(kGeneratedPath).writeAsStringSync(expected);
}
