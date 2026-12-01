import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import 'host_startup.dart' show HostKind;

/// How a host session ended, as recorded on disk.
enum HostSessionOutcome {
  /// The process wrote "I am alive" and never wrote anything else — it was
  /// killed, crashed, or the engine took it down. Nothing was safed by us.
  running,

  /// The operator closed the window and the shell accepted the close.
  clean,

  /// A death path we saw coming (a stop signal, an unrecoverable error): the
  /// record was written and the rig-safing hook was run.
  fatal,
}

/// The record a session leaves behind for the NEXT launch.
///
/// A process that dies with devices connected leaves no shutdown log line and
/// safes nothing; the record still saying "running" at the next launch is how
/// the operator finds out that a session ended that way.
@immutable
class HostSessionRecord {
  const HostSessionRecord({
    required this.outcome,
    required this.reason,
    required this.at,
    this.version,
    this.pid,
    this.lastError,
    this.rigSafed,
    this.safingError,
    this.ownsRig,
  });

  final HostSessionOutcome outcome;

  /// Human-readable trigger ("Received SIGTERM", "Window closed").
  final String reason;
  final DateTime at;
  final String? version;
  final int? pid;

  /// The most recent framework/engine error this session saw. On a session
  /// that ends as [HostSessionOutcome.running] this is the only evidence of
  /// what took the process down.
  final String? lastError;

  /// Whether the rig-safing hook completed. Null when safing was never
  /// attempted (a clean close, or a session that just vanished).
  final bool? rigSafed;
  final String? safingError;

  /// Whether the session drove equipment of its own. False for a companion
  /// linked to an imaging host; null in a record from before this was kept.
  final bool? ownsRig;

  bool get endedWithoutShutdownPath => outcome == HostSessionOutcome.running;

  Map<String, Object?> toJson() => {
    'outcome': outcome.name,
    'reason': reason,
    'at': at.toIso8601String(),
    if (version != null) 'version': version,
    if (pid != null) 'pid': pid,
    if (lastError != null) 'lastError': lastError,
    if (rigSafed != null) 'rigSafed': rigSafed,
    if (safingError != null) 'safingError': safingError,
    if (ownsRig != null) 'ownsRig': ownsRig,
  };

  /// Parses a record written by a previous session. Returns null for anything
  /// unreadable — a truncated record (the process died mid-write) must never
  /// be louder than the silent death it is evidence of.
  static HostSessionRecord? tryParse(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, Object?>) return null;
      final at = DateTime.tryParse(decoded['at'] as String? ?? '');
      if (at == null) return null;
      final outcome = HostSessionOutcome.values.firstWhere(
        (value) => value.name == decoded['outcome'],
        orElse: () => HostSessionOutcome.running,
      );
      return HostSessionRecord(
        outcome: outcome,
        reason: decoded['reason'] as String? ?? 'unknown',
        at: at,
        version: decoded['version'] as String?,
        pid: decoded['pid'] as int?,
        lastError: decoded['lastError'] as String?,
        rigSafed: decoded['rigSafed'] as bool?,
        safingError: decoded['safingError'] as String?,
        ownsRig: decoded['ownsRig'] as bool?,
      );
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  HostSessionRecord copyWith({
    HostSessionOutcome? outcome,
    String? reason,
    DateTime? at,
    String? lastError,
    bool? rigSafed,
    String? safingError,
  }) {
    return HostSessionRecord(
      outcome: outcome ?? this.outcome,
      reason: reason ?? this.reason,
      at: at ?? this.at,
      version: version,
      pid: pid,
      lastError: lastError ?? this.lastError,
      rigSafed: rigSafed ?? this.rigSafed,
      safingError: safingError ?? this.safingError,
      ownsRig: ownsRig,
    );
  }
}

/// What a launch says about the previous session, or null when that session
/// ended on a shutdown path.
///
/// A session that just vanished safed nothing, which matters only for one
/// that drove equipment; a companion linked to an imaging host drives none.
/// A record that does not say which it was is read by this launch's own role.
({bool checkTheRig, String message})? previousSessionShutdownReport(
  HostSessionRecord? previous, {
  required bool thisLaunchOwnsRig,
}) {
  if (previous == null || !previous.endedWithoutShutdownPath) return null;
  if (previous.ownsRig ?? thisLaunchOwnsRig) {
    return (
      checkTheRig: true,
      message:
          'The previous Skotiq session ended without a shutdown record: '
          'nothing was safed on the way out. Check the rig.',
    );
  }
  return (
    checkTheRig: false,
    message:
        'The previous Skotiq session ended without a shutdown record. It was '
        'linked to an imaging host and drove no equipment of its own; the host '
        'keeps its own record.',
  );
}

/// The file a session records its ending in, under the data root this
/// instance actually uses (`SKOTIQ_DATA_DIR` when the operator set one).
///
/// The daemon keeps its own: a GUI linked to a daemon on the same computer
/// shares its data folder and writes a record of its own at the same time.
File hostSessionRecordFile(String dataRoot, HostKind kind) => File(
  path.join(dataRoot, switch (kind) {
    HostKind.gui => 'last_session.json',
    HostKind.daemon => 'last_headless_session.json',
  }),
);

/// Reads the previous session's record and keeps this session's up to date.
///
/// All writes are synchronous: a process on its way out may not survive
/// another turn of the event loop, and a record written after the death is
/// worth nothing.
class HostSessionLog {
  HostSessionLog({
    required File recordFile,
    void Function(String message, {Object? error})? onCritical,
    Duration errorRecordInterval = const Duration(seconds: 5),
    DateTime Function() now = DateTime.now,
    String? version,
    int? pid,
    bool ownsRig = true,
  }) : _recordFile = recordFile,
       _onCritical = onCritical,
       _errorRecordInterval = errorRecordInterval,
       _now = now,
       _version = version,
       _pid = pid,
       _ownsRig = ownsRig;

  final File _recordFile;
  final void Function(String message, {Object? error})? _onCritical;
  final Duration _errorRecordInterval;
  final DateTime Function() _now;
  final String? _version;
  final int? _pid;
  final bool _ownsRig;

  HostSessionRecord? _current;
  DateTime? _lastErrorWrite;
  bool _closed = false;

  File get recordFile => _recordFile;

  /// The record this session last wrote.
  HostSessionRecord get current => _current ?? _blank();

  /// The record left by the PREVIOUS session, or null when there is none (a
  /// first launch, a new data directory, or a record torn in half).
  ///
  /// Only a missing file is uneventful. A record that exists and cannot be
  /// read or parsed means the previous process was cut off mid-write; that is
  /// reported on the same channel [write] reports a record it could not write.
  HostSessionRecord? readPreviousSession() {
    try {
      if (!_recordFile.existsSync()) return null;
      final record = HostSessionRecord.tryParse(_recordFile.readAsStringSync());
      if (record == null) {
        _onCritical?.call(
          'The previous Skotiq session left an unreadable shutdown record '
          'at ${_recordFile.path} — it was cut off mid-write, so that session '
          'ended without a shutdown path'
          '${_ownsRig ? ' and nothing was safed. Check the rig.' : '.'}',
        );
      }
      return record;
    } catch (e) {
      _onCritical?.call(
        'Could not read the previous session record at ${_recordFile.path}; '
        'whether the last session ended cleanly, and whether it safed the rig, '
        'is unknown',
        error: e,
      );
      return null;
    }
  }

  /// Stamp "this session is running". A record still saying this at the next
  /// launch is the proof that a session ended with no shutdown path at all.
  void markRunning({String reason = 'Session started'}) {
    write(
      HostSessionRecord(
        outcome: HostSessionOutcome.running,
        reason: reason,
        at: _now(),
        version: _version,
        pid: _pid,
        ownsRig: _ownsRig,
      ),
    );
  }

  /// Rewrite the record with [change] applied, stamped now.
  void update(HostSessionRecord Function(HostSessionRecord record) change) {
    write(change(current).copyWith(at: _now()));
  }

  /// Remember the newest framework/engine error against the live record, so a
  /// process that disappears afterwards leaves a `running` record naming it.
  /// Throttled: a render error can repeat every frame and this writes to disk.
  void noteError(String summary, {bool force = false}) {
    if (_closed) return;
    final record = current;
    if (!force && record.lastError == summary) {
      final last = _lastErrorWrite;
      if (last != null && _now().difference(last) < _errorRecordInterval) {
        return;
      }
    }
    _lastErrorWrite = _now();
    write(record.copyWith(lastError: summary, at: _now()));
  }

  /// Errors seen after this are no longer written: the session is ending.
  void close() => _closed = true;

  /// Records framework and engine errors. They are recorded, never acted on:
  /// an overflow or a stray async error is not a reason to park a mount
  /// mid-sequence, but it is the context the next launch needs if the process
  /// vanishes afterwards.
  void recordFrameworkErrors() {
    final previousOnError = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails details) {
      previousOnError?.call(details);
      noteError(summariseError(details.exception, details.stack));
    };

    final previousPlatformOnError = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
      noteError(summariseError(error, stack));
      // Unhandled unless an earlier handler says it handled it.
      return previousPlatformOnError != null &&
          previousPlatformOnError(error, stack);
    };
  }

  void write(HostSessionRecord record) {
    _current = record;
    try {
      final parent = _recordFile.parent;
      if (!parent.existsSync()) parent.createSync(recursive: true);
      _recordFile.writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert(record.toJson()),
        flush: true,
      );
    } catch (e) {
      _onCritical?.call(
        'Could not write the shutdown record to ${_recordFile.path}',
        error: e,
      );
    }
  }

  HostSessionRecord _blank() => HostSessionRecord(
    outcome: HostSessionOutcome.running,
    reason: 'Session started',
    at: _now(),
    version: _version,
    pid: _pid,
    ownsRig: _ownsRig,
  );
}

/// The first line of [error] and the first frame of [stack].
String summariseError(Object error, StackTrace? stack) {
  final text = error.toString().split('\n').first.trim();
  if (stack == null) return text;
  final frame = stack
      .toString()
      .split('\n')
      .firstWhere((line) => line.trim().isNotEmpty, orElse: () => '');
  return frame.isEmpty ? text : '$text | $frame';
}
