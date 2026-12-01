import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:http/http.dart' as http;
import 'package:skotiq_bridge/skotiq_bridge.dart'
    show
        ApiFloorSample,
        ApiNightScore,
        ApiNightSky,
        ApiNightTarget,
        ApiReviewLimits,
        ApiReviewedFrame,
        ApiSchedulerTarget,
        ApiScoringWeights,
        ApiTargetScoreNow;
import '../database/database.dart';
import '../models/autofocus_progress.dart';
import '../models/backend/host_runtime_update.dart';
import '../models/defect_map.dart';
import '../models/depthlock/depthlock_anchor.dart';
import '../models/depthlock/depthlock_models.dart';
import '../models/equipment/guider_for_move.dart';
import '../models/equipment/known_devices.dart';
import '../models/equipment_profile.dart';
import '../models/imaging/autofocus_request.dart';
import '../models/imaging/imaging_models.dart';
import '../models/imaging/stack_and_share_models.dart';
import '../models/live_view/live_view_frame.dart';
import '../models/meridian_flip_settings.dart';
import '../models/mount_guard.dart';
import '../models/notification/transport_configs.dart';
import '../models/phd2_models.dart';
import '../models/planning/project.dart';
import '../models/planning/project_progress.dart';
import '../models/planning/target_suggestion.dart';
import '../models/plate_solver.dart';
import '../models/replay_decision.dart';
import '../models/scheduler/integration_goal.dart';
import '../models/scheduler/scheduler_decision.dart';
import '../models/scheduler/target_constraint.dart';
import '../models/science/science_models.dart';
import '../models/sequence/sequence_models.dart';
import '../models/sequencer/host_scheduled_start.dart';
import '../models/site/location_settings.dart';
import '../models/backup/restore_mode.dart';
import '../models/notification/home_assistant_discovery_config.dart';
import '../models/notification/home_assistant_host_settings.dart';
import '../models/imaging/night_report.dart';
import '../models/imaging/project_growth.dart' show HostNightReview;
import '../models/notification/host_transport_config.dart';
import '../models/notification/notification_categories.dart';
import '../utils/atomic_file.dart';
import '../utils/logging_service.dart';
import '../utils/resilient_poll_stream.dart' show StandingRefusal;
import 'phd2_probe.dart';
import '../models/site/horizon_profile.dart';
import 'roles/host_data/host_link.dart';
import 'frame_review.dart';
import 'target_scoring.dart';
import 'skotiq_backend.dart';
import 'bridge_event_codec.dart';
import 'bridge_events.dart' as bridge show EquipmentEvent_PropertyChanged;
// TailnetDetector is the single source of truth for host reachability
// classification (LAN vs Tailscale tailnet vs public). Reused here so the
// scheme/timeout tuning matches the QR/pairing validator exactly.
import 'package:skotiq_remote_protocol/client.dart'
    show TailnetDetector, getHostInfo;
import 'package:skotiq_remote_protocol/codec.dart';
import 'package:skotiq_remote_protocol/wire.dart';
import 'package:path/path.dart' as p;
import '../models/settings/app_settings.dart' as models;
import '../settings/app_settings_codec.dart';
import '../settings/app_settings_state.g.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:web_socket_channel/io.dart';

import '../errors/skotiq_error.dart' as dart_error;
import 'remote_display_jpeg.dart';
import '../errors/skotiq_exception.dart'
    show ImagingException, IoException, ValidationException;
import '../models/calibration/calibration_library_models.dart';
import '../models/forensics/frame_forensics.dart';
import '../models/notes/journal_note.dart';
import '../models/backend/backend_types.dart';
import '../models/backend/remote_catalog_models.dart';
import '../models/backend/remote_session_status.dart';
import '../models/imaging/session_status.dart';
import '../models/backend/remote_stacked_result.dart';
import '../models/backend/remote_update_models.dart';
import '../models/backend/backend_connection_state.dart';
import '../models/science/period_analysis_models.dart';
import '../models/imaging/live_stacking_models.dart';
import '../models/calibration/eon_status.dart';
import '../models/sync/sync_models.dart';

// The rows the host writes and this client reads.
export 'package:skotiq_remote_protocol/wire_models.dart';

import '../models/disk_space.dart';
import '../errors/server_error.dart';
import '../models/imaging/plate_solve_wire.dart';
part 'network_backend/remote_operations.dart';
part 'network_backend/remote_calibration_catalog_operations.dart';
part 'network_backend/remote_database_plugin_operations.dart';
part 'network_backend/remote_log_operations.dart';
part 'network_backend/remote_live_view_operations.dart';
part 'network_backend/domain_operations.dart';
part 'network_backend/session_science_operations.dart';
part 'network_backend/planning_accessory_operations.dart';
part 'network_backend/observing_list_operations.dart';
part 'network_backend/device_operations.dart';
part 'network_backend/guiding_operations.dart';
part 'network_backend/sequencer_operations.dart';
part 'network_backend/stacking_operations.dart';
part 'network_backend/depthlock_operations.dart';
part 'network_backend/mount_guard_operations.dart';
part 'network_backend/imaging_profile_operations.dart';
part 'network_backend/webrtc_subscription.dart';
part 'network_backend/connection_lifecycle.dart';
part 'network_backend/event_tracking.dart';
part 'network_backend/http_transport.dart';
part 'network_backend/wire_decoding.dart';
part 'network_backend/host_weather.dart';
part 'network_backend/host_replay_debug.dart';
part 'network_backend/host_calibration_frames.dart';
part 'network_backend/host_run_state.dart';
part 'network_backend/host_notes.dart';
part 'network_backend/host_history.dart';
part 'network_backend/host_rig_settings.dart';
part 'network_backend/host_pointing.dart';
part 'network_backend/host_secondary_rig.dart';
part 'network_backend/host_runtime_mirror.dart';
part 'network_backend/host_sequence_library.dart';
part 'network_backend/host_post_session.dart';
part 'network_backend/host_planning_data.dart';
part 'network_backend/host_live_stack.dart';
part 'network_backend/host_night_control.dart';
part 'network_backend/host_control_session.dart';
part 'network_backend/host_sky_atlas.dart';
part 'network_backend/host_transients.dart';
part 'network_backend/host_science.dart';
part 'network_backend/host_updates.dart';
part 'network_backend/host_notifications.dart';
part 'network_backend/host_plugins.dart';
part 'network_backend/host_logs.dart';
part 'network_backend/host_cloud_sync.dart';
part 'network_backend/host_catalogs.dart';
part 'network_backend/host_backups.dart';
part 'network_backend/host_profiles.dart';
part 'network_backend/host_focus_models.dart';
part 'network_backend/host_files.dart';
part 'network_backend/host_flat_wizard.dart';
part 'network_backend/host_forensics.dart';
part 'network_backend/host_device_control.dart';
part 'network_backend/host_imaging_records.dart';
part 'network_backend/host_calibration_tools.dart';
part 'network_backend/host_mosaics.dart';
part 'network_backend/host_stack_and_share.dart';

/// The link to an imaging host on another machine: its address, the HTTP and
/// WebSocket connection, authentication and the event stream. The host roles
/// (`network_backend/host_*.dart`) and [NetworkBackend] are built on it.
abstract class NetworkBackendTransport {
  static const _requestIdHeader = 'x-request-id';

  final String serverHost;
  final int serverPort;
  final int webSocketPort;

  /// URL scheme for the REST/SSE transport: `'http'` (plaintext, the LAN
  /// default) or `'https'` (TLS, used when the server is exposed over a
  /// tailnet / the wider Internet and presents a certificate). The WebSocket
  /// scheme is derived from this: `https` ⇒ `wss`, `http` ⇒ `ws` (see
  /// [_wsScheme]). Normalised to lower-case in the constructor and validated
  /// to be exactly one of the two accepted values — an unrecognised scheme
  /// throws rather than silently defaulting.
  final String scheme;

  /// Optional server-identity fingerprint pinned by the client (typically the
  /// `shortServerFingerprint` carried in the pairing QR / saved-server
  /// record). When non-null and non-empty, the `/api/info` handshake verifies
  /// the server's advertised `fingerprint` matches before the WebSocket is
  /// opened; a mismatch is a fail-closed terminal error (the connection is
  /// refused and the state goes to [BackendConnectionState.error]) so a
  /// man-in-the-middle on a hostile network cannot impersonate the rig the
  /// operator paired with. Null disables pinning (LAN / first-pair flows where
  /// the fingerprint is not yet known).
  final String? pinnedFingerprint;

  String? authToken;
  final Future<String?> Function()? refreshAuthToken;
  final Duration webSocketHeartbeatInterval;
  final Duration webSocketHeartbeatTimeout;

  /// Per-request timeout applied to the JSON HTTP helpers' transient-retry
  /// wrapper ([_retryableRequest]). Defaults are tuned in the constructor:
  /// LAN connections get a 30 s ceiling; remote (tailnet / Internet)
  /// connections traverse a relay or DERP hop with higher and more variable
  /// latency, so they get a longer one and a slow-but-alive link is not torn
  /// down mid-request.
  final Duration requestTimeout;

  /// `true` iff [serverHost] is a Tailscale *endpoint* — a tailnet IP literal
  /// (`100.64.0.0/10` or `fd7a:115c::/32`) OR a MagicDNS `*.ts.net` hostname
  /// (see [TailnetDetector.isTailscaleEndpoint]). Drives the remote-tuned
  /// timeout defaults and lets callers/telemetry distinguish a LAN session
  /// from one riding the tailnet. LAN, loopback, mDNS `.local`, and public
  /// hosts are all `false`.
  ///
  /// MagicDNS `*.ts.net` names count as remote: they traverse the same
  /// DERP-relayed path as a `100.x` literal and need the same relaxed timeouts.
  final bool isRemoteHost;

  WebSocketChannel? _wsChannel;
  StreamSubscription? _wsSubscription;
  Timer? _webSocketHeartbeatTimer;
  final StreamController<SkotiqEvent> _eventController =
      StreamController<SkotiqEvent>.broadcast();
  final StreamController<Map<String, dynamic>> _pushNotificationController =
      StreamController<Map<String, dynamic>>.broadcast();

  final StreamController<Map<String, dynamic>> _polarAlignController =
      StreamController<Map<String, dynamic>>.broadcast();

  /// True for the stand-in host of a client that is not linked: every request
  /// throws [HostNotLinkedException] before any socket is opened.
  final bool _refusesEveryCall;

  /// Persistent HTTP client for connection reuse.
  /// Using a single client avoids TCP connection churn and enables
  /// keep-alive connections for better performance.
  ///
  /// Why: dart:io `HttpClient` is retained for the binary streaming paths
  /// (image thumbnail/download, raw image bytes, FITS write) that rely on
  /// chunked response streaming. The JSON helper layer below uses
  /// `package:http` so it can be injected with a `MockClient` in tests.
  late final HttpClient _httpClient;

  /// `package:http` client used by the JSON HTTP helpers (`_get`, `_post`,
  /// `_put`, `_delete`, `_downloadBytes`, `_postRaw`, `_postRawBytes`, and
  /// `_checkServerCompatibility`). Injectable so tests can substitute a
  /// `MockClient` without spinning up a real HTTP server.
  final http.Client _http;

  /// Whether `_http` was constructed internally and therefore must be closed
  /// in `dispose`. When a caller injects a client (e.g. a test fake), the
  /// caller owns its lifecycle.
  final bool _ownsHttpClient;

  BackendConnectionState _connectionState = BackendConnectionState.disconnected;
  final StreamController<BackendConnectionState> _connectionStateController =
      StreamController<BackendConnectionState>.broadcast();
  int _reconnectAttempt = 0;
  int _connectGeneration = 0;
  Timer? _reconnectTimer;
  DateTime? _lastWebSocketMessageAt;
  bool _disposed = false;
  bool _disconnecting = false;
  bool _webSocketHeartbeatPausedForLifecycle = false;
  int _requestCounter = 0;
  final List<void Function()> _disposeCallbacks = [];

  /// Registers [callback] to run once when this backend is disposed.
  /// If already disposed, runs immediately.
  void registerOnDispose(void Function() callback) {
    if (_disposed) {
      callback();
      return;
    }
    _disposeCallbacks.add(callback);
  }

  /// In-flight connect/disconnect requests keyed by `<deviceType>:<deviceId>`.
  /// A slow connect can otherwise be re-issued by an impatient UI (or by the
  /// connect dialog firing twice), piling duplicate POSTs onto the host's
  /// serial bus. While a connect is pending we return the SAME future instead
  /// of sending a second POST. Connect/disconnect deliberately do NOT use the
  /// retry path, so a request that times out is never auto-resent — host-side
  /// idempotency + non-retry together stop the serial-mount pile-up.
  final Map<String, Future<void>> _inFlightConnectOps = {};

  /// Latches `true` the first time a connection attempt reaches the
  /// `connected` state. Used to distinguish the initial-handshake `connecting`
  /// transition from subsequent `reconnecting` attempts so the UI can render
  /// distinct messaging on each.
  bool _hasEverConnected = false;

  /// The auth token the host last told us is invalid (`403 Invalid
  /// authentication token`). Non-null ⇒ every further request with the same
  /// token is guaranteed to fail, so we fail fast locally instead of
  /// feeding the server's auth-failure rate limiter (which escalates the
  /// whole client into `429` lockouts). Cleared when [authToken] changes or
  /// on an explicit reconnect. Distinct from [_authRejected]: this is the
  /// definitive "token itself is dead" signal, so HTTP callers consult it
  /// too.
  String? _rejectedAuthToken;

  /// Terminal auth-failure latch for the connection lifecycle. Set when the
  /// server rejects our credentials — either an HTTP `403 Invalid
  /// authentication token` or a WebSocket upgrade refused with `403` —
  /// because retrying the same credentials cannot succeed and every retry
  /// deepens the server-side auth lockout. Puts the backend in
  /// [BackendConnectionState.error] until an explicit reconnect clears it.
  bool _authRejected = false;

  /// Identity payload sent on `collaboration.join` after the WS
  /// handshake completes. The server overrides the `viewerId` with the
  /// authenticated principal's digest but we still send our
  /// derived value so the wire shape stays unchanged for hosts that
  /// pre-date the override and so the server can log impersonation
  /// attempts when our identity doesn't match. Display name appears in
  /// the viewer slot list on the desktop UI; defaults are derived in the
  /// mobile bootstrap and injected via [collaborationIdentity].
  String? _collaborationViewerId;
  String? _collaborationDeviceName;
  String? _collaborationDisplayName;

  // Ping/pong round-trip latency tracking. The WebSocket heartbeat already
  // exchanges {type:"ping"} / {type:"pong"} every `webSocketHeartbeatInterval`,
  // so this just records the send timestamp and computes the delta when the
  // matching pong arrives. We don't attach an id to pings (the server replies
  // to every ping with a single pong), so we just keep the most recent send
  // timestamp.
  DateTime? _pendingPingSentAt;
  Duration? _lastLatency;

  // When the oldest heartbeat ping still waiting for its pong was sent. Unlike
  // [_pendingPingSentAt] a newer ping does not move it, so a host that stops
  // answering ages here instead of looking fresh every heartbeat.
  DateTime? _oldestUnansweredPingAt;
  final StreamController<Duration> _latencyController =
      StreamController<Duration>.broadcast();

  // Client-side event sequencing + replay state.
  //
  // `_lastSeenEventSeq` is the monotonic seq of the most recent event we
  // accepted from the server. Null until the first event with a non-null
  // seq is observed (which is also the cursor we send back as `?since=`
  // on a reconnect to ask the server to replay anything we missed).
  //
  // `_serverInstanceId` is the UUID the server stamps on every outbound
  // event; a change in this value means the server restarted and our
  // cached seq cursor is now meaningless (the new server starts counting
  // from 0).
  //
  // `_previousServerInstanceId` snapshots the last instance we successfully
  // attached to so that, on the NEXT reconnect, we can compare against
  // whatever the new server advertises and reset the cursor if they
  // differ. This is the reactive path; the in-band check inside the WS
  // message handler covers the rarer "instance changes mid-stream" case.
  int? _lastSeenEventSeq;
  String? _serverInstanceId;
  String? _previousServerInstanceId;

  /// Heartbeat-timeout default for LAN sessions. The watchdog tears the
  /// socket down if no frame (including the server's pong) arrives within this
  /// window. 45 s tolerates a few missed 15 s heartbeats on a flaky LAN.
  static const Duration _lanHeartbeatTimeout = Duration(seconds: 45);

  /// Heartbeat-timeout default for remote (tailnet / Internet) sessions. A
  /// DERP-relayed tailnet hop can stall for several seconds during a network
  /// transition (Wi-Fi→cellular handoff, NAT rebind) without the session
  /// actually being dead; a 90 s window rides those out instead of forcing a
  /// full reconnect cycle the operator would see as a dropout.
  static const Duration _remoteHeartbeatTimeout = Duration(seconds: 90);

  /// TCP connection-establishment timeout for the binary-streaming
  /// [HttpClient]. LAN: 10 s. Remote: 20 s (a cold tailnet path may need a
  /// DERP handshake before the first byte).
  static const Duration _lanConnectionTimeout = Duration(seconds: 10);
  static const Duration _remoteConnectionTimeout = Duration(seconds: 20);

  /// Per-request ceiling for the JSON helper retry wrapper. LAN: 30 s
  /// (unchanged). Remote: 60 s.
  static const Duration _lanRequestTimeout = Duration(seconds: 30);
  static const Duration _remoteRequestTimeout = Duration(seconds: 60);

  NetworkBackendTransport({
    required this.serverHost,
    this.serverPort = kDefaultHeadlessPort,
    // WebSocket is on same port as HTTP
    this.webSocketPort = kDefaultHeadlessPort,
    String scheme = 'http',
    this.pinnedFingerprint,
    this.authToken,
    this.refreshAuthToken,
    Duration? webSocketHeartbeatInterval,
    Duration? webSocketHeartbeatTimeout,
    Duration? requestTimeout,
    Duration? connectionTimeout,
    http.Client? httpClient,
    bool autoConnectWebSocket = true,
    bool refusesEveryCall = false,
  }) : _refusesEveryCall = refusesEveryCall,
       scheme = _normalizeScheme(scheme),
       isRemoteHost = TailnetDetector.isTailscaleEndpoint(serverHost),
       webSocketHeartbeatInterval =
           webSocketHeartbeatInterval ?? const Duration(seconds: 15),
       // Remote/LAN-aware timeout defaults. When the caller passes an explicit
       // value it always wins (tests, advanced config); otherwise we pick the
       // ceiling appropriate to the host's reachability tier.
       webSocketHeartbeatTimeout =
           webSocketHeartbeatTimeout ??
           (TailnetDetector.isTailscaleEndpoint(serverHost)
               ? _remoteHeartbeatTimeout
               : _lanHeartbeatTimeout),
       requestTimeout =
           requestTimeout ??
           (TailnetDetector.isTailscaleEndpoint(serverHost)
               ? _remoteRequestTimeout
               : _lanRequestTimeout),
       _http = httpClient ?? http.Client(),
       _ownsHttpClient = httpClient == null {
    _httpClient = HttpClient()
      ..idleTimeout = const Duration(seconds: 30)
      ..connectionTimeout =
          connectionTimeout ??
          (isRemoteHost ? _remoteConnectionTimeout : _lanConnectionTimeout);
    // Connect WebSocket immediately. Tests that only exercise the HTTP
    // request/response path can disable this to avoid background timers
    // and reconnect storms.
    if (autoConnectWebSocket) {
      connect();
    }
  }

  /// Validate + lower-case the URL scheme. Only `http` and `https` are
  /// transports this backend speaks; anything else is a caller bug and throws
  /// (no silent coercion to a default that would mask the mistake).
  static String _normalizeScheme(String scheme) {
    final lowered = scheme.trim().toLowerCase();
    if (lowered == 'http' || lowered == 'https') {
      return lowered;
    }
    throw ArgumentError.value(
      scheme,
      'scheme',
      "NetworkBackend scheme must be 'http' or 'https'",
    );
  }

  /// WebSocket scheme derived from [scheme]: `https` ⇒ `wss`, `http` ⇒ `ws`.
  String get _wsScheme => scheme == 'https' ? 'wss' : 'ws';

  /// The URI of the request path [path] (from [_endpointPath]) with
  /// [queryParameters], in the configured [scheme]. Every REST URI is built
  /// here, so the scheme is decided in one place.
  Uri _apiUri(String path, [Map<String, String>? queryParameters]) {
    final base = buildSkotiqServerUri(
      scheme: scheme,
      host: serverHost,
      port: serverPort,
      pathAndQuery: path,
    );
    if (queryParameters == null || queryParameters.isEmpty) {
      return base;
    }
    return base.replace(
      queryParameters: {...base.queryParameters, ...queryParameters},
    );
  }

  /// The WebSocket URI of [endpoint], with the scheme derived from [scheme]
  /// and this build's release in the query, which the host requires on every
  /// upgrade.
  Uri _wsUri(ApiEndpoint endpoint, [Map<String, String>? queryParameters]) {
    final route = endpoint.route;
    if (route.method != ApiMethod.ws) {
      throw StateError('${route.signature} is not a WebSocket route');
    }
    return Uri(
      scheme: _wsScheme,
      host: serverHost,
      port: webSocketPort,
      path: route.path,
      queryParameters: {
        ...?queryParameters,
        LinkVersion.queryParameter: skotiqRelease,
      },
    );
  }

  bool get dispatchPluginNodesLocally => false;

  Stream<BackendConnectionState> get connectionStateStream =>
      _connectionStateController.stream;

  BackendConnectionState get connectionState => _connectionState;

  /// True when the host definitively rejected the current credentials —
  /// an HTTP `403 Invalid authentication token` or a refused WebSocket
  /// upgrade — and further requests are being refused locally instead of
  /// hammering the server's auth-failure rate limiter. Callers (remote
  /// session sync, background pollers) should treat this as a terminal
  /// state — surface "re-pair required" rather than scheduling retries.
  /// Cleared when the token is swapped or an explicit reconnect is
  /// requested.
  bool get isAuthTokenRejected => _authRejected;

  /// Why the last handshake refused the host for good: it runs another
  /// Skotiq release ([dart_error.HostVersionMismatchError]) or could not
  /// prove it is the paired host ([dart_error.ServerIdentityMismatchError]).
  /// Null while nothing was refused. Retrying cannot help, so the caller
  /// shows its [dart_error.SkotiqError.userMessage].
  dart_error.SkotiqError? get connectRefusal => _connectRefusal;
  dart_error.SkotiqError? _connectRefusal;

  /// What the host's `/api/info` said about itself at the last handshake:
  /// every client has to present a pairing credential. Null before the first
  /// handshake and for a host that does not say.
  bool? get hostRequiresPairing => _hostRequiresPairing;
  bool? _hostRequiresPairing;

  /// Stream of WebSocket ping/pong round-trip times. Emits a [Duration]
  /// every time the server's pong is received after we send a ping.
  /// Subscribers (e.g. the link badge) use this to
  /// surface latency to the operator. Hidden when disconnected — when
  /// the heartbeat stops firing, no new values are emitted.
  Stream<Duration> get latencyStream => _latencyController.stream;

  /// The most recent ping/pong round-trip time, or null if none has been
  /// observed yet (initial connect, or post-disconnect).
  Duration? get lastLatency => _lastLatency;

  /// How long the host has left a heartbeat ping unanswered, or null when
  /// every ping sent has had its pong.
  ///
  /// The socket can stay open while the link under it stalls: on a failing
  /// Wi-Fi link events arrive seconds late and in bursts, and the heartbeat
  /// watchdog only fires once nothing at all has arrived for its whole
  /// timeout. This is the earlier signal that the host is not keeping up.
  Duration? get unansweredPingAge {
    final sentAt = _oldestUnansweredPingAt;
    return sentAt == null ? null : DateTime.now().difference(sentAt);
  }

  /// Monotonic sequence number of the last event we accepted from
  /// the server. Null before any seq-bearing event has been received (e.g.
  /// fresh connection, or talking to a an earlier build server).
  ///
  /// Used together with [serverInstanceId] to build the `?since=N&instance=
  /// UUID` query string on a reconnect so the server can replay events we
  /// missed during the disconnect window.
  int? get lastSeenEventSeq => _lastSeenEventSeq;

  /// UUID identifying the server instance we're currently attached
  /// to. Null until the first event (or `/api/info` response) discloses
  /// it. Changes when the server restarts; observing a change is the
  /// trigger to invalidate [lastSeenEventSeq].
  String? get serverInstanceId => _serverInstanceId;

  void setCollaborationIdentity({
    required String viewerId,
    required String deviceName,
    required String displayName,
  }) => _setCollaborationIdentity(
    viewerId: viewerId,
    deviceName: deviceName,
    displayName: displayName,
  );

  Future<void> reconnectNow() => _reconnectNow();

  Future<bool> testConnection() => _testConnection();

  Future<void> connect() async {
    if (_refusesEveryCall) throw const HostNotLinkedException();
    return _connect();
  }

  void pauseWebSocketHeartbeatForAppLifecycle() =>
      _pauseWebSocketHeartbeatForAppLifecycle();

  void resumeWebSocketHeartbeatForAppLifecycle() =>
      _resumeWebSocketHeartbeatForAppLifecycle();

  Future<void> disconnect() => _disconnect();

  void dispose() => _dispose();

  Stream<SkotiqEvent> get eventStream => _eventController.stream;

  /// Implemented by the device-operations mixin. Keeping this hook on the
  /// transport base lets WebSocket equipment events invalidate discovery
  /// results without coupling the transport layer to device API details.
  void invalidateDeviceCache();

  /// Stream of push notifications received from the desktop server.
  ///
  /// Each map contains 'title', 'body', 'priority', 'eventType', 'category',
  /// and 'timestamp' fields as sent by PushNotificationService.
  Stream<Map<String, dynamic>> get pushNotificationStream =>
      _pushNotificationController.stream;
}

/// The backend of a linked client: every [SkotiqBackend] role and every host
/// role, served by the imaging host over the link.
class NetworkBackend extends NetworkBackendTransport
    with
        _NetworkBackendRemoteOperations,
        _NetworkBackendRemoteCalibrationCatalogOperations,
        _NetworkBackendRemoteDatabasePluginOperations,
        _NetworkBackendRemoteLogOperations,
        _NetworkBackendRemoteLiveViewOperations,
        _NetworkBackendDomainOperations,
        _NetworkBackendSessionScienceOperations,
        _NetworkBackendPlanningAccessoryOperations,
        _NetworkBackendDeviceOperations,
        _NetworkBackendGuidingOperations,
        _NetworkBackendSequencerOperations,
        _NetworkBackendStackingOperations,
        _NetworkBackendImagingProfileOperations,
        _NetworkBackendObservingListOperations,
        _NetworkBackendDepthLockOperations,
        _NetworkBackendMountGuardOperations,
        HostBackups,
        HostCalibrationFrames,
        HostCalibrationTools,
        HostCatalogs,
        HostCloudSync,
        HostControlSession,
        HostDeviceControl,
        HostFiles,
        HostFlatWizard,
        HostFocusModels,
        HostForensics,
        HostHistory,
        HostImagingRecords,
        HostLiveStack,
        HostLogs,
        HostNightControl,
        HostNotes,
        HostNotifications,
        HostPlanningData,
        HostPlugins,
        HostPointing,
        HostPostSession,
        HostProfiles,
        HostReplayDebug,
        HostRigSettings,
        HostRunState,
        HostRuntimeMirror,
        HostScience,
        HostSecondaryRig,
        HostSequenceLibrary,
        HostSkyAtlas,
        HostTransients,
        HostUpdates,
        HostWeather,
        HostMosaics,
        HostStackAndShare
    implements
        SkotiqBackend,
        HostLink,
        EnvironmentalStatusBackend,
        DomeStatusBackend,
        DeviceQuirksBackend,
        MountGuardBackend {
  static const _requestIdHeader = NetworkBackendTransport._requestIdHeader;

  NetworkBackend({
    required super.serverHost,
    super.serverPort,
    super.webSocketPort,
    super.scheme,
    super.pinnedFingerprint,
    super.authToken,
    super.refreshAuthToken,
    super.webSocketHeartbeatInterval,
    super.webSocketHeartbeatTimeout,
    super.requestTimeout,
    super.connectionTimeout,
    super.httpClient,
    super.autoConnectWebSocket,
  });

  /// The host of a client that is not linked to one: it never connects, and
  /// every call it is asked to make throws [HostNotLinkedException].
  NetworkBackend.unlinked()
    : super(
        serverHost: 'unlinked.invalid',
        autoConnectWebSocket: false,
        httpClient: _RefusingHttpClient(),
        refusesEveryCall: true,
      );
}

/// Thrown by every call to the host of a client that is not linked to one.
class HostNotLinkedException implements StandingRefusal {
  const HostNotLinkedException();

  @override
  String toString() =>
      'Not linked to an imaging host. This lives on the imaging computer; '
      'link to it to see it here.';
}

/// The JSON client of [NetworkBackend.unlinked]: refuses without a socket.
class _RefusingHttpClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      Future<http.StreamedResponse>.error(const HostNotLinkedException());
}
