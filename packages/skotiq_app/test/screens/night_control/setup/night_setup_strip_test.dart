// Tonight's setup strip: the night's setup tools in night order, each with
// what it last saw, opening its tool; folded to one line once a run starts
// or when the operator folds it, for that night.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:skotiq_app/localization/skotiq_localizations.dart';
import 'package:skotiq_app/screens/night_control/data/session/session_format.dart';
import 'package:skotiq_app/screens/night_control/data/session/setup_steps_provider.dart';
import 'package:skotiq_app/screens/night_control/night_control_contracts.dart';
import 'package:skotiq_app/screens/night_control/setup/night_setup_strip.dart';
import 'package:skotiq_app/services/night_session/night_recent_solves.dart';
import 'package:skotiq_app/services/night_session/night_session_events.dart';
import 'package:skotiq_app/services/run_control/run_control.dart';
import 'package:skotiq_app/router/app_routes.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

final _l10n = SkotiqLocalizations(const Locale('en'));

/// The operator's clock is this computer's, so the night and the times agree.
final _clock = FixedOffsetClock(
  utcOffset: DateTime(2026, 11, 30).timeZoneOffset,
  label: 'local',
);

/// 22:00 local on the evening of Nov 30.
final _now = DateTime(2026, 11, 30, 22);

const NightCoolFacts _noCamera = (
  connected: false,
  coolerOn: null,
  warming: false,
  atSetpoint: false,
  temp: null,
  target: 0,
);

RigDevices _rig({required int connected, required int total}) => RigDevices([
      for (var i = 0; i < total; i++)
        RigDevice(
          type: DeviceType.values[i],
          assigned: true,
          connected: i < connected,
          sessionOnly: false,
        ),
    ]);

NightSetupFacts _facts({
  RigDevices? rig,
  bool hasProfile = true,
  NightCoolFacts camera = _noCamera,
  bool polarRunning = false,
  ({double errorArcsec, DateTime completedAt})? lastPolar,
  bool focusRunning = false,
  NightAutofocusRun? lastFocus,
  NightSolveRecord? lastCenter,
  bool guiderConnected = false,
  bool calibrated = false,
  DateTime? calibratedAt,
  bool flatsCapturing = false,
}) =>
    NightSetupFacts(
      now: _now,
      clock: _clock,
      rig: rig ?? _rig(connected: 2, total: 2),
      hasProfile: hasProfile,
      camera: camera,
      polarRunning: polarRunning,
      lastPolar: lastPolar,
      focusRunning: focusRunning,
      lastFocus: lastFocus,
      lastCenter: lastCenter,
      guiderConnected: guiderConnected,
      calibrated: calibrated,
      calibratedAt: calibratedAt,
      flatsCapturing: flatsCapturing,
    );

NightSetupStepVm _step(NightSetupFacts facts, NightSetupStepId id) =>
    nightSetupSteps(facts).singleWhere((s) => s.id == id);

String? _text(NightSetupStepVm step) => step.state?.resolve(_l10n);

void main() {
  group('the steps', () {
    test('come in the order a night is set up', () {
      expect(
        nightSetupSteps(_facts()).map((s) => s.id),
        <NightSetupStepId>[
          NightSetupStepId.connect,
          NightSetupStepId.cool,
          NightSetupStepId.polar,
          NightSetupStepId.focus,
          NightSetupStepId.center,
          NightSetupStepId.guider,
          NightSetupStepId.flats,
        ],
      );
    });

    test('connect counts the profile and connects what is missing', () {
      final missing = _step(
        _facts(rig: _rig(connected: 1, total: 3)),
        NightSetupStepId.connect,
      );
      expect(_text(missing), '1 of 3 connected');
      expect(missing.tone, NightSetupTone.attention);
      expect(missing.target, const NightSetupConnectProfile());

      final all = _step(_facts(), NightSetupStepId.connect);
      expect(_text(all), '2 of 2 connected');
      expect(all.tone, NightSetupTone.done);
      expect(all.target, const NightSetupRoute(AppRoute.equipment));

      final noProfile = _step(
        _facts(rig: _rig(connected: 0, total: 0), hasProfile: false),
        NightSetupStepId.connect,
      );
      expect(_text(noProfile), 'no equipment profile');
      expect(noProfile.target, const NightSetupRoute(AppRoute.equipment));
    });

    test('cool says what the cooler is doing and opens the Camera tab', () {
      NightSetupStepVm cool(NightCoolFacts camera) =>
          _step(_facts(camera: camera), NightSetupStepId.cool);
      const base = (
        connected: true,
        coolerOn: true,
        warming: false,
        atSetpoint: true,
        temp: -10.0,
        target: -10.0,
      );
      expect(_text(cool(base)), '−10.0 °C · at setpoint');
      expect(cool(base).tone, NightSetupTone.done);
      expect(cool(base).target, const NightSetupTab(NightPanelTab.camera));

      final cooling = cool((
        connected: true,
        coolerOn: true,
        warming: false,
        atSetpoint: false,
        temp: 4.2,
        target: -10.0,
      ));
      expect(_text(cooling), '4.2 °C · cooling to −10.0 °C');
      expect(cooling.tone, NightSetupTone.active);

      final off = cool((
        connected: true,
        coolerOn: false,
        warming: false,
        atSetpoint: false,
        temp: 18.0,
        target: -10.0,
      ));
      expect(_text(off), 'cooler off · 18.0 °C');
      expect(off.tone, NightSetupTone.none);

      final dslr = cool((
        connected: true,
        coolerOn: null,
        warming: false,
        atSetpoint: false,
        temp: null,
        target: 0.0,
      ));
      expect(_text(dslr), 'camera reports no cooler');
      expect(_text(cool(_noCamera)), 'no camera');
    });

    test('polar alignment shows the last result, done only tonight', () {
      final tonight = _step(
        _facts(
          lastPolar: (
            errorArcsec: 42.4,
            completedAt: DateTime(2026, 11, 30, 20, 14),
          ),
        ),
        NightSetupStepId.polar,
      );
      expect(_text(tonight), '42.4" · 20:14');
      expect(tonight.tone, NightSetupTone.done);
      expect(tonight.target, const NightSetupRoute(AppRoute.polarAlignment));

      // An older alignment is reported by its day, without a verdict.
      final older = _step(
        _facts(
          lastPolar: (
            errorArcsec: 158,
            completedAt: DateTime(2026, 11, 27, 21, 5),
          ),
        ),
        NightSetupStepId.polar,
      );
      expect(_text(older), "2' 38\" · Nov 27");
      expect(older.tone, NightSetupTone.none);

      expect(
        _text(_step(_facts(), NightSetupStepId.polar)),
        'none on record',
      );
      final running = _step(_facts(polarRunning: true), NightSetupStepId.polar);
      expect(_text(running), 'running now');
      expect(running.tone, NightSetupTone.active);
    });

    test('focus shows the last autofocus of the session', () {
      final focus = _step(
        _facts(
          lastFocus: NightAutofocusRun(
            at: DateTime(2026, 11, 30, 20, 31),
            position: 6620,
            hfr: 2.104,
          ),
        ),
        NightSetupStepId.focus,
      );
      expect(_text(focus), '${nightGrouped(6620)} · HFR 2.10 · 20:31');
      expect(focus.tone, NightSetupTone.done);
      expect(focus.target, const NightSetupTab(NightPanelTab.focus));
      expect(
        _text(_step(_facts(), NightSetupStepId.focus)),
        'not run this session',
      );
    });

    test('center shows the last successful centering', () {
      final center = _step(
        _facts(
          lastCenter: NightSolveRecord(
            at: DateTime(2026, 11, 30, 20, 40),
            kind: NightSolveKind.center,
            success: true,
            offsetArcsec: 12,
          ),
        ),
        NightSetupStepId.center,
      );
      expect(_text(center), '12.0" off · 20:40');
      expect(center.target, const NightSetupTab(NightPanelTab.solve));
    });

    test('the guider step reads the calibration', () {
      expect(
        _text(_step(_facts(), NightSetupStepId.guider)),
        'no guider connected',
      );
      expect(
        _text(_step(_facts(guiderConnected: true), NightSetupStepId.guider)),
        'not calibrated',
      );
      final calibrated = _step(
        _facts(
          guiderConnected: true,
          calibrated: true,
          calibratedAt: DateTime(2026, 11, 30, 20, 45),
        ),
        NightSetupStepId.guider,
      );
      expect(_text(calibrated), 'calibrated 20:45');
      expect(calibrated.tone, NightSetupTone.done);
      expect(calibrated.target, const NightSetupTab(NightPanelTab.guide));
    });

    test('flats open the flat wizard', () {
      final flats = _step(_facts(), NightSetupStepId.flats);
      expect(_text(flats), 'flat wizard');
      expect(flats.target, const NightSetupRoute(AppRoute.flatWizard));
      expect(
        _step(_facts(flatsCapturing: true), NightSetupStepId.flats).tone,
        NightSetupTone.active,
      );
    });

    test('only a missing device asks for a look; ages carry no verdict', () {
      final steps = nightSetupSteps(
        _facts(
          lastPolar: (
            errorArcsec: 3600,
            completedAt: DateTime(2026, 10, 1, 21),
          ),
          lastFocus: NightAutofocusRun(at: DateTime(2026, 11, 29, 21)),
        ),
      );
      expect(
        steps.where((s) => s.tone == NightSetupTone.attention),
        isEmpty,
      );
    });
  });

  group('the strip', () {
    setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

    final steps = nightSetupSteps(
      _facts(
        lastPolar: (
          errorArcsec: 42.4,
          completedAt: DateTime(2026, 11, 30, 20, 14),
        ),
      ),
    );

    Future<(GoRouter, ProviderContainer)> pump(
      WidgetTester tester, {
      NightRunPhase phase = NightRunPhase.ready,
      double width = 1600,
    }) async {
      tester.view.physicalSize = Size(width, 400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final container = ProviderContainer(
        overrides: [
          nightSetupStepsProvider.overrideWithValue(steps),
          nightRunPhaseProvider.overrideWithValue(phase),
          nightSetupNightProvider.overrideWithValue(DateTime(2026, 11, 30)),
        ],
      );
      addTearDown(container.dispose);
      Widget page(String name) => Scaffold(body: Text(name));
      final router = GoRouter(
        initialLocation: '/dashboard',
        routes: <RouteBase>[
          GoRoute(
            path: '/dashboard',
            builder: (context, state) => Scaffold(
              body: Column(
                children: <Widget>[
                  const NightSetupStrip(),
                  Consumer(
                    builder: (context, ref, _) =>
                        Text('tab ${ref.watch(nightPanelTabProvider).name}'),
                  ),
                ],
              ),
            ),
          ),
          GoRoute(
            path: '/polar-alignment',
            builder: (context, state) => page('polar'),
          ),
          GoRoute(
            path: '/flat-wizard',
            builder: (context, state) => page('flats'),
          ),
          GoRoute(
            path: '/equipment',
            builder: (context, state) => page('equipment'),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            theme: SkotiqTheme.dark,
            localizationsDelegates: SkotiqLocalizations.localizationsDelegates,
            supportedLocales: SkotiqLocalizations.supportedLocales,
            routerConfig: router,
          ),
        ),
      );
      await tester.pump();
      return (router, container);
    }

    testWidgets('before a run every tool shows with its state', (tester) async {
      await pump(tester);
      for (final label in <String>[
        'Connect',
        'Cool',
        'Polar align',
        'Focus',
        'Center',
        'Calibrate guider',
        'Flats',
      ]) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      expect(find.text('42.4" · 20:14'), findsOneWidget);
      expect(find.text('2 of 2 connected'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a tool opens over Tonight and closing it comes back',
        (tester) async {
      final (router, _) = await pump(tester);
      await tester.tap(find.text('Polar align'));
      await tester.pumpAndSettle();
      expect(find.text('polar'), findsOneWidget);
      router.pop();
      await tester.pumpAndSettle();
      expect(find.text('Polar align'), findsOneWidget);

      await tester.tap(find.text('Flats'));
      await tester.pumpAndSettle();
      expect(find.text('flats'), findsOneWidget);
    });

    testWidgets('a tab step opens that tab of the panel', (tester) async {
      final (_, container) = await pump(tester);
      await tester.tap(find.text('Focus'));
      await tester.pump();
      expect(container.read(nightPanelTabProvider), NightPanelTab.focus);
      expect(container.read(nightPanelRevealProvider), 1);
      await tester.tap(find.text('Calibrate guider'));
      await tester.pump();
      expect(container.read(nightPanelTabProvider), NightPanelTab.guide);
    });

    testWidgets('a running night folds the strip to one line of tools',
        (tester) async {
      await pump(tester, phase: NightRunPhase.running);
      expect(find.text('Polar align'), findsOneWidget);
      expect(find.text('42.4" · 20:14'), findsNothing);

      // Still one click to each tool.
      await tester.tap(find.text('Polar align'));
      await tester.pumpAndSettle();
      expect(find.text('polar'), findsOneWidget);
    });

    testWidgets('the operator folds or opens it for this night',
        (tester) async {
      final (_, container) = await pump(tester, phase: NightRunPhase.running);
      await tester.tap(find.byKey(const ValueKey<String>('nightSetup.toggle')));
      await tester.pump();
      expect(find.text('42.4" · 20:14'), findsOneWidget);
      expect(
        container.read(nightSetupStripChoiceProvider),
        (night: DateTime(2026, 11, 30), collapsed: false),
      );
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('tonight.setupStrip'), '2026-11-30|expanded');

      await tester.tap(find.byKey(const ValueKey<String>('nightSetup.toggle')));
      await tester.pump();
      expect(find.text('42.4" · 20:14'), findsNothing);

      // The next night starts from the default again.
      container.updateOverrides([
        nightSetupStepsProvider.overrideWithValue(steps),
        nightRunPhaseProvider.overrideWithValue(NightRunPhase.ready),
        nightSetupNightProvider.overrideWithValue(DateTime(2026, 12, 1)),
      ]);
      await tester.pump();
      expect(find.text('42.4" · 20:14'), findsOneWidget);
    });

    testWidgets(
        'opening it again before the run leaves it to fold when the run '
        'starts', (tester) async {
      final (_, container) = await pump(tester);
      final toggle = find.byKey(const ValueKey<String>('nightSetup.toggle'));
      await tester.tap(toggle);
      await tester.pump();
      expect(find.text('42.4" · 20:14'), findsNothing);
      await tester.tap(toggle);
      await tester.pump();
      expect(find.text('42.4" · 20:14'), findsOneWidget);
      expect(container.read(nightSetupStripChoiceProvider), isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('tonight.setupStrip'), isNull);

      container.updateOverrides([
        nightSetupStepsProvider.overrideWithValue(steps),
        nightRunPhaseProvider.overrideWithValue(NightRunPhase.running),
        nightSetupNightProvider.overrideWithValue(DateTime(2026, 11, 30)),
      ]);
      await tester.pump();
      expect(find.text('42.4" · 20:14'), findsNothing);
    });

    testWidgets('a narrow window scrolls the tools instead of crushing them',
        (tester) async {
      await pump(tester, width: 700);
      expect(tester.takeException(), isNull);
      expect(
        tester
            .getSize(find.byKey(const ValueKey<String>('nightSetup.polar')))
            .width,
        greaterThanOrEqualTo(NightSetupStrip.minStepWidth),
      );
    });
  });
}
