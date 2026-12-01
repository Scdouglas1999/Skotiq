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
  // A label match beats a keyword match of the same kind: label ranks are
  // even, keyword ranks odd. The part after "›" counts as a name of its own,
  // so "focus" names "Tonight › Focus".
  final parts = entry.label.split(' › ');
  var rank = 2 * entry.rank(query);
  for (final name in <String>[...parts.skip(1), ...entry.keywords]) {
    final keyword = 2 * CommandEntry._rankText(name, query) + 1;
    if (keyword < rank) rank = keyword;
  }
  // A screen named, or tagged, by the start of what was typed beats every
  // target, setting and action: "flats" opens the Flat wizard, not the
  // "Include flats at end" setting.
  const screenNamePrefix = 3;
  return entry.group == CommandGroup.screens && rank <= screenNamePrefix
      ? rank - screenNamePrefix - 1
      : rank;
}
