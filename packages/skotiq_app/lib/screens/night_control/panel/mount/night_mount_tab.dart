// The right panel's Mount tab (board TonightMount): where the mount points,
// tracking rates, the move pad, Go to, and the mount's own actions.
//
// Nothing on this tab moves the mount on its own. Park asks first, and
// while a run is loaded the run owns pointing and tracking, so those
// controls say so instead of acting.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_astro/format.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../../localization/skotiq_localizations.dart';
import '../../../../services/command_action_result.dart';
import '../../../../services/mount_command_service.dart';
import '../../../../utils/snackbar_helper.dart';
import '../../../../services/night_actions/manual_action_gating.dart';
import '../../../../services/night_actions/night_action_controller.dart';
import 'mount_actions_section.dart';
import 'mount_go_to.dart';
import '../../../../widgets/mount/mount_move_pad.dart';
import '../panel_widgets.dart';
import '../stale_readings_note.dart';
import 'package:skotiq_app/widgets/mount_guard/mount_guard_banner.dart';
import '../../../../utils/watch_while_shown.dart';
import 'package:skotiq_astro/skotiq_astro.dart';
import '../../../../services/night_session/night_now.dart';

/// What every Mount-tab control gates on, read once per build.
@immutable
class NightMountFacts {
  const NightMountFacts({
    required this.mount,
    required this.inputs,
    required this.capabilities,
    required this.capabilitiesLoading,
    this.guardBlockReason,
    this.flipInProgress = false,
    this.slewRefusal,
  });

  final MountState mount;
  final NightActionInputs inputs;

  /// Null while loading, or when the driver did not report them.
  final MountCapabilities? capabilities;
  final bool capabilitiesLoading;

  /// Why the mount guard refuses automatic moves (the mount moved on its own
  /// or its position is unknown), or null.
  final String? guardBlockReason;

  final bool flipInProgress;

  /// Why the run refuses a hand slew now (a GoTo, a jog), or null.
  final String? slewRefusal;

  bool get connected =>
      mount.connectionState == DeviceConnectionState.connected &&
      mount.deviceId != null;

  bool get runActive => inputs.runActive;

  /// The first reason any mount command is refused, or null.
  ///
  /// [allowParked] for Unpark and the commands that work on a parked mount;
  /// [allowDuringRun] for the ones a loaded run does not own;
  /// [allowWhileGuarded] for jogging, which stays open while the mount guard
  /// refuses automatic moves; [handSlew] for a GoTo or a jog, which the run
  /// admits while it is paused.
  String? baseReason(
    SkotiqLocalizations l10n, {
    bool allowParked = false,
    bool allowDuringRun = false,
    bool allowWhileGuarded = false,
    bool handSlew = false,
  }) {
    if (!inputs.canCommand) return l10n.text('nightActWhyNoHost');
    if (!connected) return l10n.text('nightActWhyNoMount');
    if (flipInProgress) return l10n.text('nightActBusyFlip');
    if (!allowWhileGuarded && guardBlockReason != null) {
      return guardBlockReason;
    }
    if (handSlew) {
      final refused = slewRefusal;
      if (refused != null) return refused;
    } else if (!allowDuringRun && runActive) {
      return l10n.text('nightActWhyRunOwns');
    }
    final action = inputs.action;
    if (action.isBusy) {
      final active = action.active;
      return l10n.text(
        active == null
            ? 'nightActWhyBusy'
            : manualActionKey('nightActBusy', active),
      );
    }
    if (!allowParked && mount.isParked) return l10n.text('nightActWhyParked');
    if (capabilities == null) {
      return l10n.text(
        capabilitiesLoading
            ? 'nightScopeJogReadingCaps'
            : 'nightScopeWhyNoCapabilities',
      );
    }
    return null;
  }
}

/// The mount's facts, followed only while the tab is shown: its state changes
/// with every position poll.
NightMountFacts watchNightMountFacts(WidgetRef ref, BuildContext context) {
  final mount = ref.watchWhileShown(context, mountStateProvider);
  final deviceId = mount.deviceId;
  // No mount, no capabilities to ask about.
  final caps =
      deviceId == null ? null : ref.watch(mountCapabilitiesProvider(deviceId));
  return NightMountFacts(
    mount: mount,
    inputs: ref.watch(nightActionInputsProvider),
    capabilities: caps?.valueOrNull,
    capabilitiesLoading: caps?.isLoading == true,
    guardBlockReason: ref.watch(mountGuardEntryProvider(deviceId))?.blockReason,
    flipInProgress: ref.watch(isFlipInProgressProvider),
    slewRefusal:
        ref.watch(manualCommandRefusalProvider(RigActivity.slew))?.message,
  );
}

/// Shows a failed (or worded) command result; a silent success stays silent.
void showNightCommandResult(BuildContext context, CommandActionResult result) {
  if (!context.mounted) return;
  if (!result.isSuccess || result.hasMessage) {
    context.showCommandActionResult(result);
  }
}

class NightMountTab extends ConsumerStatefulWidget {
  const NightMountTab({super.key});

  @override
  ConsumerState<NightMountTab> createState() => _NightMountTabState();
}

class _NightMountTabState extends ConsumerState<NightMountTab> {
  /// The meridian countdown holds no timer of its own (its provider says
  /// why), so the widget that shows it ticks it.
  Timer? _flipTick;

  @override
  void initState() {
    super.initState();
    _flipTick = Timer.periodic(kMeridianCountdownTick, (_) {
      if (mounted) ref.invalidate(meridianCountdownProvider);
    });
  }

  @override
  void dispose() {
    _flipTick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final facts = watchNightMountFacts(ref, context);
    final mount = facts.mount;

    // Jogging stays open while the guard refuses automatic moves: moving the
    // mount home by hand is one way to recover it.
    final padReason =
        facts.baseReason(l10n, allowWhileGuarded: true, handSlew: true);
    return NightPanelBody(
      children: [
        const _FlipProgressSection(),
        MountGuardBanner(deviceId: mount.deviceId),
        NightStaleReadingsNote(
          type: DeviceType.mount,
          deviceId: facts.connected ? mount.deviceId : null,
        ),
        const _PositionSection(),
        NightPanelSection(
          title: l10n.text('nightScopeMove'),
          trailing: l10n.text('nightScopeMoveHint'),
          children: [
            MountMovePad(
              isEnabled: padReason == null,
              disabledReason: padReason,
              deviceId: facts.connected ? mount.deviceId : null,
              capabilities: facts.capabilities,
              capabilitiesLoading: facts.capabilitiesLoading,
            ),
          ],
        ),
        const NightMountGoToSection(),
        const NightMountActionsSection(),
      ],
    );
  }
}

class _FlipProgressSection extends ConsumerWidget {
  const _FlipProgressSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(flipExecutionStateProvider);
    if (state == FlipExecutionState.idle) return const SizedBox.shrink();
    final l10n = context.l10n;
    final step = ref.watch(flipCurrentStepProvider);
    final error = ref.watch(flipLastErrorProvider);
    final status = switch (state) {
      FlipExecutionState.executing => 'nightActBusyFlip',
      FlipExecutionState.retrying => 'nightScopeFlipRetrying',
      FlipExecutionState.completed => 'statusSequenceCompleted',
      FlipExecutionState.failed => 'statusSequenceFailed',
      FlipExecutionState.aborted => 'nightPanelAfCancelled',
      FlipExecutionState.idle => throw StateError(
          'idle flip has no progress section',
        ),
    };
    return NightPanelSection(
      title: l10n.text('nightCtlUpFlip'),
      trailing:
          state == FlipExecutionState.executing ? null : l10n.text(status),
      children: [
        if (state == FlipExecutionState.executing)
          NightPanelNote(l10n.text(status)),
        NightPanelNote(
          l10n.text(
            'nightScopeFlipAttempt',
            params: {
              'attempt': '${ref.watch(flipCurrentAttemptProvider)}',
              'progress': '${ref.watch(flipProgressProvider)}',
            },
          ),
        ),
        if (step != null) NightPanelNote(step.displayName),
        if (error != null)
          Text(
            error,
            style: SkotiqTypography.captionSm.copyWith(
              color: context.skotiqColors.error,
            ),
          ),
      ],
    );
  }
}

/// Position: the readouts and the tracking-rate buttons.
class _PositionSection extends ConsumerStatefulWidget {
  const _PositionSection();

  @override
  ConsumerState<_PositionSection> createState() => _PositionSectionState();
}

class _PositionSectionState extends ConsumerState<_PositionSection> {
  /// The tracking command in flight; its button shows busy.
  String? _busy;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final facts = watchNightMountFacts(ref, context);
    final mount = facts.mount;
    final connected = facts.connected;
    final site = ref.watch(appObserverLocationProvider);
    final now = ref.watchWhileShown(context, nightNowProvider);
    final countdown = ref.watchWhileShown(context, meridianCountdownProvider);
    final slew = ref.watch(mountSlewProgressProvider);
    final slewing = mount.isSlewing || slew != null;

    final ra = connected ? mount.ra : null;
    final dec = connected ? mount.dec : null;
    final lst = site == null
        ? null
        : AstronomyCalculations.localSiderealTime(now, site.longitude);
    final hourAngle = lst == null || ra == null
        ? null
        : AstronomyCalculations.hourAngleHours(ra, lst);
    final toFlip = countdown.isArmed ? countdown.timeToFlip : null;
    final pierKey = switch (mount.sideOfPier) {
      PierSide.east => 'nightScopePierEast',
      PierSide.west => 'nightScopePierWest',
      PierSide.unknown => null,
    };

    final (status, statusTone) = !connected
        ? (l10n.text('nightScopeNotConnected'), null)
        : slewing
            ? (
                slew == null
                    ? l10n.text('nightScopeSlewing')
                    : l10n.text(
                        'nightScopeSlewingRemaining',
                        params: {
                          'distance': formatSlewDistance(slew.remainingDegrees),
                        },
                      ),
                MetricGridTone.warning,
              )
            : mount.isParked
                ? (l10n.text('nightScopeParked'), null)
                : mount.isTracking
                    ? (
                        switch (mount.trackingRate) {
                          null => l10n.text('nightScopeTrackingRateUnknown'),
                          final rate => l10n.text(
                              'nightScopeTrackingAt',
                              params: {'rate': l10n.text(_rateKey(rate))},
                            ),
                        },
                        MetricGridTone.good,
                      )
                    : (
                        l10n.text('nightScopeNotTracking'),
                        MetricGridTone.warning
                      );

    return NightPanelSection(
      title: l10n.text('nightScopePosition'),
      trailing: status,
      trailingTone: statusTone,
      children: [
        NightPanelValues(
          columns: 2,
          items: [
            MetricGridItem(
              label: l10n.text('nightScopeRaJNow'),
              value: ra == null ? null : CoordinateFormat.raDense(ra),
            ),
            MetricGridItem(
              label: l10n.text('nightScopeDecJNow'),
              value: dec == null ? null : CoordinateFormat.decDense(dec),
            ),
          ],
        ),
        NightPanelValues(
          items: [
            MetricGridItem(
              label: l10n.text('nightScopePier'),
              value: connected && pierKey != null ? l10n.text(pierKey) : null,
            ),
            MetricGridItem(
              label: l10n.text('nightScopeAltitude'),
              value: _degrees(connected ? mount.altitude : null),
            ),
            MetricGridItem(
              label: l10n.text('nightScopeAzimuth'),
              value: _degrees(connected ? mount.azimuth : null),
            ),
            MetricGridItem(
              label: l10n.text('nightScopeHourAngle'),
              value: hourAngle == null ? null : formatSignedHm(hourAngle),
            ),
            MetricGridItem(
              label: l10n.text('nightScopeLst'),
              value: lst == null ? null : CoordinateFormat.raCompact(lst),
            ),
            MetricGridItem(
              label: l10n.text('nightScopeFlipIn'),
              // Past the flip point the countdown is zero; "0m" read as a
              // flip about to happen at an hour angle of +4h45m.
              // On the post-flip side no flip is pending at all.
              value: countdown.onPostFlipSide && connected
                  ? l10n.text('nightScopeFlipNotNeeded')
                  : toFlip == null
                      ? null
                      : toFlip == Duration.zero
                          ? l10n.text('nightScopeFlipPastDue')
                          : formatCountdown(toFlip),
            ),
            MetricGridItem(
              label: l10n.text('nightScopeSlewingLabel'),
              value: connected
                  ? l10n.text(slewing ? 'nightScopeYes' : 'nightScopeNo')
                  : null,
              valueTone: slewing && connected
                  ? MetricGridTone.warning
                  : MetricGridTone.neutral,
            ),
          ],
        ),
        // Two columns: four across leaves "Sidereal" no room for its label.
        NightPanelButtonGrid(
          columns: 2,
          buttons: [
            for (final rate in const [
              TrackingRate.sidereal,
              TrackingRate.lunar,
              TrackingRate.solar,
            ])
              _rateButton(l10n, facts, rate),
            _stopTrackingButton(l10n, facts),
          ],
        ),
      ],
    );
  }

  NightPanelButtonSpec _rateButton(
    SkotiqLocalizations l10n,
    NightMountFacts facts,
    TrackingRate rate,
  ) {
    final mount = facts.mount;
    final caps = facts.capabilities;
    final selected = facts.connected &&
        mount.isTracking &&
        !mount.isParked &&
        mount.trackingRate == rate;
    // A mount that does not offer the rate can still be started at it when
    // that is the rate it reports: the button then only starts tracking.
    final offered = caps != null &&
        caps.canSetTrackingRate &&
        caps.supportedTrackingRates.contains(rate);
    String? reason = facts.baseReason(l10n);
    if (reason == null && caps != null) {
      if (!offered && mount.trackingRate != rate) {
        reason = l10n.text(
          'nightScopeWhyRateUnsupported',
          params: {'rate': l10n.text(_rateKey(rate))},
        );
      } else if (!mount.isTracking && !caps.canSetTracking) {
        reason = l10n.text('nightScopeWhyNoTrackingControl');
      }
    }
    final id = 'rate.${rate.name}';
    return NightPanelButtonSpec(
      key: ValueKey<String>('nightMount.$id'),
      label: l10n.text(_rateKey(rate)),
      selected: selected,
      busy: _busy == id,
      disabledReason: reason,
      onPressed: reason != null || _busy != null
          ? null
          : () => _run(id, () => _trackAt(rate, sendRate: offered)),
    );
  }

  NightPanelButtonSpec _stopTrackingButton(
    SkotiqLocalizations l10n,
    NightMountFacts facts,
  ) {
    String? reason = facts.baseReason(l10n);
    if (reason == null && !facts.mount.isTracking) {
      reason = l10n.text('nightScopeNotTracking');
    } else if (reason == null && facts.capabilities?.canSetTracking != true) {
      reason = l10n.text('nightScopeWhyNoTrackingControl');
    }
    const id = 'stop';
    return NightPanelButtonSpec(
      key: const ValueKey<String>('nightMount.trackingStop'),
      label: l10n.text('nightScopeTrackingStop'),
      busy: _busy == id,
      disabledReason: reason,
      onPressed: reason != null || _busy != null
          ? null
          : () => _run(
                id,
                () => ref.read(mountCommandServiceProvider).setTracking(false),
              ),
    );
  }

  /// Sends [rate] to a mount that offers it, then makes sure the mount
  /// tracks. The rate is sent even when the mount last reported the same one:
  /// what the app shows can be older than a change made at the handset.
  Future<CommandActionResult> _trackAt(
    TrackingRate rate, {
    required bool sendRate,
  }) async {
    final commands = ref.read(mountCommandServiceProvider);
    if (sendRate) {
      final result = await commands.setTrackingRate(rate);
      if (!result.isSuccess) return result;
    }
    if (ref.read(mountStateProvider).isTracking) return CommandActionResult.ok;
    return commands.setTracking(true);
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

String _rateKey(TrackingRate rate) => switch (rate) {
      TrackingRate.sidereal => 'nightScopeSidereal',
      TrackingRate.lunar => 'nightScopeLunar',
      TrackingRate.solar => 'nightScopeSolar',
      TrackingRate.king => 'nightScopeKing',
      TrackingRate.custom => 'nightScopeCustomRate',
    };

String? _degrees(double? value) =>
    value == null || !value.isFinite ? null : '${value.toStringAsFixed(1)}°';

/// `-0h59m`, `+1h05m`: a signed hour angle.
String formatSignedHm(double hours) {
  final minutes = (hours * 60).round();
  final sign = minutes < 0 ? '-' : '+';
  final magnitude = minutes.abs();
  return '$sign${magnitude ~/ 60}h${(magnitude % 60).toString().padLeft(2, '0')}m';
}

/// `2h06m`, `45m`, `0m` for a duration ahead.
String formatCountdown(Duration duration) {
  final minutes = duration.isNegative ? 0 : duration.inMinutes;
  if (minutes < 60) return '${minutes}m';
  return '${minutes ~/ 60}h${(minutes % 60).toString().padLeft(2, '0')}m';
}
