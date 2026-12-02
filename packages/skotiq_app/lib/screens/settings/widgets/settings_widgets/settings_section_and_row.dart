part of '../settings_widgets.dart';

/// One eyebrow-labeled group of setting rows on a Settings page (06 §Settings).
///
/// `[EYEBROW]` then a single [SkotiqPanel] run flush, with the rows
/// separated by hairlines and no hairline after the last one. The panel is
/// flush because the rows carry the padding: a padded panel around padded rows
/// is the panel-inside-a-panel the tonal ladder forbids.
class SettingsSection extends StatelessWidget {
  final String title;

  final List<Widget> children;

  /// Actions for the whole group (refresh, revoke all), at the right of the
  /// eyebrow on its baseline.
  final List<Widget> trailing;

  const SettingsSection({
    super.key,
    required this.title,
    required this.children,
    this.trailing = const [],
  });

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // A search result can name this heading as well as a row: the
        // catalog lists section headings beside row titles, so "Dithering"
        // and "Meridian flip" are offered as results and must mark something.
        _HighlightedRow(
          active: SettingsRowHighlight.targets(context, title: title),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title.toUpperCase(),
                  style: SkotiqTypography.eyebrow.copyWith(
                    color: colors.textMuted,
                  ),
                ),
              ),
              ...trailing,
            ],
          ),
        ),
        const SizedBox(height: SkotiqTokens.spaceSm),
        SkotiqPanel(
          flush: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: _separated(colors),
          ),
        ),
        const SizedBox(height: SkotiqTokens.space2xl),
      ],
    );
  }

  /// The rows with a hairline BETWEEN each pair and none at either end.
  ///
  /// The separator is drawn by the section, not by the row: where a row sits
  /// is a fact about the list that only the list knows, and a conditional row
  /// (`if (!isRemoteMode) SettingRow(...)`) cannot leave a dangling rule
  /// behind it.
  List<Widget> _separated(SkotiqColors colors) {
    final result = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) {
        result.add(Divider(height: 1, thickness: 1, color: colors.border));
      }
      result.add(children[i]);
    }
    return result;
  }
}

/// The row a settings search asked to be shown, published to every
/// [SettingRow] under the detail pane.
///
/// The index knows which ROW title matched, so the row id is published rather
/// than just the section: a section name alone opens a long page at the top
/// with no indication of where the match is.
class SettingsRowHighlight extends InheritedWidget {
  const SettingsRowHighlight({
    super.key,
    required this.rowTitle,
    required super.child,
  });

  /// Title of the row to reveal, or null when nothing is being sought.
  final String? rowTitle;

  static String? titleOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<SettingsRowHighlight>()
      ?.rowTitle;

  /// Is the row described by [title]/[subtitle] the one being sought?
  ///
  /// The subtitle counts because the search index holds each row's
  /// description beside its title, so a short description can be the term
  /// the operator recognized and tapped.
  static bool targets(
    BuildContext context, {
    required String title,
    String? subtitle,
  }) {
    final sought = titleOf(context);
    if (sought == null) return false;
    return sought == title || sought == subtitle;
  }

  @override
  bool updateShouldNotify(SettingsRowHighlight oldWidget) =>
      oldWidget.rowTitle != rowTitle;
}

/// Scrolls [child] into view and tints it while the row titled [title], or
/// described by [subtitle], is the search target. For a page that lays out its
/// own rows instead of using [SettingRow].
class SettingsSearchTarget extends StatelessWidget {
  const SettingsSearchTarget({
    super.key,
    required this.title,
    this.subtitle,
    required this.child,
  });

  final String title;
  final String? subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) => _HighlightedRow(
        active: SettingsRowHighlight.targets(
          context,
          title: title,
          subtitle: subtitle,
        ),
        child: child,
      );
}

/// Scrolls its row into view and tints it while it is the search target.
class _HighlightedRow extends StatefulWidget {
  const _HighlightedRow({required this.active, required this.child});

  final bool active;
  final Widget child;

  @override
  State<_HighlightedRow> createState() => _HighlightedRowState();
}

class _HighlightedRowState extends State<_HighlightedRow> {
  @override
  void initState() {
    super.initState();
    if (widget.active) _reveal();
  }

  @override
  void didUpdateWidget(covariant _HighlightedRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) _reveal();
  }

  static const double _alignment = 0.15;

  /// How long the row is held in view while the page above it settles.
  static const Duration _settleWindow = Duration(seconds: 2);

  /// After the frame that placed this row: the enclosing scroll view does not
  /// exist yet during build, and a settings page mounted by a search result is
  /// laid out in the same frame the target is chosen in. Content above the row
  /// can still load after that (a card waiting on its provider), so for
  /// [_settleWindow] every later frame puts the row back where it was revealed,
  /// until the operator scrolls.
  void _reveal() {
    final started = Stopwatch()..start();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (Scrollable.maybeOf(context) == null) return;
      Scrollable.ensureVisible(
        context,
        alignment: _alignment,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      ).then((_) => _holdInView(started));
    });
  }

  /// [heldAt] is where the last pass left the scroll offset; any other offset
  /// means the operator scrolled, and the row is theirs again.
  void _holdInView(Stopwatch started, [double? heldAt]) {
    if (!mounted || started.elapsed > _settleWindow) return;
    final position = Scrollable.maybeOf(context)?.position;
    final row = context.findRenderObject();
    if (position == null || row == null || !row.attached) return;
    if (heldAt != null && position.pixels != heldAt) return;
    final viewport = RenderAbstractViewport.maybeOf(row);
    if (viewport == null) return;
    final wanted = viewport
        .getOffsetToReveal(row, _alignment)
        .offset
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    if ((wanted - position.pixels).abs() > 1) position.jumpTo(wanted);
    final held = position.pixels;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _holdInView(started, held),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 400),
      color: widget.active
          ? colors.primary.withValues(alpha: 0.14)
          : Colors.transparent,
      child: widget.child,
    );
  }
}

/// A single row on a Settings page: title (+ optional description) on the
/// left, its control right-aligned (06 §Settings).
///
/// 12 / 16 padding, title in `bodyMedium`, description in `caption`
/// `textSecondary`. The row draws no rule of its own — [SettingsSection] owns
/// the hairlines between its rows.
/// A settings row is title + control: no icon column.
class SettingRow extends StatelessWidget {
  final String title;

  final String? subtitle;

  final Widget trailing;

  /// Put the control below the title in the narrow layout
  /// ([SettingsFormScope.narrow]) instead of beside it.
  final bool stackWhenNarrow;

  /// Optional field-level help. When supplied, a [helpAffordance] icon is
  /// rendered to the right of the [title] showing the rich tooltip from
  /// [helpFor]. Use only for genuinely non-obvious settings (the same bar as
  /// the imaging-panel rows); leave null for self-evident rows.
  final FieldHelpId? helpId;

  /// How much of the row the control column may take, against the label's 1.
  ///
  /// Default 1: label and control split the row, which is right for a switch or
  /// a 160 px dropdown. A wider control says so — the three 132 px theme cards
  /// need 416 px and wrapped onto a second row at an even split, and a picker
  /// that reflows is not the one the mockup shows.
  final int controlFlex;

  const SettingRow({
    super.key,
    required this.title,
    this.subtitle,
    required this.trailing,
    this.stackWhenNarrow = false,
    this.helpId,
    this.controlFlex = 1,
  });

  /// The title text plus an optional trailing help affordance. Extracted so
  /// the row and stacked layouts share one definition of "how the title +
  /// help icon look".
  Widget _buildTitle(BuildContext context, SkotiqColors colors) {
    final titleText = Text(
      title,
      style: SkotiqTypography.bodyMedium.copyWith(color: colors.textPrimary),
    );
    final id = helpId;
    if (id == null) {
      return titleText;
    }
    final copy = helpFor(id);
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Flexible(child: titleText),
        const SizedBox(width: SkotiqTokens.spaceXs),
        helpAffordance(
          context,
          title: copy.title,
          body: copy.body,
        ),
      ],
    );
  }

  /// Title + description: the left column of the row.
  Widget _label(BuildContext context, SkotiqColors colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildTitle(context, colors),
        if (subtitle != null) ...[
          const SizedBox(height: 2),
          Text(
            subtitle!,
            style:
                SkotiqTypography.caption.copyWith(color: colors.textSecondary),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    final narrow = SettingsFormScope.narrowOf(context);

    // A phone stacks a row whose control is a field, a dropdown or a slider:
    // beside the title it gets a third of a 360 px row and cuts its own value.
    final shouldStack = narrow && (stackWhenNarrow || _isWideControl(trailing));

    // The row's title and its trailing control are ONE thing to a screen
    // reader.
    //
    // Without this the switch is a correctly-toggled but ANONYMOUS node —
    // assistive tech can report that something is on without being able to say
    // which setting it is. Merging binds each control to the label beside it.
    return SettingRowLabel(
      title: title,
      child: MergeSemantics(
        child: _HighlightedRow(
          active: SettingsRowHighlight.targets(
            context,
            title: title,
            subtitle: subtitle,
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: narrow ? SkotiqTokens.spaceMd : SkotiqTokens.spaceLg,
              vertical: SkotiqTokens.spaceMd,
            ),
            child: shouldStack
                ? _buildStackedLayout(context, colors)
                : _buildRowLayout(context, colors),
          ),
        ),
      ),
    );
  }

  Widget _buildRowLayout(BuildContext context, SkotiqColors colors) {
    // The control takes what it needs, up to its [controlFlex] share of the
    // row, and the title and description get the rest: a switch leaves the
    // description the whole row to wrap in, not half of it. The cap gives a
    // content-sized [Wrap] trailing (the Integrations plugin row's pill,
    // Configure and switch) a finite width to wrap within.
    //
    // Align pins the control to the panel's right edge, where every control
    // on the page lines up.
    return LayoutBuilder(
      builder: (context, constraints) {
        final share = (constraints.maxWidth - SkotiqTokens.space2xl) *
            controlFlex /
            (controlFlex + 1);
        return Row(
          children: [
            Expanded(child: _label(context, colors)),
            const SizedBox(width: SkotiqTokens.space2xl),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: math.max(0, share)),
              child: Align(
                alignment: Alignment.centerRight,
                widthFactor: 1,
                child: trailing,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildStackedLayout(BuildContext context, SkotiqColors colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _label(context, colors),
        const SizedBox(height: SkotiqTokens.spaceMd),
        _StackedControl(child: trailing),
      ],
    );
  }

  static bool _isWideControl(Widget control) =>
      control is SettingsTextInput ||
      control is SettingsNumberInput ||
      control is SettingsValueField ||
      control is SettingsPathInput ||
      control is SettingsDropdown ||
      control is SettingsCompactSlider ||
      control is SettingsControlBox;
}

/// Marks a control laid out under its title, where a field takes the row's
/// full width instead of its side-by-side design width.
class _StackedControl extends InheritedWidget {
  const _StackedControl({required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_StackedControl>() != null;

  @override
  bool updateShouldNotify(_StackedControl oldWidget) => false;
}

/// A hand-laid item inside a [SettingsSection] panel, for content a
/// [SettingRow] does not fit: a delivery destination with its status lines, a
/// row of buttons. It carries the item's padding and, with [icon], a leading
/// icon tile; [trailing] sits at the right edge.
class SettingsItem extends StatelessWidget {
  const SettingsItem({
    super.key,
    this.icon,
    this.iconColor,
    this.trailing,
    this.divider = false,
    required this.child,
  });

  final IconData? icon;

  /// Defaults to the secondary text color.
  final Color? iconColor;

  final Widget? trailing;

  /// Draw a hairline under the item, for a list the section does not
  /// separate itself.
  final bool divider;

  final Widget child;

  /// The style of an item's own title line.
  static TextStyle titleStyle(BuildContext context) {
    final style = SettingsFormScope.narrowOf(context)
        ? SkotiqTypography.labelSm
        : SkotiqTypography.label;
    return style.copyWith(color: SkotiqColors.of(context).textPrimary);
  }

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    final narrow = SettingsFormScope.narrowOf(context);
    final icon = this.icon;
    final trailing = this.trailing;
    final tile = narrow ? 32.0 : 36.0;

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: narrow ? 12.0 : SkotiqTokens.spaceLg,
        vertical: narrow ? 12.0 : 14.0,
      ),
      decoration: divider
          ? BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: colors.border.withValues(alpha: 0.5),
                ),
              ),
            )
          : null,
      child: icon == null
          ? child
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: tile,
                  height: tile,
                  decoration: BoxDecoration(
                    color: colors.well,
                    borderRadius: SkotiqTokens.borderRadiusMd,
                  ),
                  child: Icon(
                    icon,
                    size: narrow ? 14.0 : SkotiqTokens.iconSm,
                    color: iconColor ?? colors.textSecondary,
                  ),
                ),
                SizedBox(width: narrow ? 10 : 14),
                Expanded(child: child),
                if (trailing != null)
                  Flexible(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: trailing,
                    ),
                  ),
              ],
            ),
    );
  }
}

/// Debounced toggle for settings rows backed by [SettingRow].

///

/// Use inside [SettingRow.trailing] when the row already supplies icon, title,

/// and subtitle. Wraps [SkotiqSwitch] with a 300 ms debounce so rapid

/// toggles coalesce to the final value before persisting.

///

/// For a self-contained label + switch row (no icon column), use

/// [SkotiqSwitchRow] instead. For a bare toggle with no label (toolbar,

/// table cell), use [SkotiqSwitch] directly.
