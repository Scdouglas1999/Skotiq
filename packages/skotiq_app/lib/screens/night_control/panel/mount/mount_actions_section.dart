// The Mount section: Home, Flip now, Unpark, Park, Set park, Limits… and a
// line that states the meridian-flip settings in force.
//
// Park is the only control on Tonight that parks the mount, and only after
// the operator confirms it in a dialog. Nothing here parks on its own. Set
// park moves nothing; it asks first because it changes where Park goes.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

import '../../../../localization/skotiq_localizations.dart';
import '../../../../services/command_action_result.dart';
import '../../../../services/mount_command_service.dart';
import '../../../../utils/confirm_dialog.dart';
import '../../../../services/night_actions/manual_action_gating.dart';
import '../../../../services/night_actions/night_action_controller.dart';
import '../../night_control_contracts.dart';
import 'night_mount_tab.dart';
import '../panel_widgets.dart';
import '../../../../router/settings_sections.dart';
import '../../../../router/app_routes.dart';
import '../../../settings/widgets/sequencer_settings.dart'
    show kMeridianFlipSettingsHeading;

/// Where Limits… goes: the meridian flip in the sequencer settings.
final String kNightMountLimitsRoute = AppRoutes.settingsRow(
  SettingsSectionId.sequencer,
  kMeridianFlipSettingsHeading,
);

/// Why Home is refused now, or null. [busy] is the refusal of a command
/// already in flight from the same controls.
String? nightHomeReason(
  NightMountFacts facts,
  SkotiqLocalizations l10n, {
  String? busy,
}) {
  final base = facts.baseReason(l10n) ?? busy;
  if (base != null) return base;
  final mount = facts.mount;
  if (!facts.capabilities!.canFindHome) {
    return l10n.text('nightScopeWhyNoHome');
  }
  if (mount.isHoming) return l10n.text('nightScopeWhyHoming');
  if (mount.isSlewing) return l10n.text('nightScopeWhySlewing');
  return null;
}

/// Why Unpark is refused now, or null. A parked mount needs no run check to
/// unpark: unparking never moves it.
String? nightUnparkReason(
  NightMountFacts facts,
  SkotiqLocalizations l10n, {
  String? busy,
}) {
  final base =
      facts.baseReason(l10n, allowParked: true, allowDuringRun: true) ?? busy;
  if (base != null) return base;
  if (!facts.mount.isParked) return l10n.text('nightScopeWhyNotParked');
  if (!facts.capabilities!.canUnpark) {
    return l10n.text('nightScopeWhyMountCannot');
  }
  return null;
}

/// Why Park is refused now, or null. A loaded run does not refuse it: Park
/// is the operator's own call, and the confirmation says what it does to the
/// run.
String? nightParkReason(
  NightMountFacts facts,
  SkotiqLocalizations l10n, {
  String? busy,
}) {
  final base = facts.baseReason(l10n, allowDuringRun: true) ?? busy;
  if (base != null) return base;
  if (!facts.capabilities!.canPark) {
    return l10n.text('nightScopeWhyMountCannot');
  }
  return null;
}

/// Asks before parking, saying what Park does to a loaded run; true when the
/// operator said park.
Future<bool> nightConfirmPark(BuildContext context, {required bool runActive}) {
  final l10n = context.l10n;
  return ConfirmDialog.show(
    context: context,
    title: l10n.text('nightScopeParkTitle'),
    message: l10n.text(
      runActive ? 'nightScopeParkBodyRun' : 'nightScopeParkBody',
    ),
    confirmLabel: l10n.text('nightScopePark'),
    cancelLabel: l10n.text('cancel'),
    isDestructive: true,
  );
}

class NightMountActionsSection extends ConsumerStatefulWidget {
  const NightMountActionsSection({super.key});

  @override
  ConsumerState<NightMountActionsSection> createState() =>
      _NightMountActionsSectionState();
}

class _NightMountActionsSectionState
    extends ConsumerState<NightMountActionsSection> {
  /// The command in flight ('home', 'park', 'unpark', 'setPark').
  String? _busy;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final facts = watchNightMountFacts(ref, context);
    final mount = facts.mount;
    final caps = facts.capabilities;
    final busy = _busy != null ? l10n.text('nightScopeWhyCommandBusy') : null;

    final homeReason = nightHomeReason(facts, l10n, busy: busy);
    final unparkReason = nightUnparkReason(facts, l10n, busy: busy);

    final parkReason = nightParkReason(facts, l10n, busy: busy);

    // Moves nothing, but changes where every later Park goes; a loaded run
    // owns the mount, so it waits.
    String? setParkReason = facts.baseReason(l10n) ?? busy;
    if (setParkReason == null) {
      if (!caps!.canSetPark) {
        setParkReason = l10n.text('nightScopeWhyNoSetPark');
      } else if (mount.isHoming) {
        setParkReason = l10n.text('nightScopeWhyHoming');
      } else if (mount.isSlewing) {
        setParkReason = l10n.text('nightScopeWhySlewing');
      } else {
        // The service's own refusal, should it ever disagree.
        setParkReason = MountCommandService.setParkUnavailableReason(
          mountState: mount,
          isConnected: facts.connected,
          canSetPark: caps.canSetPark,
        );
      }
    }

    // During a running run this asks the run's own meridian trigger to flip.
    final flipReason = facts.flipInProgress
        ? l10n.text('nightActBusyFlip')
        : manualActionDisabledReason(
            facts.inputs,
            ManualActionId.flip,
          )?.resolve(l10n);
    final flipInFlight = facts.flipInProgress ||
        (facts.inputs.action.isBusy &&
            facts.inputs.action.active == ManualActionId.flip);

    return NightPanelSection(
      title: l10n.text('nightScopeMount'),
      trailing: facts.connected ? mount.deviceName : null,
      children: [
        NightPanelButtonGrid(
          buttons: [
            NightPanelButtonSpec(
              key: const ValueKey<String>('nightMount.home'),
              label: l10n.text('nightScopeHome'),
              busy: _busy == 'home' || mount.isHoming,
              tooltip: l10n.text('nightScopeHomeCaution'),
              disabledReason: homeReason,
              onPressed: homeReason == null
                  ? () => _run(
                        'home',
                        () => ref.read(mountCommandServiceProvider).findHome(),
                      )
                  : null,
            ),
            NightPanelButtonSpec(
              key: const ValueKey<String>('nightMount.flip'),
              label: l10n.text('nightActFlip'),
              busy: flipInFlight,
              disabledReason: flipReason,
              onPressed: flipReason == null
                  ? () => unawaited(ref.read(nightActionApiProvider).flipNow())
                  : null,
            ),
            NightPanelButtonSpec(
              key: const ValueKey<String>('nightMount.unpark'),
              label: l10n.text('nightScopeUnpark'),
              busy: _busy == 'unpark',
              disabledReason: unparkReason,
              onPressed: unparkReason == null
                  ? () => _run(
                        'unpark',
                        () => ref.read(mountCommandServiceProvider).unpark(),
                      )
                  : null,
            ),
            NightPanelButtonSpec(
              key: const ValueKey<String>('nightMount.park'),
              label: l10n.text('nightScopePark'),
              busy: _busy == 'park',
              disabledReason: parkReason,
              onPressed: parkReason == null
                  ? () => unawaited(_confirmPark(facts.runActive))
                  : null,
            ),
            NightPanelButtonSpec(
              key: const ValueKey<String>('nightMount.setPark'),
              label: l10n.text('nightScopeSetPark'),
              busy: _busy == 'setPark',
              disabledReason: setParkReason,
              onPressed: setParkReason == null
                  ? () => unawaited(_confirmSetPark())
                  : null,
            ),
            NightPanelButtonSpec(
              key: const ValueKey<String>('nightMount.limits'),
              label: l10n.text('nightScopeLimits'),
              onPressed: () => context.go(kNightMountLimitsRoute),
            ),
          ],
        ),
        const _FlipSettingsLine(),
      ],
    );
  }

  Future<void> _confirmPark(bool runActive) async {
    final confirmed = await nightConfirmPark(context, runActive: runActive);
    if (!confirmed || !mounted) return;
    await _run('park', () => ref.read(mountCommandServiceProvider).park());
  }

  /// Stores the current pointing as the park position, after the operator
  /// confirms; nothing moves.
  Future<void> _confirmSetPark() async {
    final l10n = context.l10n;
    final confirmed = await ConfirmDialog.show(
      context: context,
      title: l10n.text('nightScopeSetParkTitle'),
      message: l10n.text('nightScopeSetParkBody'),
      confirmLabel: l10n.text('nightScopeSetPark'),
      cancelLabel: l10n.text('cancel'),
    );
    if (!confirmed || !mounted) return;
    await _run(
      'setPark',
      () => ref.read(mountCommandServiceProvider).setParkHere(),
    );
  }

  Future<void> _run(
    String id,
    Future<CommandActionResult> Function() command,
  ) async {
    setState(() => _busy = id);
    try {
      final result = await command();
      if (mounted) showNightCommandResult(context, result);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }
}

/// "Flips 5 min past the meridian · recenters after · settles 10 s".
class _FlipSettingsLine extends ConsumerWidget {
  const _FlipSettingsLine();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final enabled = ref.watch(isMeridianFlipEnabledProvider);
    if (!enabled) return NightPanelNote(l10n.text('nightScopeFlipOff'));
    final settings = ref.watch(effectiveMeridianFlipSettingsProvider);
    return NightPanelNote(nightFlipSettingsText(l10n, settings));
  }
}

/// The flip settings in force, in one line.
String nightFlipSettingsText(
  SkotiqLocalizations l10n,
  MeridianFlipSettings settings,
) {
  String number(double value) => value == value.roundToDouble()
      ? value.toInt().toString()
      : value.toStringAsFixed(1);
  final trigger = switch (settings.triggerMethod) {
    MeridianTriggerMethod.minutesPastMeridian => l10n.text(
        'nightScopeFlipPast',
        params: {'minutes': number(settings.minutesPastMeridian)},
      ),
    MeridianTriggerMethod.hourAngleThreshold => l10n.text(
        'nightScopeFlipHourAngle',
        params: {'hours': number(settings.hourAngleThreshold)},
      ),
    MeridianTriggerMethod.minutesBeforeLimit => l10n.text(
        'nightScopeFlipBeforeLimit',
        params: {'minutes': number(settings.minutesBeforeLimit)},
      ),
    MeridianTriggerMethod.onTrackingLimitHit => l10n.text(
        'nightScopeFlipAtLimit',
      ),
  };
  return [
    trigger,
    if (settings.recenterAfterFlip) l10n.text('nightScopeFlipRecenter'),
    l10n.text(
      'nightScopeFlipSettle',
      params: {'seconds': number(settings.settleTimeSeconds)},
    ),
  ].join(' · ');
}
