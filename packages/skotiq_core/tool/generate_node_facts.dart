/// Writes `lib/src/models/sequence/sequence_models/native_step_facts.g.dart`
/// from the native sequencer's step kinds as pinned in
/// `test_fixtures/node_facts/node_types.json`. From `packages/skotiq_core`:
///
///     dart run tool/generate_node_facts.dart
///
/// `--check` writes nothing and exits 1 when the file is stale.
library;

import 'dart:convert';
import 'dart:io';

import 'src/fixture_codegen.dart';

const String kFixturePath = '../../test_fixtures/node_facts/node_types.json';
const String kGeneratedPath =
    'lib/src/models/sequence/sequence_models/native_step_facts.g.dart';

String generateNodeFacts(String fixtureJson) {
  final fixture = jsonDecode(fixtureJson) as Map<String, dynamic>;
  final defaults = fixture['defaults'] as Map<String, dynamic>;
  final out = StringBuffer()
    ..writeln('// GENERATED from test_fixtures/node_facts/node_types.json')
    ..writeln('// by tool/generate_node_facts.dart. Do not edit: change the')
    ..writeln('// sequencer (node_type_facts.rs) and regenerate.')
    ..writeln()
    ..writeln('// dart format off')
    ..writeln()
    ..writeln("part of '../sequence_models.dart';")
    ..writeln()
    ..writeln(
      '/// How long a Run Script step with no timeout of its own may run.',
    )
    ..writeln(
      'const int nativeScriptTimeoutSecs = ${defaults['scriptTimeoutSecs']};',
    )
    ..writeln()
    ..writeln('/// How long a Plugin step with no timeout of its own waits for')
    ..writeln('/// its plugin.')
    ..writeln(
      'const int nativePluginTimeoutSecs = ${defaults['pluginTimeoutSecs']};',
    )
    ..writeln()
    ..writeln("/// The native sequencer's step kinds, by wire name.")
    ..writeln('const Map<String, NativeStepFacts> nativeStepFacts = {');
  for (final kind in (fixture['kinds'] as List).cast<Map<String, dynamic>>()) {
    out
      ..writeln('  ${dartString(kind['wireName'] as String)}: NativeStepFacts(')
      ..writeln(
        '    displayName: ${dartString(kind['displayName'] as String)},',
      )
      ..writeln('    container: ${kind['container']},')
      ..writeln('    takesFrames: ${kind['takesFrames']},')
      ..writeln('  ),');
  }
  out.writeln('};');
  return out.toString();
}

void main(List<String> args) {
  final expected = generateNodeFacts(File(kFixturePath).readAsStringSync());
  writeOrCheck(args, {kGeneratedPath: expected});
}
