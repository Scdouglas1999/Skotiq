import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Applies the mobile companion's Android fullscreen preference.
///
/// Edge-to-edge keeps the status and navigation bars visible. Flutter's
/// [SystemUiMode.leanBack] is a fullscreen mode even when every overlay is
/// passed, so it cannot represent the preference's disabled state.
///
/// Edge-to-edge only lays the app out under the bars; it never asks Android
/// to show bars an immersive mode hid. So leaving immersive first shows both
/// bars, then goes edge-to-edge.
Future<void> applyAndroidSystemUiPreference(bool immersiveSticky) async {
  if (immersiveSticky) {
    return SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }
  await SystemChrome.setEnabledSystemUIMode(
    SystemUiMode.manual,
    overlays: SystemUiOverlay.values,
  );
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
}

/// How the Android system bars show.
enum AndroidSystemBars {
  /// Both bars show; the app draws under them.
  shown,

  /// The status bar hides and the navigation bar stays.
  statusHidden,

  /// Both bars hide until a swipe from the edge.
  immersive,
}

/// The system bars for a window of [size] logical pixels.
///
/// A phone on its side (shortest side under 600, wider than tall) has about
/// 360 dp of height, and the status bar costs a tenth of it, so it hides
/// there as in a video app. The navigation bar stays: on its side it sits at
/// the side, where hiding it gains no height and costs the Back button.
/// The user's immersive [preference] hides both everywhere.
@visibleForTesting
AndroidSystemBars androidSystemBarsFor({
  required bool preference,
  required Size size,
}) {
  if (preference) return AndroidSystemBars.immersive;
  if (size.shortestSide < 600 && size.width > size.height) {
    return AndroidSystemBars.statusHidden;
  }
  return AndroidSystemBars.shown;
}

/// Applies [bars] to the Android system UI.
Future<void> applyAndroidSystemBars(AndroidSystemBars bars) async {
  switch (bars) {
    case AndroidSystemBars.immersive:
      return applyAndroidSystemUiPreference(true);
    case AndroidSystemBars.shown:
      return applyAndroidSystemUiPreference(false);
    case AndroidSystemBars.statusHidden:
      return SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.manual,
        overlays: const [SystemUiOverlay.bottom],
      );
  }
}

/// Keeps the Android system bars in step with the window: applied once now,
/// and again whenever the window turns between portrait and landscape.
class AndroidSystemUiFollower with WidgetsBindingObserver {
  AndroidSystemUiFollower({required this.preference}) {
    WidgetsBinding.instance.addObserver(this);
    _apply();
  }

  /// The user's immersive-mode preference, read once at start-up.
  final bool preference;

  AndroidSystemBars? _bars;

  @override
  void didChangeMetrics() => _apply();

  void _apply() {
    final views = WidgetsBinding.instance.platformDispatcher.views;
    if (views.isEmpty) return;
    final view = views.first;
    final size = view.physicalSize / view.devicePixelRatio;
    if (size.isEmpty) return;
    final bars = androidSystemBarsFor(preference: preference, size: size);
    if (bars == _bars) return;
    _bars = bars;
    applyAndroidSystemBars(bars);
  }
}
