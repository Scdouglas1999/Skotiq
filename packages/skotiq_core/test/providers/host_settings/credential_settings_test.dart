// A linked client changes the host's settings, but not the ones the settings
// catalog keeps for admin links. The host decides that per row from these
// declarations.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/models/notification/notification_categories.dart';
import 'package:skotiq_core/src/providers/host_settings/credential_settings.dart';
import 'package:skotiq_core/src/providers/host_settings/settings_key_scope.dart';
import 'package:skotiq_core/src/providers/settings_provider.dart'
    show AppSettingsNotifier;
import 'package:skotiq_core/src/settings/setting.dart';
import 'package:skotiq_core/src/models/sync/sync_models.dart';

void main() {
  test('the Discord and Pushover rows from before notification routing stay '
      'on the computer that holds them', () {
    for (final key in const [
      'discord_webhook',
      'pushover_key',
      'pushover_user',
    ]) {
      expect(isDeviceLocalSettingKey(key), isTrue, reason: key);
      expect(adminOnlyRow(key), isNull, reason: key);
    }
  });

  test('every notification server, the cloud backup target and the Home '
      'Assistant row say where the host sends a credential', () {
    for (final key in [
      for (final kind in NotificationTransportKind.values)
        'notification_transport_${kind.name}',
      SyncSettingsKeys.serverUrl,
      SyncSettingsKeys.username,
      SyncSettingsKeys.s3Endpoint,
      SyncSettingsKeys.s3AccessKey,
      'home_assistant_discovery',
    ]) {
      expect(adminOnlyRow(key), AdminOnly.credentialTarget, reason: key);
    }
  });

  test('the rows that decide which programs the host runs are declared', () {
    for (final key in const [
      'astap_path',
      'astrometry_path',
      'phd2_path',
      'plugin_enablement',
    ]) {
      expect(adminOnlyRow(key), AdminOnly.hostProgram, reason: key);
    }
  });

  test('the host\'s backups, its catalog source and how it is reached stay '
      'with admin links', () {
    for (final key in const [
      'backup.directory',
      'autosave.backup_enabled',
      'autosave.backup_interval_hours',
      'autosave.max_backups',
      'autosave.last_backup_at',
      'catalog_base_url',
      'web_server_enabled',
      'web_server_port',
    ]) {
      expect(adminOnlyRow(key), AdminOnly.administration, reason: key);
    }
  });

  // The catalog source travels in the key/value store, not this document.
  test('the typed settings document names the same fields', () {
    expect(AppSettingsNotifier.adminOnlyWireFields, {
      'astapPath': AdminOnly.hostProgram,
      'astrometryPath': AdminOnly.hostProgram,
      'phd2Path': AdminOnly.hostProgram,
      'webServerEnabled': AdminOnly.administration,
      'webServerPort': AdminOnly.administration,
    });
  });

  test('ordinary settings a user changes mid-session are not', () {
    for (final key in const [
      'image_output_path',
      'observer_latitude',
      'dither_enabled',
      'phd2_host',
      'sequencer_dither_pixels',
      'notification_routing_matrix',
      'autosave.sequence_enabled',
      'autosave.sequence_interval_minutes',
      'a_row_declared_nowhere',
    ]) {
      expect(adminOnlyRow(key), isNull, reason: key);
    }
  });
}
