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

/// Whether the system bars hide for a window of [size] logical pixels.
///
/// A phone on its side (shortest side under 600, wider than tall) has about
/// 360 dp of height, and the status bar costs a tenth of it, so the bars hide
/// there as in a video app; a swipe from the edge brings them back. Elsewhere
/// the user's [preference] decides.
@visibleForTesting
bool androidSystemBarsHidden({required bool preference, required Size size}) {
  if (preference) return true;
  return size.shortestSide < 600 && size.width > size.height;
}

/// Keeps the Android system UI mode in step with the window: applied once
/// now, and again whenever the window turns between portrait and landscape.
class AndroidSystemUiFollower with WidgetsBindingObserver {
  AndroidSystemUiFollower({required this.preference}) {
    final binding = WidgetsBinding.instance;
    binding.addObserver(this);
    _apply();
  }

  /// The user's immersive-mode preference.
  final bool preference;

  bool? _hidden;

  @override
  void didChangeMetrics() => _apply();

  void _apply() {
    final views = WidgetsBinding.instance.platformDispatcher.views;
    if (views.isEmpty) return;
    final view = views.first;
    final size = view.physicalSize / view.devicePixelRatio;
    if (size.isEmpty) return;
    final hidden = androidSystemBarsHidden(preference: preference, size: size);
    if (hidden == _hidden) return;
    _hidden = hidden;
    applyAndroidSystemUiPreference(hidden);
  }
}
