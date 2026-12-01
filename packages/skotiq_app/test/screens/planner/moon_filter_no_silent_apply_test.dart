// The shared angle-filter sheet must not apply a value the user never chose.
//
// With the filter unset the moon chip reads "Moon: any" while
// `initial: value ?? 30.0` opens the sheet with its slider parked at 30° and its
// readout showing "30°", so Apply without touching anything commits 30°: the
// chip flips to "Moon ≥ 30" and the candidate count drops from 1202 to 1174 on a
// limit nobody set. A filter that silently narrows results is the worst form of
// this, because the targets it removes look like they simply are not up tonight.
//
// The sheet keeps 30° as the slider's starting POSITION (a genuinely useful
// hint, and for the altitude chip it is derived from the horizon profile) but
// reads "Any" and disables Apply until the slider moves, so a limit can only be
// committed deliberately. The altitude chip shares this sheet, which is why the
// rule lives in the sheet rather than in one call site.
//
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import 'planner_screen_harness.dart';

void main() {
  /// Opens the moon chip's sheet on the Plan screen, after setting the filter
  /// to [current] (null: no limit).
  Future<ProviderContainer> openSheet(
    WidgetTester tester, {
    double? current,
  }) async {
    final container = await pumpPlannerScreen(tester);
    if (current != null) {
      final filters = container.read(suggestionFilterProvider.notifier);
      filters.state = filters.state.copyWith(minMoonDistance: () => current);
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text(
      current == null ? 'Moon: any' : 'Moon ≥ ${current.toStringAsFixed(0)}°',
    ));
    await tester.pumpAndSettle();
    return container;
  }

  SkotiqButton applyButton(WidgetTester tester) => tester.widget<SkotiqButton>(
        find.ancestor(
          of: find.text('Apply'),
          matching: find.byType(SkotiqButton),
        ),
      );

  testWidgets('an unset filter opens reporting "Any", with Apply disabled',
      (tester) async {
    await openSheet(tester);

    expect(
      find.text('Any'),
      findsOneWidget,
      reason: 'the sheet must not display a limit for a filter that has none',
    );
    expect(
      find.text('30°'),
      findsNothing,
      reason:
          'showing 30° makes an invented value look like the current setting',
    );
    expect(
      find.text('No limit is set. Drag the slider to choose one.'),
      findsOneWidget,
    );
    expect(
      applyButton(tester).onPressed,
      isNull,
      reason: 'an enabled Apply here is exactly what silently committed 30°',
    );
    await settleProviderTeardown(tester);
  });

  testWidgets('moving the slider enables Apply and reports the real value',
      (tester) async {
    await openSheet(tester);

    await tester.drag(find.byType(Slider), const Offset(120, 0));
    await tester.pumpAndSettle();

    expect(
      find.text('Any'),
      findsNothing,
      reason: 'once touched the sheet reports the value it will apply',
    );
    expect(
      find.text('No limit is set. Drag the slider to choose one.'),
      findsNothing,
    );
    expect(
      applyButton(tester).onPressed,
      isNotNull,
      reason: 'a deliberate choice must still be applicable',
    );
    await settleProviderTeardown(tester);
  });

  testWidgets('an already-set filter is applicable immediately and unchanged',
      (tester) async {
    // Re-applying an existing limit unchanged is a harmless no-op, so an ACTIVE
    // filter must not be forced to touch the slider first.
    await openSheet(tester, current: 45.0);

    expect(find.text('45°'), findsOneWidget);
    expect(find.text('Any'), findsNothing);
    expect(applyButton(tester).onPressed, isNotNull);
    await settleProviderTeardown(tester);
  });

  testWidgets('Clear stays reachable from an unset sheet', (tester) async {
    // Clear must work even while Apply is disabled, or an unset sheet is a dead
    // end the user can only dismiss.
    final container = await openSheet(tester);

    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();

    expect(find.text('Minimum moon separation'), findsNothing,
        reason: 'Clear closes the sheet');
    expect(container.read(suggestionFilterProvider).minMoonDistance, isNull);
    expect(find.text('Moon: any'), findsOneWidget);
    await settleProviderTeardown(tester);
  });
}
