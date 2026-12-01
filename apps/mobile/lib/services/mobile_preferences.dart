import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Mobile-only preferences persisted via SharedPreferences.
///
/// These settings are UI-shell concerns that don't belong in the cross-
/// platform desktop AppSettings model (which is mirrored to the headless
/// server).
class MobilePreferences {
  MobilePreferences(this._prefs);

  static const _kAndroidImmersiveSticky = 'mobile.androidImmersiveSticky';

  // WebRTC live-view transport toggle. When true (default),
  // the camera-tab subscribes via `NetworkBackend.subscribeLiveViewAuto`
  // which tries the WebRTC datachannel first and falls back to the WS
  // push protocol on explicit (logged) failure. When false, the tab
  // uses `subscribeLiveView` directly — useful for diagnostics on
  // networks where libwebrtc misbehaves (rare; bundled libwebrtc on
  // some Android skins has buggy ICE state machines).
  static const _kPreferWebRtcLiveView = 'mobile.preferWebRtcLiveView';

  // First-run setup is done on this phone. The wizard then never shows again,
  // even for a host that later loses its profiles, catalogs or capture folder
  // (a wiped data dir): it is a one-time introduction, and every step is also
  // in Settings.
  static const _kFirstRunCompleted = 'mobile.firstRunCompleted';

  static const _kNotifyBattery = 'mobile.notify.battery';

  final SharedPreferences _prefs;

  /// When true, hide the status bar with Android immersive-sticky mode.
  /// When false, use edge-to-edge mode so the clock and battery stay visible —
  /// astrophotographers monitor those during long sequences.
  /// Default: false.
  bool get androidImmersiveSticky =>
      _prefs.getBool(_kAndroidImmersiveSticky) ?? false;

  Future<void> setAndroidImmersiveSticky(bool value) async {
    await _prefs.setBool(_kAndroidImmersiveSticky, value);
  }

  /// prefer the WebRTC datachannel for the live-view stream.
  /// Defaults to true; when false the camera tab uses the legacy WS
  /// push (`subscribeLiveView`) directly. Persisted across launches so
  /// a user that needs the WS path on a specific network does not have
  /// to re-toggle on every app start.
  bool get preferWebRtcLiveView =>
      _prefs.getBool(_kPreferWebRtcLiveView) ?? true;

  Future<void> setPreferWebRtcLiveView(bool value) =>
      _prefs.setBool(_kPreferWebRtcLiveView, value);

  /// Low-battery warnings from this phone's own power service.
  bool get notifyBattery => _prefs.getBool(_kNotifyBattery) ?? true;
  Future<void> setNotifyBattery(bool value) =>
      _prefs.setBool(_kNotifyBattery, value);

  // First-run setup latch
  //
  // Set when the user finishes or skips first-run setup, or when the first
  // host this phone links to needs nothing. Per device, not synced to the host:
  // it records that this phone has been through setup.

  bool get firstRunCompleted => _prefs.getBool(_kFirstRunCompleted) ?? false;
  Future<void> setFirstRunCompleted(bool value) =>
      _prefs.setBool(_kFirstRunCompleted, value);
}

/// Async provider that resolves once SharedPreferences is loaded.
final mobilePreferencesProvider = FutureProvider<MobilePreferences>((
  ref,
) async {
  final prefs = await SharedPreferences.getInstance();
  return MobilePreferences(prefs);
});
