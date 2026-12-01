// The stacking panel asks the same question as the live Darkroom beside it:
// is this process the imaging host? A client that has not reached its host yet
// stacks nothing of its own, so it is offered the host's stacker, like a linked
// client, and never a local file or session stack.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/imaging/widgets/stacking_panel.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/mock_database.dart' show inMemoryDatabaseOverride;

Future<void> _pumpPanel(WidgetTester tester, LaunchRole role) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(420, 1600);
  addTearDown(() {
    tester.view.resetDevicePixelRatio();
    tester.view.resetPhysicalSize();
  });
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        inMemoryDatabaseOverride(),
        launchRoleProvider.overrideWithValue(role),
        connectedCameraIdProvider.overrideWithValue(null),
      ],
      child: MaterialApp(
        theme: SkotiqTheme.dark,
        home: const Scaffold(
          body: SingleChildScrollView(
            child: StackingPanel(colors: SkotiqColors.dark),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

/// Drift closes the panel's session queries on a timer once it unmounts.
Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(milliseconds: 10));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final role in [LaunchRole.linkedClient, LaunchRole.mobile]) {
    testWidgets('${role.name} before its link is offered the host stacker',
        (tester) async {
      await _pumpPanel(tester, role);

      expect(
        find.textContaining('Stacking runs on the imaging host'),
        findsOneWidget,
      );
      expect(find.text('Start stacking'), findsOneWidget);
      expect(
          find.byKey(const ValueKey('stacking_panel_arm_btn')), findsNothing);
      expect(find.text('Start from a file…'), findsNothing);
      expect(find.text('Stack & Share on imaging host'), findsOneWidget);
      await _unmount(tester);
    });
  }

  testWidgets('the host itself is offered its own stacker', (tester) async {
    await _pumpPanel(tester, LaunchRole.hostGui);

    expect(
      find.textContaining('Stacking runs on the imaging host'),
      findsNothing,
    );
    expect(
        find.byKey(const ValueKey('stacking_panel_arm_btn')), findsOneWidget);
    await _unmount(tester);
  });
}
