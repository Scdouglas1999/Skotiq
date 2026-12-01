import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_ui/skotiq_ui.dart';
import 'package:skotiq_planetarium/skotiq_planetarium.dart';

import 'redesign/command_bar.dart' show CommandBarIconButton;

const _qualityTiers = <(RenderQuality, String, String)>[
  (RenderQuality.minimal, 'Minimal', 'Raspberry Pi / low-power'),
  (RenderQuality.performance, 'Performance', 'Low-end devices'),
  (RenderQuality.balanced, 'Balanced', 'Recommended'),
  (RenderQuality.quality, 'Quality', 'Best visuals'),
];

/// The render quality tier's name, as the Tools menu row shows it.
String renderQualityName(RenderQuality quality) =>
    _qualityTiers.firstWhere((tier) => tier.$1 == quality).$2;

/// Opens the render quality tiers below [anchor] and applies the one picked.
Future<void> pickRenderQuality(BuildContext anchor, WidgetRef ref) async {
  final current = ref.read(renderQualityProvider).quality;
  final picked = await showSkotiqMenu<RenderQuality>(anchor, [
    for (final (tier, name, use) in _qualityTiers)
      SkotiqMenuChoice(tier, name, subtitle: use, checked: tier == current),
  ]);
  if (picked != null && anchor.mounted) {
    ref.read(renderQualityProvider.notifier).setQuality(picked.$1);
  }
}

/// Opens the sky projections below [anchor] and applies the one picked.
Future<void> pickProjection(BuildContext anchor, WidgetRef ref) async {
  final current = ref.read(skyViewStateProvider).projection;
  final picked = await showSkotiqMenu<SkyProjection>(anchor, [
    for (final projection in SkyProjection.values)
      SkotiqMenuChoice(
        projection,
        ProjectionSelectorButton.projectionName(projection),
        subtitle: ProjectionSelectorButton._projectionDescription(projection),
        checked: projection == current,
      ),
  ]);
  if (picked != null && anchor.mounted) {
    ref.read(skyViewStateProvider.notifier).setProjection(picked.$1);
  }
}

/// The command bar's projection control: the current projection's glyph,
/// named with it, opening the projections.
class ProjectionSelectorButton extends ConsumerWidget {
  const ProjectionSelectorButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final projection = ref.watch(skyViewStateProvider).projection;
    return Builder(
      builder: (anchor) => CommandBarIconButton(
        icon: _projectionIcon(projection),
        tooltip: 'Projection: ${projectionName(projection)}',
        onTap: () => pickProjection(anchor, ref),
      ),
    );
  }

  static String projectionName(SkyProjection projection) {
    switch (projection) {
      case SkyProjection.stereographic:
        return 'Stereographic';
      case SkyProjection.orthographic:
        return 'Orthographic';
      case SkyProjection.azimuthalEquidistant:
        return 'Equidistant';
    }
  }

  static String _projectionDescription(SkyProjection projection) {
    switch (projection) {
      case SkyProjection.stereographic:
        return 'Conformal, preserves angles';
      case SkyProjection.orthographic:
        return 'Perspective from infinity';
      case SkyProjection.azimuthalEquidistant:
        return 'Preserves distances from center';
    }
  }

  static IconData _projectionIcon(SkyProjection projection) {
    switch (projection) {
      case SkyProjection.stereographic:
        return SkotiqIcons.globe;
      case SkyProjection.orthographic:
        return SkotiqIcons.circle;
      case SkyProjection.azimuthalEquidistant:
        return SkotiqIcons.target;
    }
  }
}
