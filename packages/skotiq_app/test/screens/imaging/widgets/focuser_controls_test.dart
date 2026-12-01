import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/screens/imaging/widgets/focuser_controls.dart';
import 'package:skotiq_app/widgets/device_lists.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';

import '../../../harness/harness.dart';

class _MockDeviceService extends Mock implements DeviceService {}

class _FixedFocuserNotifier extends FocuserStateNotifier {
  _FixedFocuserNotifier(super.ref) {
    state = const FocuserState(
      connectionState: DeviceConnectionState.connected,
      deviceId: 'focuser-1',
      deviceName: 'Test Focuser',
      position: 1000,
      isAbsolute: true,
    );
  }
}

class _FixedCameraNotifier extends CameraStateNotifier {
  _FixedCameraNotifier(super.ref, {required bool connected}) {
    state = CameraStateSnapshot(
      connectionState: connected
          ? DeviceConnectionState.connected
          : DeviceConnectionState.disconnected,
      deviceId: connected ? 'camera-1' : null,
      deviceName: connected ? 'Test Camera' : null,
    );
  }
}

List<Override> _overrides(
  _MockDeviceService service, {
  required bool cameraConnected,
}) {
  return [
    focuserStateProvider.overrideWith(_FixedFocuserNotifier.new),
    cameraStateProvider.overrideWith(
      (ref) => _FixedCameraNotifier(ref, connected: cameraConnected),
    ),
    deviceServiceProvider.overrideWithValue(service),
  ];
}

void main() {
  testWidgets('stop cancels autofocus and disables manual moves while it runs',
      (tester) async {
    final service = _MockDeviceService();
    when(() => service.isAutofocusRunning).thenReturn(true);
    when(() => service.cancelAutofocus()).thenAnswer((_) async {});
    when(() => service.haltFocuser()).thenAnswer((_) async {});
    when(() => service.moveFocuserRelative(any())).thenAnswer((_) async {});

    final handle = await pumpAppScreen(
      tester,
      const FocuserControls(),
      extraOverrides: _overrides(service, cameraConnected: true),
    );
    handle.container.read(sessionStateProvider.notifier).setAutofocusing(true);
    await tester.pump();

    final control = find.byType(FocuserControls);
    final moveButtons = find.descendant(
      of: control,
      matching: find.byType(InkWell),
    );
    expect(moveButtons, findsNWidgets(5));
    for (final index in [0, 1, 3, 4]) {
      expect(tester.widget<InkWell>(moveButtons.at(index)).onTap, isNull);
    }

    await tester.tap(
      find.descendant(of: control, matching: find.byIcon(LucideIcons.octagon)),
    );
    await tester.pump();
    verify(() => service.cancelAutofocus()).called(1);
    verifyNever(() => service.haltFocuser());
    verifyNever(() => service.moveFocuserRelative(any()));
  });

  testWidgets('stop halts manual focuser motion when autofocus is idle',
      (tester) async {
    final service = _MockDeviceService();
    when(() => service.isAutofocusRunning).thenReturn(false);
    when(() => service.haltFocuser()).thenAnswer((_) async {});
    final handle = await pumpAppScreen(
      tester,
      const FocuserControls(),
      extraOverrides: _overrides(service, cameraConnected: true),
    );
    handle.container.read(focuserStateProvider.notifier).setMoving(true);
    await tester.pump();

    await tester.tap(find.byIcon(LucideIcons.octagon));
    await tester.pump();

    verify(() => service.haltFocuser()).called(1);
    verifyNever(() => service.cancelAutofocus());
  });

  testWidgets('a move longer than the focuser takes in one go is not offered',
      (tester) async {
    final service = _MockDeviceService();
    when(() => service.isAutofocusRunning).thenReturn(false);
    final handle = await pumpAppScreen(
      tester,
      const FocuserControls(),
      extraOverrides: [
        ..._overrides(service, cameraConnected: true),
        connectedFocuserCapabilitiesProvider.overrideWithValue(
          const FocuserCapabilities(
            maxPosition: 50000,
            maxIncrement: 500,
            stepSize: 1,
          ),
        ),
      ],
    );

    final focus = handle.container.read(focusSettingsProvider.notifier);
    focus.update(
      handle.container.read(focusSettingsProvider).copyWith(stepSize: 100),
    );
    await tester.pump();

    // One step of 100 moves; ten (1000) the focuser refuses.
    VoidCallback? onTap(IconData icon) => tester
        .widget<InkWell>(
          find.ancestor(of: find.byIcon(icon), matching: find.byType(InkWell)),
        )
        .onTap;
    expect(onTap(LucideIcons.chevronRight), isNotNull);
    expect(onTap(LucideIcons.chevronsRight), isNull);
    expect(onTap(LucideIcons.chevronsLeft), isNull);
    expect(
        find.bySemanticsLabel('Move out 100 steps (100 µm)'), findsOneWidget);
    expect(
      find.bySemanticsLabel(
        'Move out 1000 steps (the focuser moves at most 500)',
      ),
      findsOneWidget,
    );
  });

  testWidgets('stop is disabled when no focuser operation is active',
      (tester) async {
    final service = _MockDeviceService();
    await pumpAppScreen(
      tester,
      const FocuserControls(),
      extraOverrides: _overrides(service, cameraConnected: true),
    );

    final stop = find.ancestor(
      of: find.byIcon(LucideIcons.octagon),
      matching: find.byType(InkWell),
    );
    expect(tester.widget<InkWell>(stop).onTap, isNull);
  });
}
