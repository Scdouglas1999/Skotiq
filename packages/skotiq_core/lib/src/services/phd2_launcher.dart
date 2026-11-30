import 'dart:async';
import 'dart:io';

import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge_api;

import '../models/notification/notification_categories.dart';
import 'notification/notification_router.dart';
import '../backend/phd2_status_poll.dart';
import '../utils/device_traits.dart';

/// Starts PHD2 on the local machine and waits for its socket to come up.
///
/// The PHD2 program is Rust's to find and start (`apiLaunchPhd2`): the
/// configured `phd2Path` when one is set, otherwise the installed PHD2. The
/// configured path is handed to Rust on every connect, so the reconnect
/// during a run starts the same program.
class Phd2Launcher {
  /// [notices] is the router the "starting PHD2" notice goes through; null
  /// tells nothing. [useProgram] and [launch] reach the native PHD2 launcher.
  Phd2Launcher({
    NotificationRouter Function()? notices,
    Duration launchTimeout = const Duration(seconds: 10),
    Duration pollInterval = const Duration(milliseconds: 250),
    Future<void> Function(String? program)? useProgram,
    Future<void> Function()? launch,
  }) : _notices = notices,
       _launchTimeout = launchTimeout,
       _pollInterval = pollInterval,
       _useProgram =
           useProgram ??
           ((program) async => bridge_api.apiPhd2UseProgram(program: program)),
       _launch = launch ?? bridge_api.apiLaunchPhd2;

  final NotificationRouter Function()? _notices;
  final Duration _launchTimeout;
  final Duration _pollInterval;
  final Future<void> Function(String? program) _useProgram;
  final Future<void> Function() _launch;

  /// True when the configured host is the same machine (i.e. we should
  /// auto-spawn PHD2 ourselves rather than expecting it to be remote). Never
  /// on a device without the native library, such as the phone: it cannot
  /// start PHD2.
  bool isLocalHost(String host) {
    if (!DeviceTraits.current.nativeLibrary) return false;
    final normalized = host.trim().toLowerCase();
    return normalized.isEmpty ||
        normalized == 'localhost' ||
        normalized == '127.0.0.1' ||
        normalized == '::1';
  }

  /// Ensure PHD2 is running on [host]:[port]: when nothing accepts
  /// connections there, start [executablePath] (the installed PHD2 when it
  /// is blank) and wait up to the launch timeout for the port to open.
  Future<void> ensureRunning({
    required String executablePath,
    required String host,
    required int port,
  }) async {
    final configuredPath = executablePath.trim();
    await _useProgram(configuredPath.isEmpty ? null : configuredPath);
    if (await _isPortOpen(host, port)) {
      return;
    }

    _tell(
      configuredPath.isEmpty
          ? 'PHD2 not running: searching for installed PHD2...'
          : 'PHD2 not running: launching $configuredPath...',
    );
    try {
      await _launch();
    } on bridge_api.SkotiqError catch (e) {
      throw StateError(
        configuredPath.isEmpty
            ? 'PHD2 is not running and could not be launched automatically '
                  '(${e.message}). Install PHD2 or set Settings > PHD2 guiding '
                  '→ PHD2 executable path.'
            : e.message,
      );
    }

    // PHD2 typically takes 2-5s to begin accepting connections on cold
    // start; poll until the port opens or the deadline passes.
    final deadline = DateTime.now().add(_launchTimeout);
    while (DateTime.now().isBefore(deadline)) {
      if (await _isPortOpen(host, port)) {
        return;
      }
      await Future.delayed(_pollInterval);
    }

    throw TimeoutException(
      'PHD2 launched but did not open port $port on $host within '
      '${_launchTimeout.inSeconds} seconds. Verify PHD2 is configured '
      'to expose its server interface.',
      _launchTimeout,
    );
  }

  void _tell(String body) => _notices?.call().routeRendered(
    category: NotificationCategory.guiderStarting,
    title: 'PHD2',
    body: body,
  );

  Future<bool> _isPortOpen(String host, int port) async {
    final connectHost = resolvePhd2ConnectHost(host);
    try {
      final socket = await Socket.connect(
        connectHost,
        port,
        timeout: const Duration(milliseconds: 500),
      );
      await socket.close();
      return true;
    } catch (_) {
      return false;
    }
  }
}
