// A search target on a page whose content above it loads after the page
// opens still lands near the top of the view.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/settings/widgets/settings_widgets.dart';

/// Content above the target that arrives after the page is built, as a
/// settings card does when its provider resolves.
class _LoadsLater extends StatefulWidget {
  const _LoadsLater();

  @override
  State<_LoadsLater> createState() => _LoadsLaterState();
}

class _LoadsLaterState extends State<_LoadsLater> {
  double _height = 0;

  @override
  void initState() {
    super.initState();
    Future<void>.delayed(const Duration(milliseconds: 100), () {
      if (mounted) setState(() => _height = 1500);
    });
  }

  @override
  Widget build(BuildContext context) => SizedBox(height: _height);
}

void main() {
  testWidgets('the row stays revealed when content above it loads late',
      (tester) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsRowHighlight(
            rowTitle: 'Target row',
            child: SingleChildScrollView(
              child: Column(
                children: [
                  const _LoadsLater(),
                  for (var i = 0; i < 10; i++)
                    SizedBox(height: 100, child: Text('Filler $i')),
                  const SettingsSearchTarget(
                    title: 'Target row',
                    child: SizedBox(height: 48, child: Text('Target row')),
                  ),
                  const SizedBox(height: 2000),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();

    final top = tester.getTopLeft(find.text('Target row')).dy;
    expect(top, inInclusiveRange(0, 600 * 0.3));
  });

  testWidgets('the operator\'s own scroll is not undone', (tester) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsRowHighlight(
            rowTitle: 'Target row',
            child: SingleChildScrollView(
              controller: controller,
              child: Column(
                children: [
                  for (var i = 0; i < 10; i++)
                    SizedBox(height: 100, child: Text('Filler $i')),
                  const SettingsSearchTarget(
                    title: 'Target row',
                    child: SizedBox(height: 48, child: Text('Target row')),
                  ),
                  const SizedBox(height: 2000),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    controller.jumpTo(0);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(controller.offset, 0);
  });
}
