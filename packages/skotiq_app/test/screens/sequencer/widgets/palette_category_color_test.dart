import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/sequencer/widgets/palette_category_color.dart';
import 'package:skotiq_core/providers.dart' show PaletteGroup;
import 'package:skotiq_ui/skotiq_ui.dart';

void main() {
  test('every palette group has a swatch of its own family', () {
    for (final colors in [SkotiqColors.dark, SkotiqColors.light]) {
      for (final group in PaletteGroup.values) {
        expect(
          nodePaletteCategoryColor(group, colors),
          isNot(colors.textSecondary),
          reason: '$group',
        );
      }
      expect(
        nodePaletteCategoryColor(PaletteGroup.flatPanel, colors),
        colors.warning,
      );
    }
  });
}
