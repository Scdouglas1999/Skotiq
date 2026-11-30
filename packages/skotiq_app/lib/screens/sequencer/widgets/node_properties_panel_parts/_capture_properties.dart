part of '../node_properties_panel.dart';

class _DitherProperties extends ConsumerWidget {
  final SkotiqColors colors;
  final DitherNode node;

  const _DitherProperties({required this.colors, required this.node});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Dither settings',
          style: SkotiqTypography.h6.copyWith(color: colors.textPrimary),
        ),
        const SizedBox(height: 12),
        NodePropertyField(
          colors: colors,
          label: 'Dither amount',
          child: NodeNumberInput(
            colors: colors,
            value: node.pixels,
            suffix: 'px',
            min: NodeFieldLimits.ditherPixels.min,
            max: NodeFieldLimits.ditherPixels.max,
            decimals: 1,
            onChanged: (value) {
              ref.read(currentSequenceProvider.notifier).updateNode(
                    node.copyWith(pixels: value),
                  );
              ref.read(sequencerDefaultsProvider.notifier).updateDitherDefaults(
                    pixels: value,
                  );
            },
          ),
        ),
        NodePropertyField(
          colors: colors,
          label: 'Settle time',
          child: NodeNumberInput(
            colors: colors,
            value: node.settleTime,
            suffix: 's',
            min: NodeFieldLimits.settleSecs.min,
            max: NodeFieldLimits.settleSecs.max,
            decimals: 0,
            onChanged: (value) {
              ref.read(currentSequenceProvider.notifier).updateNode(
                    node.copyWith(settleTime: value),
                  );
              ref.read(sequencerDefaultsProvider.notifier).updateDitherDefaults(
                    settleTime: value,
                  );
            },
          ),
        ),
        NodePropertyField(
          colors: colors,
          label: 'Settle threshold',
          child: NodeNumberInput(
            colors: colors,
            value: node.settlePixels,
            suffix: 'px',
            min: NodeFieldLimits.settlePixels.min,
            max: NodeFieldLimits.settlePixels.max,
            decimals: 1,
            onChanged: (value) {
              ref.read(currentSequenceProvider.notifier).updateNode(
                    node.copyWith(settlePixels: value),
                  );
            },
          ),
        ),
        NodePropertyField(
          colors: colors,
          label: 'Settle timeout',
          child: NodeNumberInput(
            colors: colors,
            value: node.settleTimeout,
            suffix: 's',
            min: NodeFieldLimits.settleTimeoutSecs.min,
            max: NodeFieldLimits.settleTimeoutSecs.max,
            decimals: 0,
            onChanged: (value) {
              ref.read(currentSequenceProvider.notifier).updateNode(
                    node.copyWith(settleTimeout: value),
                  );
              ref.read(sequencerDefaultsProvider.notifier).updateDitherDefaults(
                    settleTimeout: value,
                  );
            },
          ),
        ),
        NodePropertyField(
          colors: colors,
          label: 'RA only',
          child: NodeToggleSwitch(
            label: 'RA only',
            colors: colors,
            value: node.raOnly,
            onChanged: (value) {
              ref.read(currentSequenceProvider.notifier).updateNode(
                    node.copyWith(raOnly: value),
                  );
              ref.read(sequencerDefaultsProvider.notifier).updateDitherDefaults(
                    raOnly: value,
                  );
            },
          ),
        ),
        NodePropertyField(
          colors: colors,
          label: 'Pattern',
          child: NodeDropdown<DitherPattern>(
            colors: colors,
            value: node.pattern,
            items: const [DitherPattern.random, DitherPattern.grid],
            labelBuilder: (p) => switch (p) {
              DitherPattern.random => 'Random (classic)',
              DitherPattern.grid => 'Grid (systematic NxN)',
            },
            onChanged: (newPattern) {
              ref.read(currentSequenceProvider.notifier).updateNode(
                    node.copyWith(pattern: newPattern),
                  );
            },
          ),
        ),
        if (node.pattern == DitherPattern.grid)
          NodePropertyField(
            colors: colors,
            label: 'Grid size (N)',
            child: NodeNumberInput(
              colors: colors,
              value: node.gridSize.toDouble(),
              min: NodeFieldLimits.ditherGridSize.min,
              max: NodeFieldLimits.ditherGridSize.max,
              suffix: 'x N',
              onChanged: (value) {
                final n = value.round().clamp(2, 9);
                ref.read(currentSequenceProvider.notifier).updateNode(
                      node.copyWith(gridSize: n),
                    );
              },
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            node.pattern == DitherPattern.grid
                ? 'Walks a ${node.gridSize}x${node.gridSize} grid. Visits ${node.gridSize * node.gridSize} positions before cycling. Best for uniform sky coverage.'
                : 'Random offsets each dither. Best for averaging out fixed-pattern noise; classic choice.',
            style: TextStyle(
              fontSize: SkotiqTypography.fontSize11,
              color: colors.textMuted,
              fontStyle: FontStyle.italic,
            ),
          ),
        ),
      ],
    );
  }
}
