// Build plans written by the 9.5 code (test_fixtures/persisted_values/
// darkroom_build_plan.json, made by its own writers) still read, and read
// back to the same JSON: they live in `build_jobs.v1`, each build folder's
// `plan.json` and `report.json`, and the masters' settings.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/services.dart';

import '../harness/fixture.dart';

void main() {
  final base =
      fixture('persisted_values/darkroom_build_plan.json')
          as Map<String, dynamic>;
  Map<String, dynamic> map(String key) =>
      Map<String, dynamic>.from(base[key] as Map);

  test('a plan the planner wrote reads back to the same text', () {
    for (final key in ['plan_fresh', 'plan_without_lights']) {
      final plan = DarkroomBuildPlan.fromJson(map(key));
      expect(jsonEncode(plan.toJson()), base['${key}_encoded'], reason: key);
    }
  });

  test('a plan in the older shape reads as the old reader read it', () {
    final input = DarkroomBuildPlan.fromJson(map('plan_legacy_input'));
    final stored = DarkroomBuildPlan.fromJson(map('plan_legacy_read'));
    expect(input.toJson(), map('plan_legacy_read'));
    expect(stored.toJson(), map('plan_legacy_read'));
    expect(input.minOverlap, 1.0);
    expect(input.minRetainedArea, defaultMinRetainedArea);
    expect(input.groups.single.groupId, '/ROOT/old/Ha_1.fits');
    expect(input.lights.map((l) => l.exposureSec), [300.0, 300.0]);
    expect(input.lights.last.side, 'West');
    expect(input.excluded, isEmpty);
    expect(input.noFlatFilters, isNull);
  });

  test('the typed parts are the parts the planner wrote', () {
    final plan = DarkroomBuildPlan.fromJson(map('plan_without_lights'));
    expect(plan.target, 'NGC891');
    expect(plan.referencePath, '/ROOT/lights/L_0.fits');
    expect(plan.filters, ['L', 'R']);
    expect(plan.minRetainedArea, .7);
    expect(plan.processing.drizzleScale, 2);
    expect(plan.noFlatFilters, ['R']);
    expect(plan.lights.map((l) => l.id), [1, 2, 3, 5]);
    expect(plan.referenceGroup.filter, 'L');
    expect(plan.groups.last.master('dark'), '/ROOT/masters/dark_300.xisf');
    expect(plan.groups.last.calibration['scaleDark'], isTrue);
    expect(plan.groups.last.hasFlat, isFalse);
    expect(plan.excluded.map((e) => (e.filter, e.path, e.reason)), [
      ('L', '/ROOT/lights/L_9.fits', 'Capture quality rejection'),
      ('R', '/ROOT/lights/R_1.fits', 'Trailed stars'),
    ]);
    expect(plan.nights, {'Night of 2026-10-22'});
  });

  test('a saved build job reads back with its plan', () {
    final saved = map('job_awaiting_review');
    final job = DarkroomBuildJob.fromJson(saved);
    expect(job.plan!.toJson(), map('plan_without_lights'));
    expect(jsonEncode(job.toJson()), jsonEncode(saved));
  });

  test('edits keep the keys this version does not know', () {
    final plan = DarkroomBuildPlan.fromJson(map('plan_legacy_input'));
    final edited = plan.withMinRetainedArea(.5);
    expect(edited.toJson()['futureField'], {'a': 1});
    expect(edited.groups.single.toJson()['note'], 'kept');
    expect(edited.lights.last.toJson()['hfr'], 2.1);
  });
}
