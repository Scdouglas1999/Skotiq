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
