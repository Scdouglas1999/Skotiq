// Narrow layout: the graph over the page-header tabs' body.
part of '../guiding_screen.dart';

extension _GuidingNarrowLayout on _GuidingScreenState {
  /// Preferred height the live guide graph is given on a narrow viewport so it
  /// never collapses to an unreadable sliver — especially in landscape where
  /// the viewport height is small. The graph stays mounted (so it keeps
  /// streaming) in both orientations because the same [_buildGraphPanel]
  /// instance is the `start`/top pane in either branch.
  ///
  /// This is a *preference*, not a hard floor: [_stackedGraphHeight] caps it
  /// against the ceiling so the two bounds can never invert.
  static const double _phoneGraphMinHeight = 200.0;

  /// Height below which the stacked layout trades chrome for content — the
  /// graph panel's outer gutter shrinks so the plot keeps a usable share of a
  /// short viewport instead of spending it on padding.
  static const double _phoneCompactHeight = 380.0;

  /// Height below which neither the graph nor the tab chrome is usable, so the
  /// covered background is kept quiet instead of overflowing.
  static const double _unusableHeight = 80.0;

  /// Height of the graph pane in the stacked (portrait / narrow landscape)
  /// layout.
  ///
  /// Total-order safe by construction: the preferred height is raised to
  /// [_phoneGraphMinHeight] and only then capped at 60% of what is available,
  /// so a short viewport (a small device, a split-screen window) degrades to
  /// the cap instead of inverting a clamp's bounds and throwing.
  static double _stackedGraphHeight(double availableHeight) {
    final ceiling = availableHeight * 0.6;
    final preferred = math.max(availableHeight * 0.42, _phoneGraphMinHeight);
    return math.min(preferred, ceiling);
  }

  /// The three narrow-layout tabs. They live in the [PageHeader] (04 §4), not
  /// in a second header row of the screen's own.
  static const List<AdaptiveTab> _narrowTabs = [
    AdaptiveTab(label: 'Star view', icon: SkotiqIcons.star),
    AdaptiveTab(label: 'Controls', icon: SkotiqIcons.sliders),
    AdaptiveTab(label: 'Settings', icon: SkotiqIcons.settings),
  ];

  Widget _buildNarrowTabs({double horizontalPadding = SkotiqTokens.spaceLg}) {
    return AdaptiveTabBar(
      horizontalPadding: horizontalPadding,
      selectedIndex: _tabController.index,
      onSelected: (i) {
        _selectTab(i);
      },
      tabs: _narrowTabs,
    );
  }

  Widget _buildMobileLayout(
    SkotiqColors colors,
    bool isConnected,
    Phd2State phd2State,
    Phd2GuideStats guideStats,
  ) {
    // The graph is the dominant, always-mounted element. The tabbed body is
    // the secondary region. In landscape they sit side-by-side (graph left,
    // body right) via TwoPane; in portrait they stack with the graph pinned to
    // a sensible min height and the body filling the rest.
    final body = _buildNarrowTabBody(
      colors,
      isConnected,
      phd2State,
      guideStats,
    );

    return SafeArea(
      top: false,
      child: LayoutBuilder(
        builder: (context, constraints) {
          // The shared app shell may already have consumed a modal keyboard's
          // inset before this backing route is laid out. At the resulting
          // near-zero height neither the graph nor the tab chrome is usable;
          // keep the covered background quiet instead of overflowing behind
          // the PHD2 dialog.
          if (constraints.maxHeight < _unusableHeight) {
            return ColoredBox(color: colors.background);
          }
          final isLandscape = constraints.maxWidth > constraints.maxHeight;

          // The page is titled Guiding already, so on a phone the graph sits
          // on the page itself: no panel head and no frame around its own
          // options row and plot surface.
          Widget graphPane(double gutter) => Padding(
                padding: EdgeInsets.all(gutter),
                child: KeyedSubtree(
                  key: TourTarget.guidingRmsDisplay.key,
                  child: _guideGraph(guideStats),
                ),
              );

          // Landscape with enough width: graph beside the body. TwoPane keeps
          // both panes mounted so the graph keeps streaming, and each pane
          // already has the full viewport height to work with.
          if (isLandscape &&
              constraints.maxWidth >= SkotiqTokens.compactRegionWidth) {
            return TwoPane(
              start: graphPane(SkotiqTokens.spaceMd),
              end: body,
              startFlex: 3,
              endFlex: 2,
              minSplitWidth: SkotiqTokens.compactRegionWidth,
            );
          }

          // Portrait / narrow landscape: stack. Give the graph its preferred
          // legible height, capped to leave room for the body, and let the
          // tabbed body take the remainder.
          final graphHeight = _stackedGraphHeight(constraints.maxHeight);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: graphHeight,
                child: graphPane(
                  constraints.maxHeight < _phoneCompactHeight
                      ? SkotiqTokens.spaceSm
                      : SkotiqTokens.spaceMd,
                ),
              ),
              Expanded(child: body),
            ],
          );
        },
      ),
    );
  }

  /// The body under the header tabs. A hand-driven switch (rather than a
  /// TabBarView) so it composes inside [TwoPane] without needing a bounded
  /// width from a Material TabBar.
  Widget _buildNarrowTabBody(
    SkotiqColors colors,
    bool isConnected,
    Phd2State phd2State,
    Phd2GuideStats guideStats,
  ) {
    switch (_tabController.index) {
      case 1:
        return _buildNarrowControlsTab(colors, isConnected, phd2State);
      case 2:
        return _buildNarrowSettingsTab(colors);
      case 0:
      default:
        return _buildNarrowStarViewTab(colors, isConnected, guideStats);
    }
  }

  Widget _buildNarrowStarViewTab(
    SkotiqColors colors,
    bool isConnected,
    Phd2GuideStats stats,
  ) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(SkotiqTokens.spaceMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              // Side by side where the width allows; stacked otherwise.
              if (constraints.maxWidth > _sideBySideMinWidth) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: _buildGuideStarPanel(colors, isConnected, stats),
                    ),
                    const SizedBox(width: SkotiqTokens.spaceMd),
                    Expanded(
                      child: _buildTargetDisplayPanel(colors, stats),
                    ),
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildGuideStarPanel(colors, isConnected, stats),
                  const SizedBox(height: SkotiqTokens.spaceMd),
                  _buildTargetDisplayPanel(colors, stats),
                ],
              );
            },
          ),
          const SizedBox(height: SkotiqTokens.spaceMd),
          _buildStarStatisticsPanel(colors, stats),
        ],
      ),
    );
  }

  /// Width above which the guide star and the target display sit side by side.
  static const double _sideBySideMinWidth = 400.0;

  Widget _buildNarrowControlsTab(
    SkotiqColors colors,
    bool isConnected,
    Phd2State phd2State,
  ) {
    // The controls and the calibration stack at their own heights and the
    // tab scrolls.
    return SingleChildScrollView(
      padding: const EdgeInsets.all(SkotiqTokens.spaceMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildControls(isConnected, phd2State),
          const SizedBox(height: SkotiqTokens.spaceLg),
          _buildGuiderCalibration(colors, isConnected, phd2State),
        ],
      ),
    );
  }

  Widget _buildNarrowSettingsTab(SkotiqColors colors) {
    final kind = ref.watch(guiderKindProvider);

    if (kind == GuiderKind.builtin) {
      return const SingleChildScrollView(
        padding: EdgeInsets.all(SkotiqTokens.spaceMd),
        child: BuiltinGuiderSettings(),
      );
    }

    // The demo rig's guider is simulated on the phone and has no settings.
    if (kind == GuiderKind.demo) {
      return SingleChildScrollView(
        padding: const EdgeInsets.all(SkotiqTokens.spaceMd),
        child: EmptyState.compact(
          icon: SkotiqIcons.guider,
          title: context.l10n.text('demoGuiderTitle'),
          body: context.l10n.text('demoGuiderBody'),
        ),
      );
    }

    if (kind == GuiderKind.external) {
      return Padding(
        padding: const EdgeInsets.all(SkotiqTokens.spaceMd),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SkotiqButton(
              key: TourTarget.guidingBrainButton.key,
              label: 'Open guider settings',
              icon: SkotiqIcons.settings,
              variant: ButtonVariant.secondary,
              size: ButtonSize.small,
              onPressed: () => context.go(AppRoute.equipment.path),
            ),
            const SizedBox(height: SkotiqTokens.spaceMd),
            Expanded(child: _buildNonPhd2GuiderInfo(colors)),
          ],
        ),
      );
    }

    // Same rule as the Controls tab: the body keeps a usable height and the
    // tab scrolls under it rather than overflowing on a short viewport.
    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.maxHeight - _settingsTabChromeHeight;
        return SingleChildScrollView(
          padding: const EdgeInsets.all(SkotiqTokens.spaceMd),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: SkotiqButton(
                      label: 'Connection',
                      icon: SkotiqIcons.settings,
                      variant: ButtonVariant.secondary,
                      size: ButtonSize.small,
                      onPressed: _showConnectionDialog,
                    ),
                  ),
                  const SizedBox(width: SkotiqTokens.spaceSm),
                  Expanded(
                    child: SkotiqButton(
                      key: TourTarget.guidingBrainButton.key,
                      label: _showSettingsPanel
                          ? 'Hide brain settings'
                          : 'Brain settings',
                      icon: SkotiqIcons.brain,
                      variant: _showSettingsPanel
                          ? ButtonVariant.primary
                          : ButtonVariant.secondary,
                      size: ButtonSize.small,
                      onPressed: _toggleSettingsPanel,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: SkotiqTokens.spaceMd),
              SizedBox(
                height: math.max(available, _settingsTabBodyMinHeight),
                child: _showSettingsPanel
                    ? _buildBrainPanel(colors)
                    : const EmptyState(
                        icon: SkotiqIcons.brain,
                        title: 'PHD2 brain settings',
                        body: 'Tune the RA and Dec guide algorithm parameters '
                            'that PHD2 itself holds.',
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// The Settings tab's toggle, gap and padding above the body.
  static const double _settingsTabChromeHeight = 28 + SkotiqTokens.spaceMd * 3;

  /// Height below which the Settings tab body scrolls rather than compress.
  static const double _settingsTabBodyMinHeight = 200.0;
}
