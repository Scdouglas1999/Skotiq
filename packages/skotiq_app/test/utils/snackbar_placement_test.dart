// Snackbars must not paint over the global status bar.
//
// The floating snackbar anchors to the shell Scaffold, and unless something
// lifts it off the 36 dp status bar the shell pins inside that same Scaffold, a
// toast at 1600x900 goes full-bleed across all 1600 px at the window bottom,
// covering the connection chips, save path and clock for its whole lifetime.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/utils/snackbar_helper.dart';
import 'package:skotiq_app/utils/transient_bottom_inset.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

/// The painted bar, not the SnackBar element: a floating snackbar's outermost
/// render box is the [Padding] that carries its margin, so measuring the
/// SnackBar itself always reports the full window width.
Rect _barRect(WidgetTester tester) => tester.getRect(
      find
          .descendant(
            of: find.byType(SnackBar),
            matching: find.byType(Material),
          )
          .first,
    );

Future<BuildContext> _pumpHost(
  WidgetTester tester, {
  Widget? body,
  bool touchDevice = false,
}) async {
  late BuildContext captured;
  await tester.pumpWidget(
    ShellLayoutScope(
      touchDevice: touchDevice,
      drawsWindowFrame: !touchDevice,
      child: MaterialApp(
        theme: SkotiqTheme.dark,
        home: Scaffold(
          body: Builder(
            builder: (context) {
              captured = context;
              return body ?? const SizedBox.expand();
            },
          ),
        ),
      ),
    ),
  );
  return captured;
}

void main() {
  setUp(() => TransientBottomInset.currentInset.value = 0);

  testWidgets(
      'baseline: an unmargined floating snackbar is the reported defect',
      (tester) async {
    // What every helper produced at HEAD (margin was null unless the screen
    // declared an inset). Kept as the measured statement of the defect: 1570 px
    // wide, bottom 10 px off the window edge, i.e. straight over the 36 dp
    // status bar.
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final context = await _pumpHost(tester);
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Glance mode on')));
    await tester.pumpAndSettle();

    final bar = _barRect(tester);
    expect(bar.width, greaterThan(1500));
    expect(bar.bottom, greaterThan(900 - ShellChromeMetrics.statusBarHeight));
  });

  testWidgets('a desktop snackbar clears the status bar and is not full-bleed',
      (tester) async {
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final context = await _pumpHost(tester);
    context
        .showInfoSnackBar('Glance mode on: session readouts use large type.');
    await tester.pumpAndSettle();

    final bar = _barRect(tester);
    // Was 1600 px wide, bottom flush with the window.
    expect(bar.width, lessThan(600),
        reason: 'a routine toast must not span the whole window');
    expect(
      bar.bottom,
      lessThanOrEqualTo(900 - ShellChromeMetrics.statusBarHeight),
      reason: 'the global status bar must stay readable while a toast is up',
    );
  });

  testWidgets('a screen-declared bottom bar still wins over the shell chrome',
      (tester) async {
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // The Imaging screen declares the distance from its capture strip's top
    // edge to the window bottom; that already includes the status bar.
    TransientBottomInset.currentInset.value = 140;
    final context = await _pumpHost(tester);
    context.showErrorSnackBar('Capture failed');
    await tester.pumpAndSettle();

    final bar = _barRect(tester);
    expect(bar.bottom, lessThanOrEqualTo(900 - 140));
  });

  testWidgets('a narrow window keeps the near-full-width bar', (tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final context = await _pumpHost(tester);
    context.showInfoSnackBar('Saved');
    await tester.pumpAndSettle();

    final bar = _barRect(tester);
    expect(bar.left, closeTo(SkotiqTokens.spaceLg, 0.5));
    expect(bar.right, closeTo(420 - SkotiqTokens.spaceLg, 0.5));
  });

  testWidgets('a tablet in portrait lifts the snackbar over its bottom bar',
      (tester) async {
    // Narrower than the tablet breakpoint, so the shell navigates from a
    // bottom bar.
    tester.view.physicalSize = const Size(744, 1133);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final context = await _pumpHost(tester, touchDevice: true);
    expect(ShellLayout.of(context).navigation, ShellNavKind.bottomBar);
    context.showInfoSnackBar('Saved');
    await tester.pumpAndSettle();

    final bar = _barRect(tester);
    expect(bar.bottom, lessThanOrEqualTo(1133 - BottomNavMetrics.barHeight));
  });

  testWidgets(
      'a tablet on the sidebar shell lifts the snackbar over the sidebar '
      'shell bottom chrome', (tester) async {
    // At the tablet breakpoint and wider the shell navigates from the
    // sidebar, so there is no bottom bar to clear.
    tester.view.physicalSize = const Size(800, 1280);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final context = await _pumpHost(tester, touchDevice: true);
    expect(ShellLayout.of(context).navigation, ShellNavKind.sideBar);
    context.showInfoSnackBar('Saved');
    await tester.pumpAndSettle();

    final bar = _barRect(tester);
    expect(
      bar.bottom,
      lessThanOrEqualTo(
        1280 -
            ShellChromeMetrics.contentStackBottomChromeHeight(
              useBottomNav: false,
            ),
      ),
    );
  });

  testWidgets('a messenger kept across an await places its snackbar the same',
      (tester) async {
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final context = await _pumpHost(tester);
    final messenger = ScaffoldMessenger.of(context);
    messenger.showWarningSnackBar('Undo expired: the host changed.');
    await tester.pumpAndSettle();

    final bar = _barRect(tester);
    expect(bar.width, lessThan(600));
    expect(
      bar.bottom,
      lessThanOrEqualTo(900 - ShellChromeMetrics.statusBarHeight),
    );
  });

  testWidgets('an offer with an action times out and can be closed',
      (tester) async {
    final context = await _pumpHost(tester);
    context.showInfoSnackBar(
      'Deleted "Light"',
      duration: const Duration(seconds: 6),
      action: SnackBarAction(label: 'Undo', onPressed: () {}),
    );
    await tester.pump();

    final bar = tester.widget<SnackBar>(find.byType(SnackBar));
    expect(bar.persist, isFalse);
    expect(bar.showCloseIcon, isTrue);
    expect(bar.duration, const Duration(seconds: 6));
  });

  testWidgets('a snackbar stays up long enough to read its message',
      (tester) async {
    final context = await _pumpHost(tester);
    context.showInfoSnackBar('Saved');
    await tester.pump();
    expect(
      tester.widget<SnackBar>(find.byType(SnackBar)).duration,
      const Duration(seconds: 3),
    );

    ScaffoldMessenger.of(context).removeCurrentSnackBar();
    context.showInfoSnackBar(
      'Drag within the same group only. Cross-group moves are not supported '
      'on phone yet; tap to edit instead.',
    );
    await tester.pump();
    final long = tester.widget<SnackBar>(find.byType(SnackBar)).duration;
    expect(long, greaterThan(const Duration(seconds: 6)));
    expect(long, lessThanOrEqualTo(const Duration(seconds: 10)));
  });
}
