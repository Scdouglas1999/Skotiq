// The app's step-kind facts are the sequencer's:
// test_fixtures/node_facts/node_types.json is written from `NodeType`
// (sequencer/src/node_type_facts.rs), native_step_facts.g.dart is generated
// from it by tool/generate_node_facts.dart.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';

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
}
