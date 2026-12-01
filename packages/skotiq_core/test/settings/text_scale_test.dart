import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/settings.dart';

void main() {
  test('UI scale choices read the tokens stored rows hold', () {
    expect(
      {for (final s in UiScale.values) s.token: s.factor},
      {
        'Auto': null,
        'Small (0.8x)': 0.8,
        'Normal (1.0x)': 1.0,
        'Large (1.2x)': 1.2,
        'Extra Large (1.4x)': 1.4,
      },
    );
    expect(UiScale.fromToken('Huge'), UiScale.auto);
    expect(UiScale.fromToken(null), UiScale.auto);
    expect(AppSettingDefs.uiScale.fallback, UiScale.auto.token);
  });

  test('text size choices read the tokens stored rows hold', () {
    expect(
      {for (final s in FontSize.values) s.token: s.factor},
      {'Small': 0.85, 'Medium': 1.0, 'Large': 1.15},
    );
    expect(FontSize.fromToken('Tiny'), FontSize.medium);
    expect(AppSettingDefs.fontSize.fallback, FontSize.medium.token);
  });
}
