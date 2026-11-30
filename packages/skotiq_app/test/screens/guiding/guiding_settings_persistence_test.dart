// The dither and settle settings are edited in one place, GuideSettleSettings,
// on the Guiding screen and in Imaging's guiding panel. It shows the stored
// values a run and every start of guiding use, holds new ones to a sequence
// step's bounds and follows a save made elsewhere.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/guiding/guiding_screen.dart';
import 'package:skotiq_app/screens/guiding/widgets/guide_settle_settings.dart';
import 'package:skotiq_app/screens/imaging/widgets/guiding_panel.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/settings.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/pump_app_screen.dart';

// The settings notifier the screens below also read; the editor itself reads
// the stored dither rows.
class _SeedSettings extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() async => const AppSettingsState();
}

int _settingsLoadAttempts = 0;

class _FailingSettingsLoad extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() async {
    _settingsLoadAttempts++;
    throw StateError('guiding settings unavailable');
  }
}

Finder _field(String key) => find.descendant(
      of: find.byKey(ValueKey('guide-settle-$key')),
      matching: find.byType(EditableText),
    );

String _text(WidgetTester tester, String key) =>
    tester.widget<EditableText>(_field(key)).controller.text;

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<HarnessHandle> _pumpEditor(
  WidgetTester tester, {
  Map<String, String> rows = const {},
}) async {
  final handle = await pumpAppScreen(
    tester,
    const SingleChildScrollView(child: GuideSettleSettings()),
    settle: false,
    extraOverrides: [appSettingsProvider.overrideWith(_SeedSettings.new)],
  );
  await tester.runAsync(() async {
    await handle.database.settingsDao.setSettings(rows);
    handle.container.invalidate(sequencerDefaultsProvider);
    await handle.container
        .read(sequencerDefaultsProvider.notifier)
        .ensureLoaded();
  });
  await _settle(tester);
  return handle;
}

void _drainOverflow(WidgetTester tester) {
  expect(tester.takeException(), isNull);
}

void main() {
  testWidgets('the editor shows the stored settle and dither settings',
      (tester) async {
    final handle = await _pumpEditor(tester, rows: const {
      'sequencer_dither_pixels': '3.5',
      'sequencer_dither_settle_pixels': '0.8',
      'sequencer_dither_settle_time': '12.0',
      'sequencer_dither_settle_timeout': '95.0',
    });
    _drainOverflow(tester);

    expect(_text(tester, 'dither-amount'), '3.5');
    expect(_text(tester, 'threshold'), '0.8');
    expect(_text(tester, 'time'), '12');
    expect(_text(tester, 'timeout'), '95');
    final settle = handle.container.read(guideSettleProvider);
    expect(
      [
        settle.ditherPixels,
        settle.pixels,
        settle.seconds,
        settle.timeoutSeconds
      ],
      [3.5, 0.8, 12.0, 95.0],
      reason: 'what the editor shows is what guiding is commanded with',
    );
  });

  testWidgets('a value past the bounds is held to a sequence step\'s range',
      (tester) async {
    final handle = await _pumpEditor(tester);

    await tester.enterText(_field('timeout'), '999');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _settle(tester);
    await tester.enterText(_field('threshold'), '99');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _settle(tester);

    final settle = handle.container.read(guideSettleProvider);
    expect(settle.timeoutSeconds, NodeFieldLimits.settleTimeoutSecs.max);
    expect(settle.pixels, NodeFieldLimits.settlePixels.max);
  });

  testWidgets('a setting saved elsewhere shows in an open editor',
      (tester) async {
    final handle = await _pumpEditor(tester);

    await tester.runAsync(() async {
      await handle.container
          .read(sequencerDefaultsProvider.notifier)
          .updateDitherDefaults(settleTime: 25);
    });
    await _settle(tester);

    expect(_text(tester, 'time'), '25');
    expect(_text(tester, 'threshold'), '1.5');
  });

  testWidgets('the Guiding screen and Imaging edit with the same editor',
      (tester) async {
    await pumpAppScreen(
      tester,
      const GuidingScreen(),
      settle: false,
      extraOverrides: [appSettingsProvider.overrideWith(_SeedSettings.new)],
    );
    await _settle(tester);
    _drainOverflow(tester);
    expect(find.byType(GuideSettleSettings), findsOneWidget);

    await pumpAppScreen(
      tester,
      SingleChildScrollView(
        child: GuidingPanel(colors: SkotiqColors.dark),
      ),
      settle: false,
      extraOverrides: [appSettingsProvider.overrideWith(_SeedSettings.new)],
    );
    await _settle(tester);
    expect(find.byType(GuideSettleSettings), findsOneWidget);
  });

  testWidgets('a settings outage says so and offers a retry', (tester) async {
    _settingsLoadAttempts = 0;

    await pumpAppScreen(
      tester,
      const GuidingScreen(),
      settle: false,
      extraOverrides: [
        appSettingsProvider.overrideWith(_FailingSettingsLoad.new),
      ],
    );
    await tester.pump();
    await tester.pump();
    _drainOverflow(tester);

    expect(
      find.textContaining('Guiding defaults unavailable'),
      findsOneWidget,
    );
    expect(_settingsLoadAttempts, 1);

    await tester.tap(find.widgetWithText(SkotiqButton, 'Retry'));
    await tester.pump();
    await tester.pump();
    expect(_settingsLoadAttempts, 2);
  });
}
