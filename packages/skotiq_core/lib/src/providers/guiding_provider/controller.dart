part of '../guiding_provider.dart';

/// Controller to manage PHD2 connection and state updates
final phd2ControllerProvider = Provider<Phd2Controller>((ref) {
  final backend = ref.watch(backendProvider);
  final controller = Phd2Controller(ref, backend);
  ref.onDispose(() => controller.dispose());
  return controller;
});

/// The guider state a guiding event leaves, or null for an event that says
/// nothing about it (a guide step, a star statistic). An `AppState` this
/// build does not know is [Phd2State.unknown], never stopped: that would
/// offer Start over a guider that may be running.
Phd2State? phd2StateAfterEvent(GuidingEvent event) => switch (event) {
  GuidingEvent_AppState(:final state) =>
    phd2StateFromGuiderWord(state) ?? Phd2State.unknown,
  GuidingEvent_GuidingStarted() ||
  GuidingEvent_Resumed() ||
  GuidingEvent_Settled() => Phd2State.guiding,
  GuidingEvent_GuidingStopped() => Phd2State.stopped,
  GuidingEvent_Paused() => Phd2State.paused,
  GuidingEvent_LostStar() => Phd2State.lostLock,
  GuidingEvent_Settling() => Phd2State.settling,
  GuidingEvent_Looping() => Phd2State.looping,
  GuidingEvent_Calibrating() => Phd2State.calibrating,
  GuidingEvent_Connected() ||
  GuidingEvent_Disconnected() ||
  GuidingEvent_SettleTimedOut() ||
  GuidingEvent_StopReason() ||
  GuidingEvent_DitherStarted() ||
  GuidingEvent_DitherCompleted() ||
  GuidingEvent_Correction() ||
  GuidingEvent_CalibrationComplete() ||
  GuidingEvent_StarSelected() ||
  GuidingEvent_GuideStats() => null,
};

/// Whether the guider state [event] leaves is looping without frames.
bool guiderLosesFramesAfter(GuidingEvent event) =>
    event is GuidingEvent_AppState && event.state == kGuiderLoopingCameraLost;

/// The guider word for looping without frames.
const String kGuiderLoopingCameraLost = 'LoopingCameraLost';

/// Serializes guiding commands issued through [Phd2Controller] so a double-tap
/// — or a UI command racing a programmatic one — cannot fire the same native
/// call twice or leave a late Start active after the user pressed Stop. Stop is
/// issued immediately to interrupt settling, then issued once more after any
/// in-flight positive command drains. That final stop is the ordering fence:
/// even if the first stop reached the host before Start did, the terminal
/// command observed by PHD2 is still Stop.
class _GuidingCommandGate {
  bool _positiveInFlight = false;
  bool _stopInFlight = false;
  Future<void>? _positiveDrain;

  /// True when any command currently holds a slot (used by the UI to stay busy
  /// until the command is accepted or fails).
  bool get isBusy => _positiveInFlight || _stopInFlight;

  Future<T> runPositive<T>(String command, Future<T> Function() action) async {
    if (_positiveInFlight || _stopInFlight) {
      throw GuidingCommandBusyException(command);
    }
    _positiveInFlight = true;
    final operation = Future<T>.sync(action);
    final drain = operation.then<void>((_) {}, onError: (_, __) {});
    _positiveDrain = drain;
    try {
      return await operation;
    } finally {
      _positiveInFlight = false;
      if (identical(_positiveDrain, drain)) _positiveDrain = null;
    }
  }

  Future<T> runStop<T>(String command, Future<T> Function() action) async {
    if (_stopInFlight) {
      throw GuidingCommandBusyException(command);
    }
    _stopInFlight = true;
    try {
      final positive = _positiveDrain;
      final firstResult = await action();
      if (positive != null) {
        await positive;
        return await action();
      }
      return firstResult;
    } finally {
      _stopInFlight = false;
    }
  }
}

class Phd2Controller implements GuideStarter {
  final Ref ref;
  final SkotiqBackend backend;
  StreamSubscription? _eventSub;
  bool _disposed = false;
  final DateTime Function() _now;
  DateTime? _lastStarLossWarning;
  DateTime? _stableGuidingSince;
  bool _starLossActive = false;
  bool _relaunchInFlight = false;

  /// The last guider that was connected. A disconnect clears the live guider
  /// state (possibly before this controller sees the event), and link-loss
  /// recovery has to know which guider was lost.
  String? _lastGuiderId;

  /// A single physical link loss can produce more than one Disconnected event:
  /// PHD2 reports the socket loss, then our backend cleanup publishes its own
  /// terminal event.  Treat those as one episode so cleanup cannot feed its
  /// own event back into another cleanup forever.
  bool _linkLossHandled = false;

  /// Set true by an explicit user [disconnect]; stays true until the user
  /// explicitly [connect]s again. While set, the crash-relaunch path refuses
  /// to bring PHD2 back — a deliberate disconnect must stay disconnected even
  /// after the reconnect coordinator's short user-disconnect debounce expires
  /// (the relaunch backoff outlives that 10 s window, so the debounce alone is
  /// not authoritative).
  bool _userDisconnectRequested = false;

  /// Cancelable backoff between relaunch attempts so an explicit Disconnect
  /// can wake the sleeping loop immediately instead of waiting out the delay.
  Timer? _relaunchTimer;
  Completer<void>? _relaunchWake;

  /// Shared connect future. Duplicate callers join the same outcome instead of
  /// receiving an immediate apparent success while the first attempt may fail.
  Future<void>? _connectOperation;

  /// Whether a user-initiated connect is currently running. Surfaced so the UI
  /// can show a truthful "Connecting…" busy affordance and disable the
  /// Connect/Disconnect controls until it resolves (connect is not abortable
  /// mid-flight, so both must wait it out).
  bool get isConnecting => _connectOperation != null;

  final _GuidingCommandGate _commandGate = _GuidingCommandGate();

  LoggingService get _logger => ref.read(loggingServiceProvider);

  /// True on a companion, whose guider is the imaging host's.
  bool get _hostOwnsGuider => ref.read(isRemoteModeProvider);

  /// Whether a UI-issued guiding command is currently in flight. Surfaced so
  /// controls can stay busy/disabled until the command is accepted or fails.
  bool get isCommandInFlight => _commandGate.isBusy;

  /// Escalating waits between crash-relaunch attempts. The first is short
  /// (PHD2 restarting after a transient crash), the later ones give a
  /// wedged host time to recover. Bounded so a permanently broken setup
  /// (uninstalled PHD2, dead remote host) does not loop all night.
  static const List<Duration> _relaunchDelays = [
    Duration(seconds: 5),
    Duration(seconds: 15),
    Duration(seconds: 30),
  ];

  Phd2Controller(this.ref, this.backend, {DateTime Function()? now})
    : _now = now ?? DateTime.now {
    _init();
  }

  /// PHD2 closed externally (EOF) or bridge published [Disconnected].
  void _handlePhd2LinkLost() {
    final lostGuider = ref.read(guiderStateProvider).deviceId ?? _lastGuiderId;
    _resetStarLoss();
    ref.read(phd2StateProvider.notifier).state = Phd2State.stopped;
    ref.read(guiderStateProvider.notifier).setDisconnected();

    // PHD2 recovery is for PHD2 only. Another guider's loss is handled by the
    // device service, and PHD2 is never launched in its place.
    if (lostGuider != null && !isPhd2DeviceId(lostGuider)) return;

    if (_linkLossHandled) return;
    _linkLossHandled = true;

    // On a companion the Disconnected event is the host's own, relayed. The
    // host cleans up and relaunches its guider itself; echoing a disconnect
    // or a connect back at it would tear down guiding it is restoring.
    if (_hostOwnsGuider) return;

    // An explicit Disconnect already owns backend teardown. On an unexpected
    // loss the native layer clears PHD2's registration and connects to it
    // again on its own, for as long as it takes. With auto-reconnect off the
    // backend is told to disconnect, which ends that reconnect; the cleanup
    // may itself publish Disconnected, which the episode latch above absorbs.
    if (_userDisconnectRequested) return;
    if (!ref.read(guiderStateProvider).autoReconnectEnabled) {
      unawaited(_syncPhd2BackendAfterLinkLost());
      return;
    }
    unawaited(_attemptAutoRelaunch());
  }

  /// Crash recovery. The native layer reconnects to PHD2 once its port is
  /// open, but a PHD2 that is no longer running never opens it: each attempt
  /// starts a local PHD2 that is not running ([DeviceService.ensurePhd2Running]).
  /// It never connects or disconnects PHD2 itself, which would end the native
  /// reconnect. Skipped for deliberate disconnects.
  Future<void> _attemptAutoRelaunch() async {
    if (_relaunchInFlight || _disposed) return;
    // Deliberate disconnect (durable, and the coordinator's short debounce):
    // never resurrect a guider the user explicitly took down.
    if (_userDisconnectRequested) return;
    final deviceService = ref.read(deviceServiceProvider);
    if (deviceService.isUserInitiatedDisconnect(kPhd2CanonicalId)) {
      return;
    }
    if (!ref.read(guiderStateProvider).autoReconnectEnabled) return;

    _relaunchInFlight = true;
    try {
      for (final delay in _relaunchDelays) {
        await _sleep(delay);
        if (_disposed || _userDisconnectRequested) return;
        final state = ref.read(guiderStateProvider);
        if (state.connectionState == DeviceConnectionState.connected) {
          return; // something else (native retry, user) already recovered
        }
        if (deviceService.isUserInitiatedDisconnect(kPhd2CanonicalId)) {
          return; // user disconnected while we were waiting — respect it
        }
        try {
          await deviceService.ensurePhd2Running();
          _logger.info(
            'PHD2 link lost; PHD2 is running, and Skotiq reconnects to it',
            source: 'Phd2Controller',
          );
          return;
        } catch (e) {
          _logger.warning(
            'PHD2 link lost and PHD2 could not be started: $e',
            source: 'Phd2Controller',
          );
        }
      }
      if (_disposed) return;
      try {
        ref
            .read(uiNotificationProvider.notifier)
            .showError(
              'PHD2 closed its connection and could not be started again. '
              'Skotiq keeps trying to reach it; start PHD2 to resume '
              'guiding.',
              title: 'PHD2',
            );
      } on Object {
        // Notification surface unavailable (headless/teardown) — the log
        // entries above remain the record.
      }
    } finally {
      _relaunchInFlight = false;
    }
  }

  /// Cancelable backoff sleep for the relaunch loop. Completes normally after
  /// [delay], or early when [_cancelRelaunch] fires (user Disconnect / dispose).
  Future<void> _sleep(Duration delay) {
    _relaunchTimer?.cancel();
    final completer = Completer<void>();
    _relaunchWake = completer;
    _relaunchTimer = Timer(delay, () {
      if (!completer.isCompleted) completer.complete();
    });
    return completer.future;
  }

  /// Wake the relaunch backoff immediately so a pending auto-launch/reconnect
  /// timer is canceled the moment the user disconnects (the loop then re-reads
  /// [_userDisconnectRequested] and bails).
  void _cancelRelaunch() {
    _relaunchTimer?.cancel();
    _relaunchTimer = null;
    final wake = _relaunchWake;
    _relaunchWake = null;
    if (wake != null && !wake.isCompleted) wake.complete();
  }

  /// Clear Rust registration/storage so status polls and device lists match UI.
  Future<void> _syncPhd2BackendAfterLinkLost() async {
    try {
      await backend.phd2Disconnect();
    } catch (e, st) {
      _logger.debug(
        'PHD2 backend cleanup after link loss: $e\n$st',
        source: 'Phd2Controller',
      );
    }
  }

  void _init() {
    ref.listen<String?>(guiderStateProvider.select((state) => state.deviceId), (
      _,
      next,
    ) {
      if (next != null && next.trim().isNotEmpty) _lastGuiderId = next;
    }, fireImmediately: true);
    // A guider connected through the device service (the built-in guider, a
    // driver) sends no guiding Connected event.
    ref.listen<bool>(
      guiderStateProvider.select(
        (state) => state.connectionState == DeviceConnectionState.connected,
      ),
      (previous, connected) {
        if (connected && previous != true) unawaited(_refreshPixelScale());
      },
    );
    _eventSub = backend.eventStream.listen(
      (event) {
        if (event.category != EventCategory.guiding) return;
        if (_disposed) return;

        _logger.debug(
          'Received guiding event: ${event.eventType}',
          source: 'Phd2Controller',
        );

        final guiding = guidingEventOf(event);
        if (guiding == null) return;
        final guiderNotifier = ref.read(guiderStateProvider.notifier);
        final stateAfter = phd2StateAfterEvent(guiding);
        if (stateAfter != null) {
          ref.read(phd2StateProvider.notifier).state = stateAfter;
          ref.read(guiderLoopingCameraLostProvider.notifier).state =
              guiderLosesFramesAfter(guiding);
        }

        switch (guiding) {
          case GuidingEvent_Connected():
            _linkLossHandled = false;
            // The native layer reconnected PHD2 after its connection dropped,
            // which emptied the guider slot.
            if (ref.read(guiderStateProvider).deviceId == null) {
              guiderNotifier.setConnecting(kPhd2CanonicalId, kPhd2DisplayName);
            }
            guiderNotifier.setConnected();
            unawaited(_refreshPixelScale());
            break;
          case GuidingEvent_Disconnected():
            _handlePhd2LinkLost();
            return;
          case GuidingEvent_AppState(:final state):
            _afterAppState(state, stateAfter);
            break;
          case GuidingEvent_Correction():
            _logger.debug(
              'Processing GuideStep event',
              source: 'Phd2Controller',
            );
            _handleGuideStep();
            break;
          case GuidingEvent_GuideStats(:final snr, :final starMass):
            _logger.debug(
              'Processing GuideStats event',
              source: 'Phd2Controller',
            );
            ref.read(guideStatsProvider.notifier).updateStarData(snr, starMass);
            break;
          // The reason is followed by `guidingStopReasonProvider` itself.
          case GuidingEvent_StopReason():
            break;
          case GuidingEvent_SettleTimedOut(:final error):
            _handleSettleTimedOut(error);
            break;
          case GuidingEvent_GuidingStarted():
            guiderNotifier.setGuiding(true);
            unawaited(_refreshPixelScale());
            break;
          case GuidingEvent_GuidingStopped():
            _resetStarLoss();
            guiderNotifier.setGuiding(false);
            break;
          case GuidingEvent_Resumed():
            guiderNotifier.setGuiding(true);
            break;
          case GuidingEvent_LostStar():
            _handleStarLost();
            break;
          case GuidingEvent_Settled():
            ref.read(guiderSettleTimeoutProvider.notifier).state = null;
            _logger.info('Settle complete', source: 'PHD2');
            break;
          case GuidingEvent_CalibrationComplete():
            _logger.info('Calibration complete', source: 'PHD2');
            final calibrationNotifier = ref.read(
              calibrationStateProvider.notifier,
            );
            if (calibrationNotifier.mounted) {
              unawaited(calibrationNotifier.refreshCalibrationData());
            }
            unawaited(_refreshPixelScale());
            break;
          // The lock position follows StarSelected in LockPositionNotifier.
          case GuidingEvent_Paused() ||
              GuidingEvent_DitherStarted() ||
              GuidingEvent_DitherCompleted() ||
              GuidingEvent_Looping() ||
              GuidingEvent_Settling() ||
              GuidingEvent_Calibrating() ||
              GuidingEvent_StarSelected():
            break;
        }

        // Liveness traffic only — never promote back to connected after Disconnected.
        if (isPhd2GuidingHeartbeatEvent(guiding) &&
            ref.read(guiderStateProvider).connectionState !=
                DeviceConnectionState.connected) {
          guiderNotifier.setConnected();
        }
      },
      onError: (err) {
        // A companion's event-stream error is its own link to the host
        // failing, which says nothing about the host's guider.
        if (_hostOwnsGuider) {
          _logger.warning(
            'Event stream from the imaging host failed: $err',
            source: 'PHD2',
          );
          return;
        }
        _logger.error('Controller Event Error: $err', source: 'PHD2');
        _handlePhd2LinkLost();
      },
    );
  }

  void _afterAppState(Object? name, Phd2State? state) {
    if (state == null) return;
    if (state == Phd2State.unknown) {
      _logger.warning(
        'Unrecognized PHD2 AppState "$name" — treating as unknown',
        source: 'Phd2Controller',
      );
    }
    ref
        .read(guiderStateProvider.notifier)
        .setGuiding(state == Phd2State.guiding);
  }

  void _handleGuideStep() {
    final stats = ref.read(guideStatsProvider);
    if (_starLossActive) {
      final rms = ref.read(guideStatsProvider.notifier).lockDistanceRmsPx;
      if (rms.isFinite && rms > 0 && rms <= 2) {
        final now = _now();
        _stableGuidingSince ??= now;
        if (now.difference(_stableGuidingSince!) >=
            const Duration(seconds: 10)) {
          _logger.info(
            'Guide star recovered; guiding has remained within 2 px '
            'for 10 seconds.',
            source: 'PHD2',
          );
          _resetStarLoss();
        }
      } else {
        _stableGuidingSince = null;
      }
    }

    ref
        .read(guiderStateProvider.notifier)
        .updateRms(stats.rmsRa, stats.rmsDec, stats.rmsTotal);
  }

  void _resetStarLoss() {
    _starLossActive = false;
    _stableGuidingSince = null;
    _lastStarLossWarning = null;
  }

  /// PHD2 ended a settle without settling. With PHD2 still guiding the
  /// settle ran out of time: that is not a lost star, PHD2 keeps guiding,
  /// often with the star locked, and the run judges the guiding itself. With
  /// guiding already stopped, the stop ended the settle and there is nothing
  /// to record. Never logged as "Guide star lost".
  void _handleSettleTimedOut(String error) {
    final detail = error.isEmpty ? '' : ' ($error)';
    if (!ref.read(phd2StateProvider).inGuideSession) {
      _logger.info(
        'The settle ended because guiding was stopped$detail.',
        source: 'PHD2',
      );
      return;
    }
    ref.read(guiderSettleTimeoutProvider.notifier).state = (
      at: _now(),
      error: error,
    );
    _logger.warning(
      'Guiding did not settle in time$detail. '
      'This is not a lost star; the guider keeps guiding.',
      source: 'PHD2',
    );
  }

  void _handleStarLost() {
    ref.read(starLostEventProvider.notifier).state = DateTime.now();

    // Update UI state: the star is gone, so we are no longer actively guiding.
    // The `phd2StateProvider` is already `lostLock` (set by the caller), which
    // the capability layer treats as a busy/uncertain phase — the controls
    // therefore offer Stop/Disconnect, never an enabled Start, over a rig that
    // may recover on its own when the star returns.
    final guiderNotifier = ref.read(guiderStateProvider.notifier);
    guiderNotifier.setGuiding(false);

    final now = _now();
    _starLossActive = true;
    _stableGuidingSince = null;
    if (_lastStarLossWarning == null ||
        now.difference(_lastStarLossWarning!) >= const Duration(minutes: 1)) {
      _logger.warning('Guide star lost — guiding suspended.', source: 'PHD2');
      _lastStarLossWarning = now;
    }

    // RECOVERY POLICY (explicit, by design):
    // This controller deliberately does NOT drive its own star-recovery loop.
    // Inventing aggressive re-selection/recalibration here would race the
    // canonical recovery authority — the sequencer's RecoveryNode/recovery
    // provider — which already watches [starLostEventProvider] and applies the
    // user-configured bounded retry policy (interval / max-duration / abort
    // rules from AppSettings) when a run is active. PHD2 itself also re-locks
    // automatically once the star reappears within its own timeout. The
    // controller's job is only to surface the loss truthfully; escalation is
    // owned upstream so there is exactly one recovery decision-maker.
  }

  /// Connects to the PHD2 the saved settings name. On this computer that
  /// starts PHD2 first when its socket is closed.
  Future<void> connectFromSettings() async {
    final settings = await ref.read(appSettingsProvider.future);
    await connect(settings.phd2Host, settings.phd2Port);
  }

  Future<void> connect(String host, int port) {
    final existing = _connectOperation;
    if (existing != null) return existing;

    late final Future<void> operation;
    operation = _connect(host, port).whenComplete(() {
      if (identical(_connectOperation, operation)) {
        _connectOperation = null;
      }
    });
    _connectOperation = operation;
    return operation;
  }

  /// Read the guide camera's pixel scale (arcsec/px) into [guiderStateProvider].
  ///
  /// PHD2 computes it from its profile's focal length and pixel size, the
  /// built-in guider from the guide camera and the profile's guide focal
  /// length. It is read when the guider connects and again when calibration
  /// or guiding starts, the points at which a profile change would have taken
  /// effect. A guider with no scale, or a failed read, leaves it null: guide
  /// errors then stay in pixels rather than converting with a guess.
  Future<void> _refreshPixelScale() async {
    final guiderId = ref.read(guiderStateProvider).deviceId;
    try {
      final status = await backend.guiderGetStatus();
      if (_disposed ||
          !status.connected ||
          ref.read(guiderStateProvider).deviceId != guiderId) {
        return;
      }
      ref.read(guiderStateProvider.notifier).setPixelScale(status.pixelScale);
    } catch (e) {
      if (_disposed) return;
      _logger.debug(
        'Could not read the guider pixel scale: $e',
        source: 'Phd2Controller',
      );
    }
  }

  Future<void> _connect(String host, int port) async {
    if (host.trim().isEmpty || port < 1 || port > 65535) {
      throw ArgumentError('PHD2 host must be non-empty and port 1-65535.');
    }
    // Explicit reconnect clears the "stay disconnected" latch a prior user
    // Disconnect set, re-enabling crash-relaunch for this session.
    _userDisconnectRequested = false;
    _linkLossHandled = false;

    if (backend.hostPlace.rigIsHere) {
      // Desktop owns launch + socket connect via DeviceService (polls port,
      // launches the configured binary). The requested endpoint is honored
      // rather than silently discarded — for a local host DeviceService still
      // auto-launches; for a remote host it connects over TCP without spawning.
      await ref
          .read(deviceServiceProvider)
          .connect(DeviceType.guider, kPhd2CanonicalId, host: host, port: port);
      return;
    }

    ref
        .read(guiderStateProvider.notifier)
        .setConnecting(kPhd2CanonicalId, 'Connecting to PHD2');
    try {
      // Remote companions delegate launch + socket connect to the imaging
      // host via POST /api/phd2/connect. Never spawn PHD2 locally on mobile.
      await backend.phd2Connect(host: host, port: port);
      final status = await pollPhd2Connected(backend);
      if (!status.connected) {
        throw StateError(
          'Imaging host did not report a PHD2 connection after connect '
          'request.',
        );
      }
      ref.read(guiderStateProvider.notifier).setConnected();
    } catch (e) {
      _logger.error(
        'Failed to connect to PHD2 at $host:$port: $e',
        source: 'PHD2',
      );
      ref.read(guiderStateProvider.notifier).setDisconnected();
      rethrow;
    }
  }

  /// Authoritative user Disconnect.
  ///
  /// Order matters and every authoritative step runs SYNCHRONOUSLY before the
  /// first await, so a Disconnected event racing back cannot re-trigger the
  /// crash-relaunch path:
  ///   1. latch [_userDisconnectRequested] (survives the coordinator debounce),
  ///   2. cancel any pending relaunch backoff timer,
  ///   3. mark the disconnect user-initiated in DeviceService (cancels the
  ///      coordinator's own reconnect timers for this device).
  /// Only then do we tear the socket down through the canonical
  /// DeviceService path (which also clears Rust registration + UI state).
  Future<void> disconnect() async {
    _userDisconnectRequested = true;
    _cancelRelaunch();

    final deviceService = ref.read(deviceServiceProvider);
    deviceService.markUserInitiatedDisconnect(kPhd2CanonicalId);

    // Interrupt and join a pending connect, then issue the final teardown. A
    // Disconnect tap must not return while an older Connect can still succeed.
    final connecting = _connectOperation;
    if (connecting != null) {
      try {
        await backend.phd2Disconnect();
      } catch (_) {
        // Best-effort interruption. The authoritative teardown below reports
        // any persistent failure.
      }
      try {
        await connecting;
      } catch (_) {
        // A connect interrupted by this explicit disconnect is expected.
      }
    }

    // An idle guider ("Connected", "Stopped", a star "Selected") is sent
    // nothing; a word this build does not know may be any active state.
    final status = await readPhd2StatusOrDisconnected(backend);
    final idle = switch (phd2StateFromGuiderWord(status.state)) {
      Phd2State.stopped || Phd2State.selected => true,
      _ => false,
    };
    if (status.connected && !idle) {
      await backend.guiderStopGuiding();
    }

    try {
      await deviceService.disconnect(DeviceType.guider);
    } on DeviceNotConnectedException {
      // No live guider record (a prior connect never completed): fall back to a
      // direct backend teardown so the socket + UI still end up disconnected.
      await backend.phd2Disconnect();
    }

    ref.read(phd2StateProvider.notifier).state = Phd2State.stopped;
    ref.read(guiderStateProvider.notifier).setDisconnected();
  }

  /// A settle needs its timeout to be at least the required stable duration,
  /// otherwise it can NEVER succeed — PHD2 would abort with a settle timeout
  /// before `settleTime` seconds of "in range" have elapsed. The settle-time
  /// and settle-timeout sliders have overlapping ranges (time up to 60 s,
  /// timeout down to 30 s), so this impossible ordering is reachable from the
  /// UI. Normalize it at the backend boundary so a mis-set pair degrades to a
  /// just-achievable settle instead of a guaranteed failure.
  static double _effectiveSettleTimeout(
    double settleTime,
    double settleTimeout,
  ) => math.max(settleTimeout, settleTime + 1.0);

  /// The settle and dither values every guiding command uses, whichever
  /// screen sent the command.
  GuideSettle get _settle => ref.read(guideSettleProvider);

  /// Calibrates when the guider needs it, then guides and waits for the
  /// settle. The one start of guiding every screen uses.
  @override
  Future<void> startGuiding() {
    return _commandGate.runPositive('start', () async {
      final settle = _settle;
      _warnIfMountNotTracking();
      final operations = ref.read(activeOperationsProvider.notifier);
      final operationId = operations.startOperation(
        type: OperationType.guideSettle,
        description: 'Starting guiding and settling',
        currentStep: 'Calibrating...',
      );
      try {
        await backend.guiderStartGuiding(
          settlePixels: settle.pixels,
          settleTime: settle.seconds,
          settleTimeout: _effectiveSettleTimeout(
            settle.seconds,
            settle.timeoutSeconds,
          ),
        );
      } finally {
        operations.completeOperation(
          OperationType.guideSettle,
          operationId: operationId,
        );
      }
    });
  }

  /// Guiding a mount that is not tracking only chases the drift; say so, and
  /// guide anyway: the operator may be about to turn tracking on. A parked
  /// mount is named as parked: the rig refuses to guide on it.
  void _warnIfMountNotTracking() {
    final mount = ref.read(mountStateProvider);
    if (mount.connectionState != DeviceConnectionState.connected) return;
    if (mount.isParked) {
      ref
          .read(uiNotificationProvider.notifier)
          .showWarning(
            'Guiding cannot start on a parked mount. Unpark it and turn '
            'tracking on in the Mount tab.',
            title: 'The mount is parked',
          );
      return;
    }
    if (mount.isTracking || mount.isSlewing) return;
    ref
        .read(uiNotificationProvider.notifier)
        .showWarning(
          'The mount is not tracking, so the guider can only chase the drift. '
          'Turn tracking on in the Mount tab.',
          title: 'Guiding a mount that is not tracking',
        );
  }

  Future<void> stopGuiding() {
    // Stop rides its own gate slot so it can always pre-empt a settling Start
    // (the safe abort direction); only a second concurrent Stop is rejected.
    return _commandGate.runStop('stop', () async {
      await backend.guiderStopGuiding();
    });
  }

  Future<void> pauseGuiding() {
    return _commandGate.runPositive('pause', () async {
      await backend.guiderSetPaused(true);
    });
  }

  Future<void> resumeGuiding() {
    return _commandGate.runPositive('resume', () async {
      await backend.guiderSetPaused(false);
    });
  }

  Future<void> dither() {
    return _commandGate.runPositive('dither', () async {
      final settle = _settle;
      final guiderState = ref.read(guiderStateProvider);
      // PHD2 rejects dither outside the Guiding state with an opaque RPC
      // error; pre-check so the user (and the sequencer log) gets an
      // actionable message instead.
      if (!guiderState.isGuiding) {
        throw StateError(
          'Cannot dither: guiding is not active. Start guiding first '
          '(PHD2 must be in the Guiding state to accept a dither).',
        );
      }
      final operations = ref.read(activeOperationsProvider.notifier);
      final operationId = operations.startOperation(
        type: OperationType.dither,
        description: 'Dithering ${settle.ditherPixels.toStringAsFixed(1)} px',
        currentStep: 'Moving...',
      );
      try {
        await backend.guiderDither(
          amount: settle.ditherPixels,
          raOnly: settle.ditherRaOnly,
          settlePixels: settle.pixels,
          settleTime: settle.seconds,
          settleTimeout: _effectiveSettleTimeout(
            settle.seconds,
            settle.timeoutSeconds,
          ),
        );
      } finally {
        operations.completeOperation(
          OperationType.dither,
          operationId: operationId,
        );
      }
    });
  }

  /// Start looping exposures without guiding
  Future<void> loop() {
    return _commandGate.runPositive('loop', () async {
      await backend.guiderLoop();
    });
  }

  void dispose() {
    _disposed = true;
    _cancelRelaunch();
    _eventSub?.cancel();
  }
}
