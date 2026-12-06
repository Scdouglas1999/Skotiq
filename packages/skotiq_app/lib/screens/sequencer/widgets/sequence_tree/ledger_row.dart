part of '../sequence_tree.dart';

// The Ledger-mode row: one fixed-height line per step, with four aligned
// readout columns on the right (spec §2).
//
// It carries EVERYTHING the comfortable row does — selection with modifiers,
// the context menu, the row focus node the screen shortcuts act through, drag
// reorder, the drop zones around it, the collapsed-container drop target, the
// tutorial anchors and the validation badge. The mode changes how a step is
// drawn, never what can be done to it.

/// Fixed row height at 1.0x text scale. The whole point of Ledger mode: 40
/// steps in ~1120 px instead of the ~3500 px comfortable cards take. Scales
/// with the user's accessibility text scale so 1.35x+ text never clips, and
/// is a full touch target on a touch screen.
const double _ledgerRowHeight = 28.0;

const double _ledgerHeaderHeight = 26.0;

double _ledgerRowHeightFor(BuildContext context) => [
      _ledgerRowHeight,
      SkotiqTouchTarget.minExtent(context),
      MediaQuery.textScalerOf(context).scale(_ledgerRowHeight),
    ].reduce(math.max);

double _ledgerHeaderHeightFor(BuildContext context) => math.max(
      _ledgerHeaderHeight,
      MediaQuery.textScalerOf(context).scale(22.0),
    );

/// One depth level's guide column, and the hairline it draws down its left.
const double _ledgerGuideWidth = 18.0;
const double _ledgerGuideLineWidth = 1.0;

/// The warm marker down the left edge of the running row. Reserved on every
/// row (as blank space when the row is not running) so switching rows cannot
/// shift the name by two pixels.
const double _ledgerRunningMarkerWidth = 2.0;

/// The chevron's hit box and glyph. The box is the full row height so a 12 px
/// glyph is still a comfortable pointer target (18 × 28), matching the 24 × 24
/// of the comfortable row's action chips.
const double _ledgerChevronWidth = 18.0;
const double _ledgerChevronGlyph = 12.0;

/// The node's own glyph, in its category tint.
const double _ledgerIconSize = 13.0;

const double _ledgerProgressHeight = 2.0;

/// The kebab's footprint on a pointer platform.
const double _ledgerKebabWidth = 24.0;

/// One hover chip's footprint: `_NodeActionButton`'s 24 px box plus its 4 px
/// leading margin.
const double _ledgerActionChipWidth = 28.0;

/// Width permanently reserved for the actions block on a pointer platform —
/// the eye/duplicate/delete trio plus the kebab. Reserved rather than inserted
/// on hover: appearing actions that push the columns sideways make a ledger
/// unreadable exactly when the pointer is in it. On touch the trio folds into
/// the kebab and the reservation becomes the touch-target floor.
const double _ledgerActionsWidth =
    3 * _ledgerActionChipWidth + _ledgerKebabWidth;

/// Trailing gutter. `_NodeValidationWrapper` positions its 18 px badge at the
/// row's top-right, so without this the badge would sit on top of the ETA
/// digits of every invalid row.
const double _ledgerBadgeGutter = 22.0;

/// Width of the row a drag carries in the feedback layer.
///
/// The columns (266), the badge gutter (22), the reserved actions (108) and
/// the running marker (2) account for 398 of it, which leaves the name ~146 px
/// — what it has in a canvas of ordinary width. A narrower feedback row would
/// ellipsize a name that is perfectly readable in the tree it came from.
const double _ledgerDragFeedbackWidth = 544.0;

/// The four column widths, in order (spec §2).
const List<double> _ledgerColumnWidths = <double>[70.0, 60.0, 74.0, 62.0];

/// The same columns on a touch screen, where a phone needs the width for
/// names: "Dark 55 s" and "12/65" still fit, right-aligned.
const List<double> _ledgerTouchColumnWidths = <double>[
  64.0,
  48.0,
  74.0,
  62.0,
];

double _ledgerColumnWidth(BuildContext context, int column) =>
    (SkotiqTouchTarget.isTouch(context)
        ? _ledgerTouchColumnWidths
        : _ledgerColumnWidths)[column];

const List<String> _ledgerColumnLabels = <String>[
  'Filter / exp',
  'Count',
  'Duration',
  'ETA',
];

/// The narrowest name slot a ledger row is drawn with, at depth 1: about a
/// dozen characters, so "Cool camera" stays whole and a column goes first.
/// A touch screen settles for ten: a 360 dp phone then keeps Filter / exp and
/// Count beside the names.
double _ledgerNameFloor(BuildContext context) =>
    SkotiqTouchTarget.isTouch(context) ? 80.0 : 96.0;

/// Which of the four columns the canvas shows, by index into
/// [_ledgerColumnWidths]. A canvas too narrow for all four drops Duration
/// first, then ETA, then Filter / exp, and at last shows the step names
/// alone, so a phone always gets the Ledger it chose. A touch canvas
/// narrower than a tablet never shows Duration or ETA: on a phone that width
/// goes to the step names. Null only when not even a name fits: the tree
/// then draws compact rows.
List<int>? _ledgerColumnSetFor(BuildContext context, double contentWidth) {
  final phone = SkotiqTouchTarget.isTouch(context) &&
      contentWidth < SkotiqTokens.breakpointPhone;
  final fixed = _ledgerRunningMarkerWidth +
      _ledgerChevronWidth +
      13 + // icon
      SkotiqTokens.spaceSm + // icon gap
      _ledgerActionsSlotWidth(context) +
      _ledgerBadgeGutter +
      _ledgerNameFloor(context);
  for (final set in _ledgerColumnSets) {
    if (phone && (set.contains(2) || set.contains(_ledgerEtaColumn))) continue;
    var width = fixed;
    for (final i in set) {
      width += _ledgerColumnWidth(context, i);
    }
    if (width <= contentWidth) return set;
  }
  return null;
}

const List<List<int>> _ledgerColumnSets = <List<int>>[
  <int>[0, 1, 2, 3],
  <int>[0, 1, 3],
  <int>[0, 1],
  <int>[1],
  <int>[],
];

/// Index of the ETA column, which can be tinted on its own.
const int _ledgerEtaColumn = 3;

/// Hands the canvas's column set to every ledger row and the header, so they
/// lay out the same cells.
class _LedgerColumnSet extends InheritedWidget {
  const _LedgerColumnSet({required this.columns, required super.child});

  final List<int> columns;

  static List<int> of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_LedgerColumnSet>()?.columns ??
      _ledgerColumnSets.first;

  @override
  bool updateShouldNotify(_LedgerColumnSet oldWidget) =>
      !listEquals(columns, oldWidget.columns);
}

/// The name slot below which a ledger row shows the step's name alone.
const double _ledgerRoomyNameSlot = 220.0;

/// The width every ledger row — and the header above it — reserves for its
/// actions block: the trio + kebab on a pointer platform, the touch-target
/// floor on touch (where the trio folds into the kebab).
double _ledgerActionsSlotWidth(BuildContext context) =>
    SkotiqTouchTarget.isTouch(context)
        ? SkotiqTouchTarget.minExtent(context)
        : _ledgerActionsWidth;

/// The column header, rendered once above the tree in Ledger mode.
///
/// Lives INSIDE the tree's scroll view so it takes the same horizontal padding
/// the rows do and its labels sit over the columns they name, the same
/// [_LedgerColumnSet] the rows use.
class _LedgerColumnHeader extends StatelessWidget {
  final SkotiqColors colors;

  const _LedgerColumnHeader({required this.colors});

  @override
  Widget build(BuildContext context) {
    final style = SkotiqTypography.eyebrow.copyWith(color: colors.textMuted);
    return ExcludeSemantics(
      child: SizedBox(
        height: _ledgerHeaderHeightFor(context),
        child: Row(
          children: [
            const SizedBox(width: _ledgerRunningMarkerWidth),
            Expanded(
              child: Text(
                'Step',
                style: style,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            SizedBox(width: _ledgerActionsSlotWidth(context)),
            for (final i in _LedgerColumnSet.of(context))
              SizedBox(
                width: _ledgerColumnWidth(context, i),
                child: Text(
                  _ledgerColumnLabels[i],
                  style: style,
                  textAlign: TextAlign.right,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            const SizedBox(width: _ledgerBadgeGutter),
          ],
        ),
      ),
    );
  }
}

/// The fill under a ledger line, in the one precedence order both row kinds
/// paint with: where the run is outranks what is selected, which outranks what
/// the pointer happens to be over.
Color? _ledgerRowFill({
  required SkotiqColors colors,
  required bool pinned,
  required bool isRunning,
  required bool isSelected,
  required bool hovered,
}) {
  // A pin is one tile of an already-elevated stack; a running ancestor still
  // says so through its left marker and its Running chip, which are content.
  if (pinned) return colors.surfaceElevated;
  if (isRunning) {
    return colors.brandWarm.withValues(alpha: SkotiqTokens.opacityAccentTint);
  }
  if (isSelected) return colors.surfaceElevated;
  if (hovered) return colors.surfaceHover;
  return null;
}

/// The chrome every ledger line wears, whether it stands for one step
/// ([_LedgerRow]) or for a whole folded run ([_LedgerFoldRow]): the fixed
/// 28 px box, the hovered/running/selected fill and the 2 px progress bar
/// along the bottom edge.
///
/// Shared because the two must be indistinguishable AS ROWS: a run that
/// tinted, ringed or barred differently from the steps above it would read as
/// a different kind of thing.
class _LedgerRowShell extends StatelessWidget {
  final SkotiqColors colors;

  /// Hover lives in a listenable, not in setState, so moving the pointer down
  /// a 40-row ledger repaints two islands per row instead of rebuilding every
  /// row's content.
  final ValueListenable<bool> hovered;

  final bool isRunning;
  final bool isSelected;
  final bool pinned;

  final Widget content;

  /// Null before anything has run: an untouched row shows no bar at all.
  final Widget? progressBar;

  const _LedgerRowShell({
    required this.colors,
    required this.hovered,
    required this.isRunning,
    required this.isSelected,
    required this.content,
    this.pinned = false,
    this.progressBar,
  });

  @override
  Widget build(BuildContext context) {
    final bar = progressBar;
    return SizedBox(
      height: _ledgerRowHeightFor(context),
      child: Stack(
        children: [
          ValueListenableBuilder<bool>(
            valueListenable: hovered,
            // The content is built ONCE and handed over via `child`, so a
            // hover only recomputes the fill.
            child: content,
            builder: (context, isHovered, child) => AnimatedContainer(
              duration: animationDuration(context, SkotiqTokens.durationFast),
              curve: SkotiqTokens.curveStandard,
              decoration: BoxDecoration(
                color: _ledgerRowFill(
                  colors: colors,
                  pinned: pinned,
                  isRunning: isRunning,
                  isSelected: isSelected,
                  hovered: isHovered,
                ),
              ),
              // A foreground border, not a real one: a border in the
              // decoration insets the child by its width, so selecting a row
              // would nudge its name and every column by a pixel.
              foregroundDecoration: isSelected
                  ? BoxDecoration(
                      border: Border.all(
                        color: colors.primary.withValues(
                          alpha: SkotiqTokens.opacitySelectedRing,
                        ),
                      ),
                    )
                  : null,
              child: child,
            ),
          ),
          if (bar != null) Positioned(left: 0, right: 0, bottom: 0, child: bar),
        ],
      ),
    );
  }
}

/// Fraction of the completion animation the fill spends growing, before the
/// color starts settling.
///
/// Derived from the tokens rather than chosen: the width runs on
/// [SkotiqTokens.durationFast] and the whole gesture on
/// [SkotiqTokens.durationSmooth], so this is where one ends inside the
/// other. It is what makes a finishing node read as "the bar completes, THEN
/// it goes green" rather than as two things happening at once.
final double _ledgerProgressSettleStart =
    SkotiqTokens.durationFast.inMilliseconds /
        SkotiqTokens.durationSmooth.inMilliseconds;

/// The 2 px bar along a row's bottom edge.
///
/// [showTrack] only while a run is in flight: a finished row is a solid line,
/// not a line inside a groove.
///
/// Both the width and the color are tweened (spec §9). The width tween is the
/// running row's progress — frames land in bursts, and a bar that jumped 8 %
/// every few minutes read as a glitch rather than as progress. The color tween
/// is the one delight of the whole pass: when a node completes, its bar runs
/// out to full and only then settles to the success color. Nothing else in the
/// tree celebrates anything.
class _LedgerProgressBar extends StatelessWidget {
  final SkotiqColors colors;
  final Color fill;
  final double fraction;
  final bool showTrack;

  const _LedgerProgressBar({
    required this.colors,
    required this.fill,
    required this.fraction,
    required this.showTrack,
  });

  @override
  Widget build(BuildContext context) {
    final settle = Interval(
      _ledgerProgressSettleStart,
      1.0,
      curve: SkotiqTokens.curveStandard,
    );
    return SizedBox(
      height: _ledgerProgressHeight,
      child: Stack(
        children: [
          // The groove must be POSITIONED — a bare ColoredBox in a loose Stack
          // lays out at 0x0 and never paints. It fades out on the same delay
          // the color settles on, so it is still behind the bar while the bar
          // is still running out to full.
          Positioned.fill(
            child: AnimatedOpacity(
              opacity: showTrack ? 1 : 0,
              duration: animationDuration(context, SkotiqTokens.durationSmooth),
              curve: settle,
              child: ColoredBox(color: colors.surfaceHover),
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(end: fraction),
              duration: animationDuration(context, SkotiqTokens.durationFast),
              curve: SkotiqTokens.curveStandard,
              builder: (context, width, child) => FractionallySizedBox(
                widthFactor: width,
                heightFactor: 1,
                child: child,
              ),
              child: AnimatedContainer(
                duration:
                    animationDuration(context, SkotiqTokens.durationSmooth),
                curve: settle,
                color: fill,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The permanently reserved actions block on a ledger line, and the hover
/// reveal inside it.
///
/// Reserved rather than inserted on hover: appearing actions that push the
/// columns sideways make a ledger unreadable exactly when the pointer is in
/// it. On touch the trio folds into the kebab and the reservation becomes the
/// platform's tap-target floor.
class _LedgerActionsSlot extends StatelessWidget {
  final ValueListenable<bool> hovered;

  /// Keep the width and draw nothing in it. A drag's feedback layer and a
  /// pinned row are readouts, not targets.
  final bool reservedOnly;

  /// The eye / duplicate / delete trio, shown beside the kebab on a pointer
  /// platform and folded into it on touch.
  final Widget chips;
  final Widget menu;

  const _LedgerActionsSlot({
    required this.hovered,
    required this.chips,
    required this.menu,
    this.reservedOnly = false,
  });

  @override
  Widget build(BuildContext context) {
    final isTouch = SkotiqTouchTarget.isTouch(context);
    final slotWidth = _ledgerActionsSlotWidth(context);
    if (reservedOnly) return SizedBox(width: slotWidth);

    // The kebab stays mounted; the trio does not.
    //
    // The trio is three stateful buttons, three tooltips, three mouse regions
    // and a `canEditSequenceProvider` watcher, on every row, held all night for
    // controls that are on screen for a moment — so it is built only while the
    // pointer is in the row. The kebab is ONE widget and it cannot be treated
    // the same way: the menu reports its pick through the button's own
    // callback, which needs the button still mounted when the menu closes, and
    // the menu's own modal barrier takes the pointer off the row the instant
    // it opens. Unmounting it on hover-out would make every entry a no-op.
    final rowHeight = _ledgerRowHeightFor(context);
    final Widget kebab = isTouch
        // Wide, NOT taller than the row: letting it spill vertically out of
        // the row made adjacent rows' kebabs overlap — a tap near a row
        // boundary opened the neighbor's menu. The slot is already the touch
        // minimum WIDE, so the hit area reaches the platform floor across the
        // row instead of through it.
        ? SizedBox(width: slotWidth, height: rowHeight, child: menu)
        // The slot is the dense footprint the reservation was sized for.
        : SizedBox(
            width: _ledgerKebabWidth,
            height: rowHeight,
            child: menu,
          );

    return SizedBox(
      width: slotWidth,
      height: rowHeight,
      child: ValueListenableBuilder<bool>(
        valueListenable: hovered,
        child: kebab,
        builder: (context, isHovered, kebabChild) {
          final visible = isTouch || isHovered;
          return IgnorePointer(
            ignoring: !visible,
            // A hidden button must not be announced or focusable, or a
            // screen-reader user lands on a control they cannot operate.
            child: ExcludeSemantics(
              excluding: !visible,
              child: AnimatedOpacity(
                opacity: visible ? 1 : 0,
                duration: animationDuration(context, SkotiqTokens.durationFast),
                curve: SkotiqTokens.curveStandard,
                child: isTouch
                    ? kebabChild
                    : Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          if (visible)
                            chips
                          else
                            const SizedBox(
                              width: 3 * _ledgerActionChipWidth,
                            ),
                          kebabChild!,
                        ],
                      ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _LedgerRow extends ConsumerStatefulWidget {
  final SkotiqColors colors;
  final Sequence sequence;
  final SequenceNode node;

  /// Render depth. Depth 1 is a top-level step (the root container is not
  /// drawn), so a row draws `depth - 1` guide columns.
  final int depth;

  /// True when this row is the primary selection OR part of the multi-select
  /// set — the two paint identically, as they do in every density.
  final bool isSelected;

  /// Whether the node can hold children, and so gets a chevron.
  final bool isContainer;
  final bool isCollapsed;

  final NodeStatus? nodeStatus;
  final double? progressPercent;

  /// True in a drag's feedback layer: no hover, no actions, no selection.
  final bool isDragging;

  /// True in the sticky-ancestor stack (spec §5). A pinned row is a READOUT of
  /// a row that has scrolled away, so it drops everything that makes the real
  /// row a target: the focus node the shortcuts act through, the tap/hover
  /// gestures, the hover actions, and its place in the accessibility traversal
  /// order — the real row is still there and still reachable. It draws on
  /// `surfaceElevated` because the stack it sits in floats over the tree.
  final bool pinned;

  final VoidCallback? onSelect;
  final VoidCallback? onToggleEnabled;
  final VoidCallback? onDelete;
  final VoidCallback? onDuplicate;
  final VoidCallback? onMoveUp;
  final VoidCallback? onMoveDown;

  const _LedgerRow({
    required this.colors,
    required this.sequence,
    required this.node,
    required this.depth,
    required this.isSelected,
    required this.isContainer,
    required this.isCollapsed,
    required this.nodeStatus,
    this.progressPercent,
    this.isDragging = false,
    this.pinned = false,
    this.onSelect,
    this.onToggleEnabled,
    this.onDelete,
    this.onDuplicate,
    this.onMoveUp,
    this.onMoveDown,
  });

  @override
  ConsumerState<_LedgerRow> createState() => _LedgerRowState();
}

class _LedgerRowState extends ConsumerState<_LedgerRow> {
  // Hover lives in a ValueNotifier, not setState, so moving the pointer down a
  // 40-row ledger repaints two islands per row (the background and the kebab)
  // instead of rebuilding every row's content.
  final ValueNotifier<bool> _isHovered = ValueNotifier<bool>(false);

  // Selecting a row takes keyboard focus, so the screen's Delete / Ctrl+D /
  // Ctrl+Z bindings start applying to it. Rows are click targets, not tab
  // stops (`skipTraversal`). Same contract — and the same debug label — as
  // the comfortable row: focus tests and any tooling that identifies "the
  // tree row has keyboard focus" must not have to know which density drew it.
  //
  // Allocated on FIRST USE, because a pinned row (spec §5) never has one: it
  // is a readout of a row that is still mounted and still focusable where it
  // really sits, and the stack rebuilds its three rows on every scroll frame
  // that changes it.
  FocusNode? _rowFocusNode;

  FocusNode get _focusNode =>
      _rowFocusNode ??= FocusNode(debugLabel: 'sequence-tree-row');

  @override
  void dispose() {
    _isHovered.dispose();
    _rowFocusNode?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = widget.colors;
    final node = widget.node;

    // Columns and the collapsed summary come from the sequence-keyed maps
    // rather than being computed here: `ledgerColumnsFor` walks the node's
    // subtree via `plannedCaptureUnder`, and a row rebuilds on every progress
    // tick, so per-row computation pays O(N·depth) per tick for values that
    // only move when the sequence does.
    final base = ref.watch(
            ledgerColumnsMapProvider.select((columns) => columns[node.id])) ??
        LedgerColumns.empty;
    final status = widget.nodeStatus;
    // A projection for a step that has finished would print a time for
    // something that already happened, and one that moves with the run's
    // lateness: without its observed start the column says nothing.
    final projectedPast = status != null &&
        status != NodeStatus.pending &&
        status != NodeStatus.running;
    final watched =
        ref.watch(ledgerEtaProvider.select((starts) => starts[node.id]));
    final eta =
        watched != null && !watched.isActual && projectedPast ? null : watched;
    final columns = LedgerColumns(
      filterExp: base.filterExp,
      count: base.count,
      duration: base.duration,
      eta: ledgerEtaText(ref.watch(clockProvider), eta),
    );
    // A projected ETA for the step the run is on is stale: once its
    // NodeStarted event arrives it replaces the projection, but before it
    // does the column shows the prediction muted rather than as fact.
    final etaMuted = eta != null &&
        !eta.isActual &&
        status != null &&
        status != NodeStatus.pending;
    // A collapsed container has to say what it is standing in for; an expanded
    // one has its children on screen and needs no summary.
    final summary = widget.isCollapsed && widget.isContainer
        ? ref.watch(rollupSummaryMapProvider
                .select((summaries) => summaries[node.id])) ??
            ''
        : '';

    final isRunning = status == NodeStatus.running;
    final isSuccess = status == NodeStatus.success;
    final isFailed = status == NodeStatus.failure;
    final isSkipped = status == NodeStatus.skipped;
    final isCanceled = status == NodeStatus.canceled;
    final isDisabled = !node.isEnabled;
    // Struck through means "did not run". A stopped step ran, and may have
    // taken most of its frames, so it recedes without the strike.
    final isStruckThrough = isDisabled || isSkipped;
    // Done, skipped and stopped all recede; a FAILURE does not — it is the
    // one outcome the operator has to find, so it keeps the error color the
    // comfortable row gives it.
    final isMuted = isSuccess || isSkipped || isCanceled || isDisabled;

    final content = _buildContent(
      context: context,
      columns: columns,
      summary: summary,
      etaMuted: etaMuted,
      isRunning: isRunning,
      isFailed: isFailed,
      isMuted: isMuted,
      isStruckThrough: isStruckThrough,
    );

    final progressBar = _buildProgressBar(status);

    final row = _LedgerRowShell(
      colors: colors,
      hovered: _isHovered,
      isRunning: isRunning,
      isSelected: widget.isSelected,
      pinned: widget.pinned,
      content: content,
      progressBar: progressBar,
    );

    // A pinned row keeps the row's LOOK and nothing else: no focus node, no
    // gestures, and out of the traversal order so a screen reader hears each
    // step once (spec §5).
    if (widget.pinned) return ExcludeSemantics(child: row);

    final semanticsRow = Semantics(
      button: true,
      selected: widget.isSelected,
      enabled: node.isEnabled,
      // Containers announce their state so a screen-reader user knows whether
      // the rows below belong to this one.
      expanded: widget.isContainer ? !widget.isCollapsed : null,
      label:
          _semanticsLabel(columns: columns, summary: summary, status: status),
      hint: 'Select node. More actions include reorder and wrap commands.',
      child: Focus(
        focusNode: _focusNode,
        skipTraversal: true,
        child: GestureDetector(
          onTap: () {
            // Take focus FIRST: the click that selects a node is also the
            // moment the keyboard shortcuts must start applying to it.
            _focusNode.requestFocus();
            widget.onSelect?.call();
          },
          child: row,
        ),
      ),
    );

    if (widget.isDragging) return semanticsRow;
    return MouseRegion(
      onEnter: (_) => _isHovered.value = true,
      onExit: (_) => _isHovered.value = false,
      child: semanticsRow,
    );
  }

  Widget _buildContent({
    required BuildContext context,
    required LedgerColumns columns,
    required String summary,
    required bool etaMuted,
    required bool isRunning,
    required bool isFailed,
    required bool isMuted,
    required bool isStruckThrough,
  }) {
    final colors = widget.colors;
    final node = widget.node;
    return _LedgerLine(
      colors: colors,
      depth: widget.depth,
      // A pinned row and a drag's feedback layer are readouts of a row that
      // is drawn elsewhere; a second breath for the same step would be two
      // heartbeats for one run.
      steadyMarker: widget.pinned || widget.isDragging,
      chevron: _buildChevron(context),
      icon: nodeIcon(node.iconName),
      category: node.category,
      name: node.name,
      nameWeight: widget.isContainer ? FontWeight.w600 : FontWeight.w400,
      isRunning: isRunning,
      isFailed: isFailed,
      isMuted: isMuted,
      isStruckThrough: isStruckThrough,
      flexibleRunningChip: true,
      chips: (roomy) => [
        // A target's pointing is what distinguishes it from every other
        // target, and Ledger has no card to put it on.
        //
        // Flexible, because the chips are fixed-width and the name is not:
        // at the canvas's narrow floor the name shrinks to nothing and the
        // two coordinates then run past the row's edge. They give ground the
        // same way the name does instead.
        if (node is TargetHeaderNode && roomy)
          for (final chip in _targetCoordinateChips(node, colors)) ...[
            const SizedBox(width: SkotiqTokens.spaceSm),
            Flexible(child: chip),
          ],
        // Flexible for the same reason the coordinate chips are: on a
        // narrow canvas the badge is the widest fixed thing on a trigger
        // row, and given an unbounded slot it ran straight past the row's
        // edge.
        if (node.category == NodeCategory.trigger) ...[
          const SizedBox(width: SkotiqTokens.spaceSm),
          Flexible(child: _WatchdogBadge(colors: colors)),
        ],
      ],
      summary: summary,
      actions: _buildActions(context),
      columns: columns,
      etaMuted: etaMuted,
    );
  }

  Widget _buildChevron(BuildContext context) {
    if (!widget.isContainer) {
      return const SizedBox(width: _ledgerChevronWidth);
    }
    return _LedgerChevron(
      colors: widget.colors,
      isCollapsed: widget.isCollapsed,
      onToggle: () =>
          ref.read(collapsedNodeIdsProvider.notifier).toggle(widget.node.id),
    );
  }

  /// The row's three mutations plus its kebab, in the shared reserved slot.
  Widget _buildActions(BuildContext context) {
    return _LedgerActionsSlot(
      hovered: _isHovered,
      reservedOnly: widget.isDragging || widget.pinned,
      chips: _NodeActionChips(
        colors: widget.colors,
        node: widget.node,
        onToggleEnabled: widget.onToggleEnabled,
        onDuplicate: widget.onDuplicate,
        onDelete: widget.onDelete,
      ),
      menu: _NodeOverflowMenu(
        colors: widget.colors,
        node: widget.node,
        onToggleEnabled: widget.onToggleEnabled,
        onDuplicate: widget.onDuplicate,
        onDelete: widget.onDelete,
        onMoveUp: widget.onMoveUp,
        onMoveDown: widget.onMoveDown,
      ),
    );
  }

  /// The 2 px bar along the bottom edge in the step's run mark, and nothing
  /// at all where the run left none.
  ///
  /// The failure case is not in the spec's list, but Ledger rows have no status
  /// stripe of their own, so leaving a failed row unmarked would lose the one
  /// outcome the operator most needs to spot.
  Widget? _buildProgressBar(NodeStatus? status) {
    final colors = widget.colors;
    final fill = nodeRunMarkColor(status, colors);
    if (fill == null) return null;
    final isRunning = status == NodeStatus.running;
    var fraction = 1.0;
    if (isRunning) {
      fraction = ((widget.progressPercent ?? 0) / 100.0).clamp(0.0, 1.0);
    }

    return _LedgerProgressBar(
      colors: colors,
      fill: fill,
      fraction: fraction,
      showTrack: isRunning,
    );
  }

  /// The row's announced phrase: its name, then the four column values it
  /// shows, then its collapsed summary and its run state. The columns are the
  /// row's content, so a reader that cannot see them has to hear them.
  String _semanticsLabel({
    required LedgerColumns columns,
    required String summary,
    required NodeStatus? status,
  }) {
    final stateWord = NodeStatusPresentation.of(status)?.word ??
        (widget.node.isEnabled ? '' : 'disabled');
    return <String>[
      widget.node.name,
      if (summary.isNotEmpty) summary,
      ...columns.values.where((value) => value.isNotEmpty),
      if (stateWord.isNotEmpty) stateWord,
    ].join(' · ');
  }
}

/// The content of one ledger line, whether it stands for one step
/// ([_LedgerRow]) or for a folded run ([_LedgerFoldRow]): the running marker,
/// the depth guides, the chevron, the glyph, the name with its chips and
/// summary, the actions slot and the four columns.
///
/// Status reaches it as four facts: running, failed, muted (done, skipped,
/// stopped or disabled) and struck through (did not run). A failure keeps the
/// error color; it is the one outcome the operator has to find.
class _LedgerLine extends StatelessWidget {
  final SkotiqColors colors;
  final int depth;

  /// Draw the running marker without its breath.
  final bool steadyMarker;
  final Widget chevron;
  final IconData icon;
  final NodeCategory category;
  final String name;
  final FontWeight nameWeight;
  final bool isRunning;
  final bool isFailed;
  final bool isMuted;
  final bool isStruckThrough;
  final bool flexibleRunningChip;

  /// The chips after the Running chip; `roomy` is false on a narrow canvas,
  /// where the name keeps the slot.
  final List<Widget> Function(bool roomy) chips;
  final String summary;
  final Widget actions;
  final LedgerColumns columns;

  /// The ETA cell still quotes a prediction the run has overtaken.
  final bool etaMuted;

  const _LedgerLine({
    required this.colors,
    required this.depth,
    required this.steadyMarker,
    required this.chevron,
    required this.icon,
    required this.category,
    required this.name,
    required this.nameWeight,
    required this.isRunning,
    required this.isFailed,
    required this.isMuted,
    required this.isStruckThrough,
    required this.flexibleRunningChip,
    required this.chips,
    required this.summary,
    required this.actions,
    required this.columns,
    required this.etaMuted,
  });

  @override
  Widget build(BuildContext context) {
    final nameColor = isFailed
        ? colors.error
        : isMuted
            ? colors.textMuted
            : colors.textPrimary;
    final columnColor = isMuted ? colors.textMuted : colors.textSecondary;

    final rowHeight = _ledgerRowHeightFor(context);
    return Row(
      children: [
        SizedBox(
          width: _ledgerRunningMarkerWidth,
          height: rowHeight,
          child: isRunning
              ? (steadyMarker
                  ? ColoredBox(color: colors.brandWarm)
                  : _RunningMarkerBreath(
                      child: ColoredBox(color: colors.brandWarm),
                    ))
              : null,
        ),
        ..._ledgerDepthGuides(depth - 1, colors, rowHeight: rowHeight),
        chevron,
        ExcludeSemantics(
          child: Icon(
            icon,
            size: _ledgerIconSize,
            color:
                isMuted ? colors.textMuted : nodeCategoryTint(category, colors),
          ),
        ),
        const SizedBox(width: SkotiqTokens.spaceSm),
        Expanded(
          child: ExcludeSemantics(
            child: LayoutBuilder(builder: (context, slot) {
              // On a narrow canvas (a tablet, an unfolded phone) the name is
              // what the row is read by, so it keeps the slot: the Running
              // chip repeats the row's marker, and a target's RA / Dec and a
              // step's summary are in its inspector.
              final roomy = slot.maxWidth >= _ledgerRoomyNameSlot;
              final runningChip = _LedgerChip(
                colors: colors,
                label: 'Running',
                tone: colors.primary,
              );
              return Row(
                children: [
                  Flexible(
                    child: Text(
                      name,
                      style: SkotiqTypography.bodySm.copyWith(
                        fontWeight: nameWeight,
                        color: nameColor,
                        decoration:
                            isStruckThrough ? TextDecoration.lineThrough : null,
                        decorationColor: isStruckThrough ? nameColor : null,
                      ),
                      softWrap: false,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (isRunning && roomy) ...[
                    const SizedBox(width: SkotiqTokens.spaceSm),
                    if (flexibleRunningChip)
                      Flexible(child: runningChip)
                    else
                      runningChip,
                  ],
                  ...chips(roomy),
                  if (summary.isNotEmpty && roomy) ...[
                    const SizedBox(width: SkotiqTokens.spaceSm),
                    Flexible(
                      child: Text(
                        summary,
                        style: SkotiqTypography.labelQuiet.copyWith(
                          color: colors.textMuted,
                        ),
                        softWrap: false,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ],
              );
            }),
          ),
        ),
        actions,
        _LedgerColumnCells(
          values: columns.values,
          color: columnColor,
          etaColor: etaMuted ? colors.textMuted : null,
        ),
        const SizedBox(width: _ledgerBadgeGutter),
      ],
    );
  }
}

/// The RA / Dec chips a target header row carries in place of the coordinate
/// row of its (comfortable-only) card.
///
/// `HHhMMm` / `±DD°MM'` — arcminute precision, which is all a 28 px line has
/// room for and all a plan review needs; the arcsecond figure lives in the
/// inspector. An unset pointing says so in `warning`, exactly as
/// [TargetHeaderCard] does, because exactly 0h/+0° is a real point in Pisces
/// and printing it as a settled pointing is the bug
/// [TargetHeaderNode.coordinatesUnset] exists to prevent.
List<Widget> _targetCoordinateChips(
  TargetHeaderNode node,
  SkotiqColors colors,
) {
  if (node.coordinatesUnset) {
    return <Widget>[
      _LedgerChip(colors: colors, label: 'Not set', tone: colors.warning),
    ];
  }
  return <Widget>[
    _LedgerChip(
      colors: colors,
      label: CoordinateFormat.raCompact(node.raHours),
    ),
    _LedgerChip(
      colors: colors,
      label: CoordinateFormat.decCompact(node.decDegrees),
    ),
  ];
}

/// A chip on a ledger row.
///
/// [tone] null is the neutral chip — a fact about the node (a coordinate).
/// A toned chip carries STATE: the running chip is `primary`.
class _LedgerChip extends StatelessWidget {
  final SkotiqColors colors;
  final String label;
  final Color? tone;

  const _LedgerChip({required this.colors, required this.label, this.tone});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: SkotiqTokens.paddingXs,
      decoration: SkotiqDecorations.chip(colors, tone: tone),
      child: Text(
        label,
        style: SkotiqTypography.overline.copyWith(
          color: tone ?? colors.textSecondary,
        ),
        softWrap: false,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}

/// The depth guides a row draws to its left: one 18 px column per ancestor
/// level, each with a hairline down its leading edge.
///
/// Shared by [_LedgerRow] and [_LedgerFoldRow] so a folded run sits on exactly
/// the same indent grid as the rows around it — a run that indented by even a
/// pixel more would read as nested inside its own siblings.
List<Widget> _ledgerDepthGuides(
  int count,
  SkotiqColors colors, {
  double rowHeight = _ledgerRowHeight,
}) {
  return <Widget>[
    for (var i = 0; i < count; i++)
      ExcludeSemantics(
        child: SizedBox(
          width: _ledgerGuideWidth,
          height: rowHeight,
          child: Align(
            alignment: Alignment.centerLeft,
            child: SizedBox(
              width: _ledgerGuideLineWidth,
              height: rowHeight,
              child: ColoredBox(color: colors.border),
            ),
          ),
        ),
      ),
  ];
}

/// The row's chevron: a full-height hit box around a 12 px glyph that rotates
/// a quarter turn between the two states.
///
/// One widget for both callers because the two states have to look identical
/// whether they belong to a container or to a folded run — the chevron IS the
/// tree's only "there is more under this line" affordance. [_LedgerFoldRow]
/// only ever mounts it collapsed (an expanded run is its member rows, with no
/// header of its own), so the rotation tween is exercised by containers.
class _LedgerChevron extends StatelessWidget {
  final SkotiqColors colors;
  final bool isCollapsed;
  final VoidCallback onToggle;

  /// Announced name and tooltip for the collapsed state. Defaults to the
  /// container wording; a folded run says what it expands into instead.
  final String? expandLabel;

  const _LedgerChevron({
    required this.colors,
    required this.isCollapsed,
    required this.onToggle,
    this.expandLabel,
  });

  @override
  Widget build(BuildContext context) {
    final label = isCollapsed ? (expandLabel ?? 'Expand') : 'Collapse';
    return Semantics(
      button: true,
      enabled: true,
      label: label,
      child: SkotiqTooltip(
        message: label,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onToggle,
          child: SizedBox(
            width: _ledgerChevronWidth,
            height: _ledgerRowHeightFor(context),
            child: Center(
              child: AnimatedRotation(
                turns: isCollapsed ? -0.25 : 0,
                duration: animationDuration(
                  context,
                  SkotiqTokens.durationQuick,
                ),
                curve: SkotiqTokens.curveStandard,
                child: Icon(
                  LucideIcons.chevronDown,
                  size: _ledgerChevronGlyph,
                  color: colors.textMuted,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The four right-aligned readout cells, in column order.
///
/// Shared so the folded row's cells sit on the same 70 / 60 / 74 / 62 grid as
/// every other row's — the ledger's whole promise is that a column means the
/// same thing all the way down, which requires the cells to be laid out by one
/// piece of code.
class _LedgerColumnCells extends StatelessWidget {
  final List<String> values;
  final Color color;

  /// Overrides [color] for the ETA cell only, for the case where the row is
  /// still quoting a prediction the run has already overtaken.
  final Color? etaColor;

  const _LedgerColumnCells({
    required this.values,
    required this.color,
    this.etaColor,
  });

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: Row(
        children: [
          for (final i in _LedgerColumnSet.of(context))
            SizedBox(
              width: _ledgerColumnWidth(context, i),
              child: Text(
                values[i],
                style: SkotiqTypography.readoutXs.copyWith(
                  color: i == _ledgerEtaColumn ? (etaColor ?? color) : color,
                ),
                textAlign: TextAlign.right,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
      ),
    );
  }
}
