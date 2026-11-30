// Generates the core device capability and status models from the FRB types.
//
// Run from packages/skotiq_core after FRB codegen:
//   dart run tool/generate_device_models.dart
//
// Reads the FRB classes the models mirror (field list, order, types and docs)
// and `device_models_spec.dart` (where a core model differs), and writes, for
// each family, the model classes with `fromJson`/`toJson`
// (`lib/src/models/backend/<family>.g.dart`) and the bridge mappers
// (`lib/src/models/backend/<family>_bridge.g.dart`). `--check` writes nothing
// and exits 1 when any of them is out of date.

import 'dart:io';

import 'device_models_spec.dart';

const kBridgeSourceDir = '../skotiq_bridge/lib/src';
const kModelDir = 'lib/src/models/backend';

/// The core enums the models carry; they cross JSON as their `name`.
const _enums = {'TrackingRate', 'PierSide', 'CameraState', 'ShutterStatus'};

/// The function that maps each FRB enum to its core twin.
const _bridgeEnumMappers = {
  'TrackingRate': 'trackingRateFromBridge',
  'PierSide': 'pierSideFromBridge',
  'CameraState': 'cameraStateFromBridge',
};

class FrbField {
  FrbField(this.type, this.name, this.doc);
  final String type;
  final String name;
  final List<String> doc;
}

/// The fields of FRB class [className] in [source], in declaration order.
List<FrbField> readFrbFields(String source, String className) {
  final start = source.indexOf('class $className {');
  if (start < 0) throw StateError('no FRB class $className');
  final end = source.indexOf('const $className({', start);
  if (end < 0) throw StateError('no FRB constructor for $className');
  final fields = <FrbField>[];
  var doc = <String>[];
  for (final raw in source.substring(start, end).split('\n').skip(1)) {
    final line = raw.trim();
    if (line.startsWith('///')) {
      doc.add(line);
      continue;
    }
    final match = RegExp(r'^final (.+) (\w+);$').firstMatch(line);
    if (match != null) {
      fields.add(FrbField(match[1]!, match[2]!, doc));
    }
    doc = [];
  }
  return fields;
}

class _Field {
  _Field(this.frb, this.spec);
  final FrbField frb;
  final FieldSpec spec;

  String get name => frb.name;
  String get frbType => frb.type;
  String get type => spec.type ?? _coreType(frbType);
  bool get nullable => type.endsWith('?');
  String get base => nullable ? type.substring(0, type.length - 1) : type;
}

String _coreType(String frbType) => switch (frbType) {
  'Int32List' => 'List<int>',
  'Uint32List' => 'List<int>',
  'Float64List' => 'List<double>',
  _ => frbType,
};

List<String> _docLines(String text, String indent) {
  final lines = <String>[];
  var line = '$indent///';
  for (final word in text.split(' ')) {
    if (line.length + 1 + word.length > 80 && line != '$indent///') {
      lines.add(line);
      line = '$indent///';
    }
    line = '$line $word';
  }
  lines.add(line);
  return lines;
}

String _ctorParam(ModelSpec model, _Field f) {
  final spec = f.spec;
  if (spec.ctorDefault != null) {
    return 'this.${f.name} = ${spec.ctorDefault}';
  }
  final required =
      spec.required ??
      switch (model.style) {
        CtorStyle.required => !f.nullable,
        CtorStyle.defaults => !f.nullable && _typeDefault(f) == null,
      };
  if (required) return 'required this.${f.name}';
  if (!f.nullable && model.style == CtorStyle.defaults) {
    return 'this.${f.name} = ${_typeDefault(f)}';
  }
  return 'this.${f.name}';
}

String? _typeDefault(_Field f) {
  if (f.base == 'bool') return 'false';
  if (f.base.startsWith('List<')) return 'const []';
  return null;
}

String _fromJson(_Field f) {
  final custom = f.spec.fromJson;
  if (custom != null) return custom;
  final key = "json['${f.name}']";
  String fallback() =>
      f.nullable ? '' : ' ?? ${f.spec.jsonDefault ?? _jsonTypeDefault(f)}';
  return switch (f.base) {
    'bool' => '$key as bool?${fallback()}',
    'int' => '$key as int?${fallback()}',
    'double' => '($key as num?)?.toDouble()${fallback()}',
    'String' => '$key as String?${fallback()}',
    final list when list.startsWith('List<') =>
      '($key as List? ?? []).cast<${list.substring(5, list.length - 1)}>()',
    _ => throw StateError(
      'no JSON reader for ${f.name} (${f.type}); give the spec one',
    ),
  };
}

String _jsonTypeDefault(_Field f) => switch (f.base) {
  'bool' => 'false',
  'int' => '0',
  'double' => '0.0',
  'String' => "''",
  _ => throw StateError('no JSON default for ${f.name} (${f.type})'),
};

String _toJson(_Field f) {
  final custom = f.spec.toJson;
  if (custom != null) return custom;
  if (_enums.contains(f.base)) {
    return f.nullable ? '${f.name}?.name' : '${f.name}.name';
  }
  final element = _listElement(f.base);
  if (element != null && _enums.contains(element)) {
    return '${f.name}.map((e) => e.name).toList()';
  }
  return f.name;
}

String? _listElement(String type) =>
    type.startsWith('List<') ? type.substring(5, type.length - 1) : null;

String _fromBridge(_Field f) {
  final custom = f.spec.fromBridge;
  if (custom != null) return custom;
  final value = 'b.${f.name}';
  final frbNullable = f.frbType.endsWith('?');
  final frbBase = frbNullable
      ? f.frbType.substring(0, f.frbType.length - 1)
      : f.frbType;
  final mapper = _bridgeEnumMappers[frbBase];
  if (mapper != null) {
    return frbNullable
        ? '$value == null ? null : $mapper($value!)'
        : '$mapper($value)';
  }
  final element = _listElement(frbBase);
  if (element != null && _bridgeEnumMappers.containsKey(element)) {
    return '$value.map(${_bridgeEnumMappers[element]}).toList()';
  }
  if (frbBase != _coreType(frbBase)) return '$value.toList()';
  if (frbNullable && !f.nullable) {
    throw StateError('${f.name} is nullable in FRB; give the spec a mapping');
  }
  return value;
}

List<_Field> _fields(ModelSpec model, String frbSource) {
  final frb = readFrbFields(frbSource, model.name);
  final names = {for (final f in frb) f.name};
  for (final name in [...model.fields.keys, ...model.mixinFields]) {
    if (!names.contains(name)) {
      throw StateError('${model.name}.$name is not an FRB field');
    }
  }
  return [
    for (final f in frb) _Field(f, model.fields[f.name] ?? const FieldSpec()),
  ];
}

List<_Field> _jsonOrdered(ModelSpec model, List<_Field> fields) {
  final order = model.jsonOrder;
  if (order == null) return fields;
  final byName = {for (final f in fields) f.name: f};
  if (order.length != fields.length || !order.every(byName.containsKey)) {
    throw StateError('${model.name}.jsonOrder must list every field once');
  }
  return [for (final name in order) byName[name]!];
}

String _header(String partOf) =>
    '''
// GENERATED by tool/generate_device_models.dart from the FRB types and
// tool/device_models_spec.dart. Do not edit: change the Rust struct or the
// spec and regenerate.

// dart format off
// ignore_for_file: type=lint

part of '$partOf';
''';

String generateModels(Family family, String Function(String file) readFrb) {
  final out = StringBuffer(_header('${family.file}.dart'));
  for (final model in kDeviceModels.where((m) => m.family == family)) {
    final fields = _fields(model, readFrb(model.frbFile));
    out
      ..writeln()
      ..writeAll(_docLines(model.doc, ''), '\n')
      ..writeln()
      ..writeln(
        'class ${model.name}'
        '${model.mixin == null ? '' : ' with ${model.mixin}'} {',
      );
    var gapBefore = true;
    for (final f in fields) {
      final doc = f.spec.doc == null
          ? [for (final line in f.frb.doc) '  $line']
          : _docLines(f.spec.doc!, '  ');
      if (doc.isNotEmpty && !gapBefore) out.writeln();
      if (doc.isNotEmpty) out.writeAll(doc.map((l) => '$l\n'));
      if (model.mixinFields.contains(f.name)) out.writeln('  @override');
      out.writeln('  final ${f.type} ${f.name};');
      if (doc.isNotEmpty) out.writeln();
      gapBefore = doc.isNotEmpty;
    }
    if (!gapBefore) out.writeln();
    out.writeln('  const ${model.name}({');
    for (final f in fields) {
      out.writeln('    ${_ctorParam(model, f)},');
    }
    out
      ..writeln('  });')
      ..writeln()
      ..writeln(
        '  factory ${model.name}.fromJson(Map<String, dynamic> json) => '
        '${model.name}(',
      );
    for (final f in fields) {
      out.writeln('    ${f.name}: ${_fromJson(f)},');
    }
    out
      ..writeln('  );')
      ..writeln()
      ..writeln('  Map<String, dynamic> toJson() => {');
    for (final f in _jsonOrdered(model, fields)) {
      out.writeln("    '${f.name}': ${_toJson(f)},");
    }
    out
      ..writeln('  };')
      ..writeln('}');
  }
  return out.toString();
}

String generateBridgeMappers(
  Family family,
  String Function(String file) readFrb,
) {
  final out = StringBuffer(_header('${family.file}_bridge.dart'));
  for (final model in kDeviceModels.where((m) => m.family == family)) {
    final fields = _fields(model, readFrb(model.frbFile));
    final function =
        '${model.name[0].toLowerCase()}${model.name.substring(1)}FromBridge';
    out
      ..writeln()
      ..writeln('${model.name} $function(bridge.${model.name} b) =>')
      ..writeln('    ${model.name}(');
    for (final f in fields) {
      out.writeln('      ${f.name}: ${_fromBridge(f)},');
    }
    out.writeln('    );');
  }
  return out.toString();
}

String _readFrb(String file) =>
    File('$kBridgeSourceDir/$file').readAsStringSync();

/// Every generated file and what it should hold.
Map<String, String> generateAll() => {
  for (final family in Family.values) ...{
    '$kModelDir/${family.file}.g.dart': generateModels(family, _readFrb),
    '$kModelDir/${family.file}_bridge.g.dart': generateBridgeMappers(
      family,
      _readFrb,
    ),
  },
};

void main(List<String> args) {
  final check = args.contains('--check');
  for (final MapEntry(key: path, value: content) in generateAll().entries) {
    final file = File(path);
    final current = file.existsSync() ? file.readAsStringSync() : null;
    if (current == content) continue;
    if (check) {
      stderr.writeln('$path is stale; run tool/generate_device_models.dart.');
      exitCode = 1;
    } else {
      file.writeAsStringSync(content);
      stdout.writeln('Wrote $path');
    }
  }
}
