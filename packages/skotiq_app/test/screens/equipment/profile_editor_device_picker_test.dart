// In the profile editor each device row leads with a wide device picker that
// offers the device connected now and the devices saved profiles assign, and
// names the chosen device; the display name is the secondary field.
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/equipment/dialogs/profile_editor_dialog.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/mock_database.dart' show inMemoryDatabaseOverride;

Future<ProviderContainer> _pumpNewProfile(
  WidgetTester tester, {
  Size size = const Size(1024, 900),
  EquipmentProfileModel? editing,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  final container = ProviderContainer(overrides: [inMemoryDatabaseOverride()]);
  addTearDown(container.dispose);
  await container.read(equipmentProfilesDaoProvider).createProfile(
        EquipmentProfilesCompanion.insert(
          name: 'Sim Rig',
          focuserId: const Value('sim_focuser_1'),
          focuserName: const Value('Simulated Focuser'),
        ),
      );
  container.read(cameraStateProvider.notifier)
    ..setConnecting('sim_camera_1', 'Simulated Camera')
    ..setConnected();

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: SkotiqTheme.dark,
        home: Scaffold(body: ProfileEditorDialog(profile: editing)),
      ),
    ),
  );
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  return container;
}

/// The editor watches the device slots, whose providers hold database query
/// streams; closing them schedules a zero-length timer that has to run before
/// the test ends.
Future<void> _closeEditor(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 1));
}

void main() {
  testWidgets('the picker offers the connected camera and names it once chosen',
      (tester) async {
    await _pumpNewProfile(tester);

    final picker = find.bySemanticsLabel('Camera: choose a device');
    expect(picker, findsOneWidget);
    await tester.ensureVisible(picker);
    await tester.tap(picker);
    await tester.pumpAndSettle();
    expect(find.text('Connected now'), findsOneWidget);

    await tester.tap(find.text('Simulated Camera').last);
    await tester.pumpAndSettle();

    expect(find.bySemanticsLabel('Camera: Simulated Camera'), findsOneWidget);

    await _closeEditor(tester);
  });

  testWidgets('the picker takes focus and opens on Enter', (tester) async {
    await _pumpNewProfile(tester);

    final picker = find.bySemanticsLabel('Camera: choose a device');
    await tester.ensureVisible(picker);
    final face = find.descendant(
      of: find.byType(ProfileEditorDialog),
      matching: find.text('Choose a device…'),
    );
    final node = Focus.of(tester.element(face.first));
    expect(node.canRequestFocus, isTrue);
    node.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Connected now'), findsOneWidget);

    await _closeEditor(tester);
  });

  testWidgets('the picker offers a device a saved profile assigns',
      (tester) async {
    await _pumpNewProfile(tester);

    final picker = find.bySemanticsLabel('Focuser: choose a device');
    await tester.ensureVisible(picker);
    await tester.tap(picker);
    await tester.pumpAndSettle();

    expect(find.text('Simulated Focuser'), findsOneWidget);
    expect(find.text('In Sim Rig'), findsOneWidget);

    await _closeEditor(tester);
  });

  testWidgets('the device picker is the wide control, the name the narrow one',
      (tester) async {
    await _pumpNewProfile(tester);

    final picker = tester.getSize(
      find.bySemanticsLabel('Camera: choose a device'),
    );
    final name = tester.getSize(
      find.bySemanticsLabel(RegExp('^Camera display name')),
    );
    expect(picker.width, greaterThan(name.width));

    await _closeEditor(tester);
  });

  testWidgets('on a phone an empty slot shows only its picker', (tester) async {
    await _pumpNewProfile(tester, size: const Size(411, 4000));

    final picker = find.bySemanticsLabel(RegExp('Camera: choose a device'));
    await tester.ensureVisible(picker);
    // No device chosen: no name field to fill for it.
    expect(find.bySemanticsLabel(RegExp('Camera display name')), findsNothing);

    await tester.tap(picker);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Simulated Camera').last);
    await tester.pumpAndSettle();

    expect(
      find.bySemanticsLabel(RegExp('Camera display name')),
      findsOneWidget,
    );

    await _closeEditor(tester);
  });

  testWidgets('choosing a device does not hand focus back to a text field',
      (tester) async {
    await _pumpNewProfile(tester, size: const Size(411, 4000));

    // The operator typed the profile's name, then went to the devices.
    final nameField = find.byType(EditableText).first;
    await tester.tap(nameField);
    await tester.pump();
    expect(tester.widget<EditableText>(nameField).focusNode.hasFocus, isTrue);

    final picker = find.bySemanticsLabel(RegExp('Focuser: choose a device'));
    await tester.ensureVisible(picker);
    await tester.tap(picker);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Simulated Focuser'));
    await tester.pumpAndSettle();

    // On a phone a focused field brings the keyboard up and scrolls the form.
    expect(tester.widget<EditableText>(nameField).focusNode.hasFocus, isFalse);

    await _closeEditor(tester);
  });

  testWidgets('the built-in guider with no focal length at all says so',
      (tester) async {
    await _pumpNewProfile(
      tester,
      size: const Size(1024, 4000),
      editing: const EquipmentProfileModel(
        id: 1,
        name: 'Sim Rig',
        guiderId: 'native:builtin_guider:multi_star',
        guideCameraId: 'sim_camera_2',
      ),
    );
    expect(
      find.textContaining('The built-in guider needs a focal length'),
      findsOneWidget,
    );

    // The telescope's focal length is enough for an off-axis guider.
    await tester.enterText(
      find.descendant(
        of: find.bySemanticsLabel(RegExp('^Focal length')),
        matching: find.byType(EditableText),
      ),
      '400',
    );
    await tester.pump();
    expect(
      find.textContaining('The built-in guider needs a focal length'),
      findsNothing,
    );

    await _closeEditor(tester);
  });
}
