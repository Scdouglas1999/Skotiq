part of '../transient_alert_provider.dart';

/// Whether the Science settings name a TNS bot. TNS answers a request only
/// with the bot's id and name, and its API key from the secrets store.
bool tnsBotConfigured(ScienceSettings science) =>
    science.tnsBotId > 0 && science.tnsBotName.trim().isNotEmpty;

/// The TNS credentials the Science settings name.
extension ScienceTnsCredentials on ScienceSettings {
  /// The bot, reporting group and data source from these settings with the
  /// bot's [apiKey]. The reporter is the TNS reporter name, or the observer
  /// name when that is empty.
  TnsCredentials tnsCredentials({required String apiKey}) => TnsCredentials(
    botId: tnsBotId,
    botName: tnsBotName,
    reportingGroupId: tnsReportingGroupId,
    dataSourceId: tnsDataSourceId,
    reporterName: tnsReporterName.isNotEmpty ? tnsReporterName : observerName,
    apiKey: apiKey,
    useSandbox: tnsUseSandbox,
  );
}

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
