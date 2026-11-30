// The app's step-kind facts are the sequencer's:
// test_fixtures/node_facts/node_types.json is written from `NodeType`
// (sequencer/src/node_type_facts.rs), native_step_facts.g.dart is generated
// from it by tool/generate_node_facts.dart.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/services.dart';

import '../../harness/fixture.dart';

void main() {
  final pinned = fixture('node_facts/node_types.json') as Map<String, dynamic>;

  test('the table holds every native step kind as the sequencer states it', () {
    final native = {
      for (final kind in (pinned['kinds'] as List).cast<Map<String, dynamic>>())
        kind['wireName']: (
          kind['displayName'],
          kind['container'],
          kind['takesFrames'],
        ),
    };
    final app = {
      for (final MapEntry(:key, :value) in nativeStepFacts.entries)
        key: (value.displayName, value.container, value.takesFrames),
    };
    expect(app, native);
    final defaults = pinned['defaults'] as Map<String, dynamic>;
    expect(nativeScriptTimeoutSecs, defaults['scriptTimeoutSecs']);
    expect(nativePluginTimeoutSecs, defaults['pluginTimeoutSecs']);
  });

  test('a node type holds steps where the run descends into them', () {
    for (final kind in NodeKind.all) {
      final native = kind.native;
      if (native == null) continue;
      expect(kind.isContainer, native.container, reason: kind.wireName);
    }
  });

  test("a step needs the devices the run's start check asks for", () {
    TestWidgetsFlutterBinding.ensureInitialized();
    final reader = NativePlanReader(SequenceFileService());
    final cases = (fixture('node_facts/required_devices.json') as List)
        .cast<Map<String, dynamic>>();
    var compared = 0;
    for (final entry in cases) {
      final wire = (entry['node'] as Map).cast<String, dynamic>();
      // The app's Autofocus step carries no filter of its own.
      if (wire['type'] == 'Autofocus' && wire['filter'] != null) continue;
      final plan = jsonEncode({
        'id': 'plan',
        'name': 'Plan',
        'nodes': [
          {
            'id': 'step',
            'name': 'Step',
            'node_type': wire,
            'enabled': true,
            'children': <String>[],
          },
        ],
        'root_node_id': 'step',
      });
      final node = reader.read(plan, now: DateTime.utc(2026)).nodes['step']!;
      if (node is PluginInstructionNode) continue;
      final devices = (entry['devices'] as List).cast<String>().toSet();
      expect(
        {for (final device in node.requiredDevices) device.name},
        devices,
        reason: jsonEncode(wire),
      );
      compared++;
    }
    expect(compared, greaterThan(30));
  });
}
