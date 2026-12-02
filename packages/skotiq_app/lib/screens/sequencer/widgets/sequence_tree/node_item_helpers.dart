// ignore_for_file: invalid_use_of_protected_member
// Icon, color and accessibility helpers shared by the tree's rows.
//
// The icon / status / category lookups are FREE functions rather than methods
// on `_NodeItemState`: the ledger row is a different widget and needs the same
// three answers, and a second copy of any of them would let two rows in the
// same tree disagree about what a node looks like.
part of '../sequence_tree.dart';

extension _NodeItemHelpers on _NodeItemState {
  Color _getStatusColor() => nodeStatusColor(widget.nodeStatus, widget.colors);

  /// Build the plain-text accessibility string for the at-a-glance summary by
  /// joining each fragment's user-visible value. [EditableFragment]s expose
  /// their current [EditableFragment.displayValue]; [StaticFragment]s expose
  /// their text. Fragments are separated by a middle dot so screen readers
  /// announce a single, scannable phrase (e.g. "10 · × · 120s · Ha").
  String _summaryA11yText(List<SummaryFragment> fragments) {
    return fragments
        .map((f) => switch (f) {
              StaticFragment(text: final t) => t.trim(),
              EditableFragment(displayValue: final v) => v.trim(),
            })
        .where((s) => s.isNotEmpty)
        .join(' · ');
  }
}
