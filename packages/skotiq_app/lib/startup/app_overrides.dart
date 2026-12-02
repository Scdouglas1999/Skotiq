import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_planetarium/skotiq_planetarium.dart'
    show skyCatalogManagerProvider, skyNowProvider;

import '../services/default_capture_directory.dart';
import 'location_sync_service.dart' show planetariumInputOverrides;
import 'go_to_altitude_ask_wiring.dart';
import 'plugin_enablement_wiring.dart';
import 'silent_guider_ask_wiring.dart';
import 'package:skotiq_core/models.dart' show AppVersionInfo;

/// The provider overrides every Skotiq process starts with, whatever its
/// role: the desktop window, the daemon and the phone app.
List<Override> appProviderOverrides(AppVersionInfo appVersion) => [
      // Throws when unset, so a build with no version cannot run update logic
      // against a made-up one.
      appVersionProvider.overrideWithValue(appVersion),
      pluginHostAppVersionOverride(appVersion.version),
      // A plugin the user disabled stays disabled across launches.
      pluginEnablementStoreOverride(),
      // The Pushover plugin sends with the notification settings' Pushover
      // credentials.
      pushoverCredentialStoreOverride(),
      // Plugin alerts go out through the app's Pushover and Discord senders.
      pluginNotificationHookOverride(),
      // A GoTo with the guider silent asks the operator on the app's window.
      moveWithSilentGuiderAskOverride(),
      // A GoTo below the horizon or the site's floor asks on the same window.
      goToAltitudeAskOverride(),
      // First-run setup starts with a capture folder made and checked.
      onboardingDefaultCaptureDirectoryProvider
          .overrideWithValue(prepareDefaultCaptureDirectory),
      // The planetarium's sky tells the app's time.
      skyNowProvider.overrideWith((ref) {
        final clock = ref.watch(clockProvider);
        return () => clock.instant;
      }),
      // The planetarium reads the app's catalog manager.
      skyCatalogManagerProvider
          .overrideWith((ref) => ref.watch(catalogManagerProvider)),
      // The planetarium's site, floor and scorer are the app's.
      ...planetariumInputOverrides(),
    ];
