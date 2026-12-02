/// Writes the Dart copies of the native tables that `test_fixtures/` pins:
/// recovery causes, likely causes, meridian flip steps, Darkroom pass report
/// kinds, the sky atlas HEALPix order and the labels a frame with no filter or
/// no target is filed under. The native tests write the fixtures;
/// this tool writes one `.g.dart` library per table. From
/// `packages/skotiq_core` (the hub's copy of the atlas order included):
///
///     dart run tool/generate_wire_tables.dart
///
/// `--check` writes nothing and exits 1 when a file is stale.
library;

import 'dart:convert';
import 'dart:io';

import 'src/fixture_codegen.dart';

const String kFixtureRoot = '../../test_fixtures';

/// One generated table: the fixture it reads, the library it writes, the
/// native source a change starts in, and how the fixture becomes Dart.
class WireTable {
  const WireTable({
    required this.fixture,
    required this.output,
    required this.nativeSource,
    required this.body,
  });

  /// Relative to `test_fixtures/`.
  final String fixture;

  /// Relative to `packages/skotiq_core`.
  final String output;
  final String nativeSource;
  final void Function(Object? fixture, StringBuffer out) body;

  String generate(String fixtureJson) {
    final out = StringBuffer()
      ..writeln('// GENERATED from test_fixtures/$fixture')
      ..writeln('// by tool/generate_wire_tables.dart. Do not edit: change')
      ..writeln('// $nativeSource and regenerate.')
      ..writeln()
      ..writeln('// dart format off')
      ..writeln();
    body(jsonDecode(fixtureJson), out);
    return out.toString();
  }
}

void _recoveryCauses(Object? fixture, StringBuffer out) {
  final rows = (fixture as List).cast<Map<String, dynamic>>();
  out
    ..writeln(
      '/// The label of each recovery cause without a payload, by kind.',
    )
    ..writeln('const Map<String, String> recoveryCauseLabels = {');
  for (final row in rows) {
    // A cause with a payload is a sample row: its label is the payload.
    if (row['cause'] is! String) continue;
    out.writeln(
      '  ${dartString(row['kind'] as String)}: '
      '${dartString(row['label'] as String)},',
    );
  }
  out
    ..writeln('};')
    ..writeln()
    ..writeln('/// The snake_case key analytics and the recovery history store')
    ..writeln('/// for each recovery cause, by kind.')
    ..writeln('const Map<String, String> recoveryCauseWireKeys = {');
  for (final row in rows) {
    out.writeln(
      '  ${dartString(row['kind'] as String)}: '
      '${dartString(row['wireKey'] as String)},',
    );
  }
  out.writeln('};');
}

void _likelyCauses(Object? fixture, StringBuffer out) {
  final labels = (fixture as List).cast<String>();
  out
    ..writeln("/// Why the sequencer thinks a frame was rejected. [label] is")
    ..writeln('/// what `frame_forensics.likely_cause` stores and the')
    ..writeln('/// FrameRejected event carries.')
    ..writeln('enum LikelyCause {');
  for (final label in labels) {
    out.writeln('  ${dartName(label)}(${dartString(label)}),');
  }
  out
    ..writeln('  ;')
    ..writeln()
    ..writeln('  const LikelyCause(this.label);')
    ..writeln()
    ..writeln('  final String label;')
    ..writeln('}');
}

void _flipSteps(Object? fixture, StringBuffer out) {
  final words = (fixture as Map).cast<String, String>();
  out
    ..writeln('/// A step of a meridian flip. [wire] is the native step name,')
    ..writeln("/// [displayName] the step's words on both sides.")
    ..writeln('enum FlipStep {');
  for (final MapEntry(key: wire, value: label) in words.entries) {
    out.writeln(
      '  ${dartName(wire)}(${dartString(wire)}, ${dartString(label)}),',
    );
  }
  out
    ..writeln('  ;')
    ..writeln()
    ..writeln('  const FlipStep(this.wire, this.displayName);')
    ..writeln()
    ..writeln('  final String wire;')
    ..writeln('  final String displayName;')
    ..writeln('}');
}

void _passKinds(Object? fixture, StringBuffer out) {
  final words = (fixture as List).cast<String>();
  out
    ..writeln('/// The report kinds the native integration makes, as the pass')
    ..writeln('/// log stores them.')
    ..writeln('abstract final class NativePassKinds {');
  for (final word in words) {
    out.writeln('  static const ${dartName(word)} = ${dartString(word)};');
  }
  out.writeln('}');
}

void _atlasOrder(Object? fixture, StringBuffer out) {
  final order = (fixture as Map)['healpixOrder'] as int;
  out
    ..writeln('/// HEALPix order the atlas tiling is built at. Stored on every')
    ..writeln('/// tile and fold row, so a later order change is detected')
    ..writeln('/// rather than mis-addressing the tiles already stored.')
    ..writeln('const int skyAtlasHealpixOrder = $order;');
}

void _frameNamingLabels(Object? fixture, StringBuffer out) {
  final table = fixture as Map<String, dynamic>;
  final byType = (table['no_target_label'] as Map).cast<String, String>();
  out
    ..writeln('/// The folder or name part of a frame taken with no filter.')
    ..writeln(
      'const String frameNamingNoFilterLabel = '
      '${dartString(table['no_filter_label'] as String)};',
    )
    ..writeln()
    ..writeln('/// The target part of a frame taken with no target, by its')
    ..writeln('/// IMAGETYP spelling.')
    ..writeln('const Map<String, String> frameNamingNoTargetLabels = {');
  for (final MapEntry(key: type, value: label) in byType.entries) {
    out.writeln('  ${dartString(type)}: ${dartString(label)},');
  }
  out.writeln('};');
}

const List<WireTable> wireTables = [
  WireTable(
    fixture: 'recovery_causes.json',
    output: 'lib/src/models/sequencer/recovery_cause_table.g.dart',
    nativeSource: 'RecoveryCause (sequencer/src/recovery/policy.rs)',
    body: _recoveryCauses,
  ),
  WireTable(
    fixture: 'wire_words/likely_causes.json',
    output: 'lib/src/models/forensics/likely_cause.g.dart',
    nativeSource: 'LikelyCause (sequencer/src/quality/forensics.rs)',
    body: _likelyCauses,
  ),
  WireTable(
    fixture: 'wire_words/flip_step_words.json',
    output: 'lib/src/models/flip_step.g.dart',
    nativeSource: 'FlipStep (sequencer/src/meridian_events.rs)',
    body: _flipSteps,
  ),
  WireTable(
    fixture: 'wire_words/pass_kinds.json',
    output: 'lib/src/services/darkroom_pass/native_pass_kinds.g.dart',
    nativeSource: 'PassKind (processing/src/post_session/telemetry.rs)',
    body: _passKinds,
  ),
  WireTable(
    fixture: 'sky_atlas/order.json',
    output: 'lib/src/database/tables/sky_atlas_order.g.dart',
    nativeSource: 'ATLAS_HEALPIX_ORDER (imaging/src/sky_atlas.rs)',
    body: _atlasOrder,
  ),
  WireTable(
    fixture: 'sky_atlas/order.json',
    output: '../../server/skotiq_hub/lib/src/tiles/sky_atlas_order.g.dart',
    nativeSource: 'ATLAS_HEALPIX_ORDER (imaging/src/sky_atlas.rs)',
    body: _atlasOrder,
  ),
  WireTable(
    fixture: 'frame_naming/run_tokens.json',
    output: 'lib/src/models/imaging/frame_naming_labels.g.dart',
    nativeSource:
        'NO_FILTER_LABEL, NO_TARGET_LABEL (sequencer/src/expressions/resolver.rs)',
    body: _frameNamingLabels,
  ),
];

/// Every generated library, path -> content.
Map<String, String> generateWireTables() => {
  for (final table in wireTables)
    table.output: table.generate(
      File('$kFixtureRoot/${table.fixture}').readAsStringSync(),
    ),
};

void main(List<String> args) => writeOrCheck(args, generateWireTables());
