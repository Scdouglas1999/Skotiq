import 'skotiq_slider_style.dart';
import 'skotiq_control_styles.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../components/skotiq_switch_style.dart';
import '../layout/adaptive_modal.dart' show SkotiqSheet;
import 'package:skotiq_design/skotiq_design.dart';

/// App-specific theme modes including red night for astronomy.
enum AppThemeMode {
  dark,

  light,

  /// Red night vision theme - preserves dark-adapted eyes
  redNight,

  /// Follow system setting (maps to light/dark only)
  system,
}

/// The accent swatches Settings › Appearance offers, PER THEME.
///
/// A dark-safe accent is not light-safe. The dark set's #6EB3EC measures 8.1:1
/// as link text on the dark canvas and 2.4:1 on white, so one shared row of
/// swatches would hand half of them to a theme that cannot read them.
/// `docs/design/overhaul/tools/check_tokens.py` validates every entry twice —
/// as a FILL under the ink [SkotiqColors] would pick for it, and as link
/// TEXT on that theme's `background` and `surface` — and every value below
/// clears 4.5:1 on both counts.
///
/// Red night returns an empty list on purpose: its palette is fixed by the
/// wavelength rule, so the picker is hidden rather than filled with colors
/// that would undo the mode.
abstract final class AppearanceAccents {
  AppearanceAccents._();

  /// Ink 5.83–9.23:1, as link text 5.83–8.68:1 on the dark canvas.
  /// Red leads; existing accent choices remain available.
  static const List<Color> dark = <Color>[
    Color(0xFFE86A6A),
    Color(0xFFA48CF2),
    Color(0xFF6EB3EC),
    Color(0xFF43B67A),
    Color(0xFFE0A53E),
    Color(0xFFE77FB3),
    Color(0xFF4FC3C8),
  ];

  /// The same seven hues taken down to where white ink and a white ground both
  /// work: ink 5.46–5.75:1, as link text 5.00–5.27:1.
  static const List<Color> light = <Color>[
    Color(0xFFBC3838),
    Color(0xFF6A4FD1),
    Color(0xFF256F9E),
    Color(0xFF277549),
    Color(0xFF8F5D14),
    Color(0xFFB03A7A),
    Color(0xFF1B7278),
  ];

  /// Swatches for [mode]. Empty means "hide the picker".
  static List<Color> forTheme(AppThemeMode mode) {
    switch (mode) {
      case AppThemeMode.dark:
        return dark;
      case AppThemeMode.light:
        return light;
      case AppThemeMode.redNight:
        return const <Color>[];
      case AppThemeMode.system:
        // The system row follows the platform brightness at paint time; the
        // caller resolves that before asking. Dark is the app's default.
        return dark;
    }
  }
}

/// Parse a hex accent color (`#RRGGBB` or `RRGGBB`). Returns null if invalid.
Color? parseSkotiqAccentColor(String? hexColor) {
  if (hexColor == null || hexColor.isEmpty) return null;
  try {
    final hex = hexColor.replaceFirst('#', '');
    if (hex.length != 6) return null;
    return Color(int.parse('0xFF$hex'));
  } catch (_) {
    return null;
  }
}

/// Resolve persisted settings (`dark` | `light` | `redNight`) to [ThemeData].
///
/// Shared by desktop [MaterialApp.router], mobile connection UI, and tests so
/// accent + red-night modes stay consistent across entry points.
ThemeData resolveSkotiqThemeData({
  required String themeSetting,
  String? accentColorHex,
}) {
  if (themeSetting == 'redNight') {
    return SkotiqTheme.redNight;
  }

  final accentColor = parseSkotiqAccentColor(accentColorHex);
  // The palette's own primary is the DEFAULT, not a custom accent: it gets
  // the designed palette — its hover step, its ink pick, its link fallback —
  // rather than a `withAccent` derivation whose values only approximate it.
  final designedPrimary = themeSetting == 'light'
      ? SkotiqColors.light.primary
      : SkotiqColors.dark.primary;
  if (accentColor == null ||
      accentColor.toARGB32() == designedPrimary.toARGB32()) {
    switch (themeSetting) {
      case 'light':
        return SkotiqTheme.light;
      case 'dark':
      default:
        return SkotiqTheme.dark;
    }
  }

  switch (themeSetting) {
    case 'light':
      return SkotiqTheme.lightWithAccent(accentColor);
    case 'dark':
    default:
      return SkotiqTheme.darkWithAccent(accentColor);
  }
}

/// Status bar / navigation bar colors aligned with [SkotiqColors.surface].
SystemUiOverlayStyle systemUiOverlayStyleFor(ThemeData theme) {
  final colors = theme.extension<SkotiqColors>();
  final isDark = theme.brightness == Brightness.dark;
  final base = isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark;
  final surface = colors?.surface ?? theme.colorScheme.surface;
  return base.copyWith(
    statusBarColor: surface,
    systemNavigationBarColor: surface,
    systemNavigationBarIconBrightness: isDark
        ? Brightness.light
        : Brightness.dark,
  );
}

/// Assembles Flutter [ThemeData] from [SkotiqColors], [SkotiqTokens],
/// and [SkotiqTypography] for dark, light, and red-night modes.
class SkotiqTheme {
  SkotiqTheme._();

  /// Built once. `resolveSkotiqThemeData` runs inside the root widget's
  /// `build()`, so a getter here re-derives a `ColorScheme`, a full `TextTheme`
  /// and ~30 sub-themes on every root rebuild only to have `ThemeData.==`
  /// discard the result. The inputs are compile-time constants.
  static final ThemeData dark = _buildTheme(SkotiqColors.dark, Brightness.dark);

  static final ThemeData light = _buildTheme(
    SkotiqColors.light,
    Brightness.light,
  );

  /// Red night vision theme - uses only red wavelengths for dark adaptation
  static final ThemeData redNight = _buildTheme(
    SkotiqColors.redNight,
    Brightness.dark,
  );

  /// Accent themes are cached one deep per brightness: a user has exactly one
  /// accent at a time, so a single slot absorbs the whole per-frame call rate
  /// and never grows.
  static Color? _darkAccentKey;
  static ThemeData? _darkAccentTheme;
  static Color? _lightAccentKey;
  static ThemeData? _lightAccentTheme;

  /// Generate a dark theme with custom accent color
  static ThemeData darkWithAccent(Color accentColor) {
    final cached = _darkAccentTheme;
    if (cached != null && _darkAccentKey == accentColor) return cached;
    final theme = _buildTheme(
      SkotiqColors.darkWithAccent(accentColor),
      Brightness.dark,
    );
    _darkAccentKey = accentColor;
    _darkAccentTheme = theme;
    return theme;
  }

  /// Generate a light theme with custom accent color
  static ThemeData lightWithAccent(Color accentColor) {
    final cached = _lightAccentTheme;
    if (cached != null && _lightAccentKey == accentColor) return cached;
    final theme = _buildTheme(
      SkotiqColors.lightWithAccent(accentColor),
      Brightness.light,
    );
    _lightAccentKey = accentColor;
    _lightAccentTheme = theme;
    return theme;
  }

  static final _imageSurfaceThemes = Expando<ThemeData>();

  static ThemeData imageSurface(ThemeData parent) {
    final colors = parent.extension<SkotiqColors>() ?? SkotiqColors.dark;
    if (parent.brightness == Brightness.dark) return parent;
    final cached = _imageSurfaceThemes[parent];
    if (cached != null) return cached;
    final imageColors = colors.onImage;
    final imageTheme = _buildTheme(imageColors, Brightness.dark);
    final result = imageTheme.copyWith(
      extensions: [
        ...parent.extensions.values.where((e) => e is! SkotiqColors),
        imageColors,
      ],
    );
    _imageSurfaceThemes[parent] = result;
    return result;
  }

  static bool get _touchPlatform => switch (defaultTargetPlatform) {
    TargetPlatform.android ||
    TargetPlatform.iOS ||
    TargetPlatform.fuchsia => true,
    TargetPlatform.linux ||
    TargetPlatform.macOS ||
    TargetPlatform.windows => false,
  };

  static ThemeData _buildTheme(SkotiqColors colors, Brightness brightness) {
    final onPrimary = colors.onPrimary;
    final textTheme = SkotiqTypography.textTheme(colors);
    final shape = RoundedRectangleBorder(
      borderRadius: SkotiqTokens.borderRadiusMd,
    );
    // A raw Material button left in the app takes the medium SkotiqButton's
    // radius and padding, and on a pointer platform its height, with the
    // density pinned so the floor is the token. A touch platform keeps
    // Material's touch sizing.
    final buttonShape = RoundedRectangleBorder(
      borderRadius: SkotiqTokens.borderRadiusButton,
    );
    final buttonMinimum = _touchPlatform
        ? null
        : const Size(SkotiqTokens.buttonHeight, SkotiqTokens.buttonHeight);
    final buttonDensity = _touchPlatform ? null : VisualDensity.standard;
    const buttonPadding = EdgeInsets.symmetric(
      horizontal: SkotiqTokens.buttonPaddingMd,
    );

    final colorScheme =
        ColorScheme.fromSeed(
          seedColor: colors.primary,
          brightness: brightness,
        ).copyWith(
          primary: colors.primary,
          onPrimary: onPrimary,
          primaryContainer: colors.primary.withValues(alpha: 0.16),
          onPrimaryContainer: colors.link,
          secondary: colors.accent,
          onSecondary: colors.inkOn(colors.accent),
          secondaryContainer: colors.surfaceHover,
          onSecondaryContainer: colors.textPrimary,
          tertiary: colors.primary,
          onTertiary: onPrimary,
          tertiaryContainer: colors.surfaceHover,
          onTertiaryContainer: colors.textPrimary,
          surface: colors.surface,
          onSurface: colors.textPrimary,
          onSurfaceVariant: colors.textSecondary,
          error: colors.error,
          onError: colors.inkOn(colors.error),
          outline: colors.border,
          outlineVariant: colors.borderHighlight,
          surfaceContainerLowest: colors.well,
          surfaceContainerLow: colors.surface,
          surfaceContainer: colors.surfaceElevated,
          surfaceContainerHigh: colors.surfaceOverlay,
          surfaceContainerHighest: colors.surfaceElevated,
          surfaceBright: colors.surfaceOverlay,
          surfaceDim: colors.well,
          inverseSurface: colors.textPrimary,
          onInverseSurface: colors.background,
          inversePrimary: colors.primary,
          errorContainer: colors.error.withValues(alpha: 0.16),
          onErrorContainer: colors.error,
          primaryFixed: colors.primary,
          primaryFixedDim: colors.accent,
          onPrimaryFixed: onPrimary,
          onPrimaryFixedVariant: onPrimary,
          secondaryFixed: colors.accent,
          secondaryFixedDim: colors.primary,
          onSecondaryFixed: onPrimary,
          onSecondaryFixedVariant: onPrimary,
          tertiaryFixed: colors.primary,
          tertiaryFixedDim: colors.accent,
          onTertiaryFixed: onPrimary,
          onTertiaryFixedVariant: onPrimary,
          surfaceTint: Colors.transparent,
        );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      fontFamily: SkotiqTypography.fontFamily,
      scaffoldBackgroundColor: colors.background,
      canvasColor: colors.background,
      disabledColor: colors.textMuted.withValues(
        alpha: SkotiqTokens.opacityDisabled,
      ),
      unselectedWidgetColor: colors.textMuted,
      splashColor: colors.primary.withValues(alpha: 0.08),
      highlightColor: colors.primary.withValues(alpha: 0.06),
      hoverColor: colors.surfaceHover,
      focusColor: colors.primary.withValues(alpha: 0.35),
      dividerColor: colors.border,
      colorScheme: colorScheme,
      textTheme: textTheme,
      primaryTextTheme: textTheme,
      iconTheme: IconThemeData(
        color: colors.textSecondary,
        size: SkotiqTokens.iconMd,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: colors.surface,
        foregroundColor: colors.textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        systemOverlayStyle: systemUiOverlayStyleFor(
          ThemeData(brightness: brightness, extensions: [colors]),
        ),
        titleTextStyle: SkotiqTypography.h4.copyWith(color: colors.textPrimary),
      ),
      cardTheme: CardThemeData(
        color: colors.surfaceAlt,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        shape: shape.copyWith(
          side: BorderSide(color: colors.border.withValues(alpha: 0.7)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: colors.surfaceElevated,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        alignment: Alignment.center,
        shape: shape.copyWith(side: BorderSide(color: colors.border)),
        titleTextStyle: SkotiqTypography.h4.copyWith(color: colors.textPrimary),
        contentTextStyle: SkotiqTypography.body.copyWith(
          color: colors.textPrimary,
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colors.surfaceAlt,
        // Flutter's default for helperMaxLines is null, which means a helper
        // that overflows the field width is ELLIPSIZED rather than wrapped.
        // Our helpers are sentences that explain a choice ("Broadcast only
        // keeps memory clean; Record also writes JPEG snapshots to disk"), and
        // the half that names the alternative is exactly the half that got
        // cut. Every field carrying one lives in a scrolling panel or dialog,
        // so letting them wrap costs nothing.
        helperMaxLines: 4,
        border: OutlineInputBorder(
          borderRadius: SkotiqTokens.borderRadiusMd,
          borderSide: BorderSide(color: colors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: SkotiqTokens.borderRadiusMd,
          borderSide: BorderSide(color: colors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: SkotiqTokens.borderRadiusMd,
          borderSide: BorderSide(color: colors.primary, width: 2),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: SkotiqTokens.borderRadiusMd,
          borderSide: BorderSide(color: colors.error),
        ),
        contentPadding: SkotiqTokens.inputPadding,
        hintStyle: SkotiqTypography.body.copyWith(color: colors.textMuted),
        labelStyle: SkotiqTypography.label.copyWith(
          color: colors.textSecondary,
        ),
      ),
      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return colors.surfaceAlt;
          }
          if (states.contains(WidgetState.selected)) {
            return colors.primary;
          }
          return Colors.transparent;
        }),
        checkColor: WidgetStateProperty.all(onPrimary),
        side: BorderSide(color: colors.border, width: 2),
        shape: RoundedRectangleBorder(
          borderRadius: SkotiqTokens.borderRadiusXs,
        ),
      ),
      sliderTheme: SkotiqSliderStyle.theme(colors),
      // Fallback for Material `Switch` only — prefer [SkotiqSwitch].
      switchTheme: SkotiqSwitchStyle.switchThemeData(colors, onPrimary),
      iconButtonTheme: IconButtonThemeData(
        style:
            IconButton.styleFrom(
              foregroundColor: colors.textSecondary,
              disabledForegroundColor: colors.textMuted,
              hoverColor: Colors.transparent,
              focusColor: colors.primary.withValues(alpha: 0.16),
              highlightColor: colors.primary.withValues(alpha: 0.12),
              shape: buttonShape,
              iconSize: SkotiqTokens.iconGlyphMd,
              visualDensity: buttonDensity,
              padding: _touchPlatform ? null : EdgeInsets.zero,
              minimumSize: const Size.square(SkotiqTokens.iconButtonSize),
            ).copyWith(
              foregroundColor: WidgetStateProperty.resolveWith(
                (states) => SkotiqControlStyles.iconForeground(colors, states),
              ),
              backgroundColor: WidgetStateProperty.resolveWith(
                (states) => SkotiqControlStyles.iconFill(colors, states),
              ),
            ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) => SkotiqControlStyles.segmentFill(colors, states),
          ),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) => SkotiqControlStyles.segmentForeground(colors, states),
          ),
          side: WidgetStateProperty.resolveWith(
            (states) =>
                switch (SkotiqControlStyles.segmentOutline(colors, states)) {
                  final outline? => BorderSide(color: outline),
                  null => BorderSide.none,
                },
          ),
          shape: WidgetStatePropertyAll(shape),
          textStyle: const WidgetStatePropertyAll(SkotiqTypography.buttonSm),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: colors.surface,
        selectedColor: colors.primary.withValues(alpha: 0.16),
        disabledColor: colors.surface,
        checkmarkColor: colors.primary,
        deleteIconColor: colors.textSecondary,
        labelStyle: SkotiqTypography.label.copyWith(color: colors.textPrimary),
        shape: RoundedRectangleBorder(
          borderRadius: SkotiqTokens.borderRadiusXs,
        ),
        side: BorderSide(color: colors.border),
      ),
      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) return colors.textMuted;
          return states.contains(WidgetState.selected)
              ? colors.primary
              : colors.textSecondary;
        }),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: colors.primary,
        linearTrackColor: colors.border,
        circularTrackColor: colors.border,
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: colors.primary,
          foregroundColor: onPrimary,
          disabledBackgroundColor: colors.surfaceAlt,
          disabledForegroundColor: colors.textMuted,
          elevation: 0,
          shadowColor: Colors.transparent,
          padding: buttonPadding,
          minimumSize: buttonMinimum,
          visualDensity: buttonDensity,
          textStyle: SkotiqTypography.button,
          shape: buttonShape,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: colors.primary,
          foregroundColor: onPrimary,
          disabledBackgroundColor: colors.surfaceAlt,
          disabledForegroundColor: colors.textMuted,
          elevation: 0,
          shadowColor: Colors.transparent,
          padding: buttonPadding,
          minimumSize: buttonMinimum,
          visualDensity: buttonDensity,
          textStyle: SkotiqTypography.button,
          shape: buttonShape,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: colors.textPrimary,
          disabledForegroundColor: colors.textMuted,
          side: BorderSide(color: colors.border),
          padding: buttonPadding,
          minimumSize: buttonMinimum,
          visualDensity: buttonDensity,
          textStyle: SkotiqTypography.button,
          shape: buttonShape,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: colors.primary,
          disabledForegroundColor: colors.textMuted,
          padding: buttonPadding,
          minimumSize: buttonMinimum,
          visualDensity: buttonDensity,
          textStyle: SkotiqTypography.button,
          shape: buttonShape,
        ),
      ),
      dividerTheme: DividerThemeData(
        color: colors.border,
        thickness: 1,
        space: 1,
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: colors.surfaceElevated,
          borderRadius: SkotiqTokens.borderRadiusSm,
          border: Border.all(color: colors.border),
        ),
        textStyle: SkotiqTypography.caption.copyWith(color: colors.textPrimary),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: colors.surfaceElevated,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        shape: shape.copyWith(side: BorderSide(color: colors.border)),
        textStyle: SkotiqTypography.body.copyWith(color: colors.textPrimary),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: colors.surfaceElevated,
        contentTextStyle: SkotiqTypography.body.copyWith(
          color: colors.textPrimary,
        ),
        shape: shape.copyWith(side: BorderSide(color: colors.border)),
        behavior: SnackBarBehavior.floating,
        elevation: 0,
      ),
      // The same look as showSkotiqSheet, so a plain showModalBottomSheet
      // matches it.
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: colors.surface,
        modalBackgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        modalElevation: 0,
        modalBarrierColor: SkotiqSheet.scrimColor,
        shape: SkotiqSheet.shape(colors),
        clipBehavior: Clip.antiAlias,
        constraints: SkotiqSheet.constraints,
        dragHandleColor: colors.border,
        dragHandleSize: SkotiqSheet.handleSize,
      ),
      extensions: [colors],
    );
  }
}

/// Shared theme for controls drawn over dark astronomical images.
class SkotiqImageSurface extends StatelessWidget {
  const SkotiqImageSurface({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      Theme(data: SkotiqTheme.imageSurface(Theme.of(context)), child: child);
}
