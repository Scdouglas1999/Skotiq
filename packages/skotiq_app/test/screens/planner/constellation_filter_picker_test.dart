// The constellation filter must be usable by someone who does not have the
// IAU abbreviation table memorized.
//
// It is a searchable dialog showing the full name with the abbreviation in tow,
// so both spellings match. A bare DropdownButton lists up to 88 abbreviation-
// only rows with no type-ahead.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_astro/skotiq_astro.dart' show constellationFullName;
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import 'planner_screen_harness.dart';

void main() {
  const available = ['And', 'Aql', 'CVn', 'Cas', 'Cyg', 'UMa'];

  /// Opens the picker from Plan > More, with [selected] already the filter.
  Future<ProviderContainer> openPicker(
    WidgetTester tester, {
    String? selected,
  }) async {
    final container =
        await pumpPlannerScreen(tester, constellations: available);
    if (selected != null) {
      final filters = container.read(suggestionFilterProvider.notifier);
      filters.state =
          filters.state.copyWith(selectedConstellations: {selected});
      await tester.pumpAndSettle();
    }
    await tester.tap(find.textContaining('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(
      selected == null ? 'Constellation: any' : constellationFullName(selected),
    ));
    await tester.pumpAndSettle();
    return container;
  }

  testWidgets('rows show the full name, not a bare abbreviation',
      (tester) async {
    await openPicker(tester);

    expect(find.text('Canes Venatici (CVn)'), findsOneWidget);
    expect(find.text('Andromeda (And)'), findsOneWidget);
    // The redundant per-row prefix is gone.
    expect(find.textContaining('Constellation: And'), findsNothing);
    await settleProviderTeardown(tester);
  });

  testWidgets('typing a full name filters the list and picks the abbreviation',
      (tester) async {
    final container = await openPicker(tester);

    await tester.enterText(
      find.descendant(
        of: find.byType(Dialog),
        matching: find.byType(TextField),
      ),
      'ursa',
    );
    await tester.pumpAndSettle();

    expect(find.text('Ursa Major (UMa)'), findsOneWidget);
    expect(find.text('Andromeda (And)'), findsNothing);

    await tester.tap(find.text('Ursa Major (UMa)'));
    await tester.pumpAndSettle();

    // The filter still speaks abbreviations — that is what catalog rows store.
    expect(
      container.read(suggestionFilterProvider).selectedConstellations,
      {'UMa'},
    );
    await settleProviderTeardown(tester);
  });

  testWidgets('search also matches the abbreviation', (tester) async {
    await openPicker(tester);

    await tester.enterText(
      find.descendant(
        of: find.byType(Dialog),
        matching: find.byType(TextField),
      ),
      'cvn',
    );
    await tester.pumpAndSettle();

    expect(find.text('Canes Venatici (CVn)'), findsOneWidget);
    expect(find.text('Cassiopeia (Cas)'), findsNothing);
    await settleProviderTeardown(tester);
  });

  testWidgets('"Any constellation" clears the filter; a dismiss keeps it',
      (tester) async {
    var container = await openPicker(tester, selected: 'Cyg');

    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(
      container.read(suggestionFilterProvider).selectedConstellations,
      {'Cyg'},
      reason: 'a barrier dismiss is not a choice',
    );
    await settleProviderTeardown(tester);

    container = await openPicker(tester, selected: 'Cyg');
    await tester.tap(find.widgetWithText(SkotiqButton, 'Any constellation'));
    await tester.pumpAndSettle();

    expect(
      container.read(suggestionFilterProvider).selectedConstellations,
      isEmpty,
    );
    await settleProviderTeardown(tester);
  });
}
