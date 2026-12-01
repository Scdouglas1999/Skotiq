// The planetarium popup's slew is the shared slew menu: one press at a time,
// held by the screen, so closing and reopening the popup while the mount
// travels cannot start a second GoTo, and the press still finishes (centering
// dialog, rotation) after the popup has closed.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/screens/planetarium/planetarium_screen.dart';
import 'package:skotiq_app/screens/planetarium/widgets/full_screen_sky_view.dart';
import 'package:skotiq_app/screens/planetarium/widgets/object_info_popup.dart';
import 'package:skotiq_app/services/goto_altitude_check.dart';
import 'package:skotiq_app/widgets/slew_dropdown_button.dart';
import 'package:skotiq_astro/skotiq_astro.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/settings.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/harness.dart';

const _mountId = 'mount-1';

// From latitude +45, Dec +85 never sets: no altitude question.
const _alwaysUpDec = 85.0;

class _Site extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() async =>
      const AppSettingsState(latitude: 45, longitude: 0);
}

class _ConnectedMount extends MountStateNotifier {
  _ConnectedMount(super.ref) {
    state = const MountState(
      connectionState: DeviceConnectionState.connected,
      deviceId: _mountId,
      deviceName: 'Test Mount',
    );
  }
}

class _ConnectedCamera extends CameraStateNotifier {
  _ConnectedCamera(super.ref) {
    // ignore: invalid_use_of_protected_member
    state = const CameraStateSnapshot(
      connectionState: DeviceConnectionState.connected,
    );
  }
}

class _AvailableSolver extends PlateSolveService {
  _AvailableSolver(Ref ref)
      : super(plateSolveReadersOf(ref), host: ref.providerBackendScope());

  @override
  Future<void> ensureSolverAvailable() async {}
}

class _ConnectedRotator extends RotatorStateNotifier {
  _ConnectedRotator(super.ref) {
    // ignore: invalid_use_of_protected_member
    state = const RotatorState(
      connectionState: DeviceConnectionState.connected,
      deviceId: 'rotator-1',
      deviceName: 'Test Rotator',
      position: 0,
    );
  }
}

class _CentersAtOnce extends CenteringService {
  _CentersAtOnce(Ref ref) : super(centeringReadersOf(ref));

  @override
  Future<CenteringResult> centerOnTarget({
    required double targetRa,
    required double targetDec,
    CenteringConfig config = const CenteringConfig(),
    void Function(CenteringStatus)? onStatusUpdate,
  }) async =>
      CenteringResult.success(
        finalOffsetArcsec: 4,
        iterations: 1,
        iterationHistory: const [],
      );

  @override
  Future<void> stop() async {}
}

/// The device side of a GoTo: each slew travels until the test lets it arrive.
class _Moves extends Mock implements DeviceService {
  final arrivals = <Completer<void>>[];

  int get slews => arrivals.length;

  void arrive() {
    for (final arrival in arrivals) {
      if (!arrival.isCompleted) arrival.complete();
    }
  }
}

Future<(HarnessHandle, _Moves, MockBackend)> _pumpPopup(
  WidgetTester tester, {
  bool camera = false,
  bool rotator = false,
  bool mount = true,
  String? runRefusal,
  Size size = const Size(1400, 900),
}) async {
  final moves = _Moves();
  when(() => moves.slewMountToCoordinates(any(), any(),
      guiderSilentOk: any(named: 'guiderSilentOk'))).thenAnswer((_) {
    final arrival = Completer<void>();
    moves.arrivals.add(arrival);
    return arrival.future;
  });
  final backend = mockBackend();
  when(() => backend.getMountCapabilities(_mountId)).thenAnswer(
    (_) async => const MountCapabilities(canSlew: true, canAbortSlew: true),
  );
  final handle = await pumpAppScreen(
    tester,
    const PlanetariumScreen(),
    size: size,
    settle: false,
    backend: backend,
    extraOverrides: [
      appSettingsProvider.overrideWith(_Site.new),
      if (mount) mountStateProvider.overrideWith(_ConnectedMount.new),
      if (runRefusal != null)
        manualCommandRefusalProvider.overrideWith(
          (ref, command) => RigHeld(
            RigActivity.sequence,
            command: command,
            reason: runRefusal,
          ),
        ),
      if (camera) cameraStateProvider.overrideWith(_ConnectedCamera.new),
      if (rotator) ...[
        rotatorStateProvider.overrideWith(_ConnectedRotator.new),
        centeringServiceProvider.overrideWith(_CentersAtOnce.new),
      ],
      activeEquipmentProfileProvider.overrideWithValue(null),
      plateSolveServiceProvider.overrideWith(_AvailableSolver.new),
      deviceServiceProvider.overrideWithValue(moves),
      goToAltitudeAskProvider.overrideWithValue((_) async => true),
    ],
  );
  await tester.pump();
  return (handle, moves, backend);
}

Future<void> _openPopup(WidgetTester tester,
    {Offset at = const Offset(500, 400)}) async {
  final target = DeepSkyObject(
    id: 'NGC7000',
    name: 'North America Nebula',
    coordinates: const CelestialCoordinate(ra: 10, dec: _alwaysUpDec),
    type: DsoType.emissionNebula,
    magnitude: 4,
    catalogIds: const ['NGC7000'],
  );
  tester
      .widget<FullScreenSkyView>(find.byType(FullScreenSkyView))
      .onObjectTapped!(target, target.coordinates, at);
  await tester.pump();
}

Future<void> _closePopup(WidgetTester tester) async {
  tester.widget<ObjectInfoPopup>(find.byType(ObjectInfoPopup)).onDismiss();
  await tester.pump();
  expect(find.byType(ObjectInfoPopup), findsNothing);
}

Future<void> _pickFromMenu(WidgetTester tester, String item) async {
  await tester.tap(find.byType(PopupMenuButton<SlewMode>));
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
  final entry = find.text(item);
  if (entry.evaluate().isNotEmpty) {
    await tester.tap(entry.last);
  }
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _unmount(WidgetTester tester, HarnessHandle handle) async {
  await handle.unmount(tester);
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  setUpAll(() => registerFallbackValue(0.0));

  testWidgets(
      'a second press while the mount travels starts nothing and says nothing',
      (tester) async {
    final (handle, moves, _) = await _pumpPopup(tester);
    await _openPopup(tester);
    await _pickFromMenu(tester, 'Slew');
    expect(moves.slews, 1);

    await _pickFromMenu(tester, 'Slew');
    expect(moves.slews, 1);
    expect(
        find.text('Another mount command is already in progress'), findsNothing,
        reason: 'the busy menu takes no second press');

    moves.arrive();
    await tester.pump(const Duration(milliseconds: 400));
    await _unmount(tester, handle);
  });

  testWidgets('closing and reopening the popup keeps the press busy',
      (tester) async {
    final (handle, moves, _) = await _pumpPopup(tester);
    await _openPopup(tester);
    await _pickFromMenu(tester, 'Slew');
    expect(moves.slews, 1);

    await _closePopup(tester);
    await _openPopup(tester);
    await _pickFromMenu(tester, 'Slew');
    expect(moves.slews, 1);
    expect(find.text('Another mount command is already in progress'),
        findsNothing);

    moves.arrive();
    await tester.pump(const Duration(milliseconds: 400));
    await _unmount(tester, handle);
  });

  testWidgets(
      'Slew & center still opens the centering dialog after the popup closed '
      'mid-slew', (tester) async {
    final (handle, moves, _) = await _pumpPopup(tester, camera: true);
    await _openPopup(tester);
    await _pickFromMenu(tester, 'Slew & center');
    expect(moves.slews, 1);

    await _closePopup(tester);
    moves.arrive();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Start centering'), findsOneWidget);
    await _unmount(tester, handle);
  });

  testWidgets('Slew, Center & Rotate turns the rotator after the popup closed',
      (tester) async {
    final (handle, moves, backend) =
        await _pumpPopup(tester, camera: true, rotator: true);
    when(() => backend.rotatorMoveTo(any(), any())).thenAnswer((_) async {});
    await _openPopup(tester);
    await _pickFromMenu(tester, 'Slew, Center & Rotate');
    moves.arrive();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(ObjectInfoPopup), findsNothing);

    await tester.tap(find.text('Start centering'));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    verify(() => backend.rotatorMoveTo('rotator-1', any())).called(1);
    await _unmount(tester, handle);
  });

  testWidgets('a double tap on the filled half sends one GoTo', (tester) async {
    final (handle, moves, _) = await _pumpPopup(tester);
    await _openPopup(tester);
    final slew = find.widgetWithText(SkotiqButton, 'Slew');
    await tester.tap(slew);
    await tester.tap(slew, warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(moves.slews, 1);
    expect(find.text('Another mount command is already in progress'),
        findsNothing);

    moves.arrive();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(ObjectInfoPopup), findsNothing,
        reason: 'a finished plain slew closes the popup, as before');
    await _unmount(tester, handle);
  });

  testWidgets('without a mount the slew is off and says why', (tester) async {
    final (handle, moves, _) = await _pumpPopup(tester, mount: false);
    await _openPopup(tester);
    final button = tester.widget<SkotiqButton>(
      find.widgetWithText(SkotiqButton, 'Slew'),
    );
    expect(button.onPressed, isNull);
    expect(find.text('Connect a mount to slew.'), findsOneWidget);
    expect(moves.slews, 0);
    await _unmount(tester, handle);
  });

  testWidgets('a running run turns the slew off with its reason',
      (tester) async {
    const reason = 'A sequence is running. Pause it to slew by hand.';
    final (handle, _, _) = await _pumpPopup(tester, runRefusal: reason);
    await _openPopup(tester);
    final button = tester.widget<SkotiqButton>(
      find.widgetWithText(SkotiqButton, 'Slew'),
    );
    expect(button.onPressed, isNull);
    expect(find.text(reason), findsOneWidget);
    await _unmount(tester, handle);
  });

  for (final (label, size) in const [
    ('phone width', Size(400, 760)),
    ('short window', Size(1200, 480)),
  ]) {
    testWidgets('the popup with a reason line lays out at $label',
        (tester) async {
      final (handle, _, _) = await _pumpPopup(
        tester,
        size: size,
        runRefusal: 'A sequence is running. Pause it to slew by hand.',
      );
      // The command bar overflows by about a pixel at 400 px in the test
      // font before any popup opens; only the popup is under test here.
      tester.takeException();
      await _openPopup(tester, at: Offset(size.width / 2, size.height / 3));
      expect(find.byType(ObjectInfoPopup), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _unmount(tester, handle);
    });
  }
}
