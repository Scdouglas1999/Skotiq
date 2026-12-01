part of '../transient_alert_provider.dart';

/// Whether the Science settings name a TNS bot. TNS answers a request only
/// with the bot's id and name, and its API key from the secrets store.
bool tnsBotConfigured(ScienceSettings science) =>
    science.tnsBotId > 0 && science.tnsBotName.trim().isNotEmpty;

/// Whether this machine can query TNS: a bot in [science] and its API key in
/// [secrets].
Future<bool> tnsCredentialsReadyHere(
  ScienceSettings science,
  SecretsStore secrets,
) async =>
    tnsBotConfigured(science) && await secrets.has(SecretField.tnsApiKey);

final _tnsReadinessProvider = hostRoleProvider<Future<bool> Function()>(
  here: (ref) {
    final science = ref.watch(scienceSettingsProvider.future);
    final secrets = ref.watch(secretsStoreProvider);
    return () async => tnsCredentialsReadyHere(await science, secrets);
  },
  linked: (ref, host) => host.transients.tnsCredentialsReady,
);

/// Whether the imaging host can query TNS. A linked client asks the host;
/// the key itself never leaves it.
final tnsCredentialsReadyProvider = FutureProvider.autoDispose<bool>(
  (ref) => ref.watch(_tnsReadinessProvider)(),
);
