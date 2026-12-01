import 'package:flutter/material.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

/// What a step's run STATUS says and the one color it may paint, wherever a
/// step shows it: the tree row, the ledger, the target header and the timeline.
enum NodeStatusPresentation {
  running('Running'),
  completed('Completed'),
  failed('Failed'),
  skipped('Skipped'),
  stopped('Stopped');

  const NodeStatusPresentation(this.word);

  final String word;

  /// Null for pending: a step that has not run has no status to report.
  static NodeStatusPresentation? of(NodeStatus? status) => switch (status) {
        NodeStatus.running => running,
        NodeStatus.success => completed,
        NodeStatus.failure => failed,
        NodeStatus.skipped => skipped,
        NodeStatus.cancelled => stopped,
        NodeStatus.pending || null => null,
      };

  Color color(SkotiqColors colors) => switch (this) {
        running => colors.info,
        completed => colors.success,
        failed => colors.error,
        skipped => colors.textMuted,
        stopped => colors.warning,
      };
}

/// The color a run [status] paints on a row; transparent for pending, so the
/// row does not imply a status it does not have.
Color nodeStatusColor(NodeStatus? status, SkotiqColors colors) =>
    NodeStatusPresentation.of(status)?.color(colors) ?? Colors.transparent;

/// The fill a step's run leaves as its progress mark (the bar under a ledger
/// row, a fold row's bar, its block on the minimap): brandWarm for the step
/// running now, the brand's "now" mark, then success or error once it has
/// finished. Null where the run left no mark.
Color? nodeRunMarkColor(NodeStatus? status, SkotiqColors colors) =>
    switch (status) {
      NodeStatus.running => colors.brandWarm,
      NodeStatus.success => colors.success,
      NodeStatus.failure => colors.error,
      NodeStatus.skipped || NodeStatus.cancelled || NodeStatus.pending => null,
      null => null,
    };
