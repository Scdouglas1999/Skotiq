import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

const _phone = Size(390, 844);

/// An app whose page holds a nested navigator above a bottom bar, the shape
/// of the app shell. [onOpen] runs with a context inside the nested navigator.
Widget _shell(void Function(BuildContext) onOpen) {
  return MaterialApp(
    theme: SkotiqTheme.dark,
    home: Scaffold(
      body: Navigator(
        onGenerateRoute: (_) => MaterialPageRoute<void>(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () => onOpen(context),
              child: const Text('open'),
            ),
          ),
        ),
      ),
      bottomNavigationBar: const SizedBox(
        key: ValueKey('bar'),
        height: 64,
        child: ColoredBox(color: Colors.blue),
      ),
    ),
  );
}

Future<void> _pump(WidgetTester tester, Widget app) async {
  tester.view.physicalSize = _phone;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(app);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('opens on the root navigator, over the bottom bar, with one '
      'handle', (tester) async {
    await _pump(
      tester,
      _shell(
        (context) => showSkotiqSheet<void>(
          context: context,
          builder: (_) => const SizedBox(height: 120, child: Text('BODY')),
        ),
      ),
    );
    final nested = Navigator.of(tester.element(find.text('open')));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final sheet = find.byType(BottomSheet);
    expect(sheet, findsOneWidget);
    final navigator = Navigator.of(tester.element(sheet));
    expect(navigator, isNot(same(nested)));
    expect(
      navigator,
      same(Navigator.of(tester.element(sheet), rootNavigator: true)),
    );
    expect(tester.getRect(sheet).bottom, _phone.height);
    expect(
      tester.getRect(sheet).top,
      lessThan(tester.getRect(find.byKey(const ValueKey('bar'))).top),
    );
    expect(find.byType(SkotiqSheetHandle), findsOneWidget);

    final shape = tester.widget<BottomSheet>(sheet).shape!;
    expect(shape, isA<RoundedRectangleBorder>());
    expect(
      (shape as RoundedRectangleBorder).borderRadius,
      SkotiqSheet.borderRadius,
    );
    final barrier = tester
        .widgetList<ModalBarrier>(find.byType(ModalBarrier))
        .last;
    expect(barrier.color, SkotiqSheet.scrimColor);
  });

  testWidgets('sits on the keyboard and hides the inset from its content', (
    tester,
  ) async {
    double? contentInset;
    await _pump(
      tester,
      _shell(
        (context) => showSkotiqSheet<void>(
          context: context,
          builder: (sheetContext) {
            contentInset = MediaQuery.viewInsetsOf(sheetContext).bottom;
            return const SizedBox(height: 120, child: TextField());
          },
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();

    expect(contentInset, 0);
    final field = tester.getRect(find.byType(TextField));
    expect(field.bottom, lessThanOrEqualTo(_phone.height - 300));
  });

  testWidgets('the draggable variant hands the content a scroll controller '
      'and draws one handle', (tester) async {
    ScrollController? given;
    await _pump(
      tester,
      _shell(
        (context) => showSkotiqSheet<void>(
          context: context,
          scrollableBuilder: (_, controller) {
            given = controller;
            return ListView(
              controller: controller,
              children: [for (var i = 0; i < 60; i++) Text('row $i')],
            );
          },
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(given, isNotNull);
    expect(find.byType(DraggableScrollableSheet), findsOneWidget);
    expect(find.byType(SkotiqSheetHandle), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the draggable variant also sits on the keyboard', (
    tester,
  ) async {
    double? contentInset;
    await _pump(
      tester,
      _shell(
        (context) => showSkotiqSheet<void>(
          context: context,
          scrollableBuilder: (sheetContext, controller) {
            contentInset = MediaQuery.viewInsetsOf(sheetContext).bottom;
            return ListView(
              controller: controller,
              children: const [TextField()],
            );
          },
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();

    expect(contentInset, 0);
    expect(
      tester.getRect(find.byType(DraggableScrollableSheet)).bottom,
      lessThanOrEqualTo(_phone.height - 300),
    );
  });

  testWidgets('a plain showModalBottomSheet takes the same look from the '
      'theme', (tester) async {
    await _pump(
      tester,
      _shell(
        (context) => showModalBottomSheet<void>(
          context: context,
          builder: (_) => const SizedBox(height: 120),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final theme = Theme.of(tester.element(find.byType(BottomSheet)));
    final sheetTheme = theme.bottomSheetTheme;
    expect(sheetTheme.modalBarrierColor, SkotiqSheet.scrimColor);
    expect(sheetTheme.dragHandleSize, SkotiqSheet.handleSize);
    final shape = sheetTheme.shape! as RoundedRectangleBorder;
    expect(shape.borderRadius, SkotiqSheet.borderRadius);
    expect(
      sheetTheme.modalBackgroundColor,
      tester.element(find.byType(BottomSheet)).skotiqColors.surface,
    );
  });
}
