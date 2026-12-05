// The built-in guider's settings are one widget, opened in place on the
// desktop Guiding screen, the phone's Settings tab and Imaging's guiding
// panel, as on Equipment.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/guiding/guiding_screen.dart';
import 'package:skotiq_app/screens/imaging/widgets/guiding_panel.dart';
import 'package:skotiq_app/widgets/builtin_guider_config_form.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/harness.dart';

class _BuiltinGuiderConnected extends GuiderStateNotifier {
  _BuiltinGuiderConnected(super.ref) {
    // ignore: invalid_use_of_protected_member
    state = const GuiderState(
      connectionState: DeviceConnectionState.connected,
      deviceId: builtinGuiderDeviceId,
      deviceName: 'Built-in guider',
    );
  }
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _pumpGuiding(WidgetTester tester, Size size) async {
  await pumpAppScreen(
    tester,
    const GuidingScreen(),
    size: size,
    settle: false,
    extraOverrides: [
      guiderStateProvider.overrideWith(_BuiltinGuiderConnected.new),
      phd2StateProvider.overrideWith((ref) => Phd2State.stopped),
    ],
  );
  await _frames(tester);
}

void main() {
  testWidgets('desktop Guiding opens the built-in settings beside the controls',
      (tester) async {
    await _pumpGuiding(tester, const Size(1600, 1000));
    expect(find.byType(BuiltinGuiderSettings), findsNothing);

    await tester.tap(find.text('Guider settings'));
    await _frames(tester);

    expect(find.byType(BuiltinGuiderSettings), findsOneWidget);
    expect(find.text('Hide guider settings'), findsOneWidget);
    expect(find.text('Active'), findsOneWidget);
  });

  testWidgets('the phone Settings tab holds the same built-in settings',
      (tester) async {
    await _pumpGuiding(tester, const Size(360, 780));
    await tester.tap(find.bySemanticsLabel(RegExp('^Settings')).last);
    await _frames(tester);

    expect(find.byType(BuiltinGuiderSettings), findsOneWidget);
    expect(find.text('Active'), findsOneWidget);
  });

  testWidgets(
      'a phone reaches the settings on its Settings tab, with no '
      'second gear in the header', (tester) async {
    await _pumpGuiding(tester, const Size(360, 780));
    expect(find.byType(BuiltinGuiderSettings), findsNothing);
    expect(find.byTooltip('Guider settings'), findsNothing);

    await tester.tap(find.bySemanticsLabel(RegExp('^Settings')).first);
    await _frames(tester);

    expect(find.byType(BuiltinGuiderSettings), findsOneWidget);
  });

  testWidgets("Imaging's guiding panel holds the same built-in settings",
      (tester) async {
    await pumpAppScreen(
      tester,
      const GuidingPanel(colors: SkotiqColors.dark),
      settle: false,
      extraOverrides: [
        guiderStateProvider.overrideWith(_BuiltinGuiderConnected.new),
      ],
    );
    await _frames(tester);
    await tester.tap(find.text('Guider configuration'));
    await _frames(tester);

    expect(find.byType(BuiltinGuiderSettings), findsOneWidget);
  });
}
