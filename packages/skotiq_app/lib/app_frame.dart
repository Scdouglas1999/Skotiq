import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:skotiq_core/settings.dart'
    show AppSettingsState, FontSize, UiScale;
import 'package:skotiq_ui/skotiq_ui.dart';

import 'screens/shell/shell_chrome.dart' show DeviceShellLayoutScope;
import 'widgets/red_night_filter.dart' show RedNightScreen;

/// The wrappers every Skotiq `MaterialApp` puts around its navigator: this
/// device's layout facts for [ShellLayout], the red-night filter over every
/// pixel, and text editing that ends when the soft keyboard closes.
///
/// The app root and the phone's own apps (the connection screen, first-run
/// setup, the error screen) all build through it, so a root wrapper added
/// here reaches each of them.
Widget skotiqAppFrame(Widget? child) => DeviceShellLayoutScope(
      child: RedNightScreen(
        child: UnfocusOnKeyboardClose(
          child: child ?? const SizedBox.shrink(),
        ),
      ),
    );

/// The observers each of the app's navigators takes. A new list per call:
/// an observer serves one navigator.
List<NavigatorObserver> skotiqNavigatorObservers() =>
    [UnfocusTextOnPopupObserver()];

/// What every Skotiq `MaterialApp` takes from the operator's settings: the
/// theme, the language, and the text scale from Font size and UI scale.
///
/// Null [settings] (still loading) gives the defaults.
class SkotiqAppLook {
  SkotiqAppLook(AppSettingsState? settings)
      : theme = resolveSkotiqThemeData(
          themeSetting: settings?.theme ?? 'dark',
          accentColorHex: settings?.accentColor,
        ),
        locale = _localeOf(settings?.language),
        _fontScale = FontSize.fromToken(settings?.fontSize).factor,
        _uiScale = UiScale.fromToken(settings?.uiScale);

  final ThemeData theme;
  final Locale? locale;
  final double _fontScale;
  final UiScale _uiScale;

  /// [child] at the chosen text scale. Call from `MaterialApp.builder`: the
  /// automatic UI scale reads the window's pixel ratio from [context].
  Widget scaled(BuildContext context, Widget child) {
    final uiScale = _uiScaleOf(context);
    final factor = _fontScale * uiScale;
    if (factor == 1.0) return child;
    // Compose with the system TextScaler rather than replacing it so OS
    // accessibility scaling (including Android 14+ / iOS nonlinear curves)
    // stays intact.
    final mq = MediaQuery.of(context);
    return MediaQuery(
      data: mq.copyWith(
        textScaler: MultipliedTextScaler(mq.textScaler, factor),
      ),
      child: child,
    );
  }

  double _uiScaleOf(BuildContext context) {
    final chosen = _uiScale.factor;
    if (chosen != null) return chosen;
    // Auto. Linux under Wayland/X11 does not always scale Flutter for a
    // high-DPI display (pixel ratio above 1.5): DPR 2.0 -> 1.25x, 2.5 -> 1.5x,
    // 3.0 -> 1.75x.
    final devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
    if (!kIsWeb && Platform.isLinux && devicePixelRatio > 1.5) {
      final extraScale = 1.0 + (devicePixelRatio - 1.5) * 0.5;
      return extraScale.clamp(1.0, 1.75);
    }
    return 1.0;
  }

  static Locale? _localeOf(String? languageCode) {
    switch (languageCode) {
      case 'en':
        return const Locale('en');
      case 'es':
        return const Locale('es');
      default:
        return null;
    }
  }
}

/// Composes a constant multiplier over an existing [TextScaler] so OS
/// accessibility curves remain intact.
class MultipliedTextScaler extends TextScaler {
  const MultipliedTextScaler(this.base, this.factor);

  final TextScaler base;
  final double factor;

  @override
  double scale(double fontSize) => base.scale(fontSize) * factor;

  @override
  double get textScaleFactor => base.scale(1.0) * factor;

  @override
  bool operator ==(Object other) =>
      other is MultipliedTextScaler &&
      other.base == base &&
      other.factor == factor;

  @override
  int get hashCode => Object.hash(base, factor);
}
