// A plan loaded into the native sequencer over the API reads back into the
// app's nodes, so the Sequencer and Tonight show it: every step type the
// native sequencer knows, the node ids the run reports progress under, and
// the steps the app has no node for, which go back to the executor unchanged.

import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/src/database/database.dart' as db;

import 'node_codec_goldens/node_fixtures.dart';

const _goldens = 'test/services/node_codec_goldens/goldens';

/// What the native form never carries, by node type: the comment on every
/// node, and per type the fields below. A field the executor serializer
/// resolves from settings (autofocus and flip defaults, the site horizon)
/// reads back as the value it resolved to.
const _lost = <String, Set<String>>{
  'Loop': {
    'repeatUntilAltitude',
    'integrationTimeTarget',
    'maxSafetyIterations',
  },
  'Conditional': {'thresholdValue', 'thresholdTime'},
  // Only the chosen trigger's own fields are on the wire.
  'Recovery': {
    'triggerThreshold',
    'hfrThresholdPercent',
    'hfrConsecutiveFrames',
    'triggerEveryNFrames',
    'focusDriftWindowSize',
    'focusDriftMinIncreasingCount',
    'focusDriftMinTotalIncrease',
    'guidingFailedDurationSecs',
    'cloudMinutesBefore',
    'cloudCoverageThresholdPercent',
    'cloudOpeningMinDurationSecs',
    'transparencyBelowThreshold',
    'transparencyDurationSecs',
  },
  'TargetScheduler': {'horizonProfile'},
  'CenterTarget': {'filter'},
  'PolarAlignment': {'startAltitude'},
  'PluginNode': {'pluginName', 'iconHint'},
  'Autofocus': {
    'method',
    'stepSize',
    'stepsOut',
    'exposureDuration',
    'useSettingsDefaults',
  },
  'MeridianFlip': {'useGlobalDefaults'},
};

Map<String, Object?> _kept(SequenceFileService files, SequenceNode node) {
  final map = files.nodeToMap(node)..remove('comment');
  for (final field in _lost[node.nodeType] ?? const <String>{}) {
    map.remove(field);
  }
  return plain(map)! as Map<String, Object?>;
}

String _plan(List<Map<String, dynamic>> nodes, {String? root}) => jsonEncode({
  'id': 'api-plan',
  'name': 'Loaded over the API',
  'description': '',
  'nodes': nodes,
  'root_node_id': root ?? nodes.first['id'],
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final files = SequenceFileService();
  final reader = NativePlanReader(files);

  for (final (label, nodes) in [
    ('full', fullNodes()),
    ('defaults', defaultNodes()),
  ]) {
    test('every $label node the executor writes reads back', () {
      final wire =
          jsonDecode(
                File('$_goldens/wire_nodes_$label.json').readAsStringSync(),
              )
              as Map<String, dynamic>;
      for (final node in nodes) {
        final written = (wire[node.id] as Map).cast<String, dynamic>();
        final read = reader.read(_plan([written])).nodes[node.id];
        // A one-pass loop is how an instruction set is written.
        final expected =
            node is LoopNode &&
                node.conditionType == LoopConditionType.count &&
                node.repeatCount == 1
            ? InstructionSetNode(id: node.id, name: node.name)
            : node.copyWith(parentId: null, orderIndex: 0);
        expect(read, isNotNull, reason: node.id);
        expect(read.runtimeType, expected.runtimeType, reason: node.id);
        expect(_kept(files, read!), _kept(files, expected), reason: node.id);
      }
    });
  }

  test('the app reads every step type the native sequencer has', () {
    final tags =
        (jsonDecode(
                  File(
                    '../../test_fixtures/wire_words/node_type_tags.json',
                  ).readAsStringSync(),
                )
                as List)
            .cast<String>();
    expect(tags, isNotEmpty);
    const hostOnly = {'FlatWizard', 'TemperatureCompensation'};
    // The fields a step needs before the native sequencer will load it.
    const required = <String, Map<String, Object>>{
      'TargetHeader': {'target_name': 'M1', 'ra_hours': 5.5, 'dec_degrees': 22},
      'TargetGroup': {'target_name': 'M1', 'ra_hours': 5.5, 'dec_degrees': 22},
    };
    for (final tag in tags) {
      final read = reader
          .read(
            _plan([
              {
                'id': 'step',
                'name': 'A $tag step',
                'node_type': {'type': tag, ...?required[tag]},
                'enabled': true,
                'children': <String>[],
              },
            ]),
          )
          .nodes['step']!;
      final nativeStep = read is PluginInstructionNode && read.isNativeStep;
      expect(nativeStep, hostOnly.contains(tag), reason: tag);
      expect(read.name, 'A $tag step', reason: tag);
    }
  });

  test('a plan keeps its tree, ids and order', () {
    final plan = reader.read(
      _plan([
        {
          'id': 'root',
          'name': 'Root',
          'node_type': {
            'type': 'Loop',
            'iterations': 1,
            'condition': 'Count',
            'condition_value': 1,
          },
          'children': ['target'],
        },
        {
          'id': 'target',
          'name': 'M42',
          'node_type': {
            'type': 'TargetHeader',
            'target_name': 'M42',
            'ra_hours': 5.59,
            'dec_degrees': -5.39,
          },
          'children': ['flats', 'lights'],
        },
        {
          'id': 'flats',
          'name': 'Dusk flats',
          'enabled': false,
          'node_type': {
            'type': 'FlatWizard',
            'filters': ['L'],
            'target_adu': 30000,
          },
        },
        {
          'id': 'lights',
          'name': 'Ha subs',
          'node_type': {
            'type': 'TakeExposure',
            'duration_secs': 300,
            'count': 20,
            'filter': 'Ha',
          },
        },
      ]),
    );
    expect(plan.name, 'Loaded over the API');
    expect(plan.rootNodeId, 'root');
    expect(plan.nodes['root'], isA<InstructionSetNode>());
    expect(plan.nodes['root']!.childIds, ['target']);
    final target = plan.nodes['target']! as TargetHeaderNode;
    expect(target.targetName, 'M42');
    expect(target.parentId, 'root');
    expect(target.childIds, ['flats', 'lights']);
    final flats = plan.nodes['flats']! as PluginInstructionNode;
    expect(flats.isNativeStep, isTrue);
    expect(flats.nodeTypeId, 'FlatWizard');
    expect(flats.isEnabled, isFalse);
    expect((flats.parentId, flats.orderIndex), ('target', 0));
    final lights = plan.nodes['lights']! as ExposureNode;
    expect(
      (lights.durationSecs, lights.count, lights.filter),
      (300.0, 20, 'Ha'),
    );
    expect((lights.parentId, lights.orderIndex), ('target', 1));
  });

  test('a step whose fields will not read is kept as a host step', () {
    final step = reader
        .read(
          _plan([
            {
              'id': 'odd',
              'name': 'Odd exposure',
              'node_type': {'type': 'TakeExposure', 'count': 'twenty'},
            },
          ]),
        )
        .nodes['odd']!;
    expect(step, isA<PluginInstructionNode>());
    expect((step as PluginInstructionNode).isNativeStep, isTrue);
    expect(jsonDecode(step.configJson), {
      'type': 'TakeExposure',
      'count': 'twenty',
    });
  });

  test('a host step goes back to the executor unchanged', () async {
    final database = db.SkotiqDatabase.forTesting(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
    );
    addTearDown(() async {
      container.dispose();
      await Future<void>.delayed(Duration.zero);
      await database.close();
    });
    await container.read(appSettingsProvider.future);
    const flat = {
      'type': 'FlatWizard',
      'filters': ['L', 'R'],
      'target_adu': 30000,
      'max_iterations': 12,
    };
    final plan = reader.read(
      _plan([
        {
          'id': 'root',
          'name': 'Root',
          'node_type': {'type': 'Loop', 'iterations': 1, 'condition': 'Count'},
          'children': ['flats'],
        },
        {'id': 'flats', 'name': 'Flats', 'node_type': flat},
      ]),
    );
    final serializer = Provider(
      (ref) => SequenceSerializer(ref: ref, warn: (_) {}),
    );
    final sent =
        jsonDecode(container.read(serializer).sequenceToJson(plan))
            as Map<String, dynamic>;
    final node = (sent['nodes'] as List)
        .cast<Map<String, dynamic>>()
        .singleWhere((n) => n['id'] == 'flats');
    expect(node['node_type'], flat);
  });

  test('a document that is not a plan is refused', () {
    expect(() => reader.read('[]'), throwsFormatException);
    expect(() => reader.read('{"name": "x"}'), throwsFormatException);
  });
}
