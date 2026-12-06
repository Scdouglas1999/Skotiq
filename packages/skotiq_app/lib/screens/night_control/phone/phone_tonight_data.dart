// What the phone's Tonight board shows before a run, read from the providers
// the rest of Tonight already uses: the first-light steps come from the
// "Before you start" rows, the plan's targets from the plan tree and its
// timing, tonight's picks from the host's ranking.
import 'dart:io' show Platform;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_astro/skotiq_astro.dart' show AstronomyCalculations;
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

import '../data/plan/night_plan_inputs.dart';
import '../data/plan/night_timeline_provider.dart';
import '../data/session/before_you_start_provider.dart';
import '../night_control_contracts.dart';

/// The six things a fresh rig needs before its first night, in the order
/// they are best done.
enum PhoneSetupStepId { site, folder, equipment, solver, weather, alerts }

/// One step of "Set up your rig": done, or the checklist row that does it.
class PhoneSetupStep {
  const PhoneSetupStep({required this.id, required this.done, this.item});

  final PhoneSetupStepId id;
  final bool done;

  /// The "Before you start" row this step stands for while it is not done;
  /// its action is the step's button.
  final ChecklistItemVm? item;
}

/// "Set up your rig" and the checklist rows it leaves to "Before you start".
class PhoneSetupVm {
  const PhoneSetupVm({required this.steps, required this.rest});

  /// Empty once the site, the capture folder and an equipment profile are
  /// all set: from then on the board leads with the night and the rig.
  final List<PhoneSetupStep> steps;

  /// Every checklist row the steps do not stand for, in checklist order.
  final List<ChecklistItemVm> rest;

  bool get showsCard => steps.isNotEmpty;

  int get done => steps.where((s) => s.done).length;

  /// The first step not done: the one whose button is filled.
  PhoneSetupStepId? get next {
    for (final step in steps) {
      if (!step.done) return step.id;
    }
    return null;
  }
}

/// The checklist rows that are about one device being connected.
const Set<ChecklistItemId> phoneDeviceRows = <ChecklistItemId>{
  ChecklistItemId.camera,
  ChecklistItemId.filterWheel,
  ChecklistItemId.focuser,
  ChecklistItemId.mount,
  ChecklistItemId.guider,
};

/// Whether a disk row is about the capture folder rather than free space.
bool _isFolderRow(ChecklistItemVm item) =>
    item.id == ChecklistItemId.disk &&
    item.state == ChecklistItemState.blocked &&
    item.destination != null;

final phoneSetupProvider = Provider<PhoneSetupVm>((ref) {
  final items = ref.watch(nightBeforeYouStartProvider);
  final profile = ref.watch(
    activeEquipmentProfileProvider.select((p) => p != null),
  );

  ChecklistItemVm? find(bool Function(ChecklistItemVm) test) {
    for (final item in items) {
      if (test(item)) return item;
    }
    return null;
  }

  final site = find((i) => i.id == ChecklistItemId.site);
  final folder = find(_isFolderRow);
  if (site == null && folder == null && profile) {
    return PhoneSetupVm(steps: const <PhoneSetupStep>[], rest: items);
  }

  ChecklistItemVm? open(ChecklistItemId id) =>
      find((i) => i.id == id && i.state != ChecklistItemState.ok);
  // A step is done only on a row that says so. The site and alerts rows
  // exist only while something is missing, so for them no row is done (the
  // site's once the settings have loaded); the solver, weather, camera and
  // disk rows report their state, so no row there means not known yet.
  bool settled(ChecklistItemId id) =>
      find((i) => i.id == id && i.state == ChecklistItemState.ok) != null;
  final settingsLoaded = ref.watch(
    appSettingsProvider.select((s) => s.valueOrNull != null),
  );

  final camera = open(ChecklistItemId.camera);
  final solver = open(ChecklistItemId.solver);
  final weather = open(ChecklistItemId.weather);
  final alerts = open(ChecklistItemId.alerts);
  final diskKnown =
      find((i) => i.id == ChecklistItemId.disk && !_isFolderRow(i)) != null;
  final steps = <PhoneSetupStep>[
    PhoneSetupStep(
      id: PhoneSetupStepId.site,
      done: settingsLoaded && site == null,
      item: site,
    ),
    PhoneSetupStep(
      id: PhoneSetupStepId.folder,
      done: folder == null && diskKnown,
      item: folder,
    ),
    PhoneSetupStep(
      id: PhoneSetupStepId.equipment,
      done: profile && settled(ChecklistItemId.camera),
      item: camera,
    ),
    PhoneSetupStep(
      id: PhoneSetupStepId.solver,
      done: settled(ChecklistItemId.solver),
      item: solver,
    ),
    PhoneSetupStep(
      id: PhoneSetupStepId.weather,
      done: settled(ChecklistItemId.weather),
      item: weather,
    ),
    PhoneSetupStep(
      id: PhoneSetupStepId.alerts,
      done: alerts == null,
      item: alerts,
    ),
  ];
  final shown = <ChecklistItemVm>{
    for (final step in steps)
      if (step.item case final item?) item,
  };
  // The dawn rule without a site says only that the site is missing, which
  // the first step already says; a device not connected before there is a
  // profile is what the equipment step is for.
  final equipmentDone = steps[2].done;
  final rest = <ChecklistItemVm>[
    for (final item in items)
      if (!shown.contains(item) &&
          !(site != null && item.id == ChecklistItemId.dawn) &&
          !(!equipmentDone && phoneDeviceRows.contains(item.id)))
        item,
  ];
  return PhoneSetupVm(steps: steps, rest: rest);
});

/// Altitude samples across the night, sunset to sunrise.
const int kPhoneCurveSamples = 48;

/// A target's altitude in degrees from sunset to sunrise, evenly sampled;
/// null with no site or no night.
final phoneAltitudeCurveProvider = Provider.autoDispose
    .family<List<double>?, ({double raHours, double decDegrees})>((ref, at) {
  final site = ref.watch(appObserverLocationProvider);
  final night = ref.watch(tonightDarkWindowProvider);
  if (site == null || night == null) return null;
  final sunset = night.twilight.sunset ?? night.start;
  final sunrise = night.twilight.sunrise ?? night.end;
  final step = sunrise.difference(sunset) ~/ (kPhoneCurveSamples - 1);
  return <double>[
    for (var i = 0; i < kPhoneCurveSamples; i++)
      AstronomyCalculations.equatorialToHorizontal(
        raDeg: at.raHours * 15.0,
        decDeg: at.decDegrees,
        latitudeDeg: site.latitude,
        lstHours: AstronomyCalculations.localSiderealTime(
          sunset.add(step * i),
          site.longitude,
        ),
      ).$1,
  ];
});

/// One target of the loaded plan, as the plan card lists it.
class PhonePlanTarget {
  const PhonePlanTarget({
    required this.name,
    required this.raHours,
    required this.decDegrees,
    this.start,
    this.filters = const <String>[],
    this.frames,
  });

  final String name;
  final double raHours;
  final double decDegrees;

  /// When the run reaches it, on the operator's clock; null when the
  /// estimator has no time for it.
  final DateTime? start;

  /// The light filters its steps use, in the order they first do.
  final List<String> filters;

  /// Light frames planned; null when a loop runs until a time or condition.
  final int? frames;
}

final phonePlanTargetsProvider = Provider<List<PhonePlanTarget>>((ref) {
  final tree = ref.watch(nightPlanTreeProvider);
  if (tree == null) return const <PhonePlanTarget>[];
  final clock = ref.watch(clockProvider);
  final starts = <String, DateTime>{
    for (final window in ref.watch(nightTargetWindowsProvider))
      window.target.id: clock.wallClockOf(window.start),
  };
  return <PhonePlanTarget>[
    for (final target in tree.targets)
      () {
        final filters = <String>[];
        var frames = 0;
        var open = false;
        for (final entry in tree.entries) {
          if (entry.targetId != target.id) continue;
          final node = entry.node;
          if (node is ExposureNode && node.frameType != FrameType.light) {
            continue;
          }
          for (final run in node.kind.captures(node)) {
            frames += run.count * entry.multiplier;
            if (entry.openEnded) open = true;
            final filter = run.filter;
            if (filter != null &&
                filter.isNotEmpty &&
                !filters.contains(filter)) {
              filters.add(filter);
            }
          }
          if (node.capturesUntilStopped) {
            open = true;
            for (final filter in node.kind.filtersOf(node)) {
              if (!filters.contains(filter)) filters.add(filter);
            }
          }
        }
        return PhonePlanTarget(
          name: target.displayName,
          raHours: target.raHours,
          decDegrees: target.decDegrees,
          start: starts[target.id],
          filters: filters,
          frames: open ? null : frames,
        );
      }(),
  ];
});

/// How many of tonight's ranked targets the board offers.
const int kPhoneBestTargets = 2;

/// The imaging computer this app drives, as it named itself when linked.
class PhoneHostIdentity {
  const PhoneHostIdentity({required this.name, this.version, this.platform});

  final String name;
  final String? version;
  final String? platform;
}

/// The linked host's name, version and system; null when the host is this
/// process.
final phoneHostIdentityProvider = Provider<PhoneHostIdentity?>((ref) {
  if (!ref.watch(isRemoteClientProvider)) return null;
  // A phone links through its own connect flow, a desktop through the
  // remembered rig.
  if (Platform.isAndroid || Platform.isIOS) {
    final server = ref.watch(
      rigConnectionProvider.select((c) => c.state.connected),
    );
    if (server != null && server.name.isNotEmpty) {
      return PhoneHostIdentity(name: server.name, version: server.version);
    }
    return null;
  }
  final rig = ref.watch(rememberedRigProvider).valueOrNull;
  if (rig == null || !rig.active || rig.name.isEmpty) return null;
  return PhoneHostIdentity(
    name: rig.name,
    version: rig.version,
    platform: rig.platform,
  );
});

/// True while this app is linked to no imaging computer and runs no rig of
/// its own (not even the phone's demo rig).
final phoneNoHostProvider = Provider<bool>(
  (ref) => ref.watch(
    backendProvider.select((b) => b.hostPlace == HostPlace.none),
  ),
);
