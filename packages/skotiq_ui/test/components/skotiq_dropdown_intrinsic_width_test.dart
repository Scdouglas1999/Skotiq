// A select answers intrinsic width queries.
//
// Bars that size to their content (the Imaging capture bar, an AlertDialog's
// body) measure their children through IntrinsicWidth. A select inside one has
// to report the width it lays out at: refusing the query asserts in debug and
// measures as zero in release, which clips whatever follows it.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

void main() {
  const items = <String>['Auto', 'Midtone transfer', 'Arcsinh'];

  Widget host(Widget child) => MaterialApp(
    theme: SkotiqTheme.dark,
    home: Scaffold(body: Center(child: child)),
  );

  Widget select() => SkotiqDropdown(
    value: 'Midtone transfer',
    items: items,
    dense: true,
    onChanged: (_) {},
  );

  Future<double> shrinkWrappedWidth(WidgetTester tester) async {
    await tester.pumpWidget(
      host(Row(mainAxisSize: MainAxisSize.min, children: [select()])),
    );
    return tester.getSize(find.byType(SkotiqDropdown)).width;
  }

  testWidgets(
    'inside IntrinsicWidth a select measures the width it lays out at',
    (tester) async {
      final natural = await shrinkWrappedWidth(tester);
      expect(natural, greaterThan(0));

      await tester.pumpWidget(
        host(
          IntrinsicWidth(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [select(), const SizedBox(width: 40, height: 8)],
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      final box = tester.renderObject<RenderBox>(find.byType(SkotiqDropdown));
      expect(box.getMaxIntrinsicWidth(double.infinity), natural);
      expect(tester.getSize(find.byType(SkotiqDropdown)).width, natural);
      expect(
        tester.getSize(find.byType(IntrinsicWidth)).width,
        natural + 40,
        reason: 'the bar is as wide as the select plus what follows it',
      );
    },
  );

  testWidgets('given a width, a select fills it', (tester) async {
    await tester.pumpWidget(host(SizedBox(width: 220, child: select())));
    expect(tester.getSize(find.byType(SkotiqDropdown)).width, 220);
  });
}
