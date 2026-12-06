part of '../sequencer_screen.dart';

/// The screen's 56 px [PageHeader]: `list-ordered` · "Sequencer" · underline
/// tabs · Preflight + the run's transport button (06 §Sequencer).
class _SequencerPageHeader extends ConsumerWidget {
  const _SequencerPageHeader({
    required this.controller,
    required this.isPhone,
  });

  final TabController controller;

  /// Form-factor decision computed once at the screen level so the header and
  /// the body agree on phone-vs-desktop.
  final bool isPhone;

  /// Tutorial keys keyed by tab so the strip stays in sync with the
  /// [SequencerTab] enum that drives the controller.
  static Key? _buttonKeyFor(SequencerTab tab) {
    switch (tab) {
      case SequencerTab.builder:
        return TourTarget.sequencerTabBuilder.key;
      case SequencerTab.templates:
        return TourTarget.sequencerTabTemplates.key;
      case SequencerTab.sequences:
        return null;
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final validation = ref.watch(liveValidationProvider);
    // The controller, not the provider: on a deep link the provider catches
    // up a frame later.
    final selectedTab = SequencerTab.values[controller.index];
    final actionService = ref.read(sequenceActionServiceProvider);

    Future<void> run(Future<CommandActionResult> Function() action) async {
      final result = await action();
      if (!context.mounted) return;
      context.showCommandActionResult(result);
    }

    void openPreflight({bool armed = false}) {
      if (armed) {
        startWithPreflight(context, ref);
        return;
      }
      showPreflight(context);
    }

    // Derive the strip from the single SequencerTab enum so adding a tab there
    // updates the controller length and this strip in one edit. Desktop
    // surfaces the Alt+1..4 accelerators in the semantic label; phones have no
    // keyboard so the hint is omitted.
    final tabs = <AdaptiveTab>[
      for (final tab in SequencerTab.values)
        AdaptiveTab(
          label: tab.label,
          icon: tab.icon,
          buttonKey: _buttonKeyFor(tab),
          // A Fold or tablet has no keyboard to press Alt on.
          semanticLabel: isPhone || !platformExpectsKeyboard()
              ? tab.label
              : '${tab.label} (Alt+${tab.index + 1})',
        ),
    ];

    final transport = ref.watch(sequencerRunTransportProvider);
    final blocking = validation.errorCount + validation.warningCount;
    final showsFix = !isPhone && !_runToStop(transport) && validation.hasErrors;
    // Below the desktop breakpoint (portrait tablets, foldables), keep Last
    // run and Preflight as icon buttons so the Builder / Templates / Saved tab
    // labels stay whole.
    final compactHeaderActions = isPhone ||
        MediaQuery.sizeOf(context).width < SkotiqTokens.breakpointDesktop;
    final showsCount = blocking > 0 && !showsFix;
    // A phone header has no room for both: the count chip opens Preflight,
    // so it stands in for the Preflight button while there are issues.
    final showsPreflightButton = !(isPhone && showsCount);

    return PageHeader(
      icon: SkotiqIcons.listOrdered,
      title: context.l10n.text('navSequencer'),
      tabs: AnimatedBuilder(
        // Rebuild the strip when the controller's selection changes so the
        // underline and the scroll-into-view follow the active index whether
        // the change came from a tap, a keyboard shortcut, or the
        // provider->controller sync in initState.
        animation: controller.animation ?? controller,
        builder: (context, _) => AdaptiveTabBar(
          tabs: tabs,
          selectedIndex: controller.index,
          horizontalPadding: 0,
          onSelected: controller.animateTo,
        ),
      ),
      actions: <Widget>[
        // On phones and narrow tablets, keep the header tabs readable by using
        // icon buttons for secondary actions; tooltips preserve their names.
        if (compactHeaderActions) ...[
          SkotiqIconButton(
            icon: LucideIcons.history,
            tooltip: 'Last run',
            onPressed: () => openLastRun(context, ref),
          ),
          if (showsPreflightButton)
            SkotiqIconButton(
              icon: LucideIcons.listChecks,
              tooltip: 'Preflight',
              onPressed: openPreflight,
            ),
        ] else ...[
          SkotiqButton(
            label: 'Last run',
            size: PageHeader.actionButtonSize,
            icon: LucideIcons.history,
            variant: ButtonVariant.ghost,
            onPressed: () => openLastRun(context, ref),
          ),
          SkotiqButton(
            label: 'Preflight',
            size: PageHeader.actionButtonSize,
            icon: LucideIcons.listChecks,
            variant: ButtonVariant.ghost,
            onPressed: openPreflight,
          ),
        ],
        // The count rides beside the button rather than inside it: a chip is
        // not one of SkotiqButton's slots, and inventing a local
        // button-with-badge would be a second button style on the page.
        // While the transport button reads "Fix 2 errors" the chip would
        // say it twice.
        if (showsCount)
          Semantics(
            button: true,
            enabled: true,
            label: countLabel(blocking, 'preflight issue'),
            child: ExcludeSemantics(
              child: SkotiqChip(
                label: '$blocking',
                tone: validation.hasErrors ? ChipTone.error : ChipTone.warning,
                onTap: openPreflight,
              ),
            ),
          ),
        // The selected tab's own action: what it saves into its list. A
        // phone header has no room for it beside the title, so on a phone it
        // sits in the tab's own toolbar instead.
        if (!isPhone && selectedTab == SequencerTab.sequences)
          SaveCurrentSequenceButton(iconOnly: compactHeaderActions)
        else if (!isPhone && selectedTab == SequencerTab.templates)
          SaveAsTemplateButton(iconOnly: compactHeaderActions),
        if (!isPhone)
          ..._transportActions(
            transport: transport,
            errorCount: validation.errorCount,
            onFix: openPreflight,
            onStart: () => openPreflight(armed: true),
            onPause: () => run(actionService.pause),
            onResume: () => run(actionService.resume),
            onStop: () => run(actionService.stop),
          ),
      ],
    );
  }

  /// A run owns the rig, from its start until it has finished stopping.
  static bool _runToStop(RunTransport transport) => transport.phase.isRunLive;

  /// The header's transport: `start` "Start" while idle, `destructive` "Stop"
  /// plus `secondary` "Pause"/"Resume" once the executor owns the tree.
  ///
  /// Skip and Reset are deliberately absent — they belong to a run in flight,
  /// not to the page. They live on in the canvas bar's overflow menu, so no
  /// capability is lost.
  static List<Widget> _transportActions({
    required RunTransport transport,
    required int errorCount,
    required VoidCallback onFix,
    required VoidCallback onStart,
    required VoidCallback onPause,
    required VoidCallback onResume,
    required VoidCallback onStop,
  }) {
    if (!_runToStop(transport) && errorCount > 0) {
      // The plan cannot start as it stands, so the header does not offer a
      // green Start next to the error count: it offers the way to the fix.
      return <Widget>[
        SkotiqButton(
          key: TourTarget.sequencerTransport.key,
          label: 'Fix ${countLabel(errorCount, 'error')}',
          size: PageHeader.actionButtonSize,
          icon: LucideIcons.alertCircle,
          variant: ButtonVariant.secondary,
          onPressed: onFix,
        ),
      ];
    }
    if (!_runToStop(transport)) {
      final start = transport.start;
      return <Widget>[
        Builder(
          builder: (context) => SkotiqButton(
            key: TourTarget.sequencerTransport.key,
            label: 'Start',
            size: PageHeader.actionButtonSize,
            icon: LucideIcons.play,
            variant: ButtonVariant.start,
            onPressed: start?.enabled == true ? onStart : null,
            semanticsHint:
                start?.disabledReason?.resolve(SkotiqLocalizations.of(context)),
          ),
        ),
      ];
    }
    final pauseResume = transport.pauseResume;
    return <Widget>[
      if (pauseResume != null)
        Builder(
          builder: (context) => SkotiqButton(
            label: transport.resumes ? 'Resume' : 'Pause',
            size: PageHeader.actionButtonSize,
            icon: transport.resumes ? LucideIcons.play : LucideIcons.pause,
            variant: ButtonVariant.secondary,
            onPressed: !pauseResume.enabled
                ? null
                : transport.resumes
                    ? onResume
                    : onPause,
            semanticsHint: pauseResume.disabledReason
                ?.resolve(SkotiqLocalizations.of(context)),
          ),
        ),
      // Hold to confirm, as the Tonight header does: a stray tap on a Fold or
      // tablet must not end an overnight run.
      Builder(
        builder: (context) => HoldToStop(
          key: TourTarget.sequencerTransport.key,
          enabled: transport.stop?.enabled == true,
          holdColor: context.skotiqColors.error,
          confirmText: 'Hold to stop',
          semanticsLabel: 'Stop the sequence',
          onConfirmed: onStop,
          face: (onPressed) => SkotiqButton(
            label: 'Stop',
            size: PageHeader.actionButtonSize,
            icon: LucideIcons.square,
            variant: ButtonVariant.destructive,
            onPressed: onPressed,
          ),
        ),
      ),
    ];
  }
}
