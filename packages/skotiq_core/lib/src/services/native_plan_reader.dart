import 'dart:convert';

import '../models/sequence/sequence_models.dart';
import 'sequence_file_service.dart';

/// Reads a plan in the native sequencer's own form (the JSON
/// `POST /api/sequencer/load` takes, which the executor serializer writes)
/// back into the app's [Sequence], so the Sequencer and Tonight show a plan
/// the host loaded without the editor.
///
/// Every node keeps its wire id, so run progress names the same steps. A
/// field the wire leaves out takes the node's default, and the fields the
/// wire never carries (comments, the app's own display hints) are lost. A
/// step the app has no node for, or one whose fields will not read, becomes
/// a native step ([PluginInstructionNode.nativeStepPluginId]) that keeps the
/// native config, so it shows by name and is sent back unchanged.
class NativePlanReader {
  NativePlanReader(this._files);

  final SequenceFileService _files;

  /// [wireJson] as a [Sequence] created and modified at [now]. Throws
  /// [FormatException] when the document itself (not one of its steps)
  /// cannot be read.
  Sequence read(String wireJson, {required DateTime now}) {
    final decoded = jsonDecode(wireJson);
    if (decoded is! Map) {
      throw const FormatException('A native plan is a JSON object');
    }
    final doc = decoded.cast<String, dynamic>();
    final rawNodes = doc['nodes'];
    if (rawNodes is! List) {
      throw const FormatException('A native plan lists its nodes');
    }
    final wireNodes = <String, Map<String, dynamic>>{};
    for (final raw in rawNodes) {
      if (raw is! Map) continue;
      final id = raw['id'];
      if (id is! String || id.isEmpty) continue;
      wireNodes[id] = raw.cast<String, dynamic>();
    }
    // Each node's parent and index there; a node no other node lists as a
    // child (the root) has neither.
    final places = <String, (String?, int)>{
      for (final id in wireNodes.keys) id: (null, 0),
    };
    final placed = <String>{};
    for (final MapEntry(key: id, value: node) in wireNodes.entries) {
      for (final (i, child) in _children(node).indexed) {
        if (places.containsKey(child) && placed.add(child)) {
          places[child] = (id, i);
        }
      }
    }
    final nodes = <String, SequenceNode>{
      for (final MapEntry(key: id, value: node) in wireNodes.entries)
        id: _node(node, places[id]!),
    };
    // Whole seconds, so the plan's documents compare equal after a trip
    // through a client that keeps no finer time.
    final clock = now.toUtc();
    final stamp = clock.subtract(
      Duration(microseconds: clock.microsecondsSinceEpoch % 1000000),
    );
    final rootId = doc['root_node_id'];
    return Sequence(
      id: doc['id'] is String ? doc['id'] as String : 'native-plan',
      name: doc['name'] is String ? doc['name'] as String : 'Loaded plan',
      description: doc['description'] is String
          ? doc['description'] as String
          : '',
      nodes: nodes,
      rootNodeId: rootId is String && nodes.containsKey(rootId) ? rootId : null,
      createdAt: stamp,
      modifiedAt: stamp,
    );
  }

  List<String> _children(Map<String, dynamic> node) => [
    for (final child in node['children'] as List? ?? const [])
      if (child is String) child,
  ];

  SequenceNode _node(Map<String, dynamic> wire, (String?, int) place) {
    final (parentId, orderIndex) = place;
    final id = wire['id'] as String;
    final config = wire['node_type'] is Map
        ? (wire['node_type'] as Map).cast<String, dynamic>()
        : const <String, dynamic>{};
    final type = config['type'] is String ? config['type'] as String : '';
    final name = wire['name'] is String ? wire['name'] as String : null;
    final common = <String, dynamic>{
      'id': id,
      'name': ?name,
      'parentId': parentId,
      'childIds': _children(wire),
      'orderIndex': orderIndex,
      'isEnabled': wire['enabled'] is bool ? wire['enabled'] as bool : true,
    };
    final fields = _documentFields(type, config, name);
    if (fields != null) {
      try {
        return _files.nodeFromMap({...fields, ...common});
      } on Object {
        // Read as a native step below.
      }
    }
    return PluginInstructionNode(
      pluginId: PluginInstructionNode.nativeStepPluginId,
      nodeTypeId: type.isEmpty ? 'Unknown' : type,
      configJson: jsonEncode(config),
      pluginName: 'Host step',
      iconHint: 'wrench',
    ).copyWith(
      id: id,
      name: name ?? _spaced(type),
      parentId: parentId,
      childIds: _children(wire),
      orderIndex: orderIndex,
      isEnabled: common['isEnabled'] as bool,
    );
  }

  /// The document fields of one native step, or null when the app has no
  /// node for its [type].
  Map<String, dynamic>? _documentFields(
    String type,
    Map<String, dynamic> c,
    String? name,
  ) {
    Map<String, dynamic> camel([Map<String, String> renamed = const {}]) => {
      for (final MapEntry(:key, :value) in c.entries)
        if (key != 'type') renamed[key] ?? _camel(key): value,
    };
    return switch (type) {
      'TargetHeader' || 'TargetGroup' => {
        ...camel(),
        'nodeType': 'TargetHeader',
        'startAfter': _millis(c['start_after']),
        'endBefore': _millis(c['end_before']),
      },
      'Loop' => _loop(c),
      'Parallel' => {...camel(), 'nodeType': 'Parallel'},
      'Conditional' => _conditional(c),
      'Recovery' => _recovery(c),
      'SlewToTarget' => {...camel(), 'nodeType': 'SlewToTarget'},
      'CenterTarget' => {...camel(), 'nodeType': 'CenterTarget'},
      'TakeExposure' => {...camel(), 'nodeType': 'TakeExposure'},
      'Autofocus' => {
        ...camel(),
        'nodeType': 'Autofocus',
        'useSettingsDefaults': false,
      },
      'Dither' => {...camel(), 'nodeType': 'Dither'},
      'StartGuiding' => {...camel(), 'nodeType': 'StartGuiding'},
      'StopGuiding' => {'nodeType': 'StopGuiding'},
      'ChangeFilter' => {
        ...camel({'filter_index': 'filterPosition'}),
        'nodeType': 'ChangeFilter',
      },
      'CoolCamera' => {...camel(), 'nodeType': 'CoolCamera'},
      'WarmCamera' => {...camel(), 'nodeType': 'WarmCamera'},
      'MoveRotator' => {...camel(), 'nodeType': 'MoveRotator'},
      'Park' => {'nodeType': 'Park'},
      'Unpark' => {'nodeType': 'Unpark'},
      'HomeMount' => {'nodeType': 'HomeMount'},
      'WaitForTime' => {
        ...camel(),
        'nodeType': 'WaitForTime',
        'waitUntil': _millis(c['wait_until']),
      },
      'Delay' => {...camel(), 'nodeType': 'Delay'},
      'Notification' => {...camel(), 'nodeType': 'Notification'},
      'RunScript' => {...camel(), 'nodeType': 'RunScript'},
      'PolarAlignment' => {
        ...camel({
          'step_size': 'rotationStep',
          'exposure_time': 'exposureDuration',
          'manual_rotation': 'manualSlew',
        }),
        'nodeType': 'PolarAlignment',
      },
      'MeridianFlip' => {
        ...camel(),
        'nodeType': 'MeridianFlip',
        'useGlobalDefaults': false,
      },
      'OpenDome' => {...camel(), 'nodeType': 'OpenDome'},
      'CloseDome' => {...camel(), 'nodeType': 'CloseDome'},
      'ParkDome' => {...camel(), 'nodeType': 'ParkDome'},
      'OpenCover' => {...camel(), 'nodeType': 'OpenCover'},
      'CloseCover' => {...camel(), 'nodeType': 'CloseCover'},
      'CalibratorOn' => {...camel(), 'nodeType': 'CalibratorOn'},
      'CalibratorOff' => {...camel(), 'nodeType': 'CalibratorOff'},
      'TargetScheduler' => {...camel(), 'nodeType': 'TargetScheduler'},
      'SmartExposure' => {
        ...camel(),
        'nodeType': 'SmartExposure',
        // The document keeps the plans in the native spelling.
        'plans': c['plans'],
      },
      'PluginNode' => {...camel(), 'nodeType': 'PluginNode'},
      'SciencePhotometry' => {...camel(), 'nodeType': 'SciencePhotometry'},
      'LiveStacking' => {...camel(), 'nodeType': 'LiveStacking'},
      _ => null,
    };
  }

  /// A count loop of one pass is how the serializer writes an instruction
  /// set, so it reads back as one.
  Map<String, dynamic> _loop(Map<String, dynamic> c) {
    final condition = c['condition'] is String ? c['condition'] as String : '';
    final iterations = c['iterations'];
    if (condition == 'Count' && iterations == 1) {
      return {'nodeType': 'InstructionSet'};
    }
    final value = c['condition_value'];
    final type = switch (condition) {
      'AltitudeBelow' => 'untilAltitude',
      final other => other,
    };
    return {
      'nodeType': 'Loop',
      'conditionType': type,
      'repeatCount': iterations,
      if (condition == 'UntilTime') 'repeatUntil': _millis(value),
      if (condition == 'AltitudeBelow' || condition == 'AltitudeAbove')
        'repeatUntilAltitude': value,
      if (condition == 'IntegrationTime') 'integrationTimeTarget': value,
    };
  }

  Map<String, dynamic> _conditional(Map<String, dynamic> c) {
    final condition = c['condition'] is Map
        ? (c['condition'] as Map).cast<String, dynamic>()
        : const <String, dynamic>{};
    final type = condition['type'];
    final value = condition['value'];
    return {
      'nodeType': 'Conditional',
      'conditionType': type,
      if (type == 'TimeAfter')
        'thresholdTime': _millis(value)
      else if (value is num)
        'thresholdValue': value,
      'safetyMonitorId': c['safety_monitor_id'],
    };
  }

  Map<String, dynamic> _recovery(Map<String, dynamic> c) {
    final action = c['recovery_action'];
    final fields = <String, dynamic>{
      'nodeType': 'Recovery',
      'maxRetries': c['max_retries'],
      'recoveryAction': switch (action) {
        'Continue' => 'continueExecution',
        {'Retry': _} => 'retry',
        final String other => other,
        _ => null,
      },
    };
    final trigger = c['trigger'];
    final (String? kind, Map<String, dynamic> t) = switch (trigger) {
      final String unit => (unit, const <String, dynamic>{}),
      final Map map when map.length == 1 => (
        map.keys.single as String,
        map.values.single is Map
            ? (map.values.single as Map).cast<String, dynamic>()
            : const <String, dynamic>{},
      ),
      _ => (null, const <String, dynamic>{}),
    };
    if (kind == null) return fields;
    fields['triggerType'] = kind;
    void put(String field, String wire) {
      if (t[wire] != null) fields[field] = t[wire];
    }

    switch (kind) {
      case 'HfrDegraded':
        put('hfrThresholdPercent', 'threshold_percent');
        put('triggerThreshold', 'absolute_threshold');
        put('hfrConsecutiveFrames', 'consecutive_frames');
      case 'GuidingFailed':
        put('triggerThreshold', 'rms_threshold');
        put('guidingFailedDurationSecs', 'duration_secs');
      case 'AltitudeLimit':
        put('triggerThreshold', 'min_altitude');
      case 'TemperatureShift':
        put('triggerThreshold', 'degrees');
      case 'DawnApproaching':
        put('triggerThreshold', 'minutes_before');
      case 'HumidityThreshold':
        put('triggerThreshold', 'max_percent');
      case 'FocusDrift':
        put('focusDriftWindowSize', 'window_size');
        put('focusDriftMinIncreasingCount', 'min_increasing_count');
        put('focusDriftMinTotalIncrease', 'min_total_increase');
      case 'AutofocusInterval' || 'DitherInterval':
        put('triggerEveryNFrames', 'every_n_frames');
      case 'DriftLimit':
        put('triggerThreshold', 'max_pixels');
      case 'CloudArrivingIn':
        put('cloudMinutesBefore', 'minutes_before');
        put('cloudCoverageThresholdPercent', 'coverage_threshold');
      case 'CloudOpeningIn':
        put('cloudMinutesBefore', 'minutes_before');
        put('cloudOpeningMinDurationSecs', 'minimum_duration_secs');
      case 'CloudCoverThreshold':
        put('cloudCoverMaxPercent', 'max_percent');
        put('cloudCoverDurationSecs', 'duration_secs');
      case 'TransparencyDropped':
        put('transparencyBelowThreshold', 'below_threshold');
        put('transparencyDurationSecs', 'duration_secs');
    }
    return fields;
  }

  /// Unix seconds on the wire; the document codec reads milliseconds.
  static int? _millis(Object? seconds) =>
      seconds is num ? (seconds * 1000).round() : null;

  static String _camel(String snake) {
    final parts = snake.split('_');
    return parts.first +
        parts
            .skip(1)
            .where((p) => p.isNotEmpty)
            .map((p) => p[0].toUpperCase() + p.substring(1))
            .join();
  }

  /// `FlatWizard` as "Flat Wizard".
  static String _spaced(String type) => type.isEmpty
      ? 'Host step'
      : type.replaceAllMapped(RegExp(r'(?<=[a-z])(?=[A-Z])'), (_) => ' ');
}
