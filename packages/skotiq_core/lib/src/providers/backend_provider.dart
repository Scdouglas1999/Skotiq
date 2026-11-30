import 'dart:async';
import 'dart:io';

import 'flat_wizard_provider.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
// skotiq_backend.dart re-exports every role interface
// (DeviceBackend / GuidingBackend / ImagingBackend / SequencerBackend /
// ProfileSettingsBackend / DiagnosticsBackend) via its `roles/roles.dart`
// export, so role-typed providers below resolve without explicit imports.
import '../backend/remote_host.dart';
import '../backend/skotiq_backend.dart';
import '../backend/ffi_backend.dart';
import '../backend/demo_backend/demo_backend.dart';
import '../backend/disconnected_backend.dart';
import '../backend/network_backend.dart';
import '../models/sequence/sequence_models.dart';
import 'database_provider.dart';
import 'launch_role.dart';
import 'host_mutation_event_provider.dart';
import 'native_events_lost_notice.dart';
import 'ui_notification_provider.dart';
import 'equipment/device_slots.dart';
import 'sequence/run_record.dart';
import 'sequence/sequence_progress.dart';
import '../services/device_service_lifecycle.dart';
import '../services/remote_sequence_editor_sync_lifecycle.dart';
import 'thumbnail_sidecar_provider.dart';
import '../models/backend/backend_connection_state.dart';
import '../utils/logging_service.dart';
import '../errors/skotiq_error.dart';

/// Factory seam for remote backends. Production uses [NetworkBackend.new];
/// tests can provide controllable candidates without opening sockets.
typedef NetworkBackendFactory =
    NetworkBackend Function({
      required String serverHost,
      required int serverPort,
      required int webSocketPort,
      required String scheme,
      String? pinnedFingerprint,
      String? authToken,
      required bool autoConnectWebSocket,
    });

/// A backend transition lost authority to a newer connect, disconnect, or
/// local-backend request. The newer request owns visible status and errors.
class BackendTransitionSupersededException implements Exception {
  const BackendTransitionSupersededException();

  @override
  String toString() => 'Backend transition was superseded by a newer request.';
}

class BackendNotifier extends StateNotifier<SkotiqBackend> {
  final Ref _ref;
  final NetworkBackendFactory _networkBackendFactory;
  Future<void> _swapTail = Future<void>.value();
  int _transitionGeneration = 0;

  BackendNotifier(
    this._ref, {
    NetworkBackendFactory networkBackendFactory = NetworkBackend.new,
    Future<Directory> Function()? demoScratchDirectory,
  }) : _networkBackendFactory = networkBackendFactory,
       _demoScratchDirectory = demoScratchDirectory,
       super(DisconnectedBackend());

  /// Where the demo rig writes its scratch frames; the app's temporary
  /// folder unless a test gives one.
  final Future<Directory> Function()? _demoScratchDirectory;

  /// The backend currently owned by this notifier.
  ///
  /// Async provider operations capture the notifier before awaiting remote
  /// work, then use this value to reject a result from a backend that was
  /// replaced in the meantime. Reading Riverpod's [Ref] from such a stale
  /// continuation is unsafe because its dependencies may already have changed.
  SkotiqBackend get currentBackend => state;

  bool isCurrentBackend(SkotiqBackend backend) => identical(state, backend);

  bool _demoRigWanted = false;
  double _demoRigLatitude = 0;
  double _demoRigLongitude = 0;

  /// The backend of a client that is not linked to a host: the demo rig when
  /// it is turned on, otherwise none.
  SkotiqBackend _restingBackend() => _demoRigWanted
      ? DemoBackend(
          latitudeDeg: _demoRigLatitude,
          longitudeDeg: _demoRigLongitude,
          scratchDirectory: _demoScratchDirectory,
        )
      : DisconnectedBackend();

  /// Rest on the demo rig, or on no backend, while this client is not linked
  /// to an imaging host. [latitudeDeg] and [longitudeDeg] place the demo
  /// mount's sky, and move the sky of a demo rig already running.
  ///
  /// A resting backend is replaced at once. A linked or connecting backend is
  /// left alone: a linked phone always uses its host, and the choice applies
  /// when the link is let go. A connect requested meanwhile wins.
  Future<void> setDemoRigWanted(
    bool wanted, {
    required double latitudeDeg,
    required double longitudeDeg,
  }) async {
    _demoRigWanted = wanted;
    _demoRigLatitude = latitudeDeg;
    _demoRigLongitude = longitudeDeg;
    final current = state;
    if (wanted && current is DemoBackend) {
      current.moveSite(latitudeDeg: latitudeDeg, longitudeDeg: longitudeDeg);
    }
    final resting = current.hostPlace.offersLink;
    if (!resting || (current.hostPlace == HostPlace.demo) == wanted) return;
    final next = _restingBackend();
    try {
      // The current generation, not a new one: this must never supersede a
      // connect or disconnect the operator asked for.
      await _swapBackend(
        next,
        expectedCurrent: current,
        authorityGeneration: _transitionGeneration,
      );
    } on Object {
      if (!identical(state, next)) next.dispose();
      rethrow;
    }
    Log.info(
      '[BackendNotifier] ${wanted ? 'Started' : 'Stopped'} the demo rig',
      source: 'BackendNotifier',
    );
  }

  /// Connect to a remote server and wait for the WebSocket event stream.
  ///
  /// When `collaborationViewerId` and `collaborationDisplayName` are
  /// supplied, the backend will emit a `collaboration.join` frame after
  /// the WS upgrade completes so the server can populate its viewer slot
  /// list. The server overrides the viewerId with the authenticated
  /// principal's digest when auth is enabled; supplying it from
  /// the client is still useful for (a) unauthenticated deployments and
  /// (b) keeping the wire shape consistent.
  bool _lastConnectTokenRejected = false;

  /// True when the most recent [connect] failed because the host refused the
  /// access token, as opposed to not answering.
  bool get lastConnectTokenRejected => _lastConnectTokenRejected;

  Future<void> connect(
    String host,
    int port, {
    String? authToken,
    String scheme = 'http',
    String? pinnedFingerprint,
    String? collaborationViewerId,
    String? collaborationDeviceName,
    String? collaborationDisplayName,
  }) async {
    final transitionGeneration = ++_transitionGeneration;
    _lastConnectTokenRejected = false;
    // [scheme] is `'http'` for LAN and `'https'` for a TLS-fronted tailnet /
    // Internet endpoint; NetworkBackend derives `ws`/`wss` from it. The
    // backend itself classifies [host] as LAN vs tailnet (via TailnetDetector)
    // and tunes its request/heartbeat/connection timeouts accordingly — LAN
    // behaviour is unchanged, remote sessions get longer ceilings to ride out
    // DERP-relay latency. [pinnedFingerprint], when supplied (paired rig),
    // makes the `/api/info` handshake fail closed on identity mismatch.
    final backend = _networkBackendFactory(
      serverHost: host,
      serverPort: port,
      webSocketPort: port,
      scheme: scheme,
      pinnedFingerprint: pinnedFingerprint,
      authToken: authToken,
      autoConnectWebSocket: false,
    );
    if (collaborationViewerId != null && collaborationDisplayName != null) {
      backend.setCollaborationIdentity(
        viewerId: collaborationViewerId,
        deviceName: collaborationDeviceName ?? collaborationDisplayName,
        displayName: collaborationDisplayName,
      );
    }
    // Install the connecting backend up front so the UI can render a
    // truthful "connecting" state (networkBackendConnectionStateProvider
    // subscribes to its connectionStateStream). If the handshake does not
    // reach a live connection we roll this back to an authoritative
    // DisconnectedBackend below — a refused/failed connection must never be
    // left installed where a non-null `remoteHost` reads as "connected".
    try {
      await _swapBackend(backend, authorityGeneration: transitionGeneration);
    } catch (_) {
      // The candidate was never installed, so the notifier will never own or
      // dispose it. Release its HTTP client/controllers here (notably when an
      // active sequence correctly blocks changing hosts).
      if (!identical(state, backend)) backend.dispose();
      rethrow;
    }

    _throwIfSuperseded(backend, transitionGeneration);

    Object? failure;
    StackTrace? failureStack;
    try {
      await backend.connect();
    } catch (e, stackTrace) {
      failure = e;
      failureStack = stackTrace;
    }

    _throwIfSuperseded(backend, transitionGeneration);

    // NetworkBackend.connect() records handshake failures in its
    // connectionState rather than throwing: a refused `/api/info` probe, a
    // version mismatch, and a pinned-identity mismatch all resolve without an
    // exception. So the authoritative success signal is the live connection
    // state — not the absence of a thrown error, and not `backend is
    // NetworkBackend`. Only a `connected` state means the session is live.
    final connectionState = backend.connectionState;
    final connected =
        failure == null && connectionState == BackendConnectionState.connected;
    _lastConnectTokenRejected = !connected && backend.isAuthTokenRejected;

    if (connected) {
      Log.info(
        '[BackendNotifier] NetworkBackend connected to $scheme://$host:$port '
        '(auth=${authToken != null && authToken.isNotEmpty}, '
        'remote=${backend.isRemoteHost}, '
        'pinned=${pinnedFingerprint != null && pinnedFingerprint.isNotEmpty})',
        source: 'BackendNotifier',
      );
      return;
    }

    Log.error(
      '[BackendNotifier] NetworkBackend connect to $scheme://$host:$port did '
      'not reach a live connection (state=${connectionState.name}); rolling '
      'back to disconnected',
      source: 'BackendNotifier',
      error: failure,
      stackTrace: failureStack,
    );

    // Roll back to an authoritative disconnected state. Disposing the failed
    // backend (inside the swap) cancels its pending reconnect timer, closes
    // its event/state controllers, and releases the owned HTTP client so
    // nothing keeps retrying in the background after we report failure.
    await _rollbackFailedConnect(backend, transitionGeneration);

    // Surface the failure so callers see a refused connection as a failure
    // (and can keep the action retryable) instead of a silent success. The
    // original cause is preserved when one was thrown; otherwise we synthesize
    // a recoverable connection error describing the terminal handshake state.
    if (failure != null) {
      Error.throwWithStackTrace(failure, failureStack ?? StackTrace.current);
    }
    final refusal = backend.connectRefusal;
    if (refusal != null) throw refusal;
    throw SkotiqError(
      category: BackendErrorCategory.connection,
      message:
          'Connection to $scheme://$host:$port did not complete '
          '(state=${connectionState.name}).',
      userMessage:
          'Could not connect to the server at $host:$port. Check the address '
          'and that the server is running, then try again.',
      isRecoverable: true,
    );
  }

  /// Swap the failed [backend] out for a fresh resting backend. Best
  /// effort: if the device-service quiesce that [_swapBackend] performs throws,
  /// force an authoritative disconnected state anyway (disposing the failed
  /// backend directly) so a failed connect never leaves the stale backend
  /// installed — even when teardown itself misbehaves.
  Future<void> _rollbackFailedConnect(
    SkotiqBackend backend,
    int transitionGeneration,
  ) async {
    if (!_ownsTransition(backend, transitionGeneration)) return;
    final disconnected = _restingBackend();
    try {
      await _swapBackend(
        disconnected,
        expectedCurrent: backend,
        authorityGeneration: transitionGeneration,
      );
    } on BackendTransitionSupersededException {
      disconnected.dispose();
      return;
    } on Object catch (e, stackTrace) {
      Log.error(
        '[BackendNotifier] Rollback swap failed; forcing disconnected state: '
        '$e',
        source: 'BackendNotifier',
        error: e,
        stackTrace: stackTrace,
      );
      if (_ownsTransition(backend, transitionGeneration)) {
        backend.dispose();
        state = _restingBackend();
      }
    }
  }

  /// Disconnect from server and quiesce in-flight device operations first.
  /// The client then rests on the demo rig when it is turned on.
  Future<void> disconnect() async {
    final transitionGeneration = ++_transitionGeneration;
    final resting = _restingBackend();
    try {
      await _swapBackend(resting, authorityGeneration: transitionGeneration);
    } on Object {
      if (!identical(state, resting)) resting.dispose();
      rethrow;
    }
  }

  /// Flush host- or remote-owned sequence edits before the application exits.
  /// Unlike a normal backend swap, shutdown must surface a failed flush so the
  /// window can remain open instead of silently discarding the last edit.
  Future<void> prepareForShutdown() =>
      RemoteSequenceEditorSyncLifecycle.prepareForBackendSwap(
        state,
        requireSuccess: true,
      );

  /// Use local FFI backend (for Desktop/Headless)
  Future<void> useLocalBackend() async {
    final transitionGeneration = ++_transitionGeneration;
    final database = _ref.read(databaseProvider);
    // Share the container's sidecar service so the capture path's
    // fire-and-forget writes and the backend's on-demand reads use one
    // in-flight map — a frame being written as the UI asks for it is decoded
    // once — and so sidecar failures reach the structured logger.
    final backend = FfiBackend(
      database: database,
      thumbnailSidecars: _ref.read(thumbnailSidecarServiceProvider),
      onEventsLost: (_) => announceNativeEventsLost(
        hub: _ref.read(hostMutationEventHubProvider),
        notifications: _ref.read(uiNotificationProvider.notifier),
      ),
    );
    try {
      await _swapBackend(backend, authorityGeneration: transitionGeneration);
    } catch (_) {
      backend.dispose();
      rethrow;
    }
  }

  /// Quiesce the outgoing [DeviceService], reset equipment notifiers, then
  /// dispose the old backend. Fail-closed: quiesce timeout propagates so
  /// callers know the swap did not complete cleanly.
  Future<void> _swapBackend(
    SkotiqBackend newBackend, {
    SkotiqBackend? expectedCurrent,
    int? authorityGeneration,
  }) {
    final operation = _swapTail.then<void>((_) async {
      void ensureAuthority() {
        if ((expectedCurrent != null && !identical(state, expectedCurrent)) ||
            (authorityGeneration != null &&
                authorityGeneration != _transitionGeneration)) {
          throw const BackendTransitionSupersededException();
        }
      }

      ensureAuthority();
      await _performBackendSwap(newBackend, ensureAuthority: ensureAuthority);
    });
    // A rejected transition must not poison the queue; the next explicit
    // operator request still needs to run.
    _swapTail = operation.then<void>((_) {}, onError: (_, __) {});
    return operation;
  }

  Future<void> _performBackendSwap(
    SkotiqBackend newBackend, {
    required void Function() ensureAuthority,
  }) async {
    final oldBackend = state;
    if (identical(oldBackend, newBackend)) {
      return;
    }

    if (_ref.exists(flatWizardProvider) &&
        _ref.read(flatWizardProvider.notifier).localRunActive) {
      throw StateError(
        'Finish or cancel flat capture before changing the imaging host.',
      );
    }

    final launchInFlight = _ref.read(sequenceLaunchInFlightProvider);
    if (launchInFlight) {
      throw StateError(
        'Cannot change imaging host while a sequence launch is in progress. '
        'Wait for the launch to finish, then stop the sequence before '
        'disconnecting or switching hosts.',
      );
    }

    final executionState = _ref.read(sequenceExecutionStateProvider);
    final outgoingHostIsControllable =
        oldBackend.hostPlace != HostPlace.none &&
        (oldBackend.remoteHost?.link.connectionState ??
                BackendConnectionState.connected) ==
            BackendConnectionState.connected;
    final leavingRemoteHost =
        oldBackend.hostPlace.isLinked && newBackend.hostPlace.offersLink;
    if (outgoingHostIsControllable &&
        executionState.isBusy &&
        !leavingRemoteHost) {
      throw StateError(
        'Cannot change imaging host while the sequencer is '
        '${executionState.name}. Stop the active sequence first so control '
        'cannot be lost or transferred to a different rig.',
      );
    }

    // Give the remote sequence editor a chance to persist its latest dirty
    // document while the outgoing NetworkBackend is still usable. Doing this
    // after `state = newBackend` is too late: the old transport is disposed as
    // part of the swap and a listener cannot complete its HTTP request.
    await RemoteSequenceEditorSyncLifecycle.prepareForBackendSwap(oldBackend);
    ensureAuthority();

    try {
      await DeviceServiceLifecycle.prepareForBackendSwap();
    } on Object catch (e, stackTrace) {
      Log.error(
        '[BackendNotifier] DeviceService quiesce failed during backend swap: $e',
        source: 'BackendNotifier',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    }
    ensureAuthority();

    resetAllEquipmentStateNotifiers(_ref.container);

    // Completed/failed progress belongs to the outgoing imaging host. When an
    // unreachable remote is explicitly abandoned we also clear its last known
    // live state; the remote rig may continue independently, but this client
    // must never offer run controls against the replacement backend.
    _ref.read(runRecordProvider.notifier).resetForHostChange();

    oldBackend.dispose();
    state = newBackend;
    for (final backend in [oldBackend, newBackend]) {
      if (backend is DemoBackend) unawaited(_forgetDemoFrames(backend));
    }
  }

  /// The demo's scratch frames are deleted with it, and a demo the app quit
  /// in left them deleted too: their rows would list frames that are gone.
  /// Rows of frames kept in the captures folder stay.
  Future<void> _forgetDemoFrames(DemoBackend demo) async {
    try {
      final folder = await demo.scratchFolderPath();
      final removed = await _ref
          .read(databaseProvider)
          .imagesDao
          .deleteImagesUnder(folder);
      if (removed > 0) {
        Log.info(
          '[BackendNotifier] Forgot $removed demo rig scratch frames',
          source: 'BackendNotifier',
        );
      }
    } on Object catch (e) {
      Log.warning(
        '[BackendNotifier] Could not forget the demo rig scratch frames: $e',
        source: 'BackendNotifier',
      );
    }
  }

  bool _ownsTransition(SkotiqBackend backend, int transitionGeneration) =>
      transitionGeneration == _transitionGeneration &&
      identical(state, backend);

  void _throwIfSuperseded(SkotiqBackend backend, int transitionGeneration) {
    if (!_ownsTransition(backend, transitionGeneration)) {
      throw const BackendTransitionSupersededException();
    }
  }

  @override
  void dispose() {
    state.dispose();
    super.dispose();
  }
}

/// The backend of this process: [FfiBackend] where the rig is this machine
/// (desktop, headless host), [NetworkBackend] while linked to an imaging host,
/// and [DisconnectedBackend] on a client that is not linked (the phone's
/// start).
final backendProvider = StateNotifierProvider<BackendNotifier, SkotiqBackend>((
  ref,
) {
  return BackendNotifier(ref);
});

/// True while this process is linked to an imaging host on another machine.
///
/// For what a control says or whether a local-only action is offered. Which
/// store serves host data is a [hostRoleProvider] (`host_role.dart`), never a
/// test of this flag.
final isRemoteModeProvider = Provider<bool>(
  (ref) => ref.watch(backendProvider).hostPlace.isLinked,
);

/// True when the imaging host's data is another machine's: this process was
/// launched as a client of an imaging host (the phone app, or a desktop
/// started with `--remote-host`), or it is linked to one now.
///
/// The launch role is fixed at launch, so this differs from
/// [isRemoteModeProvider] for the whole of a client's life before its first
/// handshake and again whenever the link drops. A surface that decides WHOSE
/// database it is editing reads this: a client that is not linked owns none
/// of the host's rows, and a row it writes locally is one no dawn job reads.
/// The phone's demo rig is a client too.
final isRemoteClientProvider = Provider<bool>((ref) {
  return !ref.watch(launchRoleProvider).ownsRig ||
      ref.watch(isRemoteModeProvider);
});

// The active backend narrowed to one role interface. A consumer depends on
// the smallest role it needs; every role provider watches [backendProvider],
// so replacing the backend reaches every dependent.

/// Device-control slice of the active backend. See [DeviceBackend].
final deviceBackendProvider = Provider<DeviceBackend>((ref) {
  return ref.watch(backendProvider);
});

/// Guiding slice of the active backend. See [GuidingBackend].
final guidingBackendProvider = Provider<GuidingBackend>((ref) {
  return ref.watch(backendProvider);
});

/// Image-processing slice of the active backend. See [ImagingBackend].
final imagingBackendProvider = Provider<ImagingBackend>((ref) {
  return ref.watch(backendProvider);
});

/// Sequencer slice of the active backend. See [SequencerBackend].
final sequencerBackendProvider = Provider<SequencerBackend>((ref) {
  return ref.watch(backendProvider);
});

/// Profiles + persistent-settings slice of the active backend.
/// See [ProfileSettingsBackend].
final profileSettingsBackendProvider = Provider<ProfileSettingsBackend>((ref) {
  return ref.watch(backendProvider);
});

/// Cross-cutting diagnostics slice (event streams, dispose, plugin dispatch
/// flag, internet geolocation). See [DiagnosticsBackend].
final diagnosticsBackendProvider = Provider<DiagnosticsBackend>((ref) {
  return ref.watch(backendProvider);
});

/// What only the process the rig is wired to can do (see
/// [HostLocalBackend]), or null on a linked client. The demo rig and an
/// unlinked client answer with their own refusal.
final hostLocalBackendProvider = Provider<HostLocalBackend?>((ref) {
  final backend = ref.watch(backendProvider);
  return backend is HostLocalBackend ? backend as HostLocalBackend : null;
});

/// Surface the WebSocket-level connection state of the current
/// [NetworkBackend] as a Riverpod stream. Distinct from OS-level WiFi
/// state (NetworkService) so the chip in the mobile UI can render the
/// two signals separately and stop conflating "WiFi up" with "WebSocket
/// alive".
///
/// Emits [BackendConnectionState.disconnected] when the active backend
/// is not a [NetworkBackend] (local FFI mode, or no session). Always
/// seeded with the current value so the indicator doesn't flash empty
/// on first build.
final networkBackendConnectionStateProvider =
    StreamProvider<BackendConnectionState>((ref) {
      final link = ref.watch(backendProvider).remoteHost?.link;
      if (link == null) {
        return Stream<BackendConnectionState>.value(
          BackendConnectionState.disconnected,
        );
      }
      // Prepend the current value so subscribers see the seed immediately
      // rather than waiting for the next transition.
      final controller = StreamController<BackendConnectionState>();
      controller.add(link.connectionState);
      final sub = link.connectionStateStream.listen(
        controller.add,
        onError: controller.addError,
        onDone: controller.close,
      );
      ref.onDispose(() {
        sub.cancel();
        controller.close();
      });
      return controller.stream;
    });

/// Whether the active backend can actually carry a command to an executor
/// right now.
///
/// Not the same question as [networkBackendConnectionStateProvider], which
/// reports `disconnected` for a perfectly healthy local host. A remote
/// controller whose host has gone away still holds a `NetworkBackend`
/// instance, so backend *type* alone cannot answer it either.
///
/// Run-control surfaces read this to avoid offering a Start button against an
/// unreachable host.
final backendCanCommandProvider = Provider<bool>((ref) {
  final backend = ref.watch(backendProvider);
  if (backend.hostPlace == HostPlace.none) return false;
  if (backend.remoteHost != null) {
    return ref.watch(networkBackendConnectionStateProvider).valueOrNull ==
        BackendConnectionState.connected;
  }
  return true;
});
