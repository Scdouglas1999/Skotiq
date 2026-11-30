// The stored narrator event types. `narrator_events.event_type` rows written
// by earlier builds hold these exact strings, so each one is pinned as a
// literal with the category and cooldown it was stored and gated with.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/database.dart' show kInterruptedPassEventType;
import 'package:skotiq_core/services.dart';

void main() {
  const stored = <String, (NarratorCategory, Duration?)>{
    'discovery.moving_object': (
      NarratorCategory.discovery,
      Duration(minutes: 15),
    ),
    'discovery.lightcurve_event': (NarratorCategory.discovery, null),
    'discovery.period_found': (NarratorCategory.discovery, null),
    'first_light.transient': (
      NarratorCategory.discovery,
      Duration(minutes: 30),
    ),
    'first_light.brightening': (NarratorCategory.discovery, null),
    'first_light.mover': (NarratorCategory.discovery, Duration(minutes: 15)),
    'milestone.limiting_mag': (NarratorCategory.milestone, null),
    'milestone.calibration_locked': (NarratorCategory.milestone, null),
    'milestone.best_seeing': (
      NarratorCategory.milestone,
      Duration(minutes: 30),
    ),
    'milestone.integration': (NarratorCategory.milestone, null),
    'conditions.transparency_trend': (
      NarratorCategory.conditions,
      Duration(minutes: 15),
    ),
    'conditions.sky_darkness': (NarratorCategory.conditions, null),
    'conditions.clouds_vs_focus': (NarratorCategory.conditions, null),
    'conditions.excellent': (NarratorCategory.conditions, null),
    'equipment.tilt': (NarratorCategory.equipment, Duration(hours: 6)),
    'equipment.focus_drift': (
      NarratorCategory.equipment,
      Duration(minutes: 20),
    ),
    'equipment.gradient': (NarratorCategory.equipment, null),
    'equipment.guiding_degraded': (
      NarratorCategory.equipment,
      Duration(minutes: 15),
    ),
    'quality.clipping': (NarratorCategory.quality, null),
    'quality.reject_burst': (NarratorCategory.quality, null),
    'quality.solve_drop': (NarratorCategory.quality, Duration(minutes: 15)),
    'quality.pipeline_failure': (
      NarratorCategory.quality,
      Duration(minutes: 10),
    ),
    'quality.integration_interrupted': (NarratorCategory.quality, null),
  };

  test('every event type keeps its stored name, category and cooldown', () {
    expect({
      for (final t in NarratorEventType.values)
        t.wire: (t.category, t.cooldown),
    }, stored);
  });

  test('a stored name starts with its family', () {
    for (final type in NarratorEventType.values) {
      expect(type.wire, startsWith('${type.family.wire}.'));
    }
  });

  test('the open-time report writes the interrupted-pass type', () {
    expect(
      NarratorEventType.fromWire(kInterruptedPassEventType),
      NarratorEventType.integrationInterrupted,
    );
  });

  test('a stage-qualified pipeline failure reads as its type', () {
    for (final stage in ScienceStage.values) {
      expect(
        NarratorEventType.fromWire('quality.pipeline_failure.${stage.name}'),
        NarratorEventType.pipelineFailure,
      );
    }
  });

  test('a name this build does not know reads as no type', () {
    expect(NarratorEventType.fromWire('discovery.something_new'), isNull);
    expect(NarratorEventType.fromWire('quality.clipping_x'), isNull);
    expect(NarratorEventType.fromWire(''), isNull);
  });

  test('a pipeline failure draft is stored and gated per stage', () {
    const draft = NarratorEventDraft(
      type: NarratorEventType.pipelineFailure,
      qualifier: 'photometry',
      severity: NarratorSeverity.warning,
      headline: 'h',
      dedupeKey: 'k',
    );
    expect(draft.eventType, 'quality.pipeline_failure.photometry');
    expect(draft.category, NarratorCategory.quality);
  });
}
