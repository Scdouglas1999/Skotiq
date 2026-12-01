import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The palette's result groups, in the order they are rendered.
///
/// Order is fixed rather than ranked: an operator who has typed three letters
/// is scanning, and a list whose sections move between keystrokes cannot be
/// scanned. Within a group the order is the app's own (rail order, catalog
/// order), for the same reason.
enum CommandGroup {
  /// Sky objects from the installed catalogs; choosing one centers the sky on
  /// it in the planetarium and opens it in Framing anywhere else. Only
  /// matched objects appear.
  targets,

  /// Every rail destination, every Settings section, and the screens that have
  /// a route but no rail slot — which is what makes the palette the way those
  /// screens are reached at all.
  screens,

  /// Individual settings, from the generated `settings_search_index.g.dart`.
  /// Only matched entries appear; the unfiltered palette does not list 900
  /// rows of settings above the actions.
  settings,

  /// Things the palette DOES rather than opens.
  actions;

  String get label => switch (this) {
        CommandGroup.targets => 'Targets',
        CommandGroup.screens => 'Screens',
        CommandGroup.settings => 'Settings',
        CommandGroup.actions => 'Actions',
      };
}

/// One row in the command palette.
class CommandEntry {
  /// Stable identity, used as the widget key and for selection.
  final String id;

  final CommandGroup group;
  final IconData icon;
  final String label;

  /// Muted context on the right of the row — the settings group a setting
  /// lives in, or what an action will act on.
  final String? hint;

  /// Extra terms this entry answers to that are not in its label.
  final List<String> keywords;

  /// Whether this entry is offered at all right now. A disabled action still
  /// appears, greyed, with [disabledReason] as its hint: an action that
  /// vanishes when it cannot run leaves the operator searching for something
  /// that is not there.
  final bool enabled;
  final String? disabledReason;

  /// What the row does. Runs after the palette has closed, so a handler that
  /// pushes a route or opens a dialog is not fighting the palette's own
  /// dismissal.
  final void Function(BuildContext context, WidgetRef ref) invoke;

  /// What Shift+Enter does instead of [invoke], when the row has a second
  /// way to go; its hint names it.
  final void Function(BuildContext context, WidgetRef ref)? invokeAlternate;

  /// True for a row that moves the mount (park, slew, flip, a run). Enter
  /// never picks it while anything else matches; it runs from a click, or
  /// from Enter after the arrows chose it.
  final bool movesMount;

  const CommandEntry({
    required this.id,
    required this.group,
    required this.icon,
    required this.label,
    required this.invoke,
    this.hint,
    this.keywords = const [],
    this.enabled = true,
    this.disabledReason,
    this.invokeAlternate,
    this.movesMount = false,
  });

  /// True when [query] (already lower-cased and trimmed) matches.
  bool matches(String query) {
    if (query.isEmpty) return true;
    if (label.toLowerCase().contains(query)) return true;
    for (final keyword in keywords) {
      if (keyword.toLowerCase().contains(query)) return true;
    }
    return false;
  }

  /// How well [query] matches, for ordering WITHIN a group.
  ///
  /// A label that begins with the query as a whole word beats one that only
  /// begins with it ("polar": "Polar alignment" above "Polaris"), which beats
  /// a word-start, which beats anything else; so typing "pl" puts "Plan"
  /// above "Polar alignment" instead of leaving the order to the catalog.
  /// Lower sorts first.
  int rank(String query) => _rankText(label, query);

  static int _rankText(String text, String query) {
    if (query.isEmpty) return 0;
    final lower = text.toLowerCase();
    if (lower.startsWith(query)) {
      final next = lower.length > query.length ? lower[query.length] : ' ';
      return RegExp(r'[a-z0-9]').hasMatch(next) ? 1 : 0;
    }
    if (RegExp(r'\b' + RegExp.escape(query)).hasMatch(lower)) return 2;
    if (lower.contains(query)) return 3;
    return 4;
  }
}

/// The entry Enter runs before the arrows move: the best [CommandEntry.rank]
/// across every group, the first in display order among equals. The groups
/// keep their fixed order for scanning, but a target whose name only begins
/// with what was typed must not win Enter from a screen named by it ("polar"
/// opened Framing on Polaris, not Polar alignment), and a screen whose name
/// begins with what was typed beats every target and setting ("pl" opens
/// Plan, not the Pleiades).
int bestCommandIndex(List<CommandEntry> entries, String query) {
  var best = 0;
  var bestRank = 1 << 30;
  for (var i = 0; i < entries.length; i++) {
    final rank = _enterRank(entries[i], query);
    if (rank < bestRank) {
      best = i;
      bestRank = rank;
    }
  }
  return best;
}

int _enterRank(CommandEntry entry, String query) {
  final label = entry.rank(query);
  switch (entry.group) {
    case CommandGroup.screens:
      // The part after "›" is a name of its own: "focus" names
      // "Tonight › Focus".
      final named = [
        label,
        for (final part in entry.label.split(' › ').skip(1))
          CommandEntry._rankText(part, query),
      ].reduce((a, b) => a < b ? a : b);
      if (named <= 1) return named - 10;
      // A keyword that is the query, word for word ("flats" on the Flat
      // wizard), beats a setting or a target that is only named by it.
      final tagged = entry.keywords.any(
        (keyword) => CommandEntry._rankText(keyword, query) == 0,
      );
      return tagged ? -7 : label;
    case CommandGroup.actions:
      if (entry.movesMount) return label + 10;
      if (label <= 1) return label - 8;
      return entry.keywords.any(
        (keyword) => CommandEntry._rankText(keyword, query) == 0,
      )
          ? -6
          : label;
    case CommandGroup.targets:
    case CommandGroup.settings:
      return label;
  }
}
