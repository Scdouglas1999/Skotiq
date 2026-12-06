// "Before you start": every check between the rig as it stands and a run.
//
// It merges the device states, the disk projection for the loaded plan, the
// weather source, the configured dawn policy and the first-light setup steps
// (site, capture folder, devices, solver).
// The catalogs step has no row here: annotation catalogs do not stop a run.
//
// The dawn row states the policy the weather-safety evaluator and SafeRig
// actually apply:
//  * no site on record: there is no dawn rule at all;
//  * "Park before dawn" off: nothing parks the mount at dawn;
//  * on, with a site: 30 minutes before astronomical dawn a running run is
//    parked; a mount with nothing running only has its tracking turned off.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../services/android_alert_permission.dart';
import 'package:skotiq_astro/format.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';

import '../../../../services/night_actions/night_solver_status.dart';
import '../../night_control_contracts.dart';
import '../plan/night_plan_inputs.dart';
import 'conditions_provider.dart';
import 'session_stats_provider.dart';
import '../../../../utils/guider_state_label.dart';
import '../../../../services/night_session/night_now.dart';
import '../../night_format.dart';
import 'session_readings.dart';

const _site = SettingsDestination(SettingsTopic.location);
const _folder = SettingsDestination(SettingsTopic.filesStorage);
const _solver = ScreenDestination(AppScreen.plateSolving);
const _weather = SettingsDestination(SettingsTopic.weatherSafety);
const _dawn = SettingsDestination(SettingsTopic.sequencer);

/// The loaded plan's disk projection; null without a plan or while it runs.
final nightDiskProjectionProvider = Provider<DiskSpaceProjection?>((ref) {
  return ref.watch(sequenceDiskProjectionProvider).valueOrNull?.projection;
});

/// When the dawn rule parks a running run tonight (see [dawnParkTime]).
DateTime? nightDawnParkTime({
  required DateTime now,
  required double latitude,
  required double longitude,
}) =>
    dawnParkTime(now: now, latitude: latitude, longitude: longitude);

ChecklistItemVm _row(
  ChecklistItemId id,
  ChecklistItemState state,
  String titleKey, {
  NightText? detail,
  String? actionKey,
  Destination? destination,
  bool connectsProfile = false,
}) =>
    ChecklistItemVm(
      id: id,
      state: state,
      title: NightText(titleKey),
      detail: detail,
      actionLabel: actionKey == null ? null : NightText(actionKey),
      destination: destination,
      connectsProfile: connectsProfile,
    );

ChecklistItemVm _notConnected(
  ChecklistItemId id,
  String titleKey,
  ChecklistItemState state,
) =>
    _row(
      id,
      state,
      titleKey,
      detail: const NightText('nightSessionDeviceNotConnected'),
      actionKey: 'nightSessionActionConnect',
      // Connect does what it says: the profile's devices, in place.
      connectsProfile: true,
    );

/// Whether the loaded plan takes a parked mount out of park: it has an
/// Unpark step, or a Slew, which unparks before it moves. Null without a
/// plan that can run.
final nightPlanUnparksMountProvider = Provider<bool?>((ref) {
  final tree = ref.watch(nightPlanTreeProvider);
  if (tree == null || !tree.launchable) return null;
  return tree.steps.any(
    (step) => step.node is UnparkNode || step.node is SlewNode,
  );
});

NightText _cameraCheckDetail(CameraStateSnapshot camera) {
  final temp = camera.temperature;
  if (temp == null) return const NightText('nightSessionCheckConnected');
  if (camera.isCooling && !camera.sensorAtSetpoint) {
    return NightText(
      'nightSessionCheckCameraCooling',
      params: <String, String>{
        'temp': nightFixed(temp, 1),
        'target': nightFixed(camera.targetTemp, 0),
      },
    );
  }
  return NightText(
    'nightSessionCheckCameraAt',
    params: <String, String>{'temp': nightCelsius(temp)},
  );
}

NightText _filterCheckDetail(FilterWheelState wheel) {
  final slot = wheel.currentPosition;
  final names = wheel.filterNames;
  final name =
      slot != null && slot >= 0 && slot < names.length ? names[slot] : null;
  return NightText(
    name == null || name.isEmpty
        ? 'nightSessionCheckFilterSlots'
        : 'nightSessionCheckFilterSlotsAt',
    params: <String, String>{
      'count': '${names.length}',
      if (name != null) 'name': name,
    },
  );
}

final nightBeforeYouStartProvider = Provider<List<ChecklistItemVm>>((ref) {
  // Each device through a select of what its row shows: a whole state changes
  // with every telemetry poll, and each recompute costs a frame.
  final camera = ref.watch(
    cameraStateProvider.select(
      (c) => (
        connected: nightConnected(c.connectionState),
        detail: _cameraCheckDetail(c),
      ),
    ),
  );
  final wheel = ref.watch(
    filterWheelStateProvider.select(
      (w) => (
        connected: nightConnected(w.connectionState),
        detail: _filterCheckDetail(w),
      ),
    ),
  );
  final focuser = ref.watch(
    focuserStateProvider.select(
      (f) =>
          (connected: nightConnected(f.connectionState), position: f.position),
    ),
  );
  final mount = ref.watch(
    mountStateProvider.select(
      (m) => (
        connected: nightConnected(m.connectionState),
        isParked: m.isParked,
        isTracking: m.isTracking,
      ),
    ),
  );
  final guiderConnected = ref.watch(
    guiderStateProvider.select((g) => nightConnected(g.connectionState)),
  );
  final phd2 = ref.watch(phd2StateProvider);
  final assigned = ref.watch(rigDevicesProvider).assigned.toSet();
  final settings = ref.watch(appSettingsProvider).valueOrNull;
  final solver = ref.watch(nightSolverStatusProvider);
  final projection = ref.watch(nightDiskProjectionProvider);
  final freeBytes = ref.watch(nightCaptureFreeBytesProvider);
  final folder = ref.watch(captureFolderReadinessProvider);
  final conditions = ref.watch(nightConditionsSourceProvider);
  final safety = ref.watch(nightSafetyReadingProvider);
  final planUnparks = ref.watch(nightPlanUnparksMountProvider);

  final rows = <ChecklistItemVm>[];

  // Camera: the one device a run cannot start without.
  if (!camera.connected) {
    rows.add(
      _notConnected(
        ChecklistItemId.camera,
        'nightSessionCheckCamera',
        ChecklistItemState.blocked,
      ),
    );
  } else {
    rows.add(
      _row(
        ChecklistItemId.camera,
        ChecklistItemState.ok,
        'nightSessionCheckCamera',
        detail: camera.detail,
      ),
    );
  }

  // Filter wheel and focuser: checked when connected or when the profile
  // assigns one.
  if (wheel.connected) {
    rows.add(
      _row(
        ChecklistItemId.filterWheel,
        ChecklistItemState.ok,
        'nightSessionCheckFilter',
        detail: wheel.detail,
      ),
    );
  } else if (assigned.contains(DeviceType.filterWheel)) {
    rows.add(
      _notConnected(
        ChecklistItemId.filterWheel,
        'nightSessionCheckFilter',
        ChecklistItemState.attention,
      ),
    );
  }

  if (focuser.connected) {
    final position = focuser.position;
    rows.add(
      _row(
        ChecklistItemId.focuser,
        ChecklistItemState.ok,
        'nightSessionCheckFocuser',
        detail: position == null
            ? const NightText('nightSessionCheckConnected')
            : nightFocuserSteps(position),
      ),
    );
  } else if (assigned.contains(DeviceType.focuser)) {
    rows.add(
      _notConnected(
        ChecklistItemId.focuser,
        'nightSessionCheckFocuser',
        ChecklistItemState.attention,
      ),
    );
  }

  // Mount: readiness treats it as desirable, not required, so a missing
  // mount needs a look rather than blocking. Parked is where a mount rests
  // between nights: it needs a look only under a plan that would leave it
  // there.
  if (mount.connected) {
    final staysParked = mount.isParked && planUnparks == false;
    rows.add(
      _row(
        ChecklistItemId.mount,
        staysParked ? ChecklistItemState.attention : ChecklistItemState.ok,
        'nightSessionCheckMount',
        // The Mount tab holds Unpark.
        actionKey: staysParked ? 'nightSessionActionUnpark' : null,
        detail: NightText(
          mount.isParked
              ? switch (planUnparks) {
                  true => 'nightSessionCheckMountParkedUnparks',
                  false => 'nightSessionCheckMountParkedStays',
                  null => mount.isTracking
                      ? 'nightSessionCheckMountParkedTracking'
                      : 'nightSessionCheckMountParked',
                }
              : (mount.isTracking
                  ? 'nightSessionCheckMountTracking'
                  : 'nightSessionCheckMountIdle'),
        ),
      ),
    );
  } else {
    rows.add(
      _notConnected(
        ChecklistItemId.mount,
        'nightSessionCheckMount',
        ChecklistItemState.attention,
      ),
    );
  }

  // Guider: connected but idle is the board's "!" row with an in-place Loop.
  if (guiderConnected) {
    final working = phd2 == Phd2State.guiding ||
        phd2 == Phd2State.looping ||
        phd2 == Phd2State.calibrating ||
        phd2 == Phd2State.settling;
    rows.add(
      working
          ? _row(
              ChecklistItemId.guider,
              ChecklistItemState.ok,
              'nightSessionCheckGuider',
              detail: NightText(
                guiderStateLabel(phd2,
                        cameraLost: ref.watch(guiderLoopingCameraLostProvider))
                    .$1,
              ),
            )
          : _row(
              ChecklistItemId.guider,
              ChecklistItemState.attention,
              'nightSessionCheckGuider',
              // The guider's name is in Equipment; the row says its state.
              detail: const NightText('nightSessionCheckGuiderIdle'),
              actionKey: 'nightSessionActionLoop',
            ),
    );
  } else if (assigned.contains(DeviceType.guider)) {
    rows.add(
      _notConnected(
        ChecklistItemId.guider,
        'nightSessionCheckGuider',
        ChecklistItemState.attention,
      ),
    );
  }

  if (solver != null) {
    rows.add(
      solver.ready
          ? _row(
              ChecklistItemId.solver,
              ChecklistItemState.ok,
              'nightSessionCheckSolver',
              detail: solver.name == null
                  ? const NightText('nightSessionCheckSolverReady')
                  : NightText.literal(solver.name!),
            )
          : _row(
              ChecklistItemId.solver,
              ChecklistItemState.attention,
              'nightSessionCheckSolver',
              detail: const NightText('nightSessionCheckSolverMissing'),
              actionKey: 'nightSessionActionSetUp',
              destination: _solver,
            ),
    );
  }

  // Disk: the capture folder first (a setup step), then the plan's needs.
  if (folder == CaptureFolderReadiness.notSet) {
    rows.add(
      _row(
        ChecklistItemId.disk,
        ChecklistItemState.blocked,
        'nightSessionCheckDisk',
        detail: const NightText('nightSessionCheckDiskNoFolder'),
        actionKey: 'nightSessionActionChoose',
        destination: _folder,
      ),
    );
  } else if (folder == CaptureFolderReadiness.notOnHost) {
    rows.add(
      _row(
        ChecklistItemId.disk,
        ChecklistItemState.blocked,
        'nightSessionCheckDisk',
        detail: const NightText('nightSessionCheckDiskFolderMissing'),
        actionKey: 'nightSessionActionChoose',
        destination: _folder,
      ),
    );
  } else if (projection != null) {
    rows.add(
      _row(
        ChecklistItemId.disk,
        switch (projection.severity) {
          DiskSpaceSeverity.blocking => ChecklistItemState.blocked,
          DiskSpaceSeverity.warning => ChecklistItemState.attention,
          DiskSpaceSeverity.info => ChecklistItemState.ok,
        },
        'nightSessionCheckDisk',
        detail: NightText(
          'nightSessionCheckDiskPlan',
          params: <String, String>{
            'free': ByteFormat.size(projection.freeBytes),
            'need': ByteFormat.size(projection.projectedBytes),
          },
        ),
      ),
    );
  } else if (freeBytes != null) {
    rows.add(
      _row(
        ChecklistItemId.disk,
        ChecklistItemState.ok,
        'nightSessionCheckDisk',
        detail: NightText(
          'nightSessionCheckDiskFree',
          params: <String, String>{'free': ByteFormat.size(freeBytes)},
        ),
      ),
    );
  }

  // Weather: without a device, safety has nothing to react to.
  switch (conditions) {
    case ConditionsSource.device:
      final safe = safety.safe;
      rows.add(
        !safety.monitoring
            ? _row(
                ChecklistItemId.weather,
                ChecklistItemState.attention,
                'nightSessionCheckWeather',
                detail: const NightText('nightSessionCheckWeatherOff'),
                actionKey: 'nightSessionActionSettings',
                destination: _weather,
              )
            // No verdict reached this machine, or none was reported: not
            // ticked as a device reporting.
            : safety.hostUnknown || safety.noData
                ? _row(
                    ChecklistItemId.weather,
                    ChecklistItemState.attention,
                    'nightSessionCheckWeather',
                    detail: NightText(
                      safety.hostUnknown
                          ? 'nightWeatherHostUnknown'
                          : 'nightWeatherDecidedByNoData',
                    ),
                    actionKey: 'nightSessionActionSettings',
                    destination: _weather,
                  )
                : _row(
                    ChecklistItemId.weather,
                    safe == false
                        ? ChecklistItemState.attention
                        : ChecklistItemState.ok,
                    'nightSessionCheckWeather',
                    detail: NightText(
                      safe == null
                          ? 'nightSessionCheckWeatherDevice'
                          : safe
                              ? 'nightSessionCheckWeatherSafe'
                              : 'nightSessionCheckWeatherUnsafe',
                    ),
                    actionKey:
                        safe == false ? 'nightSessionActionSettings' : null,
                    destination: safe == false ? _weather : null,
                  ),
      );
    case ConditionsSource.internet:
      rows.add(
        _row(
          ChecklistItemId.weather,
          ChecklistItemState.attention,
          'nightSessionCheckWeather',
          detail: const NightText('nightSessionCheckWeatherInternet'),
          actionKey: 'nightSessionActionAdd',
          destination: _weather,
        ),
      );
    case ConditionsSource.none:
      rows.add(
        _row(
          ChecklistItemId.weather,
          ChecklistItemState.attention,
          'nightSessionCheckWeather',
          detail: const NightText('nightSessionCheckWeatherNone'),
          actionKey: 'nightSessionActionAdd',
          destination: _weather,
        ),
      );
  }

  // Dawn and site: both read the stored settings, so both wait for them.
  if (settings != null) {
    if (!settings.hasObserverLocation) {
      rows.add(
        _row(
          ChecklistItemId.dawn,
          ChecklistItemState.attention,
          'nightSessionCheckDawn',
          detail: const NightText('nightSessionCheckDawnNoSite'),
        ),
      );
    } else if (!settings.parkBeforeDawn) {
      rows.add(
        _row(
          ChecklistItemId.dawn,
          ChecklistItemState.attention,
          'nightSessionCheckDawn',
          detail: const NightText('nightSessionCheckDawnOff'),
          actionKey: 'nightSessionActionSettings',
          destination: _dawn,
        ),
      );
    } else {
      final park = nightDawnParkTime(
        now: ref.watch(nightSessionNowProvider),
        latitude: settings.latitude,
        longitude: settings.longitude,
      );
      rows.add(
        park == null
            ? _row(
                ChecklistItemId.dawn,
                ChecklistItemState.ok,
                'nightSessionCheckDawn',
                detail: const NightText('nightSessionCheckDawnNoDark'),
              )
            : _row(
                ChecklistItemId.dawn,
                ChecklistItemState.ok,
                'nightSessionCheckDawn',
                detail: NightText(
                  'nightSessionCheckDawnPark',
                  params: <String, String>{
                    'time': ClockFormat.hm(
                        ref.watch(clockProvider).wallClockOf(park)),
                  },
                ),
              ),
      );
    }
    if (!settings.hasObserverLocation) {
      rows.add(
        _row(
          ChecklistItemId.site,
          ChecklistItemState.attention,
          'nightSessionCheckSite',
          detail: const NightText('nightSessionCheckSiteMissing'),
          actionKey: 'nightSessionActionSetSite',
          destination: _site,
        ),
      );
    }
  }

  // The phone is what tells the operator the run stopped, guiding was lost
  // or the clouds came; without its alerts it would say nothing.
  if (!ref.watch(androidNotificationsAuthorizedProvider)) {
    rows.add(
      _row(
        ChecklistItemId.alerts,
        ChecklistItemState.attention,
        'nightSessionCheckAlerts',
        detail: const NightText('nightSessionCheckAlertsOff'),
        actionKey: 'nightSessionActionTurnOn',
      ),
    );
  }

  return rows;
});
