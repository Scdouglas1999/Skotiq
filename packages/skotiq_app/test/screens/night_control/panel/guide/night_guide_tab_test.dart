// The Guide tab: the no-PHD2 state, pixels unless the guider reports its
// pixel scale, the run owning guiding, and the 300 px layout.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/services/night_actions/manual_action_gating.dart';
import 'package:skotiq_app/services/night_session/night_guide_samples.dart';
import 'package:skotiq_app/screens/night_control/panel/guide/night_guide_tab.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart' show GuideCalibrationStanding;
import 'package:skotiq_core/utils.dart';

import '../scope_panel_test_support.dart';

class _Guider extends GuiderStateNotifier {
  _Guider(super.ref) {
    state = const GuiderState(
      connectionState: DeviceConnectionState.connected,
      deviceId: kPhd2CanonicalId,
      deviceName: 'PHD2',
      isGuiding: true,
    );
  }
}

class _ScaledGuider extends GuiderStateNotifier {
  _ScaledGuider(super.ref) {
    state = const GuiderState(
      connectionState: DeviceConnectionState.connected,
      deviceId: kPhd2CanonicalId,
      deviceName: 'PHD2',
      isGuiding: true,
      pixelScaleArcsecPerPixel: 1.5,
    );
  }
}

class _LostGuider extends GuiderStateNotifier {
  _LostGuider(super.ref) {
    state = GuiderState(
      connectionState: DeviceConnectionState.disconnected,
      deviceId: 'native:builtin_guider:multi_star',
      deviceName: 'Built-in Guider',
      lastError: DeviceError(
        type: DeviceErrorType.connectionFailed,
        message: 'Camera lost',
        timestamp: DateTime.utc(2026, 11, 16),
      ),
    );
  }
}

class _BuiltinGuider extends GuiderStateNotifier {
  _BuiltinGuider(super.ref) {
    state = const GuiderState(
      connectionState: DeviceConnectionState.connected,
      deviceId: 'native:builtin_guider:multi_star',
      deviceName: 'Built-in Multi-Star Guider',
    );
  }
}

class _MockGuider extends Mock implements Phd2Controller {}

_MockGuider _guiderThatStarts() {
  final guider = _MockGuider();
  when(
    () => guider.startGuiding(),
  ).thenAnswer((_) async {});
  return guider;
}

class _Samples extends NightGuideSamplesNotifier {
  _Samples(super.ref) {
    final t0 = DateTime.utc(2026, 10, 19, 4);
    state = [
      for (var i = 0; i < 40; i++)
        NightGuideSample(
          t0.add(Duration(seconds: 2 * i)),
          i.isEven ? 0.3 : -0.3,
          i.isEven ? -0.4 : 0.4,
        ),
    ];
  }
}

/// PHD2's numbers for [_Samples]: RA ±0.3 and Dec ∓0.4 px around zero.
class _Stats extends GuideStatsNotifier {
  _Stats(super.ref) {
    applyHostStats(
      const Phd2GuideStats(
        rmsRa: 0.3,
        rmsDec: 0.4,
        rmsTotal: 0.5,
        frameCount: 40,
      ),
    );
  }
}

List<Override> _connected({
  NightActionInputs? inputs,
  RecordingActionApi? api,
}) =>
    [
      ...panelOverrides(inputs: inputs, api: api),
      guiderStateProvider.overrideWith(_Guider.new),
      // Stopped, so the guide-star poll does not start in a widget test.
      phd2StateProvider.overrideWith((ref) => Phd2State.stopped),
      nightGuideSamplesProvider.overrideWith(_Samples.new),
      guideStatsProvider.overrideWith(_Stats.new),
    ];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('with no guider it says so and offers PHD2', (tester) async {
    await pumpPanelTab(
      tester,
      const NightGuideTab(),
      overrides: panelOverrides(),
    );
    expectCleanLayout(tester);
    expect(find.text('PHD2'), findsOneWidget);
    expect(find.text('Not connected'), findsOneWidget);
    expect(find.text('Open PHD2'), findsOneWidget);
    expect(find.text('Connect…'), findsOneWidget);
    expect(
      find.text('Guide star'),
      findsNothing,
      reason: 'nothing pretends a guider is there',
    );
    expect(find.text('RA RMS'), findsNothing);
  });

  testWidgets('a built-in guider profile offers to connect it, never PHD2',
      (tester) async {
    await pumpPanelTab(
      tester,
      const NightGuideTab(),
      overrides: [
        ...panelOverrides(),
        profileGuiderProvider.overrideWithValue(
          const ProfileGuider(
            kind: ProfileGuiderKind.device,
            guiderId: 'native:builtin_guider:multi_star',
            guideCameraId: 'sim_camera_2',
          ),
        ),
      ],
    );
    expectCleanLayout(tester);
    expect(find.text('Guider'), findsWidgets);
    expect(find.text('Connect guider'), findsOneWidget);
    expect(find.text('Open PHD2'), findsNothing);
    expect(find.textContaining('PHD2'), findsNothing);
  });

  testWidgets('a failed guider shows its name and the cause', (tester) async {
    await pumpPanelTab(
      tester,
      const NightGuideTab(),
      overrides: [
        ...panelOverrides(),
        guiderStateProvider.overrideWith(_LostGuider.new),
        profileGuiderProvider.overrideWithValue(
          const ProfileGuider(
            kind: ProfileGuiderKind.device,
            guiderId: 'native:builtin_guider:multi_star',
          ),
        ),
      ],
    );
    expect(find.text('Built-in Guider'), findsOneWidget);
    expect(find.text('Camera lost'), findsOneWidget);
    expect(find.text('Failed'), findsNothing);
  });

  testWidgets('a profile with no guider says so and offers nothing to open',
      (tester) async {
    await pumpPanelTab(
      tester,
      const NightGuideTab(),
      overrides: [
        ...panelOverrides(),
        profileGuiderProvider.overrideWithValue(
          const ProfileGuider(kind: ProfileGuiderKind.none),
        ),
      ],
    );
    expectCleanLayout(tester);
    expect(
      find.text('This profile has no guider. Add one in Equipment to guide.'),
      findsOneWidget,
    );
    expect(find.textContaining('PHD2'), findsNothing);
  });

  testWidgets('guide error reads in px, never arcseconds', (tester) async {
    await pumpPanelTab(tester, const NightGuideTab(), overrides: _connected());
    expectCleanLayout(tester);
    expect(find.text('0.30 px'), findsOneWidget, reason: 'RA RMS');
    expect(find.text('0.40 px'), findsOneWidget, reason: 'Dec RMS');
    expect(find.text('0.50 px'), findsWidgets, reason: 'total and peak');
    expect(find.textContaining('″'), findsNothing);
    expect(find.textContaining('arcsec'), findsNothing);
    expect(find.text('±0.5 px'), findsOneWidget, reason: 'scatter scale');
  });

  testWidgets('a stopped guider\'s RMS is a dash, not 0.00', (tester) async {
    await pumpPanelTab(
      tester,
      const NightGuideTab(),
      overrides: [
        ..._connected(),
        guideStatsProvider.overrideWith(GuideStatsNotifier.new),
      ],
    );
    expectCleanLayout(tester);
    expect(find.text('0.00 px'), findsNothing);
    expect(find.text('0.50 px'), findsOneWidget, reason: 'peak of the samples');
  });

  testWidgets('the RMS says it is PHD2\'s, over PHD2\'s default window', (
    tester,
  ) async {
    await pumpPanelTab(tester, const NightGuideTab(), overrides: _connected());
    final hint = find.byWidgetPredicate(
      (w) =>
          w is Tooltip &&
          (w.message ?? '').contains('RMS as PHD2 shows it') &&
          (w.message ?? '').contains('last 100 guide steps'),
    );
    expect(hint, findsOneWidget);
    expect(
      find.descendant(of: hint, matching: find.text('RA RMS')),
      findsOneWidget,
    );
  });

  testWidgets('guide error reads in arcseconds once the scale is reported', (
    tester,
  ) async {
    await pumpPanelTab(
      tester,
      const NightGuideTab(),
      overrides: [
        ..._connected(),
        guiderStateProvider.overrideWith(_ScaledGuider.new),
      ],
    );
    expectCleanLayout(tester);
    expect(find.text('0.45″'), findsOneWidget, reason: 'RA RMS');
    expect(find.text('0.60″'), findsOneWidget, reason: 'Dec RMS');
    expect(find.text('0.75″'), findsWidgets, reason: 'total and peak');
    expect(find.text('±0.8″'), findsOneWidget, reason: 'scatter span');
    expect(find.text('0.30 px'), findsNothing);
  });

  testWidgets('the built-in guider never reads as PHD2', (tester) async {
    await pumpPanelTab(
      tester,
      const NightGuideTab(),
      overrides: [
        ..._connected(),
        guiderStateProvider.overrideWith(_BuiltinGuider.new),
      ],
    );
    expectCleanLayout(tester);
    expect(find.text('Built-in Multi-Star Guider'), findsOneWidget);
    expect(find.text('live'), findsOneWidget, reason: 'the guide star view');
    expect(find.textContaining('PHD2'), findsNothing);
  });

  // An autofocus guiding stop is not a lost star.
  testWidgets('a planned guiding stop says what it is for', (tester) async {
    await pumpPanelTab(
      tester,
      const NightGuideTab(),
      overrides: [
        ..._connected(),
        guidingStopReasonProvider.overrideWith((ref) => 'autofocus'),
        guiderSettleTimeoutProvider.overrideWith(
          (ref) => (
            at: DateTime.utc(2026, 10, 25, 5, 34),
            error: 'timed-out waiting for guider to settle',
          ),
        ),
      ],
    );
    expectCleanLayout(tester);
    expect(find.text('Guiding paused for autofocus'), findsOneWidget);
    expect(find.textContaining('not a lost star'), findsOneWidget);
    expect(find.textContaining('Guide star lost'), findsNothing);
  });

  testWidgets('an unknown stop reason is shown as given', (tester) async {
    await pumpPanelTab(
      tester,
      const NightGuideTab(),
      overrides: [
        ..._connected(),
        guidingStopReasonProvider.overrideWith((ref) => 'new_reason'),
      ],
    );
    expect(find.text('Guiding stopped (new_reason)'), findsOneWidget);
  });

  testWidgets('no samples shows dashes, not zeros', (tester) async {
    await pumpPanelTab(
      tester,
      const NightGuideTab(),
      overrides: [
        ...panelOverrides(),
        guiderStateProvider.overrideWith(_Guider.new),
        phd2StateProvider.overrideWith((ref) => Phd2State.stopped),
      ],
    );
    expect(find.text('0.00 px'), findsNothing);
    expect(find.text('0'), findsNothing);
  });

  testWidgets('a run owns guiding; Dither goes through the controller', (
    tester,
  ) async {
    final api = RecordingActionApi();
    await pumpPanelTab(
      tester,
      const NightGuideTab(),
      overrides: _connected(
        api: api,
        inputs: panelInputs(
          runState: SequenceExecutionState.running,
          isGuiding: true,
        ),
      ),
    );
    const loop = ValueKey<String>('nightGuide.loop');
    expect(isEnabled(tester, loop), isFalse);
    expect(tooltipOf(tester, loop), 'The run controls this while it is loaded');

    const dither = ValueKey<String>('nightGuide.dither');
    expect(isEnabled(tester, dither), isTrue);
    await tester.tap(find.byKey(dither));
    await tester.pump();
    expect(api.calls, ['dither']);
  });

  testWidgets('Guide starts guiding outside a run', (tester) async {
    final guider = _guiderThatStarts();
    await pumpPanelTab(
      tester,
      const NightGuideTab(),
      overrides: [
        ..._connected(),
        guiderStateProvider.overrideWith(_BuiltinGuider.new),
        phd2ControllerProvider.overrideWithValue(guider),
      ],
    );

    const guide = ValueKey<String>('nightGuide.guide');
    expect(find.text('Guide'), findsOneWidget);
    expect(isEnabled(tester, guide), isTrue);
    await tester.tap(find.byKey(guide));
    await tester.pump();
    verify(() => guider.startGuiding()).called(1);
  });

  testWidgets('Guide waits while a run owns the guider or it already guides', (
    tester,
  ) async {
    await pumpPanelTab(
      tester,
      const NightGuideTab(),
      overrides: [
        ..._connected(
          inputs: panelInputs(
            runState: SequenceExecutionState.running,
            isGuiding: true,
          ),
        ),
        phd2ControllerProvider.overrideWithValue(_guiderThatStarts()),
      ],
    );
    const guide = ValueKey<String>('nightGuide.guide');
    expect(isEnabled(tester, guide), isFalse);
    expect(
        tooltipOf(tester, guide), 'The run controls this while it is loaded');
  });

  testWidgets('Guide says why it waits while the guider already guides', (
    tester,
  ) async {
    await pumpPanelTab(
      tester,
      const NightGuideTab(),
      overrides: [
        ..._connected(),
        // Settling after a start is guiding too; unlike guiding it starts no
        // guide-star image poll in a widget test.
        phd2StateProvider.overrideWith((ref) => Phd2State.settling),
        phd2ControllerProvider.overrideWithValue(_guiderThatStarts()),
      ],
    );
    const guide = ValueKey<String>('nightGuide.guide');
    expect(isEnabled(tester, guide), isFalse);
    expect(tooltipOf(tester, guide), 'Already guiding');
  });

  testWidgets('dither is one short word, and its cadence is the run\'s', (
    tester,
  ) async {
    await pumpPanelTab(tester, const NightGuideTab(), overrides: _connected());
    expect(find.text('Dither'), findsOneWidget);
    expect(find.text('Dither now'), findsNothing);
    // With no plan step of its own, an exposure dithers at the app setting.
    expect(find.text('3 frames'), findsOneWidget);
  });

  testWidgets(
      'the calibration buttons are PHD2\'s and sit with its calibration',
      (tester) async {
    await pumpPanelTab(
      tester,
      const NightGuideTab(),
      overrides: [
        ..._connected(),
        guiderStateProvider.overrideWith(_BuiltinGuider.new),
      ],
    );
    expect(
        find.byKey(const ValueKey<String>('nightGuide.flipCal')), findsNothing);
    expect(find.byKey(const ValueKey<String>('nightGuide.clearCal')),
        findsNothing);
  });

  testWidgets(
      'a calibration made on another setup says what changed, as a notice',
      (tester) async {
    await pumpPanelTab(
      tester,
      const NightGuideTab(),
      overrides: [
        ..._connected(),
        guideCalibrationStandingProvider.overrideWithValue(
          const GuideCalibrationStanding(
            recorded: true,
            age: Duration(days: 57),
            differences: [
              'the guide pixel scale (1.41″ then, 2.10″ now)',
            ],
          ),
        ),
      ],
    );
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -600));
    await tester.pump();
    expect(find.text('Calibrated 57 d ago.'), findsOneWidget);
    expect(
      find.textContaining('Calibrated on a different setup or site: the '
          'guide pixel scale (1.41″ then, 2.10″ now).'),
      findsOneWidget,
    );
    expectCleanLayout(tester);
  });

  testWidgets('a calibration Skotiq did not see made has no age',
      (tester) async {
    await pumpPanelTab(
      tester,
      const NightGuideTab(),
      overrides: [
        ..._connected(),
        guideCalibrationStandingProvider.overrideWithValue(
          const GuideCalibrationStanding(recorded: false),
        ),
      ],
    );
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -600));
    await tester.pump();
    expect(
      find.text('Made before Skotiq was watching: its age is unknown.'),
      findsOneWidget,
    );
    expect(find.textContaining('different setup'), findsNothing);
  });

  testWidgets('lays out at 1.3x text without overflow', (tester) async {
    await pumpPanelTab(
      tester,
      const NightGuideTab(),
      overrides: _connected(),
      textScale: 1.3,
    );
    expectCleanLayout(tester);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -2000));
    await tester.pump();
    expectCleanLayout(tester);
  });
}
