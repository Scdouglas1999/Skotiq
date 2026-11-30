// The builder's system prompt names node fields and values for the model to
// write. Each one must be a field the sequence reader reads and a value its
// codec accepts, and each worked example must read back with the values it
// spells out: a name the reader does not know is silently dropped, and the
// node takes its default.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/services.dart';

const _profile = EquipmentProfileModel(
  id: 1,
  name: 'Test Rig',
  focalLength: 400,
  aperture: 80,
  focalRatio: 5.0,
  filterNames: ['Ha', 'OIII'],
);

String _prompt() => const SystemPromptBuilder().build(
  const ConversationalBuilderContext(profile: _profile),
);

/// The `### `Type`` sections of the schema, with their "Fields:" line.
Map<String, String> _schemaFields(String prompt) {
  final out = <String, String>{};
  final schema = prompt.substring(
    prompt.indexOf('## Available nodeType values'),
    prompt.indexOf('# Examples'),
  );
  final section = RegExp(r'### `(\w+)`\n.*\n(?:Fields: (.*)\n)?');
  for (final m in section.allMatches(schema)) {
    out[m.group(1)!] = m.group(2) ?? '';
  }
  return out;
}

List<Map<String, dynamic>> _examples(String prompt) => [
  for (final m in RegExp(r'```json\n([\s\S]*?)\n```').allMatches(prompt))
    jsonDecode(m.group(1)!) as Map<String, dynamic>,
];

void main() {
  test('every listed node type is a node kind', () {
    for (final type in _schemaFields(_prompt()).keys) {
      expect(NodeKind.forDocumentName(type), isNotNull, reason: type);
    }
  });

  test('every listed field is one the node reads', () {
    for (final MapEntry(key: type, value: line) in _schemaFields(
      _prompt(),
    ).entries) {
      final kind = NodeKind.forDocumentName(type)!;
      final keys = {for (final f in kind.fields) f.key};
      final named = RegExp(
        r'`(\w+)`',
      ).allMatches(line.replaceAll(RegExp(r'\{[^}]*\}'), ''));
      for (final m in named) {
        expect(keys, contains(m.group(1)), reason: '$type field');
      }
    }
  });

  test('every listed value is one the field reads', () {
    final unread = <String>[];
    for (final MapEntry(key: type, value: line) in _schemaFields(
      _prompt(),
    ).entries) {
      final kind = NodeKind.forDocumentName(type)!;
      final choice = RegExp(r'`(\w+)` \(((?:\w+\|)+\w+)');
      for (final m in choice.allMatches(line)) {
        final field = kind.fields.firstWhere((f) => f.key == m.group(1));
        for (final value in m.group(2)!.split('|')) {
          if (field.codec.decode(value, NodeStore.document) == null) {
            unread.add('$type.${field.key} = $value');
          }
        }
      }
    }
    expect(unread, isEmpty);
  });

  test('a Smart Exposure plan names the keys a plan is read from', () {
    final line = _schemaFields(_prompt())['SmartExposure']!;
    final plan = RegExp(r'\{([^}]*)\}').firstMatch(line)!.group(1)!;
    final planKeys = const FilterPlan().toJson().keys.toSet();
    for (final key in plan.split(',').map((k) => k.trim())) {
      expect(planKeys, contains(key));
    }
  });

  test('the worked examples read back with the values they spell out', () {
    final service = SequenceFileService();
    final sequences = _examples(_prompt()).map(service.parseFromMap).toList();
    expect(sequences, hasLength(2));

    final exposure = sequences[0].nodes.values.whereType<ExposureNode>().single;
    expect(exposure.filter, 'L');
    expect(exposure.durationSecs, 60.0);
    expect(exposure.count, 30);
    expect(exposure.ditherEvery, 3);

    final smart = sequences[1].nodes.values
        .whereType<SmartExposureNode>()
        .single;
    expect([for (final p in smart.plans) p.filterName], ['Ha', 'OIII']);
    expect([for (final p in smart.plans) p.count], [18, 18]);
    expect([for (final p in smart.plans) p.durationSecs], [300.0, 300.0]);
    expect([for (final p in smart.plans) p.ditherEvery], [3, 3]);
  });
}
