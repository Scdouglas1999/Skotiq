// The Settings search's landing: the row a search names, revealed and tinted.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:skotiq_core/settings.dart' show SettingsRowEntry;
import 'package:skotiq_ui/skotiq_ui.dart';

import '../localization/skotiq_localizations.dart';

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
  ///
  /// A row also answers for the catalog texts in [standsInFor]: rows that are
  /// not on the page right now and that this one leads to.
  static bool targets(
    BuildContext context, {
    required String title,
    String? subtitle,
    List<SettingsRowEntry> standsInFor = const [],
  }) {
    final sought = titleOf(context);
    if (sought == null) return false;
    if (sought == title || sought == subtitle) return true;
    if (standsInFor.isEmpty) return false;
    final l10n = context.l10n;
    String shown(String text, bool isKey) => isKey ? l10n.text(text) : text;
    return standsInFor.any(
      (row) =>
          sought == shown(row.title, row.titleIsKey) ||
          (row.subtitle != null &&
              sought == shown(row.subtitle!, row.subtitleIsKey)),
    );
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
    this.standsInFor = const [],
    required this.child,
  });

  final String title;
  final String? subtitle;

  /// Catalog texts a search for which lands here: see
  /// [SettingRow.standsInFor].
  final List<SettingsRowEntry> standsInFor;

  final Widget child;

  @override
  Widget build(BuildContext context) => SettingsHighlightedRow(
        active: SettingsRowHighlight.targets(
          context,
          title: title,
          subtitle: subtitle,
          standsInFor: standsInFor,
        ),
        child: child,
      );
}

/// Scrolls its row into view and tints it while it is the search target.
class SettingsHighlightedRow extends StatefulWidget {
  const SettingsHighlightedRow({
    super.key,
    required this.active,
    required this.child,
  });

  final bool active;
  final Widget child;

  @override
  State<SettingsHighlightedRow> createState() => _SettingsHighlightedRowState();
}

class _SettingsHighlightedRowState extends State<SettingsHighlightedRow> {
  @override
  void initState() {
    super.initState();
    if (widget.active) _reveal();
  }

  @override
  void didUpdateWidget(covariant SettingsHighlightedRow oldWidget) {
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
