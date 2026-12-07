// Tonight on a phone before a run: one calm column that leads with what the
// operator came to do. A new rig gets the setup steps; a set-up rig gets the
// night, its equipment and either what to image or the loaded plan with its
// start buttons. Every tool the wide layouts show stays one tap away: the
// panel tabs and the plan column open in sheets.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../localization/skotiq_localizations.dart';
import '../center/frame_stage.dart';
import '../data/plan/plan_progress_provider.dart';
import '../data/session/equipment_summary_provider.dart';
import '../../../services/run_control/run_control.dart';
import '../../connection/link_status.dart';
import '../../connection/remote_connection_indicator.dart';
import '../night_control_contracts.dart';
import '../night_control_layout.dart';
import 'phone_night_section.dart';
import 'phone_sections.dart';
import 'phone_sheets.dart';
import 'phone_tonight_data.dart';
import 'phone_widgets.dart';

class PhoneTonightBoard extends ConsumerStatefulWidget {
  const PhoneTonightBoard({
    super.key,
    required this.notices,
    required this.panel,
    required this.planColumn,
  });

  /// The run's banners, under the header.
  final Widget notices;

  /// Builds the tabbed panel for its sheet.
  final Widget Function() panel;

  /// Builds the plan column (target, plan, steps, coming up) for its sheet.
  final Widget Function() planColumn;

  /// The widest the single column grows.
  static const double maxContentWidth = 640;

  /// From this width a phone on its side shows the board in two columns.
  static const double pairedMinWidth = 640;

  /// The widest the two columns grow together.
  static const double pairedMaxWidth = 1100;

  @override
  ConsumerState<PhoneTonightBoard> createState() => _PhoneTonightBoardState();
}

class _PhoneTonightBoardState extends ConsumerState<PhoneTonightBoard> {
  bool _panelOpen = false;

  @override
  void initState() {
    super.initState();
    // A request made before Tonight was built (the command palette's
    // "Tonight › Focus" from another screen) opens the panel now.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final asked = ref.read(nightPanelRevealProvider);
      if (asked != ref.read(nightPanelRevealSeenProvider)) _answerReveal(asked);
    });
  }

  void _answerReveal(int count) {
    ref.read(nightPanelRevealSeenProvider.notifier).state = count;
    _showPanel();
  }

  /// Opens the panel at [tab], or switches the open one to it.
  void _openPanel(NightPanelTab tab) {
    ref.read(nightPanelTabProvider.notifier).state = tab;
    _showPanel();
  }

  Future<void> _showPanel() async {
    if (_panelOpen) return;
    _panelOpen = true;
    final l10n = SkotiqLocalizations.of(context);
    try {
      await showPhoneNightSheet(
        context,
        label: l10n.text('phonePanelSheet'),
        child: _ClosesWhenRunStarts(child: widget.panel()),
      );
    } finally {
      _panelOpen = false;
    }
  }

  Future<void> _showPlanColumn() => showPhoneNightSheet(
        context,
        label: SkotiqLocalizations.of(context).text('nightPlanDrawer'),
        child: _ClosesWhenRunStarts(child: widget.planColumn()),
      );

  @override
  Widget build(BuildContext context) {
    // Whatever asks Tonight to show a panel tab (an action button, a setup
    // tool, a checklist row, a shortcut, the command palette) lands in the
    // panel's sheet.
    ref.listen<int>(nightPanelRevealProvider, (_, next) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _answerReveal(next);
      });
    });

    final l10n = SkotiqLocalizations.of(context);
    final colors = context.skotiqColors;
    final setup = ref.watch(phoneSetupProvider);
    final planLoaded = ref.watch(nightPlanProgressProvider) != null;
    final equipment = ref.watch(nightEquipmentProvider);
    final cameraUp = equipment.any(
      (r) =>
          r.kind == EquipmentKind.camera && r.status != EquipmentStatus.absent,
    );
    final hasFrame = ref.watch(nightStageImageProvider) != null;
    final rigNamed = ref.watch(rigDevicesProvider).total > 0 ||
        equipment.any((r) => r.status != EquipmentStatus.absent);

    // Linked to nothing: every setup step, check, device and tool belongs to
    // an imaging computer, so the board asks for the link instead of
    // guessing at them.
    final noHost = ref.watch(phoneNoHostProvider);
    final showSetup = setup.showsCard && !noHost;

    const gap = SizedBox(height: SkotiqTokens.space2xl);
    // Where things stand: the link or host, the night, setup and the plan.
    final lead = <Widget>[
      if (noHost) ...<Widget>[
        const PhoneLinkCard(),
        gap,
      ],
      if (showSetup) ...<Widget>[
        const PhoneHostCard(),
        gap,
      ],
      PhoneNightSection(
          onOpenConditions: () => _openPanel(NightPanelTab.overview)),
      gap,
      if (showSetup) ...<Widget>[
        PhoneSetupCard(setup: setup),
        gap,
      ],
      if (planLoaded) ...<Widget>[
        PhonePlanCard(onPlanDetails: _showPlanColumn),
        gap,
      ],
    ];
    // What to do next: checks, equipment, targets, the camera and the tools.
    final rest = <Widget>[
      // While the setup card leads, the other checks show only when one
      // needs a look; the panel's Overview always lists them all.
      if (!noHost &&
          setup.rest.isNotEmpty &&
          (!setup.showsCard ||
              setup.rest
                  .any((i) => i.state != ChecklistItemState.ok))) ...<Widget>[
        PhoneBeforeYouStart(
          items: setup.rest,
          devicesOfferConnect: rigNamed && PhoneEquipmentSection.collapses(ref),
        ),
        gap,
      ],
      if (rigNamed && !noHost) ...<Widget>[
        PhoneEquipmentSection(onOpenTab: _openPanel),
        gap,
      ],
      if (!planLoaded) ...<Widget>[
        const PhoneWhatToImage(),
        gap,
      ],
      if (cameraUp || hasFrame) ...<Widget>[
        const PhoneCameraSection(),
        gap,
      ],
      if (!noHost) ...<Widget>[
        const PhoneGetReady(),
        gap,
      ],
      PhoneMoreRow(
        key: const ValueKey<String>('phoneMore.panel'),
        icon: LucideIcons.layoutPanelLeft,
        title: l10n.text('phoneMorePanel'),
        detail: l10n.text('phoneMorePanelDetail'),
        onTap: () => _openPanel(NightPanelTab.overview),
      ),
      if (planLoaded) ...<Widget>[
        const SizedBox(height: SkotiqTokens.spaceSm),
        PhoneMoreRow(
          key: const ValueKey<String>('phoneMore.plan'),
          icon: LucideIcons.listOrdered,
          title: l10n.text('phoneMorePlan'),
          detail: l10n.text('phoneMorePlanDetail'),
          onTap: _showPlanColumn,
        ),
      ],
    ];

    final width = MediaQuery.sizeOf(context).width;
    // A phone on its side has the width for two columns and the height for
    // barely one card, so the board pairs them.
    final paired = ShellLayout.of(context).phoneOnItsSide &&
        width >= PhoneTonightBoard.pairedMinWidth;
    final Widget body = paired
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: lead,
                ),
              ),
              const SizedBox(width: SkotiqTokens.spaceLg),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: rest,
                ),
              ),
            ],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[...lead, ...rest],
          );
    // The frame and the action bar read the single column's density: the
    // bar folds its hint into an icon and drops its second lines.
    return NightControlDensity(
      mode: NightControlMode.singleColumn,
      centerWidth: paired ? width / 2 : width,
      compactHeight: false,
      planDrawerOpen: false,
      openPlanDrawer: null,
      closePlanDrawer: null,
      child: ColoredBox(
        color: colors.background,
        child: SingleChildScrollView(
          primary: false,
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: paired
                    ? PhoneTonightBoard.pairedMaxWidth
                    : PhoneTonightBoard.maxContentWidth,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  _Header(oneLine: paired),
                  widget.notices,
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      SkotiqTokens.spaceLg,
                      SkotiqTokens.spaceSm,
                      SkotiqTokens.spaceLg,
                      SkotiqTokens.space3xl,
                    ),
                    child: body,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A sheet of the board closes once the run starts (an armed start at dark,
/// or a start from another window): the run layout that replaces the board
/// shows the panel and the plan itself.
class _ClosesWhenRunStarts extends ConsumerWidget {
  const _ClosesWhenRunStarts({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen<bool>(
      nightRunPhaseProvider.select((p) => p.isBeforeRun),
      (_, beforeRun) {
        if (!beforeRun) Navigator.of(context).maybePop();
      },
    );
    return child;
  }
}

/// "Tonight", the date, and the host with how many devices it has up.
class _Header extends ConsumerWidget {
  const _Header({required this.oneLine});

  /// A phone on its side: the title and date share one line, in the page
  /// title size, so the board starts higher.
  final bool oneLine;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = SkotiqLocalizations.of(context);
    final colors = context.skotiqColors;
    final today = ref.watch(clockProvider).now();
    final rig = ref.watch(phoneHostIdentityProvider);
    final devices = ref.watch(rigDevicesProvider).connected;
    final remoteClient = ref.watch(isRemoteClientProvider);
    final status = ref.watch(linkStatusProvider);
    final look = LinkStatusLook.of(status);
    final host = phoneHostName(
      l10n,
      rig,
      remoteClient: remoteClient,
      status: status,
    );
    // The rig runs here, or the link is up: name it and count its devices.
    // Otherwise the dot and words are the link chip's own.
    final live = !remoteClient || status == RemoteConnectionStatus.connected;
    final String pill;
    final Color dot;
    if (live) {
      final name = host ?? look.settingsLabel(l10n);
      pill = devices == 0
          ? name
          : l10n.text(
              devices == 1 ? 'phoneHostDevice1' : 'phoneHostDevices',
              params: {'host': name, 'count': '$devices'},
            );
      dot = colors.success;
    } else {
      final state = status == RemoteConnectionStatus.demoRig
          ? null
          : look.chipLabel(
              l10n,
              ref.watch(hostUnansweredSecondsProvider).valueOrNull,
            );
      pill = <String>[if (host != null) host, if (state != null) state]
          .join(' · ');
      dot = look.color(context);
    }
    final title = Semantics(
      header: true,
      child: Text(
        l10n.text('nightCtlTitle'),
        style: (oneLine ? SkotiqTypography.pageTitle : SkotiqTypography.display)
            .copyWith(color: colors.textPrimary),
      ),
    );
    final date = Text(
      MaterialLocalizations.of(context).formatMediumDate(today),
      style: SkotiqTypography.body.copyWith(color: colors.textSecondary),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(
        SkotiqTokens.spaceLg,
        oneLine ? SkotiqTokens.spaceSm : SkotiqTokens.spaceLg,
        SkotiqTokens.spaceLg,
        oneLine ? 0 : SkotiqTokens.spaceSm,
      ),
      child: Row(
        // The pill sits at the end whatever room the title leaves.
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment:
            oneLine ? CrossAxisAlignment.center : CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
            child: oneLine
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: <Widget>[
                      title,
                      const SizedBox(width: SkotiqTokens.spaceMd),
                      Flexible(child: date),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[title, date],
                  ),
          ),
          const SizedBox(width: SkotiqTokens.spaceSm),
          Flexible(
            // The pill is the link's handle: it opens the connection sheet
            // (Reconnect now, another computer, Disconnect).
            child: Semantics(
              button: true,
              hint: l10n.text('phoneHostPillHint'),
              child: InkWell(
                key: const ValueKey('phoneHostPill'),
                customBorder: const StadiumBorder(),
                onTap: () => unawaited(showRemoteConnectionSheet(context)),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: SkotiqTokens.minTouchTarget,
                  ),
                  child: Align(
                    widthFactor: 1,
                    heightFactor: 1,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: SkotiqTokens.spaceMd,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: colors.surface,
                        borderRadius:
                            BorderRadius.circular(SkotiqTokens.radiusFull),
                        border: Border.all(color: colors.border),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          PhoneDot(color: dot, size: 7),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              pill,
                              style: SkotiqTypography.bodySm.copyWith(
                                color: colors.textSecondary,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
