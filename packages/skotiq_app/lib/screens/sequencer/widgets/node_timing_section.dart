import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_astro/format.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

/// Whether [node]'s editor shows a timing section ([NodeKind.timed]).
bool hasMeaningfulDuration(SequenceNode node) => node.kind.timed;

class NodeTimingSection extends ConsumerWidget {
  final SkotiqColors colors;
  final SequenceNode node;

  const NodeTimingSection({
    super.key,
    required this.colors,
    required this.node,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sequence = ref.watch(currentSequenceProvider);
    if (sequence == null) return const SizedBox.shrink();

    // The node's time, the whole run's and the inputs that set them, all
    // from the plan's one estimate.
    final plan = ref.watch(currentPlanTimingProvider);
    final nodeTiming = plan?.of(node.id);
    final totalDuration = plan?.total ?? Duration.zero;
    final durationDetails =
        ref.watch(planTimerProvider).estimator.breakdown(node);

    if (nodeTiming == null && durationDetails == null) {
      return const SizedBox.shrink();
    }

    final duration = nodeTiming?.duration ?? Duration.zero;
    final percentage = totalDuration.inSeconds > 0
        ? (duration.inSeconds / totalDuration.inSeconds * 100)
        : 0.0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Hairline, eyebrow, readouts (06 §Sequencer).
        Container(height: 1, color: colors.border),
        const SizedBox(height: SkotiqTokens.spaceMd),
        Text(
          'ESTIMATE',
          style: SkotiqTypography.eyebrow.copyWith(color: colors.textMuted),
        ),
        const SizedBox(height: SkotiqTokens.spaceSm),
        ReadoutRow(
          gap: SkotiqTokens.space2xl,
          children: <Readout>[
            Readout(
              value: DurationFormat.of(duration, style: DurationStyle.short),
              label: 'Duration',
            ),
            if (totalDuration.inSeconds > 0 && percentage > 0.1)
              Readout(
                value: percentage.toStringAsFixed(1),
                unit: '%',
                label: 'Of total',
              ),
          ],
        ),
        if (durationDetails != null) ...[
          const SizedBox(height: SkotiqTokens.spaceMd),
          KeyValueList(
            rows: <(String, String)>[
              for (final input in durationDetails) (input.label, input.value),
            ],
          ),
        ],
        const SizedBox(height: SkotiqTokens.spaceLg),
      ],
    );
  }
}
