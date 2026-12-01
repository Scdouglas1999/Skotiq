// Wide layout: three columns, the controls in the side panel.
part of '../guiding_screen.dart';

extension _GuidingWideLayout on _GuidingScreenState {
  /// Left column width (06 §Guiding: three columns 224 / 1fr / 300).
  static const double _leftColumnWidth = 224;

  /// Right side-panel width (06 §Guiding; 05 §15 side panel without a strip).
  static const double _sidePanelWidth = 300;

  /// Below this the three columns cannot each hold their content, so the
  /// screen reflows to the stacked tab layout rather than shrinking the graph
  /// to a sliver. It is the shell's own layout breakpoint so the page agrees
  /// with the chrome around it.
  static const double _threeColumnMinWidth =
      ShellChromeMetrics.shellLayoutBreakpoint;

  Widget _buildDesktopLayout(
    SkotiqColors colors,
    bool isConnected,
    Phd2State phd2State,
    Phd2GuideStats guideStats,
  ) {
    return Row(
      // The columns start at the same y: a Row centres its children by
      // default, which left the shorter left column floating 34 px below the
      // graph panel's top edge.
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            SkotiqTokens.space2xl,
            SkotiqTokens.spaceXl,
            0,
            SkotiqTokens.space2xl,
          ),
          child: SizedBox(
            width: _leftColumnWidth,
            child: _buildLeftColumn(colors, isConnected, guideStats),
          ),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              SkotiqTokens.spaceLg,
              SkotiqTokens.spaceXl,
              SkotiqTokens.spaceLg,
              SkotiqTokens.space2xl,
            ),
            child: _buildGraphPanel(colors, guideStats),
          ),
        ),
        SidePanel(
          width: _sidePanelWidth,
          child: _buildSidePanelContent(colors, isConnected, phd2State),
        ),
      ],
    );
  }

  Widget _buildLeftColumn(
    SkotiqColors colors,
    bool isConnected,
    Phd2GuideStats stats,
  ) {
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildGuideStarPanel(colors, isConnected, stats),
          const SizedBox(height: SkotiqTokens.spaceLg),
          _buildTargetDisplayPanel(colors, stats),
          const SizedBox(height: SkotiqTokens.spaceLg),
          _buildStarStatisticsPanel(colors, stats),
        ],
      ),
    );
  }

  Widget _buildSidePanelContent(
    SkotiqColors colors,
    bool isConnected,
    Phd2State phd2State,
  ) {
    final kind = ref.watch(guiderKindProvider);
    final isPhd2Guider = kind == GuiderKind.phd2;
    final hasPanel = isPhd2Guider || kind == GuiderKind.builtin;
    final panelOpen = hasPanel && _showSettingsPanel;

    final brainButton = SkotiqButton(
      key: TourTarget.guidingBrainButton.key,
      label: switch ((isPhd2Guider, panelOpen)) {
        (true, true) => 'Hide brain settings',
        (true, false) => 'Brain settings',
        (false, true) => 'Hide guider settings',
        (false, false) => 'Guider settings',
      },
      icon: isPhd2Guider ? SkotiqIcons.brain : SkotiqIcons.settings,
      variant: ButtonVariant.secondary,
      size: ButtonSize.small,
      onPressed: hasPanel
          ? _toggleSettingsPanel
          : () => context.go(AppRoute.equipment.path),
    );

    final sections = SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildControls(isConnected, phd2State),
          const SizedBox(height: SidePanel.sectionGap),
          _buildGuiderCalibration(colors, isConnected, phd2State),
          // The demo guider has no settings to open.
          if (kind != GuiderKind.demo) ...[
            const SizedBox(height: SidePanel.sectionGap),
            brainButton,
          ],
        ],
      ),
    );

    // Top-aligned: SidePanel hands its content loose constraints inside a
    // Row, which would centre a column shorter than the panel.
    if (!panelOpen) {
      return Align(alignment: Alignment.topCenter, child: sections);
    }

    // The settings need a bounded height of their own, so with them open the
    // column above shares the panel with them.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(flex: 2, child: sections),
        const SizedBox(height: SidePanel.sectionGap),
        Expanded(
          flex: 3,
          child: isPhd2Guider
              ? _buildBrainPanel(colors)
              : const SingleChildScrollView(child: BuiltinGuiderSettings()),
        ),
      ],
    );
  }
}
