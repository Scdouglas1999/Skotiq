/// A destination's `delivery_targets.config_json`, by transport kind.
///
/// One type per kind names its keys, so the transports, the settings editor
/// and the status line read and write the same fields. Every key the row
/// carries is kept through an edit, including ones this version does not
/// render (the SSH pin, `digestCommand`, `minFreeBytes`).
///
/// Two read policies: the settings page reads leniently ([String] fields read
/// as empty when absent or not text), and each transport refuses a field it
/// cannot use with a [DeliveryFailure] from [values].
library;

import 'dart:convert';

import '../../models/darkroom/delivery.dart';
import '../../utils/file_name_component.dart';
import 'delivery_failure.dart';
import 'delivery_naming.dart';

/// The `config_json` keys.
abstract final class DeliveryConfigKey {
  static const path = 'path';
  static const minFreeBytes = 'minFreeBytes';
  static const host = 'host';
  static const port = 'port';
  static const user = 'user';
  static const remoteDir = 'remoteDir';
  static const authMethod = 'authMethod';
  static const hostKeyFingerprint = 'hostKeyFingerprint';
  static const hostKey = 'hostKey';
  static const digestCommand = 'digestCommand';
  static const peerId = 'peerId';
  static const rigId = kDeliveryRigIdKey;
}

/// The SSH port a destination without one uses.
const int kDefaultSftpPort = 22;

sealed class DeliveryDestinationConfig {
  DeliveryDestinationConfig._(Map<String, Object?> values)
    : values = Map.unmodifiable(values);

  /// The stored config for a destination of [kind].
  factory DeliveryDestinationConfig(
    ArtifactDestinationKind kind,
    Map<String, Object?> values,
  ) => switch (kind) {
    ArtifactDestinationKind.watchedFolder => WatchedFolderConfig._(values),
    ArtifactDestinationKind.sftp => SftpConfig._(values),
    ArtifactDestinationKind.peer => PeerConfig._(values),
  };

  /// [destination]'s config for display and editing. A column that does not
  /// hold a JSON object reads as empty, so the page reports the destination
  /// as incomplete instead of failing.
  factory DeliveryDestinationConfig.of(ArtifactDestination destination) =>
      DeliveryDestinationConfig(destination.kind, _lenient(destination));

  static Map<String, Object?> _lenient(ArtifactDestination destination) {
    final Object? decoded;
    try {
      decoded = jsonDecode(destination.configJson);
    } on FormatException {
      return const {};
    }
    return decoded is Map ? Map<String, Object?>.from(decoded) : const {};
  }

  /// Every stored key, as stored.
  final Map<String, Object?> values;

  /// Whether the destination names its rig itself. Absent means "name the
  /// files after this computer"; an empty name means "no rig component".
  bool get namesRig => values.containsKey(DeliveryConfigKey.rigId);

  /// The stored rig name, or empty.
  String get rigId => _text(DeliveryConfigKey.rigId);

  /// How this destination names the files it receives.
  DeliveryNaming get naming => DeliveryNaming.of(values);

  /// The required fields this config leaves empty, in the order the editor
  /// shows them.
  List<String> missingFields();

  /// The JSON stored in `config_json`.
  String toJsonText() => jsonEncode(values);

  /// This config with the rig named [rigId] (sanitized).
  DeliveryDestinationConfig withRigId(String rigId) =>
      _with({DeliveryConfigKey.rigId: fileNameComponent(rigId)});

  DeliveryDestinationConfig _with(
    Map<String, Object?> changes, {
    Set<String> remove = const {},
  }) => DeliveryDestinationConfig(_kind, {
    for (final entry in values.entries)
      if (!remove.contains(entry.key)) entry.key: entry.value,
    ...changes,
  });

  ArtifactDestinationKind get _kind;

  String _text(String key) {
    final value = values[key];
    return value is String ? value : '';
  }

  List<String> _blank(List<String> keys) => [
    for (final key in keys)
      if (_text(key).trim().isEmpty) key,
  ];
}

/// A local or mounted folder: `{"path": ..., "minFreeBytes": ...}`.
final class WatchedFolderConfig extends DeliveryDestinationConfig {
  WatchedFolderConfig._(super.values) : super._();

  /// [destination]'s config for delivery: a column that is not a JSON object
  /// is a [DeliveryFailureKind.configurationInvalid].
  factory WatchedFolderConfig.read(ArtifactDestination destination) =>
      WatchedFolderConfig._(
        decodeDeliveryConfig(destination, what: 'watched-folder destination'),
      );

  @override
  ArtifactDestinationKind get _kind => ArtifactDestinationKind.watchedFolder;

  String get path => _text(DeliveryConfigKey.path);

  /// Free space to leave on the volume, as stored (checked by the transport).
  Object? get minFreeBytes => values[DeliveryConfigKey.minFreeBytes];

  @override
  List<String> missingFields() => _blank(const [DeliveryConfigKey.path]);

  WatchedFolderConfig withPath(String path) =>
      _with({DeliveryConfigKey.path: path}) as WatchedFolderConfig;

  @override
  WatchedFolderConfig withRigId(String rigId) =>
      super.withRigId(rigId) as WatchedFolderConfig;
}

/// An SFTP server: host, port, user and remote directory, plus the host key
/// pinned on first use (fingerprint and key). The private key is never here;
/// it lives in the keyring under the row's `secret_ref`.
final class SftpConfig extends DeliveryDestinationConfig {
  SftpConfig._(super.values) : super._();

  /// [destination]'s config for delivery: a column that is not a JSON object
  /// is a [DeliveryFailureKind.configurationInvalid].
  factory SftpConfig.read(ArtifactDestination destination) =>
      SftpConfig._(decodeDeliveryConfig(destination, what: 'SFTP destination'));

  /// [destination]'s config as stored, read leniently.
  factory SftpConfig.of(ArtifactDestination destination) =>
      SftpConfig._(DeliveryDestinationConfig._lenient(destination));

  @override
  ArtifactDestinationKind get _kind => ArtifactDestinationKind.sftp;

  String get host => _text(DeliveryConfigKey.host);
  String get user => _text(DeliveryConfigKey.user);
  String get remoteDir => _text(DeliveryConfigKey.remoteDir);

  /// The stored port, also when stored as digits in a string; null when
  /// there is none.
  int? get port {
    final value = values[DeliveryConfigKey.port];
    if (value is int) return value;
    if (value is String) return int.tryParse(value);
    return null;
  }

  /// The pinned host key's fingerprint, or empty before the first delivery.
  String get hostKeyFingerprint => _text(DeliveryConfigKey.hostKeyFingerprint);

  @override
  List<String> missingFields() => _blank(const [
    DeliveryConfigKey.host,
    DeliveryConfigKey.user,
    DeliveryConfigKey.remoteDir,
  ]);

  /// This config pointed at [host]:[port] as [user] in [remoteDir]. A move to
  /// another host or port drops the pinned host key: the pin identifies one
  /// server, and carrying it over would refuse the new server forever or
  /// trust a different machine under the old one's pin.
  SftpConfig withEndpoint({
    required String host,
    required int port,
    required String user,
    required String remoteDir,
  }) {
    final moved = this.host.trim() != host || this.port != port;
    return _with(
          {
            DeliveryConfigKey.host: host,
            DeliveryConfigKey.port: port,
            DeliveryConfigKey.user: user,
            DeliveryConfigKey.remoteDir: remoteDir,
          },
          remove: moved
              ? const {
                  DeliveryConfigKey.hostKeyFingerprint,
                  DeliveryConfigKey.hostKey,
                }
              : const {},
        )
        as SftpConfig;
  }

  /// This config with the server's host key pinned: the fingerprint the
  /// operator compares and the key OpenSSH is handed to enforce the pin.
  SftpConfig withHostKey({required String fingerprint, required String key}) =>
      _with({
            DeliveryConfigKey.hostKeyFingerprint: fingerprint,
            DeliveryConfigKey.hostKey: key,
          })
          as SftpConfig;

  @override
  SftpConfig withRigId(String rigId) => super.withRigId(rigId) as SftpConfig;
}

/// A paired desktop that pulls the files: `{"peerId": ...}`. Pairing owns it.
final class PeerConfig extends DeliveryDestinationConfig {
  PeerConfig._(super.values) : super._();

  /// [destination]'s config for delivery: a column that is not a JSON object
  /// is a [DeliveryFailureKind.configurationInvalid].
  factory PeerConfig.read(ArtifactDestination destination) =>
      PeerConfig._(decodeDeliveryConfig(destination, what: 'peer destination'));

  @override
  ArtifactDestinationKind get _kind => ArtifactDestinationKind.peer;

  String get peerId => _text(DeliveryConfigKey.peerId);

  @override
  List<String> missingFields() => _blank(const [DeliveryConfigKey.peerId]);

  @override
  PeerConfig withRigId(String rigId) => super.withRigId(rigId) as PeerConfig;
}
