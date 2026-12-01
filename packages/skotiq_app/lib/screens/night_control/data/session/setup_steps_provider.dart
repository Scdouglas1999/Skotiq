// The night's setup tools in the order a night is set up: connect, cool,
// polar align, focus, center, calibrate the guider, flats. Each step reads
// the provider that already owns its fact and only says what it last saw:
// a value and when, never whether it is good enough or too old.
//
// A step only opens its tool; nothing here commands a device.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:skotiq_astro/format.dart';
import 'package:skotiq_astro/skotiq_astro.dart' show observingNightOf;
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/utils.dart';

import '../../../../router/app_routes.dart';
import '../../../../services/night_session/night_now.dart';
import '../../../../services/night_session/night_recent_solves.dart';
import '../../../../services/night_session/night_session_events.dart';
import '../../../../services/run_control/run_control.dart';
import '../../../polar_alignment/polar_alignment_error_format.dart';
import '../../../polar_alignment/polar_last_alignment.dart';
import '../../night_control_contracts.dart';
import 'session_format.dart';

enum NightSetupStepId { connect, cool, polar, focus, center, guider, flats }

enum NightSetupTone {
  /// Nothing to report, or nothing done yet.
  none,

  /// Done tonight, or in the state the step sets up.
  done,

  /// Under way now.
  active,

  /// Something the step's tool would fix (a profile device not connected).
  attention,
}

/// Where a step's button goes.
sealed class NightSetupTarget {
  const NightSetupTarget();
}

/// A screen of its own, pushed over Tonight so closing it comes back.
final class NightSetupRoute extends NightSetupTarget {
  const NightSetupRoute(this.route);

  final AppRoute route;

  @override
  bool operator ==(Object other) =>
      other is NightSetupRoute && other.route == route;

  @override
  int get hashCode => route.hashCode;
}

/// One of Tonight's own panel tabs.
final class NightSetupTab extends NightSetupTarget {
  const NightSetupTab(this.tab);

  final NightPanelTab tab;

  @override
  bool operator ==(Object other) => other is NightSetupTab && other.tab == tab;

  @override
  int get hashCode => tab.hashCode;
}

/// Connect the active profile's devices in place, as Connect all does.
final class NightSetupConnectProfile extends NightSetupTarget {
  const NightSetupConnectProfile();

  @override
  bool operator ==(Object other) => other is NightSetupConnectProfile;

  @override
  int get hashCode => (NightSetupConnectProfile).hashCode;
}

@immutable
class NightSetupStepVm {
  const NightSetupStepVm({
    required this.id,
    required this.target,
    this.state,
    this.tone = NightSetupTone.none,
  });

  final NightSetupStepId id;
  final NightSetupTarget target;

  /// "2 of 2 connected", "0' 42" · 20:14"; null when there is nothing to say.
  final NightText? state;
  final NightSetupTone tone;

  @override
  bool operator ==(Object other) =>
      other is NightSetupStepVm &&
      other.id == id &&
      other.target == target &&
      other.state == state &&
      other.tone == tone;

  @override
  int get hashCode => Object.hash(id, target, state, tone);
}

/// [at] as a time when it falls in tonight's observing night, else as the
/// day it was.
String _when(Clock clock, DateTime at, DateTime now) {
  if (observingNightOf(at) == observingNightOf(now)) return clock.hm(at);
  return ClockFormat.monthDay(clock.wallClockOf(at));
}

bool _tonight(DateTime at, DateTime now) =>
    observingNightOf(at) == observingNightOf(now);

NightSetupStepVm _connectStep(RigDevices rig, bool hasProfile) {
  if (rig.total == 0) {
    return NightSetupStepVm(
      id: NightSetupStepId.connect,
      target: const NightSetupRoute(AppRoute.equipment),
      state: NightText(
        hasProfile ? 'nightSetupConnectNoDevices' : 'nightSetupConnectNoRig',
      ),
    );
  }
  final missing = rig.connected < rig.total;
  return NightSetupStepVm(
    id: NightSetupStepId.connect,
    target: missing && hasProfile
        ? const NightSetupConnectProfile()
        : const NightSetupRoute(AppRoute.equipment),
    state: NightText(
      'nightSetupConnectCount',
      params: <String, String>{
        'connected': '${rig.connected}',
        'total': '${rig.total}',
      },
    ),
    tone: missing ? NightSetupTone.attention : NightSetupTone.done,
  );
}

/// What the cool step reads of the camera; a selection, so a telemetry poll
/// that changes nothing here costs no rebuild.
typedef NightCoolFacts = ({
  bool connected,
  bool? coolerOn,
  bool warming,
  bool atSetpoint,
  double? temp,
  double target,
});

NightCoolFacts nightCoolFacts(CameraStateSnapshot camera) => (
      connected: nightConnected(camera.connectionState),
      coolerOn: camera.coolerOn,
      warming: camera.isWarming,
      atSetpoint: camera.sensorAtSetpoint,
      temp: camera.temperature,
      target: camera.targetTemp,
    );

NightSetupStepVm _coolStep(NightCoolFacts camera) {
  const target = NightSetupTab(NightPanelTab.camera);
  NightSetupStepVm step(String key, NightSetupTone tone,
          [Map<String, String> params = const <String, String>{}]) =>
      NightSetupStepVm(
        id: NightSetupStepId.cool,
        target: target,
        state: NightText(key, params: params),
        tone: tone,
      );
  if (!camera.connected) {
    return step('nightSetupCoolNoCamera', NightSetupTone.none);
  }
  final temp = camera.temp;
  final coolerOn = camera.coolerOn;
  if (coolerOn == null || temp == null) {
    return step('nightSetupCoolNoCooler', NightSetupTone.none);
  }
  final at = <String, String>{
    'temp': nightCelsius(temp),
    'target': nightCelsius(camera.target),
  };
  if (camera.warming) {
    return step('nightSetupCoolWarming', NightSetupTone.active, at);
  }
  if (!coolerOn) return step('nightSetupCoolOff', NightSetupTone.none, at);
  return camera.atSetpoint
      ? step('nightSetupCoolAt', NightSetupTone.done, at)
      : step('nightSetupCoolTo', NightSetupTone.active, at);
}

/// Everything the setup steps read, gathered so the steps are a plain
/// function of it.
@immutable
class NightSetupFacts {
  const NightSetupFacts({
    required this.now,
    required this.clock,
    required this.rig,
    required this.hasProfile,
    required this.camera,
    this.polarRunning = false,
    this.lastPolar,
    this.focusRunning = false,
    this.lastFocus,
    this.lastCenter,
    this.guiderConnected = false,
    this.calibrated = false,
    this.calibratedAt,
    this.calibrating = false,
    this.flatsCapturing = false,
  });

  final DateTime now;
  final Clock clock;
  final RigDevices rig;
  final bool hasProfile;
  final NightCoolFacts camera;
  final bool polarRunning;
  final ({double errorArcsec, DateTime completedAt})? lastPolar;
  final bool focusRunning;
  final NightAutofocusRun? lastFocus;

  /// The newest successful centering.
  final NightSolveRecord? lastCenter;
  final bool guiderConnected;
  final bool calibrated;
  final DateTime? calibratedAt;
  final bool calibrating;
  final bool flatsCapturing;
}

/// The setup steps for [f], in night order.
List<NightSetupStepVm> nightSetupSteps(NightSetupFacts f) {
  final clock = f.clock;
  final now = f.now;

  final lastPolar = f.lastPolar;
  final polar = NightSetupStepVm(
    id: NightSetupStepId.polar,
    target: const NightSetupRoute(AppRoute.polarAlignment),
    state: f.polarRunning
        ? const NightText('nightSetupRunning')
        : lastPolar == null
            ? const NightText('nightSetupPolarNone')
            : NightText(
                'nightSetupPolarLast',
                params: <String, String>{
                  'error': formatPolarError(lastPolar.errorArcsec.abs()),
                  'when': _when(clock, lastPolar.completedAt, now),
                },
              ),
    tone: f.polarRunning
        ? NightSetupTone.active
        : lastPolar != null && _tonight(lastPolar.completedAt, now)
            ? NightSetupTone.done
            : NightSetupTone.none,
  );

  final lastFocus = f.lastFocus;
  final focus = NightSetupStepVm(
    id: NightSetupStepId.focus,
    target: const NightSetupTab(NightPanelTab.focus),
    state: f.focusRunning
        ? const NightText('nightSetupRunning')
        : lastFocus == null
            ? const NightText('nightSetupFocusNone')
            : NightText(
                switch ((lastFocus.position, lastFocus.hfr)) {
                  (_?, _?) => 'nightSetupFocusLast',
                  (_?, null) => 'nightSetupFocusLastPosition',
                  _ => 'nightSetupFocusLastTime',
                },
                params: <String, String>{
                  if (lastFocus.position case final position?)
                    'position': nightGrouped(position),
                  if (lastFocus.hfr case final hfr?) 'hfr': nightFixed(hfr, 2),
                  'when': _when(clock, lastFocus.at, now),
                },
              ),
    tone: f.focusRunning
        ? NightSetupTone.active
        : lastFocus != null && _tonight(lastFocus.at, now)
            ? NightSetupTone.done
            : NightSetupTone.none,
  );

  final lastCenter = f.lastCenter;
  final centerOffset = lastCenter?.offsetArcsec;
  final center = NightSetupStepVm(
    id: NightSetupStepId.center,
    target: const NightSetupTab(NightPanelTab.solve),
    state: lastCenter == null
        ? const NightText('nightSetupCenterNone')
        : NightText(
            centerOffset == null
                ? 'nightSetupCenterLastTime'
                : 'nightSetupCenterLast',
            params: <String, String>{
              if (centerOffset != null)
                'offset': AngleFormat.arcsec(centerOffset),
              'when': _when(clock, lastCenter.at, now),
            },
          ),
    tone: lastCenter != null && _tonight(lastCenter.at, now)
        ? NightSetupTone.done
        : NightSetupTone.none,
  );

  final calibratedAt = f.calibratedAt;
  final guider = NightSetupStepVm(
    id: NightSetupStepId.guider,
    target: const NightSetupTab(NightPanelTab.guide),
    state: NightText(
      !f.guiderConnected
          ? 'nightSetupGuiderNone'
          : f.calibrating
              ? 'nightSetupGuiderCalibrating'
              : !f.calibrated
                  ? 'nightSetupGuiderNot'
                  : calibratedAt == null
                      ? 'nightSetupGuiderDone'
                      : 'nightSetupGuiderDoneAt',
      params: <String, String>{
        if (f.guiderConnected && f.calibrated && calibratedAt != null)
          'when': _when(clock, calibratedAt, now),
      },
    ),
    tone: !f.guiderConnected
        ? NightSetupTone.none
        : f.calibrating
            ? NightSetupTone.active
            : f.calibrated
                ? NightSetupTone.done
                : NightSetupTone.none,
  );

  final flats = NightSetupStepVm(
    id: NightSetupStepId.flats,
    target: const NightSetupRoute(AppRoute.flatWizard),
    state: NightText(
      f.flatsCapturing ? 'nightSetupFlatsCapturing' : 'nightSetupFlatsWizard',
    ),
    tone: f.flatsCapturing ? NightSetupTone.active : NightSetupTone.none,
  );

  return <NightSetupStepVm>[
    _connectStep(f.rig, f.hasProfile),
    _coolStep(f.camera),
    polar,
    focus,
    center,
    guider,
    flats,
  ];
}

/// The setup steps, in night order.
final nightSetupStepsProvider = Provider<List<NightSetupStepVm>>((ref) {
  final calibration = ref.watch(calibrationStateProvider);
  return nightSetupSteps(
    NightSetupFacts(
      now: ref.watch(nightNowProvider),
      clock: ref.watch(clockProvider),
      rig: ref.watch(rigDevicesProvider),
      hasProfile:
          ref.watch(activeEquipmentProfileProvider.select((p) => p != null)),
      camera: ref.watch(cameraStateProvider.select(nightCoolFacts)),
      polarRunning: ref.watch(
        polarAlignmentStateProvider.select(
          (s) =>
              s.phase == PolarAlignPhase.measuring ||
              s.phase == PolarAlignPhase.adjusting,
        ),
      ),
      lastPolar: ref.watch(lastPolarAlignmentOfProfileProvider),
      focusRunning:
          ref.watch(autofocusOverlayProvider.select((o) => o.isRunning)),
      lastFocus: ref.watch(
        nightSessionEventsProvider.select((e) => e.autofocusRuns.lastOrNull),
      ),
      lastCenter: ref.watch(
        nightRecentSolvesProvider.select(
          (records) => records
              .where((r) => r.kind == NightSolveKind.center && r.success)
              .firstOrNull,
        ),
      ),
      guiderConnected: ref.watch(
        guiderStateProvider.select((g) => nightConnected(g.connectionState)),
      ),
      calibrated: calibration.isCalibrated,
      calibratedAt: calibration.calibratedAt,
      calibrating: ref
          .watch(phd2StateProvider.select((s) => s == Phd2State.calibrating)),
      flatsCapturing:
          ref.watch(flatWizardProvider.select((s) => s.isCapturing)),
    ),
  );
});

/// The operator's own choice for the strip on one observing night.
typedef NightSetupStripChoice = ({DateTime night, bool collapsed});

const String _choiceKey = 'tonight.setupStrip';

/// Remembers, on this device, whether the operator folded or opened the
/// setup strip, for the night they did it on. The next night starts from
/// the default again.
class NightSetupStripChoiceNotifier
    extends StateNotifier<NightSetupStripChoice?> {
  NightSetupStripChoiceNotifier() : super(null) {
    unawaited(_hydrate());
  }

  bool _chosen = false;

  Future<void> _hydrate() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getString(_choiceKey);
      if (!mounted || _chosen || stored == null) return;
      state = _decode(stored);
    } catch (e) {
      Log.debug('Failed to read $_choiceKey: $e', source: 'Tonight');
    }
  }

  static NightSetupStripChoice? _decode(String stored) {
    final parts = stored.split('|');
    if (parts.length != 2) return null;
    final night = DateTime.tryParse(parts[0]);
    if (night == null) return null;
    return (night: night, collapsed: parts[1] == 'collapsed');
  }

  /// Folds or opens the strip for [night]. A choice that matches what the
  /// run phase would show anyway ([byDefault]) is no choice: it is cleared,
  /// so the strip keeps following the run (opening it again before a run
  /// does not keep it open through the run).
  Future<void> choose({
    required DateTime night,
    required bool collapsed,
    required bool byDefault,
  }) async {
    _chosen = true;
    final keep = collapsed != byDefault;
    state = keep ? (night: night, collapsed: collapsed) : null;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!keep) {
        await prefs.remove(_choiceKey);
        return;
      }
      final day = '${night.year.toString().padLeft(4, '0')}-'
          '${night.month.toString().padLeft(2, '0')}-'
          '${night.day.toString().padLeft(2, '0')}';
      await prefs.setString(
        _choiceKey,
        '$day|${collapsed ? 'collapsed' : 'expanded'}',
      );
    } catch (e) {
      Log.debug('Failed to store $_choiceKey: $e', source: 'Tonight');
    }
  }
}

final nightSetupStripChoiceProvider = StateNotifierProvider<
    NightSetupStripChoiceNotifier, NightSetupStripChoice?>(
  (ref) => NightSetupStripChoiceNotifier(),
);

/// Tonight's observing night, by this computer's clock.
final nightSetupNightProvider = Provider<DateTime>(
  (ref) => observingNightOf(ref.watch(nightNowProvider)),
);

/// Whether the strip shows as one line: the operator's choice for tonight
/// when there is one, otherwise [nightSetupCollapsedByDefaultProvider].
final nightSetupCollapsedProvider = Provider<bool>((ref) {
  final choice = ref.watch(nightSetupStripChoiceProvider);
  if (choice != null && choice.night == ref.watch(nightSetupNightProvider)) {
    return choice.collapsed;
  }
  return ref.watch(nightSetupCollapsedByDefaultProvider);
});

/// Folded from the moment a run starts; open while the night is set up.
final nightSetupCollapsedByDefaultProvider = Provider<bool>((ref) {
  return switch (ref.watch(nightRunPhaseProvider)) {
    NightRunPhase.notSetUp ||
    NightRunPhase.ready ||
    NightRunPhase.armed =>
      false,
    NightRunPhase.running ||
    NightRunPhase.pausedByUser ||
    NightRunPhase.pausedForAction ||
    NightRunPhase.stopping ||
    NightRunPhase.finished =>
      true,
  };
});
