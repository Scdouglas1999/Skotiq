import 'package:flutter/material.dart';
import 'package:skotiq_core/providers.dart' show PaletteGroup;
import 'package:skotiq_ui/skotiq_ui.dart';

/// The swatch color of a palette group.
Color nodePaletteCategoryColor(PaletteGroup group, SkotiqColors colors) =>
    switch (group) {
      PaletteGroup.target => colors.warning,
      PaletteGroup.imaging => colors.primary,
      PaletteGroup.mount => colors.info,
      PaletteGroup.focus => colors.accent,
      // Camera shares the imaging family but gets the dedicated success token
      // so the legend swatch is distinguishable from Imaging.
      PaletteGroup.camera => colors.success,
      PaletteGroup.logic => colors.accent,
      PaletteGroup.timing => colors.warning,
      PaletteGroup.utilities => colors.textMuted,
      PaletteGroup.flatPanel => colors.textSecondary,
      PaletteGroup.dome => colors.info,
      PaletteGroup.guiding => colors.primary,
      PaletteGroup.science => colors.accent,
      PaletteGroup.plugins => colors.accent,
    };
