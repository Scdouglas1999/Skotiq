import 'dart:async';
import 'dart:io';

import 'host_session_record.dart';
import 'host_startup.dart';

/// How a host process ends, GUI and daemon alike.
///
/// Two ways in:
/// * [stop]: a stop signal or a failed start. The rig is safed once, every
///   stop step runs, and the process always ends: each step is time-bounded,
///   one that throws does not skip the rest, a repeated [stop] forces an
///   immediate exit, and an optional hard deadline force-exits a sequence that
///   overruns anyway.
/// * [quit]: the operator closed the window and the shell accepted it. No
///   device is commanded: the stop steps that end no rig work run, then the
///   database is closed before the exit so the next open reads it cleanly.
///
/// When there is a [HostSessionLog], the record is on disk before a single
/// device command is sent and is rewritten once safing settles: it is the only
/// evidence that survives a safing call that hangs.
class HostShutdown {
  HostShutdown({
    required Future<void> Function() safeRig,
    required void Function(int code) exitProcess,
    List<HostStop> Function()? stops,
    HostSessionLog? session,
    Future<void> Function()? releaseDarkroomJobs,
    void Function(String message, {Object? error})? onInfo,
    void Function(String message, {Object? error})? onCritical,
    void Function(String message)? onStderr,
    Duration safingTimeout = const Duration(seconds: 60),
    Duration stepTimeout = const Duration(seconds: 20),
    Duration releaseTimeout = const Duration(seconds: 10),
    Duration? hardDeadline = const Duration(seconds: 90),
  }) : _safeRig = safeRig,
       _exitProcess = exitProcess,
       _stops = stops ?? _noStops,
       _session = session,
       _releaseDarkroomJobs = releaseDarkroomJobs,
       _onInfo = onInfo,
       _onCritical = onCritical,
       _onStderr = onStderr,
       _safingTimeout = safingTimeout,
       _stepTimeout = stepTimeout,
       _releaseTimeout = releaseTimeout,
       _hardDeadline = hardDeadline;

  static List<HostStop> _noStops() => const [];

  final Future<void> Function() _safeRig;
  final void Function(int code) _exitProcess;
  final List<HostStop> Function() _stops;
  final HostSessionLog? _session;
  final Future<void> Function()? _releaseDarkroomJobs;
  final void Function(String message, {Object? error})? _onInfo;
  final void Function(String message, {Object? error})? _onCritical;
  final void Function(String message)? _onStderr;
  final Duration _safingTimeout;
  final Duration _stepTimeout;
  final Duration _releaseTimeout;
  final Duration? _hardDeadline;

  final List<StreamSubscription<ProcessSignal>> _signalSubscriptions = [];
  bool _stopping = false;
  bool _quitting = false;
  bool _exited = false;
  Timer? _deadlineTimer;
  Future<void>? _releaseInFlight;

  /// Calls [stop] with `Received <signal>` for each of [signals]. A signal
  /// this platform cannot watch (SIGTERM on Windows) is logged and skipped.
  void watchSignals(Iterable<ProcessSignal> signals, {required int exitCode}) {
    for (final signal in signals) {
      try {
        _signalSubscriptions.add(
          signal.watch().listen(
            (received) =>
                unawaited(stop('Received $received', exitCode: exitCode)),
          ),
        );
      } catch (e) {
        _onInfo?.call('Cannot watch $signal for shutdown', error: e);
      }
    }
  }

  /// Safe the rig, run every stop step, then exit with [exitCode].
  ///
  /// Never throws, so a signal handler can call it directly.
  Future<void> stop(
    String reason, {
    required int exitCode,
    Object? error,
    StackTrace? stackTrace,
  }) async {
    if (_stopping) {
      _onStderr?.call(
        '$reason while shutdown already in progress; forcing immediate exit.',
      );
      _onCritical?.call('$reason during shutdown; forcing immediate exit');
      _terminate(1);
      return;
    }
    _stopping = true;
    _onInfo?.call('$reason; shutting down');

    final session = _session;
    if (session != null) {
      session.update(
        (record) => record.copyWith(
          outcome: HostSessionOutcome.fatal,
          reason: reason,
          lastError: error == null ? null : summariseError(error, stackTrace),
          rigSafed: false,
        ),
      );
      session.close();
    }

    final deadline = _hardDeadline;
    if (deadline != null) {
      _deadlineTimer = Timer(deadline, () {
        _onStderr?.call(
          'Shutdown exceeded ${deadline.inSeconds}s; forcing exit.',
        );
        _onCritical?.call('Shutdown hard-deadline exceeded; forcing exit');
        _terminate(1);
      });
    }

    // While the database is still up: the Darkroom queue is the one piece of
    // state that reads an exit wrong.
    await handOffDarkroomWork();

    try {
      await _safeRig().timeout(_safingTimeout);
      session?.update((record) => record.copyWith(rigSafed: true));
      _onInfo?.call('Pre-shutdown rig safing completed');
    } catch (e) {
      session?.update(
        (record) => record.copyWith(rigSafed: false, safingError: '$e'),
      );
      _onCritical?.call(
        'Pre-shutdown rig safing failed; the rig may still be tracking or '
        'exposed. Continuing the shutdown',
        error: e,
      );
      _onStderr?.call('CRITICAL: Pre-shutdown rig safing failed: $e');
    }

    await _runStops(_stops());
    _terminate(exitCode);
  }

  /// End an accepted window close: [flushPlacement], hand Darkroom work back,
  /// run the stop steps that end no rig work, [closeDatabase], then exit 0.
  /// A second call while the first is running does nothing. If the database
  /// close throws, the process stays up.
  Future<void> quit({
    required Future<void> Function() flushPlacement,
    required Future<void> Function() closeDatabase,
  }) async {
    if (_quitting) return;
    _quitting = true;
    try {
      await flushPlacement();
      await handOffDarkroomWork();
      await _runStops([
        for (final step in _stops())
          if (!step.endsRigWork) step,
      ]);
      await closeDatabase();
    } catch (error) {
      _quitting = false;
      rethrow;
    }
    _terminate(0);
  }

  /// The shell accepted the operator's close. Synchronous, because the shell
  /// calls it on its way out; the Darkroom hand-back it starts is awaited by
  /// [quit].
  void recordCleanExit(String reason) {
    if (_stopping) return;
    final session = _session;
    if (session != null) {
      session.update(
        (record) =>
            record.copyWith(outcome: HostSessionOutcome.clean, reason: reason),
      );
    }
    unawaited(handOffDarkroomWork());
  }

  /// Hand any Darkroom pass this process is running back to the queue, once
  /// and bounded.
  ///
  /// A row left `running` by an exit is read at the next open as a process
  /// that died: it is re-queued and charged one of its three starts, so three
  /// ordinary quits during a dawn pass fail the night's job outright. Never
  /// throws and never blocks past the release timeout: a row that could not be
  /// released stays `running` for the crash recovery.
  Future<void> handOffDarkroomWork() {
    final release = _releaseDarkroomJobs;
    if (release == null) return Future<void>.value();
    return _releaseInFlight ??= () async {
      try {
        await release().timeout(_releaseTimeout);
        _onInfo?.call('Handed the running Darkroom pass back to the queue');
      } catch (e) {
        _onCritical?.call(
          'The running Darkroom pass could not be handed back to the queue; '
          'the next launch will read it as an interrupted run and spend one of '
          'its starts recovering it',
          error: e,
        );
      }
    }();
  }

  Future<void> dispose() async {
    for (final subscription in _signalSubscriptions) {
      await subscription.cancel();
    }
    _signalSubscriptions.clear();
  }

  Future<void> _runStops(List<HostStop> stops) async {
    for (final step in stops) {
      if (_exited) return;
      try {
        await step.action().timeout(_stepTimeout);
      } catch (e) {
        _onCritical?.call('Shutdown step "${step.name}" failed', error: e);
      }
    }
  }

  /// Exits at most once: a racing deadline and the normal completion cannot
  /// both exit or fight over the code.
  void _terminate(int code) {
    if (_exited) return;
    _exited = true;
    _deadlineTimer?.cancel();
    _exitProcess(code);
  }
}
