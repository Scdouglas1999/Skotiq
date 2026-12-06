// The sections of the phone's Tonight board before a run. Each one decides
// from its own providers whether it shows: the setup card while the rig is
// new, the equipment once a profile names some, the plan card once a plan
// is loaded and "What to image" until then.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_astro/format.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_remote_protocol/client.dart' show DiscoveredServer;
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../localization/skotiq_localizations.dart';
import '../../../router/app_routes.dart';
import '../../../router/planner_route.dart';
import '../../../services/connect_all_action.dart';
import '../../../services/night_actions/armed_start_provider.dart';
import '../../../services/night_actions/night_action_controller.dart';
import '../../../services/night_session/night_now.dart';
import '../../../services/site_detection.dart';
import '../../../services/site_detection_feedback.dart';
import '../../../widgets/site/site_editor.dart' show SettingsSiteTarget;
import '../../../router/settings_sections.dart';
import '../../sequencer/widgets/preflight_validation_dialog.dart';
import '../center/frame_stage.dart';
import '../center/frame_strip.dart';
import '../data/session/session_frames_provider.dart';
import '../center/manual_action_bar.dart';
import '../data/plan/night_header_provider.dart';
import '../data/plan/plan_progress_provider.dart';
import '../data/session/equipment_summary_provider.dart';
import '../data/session/session_stats_provider.dart';
import '../data/session/setup_steps_provider.dart';
import '../header/night_header_bar.dart' show armNightStartAtDark;
import '../night_control_contracts.dart';
import '../night_format.dart';
import '../panel/overview/checklist_action.dart';
import '../panel/overview/overview_sections.dart';
import '../setup/night_setup_strip.dart';
import 'phone_tonight_data.dart';
import '../../connection/link_status.dart';
import '../../connection/rig_connect_entry.dart';
import 'phone_widgets.dart';

/// A phone linked to no imaging computer: what linking brings, and the
/// app's one way to link.
class PhoneLinkCard extends ConsumerStatefulWidget {
  const PhoneLinkCard({super.key});

  @override
  ConsumerState<PhoneLinkCard> createState() => _PhoneLinkCardState();
}

/// Looks on the network as the card appears, so a computer on the same
/// network is one tap away; the button keeps every other way to link
/// (address, QR code, relay).
class _PhoneLinkCardState extends ConsumerState<PhoneLinkCard> {
  StreamSubscription<List<DiscoveredServer>>? _browse;
  List<DiscoveredServer> _found = const <DiscoveredServer>[];
  bool _looking = false;

  @override
  void initState() {
    super.initState();
    _look();
  }

  @override
  void dispose() {
    unawaited(_browse?.cancel());
    super.dispose();
  }

  void _look() {
    unawaited(_browse?.cancel());
    setState(() {
      _looking = true;
      _found = const <DiscoveredServer>[];
    });
    void done() {
      if (mounted) setState(() => _looking = false);
    }

    _browse = ref.read(rigBrowserProvider)().listen(
      (list) {
        if (mounted) setState(() => _found = list);
      },
      onDone: done,
      onError: (Object _) => done(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = SkotiqLocalizations.of(context);
    final colors = context.skotiqColors;
    final caption =
        SkotiqTypography.bodySm.copyWith(color: colors.textSecondary);
    return PhoneCard(
      key: const ValueKey<String>('phoneLinkCard'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(LucideIcons.link, size: 20, color: colors.accent),
              const SizedBox(width: SkotiqTokens.spaceSm),
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    l10n.text('phoneLinkTitle'),
                    style: SkotiqTypography.pageTitle
                        .copyWith(color: colors.textPrimary),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: SkotiqTokens.spaceSm),
          Text(
            l10n.text('phoneLinkWhy'),
            style: SkotiqTypography.body.copyWith(color: colors.textSecondary),
          ),
          const SizedBox(height: SkotiqTokens.spaceMd),
          for (final server in _found)
            Padding(
              padding: const EdgeInsets.only(bottom: SkotiqTokens.spaceSm),
              child: _FoundRig(
                server: server,
                onLink: () => ref.read(linkFoundRigProvider)(context, server),
              ),
            ),
          if (_looking)
            Padding(
              padding: const EdgeInsets.only(bottom: SkotiqTokens.spaceMd),
              child: Row(
                key: const ValueKey<String>('phoneLinkLooking'),
                children: <Widget>[
                  const SizedBox.square(
                    dimension: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: SkotiqTokens.spaceSm),
                  Expanded(
                    child: Text(l10n.text('phoneLinkLooking'), style: caption),
                  ),
                ],
              ),
            )
          else if (_found.isEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: SkotiqTokens.spaceSm),
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: SkotiqTokens.spaceSm,
                children: <Widget>[
                  Text(l10n.text('phoneLinkNoneFound'), style: caption),
                  SkotiqButton(
                    key: const ValueKey<String>('phoneLinkLookAgain'),
                    label: l10n.text('phoneLinkLookAgain'),
                    icon: LucideIcons.refreshCw,
                    variant: ButtonVariant.ghost,
                    onPressed: _look,
                  ),
                ],
              ),
            ),
          SkotiqButton(
            key: const ValueKey<String>('phoneLink'),
            label: l10n.text(
              _found.isEmpty ? 'phoneLinkAction' : 'phoneLinkOtherWays',
            ),
            icon: LucideIcons.link,
            // A computer found here is the next step; the connect screen
            // stays for an address, a QR code or the relay.
            variant: _found.isEmpty
                ? ButtonVariant.primary
                : ButtonVariant.secondary,
            size: ButtonSize.large,
            onPressed: () => openRigConnect(context, ref),
          ),
        ],
      ),
    );
  }
}

/// One computer found on the network, with Link.
class _FoundRig extends StatelessWidget {
  const _FoundRig({required this.server, required this.onLink});

  final DiscoveredServer server;
  final VoidCallback onLink;

  @override
  Widget build(BuildContext context) {
    final l10n = SkotiqLocalizations.of(context);
    final colors = context.skotiqColors;
    final about = <String>[
      server.host,
      if (server.platform case final platform? when platform.isNotEmpty)
        platform,
    ].join(' · ');
    return Container(
      padding: const EdgeInsets.fromLTRB(
        SkotiqTokens.spaceMd,
        SkotiqTokens.spaceSm,
        SkotiqTokens.spaceSm,
        SkotiqTokens.spaceSm,
      ),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(SkotiqTokens.radiusMd),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        children: <Widget>[
          Icon(LucideIcons.monitor, size: 20, color: colors.textSecondary),
          const SizedBox(width: SkotiqTokens.spaceSm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  server.displayName,
                  style: SkotiqTypography.body.copyWith(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  about,
                  style: SkotiqTypography.bodySm
                      .copyWith(color: colors.textSecondary),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          SkotiqButton(
            key: ValueKey<String>('phoneLinkFound.${server.host}'),
            label: l10n.text('phoneLinkFoundAction'),
            variant: ButtonVariant.primary,
            onPressed: onLink,
          ),
        ],
      ),
    );
  }
}

/// The imaging computer this phone drives: its name, what it is and the
/// space left where frames go. Shown while the rig is being set up.
class PhoneHostCard extends ConsumerWidget {
  const PhoneHostCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = SkotiqLocalizations.of(context);
    final colors = context.skotiqColors;
    final host = ref.watch(phoneHostIdentityProvider);
    final free = ref.watch(nightCaptureFreeBytesProvider);
    final name = phoneHostName(
      l10n,
      host,
      remoteClient: ref.watch(isRemoteClientProvider),
      status: ref.watch(linkStatusProvider),
    );
    // Linked to nothing: the header says so, and there is no computer to
    // describe.
    if (name == null) return const SizedBox.shrink();
    final about = <String>[
      l10n.text('phoneHostRole'),
      if (host?.platform case final platform? when platform.isNotEmpty)
        platform,
      if (host?.version case final version? when version.isNotEmpty)
        'Skotiq $version',
    ].join(' · ');
    return PhoneCard(
      child: Row(
        children: <Widget>[
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: colors.surfaceAlt,
              borderRadius: BorderRadius.circular(SkotiqTokens.radiusLg),
            ),
            child: Icon(
              LucideIcons.monitor,
              size: 20,
              color: colors.textSecondary,
            ),
          ),
          const SizedBox(width: SkotiqTokens.spaceMd),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  name,
                  style: SkotiqTypography.bodyStrong.copyWith(
                    color: colors.textPrimary,
                  ),
                ),
                Text(
                  about,
                  style: SkotiqTypography.bodySm.copyWith(
                    color: colors.textMuted,
                  ),
                ),
              ],
            ),
          ),
          if (free != null) ...<Widget>[
            const SizedBox(width: SkotiqTokens.spaceSm),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  ByteFormat.size(free),
                  style: SkotiqTypography.monoSm.copyWith(
                    color: colors.textPrimary,
                  ),
                ),
                Text(
                  l10n.text('phoneHostFree'),
                  style: SkotiqTypography.caption.copyWith(
                    color: colors.textMuted,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// The host as the header pill and the host card name it.
/// The name the board gives the computer running the rig: the linked host's
/// own name, "Demo rig" for the phone's simulated one, "This computer" when
/// the rig runs in this app, and null for a client linked to nothing.
String? phoneHostName(
  SkotiqLocalizations l10n,
  PhoneHostIdentity? host, {
  required bool remoteClient,
  required RemoteConnectionStatus status,
}) {
  if (host != null) return host.name;
  if (!remoteClient) return l10n.text('phoneHostThisComputer');
  if (status == RemoteConnectionStatus.demoRig) {
    return l10n.text('linkStatusDemoRig');
  }
  return null;
}

/// "Set up your rig": the six first-night steps, the next one's button
/// filled. Each button is the checklist row's own action.
class PhoneSetupCard extends ConsumerWidget {
  const PhoneSetupCard({super.key, required this.setup});

  final PhoneSetupVm setup;

  static String titleKey(PhoneSetupStepId id) => switch (id) {
        PhoneSetupStepId.site => 'phoneSetupSite',
        PhoneSetupStepId.folder => 'phoneSetupFolder',
        PhoneSetupStepId.equipment => 'phoneSetupEquipment',
        PhoneSetupStepId.solver => 'phoneSetupSolver',
        PhoneSetupStepId.weather => 'phoneSetupWeather',
        PhoneSetupStepId.alerts => 'phoneSetupAlerts',
      };

  static String whyKey(PhoneSetupStepId id) => '${titleKey(id)}Why';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = SkotiqLocalizations.of(context);
    final colors = context.skotiqColors;
    final total = setup.steps.length;
    final next = setup.next;
    return PhoneCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    l10n.text('phoneSetupTitle'),
                    style: SkotiqTypography.pageTitle.copyWith(
                      color: colors.textPrimary,
                    ),
                  ),
                ),
              ),
              Text(
                l10n.text('phoneSetupProgress', params: {
                  'done': '${setup.done}',
                  'total': '$total',
                }),
                style: SkotiqTypography.bodySm.copyWith(
                  color: colors.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: SkotiqTokens.spaceSm),
          ClipRRect(
            borderRadius: BorderRadius.circular(SkotiqTokens.radiusFull),
            child: LinearProgressIndicator(
              value: total == 0 ? 0 : setup.done / total,
              minHeight: 4,
              backgroundColor: colors.surfaceAlt,
              color: colors.success,
            ),
          ),
          const SizedBox(height: SkotiqTokens.spaceSm),
          for (var i = 0; i < setup.steps.length; i++) ...<Widget>[
            if (i > 0) Divider(height: 1, color: colors.border),
            _step(context, ref, l10n, colors, i + 1, setup.steps[i],
                next == setup.steps[i].id),
          ],
        ],
      ),
    );
  }

  Widget _step(
    BuildContext context,
    WidgetRef ref,
    SkotiqLocalizations l10n,
    SkotiqColors colors,
    int number,
    PhoneSetupStep step,
    bool isNext,
  ) {
    final title = l10n.text(titleKey(step.id));
    final why = l10n.text(whyKey(step.id));
    final item = step.item;
    final action = item?.actionLabel?.resolve(l10n);
    return Padding(
      key: ValueKey<String>('phoneSetup.${step.id.name}'),
      padding: const EdgeInsets.symmetric(vertical: SkotiqTokens.spaceSm),
      child: Row(
        children: <Widget>[
          Container(
            width: 26,
            height: 26,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: step.done
                  ? colors.success
                  : isNext
                      ? colors.primary
                      : null,
              border: step.done || isNext
                  ? null
                  : Border.all(color: colors.borderHighlight),
            ),
            child: step.done
                ? Icon(LucideIcons.check, size: 14, color: colors.onStart)
                : Text(
                    '$number',
                    style: SkotiqTypography.labelStrongSm.copyWith(
                      color: isNext ? colors.onPrimary : colors.textSecondary,
                    ),
                  ),
          ),
          const SizedBox(width: SkotiqTokens.spaceMd),
          Expanded(
            child: Semantics(
              label: <String>[
                title,
                step.done ? l10n.text('phoneSetupDone') : why,
              ].join(', '),
              excludeSemantics: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    title,
                    style: SkotiqTypography.body.copyWith(
                      color:
                          step.done ? colors.textSecondary : colors.textPrimary,
                    ),
                  ),
                  Text(
                    step.done ? l10n.text('phoneSetupDone') : why,
                    style: SkotiqTypography.bodySm.copyWith(
                      color: step.done ? colors.success : colors.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (!step.done && item != null && action != null) ...<Widget>[
            const SizedBox(width: SkotiqTokens.spaceSm),
            SkotiqButton(
              label: action,
              semanticsHint: title,
              variant: isNext ? ButtonVariant.primary : ButtonVariant.secondary,
              size: ButtonSize.medium,
              onPressed: () =>
                  unawaited(runNightChecklistAction(context, ref, item)),
            ),
          ],
        ],
      ),
    );
  }
}

/// The profile's devices as tiles with what each reports now. A tile opens
/// the panel at the device's tab.
class PhoneEquipmentSection extends ConsumerWidget {
  const PhoneEquipmentSection({super.key, required this.onOpenTab});

  final ValueChanged<NightPanelTab> onOpenTab;

  static DeviceType _type(EquipmentKind kind) => switch (kind) {
        EquipmentKind.camera => DeviceType.camera,
        EquipmentKind.filterWheel => DeviceType.filterWheel,
        EquipmentKind.focuser => DeviceType.focuser,
        EquipmentKind.mount => DeviceType.mount,
        EquipmentKind.guider => DeviceType.guider,
        EquipmentKind.rotator => DeviceType.rotator,
      };

  static NightPanelTab tabOf(EquipmentKind kind) => switch (kind) {
        EquipmentKind.camera ||
        EquipmentKind.filterWheel =>
          NightPanelTab.camera,
        EquipmentKind.focuser => NightPanelTab.focus,
        EquipmentKind.mount => NightPanelTab.mount,
        EquipmentKind.guider => NightPanelTab.guide,
        EquipmentKind.rotator => NightPanelTab.overview,
      };

  /// The devices the section shows: every one connected, and every one the
  /// profile assigns.
  static List<EquipmentRowVm> rowsOf(WidgetRef ref) {
    final assigned = ref.watch(rigDevicesProvider).assigned.toSet();
    return <EquipmentRowVm>[
      for (final row in ref.watch(nightEquipmentProvider))
        if (row.status != EquipmentStatus.absent ||
            assigned.contains(_type(row.kind)))
          row,
    ];
  }

  /// Whether the section is one "Nothing connected yet" row with Connect.
  static bool collapses(WidgetRef ref) {
    final rows = rowsOf(ref);
    return rows.isNotEmpty &&
        ref.watch(activeEquipmentProfileProvider) != null &&
        rows.every((r) => r.status == EquipmentStatus.absent);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = SkotiqLocalizations.of(context);
    final colors = context.skotiqColors;
    final rows = rowsOf(ref);
    if (rows.isEmpty) return const SizedBox.shrink();
    final profile = ref.watch(activeEquipmentProfileProvider);
    final trailing = PhoneLink(
      label: profile?.name ?? l10n.text('phoneEquipmentManage'),
      semanticLabel: l10n.text('phoneEquipmentManage'),
      onPressed: () => context.go(AppRoute.equipment.path),
    );
    // Nothing up yet: one line and its Connect, not a tile per device
    // saying the same thing.
    if (profile != null && collapses(ref)) {
      final kinds = rows
          .map((r) => l10n.text(NightEquipmentSection.kindKey(r.kind)))
          .join(', ');
      return PhoneSection(
        title: l10n.text('phoneEquipmentTitle'),
        trailing: trailing,
        child: PhoneCard(
          key: const ValueKey<String>('phoneEquipment.down'),
          child: Row(
            children: <Widget>[
              PhoneDot(color: colors.textMuted),
              const SizedBox(width: SkotiqTokens.spaceMd),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      l10n.text('phoneEquipmentNoneUp'),
                      style: SkotiqTypography.body.copyWith(
                        color: colors.textPrimary,
                      ),
                    ),
                    Text(
                      kinds,
                      style: SkotiqTypography.bodySm.copyWith(
                        color: colors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: SkotiqTokens.spaceSm),
              SkotiqButton(
                key: const ValueKey<String>('phoneEquipment.connect'),
                label: l10n.text('nightSessionActionConnect'),
                variant: ButtonVariant.primary,
                onPressed: () => unawaited(
                  runConnectAllForProfile(context, ref, profile),
                ),
              ),
            ],
          ),
        ),
      );
    }
    return PhoneSection(
      title: l10n.text('phoneEquipmentTitle'),
      trailing: trailing,
      child: PhoneGrid(
        columns: 2,
        children: <Widget>[
          for (final row in rows) _tile(context, l10n, colors, row),
        ],
      ),
    );
  }

  Widget _tile(
    BuildContext context,
    SkotiqLocalizations l10n,
    SkotiqColors colors,
    EquipmentRowVm row,
  ) {
    final kind = l10n.text(NightEquipmentSection.kindKey(row.kind));
    final details = row.details.map((d) => d.resolve(l10n)).toList();
    final absent = row.status == EquipmentStatus.absent;
    final value = absent
        ? l10n.text('phoneEquipmentNotConnected')
        : details.isNotEmpty
            ? details.first
            : (row.deviceName ?? kReadoutUnknown);
    final sub = absent
        ? row.deviceName
        : details.length > 1
            ? details.skip(1).join(' · ')
            : row.deviceName;
    return PhoneCard(
      key: ValueKey<String>('phoneEquipment.${row.kind.name}'),
      padding: const EdgeInsets.all(SkotiqTokens.spaceMd),
      onTap: () => onOpenTab(tabOf(row.kind)),
      semanticLabel: <String>[
        kind,
        l10n.text(NightEquipmentSection.statusKey(row.status)),
        value,
        if (sub != null) sub,
      ].join(', '),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              PhoneDot(
                color: NightEquipmentSection.dotColor(row.status, colors),
                size: 6,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  kind,
                  style: SkotiqTypography.bodySm.copyWith(
                    color: colors.textSecondary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: SkotiqTokens.spaceXs),
          Text(
            value,
            style: (absent ? SkotiqTypography.body : SkotiqTypography.readoutSm)
                .copyWith(
              color: absent ? colors.textMuted : colors.textPrimary,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          if (sub != null && sub.isNotEmpty)
            Text(
              sub,
              style: SkotiqTypography.caption.copyWith(
                color: colors.textMuted,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
        ],
      ),
    );
  }
}

/// "What to image" with no plan loaded: tonight's best targets from the
/// host's ranking, the planner's pick and a saved sequence.
class PhoneWhatToImage extends ConsumerWidget {
  const PhoneWhatToImage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = SkotiqLocalizations.of(context);
    final colors = context.skotiqColors;
    final hasSite = ref.watch(appObserverLocationProvider) != null &&
        ref.watch(tonightDarkWindowProvider) != null;
    void best() =>
        context.go(AppRoutes.planner(tab: PlannerTab.recommendation));
    void saved() => context.go(AppRoute.sequencer.path);
    void all() => context.go(AppRoutes.planner(tab: PlannerTab.targets));

    // Picks are ranked on the imaging computer. Linked to nothing, the phone
    // says so; its own location still shows tonight's darkness, moon and
    // dawn in the strip above.
    if (ref.watch(phoneNoHostProvider)) {
      return PhoneSection(
        title: l10n.text('phoneImageTitle'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              l10n.text('phoneImageNeedsLink'),
              style:
                  SkotiqTypography.body.copyWith(color: colors.textSecondary),
            ),
            if (!hasSite) ...<Widget>[
              const SizedBox(height: SkotiqTokens.spaceMd),
              SkotiqButton(
                key: const ValueKey<String>('phoneImageLocate'),
                label: l10n.text('phoneImageLocate'),
                icon: LucideIcons.mapPin,
                variant: ButtonVariant.secondary,
                size: ButtonSize.large,
                onPressed: () => unawaited(
                  detectSiteAndTell(
                    context,
                    ref,
                    detect: () => detectSite(
                      context,
                      ref,
                      target: SettingsSiteTarget(ref),
                    ),
                    accept: (estimate) => acceptEstimatedSite(
                      context,
                      ref,
                      estimate,
                      target: SettingsSiteTarget(ref),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: SkotiqTokens.spaceXs),
              Text(
                l10n.text('phoneImageLocateWhy'),
                style:
                    SkotiqTypography.bodySm.copyWith(color: colors.textMuted),
              ),
              PhoneLink(
                label: l10n.text('phoneImageSearchPlace'),
                onPressed: () =>
                    openSettings(context, SettingsSectionId.location),
              ),
            ],
          ],
        ),
      );
    }

    if (!hasSite) {
      return PhoneSection(
        title: l10n.text('phoneImageTitle'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            SkotiqButton(
              label: l10n.text('phoneImageBest'),
              icon: LucideIcons.moon,
              variant: ButtonVariant.secondary,
              size: ButtonSize.large,
              onPressed: best,
            ),
            const SizedBox(height: SkotiqTokens.spaceSm),
            SkotiqButton(
              label: l10n.text('phoneImageSaved'),
              variant: ButtonVariant.secondary,
              size: ButtonSize.large,
              onPressed: saved,
            ),
            const SizedBox(height: SkotiqTokens.spaceSm),
            Text(
              l10n.text('phoneImageNeedsSite'),
              style: SkotiqTypography.bodySm.copyWith(color: colors.textMuted),
            ),
          ],
        ),
      );
    }

    final picks = ref.watch(tonightSuggestionsProvider);
    final targets = picks.valueOrNull?.take(kPhoneBestTargets).toList() ??
        const <TargetSuggestion>[];
    return PhoneCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Semantics(
            header: true,
            child: Text(
              l10n.text('phoneImageTitle'),
              style: SkotiqTypography.pageTitle
                  .copyWith(color: colors.textPrimary),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            picks.isLoading
                ? l10n.text('phoneImageRanking')
                : picks.hasError
                    ? l10n.text('phoneImageRankFailed')
                    : targets.isEmpty
                        ? l10n.text('phoneImageNoneTonight')
                        : l10n.text('phoneImageBestTonight'),
            style: SkotiqTypography.bodySm.copyWith(
              color: colors.textSecondary,
            ),
          ),
          for (var i = 0; i < targets.length; i++) ...<Widget>[
            if (i == 0)
              const SizedBox(height: SkotiqTokens.spaceSm)
            else
              Divider(height: 1, color: colors.border),
            _PickRow(target: targets[i], onTap: best),
          ],
          const SizedBox(height: SkotiqTokens.spaceMd),
          SkotiqButton(
            label: l10n.text('phonePlanBest'),
            icon: LucideIcons.moon,
            size: ButtonSize.large,
            onPressed: best,
          ),
          const SizedBox(height: SkotiqTokens.spaceXs),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: SkotiqTokens.spaceLg,
            children: <Widget>[
              PhoneLink(label: l10n.text('phoneImageSaved'), onPressed: saved),
              PhoneLink(label: l10n.text('phoneImageAll'), onPressed: all),
            ],
          ),
        ],
      ),
    );
  }
}

class _PickRow extends ConsumerWidget {
  const _PickRow({required this.target, required this.onTap});

  final TargetSuggestion target;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = SkotiqLocalizations.of(context);
    final colors = context.skotiqColors;
    final clock = ref.watch(clockProvider);
    final curve = ref.watch(
      phoneAltitudeCurveProvider(
        (raHours: target.raHours, decDegrees: target.decDegrees),
      ),
    );
    final catalog = target.catalogId;
    final name =
        catalog == null || catalog.isEmpty || catalog == target.targetName
            ? target.targetName
            : '$catalog · ${target.targetName}';
    final v = target.visibility;
    final peak = v.peakAltitude ?? v.transitAltitude;
    final peakAt = v.peakAltitudeTime ?? v.transitTime;
    final detail = <String>[
      if (v.isCircumpolar) l10n.text('phoneImageUpAllNight'),
      if (peak != null && peakAt != null)
        l10n.text('phoneImagePeak', params: {
          'alt': '${peak.round()}°',
          'time': ClockFormat.hm(clock.wallClockOf(peakAt)),
        }),
      if (target.objectType case final type? when type.isNotEmpty)
        type.toLowerCase(),
    ].join(' · ');
    return Semantics(
      button: true,
      label: '$name, $detail',
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: SkotiqTokens.spaceSm),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      name,
                      style: SkotiqTypography.bodyStrong.copyWith(
                        color: colors.textPrimary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (detail.isNotEmpty)
                      Text(
                        detail,
                        style: SkotiqTypography.bodySm.copyWith(
                          color: colors.textMuted,
                        ),
                      ),
                  ],
                ),
              ),
              if (curve != null) ...<Widget>[
                const SizedBox(width: SkotiqTokens.spaceSm),
                PhoneAltitudeCurve(altitudes: curve),
              ],
              const SizedBox(width: SkotiqTokens.spaceXs),
              Icon(LucideIcons.chevronRight, size: 16, color: colors.textMuted),
            ],
          ),
        ),
      ),
    );
  }
}

/// The loaded plan: its targets in run order, and the run's start buttons.
class PhonePlanCard extends ConsumerWidget {
  const PhonePlanCard({super.key, required this.onPlanDetails});

  final VoidCallback onPlanDetails;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = SkotiqLocalizations.of(context);
    final colors = context.skotiqColors;
    final header = ref.watch(nightHeaderProvider);
    final plan = ref.watch(nightPlanProgressProvider);
    final targets = ref.watch(phonePlanTargetsProvider);
    final summary = <String>[
      if (targets.isNotEmpty)
        targets.length == 1
            ? l10n.text('nightCtlCountTarget1')
            : l10n.text(
                'nightCtlCountTargets',
                params: {'count': '${targets.length}'},
              ),
      if (plan?.planned case final planned?)
        l10n.text(
          'phonePlanAbout',
          params: {'duration': nightSpan(l10n, planned)},
        ),
      if (plan?.eta case final eta?)
        l10n.text(
          'nightCtlPlanEnds',
          params: {'time': nightHmMaybeEstimated(eta, estimated: true)},
        )
      else if (plan?.openEnded == true)
        l10n.text('nightCtlPlanUntilStopped'),
    ].join(' · ');

    return PhoneCard(
      key: const ValueKey<String>('phonePlanCard'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            l10n.text('nightCtlPlanTitle'),
            style: SkotiqTypography.caption.copyWith(color: colors.textMuted),
          ),
          Semantics(
            header: true,
            child: Text(
              header.planName ?? l10n.text('nightCtlNoPlan'),
              style: SkotiqTypography.pageTitle
                  .copyWith(color: colors.textPrimary),
            ),
          ),
          if (summary.isNotEmpty)
            Text(
              summary,
              style: SkotiqTypography.bodySm.copyWith(
                color: colors.textSecondary,
              ),
            ),
          if (targets.isNotEmpty) ...<Widget>[
            const SizedBox(height: SkotiqTokens.spaceSm),
            for (final target in targets) ...<Widget>[
              Divider(height: 1, color: colors.border),
              _PlanTargetRow(target: target),
            ],
          ] else if (plan != null && plan.rows.isEmpty) ...<Widget>[
            const SizedBox(height: SkotiqTokens.spaceSm),
            Text(
              l10n.text('nightCtlPlanNoFrames'),
              style: SkotiqTypography.bodySm.copyWith(color: colors.textMuted),
            ),
          ],
          const SizedBox(height: SkotiqTokens.spaceMd),
          _StartControls(header: header),
          const SizedBox(height: SkotiqTokens.spaceXs),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: SkotiqTokens.spaceLg,
            children: <Widget>[
              PhoneLink(
                label: l10n.text('nightCtlEditPlan'),
                onPressed: () => context.go(AppRoute.sequencer.path),
              ),
              PhoneLink(
                key: const ValueKey<String>('phonePlanDetails'),
                label: l10n.text('phonePlanDetails'),
                onPressed: onPlanDetails,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PlanTargetRow extends ConsumerWidget {
  const _PlanTargetRow({required this.target});

  final PhonePlanTarget target;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = SkotiqLocalizations.of(context);
    final colors = context.skotiqColors;
    final curve = ref.watch(
      phoneAltitudeCurveProvider(
        (raHours: target.raHours, decDegrees: target.decDegrees),
      ),
    );
    final start = target.start;
    final frames = target.frames;
    final what = <String>[
      if (target.filters.isNotEmpty) target.filters.join(' '),
      if (frames != null && frames > 0)
        l10n.text('phonePlanFrames', params: {'count': '$frames'}),
    ].join(' · ');
    return Semantics(
      label: <String>[
        if (start != null) ClockFormat.hm(start),
        target.name,
        if (what.isNotEmpty) what,
      ].join(', '),
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: SkotiqTokens.spaceSm),
        child: Row(
          children: <Widget>[
            SizedBox(
              width: 48,
              child: Text(
                start == null ? kReadoutUnknown : ClockFormat.hm(start),
                style: SkotiqTypography.monoSm.copyWith(
                  color: colors.textPrimary,
                ),
              ),
            ),
            const SizedBox(width: SkotiqTokens.spaceSm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    target.name,
                    style: SkotiqTypography.body.copyWith(
                      color: colors.textPrimary,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (what.isNotEmpty)
                    Text(
                      what,
                      style: SkotiqTypography.bodySm.copyWith(
                        color: colors.textMuted,
                      ),
                    ),
                ],
              ),
            ),
            if (curve != null) ...<Widget>[
              const SizedBox(width: SkotiqTokens.spaceSm),
              PhoneAltitudeCurve(altitudes: curve, width: 56),
            ],
          ],
        ),
      ),
    );
  }
}

/// Start at dark (or its armed time and Cancel) and Start now. A button that
/// cannot be pressed says why under the row: a phone has no tooltip.
/// "Starts at dark · 21:40 · in 1h 12m": the armed time, what it waits for
/// when that is dark, and how long until it while that is still ahead.
String _armedTitle(
  SkotiqLocalizations l10n,
  DateTime armedAt, {
  required bool atDark,
  required Duration? wait,
}) {
  final time = ClockFormat.hm(armedAt);
  final title = atDark
      ? l10n.text('phoneArmedAt', params: {'time': time})
      : l10n.text('nightActArmedStartsAt', params: {'time': time});
  if (wait == null || wait < const Duration(minutes: 1)) return title;
  return l10n.text(
    'phoneArmedIn',
    params: {
      'title': title,
      'wait': DurationFormat.of(wait, style: DurationStyle.coarse),
    },
  );
}

class _StartControls extends ConsumerWidget {
  const _StartControls({required this.header});

  final NightHeaderVm header;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = SkotiqLocalizations.of(context);
    final colors = context.skotiqColors;
    final atDark = header.startAtDark;
    final now = header.startNow;
    final armedAt = header.armedStartAt;
    final armed = header.phase == NightRunPhase.armed && armedAt != null;
    final darkAt = ref.watch(nightAstroDarkProvider);
    final darkOnClock =
        darkAt == null ? null : ref.watch(clockProvider).wallClockOf(darkAt);
    // The armed time is tonight's astronomical dark when it falls within a
    // minute of it; otherwise it is only a time.
    final armedAtDark = armed &&
        darkOnClock != null &&
        armedAt.difference(darkOnClock).abs() <= const Duration(minutes: 1);
    final wait = armed ? armedAt.difference(nightNowOnClock(ref)) : null;

    // Each refusal names its button while the other one can start, so a
    // reason under a filled Start at dark is not read as about it.
    final oneEnabled = atDark?.enabled == true || now?.enabled == true;
    final reasons = <String>{
      for (final (control, name) in <(RunControl?, String)>[
        (atDark, l10n.text('nightActStartAtDark')),
        (now, l10n.text('nightCtlStartNow')),
      ])
        if (control != null && !control.enabled)
          if (control.disabledReason case final reason?)
            oneEnabled
                ? l10n.text(
                    'phoneStartRefused',
                    params: {'button': name, 'reason': reason.resolve(l10n)},
                  )
                : reason.resolve(l10n),
    };

    final Widget? first;
    if (armed) {
      first = null;
    } else if (atDark != null && (atDark.enabled || now?.enabled != true)) {
      first = SkotiqButton(
        key: const ValueKey<String>('phoneStartAtDark'),
        label: darkOnClock == null
            ? l10n.text('nightActStartAtDark')
            : l10n.text(
                'phoneStartAtDarkAt',
                params: {'time': ClockFormat.hm(darkOnClock)},
              ),
        variant: ButtonVariant.start,
        size: ButtonSize.large,
        onPressed: atDark.enabled
            ? () => unawaited(armNightStartAtDark(context, ref))
            : null,
      );
    } else {
      first = null;
    }
    final second = now == null
        ? null
        : SkotiqButton(
            key: const ValueKey<String>('phoneStartNow'),
            label: l10n.text('nightCtlStartNow'),
            variant: first == null && !armed
                ? ButtonVariant.start
                : ButtonVariant.secondary,
            size: ButtonSize.large,
            onPressed: now.enabled
                ? () => unawaited(startWithPreflight(context, ref))
                : null,
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (armed) ...<Widget>[
          Container(
            padding: const EdgeInsets.all(SkotiqTokens.spaceMd),
            decoration: BoxDecoration(
              color: colors.success.withValues(alpha: 0.12),
              border: Border.all(color: colors.success),
              borderRadius: BorderRadius.circular(SkotiqTokens.radiusLg),
            ),
            child: Row(
              children: <Widget>[
                Icon(LucideIcons.moon, size: 18, color: colors.success),
                const SizedBox(width: SkotiqTokens.spaceSm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        _armedTitle(l10n, armedAt,
                            atDark: armedAtDark, wait: wait),
                        style: SkotiqTypography.bodyStrong.copyWith(
                          color: colors.textPrimary,
                        ),
                      ),
                      if (armedAtDark)
                        Text(
                          l10n.text('phoneArmedWhy'),
                          style: SkotiqTypography.bodySm.copyWith(
                            color: colors.textSecondary,
                          ),
                        ),
                      Text(
                        l10n.text(ref.watch(armedStartNoteKeyProvider)),
                        style: SkotiqTypography.bodySm.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: SkotiqTokens.spaceSm),
                SkotiqButton(
                  key: const ValueKey<String>('phoneCancelArmed'),
                  label: l10n.text('nightActCancel'),
                  variant: ButtonVariant.secondary,
                  onPressed: () =>
                      ref.read(nightActionApiProvider).cancelArmedStart(),
                ),
              ],
            ),
          ),
          if (second != null) const SizedBox(height: SkotiqTokens.spaceSm),
        ],
        if (first != null && second != null)
          Row(
            children: <Widget>[
              Expanded(flex: 3, child: first),
              const SizedBox(width: SkotiqTokens.spaceSm),
              Expanded(flex: 2, child: second),
            ],
          )
        else if (first != null)
          first
        else if (second != null)
          second,
        for (final reason in reasons)
          Padding(
            padding: const EdgeInsets.only(top: SkotiqTokens.spaceXs),
            child: Text(
              reason,
              style: SkotiqTypography.bodySm.copyWith(color: colors.warning),
            ),
          ),
      ],
    );
  }
}

/// "Before you start": what would stop the run, each with its fix, then one
/// row that folds open every other check.
class PhoneBeforeYouStart extends StatefulWidget {
  const PhoneBeforeYouStart({
    super.key,
    required this.items,
    this.devicesOfferConnect = false,
  });

  final List<ChecklistItemVm> items;

  /// The equipment section already offers Connect for every device, so a
  /// device's blocking row waits in the fold instead of repeating it.
  final bool devicesOfferConnect;

  @override
  State<PhoneBeforeYouStart> createState() => _PhoneBeforeYouStartState();
}

class _PhoneBeforeYouStartState extends State<PhoneBeforeYouStart> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final l10n = SkotiqLocalizations.of(context);
    final colors = context.skotiqColors;
    final items = widget.items;
    if (items.isEmpty) return const SizedBox.shrink();
    final blocked =
        items.where((i) => i.state == ChecklistItemState.blocked).toList();
    final promoted = <ChecklistItemVm>[
      for (final item in blocked)
        if (!(widget.devicesOfferConnect && phoneDeviceRows.contains(item.id)))
          item,
    ];
    final looks = <ChecklistItemVm>[
      for (final item in items)
        if (item.state == ChecklistItemState.attention ||
            (item.state == ChecklistItemState.blocked &&
                !promoted.contains(item)))
          item,
    ];
    final String note;
    final Color noteColor;
    if (blocked.isNotEmpty) {
      note =
          l10n.text('phoneBlockCount', params: {'count': '${blocked.length}'});
      noteColor = colors.error;
    } else if (looks.isNotEmpty) {
      note =
          l10n.text('nightPanelToLookAt', params: {'count': '${looks.length}'});
      noteColor = colors.warning;
    } else {
      note = l10n.text('nightPanelAllReady');
      noteColor = colors.success;
    }
    final title = looks.isEmpty
        ? l10n.text('phoneChecksAll', params: {'count': '${items.length}'})
        : l10n.text('phoneChecksMore', params: {'count': '${looks.length}'});
    final names = (looks.isEmpty ? items : looks)
        .map((i) => i.title.resolve(l10n))
        .join(', ');
    return PhoneSection(
      title: l10n.text('nightPanelBeforeYouStart'),
      trailing: PhoneNote(note, color: noteColor),
      child: Consumer(
        builder: (context, ref, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            for (final item in promoted) _blockedRow(context, ref, l10n, item),
            PhoneMoreRow(
              key: const ValueKey<String>('phoneChecks.fold'),
              title: title,
              detail: names,
              dot: looks.isEmpty
                  ? colors.success
                  : looks.any((i) => i.state == ChecklistItemState.blocked)
                      ? colors.error
                      : colors.warning,
              expanded: _open,
              onTap: () => setState(() => _open = !_open),
            ),
            if (_open)
              Padding(
                padding: const EdgeInsets.only(top: SkotiqTokens.spaceSm),
                child: PhoneCard(
                  padding: EdgeInsets.zero,
                  child: NightChecklistSection(
                    titled: false,
                    items: items,
                    onAction: (item) =>
                        unawaited(runNightChecklistAction(context, ref, item)),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _blockedRow(
    BuildContext context,
    WidgetRef ref,
    SkotiqLocalizations l10n,
    ChecklistItemVm item,
  ) {
    final colors = context.skotiqColors;
    final title = item.title.resolve(l10n);
    final detail = item.detail?.resolve(l10n);
    final action = item.actionLabel?.resolve(l10n);
    return Padding(
      key: ValueKey<String>('phoneBlocked.${item.id.name}'),
      padding: const EdgeInsets.only(bottom: SkotiqTokens.spaceSm),
      child: Row(
        children: <Widget>[
          PhoneDot(color: colors.error),
          const SizedBox(width: SkotiqTokens.spaceMd),
          Expanded(
            child: Semantics(
              label: <String>[
                title,
                l10n.text('nightPanelCheckBlocked'),
                if (detail != null) detail,
              ].join(', '),
              excludeSemantics: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    title,
                    style: SkotiqTypography.body.copyWith(
                      color: colors.textPrimary,
                    ),
                  ),
                  if (detail != null)
                    Text(
                      detail,
                      style: SkotiqTypography.bodySm.copyWith(
                        color: colors.textMuted,
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (action != null) ...<Widget>[
            const SizedBox(width: SkotiqTokens.spaceSm),
            SkotiqButton(
              label: action,
              semanticsHint: title,
              variant: ButtonVariant.secondary,
              onPressed: () =>
                  unawaited(runNightChecklistAction(context, ref, item)),
            ),
          ],
        ],
      ),
    );
  }
}

/// The camera before a run: the last frame (or the room for one), Snapshot
/// and Loop, and the bar with every manual action.
class PhoneCameraSection extends ConsumerWidget {
  const PhoneCameraSection({super.key});

  static const double emptyHeight = 140;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = SkotiqLocalizations.of(context);
    final colors = context.skotiqColors;
    final image = ref.watch(nightStageImageProvider);
    final actions = ref.watch(nightManualActionsProvider);
    ManualActionVm? find(ManualActionId id) {
      for (final a in actions) {
        if (a.id == id) return a;
      }
      return null;
    }

    final snapshot = find(ManualActionId.snapshot);
    final loop = find(ManualActionId.loop);
    final camera = ref.watch(nightEquipmentProvider).where(
          (r) => r.kind == EquipmentKind.camera,
        );
    final readout = camera.isEmpty
        ? null
        : camera.first.details.map((d) => d.resolve(l10n)).take(2).join(' · ');
    final api = ref.read(nightActionApiProvider);
    final reason = <ManualActionVm?>[snapshot, loop]
        .whereType<ManualActionVm>()
        .where((a) => !a.enabled)
        .map((a) => a.disabledReason?.resolve(l10n))
        .whereType<String>()
        .toSet();

    return PhoneSection(
      title: l10n.text('nightPanelTabCamera'),
      trailing: readout == null || readout.isEmpty ? null : PhoneNote(readout),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (image == null)
            Container(
              height: emptyHeight,
              decoration: BoxDecoration(
                color: colors.well,
                border: Border.all(color: colors.border),
                borderRadius: BorderRadius.circular(SkotiqTokens.radiusXl),
              ),
              alignment: Alignment.center,
              padding: const EdgeInsets.all(SkotiqTokens.spaceLg),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(LucideIcons.camera, size: 22, color: colors.textMuted),
                  const SizedBox(height: SkotiqTokens.spaceSm),
                  Text(
                    l10n.text('phoneCameraEmpty'),
                    textAlign: TextAlign.center,
                    style: SkotiqTypography.bodySm.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                ],
              ),
            )
          else ...<Widget>[
            ClipRRect(
              borderRadius: BorderRadius.circular(SkotiqTokens.radiusXl),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final aspect =
                      image.height <= 0 ? 3 / 2 : image.width / image.height;
                  return SizedBox(
                    height: (constraints.maxWidth / aspect).clamp(200.0, 360.0),
                    child: const FrameStage(),
                  );
                },
              ),
            ),
            if (ref.watch(nightSessionFramesProvider).isNotEmpty)
              const FrameStrip(),
          ],
          const SizedBox(height: SkotiqTokens.spaceSm),
          Row(
            children: <Widget>[
              Expanded(
                child: SkotiqButton(
                  key: const ValueKey<String>('phoneSnapshot'),
                  label: l10n.text('phoneSnapshot'),
                  variant: ButtonVariant.secondary,
                  size: ButtonSize.large,
                  isLoading: snapshot?.running == true,
                  onPressed: snapshot?.enabled == true
                      ? () => unawaited(api.snapshot())
                      : null,
                ),
              ),
              const SizedBox(width: SkotiqTokens.spaceSm),
              Expanded(
                child: SkotiqButton(
                  key: const ValueKey<String>('phoneLoop'),
                  label: l10n.text(
                    loop?.running == true ? 'phoneLoopStop' : 'phoneLoop',
                  ),
                  variant: ButtonVariant.secondary,
                  size: ButtonSize.large,
                  onPressed: loop?.enabled == true || loop?.running == true
                      ? () => unawaited(api.toggleLoop())
                      : null,
                ),
              ),
            ],
          ),
          for (final r in reason)
            Padding(
              padding: const EdgeInsets.only(top: SkotiqTokens.spaceXs),
              child: Text(
                r,
                style:
                    SkotiqTypography.bodySm.copyWith(color: colors.textMuted),
              ),
            ),
          const SizedBox(height: SkotiqTokens.spaceSm),
          ClipRRect(
            borderRadius: BorderRadius.circular(SkotiqTokens.radiusLg),
            child: const ManualActionBar(
              leaveOut: <ManualActionId>{
                ManualActionId.snapshot,
                ManualActionId.loop,
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// "Get ready": every setup tool as a tile with what it last saw, and the
/// site. A tile opens its tool, its tab or connects the profile.
class PhoneGetReady extends ConsumerWidget {
  const PhoneGetReady({super.key});

  static Color toneColor(NightSetupTone tone, SkotiqColors colors) =>
      switch (tone) {
        NightSetupTone.done => colors.success,
        NightSetupTone.active => colors.info,
        NightSetupTone.attention => colors.warning,
        NightSetupTone.none => colors.textMuted,
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = SkotiqLocalizations.of(context);
    final colors = context.skotiqColors;
    final steps = ref.watch(nightSetupStepsProvider);
    final hasSite = ref.watch(appObserverLocationProvider) != null;
    final attention =
        steps.where((s) => s.tone == NightSetupTone.attention).length;
    final width = MediaQuery.sizeOf(context).width;
    final textScale = MediaQuery.textScalerOf(context).scale(1);
    // Four to a row where a label fits; three on a narrow or enlarged phone.
    final columns = width / textScale < 360 ? 3 : 4;
    return PhoneSection(
      title: l10n.text('phoneGetReadyTitle'),
      trailing: attention == 0
          ? null
          : PhoneNote(
              l10n.text('phoneToCheck', params: {'count': '$attention'}),
              color: colors.warning,
            ),
      child: PhoneGrid(
        columns: columns,
        children: <Widget>[
          for (final step in steps)
            _tile(
              context,
              key: 'phoneTool.${step.id.name}',
              icon: nightSetupStepIcon(step.id),
              label: nightSetupStepLabel(l10n, step.id),
              state: step.state?.resolve(l10n) ?? kReadoutUnknown,
              color: toneColor(step.tone, colors),
              onTap: () =>
                  unawaited(runNightSetupStep(context, ref, step.target)),
            ),
          _tile(
            context,
            key: 'phoneTool.site',
            icon: LucideIcons.mapPin,
            label: l10n.text('phoneToolSite'),
            state:
                l10n.text(hasSite ? 'phoneToolSiteSet' : 'phoneToolSiteNone'),
            color: hasSite ? colors.success : colors.warning,
            onTap: () => openSettings(context, SettingsSectionId.location),
          ),
        ],
      ),
    );
  }

  Widget _tile(
    BuildContext context, {
    required String key,
    required IconData icon,
    required String label,
    required String state,
    required Color color,
    required VoidCallback onTap,
  }) {
    final colors = context.skotiqColors;
    return PhoneCard(
      key: ValueKey<String>(key),
      padding: const EdgeInsets.symmetric(
        horizontal: SkotiqTokens.spaceXs,
        vertical: SkotiqTokens.spaceMd,
      ),
      onTap: onTap,
      semanticLabel: '$label, $state',
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 20, color: colors.textPrimary),
          const SizedBox(height: 6),
          Text(
            label,
            textAlign: TextAlign.center,
            style: SkotiqTypography.caption.copyWith(
              color: colors.textPrimary,
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 2),
          Text(
            state,
            textAlign: TextAlign.center,
            style: SkotiqTypography.captionSm.copyWith(color: color),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}
