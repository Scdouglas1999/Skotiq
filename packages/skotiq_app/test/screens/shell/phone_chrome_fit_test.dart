// The phone shell's chrome fits the phone it runs on: the operator's own text
// size is used as set, a toast stays inside the screen on the narrowest
// phones, and the command palette's rows are finger-sized and stay above the
// keyboard. The autofocus card fits a phone on its side.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/shell/app_shell.dart';
import 'package:skotiq_app/screens/shell/command_palette/command_palette.dart';
import 'package:skotiq_app/screens/shell/widgets/autofocus_progress_overlay.dart';
import 'package:skotiq_app/screens/shell/widgets/notification_toast_overlay.dart';
import 'package:skotiq_app/screens/shell/widgets/side_navigation.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/utils.dart' show DeviceTraits;
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/mock_database.dart' show inMemoryDatabaseOverride;
import '../../harness/pump_app_screen.dart';

class _PinnedSafetyNotifier extends WeatherSafetyNotifier {
  _PinnedSafetyNotifier(super.ref) {
    // ignore: invalid_use_of_protected_member
    super.state = const WeatherSafetyState(
      status: WeatherSafetyStatus.safe,
      actions: WeatherSafetyActions(),
      currentAlertLevel: AlertLevel.clear,
      dataSource: SafetyDataSource.unavailable,
      monitoringEnabled: false,
    );
    _pinned = true;
  }

  bool _pinned = false;

  @override
  set state(WeatherSafetyState value) {
    if (_pinned) return;
    super.state = value;
  }
}

/// What the routed screen sees of the text scale.
class _ScaleProbe extends StatelessWidget {
  const _ScaleProbe();

  static double? scaleOf14;

  @override
  Widget build(BuildContext context) {
    scaleOf14 = MediaQuery.textScalerOf(context).scale(14);
    return const Text('Routed content');
  }
}

ThemeData get _android =>
    SkotiqTheme.dark.copyWith(platform: TargetPlatform.android);

const _longMessage = 'The camera stopped answering during the exposure and '
    'the frame was not saved. Check the USB cable and the power to the '
    'camera, then start the sequence again from the step that failed.';

void main() {
  group('text scale', () {
    setUp(() => DeviceTraits.debugOverride = DeviceTraits.phone);
    tearDown(() => DeviceTraits.debugOverride = null);

    for (final width in [320.0, 360.0]) {
      testWidgets('a ${width.toInt()} dp phone uses the OS text scale as set',
          (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = 1.3;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

        final handle = await pumpAppScreen(
          tester,
          const AppShell(child: _ScaleProbe()),
          size: Size(width, 740),
          settle: false,
          extraOverrides: [
            activeTransientAlertsProvider.overrideWith(
              (ref) => Stream.value(const <TransientAlert>[]),
            ),
            railWeatherUnsafeProvider.overrideWithValue(false),
            railAnyDeviceConnectedProvider.overrideWithValue(true),
            weatherSafetyProvider.overrideWith(_PinnedSafetyNotifier.new),
          ],
          registerTearDown: false,
        );
        addTearDown(handle.database.close);
        await tester.pump(const Duration(milliseconds: 200));

        expect(_ScaleProbe.scaleOf14, closeTo(14 * 1.3, 0.001));
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 10));
        handle.container.dispose();
        await tester.pump(const Duration(milliseconds: 10));
      });
    }
  });

  group('toast', () {
    for (final width in [320.0, 360.0]) {
      testWidgets('a long error toast stays inside a ${width.toInt()} dp phone',
          (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = Size(width, 700);
        addTearDown(tester.view.reset);
        final container =
            ProviderContainer(overrides: [inMemoryDatabaseOverride()]);
        addTearDown(container.dispose);
        container.read(uiNotificationProvider.notifier).showError(
              _longMessage,
              title: 'Capture failed',
              duration: const Duration(minutes: 1),
            );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: _android,
              home: const Scaffold(
                body: Stack(children: [NotificationToastOverlay()]),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 400));

        final card = tester.getRect(
          find
              .ancestor(
                of: find.textContaining('The camera stopped'),
                matching: find.byType(InkWell),
              )
              .first,
        );
        expect(card.left, greaterThanOrEqualTo(SkotiqTokens.spaceSm));
        expect(card.right, lessThanOrEqualTo(width - SkotiqTokens.spaceSm));
        expect(card.bottom, lessThanOrEqualTo(700));
        // Centered on a phone.
        expect(card.center.dx, closeTo(width / 2, 1));
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 400));
      });
    }
  });

  group('command palette', () {
    testWidgets('rows are at least the touch minimum tall on a phone',
        (tester) async {
      await pumpAppScreen(
        tester,
        const CommandPalette(),
        size: const Size(360, 740),
        theme: _android,
      );
      final rows = find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.selected != null,
      );
      expect(rows, findsWidgets);
      expect(
        tester.getSize(rows.first).height,
        greaterThanOrEqualTo(SkotiqTokens.minTouchTarget),
      );
    });

    testWidgets('rows keep their dense height under a pointer',
        (tester) async {
      await pumpAppScreen(
        tester,
        const CommandPalette(),
        theme: SkotiqTheme.dark.copyWith(platform: TargetPlatform.linux),
      );
      final rows = find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.selected != null,
      );
      expect(
        tester.getSize(rows.first).height,
        CommandPalette.pointerRowHeight,
      );
    });

    testWidgets('the palette stays above the keyboard', (tester) async {
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await pumpAppScreen(
        tester,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showCommandPalette(context),
            child: const Text('Open'),
          ),
        ),
        size: const Size(360, 740),
        theme: _android,
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      final palette = tester.getRect(find.byType(CommandPalette));
      expect(palette.bottom, lessThanOrEqualTo(740 - 300));
      expect(palette.top, lessThan(96));
      expect(tester.takeException(), isNull);
    });
  });

  group('autofocus card', () {
    testWidgets('a toast stands above the autofocus pill on a phone',
        (tester) async {
      final handle = await pumpAppScreen(
        tester,
        const Stack(
          children: [AutofocusProgressOverlay(), NotificationToastOverlay()],
        ),
        size: const Size(360, 700),
        theme: _android,
        settle: false,
      );
      handle.container
          .read(autofocusOverlayProvider.notifier)
          .onAutofocusStarted();
      handle.container.read(uiNotificationProvider.notifier).showError(
            _longMessage,
            duration: const Duration(minutes: 1),
          );
      await tester.pump(const Duration(milliseconds: 400));

      final pill = tester.getRect(
        find.ancestor(
          of: find.textContaining('AF:'),
          matching: find.byType(AnimatedContainer),
        ),
      );
      final toast = tester.getRect(
        find
            .ancestor(
              of: find.textContaining('The camera stopped'),
              matching: find.byType(InkWell),
            )
            .first,
      );
      expect(toast.bottom, lessThanOrEqualTo(pill.top));
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 400));
    });

    testWidgets('opened on a phone on its side at large text, the card fits',
        (tester) async {
      const size = Size(800, 300);
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final handle = await pumpAppScreen(
        tester,
        const Stack(children: [AutofocusProgressOverlay()]),
        size: size,
        theme: _android,
        settle: false,
      );
      handle.container
          .read(autofocusOverlayProvider.notifier)
          .onAutofocusStarted();
      await tester.pump();

      await tester.tap(find.textContaining('AF:'));
      // Frame by frame, so the card is laid out while it grows open too.
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(find.text('Autofocus'), findsOneWidget);
      final card = tester.getRect(
        find.ancestor(
          of: find.text('Autofocus'),
          matching: find.byType(AnimatedContainer),
        ),
      );
      expect(card.top, greaterThanOrEqualTo(0));
      expect(card.bottom, lessThanOrEqualTo(size.height));
      expect(card.left, greaterThanOrEqualTo(0));
      expect(card.right, lessThanOrEqualTo(size.width));
      // Its buttons are finger-sized.
      expect(
        tester.getSize(find.byTooltip('Minimize')).height,
        greaterThanOrEqualTo(SkotiqTokens.minTouchTarget),
      );
      expect(tester.takeException(), isNull);
    });
  
    testWidgets('the phone pill keeps its count whole at large text',
        (tester) async {
      // The app's text face, so the label is as wide as on a phone.
      await tester.runAsync(() async {
        final bytes = File('../skotiq_ui/assets/fonts/HankenGrotesk-VF.ttf')
            .readAsBytesSync();
        await (FontLoader(SkotiqTypography.fontFamily)
              ..addFont(Future.value(ByteData.view(bytes.buffer))))
            .load();
      });
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final handle = await pumpAppScreen(
        tester,
        const Stack(children: [AutofocusProgressOverlay()]),
        size: const Size(360, 700),
        theme: _android,
        settle: false,
      );
      handle.container.read(autofocusOverlayProvider.notifier).applyHostState(
            const AutofocusOverlayState(
              isRunning: true,
              isVisible: true,
              currentPoint: 10,
              totalPoints: 12,
              status: 'Measuring point 10',
            ),
          );
      await tester.pump(const Duration(milliseconds: 300));
      final label =
          tester.renderObject<RenderParagraph>(find.text('AF: 10/12'));
      expect(label.didExceedMaxLines, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('taps beside the card still reach the screen under it',
        (tester) async {
      var taps = 0;
      final handle = await pumpAppScreen(
        tester,
        Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => taps++,
              ),
            ),
            const AutofocusProgressOverlay(),
          ],
        ),
        size: const Size(360, 700),
        theme: _android,
        settle: false,
      );
      handle.container
          .read(autofocusOverlayProvider.notifier)
          .onAutofocusStarted();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('AF:'), findsOneWidget);

      await tester.tapAt(const Offset(180, 100));
      await tester.pump();
      expect(taps, 1);
    });
  });

  group('command palette on its side', () {
    for (final query in ['', 'zzzzqqq']) {
      testWidgets(
          'a phone on its side with the keyboard up fits '
          '${query.isEmpty ? 'the results' : 'the empty state'}',
          (tester) async {
        tester.view.viewInsets = const FakeViewPadding(bottom: 200);
        addTearDown(tester.view.resetViewInsets);
        await pumpAppScreen(
          tester,
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showCommandPalette(context),
              child: const Text('Open'),
            ),
          ),
          size: const Size(800, 360),
          theme: _android,
        );
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        if (query.isNotEmpty) {
          await tester.enterText(find.byType(TextField), query);
          await tester.pumpAndSettle();
        }
        final palette = tester.getRect(find.byType(CommandPalette));
        expect(palette.bottom, lessThanOrEqualTo(360 - 200));
        expect(tester.takeException(), isNull);
      });
    }
  });
}
