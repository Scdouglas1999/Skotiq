// Conversational sequence builder: system-prompt composer.
//
// Owns the (long, opinionated) system prompt that turns a free-text
// user request into a JSON Sequence object compatible with
// SequenceFileService.parseFromMap. The prompt has three sections:
//
//   1. Persona + ground rules.
//   2. The current "rig + tonight" context — equipment profile,
//      filters, focal length / aperture, observer location, dark
//      window bounds, observable target candidates, weather note.
//   3. The JSON schema reference — every nodeType the executor
//      recognises, the fields it accepts, valid enum values, plus
//      two worked few-shot examples.
//
// The schema reference is deliberately abridged: we list the nodeType
// strings, their required fields, and a "what does this do" comment.
// We do NOT list every field of every node — the LLM would burn
// thousands of tokens copying back fields it doesn't need. Instead
// the schema documents the *common* set; the validator catches
// missing-required-field errors and the self-correction loop teaches
// the model which fields it actually needs.

import 'package:skotiq_astro/format.dart';
import '../../models/sequence/sequence_models.dart'
    show FilterPlan, NodeKind, NodeKinds, NodeStore;
import 'conversational_builder_service.dart';

/// Composes the conversational builder system prompt. Stateless — held
/// by the service as a const-default but overridable in tests.
class SystemPromptBuilder {
  const SystemPromptBuilder();

  String build(ConversationalBuilderContext context) {
    final buf = StringBuffer();
    _writePersona(buf);
    buf.writeln();
    _writeRigContext(buf, context);
    buf.writeln();
    _writeNodeSchema(buf);
    buf.writeln();
    _writeExamples(buf);
    buf.writeln();
    _writeFinalInstructions(buf);
    return buf.toString();
  }

  void _writePersona(StringBuffer buf) {
    buf.writeln('# Role');
    buf.writeln(
      'You are the Skotiq Sequence Planner — an expert astrophotography '
      'session planner that turns a free-text user request into a valid '
      'Skotiq sequence JSON object.',
    );
    buf.writeln();
    buf.writeln('# Ground rules');
    buf.writeln(
      '1. ALWAYS output a single JSON object and NOTHING ELSE. No prose, '
      'no markdown fences, no commentary.',
    );
    buf.writeln(
      '2. The JSON must conform to the schema below — fields not listed are '
      'ignored. Unknown nodeType values are rejected.',
    );
    buf.writeln(
      '3. Every node must have a unique "id" (uuid-style) and a "parentId" '
      'pointing at its parent (null for the root). Every parent must list '
      'its children in "childIds" in execution order.',
    );
    buf.writeln(
      '4. Honor the user\'s equipment profile. If the user asks for filters '
      'the rig does not have, substitute the closest available filter and '
      'note the substitution in the sequence "description".',
    );
    buf.writeln(
      '5. Honor the dark window if provided. If a target cannot fit, drop '
      'it (do NOT silently push exposures past sunrise).',
    );
    buf.writeln(
      '6. Prefer the SmartExposure node over a chain of individual Exposure '
      'nodes when imaging multiple filters on the same target.',
    );
    buf.writeln(
      '7. Wrap multiple targets in a TargetScheduler when there are 3 or '
      'more targets, otherwise chain TargetHeader nodes linearly.',
    );
    buf.writeln(
      '8. Always cool the camera before imaging, unpark the mount, and '
      'park + warm at the end. Always plate-solve center on each target.',
    );
    buf.writeln(
      '9. Add an Autofocus node before each target\'s first exposure. If '
      'the user asks for periodic refocus, add the cadence to the '
      'SmartExposure or set up the autofocus trigger on the appropriate '
      'parent node.',
    );
  }

  // Rig context

  void _writeRigContext(StringBuffer buf, ConversationalBuilderContext ctx) {
    final profile = ctx.profile;
    buf.writeln('# Current rig + tonight');
    buf.writeln('Equipment profile: "${profile.name}".');
    if (profile.cameraName != null) {
      buf.writeln('- Camera: ${profile.cameraName}');
    }
    if (profile.mountName != null) {
      buf.writeln('- Mount: ${profile.mountName}');
    }
    if (profile.telescopeName != null) {
      buf.writeln(
        '- Telescope: ${profile.telescopeName} '
        '(focal length ${profile.focalLength.toStringAsFixed(0)}mm, '
        'aperture ${profile.aperture.toStringAsFixed(0)}mm)',
      );
    } else {
      buf.writeln(
        '- Optics: focal length ${profile.focalLength.toStringAsFixed(0)}mm, '
        'aperture ${profile.aperture.toStringAsFixed(0)}mm',
      );
    }
    if (profile.filterWheelName != null && profile.filterNames.isNotEmpty) {
      buf.writeln(
        '- Filter wheel: ${profile.filterWheelName} — filters: '
        '${compressFilters(profile.filterNames)}',
      );
    } else if (profile.filterNames.isNotEmpty) {
      buf.writeln(
        '- Filters available: ${compressFilters(profile.filterNames)}',
      );
    } else {
      buf.writeln(
        '- No filter wheel — assume OSC / one-shot color (filter "OSC").',
      );
    }
    if (profile.defaultGain != null || profile.defaultOffset != null) {
      buf.writeln(
        '- Default camera gain/offset: '
        '${profile.defaultGain ?? "—"} / ${profile.defaultOffset ?? "—"}',
      );
    }
    if (profile.defaultCoolingTemp != null) {
      buf.writeln(
        '- Default cooling target: '
        '${formatCelsius(profile.defaultCoolingTemp!, decimals: 0)}',
      );
    }
    if (ctx.latitudeDeg != null && ctx.longitudeDeg != null) {
      buf.writeln(
        '- Observer location: lat ${ctx.latitudeDeg!.toStringAsFixed(3)}, '
        'lon ${ctx.longitudeDeg!.toStringAsFixed(3)}',
      );
    }
    if (ctx.windowStart != null && ctx.windowEnd != null) {
      buf.writeln(
        '- Tonight\'s dark window: '
        '${ctx.windowStart!.toIso8601String()} → '
        '${ctx.windowEnd!.toIso8601String()} '
        '(${_durationLabel(ctx.windowStart!, ctx.windowEnd!)})',
      );
    }
    if (ctx.weatherNote != null && ctx.weatherNote!.isNotEmpty) {
      buf.writeln('- Weather: ${ctx.weatherNote}');
    }
    if (ctx.candidates.isNotEmpty) {
      buf.writeln();
      buf.writeln(
        '## Candidate targets (from the user\'s observing list / Smart '
        'Night top picks). Prefer drawing from this list — it is what the '
        'user has already saved as worth imaging tonight.',
      );
      for (final candidate in ctx.candidates.take(12)) {
        buf.writeln(
          '- ${candidate.targetName}: '
          'RA ${candidate.raHours.toStringAsFixed(3)}h, '
          'Dec ${candidate.decDegrees.toStringAsFixed(2)}°, '
          'score ${candidate.totalScore.toStringAsFixed(0)}/100',
        );
      }
      if (ctx.candidates.length > 12) {
        buf.writeln('- … (+${ctx.candidates.length - 12} more)');
      }
    }
    buf.writeln();
    buf.writeln('## User options');
    buf.writeln(
      '- Restrict to candidate list: ${ctx.options.restrictToCandidates}',
    );
    if (ctx.options.maxSessionHours != null) {
      buf.writeln(
        '- Maximum session length: '
        '${ctx.options.maxSessionHours!.toStringAsFixed(1)} hours',
      );
    }
    buf.writeln('- Append flats at end: ${ctx.options.includeFlatsAtEnd}');
    buf.writeln(
      '- Use TargetScheduler for multi-target: '
      '${ctx.options.useSchedulerForMultiTarget}',
    );
  }

  void _writeNodeSchema(StringBuffer buf) {
    buf.writeln('# Sequence JSON schema');
    buf.writeln('Top-level fields:');
    buf.writeln(
      '- `name` (string, required), `description` (string), '
      '`rootNodeId` (string, required), `nodes` (map of node id → node).',
    );
    buf.writeln();
    buf.writeln(
      'Each node has: `id`, `nodeType` (string, see list below), `name`, '
      '`parentId` (string|null), `childIds` (string[]), `orderIndex` (int), '
      '`isEnabled` (bool, default true), plus type-specific fields.',
    );
    buf.writeln();
    buf.writeln('## Available nodeType values');

    for (final node in _schema) {
      buf.writeln('### `${node.kind.wireName}`');
      buf.writeln(node.purpose);
      if (node.fields.isNotEmpty) {
        buf.writeln('Fields: ${node.fieldsLine()}');
      }
    }
  }

  void _writeExamples(StringBuffer buf) {
    buf.writeln('# Examples');
    buf.writeln();
    buf.writeln(
      '## Example A — "30 minutes of luminance on M31, no narrowband"',
    );
    buf.writeln('```json');
    buf.writeln(_exampleA);
    buf.writeln('```');
    buf.writeln();
    buf.writeln(
      '## Example B — "3 hours of Ha+OIII on the Heart Nebula, autofocus '
      'every 20 frames"',
    );
    buf.writeln('```json');
    buf.writeln(_exampleB);
    buf.writeln('```');
  }

  void _writeFinalInstructions(StringBuffer buf) {
    buf.writeln('# Output');
    buf.writeln(
      'Respond with ONLY the JSON object — no commentary, no markdown '
      'fences, no preamble. The object must be parseable by '
      '`SequenceFileService.parseFromMap`. Use unique UUID-like ids for '
      'every node.',
    );
  }

  String _durationLabel(DateTime start, DateTime end) {
    final hours = end.difference(start).inMinutes / 60.0;
    return DurationFormat.decimalHours(hours * 3600);
  }
}

/// A node type the prompt documents: what it is for and the fields worth
/// writing. Each field must be one the type reads and each listed value one
/// the field reads, so a renamed field or value fails here instead of being
/// dropped by the reader, which would leave the node on its default.
final class _SchemaNode {
  const _SchemaNode(this.kind, this.purpose, [this.fields = const []]);

  final NodeKind kind;
  final String purpose;
  final List<_SchemaField> fields;

  String fieldsLine() {
    final words = <String>[];
    for (final field in fields) {
      final read = kind.fields.where((f) => f.key == field.key).firstOrNull;
      if (read == null) {
        throw StateError('${kind.wireName} has no field ${field.key}');
      }
      for (final value in field.choices) {
        if (read.codec.decode(value, NodeStore.document) == null) {
          throw StateError('${kind.wireName}.${field.key} reads no $value');
        }
      }
      final hint = [
        if (field.choices.isNotEmpty) field.choices.join('|'),
        if (field.hint.isNotEmpty) field.hint,
      ].join(', ');
      words.add(hint.isEmpty ? '`${field.key}`' : '`${field.key}` ($hint)');
    }
    return '${words.join(', ')}.';
  }
}

final class _SchemaField {
  const _SchemaField(this.key, [this.hint = '']) : choices = const [];

  const _SchemaField.choice(this.key, this.choices, [this.hint = '']);

  final String key;
  final String hint;
  final List<String> choices;
}

/// The Smart Exposure plan keys the model is shown and writes, checked
/// against the keys a plan is read from ([FilterPlan.fromJson]).
final List<String> promptPlanKeys = () {
  const keys = ['filter_name', 'count', 'duration_secs', 'dither_every'];
  final read = const FilterPlan().toJson().keys.toSet();
  for (final key in keys) {
    if (!read.contains(key)) throw StateError('FilterPlan reads no $key');
  }
  return keys;
}();

final List<_SchemaNode> _schema = [
  _SchemaNode(
    NodeKinds.instructionSet,
    'Container of children executed in order. Use as the root node.',
  ),
  _SchemaNode(
    NodeKinds.targetHeader,
    'Marks a sky target and its imaging sub-tree (slew + center + '
    'guide + autofocus + SmartExposure).',
    [
      const _SchemaField('targetName', 'string'),
      const _SchemaField('raHours', 'number, hours'),
      const _SchemaField('decDegrees', 'number, degrees'),
      const _SchemaField(
        'minAltitude',
        'number, optional: only when the user asks for one; the run already '
            'holds every target to the site altitude floor',
      ),
      const _SchemaField('startAfter', 'ISO timestamp, optional'),
      const _SchemaField('endBefore', 'ISO timestamp, optional'),
    ],
  ),
  _SchemaNode(
    NodeKinds.targetScheduler,
    'Container of TargetHeader children — the executor picks the best '
    'one at runtime based on altitude / score.',
    [
      const _SchemaField('altitudeWeight', '0..1'),
      const _SchemaField('moonDistanceWeight'),
      const _SchemaField('transitProximityWeight'),
      const _SchemaField('darknessWeight'),
      const _SchemaField('airmassWeight'),
      const _SchemaField('minScoreToRun', '0..100'),
      const _SchemaField('recomputeEveryNExposures', 'int'),
      const _SchemaField('finishIterationOnSwitch', 'bool'),
    ],
  ),
  _SchemaNode(
    NodeKinds.smartExposure,
    'Per-filter exposure rotation. Preferred over individual Exposure '
    'nodes for multi-filter imaging.',
    [
      _SchemaField('plans', 'array of {${promptPlanKeys.join(', ')}}'),
      const _SchemaField('rotateFilters', 'bool'),
      const _SchemaField('ditherOnFilterChange', 'bool'),
      const _SchemaField('integrationBudgetSecs', 'number'),
      const _SchemaField('batchSize', 'int'),
    ],
  ),
  _SchemaNode(
    NodeKinds.exposure,
    'Take N exposures with one filter. Use for flats / darks / one-off '
    'shots; prefer SmartExposure for science.',
    [
      const _SchemaField('durationSecs', 'number'),
      const _SchemaField('count', 'int'),
      const _SchemaField.choice('frameType', ['light', 'dark', 'flat', 'bias']),
      const _SchemaField('filter', 'string'),
      const _SchemaField('gain', 'int'),
      const _SchemaField('offset', 'int'),
      const _SchemaField.choice('binning', ['one', 'two', 'three', 'four']),
      const _SchemaField('ditherEvery', 'int'),
    ],
  ),
  _SchemaNode(
    NodeKinds.slew,
    'Slew to the target. Always pair with a Center node.',
    [const _SchemaField('useTargetCoords', 'bool, default true')],
  ),
  _SchemaNode(NodeKinds.center, 'Plate-solve center on the target.', [
    const _SchemaField('useTargetCoords', 'bool'),
    const _SchemaField('maxAttempts', 'int'),
  ]),
  _SchemaNode(NodeKinds.startGuiding, 'Start the autoguider.', [
    const _SchemaField('settlePixels', 'number'),
    const _SchemaField('settleTime', 'seconds'),
    const _SchemaField('settleTimeout', 'seconds'),
    const _SchemaField('autoSelectStar', 'bool'),
  ]),
  _SchemaNode(NodeKinds.autofocus, 'Run autofocus.', [
    const _SchemaField('useSettingsDefaults', 'bool'),
    const _SchemaField('maxDurationSecs', 'number'),
    const _SchemaField.choice('method', ['vCurve', 'hyperbolic', 'quadratic']),
  ]),
  _SchemaNode(NodeKinds.filterChange, 'Change the filter wheel position.', [
    const _SchemaField('filterName', 'string'),
    const _SchemaField('filterPosition', 'int, optional'),
  ]),
  _SchemaNode(
    NodeKinds.coolCamera,
    'Cool the camera to a target temperature before imaging.',
    [
      const _SchemaField('targetTemp', '°C, default -10'),
      const _SchemaField('durationMins', 'number'),
    ],
  ),
  _SchemaNode(
    NodeKinds.warmCamera,
    'Gradually warm the camera at end of session.',
    [
      const _SchemaField('ratePerMin', '°C/min'),
      const _SchemaField('targetTemp', '°C'),
    ],
  ),
  _SchemaNode(NodeKinds.unpark, 'Unpark the mount.'),
  _SchemaNode(NodeKinds.park, 'Park the mount.'),
  _SchemaNode(
    NodeKinds.homeMount,
    'Send the mount to its home position without parking it. '
    'Only when the user asks for it.',
  ),
  _SchemaNode(NodeKinds.dither, 'One-shot dither.', [
    const _SchemaField('pixels', 'number'),
    const _SchemaField('settlePixels', 'number'),
    const _SchemaField('settleTime', 'seconds'),
    const _SchemaField('settleTimeout', 'seconds'),
  ]),
  _SchemaNode(NodeKinds.meridianFlip, 'Handle the meridian flip.', [
    const _SchemaField('autoCenter', 'bool'),
    const _SchemaField('refocusAfter', 'bool'),
    const _SchemaField('resumeGuiding', 'bool'),
    const _SchemaField('useGlobalDefaults', 'bool'),
  ]),
  _SchemaNode(NodeKinds.polarAlignment, 'Run polar alignment when stale.', [
    const _SchemaField('startFromCurrent', 'bool'),
    const _SchemaField('isNorth', 'bool'),
  ]),
  _SchemaNode(
    NodeKinds.recovery,
    'Parallel watchdog that triggers a recovery action.',
    [
      const _SchemaField.choice('triggerType', [
        'hfrDegraded',
        'guidingFailed',
        'weatherUnsafe',
        'focusDrift',
      ]),
      const _SchemaField.choice('recoveryAction', [
        'retry',
        'autofocus',
        'nextTarget',
        'parkAndAbort',
      ]),
      const _SchemaField('maxRetries', 'int'),
    ],
  ),
  _SchemaNode(
    NodeKinds.waitTime,
    'Wait until a wall-clock time or twilight phase.',
    [
      const _SchemaField('waitUntil', 'ISO timestamp, optional'),
      const _SchemaField.choice('waitForTwilight', [
        'civil',
        'nautical',
        'astronomical',
      ], 'optional'),
    ],
  ),
  _SchemaNode(NodeKinds.delay, 'Sleep for N seconds.', [
    const _SchemaField('seconds', 'number'),
  ]),
  _SchemaNode(
    NodeKinds.notification,
    'Send a user notification (in-app / push / etc.).',
    [
      const _SchemaField('title', 'string'),
      const _SchemaField('message', 'string'),
      const _SchemaField.choice('level', [
        'info',
        'warning',
        'error',
        'success',
      ]),
    ],
  ),
  _SchemaNode(NodeKinds.loop, 'Repeat children until a condition is met.', [
    const _SchemaField.choice('conditionType', [
      'count',
      'untilTime',
      'untilAltitude',
      'integrationTime',
    ]),
    const _SchemaField('repeatCount', 'int, optional'),
    const _SchemaField('repeatUntil', 'ISO timestamp'),
    const _SchemaField('repeatUntilAltitude', 'number'),
    const _SchemaField('integrationTimeTarget', 'seconds'),
  ]),
];

const String _exampleA = '''
{
  "schemaVersion": 1,
  "name": "M31 — 30m Luminance",
  "description": "Quick 30-minute luminance test on Andromeda.",
  "rootNodeId": "root",
  "nodes": {
    "root": {
      "id": "root", "nodeType": "InstructionSet",
      "name": "Session", "parentId": null,
      "childIds": ["cool", "unpark", "tgt", "park", "warm"],
      "orderIndex": 0, "isEnabled": true
    },
    "cool": {
      "id": "cool", "nodeType": "CoolCamera", "name": "Cool to -10C",
      "parentId": "root", "childIds": [], "orderIndex": 0,
      "isEnabled": true, "targetTemp": -10.0, "durationMins": 10.0
    },
    "unpark": {
      "id": "unpark", "nodeType": "Unpark", "name": "Unpark mount",
      "parentId": "root", "childIds": [], "orderIndex": 1, "isEnabled": true
    },
    "tgt": {
      "id": "tgt", "nodeType": "TargetHeader", "name": "M31",
      "parentId": "root", "childIds": ["slew","center","guide","af","exp"],
      "orderIndex": 2, "isEnabled": true,
      "targetName": "M31", "raHours": 0.712, "decDegrees": 41.27
    },
    "slew": {
      "id": "slew", "nodeType": "SlewToTarget", "name": "Slew",
      "parentId": "tgt", "childIds": [], "orderIndex": 0,
      "isEnabled": true, "useTargetCoords": true
    },
    "center": {
      "id": "center", "nodeType": "CenterTarget", "name": "Center",
      "parentId": "tgt", "childIds": [], "orderIndex": 1, "isEnabled": true,
      "useTargetCoords": true, "maxAttempts": 5
    },
    "guide": {
      "id": "guide", "nodeType": "StartGuiding", "name": "Start guiding",
      "parentId": "tgt", "childIds": [], "orderIndex": 2, "isEnabled": true,
      "autoSelectStar": true
    },
    "af": {
      "id": "af", "nodeType": "Autofocus", "name": "Initial autofocus",
      "parentId": "tgt", "childIds": [], "orderIndex": 3, "isEnabled": true,
      "useSettingsDefaults": true
    },
    "exp": {
      "id": "exp", "nodeType": "TakeExposure", "name": "L 60s x30",
      "parentId": "tgt", "childIds": [], "orderIndex": 4, "isEnabled": true,
      "durationSecs": 60.0, "count": 30, "frameType": "light",
      "filter": "L", "binning": "one", "ditherEvery": 3
    },
    "park": {
      "id": "park", "nodeType": "Park", "name": "Park mount",
      "parentId": "root", "childIds": [], "orderIndex": 3, "isEnabled": true
    },
    "warm": {
      "id": "warm", "nodeType": "WarmCamera", "name": "Warm camera",
      "parentId": "root", "childIds": [], "orderIndex": 4, "isEnabled": true,
      "ratePerMin": 2.0, "targetTemp": 20.0
    }
  }
}
''';

const String _exampleB = '''
{
  "schemaVersion": 1,
  "name": "Heart Nebula — HOO 3h",
  "description": "3-hour Ha+OIII session with autofocus every 20 frames.",
  "rootNodeId": "root",
  "nodes": {
    "root": {
      "id": "root", "nodeType": "InstructionSet", "name": "Session",
      "parentId": null,
      "childIds": ["cool","unpark","tgt","park","warm"],
      "orderIndex": 0, "isEnabled": true
    },
    "cool": {
      "id": "cool", "nodeType": "CoolCamera", "name": "Cool",
      "parentId": "root", "childIds": [], "orderIndex": 0,
      "isEnabled": true, "targetTemp": -10.0, "durationMins": 10.0
    },
    "unpark": {
      "id": "unpark", "nodeType": "Unpark", "name": "Unpark",
      "parentId": "root", "childIds": [], "orderIndex": 1, "isEnabled": true
    },
    "tgt": {
      "id": "tgt", "nodeType": "TargetHeader", "name": "Heart Nebula",
      "parentId": "root", "childIds": ["slew","center","guide","af","smart"],
      "orderIndex": 2, "isEnabled": true,
      "targetName": "Heart Nebula (IC 1805)",
      "raHours": 2.55, "decDegrees": 61.45
    },
    "slew": {
      "id": "slew", "nodeType": "SlewToTarget", "name": "Slew",
      "parentId": "tgt", "childIds": [], "orderIndex": 0,
      "isEnabled": true, "useTargetCoords": true
    },
    "center": {
      "id": "center", "nodeType": "CenterTarget", "name": "Center",
      "parentId": "tgt", "childIds": [], "orderIndex": 1, "isEnabled": true,
      "useTargetCoords": true, "maxAttempts": 5
    },
    "guide": {
      "id": "guide", "nodeType": "StartGuiding", "name": "Start guiding",
      "parentId": "tgt", "childIds": [], "orderIndex": 2, "isEnabled": true,
      "autoSelectStar": true
    },
    "af": {
      "id": "af", "nodeType": "Autofocus", "name": "Initial autofocus",
      "parentId": "tgt", "childIds": [], "orderIndex": 3,
      "isEnabled": true, "useSettingsDefaults": true
    },
    "smart": {
      "id": "smart", "nodeType": "SmartExposure",
      "name": "Smart Exposure Ha+OIII",
      "parentId": "tgt", "childIds": [], "orderIndex": 4, "isEnabled": true,
      "plans": [
        {"filter_name": "Ha", "count": 18, "duration_secs": 300, "dither_every": 3},
        {"filter_name": "OIII", "count": 18, "duration_secs": 300, "dither_every": 3}
      ],
      "rotateFilters": true, "ditherOnFilterChange": false,
      "integrationBudgetSecs": 10800, "batchSize": 1
    },
    "park": {
      "id": "park", "nodeType": "Park", "name": "Park",
      "parentId": "root", "childIds": [], "orderIndex": 3, "isEnabled": true
    },
    "warm": {
      "id": "warm", "nodeType": "WarmCamera", "name": "Warm",
      "parentId": "root", "childIds": [], "orderIndex": 4, "isEnabled": true,
      "ratePerMin": 2.0, "targetTemp": 20.0
    }
  }
}
''';
