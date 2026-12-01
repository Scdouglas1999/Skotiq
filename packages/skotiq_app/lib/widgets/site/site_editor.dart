import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/models.dart' show ObserverLocation;
import 'package:skotiq_core/providers.dart';

import '../../services/site_detection.dart';
import 'place_search.dart';

/// Where an observing-site editor puts the site: the app settings (Settings >
/// Location) or the first-run wizard's draft. Typed coordinates, a detected
/// fix, an accepted estimate and a searched place all go through it.
abstract interface class SiteTarget {
  /// The site on record now, or null when there is none.
  Future<ObserverLocation?> stored();

  /// Record the supplied fields; an omitted one keeps its value.
  Future<void> store({double? latitude, double? longitude, double? elevation});
}

/// The app settings as a [SiteTarget].
class SettingsSiteTarget implements SiteTarget {
  SettingsSiteTarget(this._ref);

  final WidgetRef _ref;

  @override
  Future<ObserverLocation?> stored() async =>
      (await _ref.read(appSettingsProvider.future)).observerSite;

  @override
  Future<void> store(
          {double? latitude, double? longitude, double? elevation}) =>
      _ref.read(appSettingsProvider.notifier).updateLocation(
            latitude: latitude,
            longitude: longitude,
            elevation: elevation,
          );
}

/// The state both site editors share: the place search, and the Detect
/// lookup with its "turn Wi-Fi on" offer. Every site it finds goes to
/// [target].
class SiteEditorController extends ChangeNotifier {
  SiteEditorController({required this.target});

  final SiteTarget target;
  final PlaceSearch placeSearch = PlaceSearch();

  bool _locating = false;
  bool _wifiRadioOffersPrecision = false;
  bool _disposed = false;

  /// A Detect lookup is running.
  bool get locating => _locating;

  /// The last lookup skipped the precise Wi-Fi tier because the radio is
  /// off: the one failure the operator can fix from here.
  bool get wifiRadioOffersPrecision => _wifiRadioOffersPrecision;

  /// Detect this machine's location ([detectSite]) into [target]. Null when
  /// a lookup is already running, the operator declined, or the host
  /// changed meanwhile.
  Future<SiteDetection?> detect(
    BuildContext context,
    WidgetRef ref, {
    bool mayEnableWifiRadio = false,
  }) async {
    if (_locating) return null;
    try {
      final detection = await detectSite(
        context,
        ref,
        target: target,
        mayEnableWifiRadio: mayEnableWifiRadio,
        onLookingUp: () => _setLocating(true),
      );
      if (detection != null) {
        _wifiRadioOffersPrecision = detection.attempt.canRetryWithWifi;
        _notify();
      }
      return detection;
    } finally {
      _setLocating(false);
    }
  }

  /// Store an estimate the operator accepted ([acceptEstimatedSite]).
  Future<SiteDetected?> accept(
    BuildContext context,
    WidgetRef ref,
    SiteEstimated estimate,
  ) =>
      acceptEstimatedSite(context, ref, estimate, target: target);

  void _setLocating(bool value) {
    if (_locating == value) return;
    _locating = value;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    placeSearch.dispose();
    super.dispose();
  }
}
