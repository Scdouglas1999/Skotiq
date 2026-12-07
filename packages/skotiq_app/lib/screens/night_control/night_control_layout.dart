// The Tonight screen's responsive frame: a header over three columns (plan,
// frame, panel) that folds to two columns plus a plan drawer, then to one
// scrolling column. The slots are opaque widgets; what each one needs to know
// about the space it got is published through [NightControlDensity].
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../localization/skotiq_localizations.dart';

/// How [NightControlLayout] arranged its slots.
enum NightControlMode {
  /// Content at least [NightControlLayout.threeColumnMinWidth] wide:
  /// plan 272 | frame | panel 300.
  threeColumn,

  /// [NightControlLayout.drawerMinWidth] up to the three-column width: frame
  /// | panel 300, and the plan column slides in from the left on demand.
  planDrawer,

  /// Narrower: one scrolling column of header, center, panel, then plan.
  singleColumn,
}

/// Which parts of the center slot a place in the layout draws.
enum NightCenterPart {
  /// Frame, action bar, frame strip and charts.
  all,

  /// The frame and its action bar, at the full height beside the column of
  /// a short, wide window.
  frame,

  /// The frame strip and charts, in that column.
  strip,
}

/// What the slots of a [NightControlLayout] need to know about their space.
///
/// Read it with [NightControlDensity.of] from any widget inside a slot.
class NightControlDensity extends InheritedWidget {
  const NightControlDensity({
    super.key,
    required this.mode,
    required this.centerWidth,
    required this.compactHeight,
    required this.planDrawerOpen,
    required this.openPlanDrawer,
    required this.closePlanDrawer,
    this.centerPart = NightCenterPart.all,
    required super.child,
  });

  final NightControlMode mode;

  /// The parts of the center slot drawn here.
  final NightCenterPart centerPart;

  final double centerWidth;

  /// The body under the header is shorter than
  /// [NightControlLayout.compactBodyHeight]: the chart row shrinks to
  /// [NightControlLayout.compactChartRowHeight].
  final bool compactHeight;

  /// Whether the plan drawer is showing. Always false outside
  /// [NightControlMode.planDrawer].
  final bool planDrawerOpen;

  /// The header's "Plan" button calls this. Null outside
  /// [NightControlMode.planDrawer], which is also the header's cue to hide
  /// the button.
  final VoidCallback? openPlanDrawer;

  /// Closes the drawer; null outside [NightControlMode.planDrawer]. The
  /// steps list calls it after "open in Sequencer" navigates away.
  final VoidCallback? closePlanDrawer;

  /// In the column modes the left and panel slots get a bounded height and
  /// scroll their own content; in [NightControlMode.singleColumn] the page
  /// scrolls and every slot must size to its content (no `Expanded`, no
  /// scroll view of its own on the main axis).
  bool get slotsScrollThemselves => mode != NightControlMode.singleColumn;

  /// The "Manual actions pause the run…" hint becomes an info icon with a
  /// tooltip.
  bool get collapseActionHint =>
      centerWidth < NightControlLayout.actionHintMinWidth;

  /// The action buttons drop their second line ("5 s", "Ha").
  bool get hideActionSubLabels =>
      centerWidth < NightControlLayout.actionSubLabelMinWidth;

  double get chartRowHeight => compactHeight
      ? NightControlLayout.compactChartRowHeight
      : NightControlLayout.chartRowHeight;

  static NightControlDensity? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<NightControlDensity>();

  static NightControlDensity of(BuildContext context) {
    final density = maybeOf(context);
    assert(density != null, 'No NightControlLayout above this widget.');
    return density!;
  }

  @override
  bool updateShouldNotify(NightControlDensity oldWidget) =>
      mode != oldWidget.mode ||
      centerPart != oldWidget.centerPart ||
      centerWidth != oldWidget.centerWidth ||
      compactHeight != oldWidget.compactHeight ||
      planDrawerOpen != oldWidget.planDrawerOpen ||
      openPlanDrawer != oldWidget.openPlanDrawer ||
      closePlanDrawer != oldWidget.closePlanDrawer;
}

/// The Tonight screen's four slots and the rules that place them (plan
/// section 2).
///
/// Focus order follows the reading order: header, plan, center, panel. In
/// the single column the plan comes last, after the panel.
class NightControlLayout extends StatefulWidget {
  const NightControlLayout({
    super.key,
    required this.header,
    required this.left,
    required this.center,
    required this.panel,
    this.notices,
    this.setup,
    this.planFirst = false,
  });

  /// Title, run pill, timeline and run controls. At least [headerHeight]
  /// tall in the column modes.
  final Widget header;

  /// Target, plan, steps and coming up.
  final Widget left;

  /// Frame, action bar, strip and charts.
  final Widget center;

  /// The tabbed right panel.
  final Widget panel;

  /// Banners about the run (mount guard, warnings, recovery). Above the
  /// header in the column modes; under it in the single column, where the
  /// header is the phone's top bar.
  final Widget? notices;

  /// The night's setup tools, full width under the header in every mode.
  final Widget? setup;

  /// In the single column, put the plan and the readiness panel above the
  /// frame: before a run they are what the operator came to see.
  final bool planFirst;

  static const double threeColumnMinWidth = 1180;
  static const double drawerMinWidth = 900;
  static const double leftWidth = 272;
  static const double panelWidth = 300;

  /// The right panel's width for a window [width] wide: 300 px up to 1600,
  /// then a quarter of the extra width, up to 400. At a fixed 300 px a
  /// 1920-wide window truncated the same labels a 1600-wide one did.
  static double panelWidthFor(double width) =>
      panelWidth + ((width - 1600).clamp(0.0, 400.0) * 0.25);
  static const double headerHeight = 48;
  static const double compactBodyHeight = 720;
  // Leave room for Live stack and Cancel before expanding the trailing hint.
  static const double actionHintMinWidth = 1000;
  static const double actionSubLabelMinWidth = 820;
  static const double chartRowHeight = 120;
  static const double compactChartRowHeight = 96;

  /// A chart's height when the single column stacks them at full width: tall
  /// enough to read a trend on a phone.
  static const double singleColumnChartHeight = 160;

  /// The frame never gets shorter than this in the column modes; the chart
  /// row folds into a toggle first.
  static const double minFrameHeight = 280;

  /// On a phone on its side at least this wide, a run puts the frame at
  /// the full height beside a scrolling column instead of a screen down the
  /// page.
  static const double besideFrameMinWidth = 640;

  /// The scrolling column's width beside the frame.
  static double besideColumnWidth(double width) =>
      (width * 0.44).clamp(320.0, 420.0);

  static NightControlMode modeFor(double width) {
    if (width >= threeColumnMinWidth) return NightControlMode.threeColumn;
    if (width >= drawerMinWidth) return NightControlMode.planDrawer;
    return NightControlMode.singleColumn;
  }

  @override
  State<NightControlLayout> createState() => _NightControlLayoutState();
}

class _NightControlLayoutState extends State<NightControlLayout> {
  bool _drawerOpen = false;
  final FocusScopeNode _drawerScope = FocusScopeNode(debugLabel: 'plan');

  @override
  void dispose() {
    _drawerScope.dispose();
    super.dispose();
  }

  void _openDrawer() {
    if (_drawerOpen) return;
    setState(() => _drawerOpen = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _drawerOpen) _drawerScope.requestFocus();
    });
  }

  void _closeDrawer() {
    if (!_drawerOpen) return;
    setState(() => _drawerOpen = false);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.skotiqColors;
    return ColoredBox(
      color: colors.background,
      child: LayoutBuilder(
        builder: (context, outer) {
          final rawMode = NightControlLayout.modeFor(outer.maxWidth);
          // Wide landscape phones (< 520 dp tall) would crush the fixed column
          // stage vertically; keep them in the scrolling layout, which pairs
          // plan and readiness side-by-side at >= 640 dp wide.
          final mode = rawMode == NightControlMode.planDrawer &&
                  outer.hasBoundedHeight &&
                  outer.maxHeight < 520
              ? NightControlMode.singleColumn
              : rawMode;
          final notices = widget.notices;
          // In the column modes the notices stand above the board and the
          // board measures only what they leave, so a banner shortens the
          // body the density sees. The single column scrolls and carries its
          // notices under the header itself.
          if (mode == NightControlMode.singleColumn || notices == null) {
            return _board(colors, outer, mode);
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              notices,
              Expanded(
                child: LayoutBuilder(
                  builder: (context, inner) => _board(colors, inner, mode),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _board(
    SkotiqColors colors,
    BoxConstraints constraints,
    NightControlMode mode,
  ) {
    final width = constraints.maxWidth;
    // Decided by the window, not this slot's height: a keyboard shortens the
    // slot, and typing in the panel must not move the panel to another
    // parent.
    if (mode == NightControlMode.singleColumn &&
        !widget.planFirst &&
        ShellLayout.of(context).phoneOnItsSide &&
        width >= NightControlLayout.besideFrameMinWidth) {
      return _besideFrame(colors, width);
    }
    final drawerMode = mode == NightControlMode.planDrawer;
    // Leaving the drawer width forgets the drawer, so narrowing the window
    // again does not throw it open over the frame.
    if (!drawerMode) _drawerOpen = false;
    final drawerOpen = _drawerOpen;
    final bodyHeight = constraints.hasBoundedHeight
        ? constraints.maxHeight - NightControlLayout.headerHeight
        : null;
    final centerWidth = switch (mode) {
      NightControlMode.threeColumn => width -
          NightControlLayout.leftWidth -
          NightControlLayout.panelWidthFor(width),
      NightControlMode.planDrawer =>
        width - NightControlLayout.panelWidthFor(width),
      NightControlMode.singleColumn => width,
    };
    return NightControlDensity(
      mode: mode,
      centerWidth: centerWidth,
      compactHeight: bodyHeight != null &&
          bodyHeight < NightControlLayout.compactBodyHeight,
      planDrawerOpen: drawerOpen,
      openPlanDrawer: drawerMode ? _openDrawer : null,
      closePlanDrawer: drawerMode ? _closeDrawer : null,
      child: switch (mode) {
        NightControlMode.singleColumn => _singleColumn(colors, width),
        _ => _columns(colors, mode, drawerOpen, width),
      },
    );
  }

  Widget _columns(
    SkotiqColors colors,
    NightControlMode mode,
    bool drawerOpen,
    double width,
  ) {
    final threeColumn = mode == NightControlMode.threeColumn;
    final divider = BorderSide(color: colors.border);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: NightControlLayout.headerHeight,
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(border: Border(bottom: divider)),
            child: _slot(widget.header),
          ),
        ),
        if (widget.setup case final setup?) _slot(setup),
        Expanded(
          child: Stack(
            children: <Widget>[
              Positioned.fill(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    if (threeColumn)
                      SizedBox(
                        width: NightControlLayout.leftWidth,
                        child: _leftColumn(colors, divider),
                      ),
                    Expanded(child: _slot(widget.center)),
                    SizedBox(
                      width: NightControlLayout.panelWidthFor(width),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.surface,
                          border: Border(left: divider),
                        ),
                        child: _slot(widget.panel),
                      ),
                    ),
                  ],
                ),
              ),
              if (!threeColumn) ..._drawer(colors, divider, drawerOpen),
            ],
          ),
        ),
      ],
    );
  }

  Widget _leftColumn(SkotiqColors colors, BorderSide divider) => DecoratedBox(
        decoration: BoxDecoration(
          color: colors.well,
          border: Border(right: divider),
        ),
        child: _slot(widget.left),
      );

  /// The plan column over the body, with a scrim that closes it. Kept in the
  /// tree while closed so its scroll position and state survive, but hidden
  /// from pointer, focus and semantics.
  List<Widget> _drawer(
    SkotiqColors colors,
    BorderSide divider,
    bool open,
  ) {
    final l10n = SkotiqLocalizations.of(context);
    return <Widget>[
      if (open)
        Positioned.fill(
          child: Semantics(
            button: true,
            enabled: true,
            label: l10n.text('nightPlanDrawerClose'),
            onTap: _closeDrawer,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _closeDrawer,
              excludeFromSemantics: true,
              child: ColoredBox(
                color: colors.background.withValues(alpha: 0.6),
              ),
            ),
          ),
        ),
      Positioned(
        left: 0,
        top: 0,
        bottom: 0,
        width: NightControlLayout.leftWidth,
        child: Visibility(
          visible: open,
          maintainState: true,
          child: CallbackShortcuts(
            bindings: <ShortcutActivator, VoidCallback>{
              const SingleActivator(LogicalKeyboardKey.escape): _closeDrawer,
            },
            child: FocusScope(
              node: _drawerScope,
              child: Semantics(
                scopesRoute: true,
                namesRoute: true,
                explicitChildNodes: true,
                label: l10n.text('nightPlanDrawer'),
                child: _leftColumn(colors, divider),
              ),
            ),
          ),
        ),
      ),
    ];
  }

  Widget _singleColumn(SkotiqColors colors, double width) {
    final divider = BorderSide(color: colors.border);
    final sideBySideInfo = width >= 640;
    final panelSlot = DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(
          top: divider,
          left: sideBySideInfo ? divider : BorderSide.none,
        ),
      ),
      child: _slot(widget.panel),
    );
    final planSlot = DecoratedBox(
      decoration: BoxDecoration(
        color: colors.well,
        border: Border(top: divider),
      ),
      child: _slot(widget.left),
    );
    final Widget infoSlots = sideBySideInfo
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: widget.planFirst
                ? <Widget>[
                    Expanded(flex: 42, child: planSlot),
                    Expanded(flex: 58, child: panelSlot),
                  ]
                : <Widget>[
                    Expanded(flex: 58, child: panelSlot),
                    Expanded(flex: 42, child: planSlot),
                  ],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: widget.planFirst
                ? <Widget>[planSlot, panelSlot]
                : <Widget>[panelSlot, planSlot],
          );
    return SingleChildScrollView(
      primary: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          DecoratedBox(
            decoration: BoxDecoration(border: Border(bottom: divider)),
            child: _slot(widget.header),
          ),
          if (widget.notices case final notices?) notices,
          if (widget.setup case final setup?) _slot(setup),
          if (widget.planFirst) ...<Widget>[
            infoSlots,
            _slot(widget.center),
          ] else ...<Widget>[
            _slot(widget.center),
            infoSlots,
          ],
        ],
      ),
    );
  }

  /// A short, wide window during or after a run: the frame and its action
  /// bar take the full height on the left, and the header, notices, setup
  /// tools, frame strip, charts, panel and plan scroll in a column beside
  /// them.
  Widget _besideFrame(SkotiqColors colors, double width) {
    final divider = BorderSide(color: colors.border);
    final columnWidth = NightControlLayout.besideColumnWidth(width);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Expanded(
          child: NightControlDensity(
            mode: NightControlMode.planDrawer,
            centerWidth: width - columnWidth,
            compactHeight: true,
            planDrawerOpen: false,
            openPlanDrawer: null,
            closePlanDrawer: null,
            centerPart: NightCenterPart.frame,
            child: _slot(widget.center),
          ),
        ),
        SizedBox(
          width: columnWidth,
          child: DecoratedBox(
            decoration: BoxDecoration(border: Border(left: divider)),
            child: NightControlDensity(
              mode: NightControlMode.singleColumn,
              centerWidth: columnWidth,
              compactHeight: true,
              planDrawerOpen: false,
              openPlanDrawer: null,
              closePlanDrawer: null,
              child: SingleChildScrollView(
                primary: false,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    DecoratedBox(
                      decoration:
                          BoxDecoration(border: Border(bottom: divider)),
                      child: _slot(widget.header),
                    ),
                    if (widget.notices case final notices?) notices,
                    if (widget.setup case final setup?) _slot(setup),
                    NightControlDensity(
                      mode: NightControlMode.singleColumn,
                      centerWidth: columnWidth,
                      compactHeight: true,
                      planDrawerOpen: false,
                      openPlanDrawer: null,
                      closePlanDrawer: null,
                      centerPart: NightCenterPart.strip,
                      child: _slot(widget.center),
                    ),
                    DecoratedBox(
                      decoration: BoxDecoration(color: colors.surface),
                      child: _slot(widget.panel),
                    ),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: colors.well,
                        border: Border(top: divider),
                      ),
                      child: _slot(widget.left),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Each slot is its own semantics container and focus group, so traversal
  /// finishes one region before entering the next.
  Widget _slot(Widget child) => FocusTraversalGroup(
        child: Semantics(
          container: true,
          explicitChildNodes: true,
          child: child,
        ),
      );
}
