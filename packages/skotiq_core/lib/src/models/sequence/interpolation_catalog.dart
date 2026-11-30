// The variables a `${...}` placeholder can name, for the variable picker and the
// notification renderer. The list (`interpolationCatalog`, in the part file) is
// generated from the sequencer's catalog
// (`native/skotiq_native/sequencer/src/expressions/catalog.rs`) as pinned in
// `test_fixtures/interpolation_catalog/catalog.json`, by
// `tool/generate_interpolation_catalog.dart`.

import 'package:flutter/foundation.dart';

part 'interpolation_variables.g.dart';

/// Top-level grouping for the variable picker UI.
enum InterpolationVariableGroup {
  target('Target'),
  filter('Filter'),
  frame('Frame'),
  session('Session'),
  time('Time'),
  moon('Moon'),
  weather('Weather'),
  observer('Observer'),
  equipment('Equipment'),
  exposure('Exposure');

  final String label;
  const InterpolationVariableGroup(this.label);
}

/// One row in the variable picker.
@immutable
class InterpolationVariable {
  /// The dotted name a user types inside `${...}`.
  final String name;

  /// One-line human-readable description.
  final String description;

  /// Group used to bucket the entry in the picker UI.
  final InterpolationVariableGroup group;

  /// Example value the variable resolves to (rendered next to the name in
  /// the picker so users see what to expect).
  final String example;

  /// Whether the variable accepts a numeric format spec (`.Nf` / `0N`).
  final bool supportsFormat;

  const InterpolationVariable({
    required this.name,
    required this.description,
    required this.group,
    required this.example,
    required this.supportsFormat,
  });

  /// Rendered placeholder, e.g. `${target.name}`. Used by the picker to
  /// insert the variable into the bound text field at the cursor.
  String get placeholder => '\${$name}';
}

/// Renders the `${name[:spec]}` placeholders of [template] in the grammar of
/// the sequencer's `expressions/parser.rs`: `$${` is a literal `${`, and a
/// spec is `0N` (zero-pad an integer) or `.Nf` (fixed-point).
///
/// It never fails: a `${` with no `}` renders the rest verbatim, a name
/// [valueOf] does not know renders as `${name?}`, and a spec that does not
/// apply to the value renders through [unformatted].
String renderInterpolation(
  String template, {
  required String? Function(String name) valueOf,
  required String Function(String value, String spec) unformatted,
}) {
  final buf = StringBuffer();
  var i = 0;
  while (i < template.length) {
    if (i + 2 < template.length &&
        template[i] == r'$' &&
        template[i + 1] == r'$' &&
        template[i + 2] == '{') {
      buf.write(r'${');
      i += 3;
      continue;
    }
    if (i + 1 < template.length &&
        template[i] == r'$' &&
        template[i + 1] == '{') {
      final end = template.indexOf('}', i + 2);
      if (end < 0) {
        buf.write(template.substring(i));
        return buf.toString();
      }
      final body = template.substring(i + 2, end).trim();
      final colonIdx = body.indexOf(':');
      final name = colonIdx < 0 ? body : body.substring(0, colonIdx).trim();
      final spec = colonIdx < 0 ? null : body.substring(colonIdx + 1).trim();
      final value = valueOf(name);
      if (value == null) {
        buf.write('\${$name?}');
      } else {
        buf.write(_applyFormatSpec(value, spec, unformatted));
      }
      i = end + 1;
      continue;
    }
    buf.write(template[i]);
    i += 1;
  }
  return buf.toString();
}

String _applyFormatSpec(
  String value,
  String? spec,
  String Function(String value, String spec) unformatted,
) {
  if (spec == null || spec.isEmpty) return value;
  final zeroPad = RegExp(r'^0(\d+)$').firstMatch(spec);
  if (zeroPad != null) {
    final width = int.parse(zeroPad.group(1)!);
    final asInt = int.tryParse(value);
    if (asInt != null) {
      return asInt.toString().padLeft(width, '0');
    }
  }
  final fixed = RegExp(r'^\.(\d+)f$').firstMatch(spec);
  if (fixed != null) {
    final precision = int.parse(fixed.group(1)!);
    final asDouble = double.tryParse(value);
    if (asDouble != null) {
      return asDouble.toStringAsFixed(precision);
    }
  }
  return unformatted(value, spec);
}

/// Picker preview: each placeholder renders as its catalog `example`, so the
/// user sees the shape of the result and spots a typo (`${name?}`) before the
/// sequence runs. A spec the example cannot take is shown as ` (:spec)`.
///
/// [catalog] defaults to the sequencer's expression catalog. A surface with a
/// different vocabulary (the live-stacking watermark, whose tokens are a flat
/// map owned by the broadcast service) passes its own, so the preview shows
/// what that surface will actually render rather than a sequencer example.
String previewInterpolation(
  String template, {
  List<InterpolationVariable> catalog = interpolationCatalog,
}) {
  final byName = {for (final v in catalog) v.name: v};
  return renderInterpolation(
    template,
    valueOf: (name) => byName[name]?.example,
    unformatted: (value, spec) => '$value (:$spec)',
  );
}
