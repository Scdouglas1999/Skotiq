// The phone's search and the plan panel's search field follow one rule:
// typed coordinates are offered as a place to go, and text too short to
// search drops the previous results.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/planetarium/widgets/mobile_widgets.dart';
import 'package:skotiq_app/screens/planetarium/widgets/search_header.dart';
import 'package:skotiq_planetarium/skotiq_planetarium.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

void main() {
  testWidgets('typed coordinates fly the sky there and close the sheet',
      (tester) async {
    final scrollController = ScrollController();
    addTearDown(scrollController.dispose);
    var closed = 0;

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: Scaffold(
            body: Builder(
              builder: (context) => SizedBox(
                height: 600,
                child: MobileSearchSheet(
                  colors: SkotiqColors.of(context),
                  scrollController: scrollController,
                  onObjectSelected: (_) {},
                  onCoordinatesChosen: () => closed++,
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.enterText(find.byType(TextField), 'RA 5h 35m Dec -5 23');
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Go to coordinates'), findsOneWidget);
    await tester.tap(find.text('Go to coordinates'));
    await tester.pump();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(MobileSearchSheet)),
    );
    final request = container.read(flyToRequestProvider);
    expect(request, isNotNull);
    expect(request!.target.ra, closeTo(5 + 35 / 60, 1e-9));
    expect(request.target.dec, closeTo(-(5 + 23 / 60), 1e-9));
    expect(closed, 1);
    expect(container.read(objectSearchProvider).query, isEmpty,
        reason: 'coordinates are not sent to the name search');
  });

  testWidgets('the plan panel field drops results when the text gets too short',
      (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: Scaffold(
            body: Builder(
              builder: (context) => SearchHeader(
                colors: SkotiqColors.of(context),
                controller: controller,
                showResultSuggestions: false,
                onSearch: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(SearchHeader)),
    );

    await tester.enterText(find.byType(TextField), 'M4');
    await tester.pump(const Duration(milliseconds: 400));
    expect(container.read(objectSearchProvider).query, 'M4');

    await tester.enterText(find.byType(TextField), 'M');
    await tester.pump(const Duration(milliseconds: 400));
    expect(container.read(objectSearchProvider).query, isEmpty);
  });

  testWidgets('moving the caret in a one-letter query keeps its results',
      (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: Scaffold(
            body: Builder(
              builder: (context) => Consumer(
                builder: (context, ref, _) => SearchHeader(
                  colors: SkotiqColors.of(context),
                  controller: controller,
                  showResultSuggestions: false,
                  onSearch: (query) =>
                      ref.read(objectSearchProvider.notifier).search(query),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(SearchHeader)),
    );

    await tester.enterText(find.byType(TextField), 'M');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump(const Duration(milliseconds: 400));
    expect(container.read(objectSearchProvider).query, 'M');

    controller.selection = const TextSelection.collapsed(offset: 0);
    await tester.pump(const Duration(milliseconds: 400));
    expect(container.read(objectSearchProvider).query, 'M');
  });
}
