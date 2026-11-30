import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:skotiq_remote_protocol/wire.dart' show SkotiqHostMode;

import '../../utils/skotiq_data_directory.dart';
import '../notification/secrets_store.dart' show SecureKeyValueStore;
import '../../utils/logging_service.dart';
import '../../utils/atomic_file.dart';
import 'paired_host.dart';

/// The imaging computer this desktop links to, as remembered between launches.
///
/// The token is NOT in here: it lives in the platform keyring
/// ([LinkedRigStore.readToken]). This record is the rest of what the pairing
/// established, so the launch can decide the role and the UI can name the host.
class LinkedRig implements PairedHost {
  const LinkedRig({
    required this.host,
    required this.port,
    required this.name,
    required this.tokenScope,
    required this.pairedAt,
    this.scheme = 'http',
    this.fingerprint,
    this.version,
    this.platform,
    this.hostMode,
    this.active = true,
  });

  @override
  final String host;
  @override
  final int port;
  @override
  final String scheme;

  /// What the list called the host: its computer name when it reported one.
  final String name;

  /// The host's identity as `/api/info` reported it when this desktop paired.
  /// A launch refuses to send the token to an address that now answers with a
  /// different fingerprint.
  @override
  final String? fingerprint;

  final String? version;
  final String? platform;
  final SkotiqHostMode? hostMode;

  /// What the host granted: `control` from the one-tap LAN pairing, `admin`
  /// from a pairing code with full access.
  final String tokenScope;

  final DateTime pairedAt;

  /// True: launch as this rig's linked client. False: the operator chose "Use
  /// this computer instead"; the pairing is kept so linking again is one tap.
  final bool active;

  String get address => '$host:$port';

  /// Whether a host found at [host]:[port] with [fingerprint] is this rig:
  /// by fingerprint when both sides have one, else by address.
  bool isSameRig({
    required String host,
    required int port,
    String? fingerprint,
  }) => switch (identityOf(fingerprint)) {
    HostIdentityMatch.same => true,
    HostIdentityMatch.different => false,
    HostIdentityMatch.unproven => isAt(host, port),
  };

  /// True when the host lets this desktop change its settings.
  bool get hasFullAccess => tokenScope == 'admin';

  LinkedRig copyWith({bool? active, String? host, int? port}) => LinkedRig(
    host: host ?? this.host,
    port: port ?? this.port,
    scheme: scheme,
    name: name,
    fingerprint: fingerprint,
    version: version,
    platform: platform,
    hostMode: hostMode,
    tokenScope: tokenScope,
    pairedAt: pairedAt,
    active: active ?? this.active,
  );

  Map<String, Object?> toJson() => {
    'version': 1,
    'host': host,
    'port': port,
    'scheme': scheme,
    'name': name,
    if (fingerprint != null) 'fingerprint': fingerprint,
    if (version != null) 'hostVersion': version,
    if (platform != null) 'platform': platform,
    if (hostMode != null) 'hostMode': hostMode!.wire,
    'tokenScope': tokenScope,
    'pairedAt': pairedAt.toUtc().toIso8601String(),
    'active': active,
  };

  /// Null for anything that is not a complete record, so a damaged file
  /// launches this computer as its own host rather than a half-linked client.
  static LinkedRig? fromJson(Object? json) {
    if (json is! Map) return null;
    final host = json['host'];
    final port = json['port'];
    if (host is! String || host.trim().isEmpty) return null;
    if (port is! int || port <= 0 || port > 65535) return null;
    final scheme = json['scheme'] == 'https' ? 'https' : 'http';
    String? text(String key) {
      final value = json[key];
      return value is String && value.isNotEmpty ? value : null;
    }

    final pairedAtText = text('pairedAt');

    return LinkedRig(
      host: host.trim(),
      port: port,
      scheme: scheme,
      name: text('name') ?? host,
      fingerprint: text('fingerprint'),
      version: text('hostVersion'),
      platform: text('platform'),
      hostMode: SkotiqHostMode.fromWire(text('hostMode')),
      tokenScope: text('tokenScope') ?? 'control',
      pairedAt:
          (pairedAtText == null ? null : DateTime.tryParse(pairedAtText))
              ?.toUtc() ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      active: json['active'] != false,
    );
  }
}

/// Where the remembered rig and its token are kept.
///
/// * `linked_rig.json` in the Skotiq data directory: the [LinkedRig] record.
/// * The token: the platform keyring through `flutter_secure_storage`
///   (Credential Manager, Keychain, libsecret). The key carries a hash of the
///   data directory, so two installs on one machine (or a test instance with
///   its own `SKOTIQ_DATA_DIR`) never read each other's token.
/// * A Linux desktop with no Secret Service running (a bare window manager, a
///   kiosk) cannot use the keyring. The token then goes to an owner-only
///   (0600) file beside the record, the same protection the host's own
///   `remote_access_token.txt` has, and the record says so.
class LinkedRigStore {
  LinkedRigStore({
    Future<Directory> Function()? dataDirectory,
    SecureKeyValueStore? secureStore,
  }) : _dataDirectory = dataDirectory ?? resolveSkotiqDataDirectory,
       _secure = secureStore ?? const _PlatformKeyring();

  final Future<Directory> Function() _dataDirectory;
  final SecureKeyValueStore _secure;

  static const _recordFile = 'linked_rig.json';
  static const _tokenFile = 'linked_rig_token';
  static const _deviceIdFile = 'link_device_id';

  /// Every change to the record and token runs after the one before it, so
  /// a quick link, unlink or forget can never interleave with another write.
  Future<void> _changes = Future<void>.value();

  Future<T> _afterPendingChanges<T>(Future<T> Function() change) {
    final result = _changes.then((_) => change());
    _changes = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// Completes once every save, [setActive] and [forget] started so far has
  /// finished, whether or not it succeeded.
  Future<void> get settled => _changes;

  Future<File> _file(String name) async =>
      File(p.join((await _dataDirectory()).path, name));

  Future<String> _keyringKey() async {
    final dir = (await _dataDirectory()).absolute.path;
    final digest = sha256.convert(utf8.encode(dir)).toString().substring(0, 16);
    return 'skotiq.linked_rig.v1.$digest';
  }

  /// The remembered rig, or null when there is none (or the file is damaged).
  Future<LinkedRig?> load() async {
    try {
      final file = await _file(_recordFile);
      if (!await file.exists()) return null;
      return LinkedRig.fromJson(jsonDecode(await file.readAsString()));
    } catch (e) {
      Log.debug('linked rig record unreadable: $e', source: 'LinkedRigStore');
      return null;
    }
  }

  /// The remembered rig's token when the host at [host]:[port] with
  /// [fingerprint] is that rig ([LinkedRig.isSameRig]), else null.
  Future<String?> tokenFor({
    required String host,
    required int port,
    String? fingerprint,
  }) async {
    final rig = await load();
    if (rig == null) return null;
    return rig.isSameRig(host: host, port: port, fingerprint: fingerprint)
        ? readToken()
        : null;
  }

  /// The token for the remembered rig, or null when none is stored.
  Future<String?> readToken() async {
    try {
      final value = await _secure.read(key: await _keyringKey());
      if (value != null && value.isNotEmpty) return value;
    } catch (e) {
      Log.debug('keyring read failed: $e', source: 'LinkedRigStore');
    }
    final file = await _file(_tokenFile);
    if (await file.exists()) {
      final value = (await file.readAsString()).trim();
      if (value.isNotEmpty) return value;
    }
    return null;
  }

  /// Remember [rig] with [token]. Returns where the token went.
  Future<LinkedRigTokenStorage> save(LinkedRig rig, {required String token}) =>
      _afterPendingChanges(() async {
        final storage = await _writeToken(token);
        await _writeRecord(rig);
        return storage;
      });

  Future<LinkedRigTokenStorage> _writeToken(String token) async {
    final tokenFile = await _file(_tokenFile);
    try {
      await _secure.write(key: await _keyringKey(), value: token);
      if (await tokenFile.exists()) await tokenFile.delete();
      return LinkedRigTokenStorage.keyring;
    } catch (e) {
      Log.warning(
        'keyring unavailable ($e); keeping the token in an owner-only file',
        source: 'LinkedRigStore',
      );
      await _writeOwnerOnly(tokenFile, token);
      return LinkedRigTokenStorage.ownerOnlyFile;
    }
  }

  Future<void> _writeRecord(LinkedRig rig) async {
    final file = await _file(_recordFile);
    await file.parent.create(recursive: true);
    // Changes are serialized within this store; the process id keeps another
    // process on the same data directory off this temporary file.
    await writeStringAtomically(
      file,
      const JsonEncoder.withIndent('  ').convert(rig.toJson()),
      temporaryPath: '${file.path}.$pid.tmp',
    );
  }

  /// Keep the pairing but stop (or start) launching as its client.
  Future<void> setActive(bool active) => _afterPendingChanges(() async {
    final rig = await load();
    if (rig == null || rig.active == active) return;
    await _writeRecord(rig.copyWith(active: active));
  });

  /// Drop the rig and its token entirely.
  Future<void> forget() => _afterPendingChanges(() async {
    try {
      await _secure.delete(key: await _keyringKey());
    } catch (e) {
      Log.debug('keyring delete failed: $e', source: 'LinkedRigStore');
    }
    for (final name in [_recordFile, _tokenFile]) {
      final file = await _file(name);
      if (await file.exists()) await file.delete();
    }
  });

  /// A stable id for this install, sent as `deviceId` when pairing so the host
  /// lists one entry per desktop however many times it re-pairs.
  Future<String> deviceId() async {
    final file = await _file(_deviceIdFile);
    try {
      if (await file.exists()) {
        final existing = (await file.readAsString()).trim();
        if (existing.isNotEmpty) return existing;
      }
    } catch (e) {
      // An unreadable id file is replaced with a fresh id below; the host
      // then sees this desktop as a new device and asks to pair again.
      Log.warning(
        'device id file unreadable, minting a new id: $e',
        source: 'LinkedRigStore',
      );
    }
    final rng = Random.secure();
    final hex = List.generate(
      16,
      (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final id = 'desktop:$hex';
    await file.parent.create(recursive: true);
    await file.writeAsString(id, flush: true);
    return id;
  }

  static Future<void> _writeOwnerOnly(File file, String contents) async {
    await file.parent.create(recursive: true);
    if (!await file.exists()) await file.create();
    if (!Platform.isWindows) {
      try {
        final result = await Process.run('chmod', ['600', file.path]);
        if (result.exitCode != 0) {
          Log.warning(
            'chmod 600 ${file.path} exited ${result.exitCode}: ${result.stderr}',
            source: 'LinkedRigStore',
          );
        }
      } on ProcessException catch (e) {
        Log.warning(
          'chmod 600 ${file.path} failed: $e',
          source: 'LinkedRigStore',
        );
      }
    }
    await file.writeAsString(contents, flush: true);
  }
}

enum LinkedRigTokenStorage { keyring, ownerOnlyFile }

class _PlatformKeyring implements SecureKeyValueStore {
  const _PlatformKeyring();

  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  @override
  Future<String?> read({required String key}) => _storage.read(key: key);

  @override
  Future<void> write({required String key, required String value}) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete({required String key}) => _storage.delete(key: key);
}
