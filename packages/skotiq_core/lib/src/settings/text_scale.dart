/// The UI scale choices. [token] is what the `ui_scale` row stores.
enum UiScale {
  /// Follows the display.
  auto('Auto', null, 'Auto'),
  small('Small (0.8x)', 0.8, 'Compact 0.8×'),
  normal('Normal (1.0x)', 1.0, 'Comfortable 1.0×'),
  large('Large (1.2x)', 1.2, 'Large 1.2×'),
  extraLarge('Extra Large (1.4x)', 1.4, 'Extra large 1.4×');

  const UiScale(this.token, this.factor, this.label);

  final String token;

  /// Null for [auto].
  final double? factor;

  final String label;

  /// The choice [token] stores; [auto] for null or a token no choice stores.
  static UiScale fromToken(String? token) {
    for (final scale in values) {
      if (scale.token == token) return scale;
    }
    return auto;
  }
}

/// The text size choices. [token] is what the `font_size` row stores and
/// what the operator reads.
enum FontSize {
  small('Small', 0.85),
  medium('Medium', 1.0),
  large('Large', 1.15);

  const FontSize(this.token, this.factor);

  final String token;
  final double factor;

  /// The choice [token] stores; [medium] for null or a token no choice
  /// stores.
  static FontSize fromToken(String? token) {
    for (final size in values) {
      if (size.token == token) return size;
    }
    return medium;
  }
}
