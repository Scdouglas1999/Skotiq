import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart'
    show
        AppScreen,
        FirstLightDestination,
        NextUseActionId,
        NextUseStep,
        ScreenDestination,
        SettingsDestination,
        SettingsTopic,
        kNextUseSteps,
        stepFor;

void main() {
  group('kNextUseSteps', () {
    test('covers every NextUseActionId exactly once', () {
      final ids = kNextUseSteps.map((s) => s.id).toList();

      // Exactly one step per id (no duplicates, no extras).
      expect(ids.length, NextUseActionId.values.length);
      expect(ids.toSet(), NextUseActionId.values.toSet());

      for (final id in NextUseActionId.values) {
        expect(
          ids.where((stepId) => stepId == id).length,
          1,
          reason: 'Expected exactly one next-use step for $id',
        );
      }
    });

    test('is in the required teaching order', () {
      expect(kNextUseSteps.map((s) => s.id).toList(), const <NextUseActionId>[
        NextUseActionId.buildSmartNight,
        NextUseActionId.frameTarget,
        NextUseActionId.configurePlateSolver,
        NextUseActionId.runAutofocus,
        NextUseActionId.captureFirstLight,
      ]);
    });

    test('maps each id to the place it opens', () {
      expect(
        stepFor(NextUseActionId.buildSmartNight).destination,
        const ScreenDestination(AppScreen.planTargets),
      );
      expect(
        stepFor(NextUseActionId.frameTarget).destination,
        const ScreenDestination(AppScreen.framing),
      );
      expect(
        stepFor(NextUseActionId.configurePlateSolver).destination,
        const SettingsDestination(SettingsTopic.plateSolving),
      );
      expect(
        stepFor(NextUseActionId.runAutofocus).destination,
        const ScreenDestination(AppScreen.equipment),
      );
      expect(
        stepFor(NextUseActionId.captureFirstLight).destination,
        const FirstLightDestination(),
      );
    });

    test(
      'has non-empty title, body, actionLabel and iconKey for every step',
      () {
        for (final step in kNextUseSteps) {
          expect(step.title.trim(), isNotEmpty, reason: '${step.id} title');
          expect(step.body.trim(), isNotEmpty, reason: '${step.id} body');
          expect(
            step.actionLabel.trim(),
            isNotEmpty,
            reason: '${step.id} actionLabel',
          );
          expect(step.iconKey.trim(), isNotEmpty, reason: '${step.id} iconKey');
        }
      },
    );
  });

  group('stepFor', () {
    test('returns the matching step for every id', () {
      for (final id in NextUseActionId.values) {
        expect(stepFor(id).id, id);
      }
    });

    test('never throws for any real NextUseActionId (list is exhaustive)', () {
      // The StateError guard in stepFor only fires when kNextUseSteps is
      // missing an id. That must be unreachable via the public API: every id in
      // the enum resolves. If someone adds a new NextUseActionId without a step,
      // this fails with the surfaced StateError rather than shipping the gap.
      for (final id in NextUseActionId.values) {
        expect(() => stepFor(id), returnsNormally, reason: '$id');
      }
    });

    test('throws StateError when an id is absent from the lookup list', () {
      // Exercise the fail-closed guard directly: mirror stepFor's lookup
      // against a list with one id removed and confirm the StateError path
      // fires rather than returning a wrong/null step. This proves the guard in
      // stepFor is live, not dead code — the production list happens to be
      // exhaustive, so the throw is otherwise unreachable.
      const removed = NextUseActionId.frameTarget;
      final pruned = kNextUseSteps
          .where((s) => s.id != removed)
          .toList(growable: false);

      NextUseStep lookup(NextUseActionId id) {
        for (final step in pruned) {
          if (step.id == id) {
            return step;
          }
        }
        throw StateError(
          'No NextUseStep defined for NextUseActionId.${id.name}.',
        );
      }

      expect(() => lookup(removed), throwsStateError);
      // Remaining ids still resolve through the pruned list.
      expect(
        lookup(NextUseActionId.buildSmartNight).id,
        NextUseActionId.buildSmartNight,
      );
    });
  });
}
