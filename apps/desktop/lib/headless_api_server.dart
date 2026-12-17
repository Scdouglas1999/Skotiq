import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_remote_protocol/host.dart';
import 'package:skotiq_remote_protocol/wire.dart';
import 'package:skotiq_updater/skotiq_updater.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_web_socket/shelf_web_socket.dart';
import 'package:uuid/uuid.dart';

import 'headless_api/auth/cors_policy.dart';
import 'headless_api/auth/pairing_service.dart';
import 'headless_api/auth_policy.dart';
import 'headless_api/handler_timeout.dart';
import 'headless_api/handlers.dart';
import 'headless_api/handlers/rig_busy.dart' show cameraInUseField;
import 'headless_api/push/database_push_token_store.dart';
import 'headless_api/route_table.dart';
import 'headless_api/job_manager.dart';
import 'headless_api/request_context.dart' as ctx;
import 'headless_api/response_helpers.dart';
import 'headless_api/rate_limiting.dart';
import 'headless_api/session_ownership.dart';
import 'headless_api_server/event_fan_out.dart';
import 'headless_api_server/host_auth.dart';
import 'headless_api_server/http_middleware.dart';
import 'headless_api_server/socket_hub.dart';

part 'headless_api_server/rate_limit_middleware.dart';
part 'headless_api_server/handler_initialization.dart';
part 'headless_api_server/server_lifecycle.dart';

/// The host's REST and socket server. Auth ([HostAuth]), the event sockets
/// ([EventSocketHub]), the event fan-out ([EventFanOut]) and the HTTP
/// middleware ([HostHttpMiddleware]) are objects of their own; this class
/// wires them to the handlers and runs the start and stop.
class HeadlessApiServer {
  final int port;
  final ProviderContainer container;
  final bool bindLocalOnly;

  /// Whether a frame a remote client saves is also shown in this process's
  /// own image view (a desktop host with a window).
  final bool showApiCapturesInPreview;

  /// Whether this server runs inside the desktop app's window process or the
  /// headless daemon. Reported in `/api/info` (`hostMode`) so a client can say
  /// what it found.
  final SkotiqHostMode hostMode;

  /// Optional authentication token. If set, all API requests must include
  /// this token as a Bearer token in the Authorization header.
  /// Example: `Authorization: Bearer your-secret-token`
  ///
  /// Public endpoints (like /api/info) are exempt from authentication.
  final String? authToken;

  /// Whether authentication is required. When true and authToken is null,
  /// the server will generate a random token and print it to console.
  final bool requireAuth;

  /// Explicit opt-in to the legacy fully-open behavior: when true AND no
  /// tokens are configured AND no session has paired yet, EVERY endpoint is
  /// served without a bearer token. This is the deliberate trusted-LAN/dev
  /// escape hatch (`--allow-unauthenticated` / `SKOTIQ_ALLOW_UNAUTHENTICATED`)
  /// and triggers a prominent startup warning.
  ///
  /// Default (false) is FAIL CLOSED: an unconfigured server still serves the
  /// pairing/discovery/dashboard bootstrap surface (so a fresh appliance can be
  /// onboarded), but every privileged endpoint returns 401 until a token is
  /// configured or a device pairs. See [_authMiddleware].
  final bool allowUnauthenticated;

  /// Additional coarse scoped tokens. The legacy [authToken] remains an admin
  /// token. Each entry is bridged to a [HeadlessAuthGrant] via
  /// [HeadlessAuthGrant.fromCoarse] so coarse and fine-grained tokens share one
  /// resolution path.
  final Map<String, ApiScope> scopedAuthTokens;

  /// Fine-grained tokens carrying a per-resource [HeadlessAuthGrant] (e.g.
  /// "control camera but not mount"). Merged into the same constant-time token
  /// table as the coarse tokens; an entry here overrides a coarse entry with
  /// the same value.
  final Map<String, HeadlessAuthGrant> fineGrainedAuthTokens;
  final Duration webSocketHeartbeatInterval;
  final Duration webSocketHeartbeatTimeout;

  /// Extra browser/origin values allowed to issue cross-origin requests
  /// (beyond same-origin to the bound host:port). Pass as e.g.
  /// `['http://192.168.1.50:3000']`. An explicit list, never origin
  /// reflection: reflecting any origin matching host:port would let any
  /// local-loopback app bypass CORS.
  final List<String> corsAllowedOrigins;

  /// when true, every successful `POST /api/pairing/start` prints the
  /// raw pairing code to stdout (alongside the existing structured-log
  /// breadcrumb). Intended for headless operators on Pi/embedded hosts who
  /// otherwise have no way to see the code. Defaults to false because the
  /// GUI desktop bootstrap surfaces the code in its own UI.
  final bool pairingPrintCodes;

  /// Active pairing policy. [PairingMode.lanOpen] (default) lets a device on the
  /// private LAN pair with one tap and no code; [PairingMode.codeRequired]
  /// forces the code flow even on the LAN. Remote (tailnet/relay/public) clients
  /// always use the code flow regardless. Surfaced in `/api/info` so clients
  /// know whether to auto-claim or prompt for a code.
  final PairingMode pairingMode;

  /// Remote-access identifiers surfaced via `/api/info` so a client never has
  /// to read them off the appliance terminal. [tailscaleHost] is discovered
  /// from local interfaces at [start]; [relayApplianceId] is pushed in by the
  /// headless entry point via [setRelayApplianceId] when a relay uplink
  /// connects. Both null until known.
  String? _tailscaleHost;
  String? _relayApplianceId;

  /// Live snapshot of the remote-access hints for the `/api/info` view.
  ({String? tailscaleHost, String? relayApplianceId}) get remoteAccessHints =>
      (tailscaleHost: _tailscaleHost, relayApplianceId: _relayApplianceId);

  /// Called by the headless entry point when the self-hosted relay uplink
  /// reports its appliance id, so `/api/info` can surface it.
  void setRelayApplianceId(String? id) => _relayApplianceId = id;

  /// optional TLS context. When supplied, the server is bound with
  /// `shelf_io.serve(..., securityContext: tlsContext)` so the entire
  /// transport (HTTP + WebSocket upgrade) speaks HTTPS/WSS. Plain HTTP
  /// remains the default when null. The SHA-256 fingerprint surfaced via
  /// `/api/info` is rebased on the cert's SubjectPublicKeyInfo when this is
  /// set — see [_serverFingerprint].
  final SecurityContext? tlsContext;

  /// when TLS is active, the SHA-256 hex digest of the certificate's
  /// SubjectPublicKeyInfo DER. It overrides the [identitySecret] fingerprint
  /// with a cert-pinned identity anchor. Plain HTTP mode leaves this null and falls
  /// back to [identitySecret].
  final String? tlsPublicKeyFingerprint;

  /// The secret the plain-HTTP fingerprint is derived from. A linked client
  /// refuses a host whose fingerprint changed, so the host start-up passes one
  /// that survives a restart (see `hostIdentitySecret`). Without one the
  /// fingerprint holds only for this server's lifetime.
  final String? identitySecret;

  /// capacity of the in-memory ring buffer that backs WS replay on
  /// reconnect. Default 5000 events â‰ˆ 5 MB at 1 KB/event. Tuned per-deploy
  /// for memory-constrained hosts (Pi 4 / Pi 5).
  final int eventReplayBufferSize;

  HttpServer? _server;

  final LiveCollaborationSessionManager _collaborationManager =
      LiveCollaborationSessionManager();
  final EndpointRateLimiter _rateLimiter = EndpointRateLimiter();

  /// Per-token, per-route-class bucket, independent of the endpoint window so
  /// one token can hit many endpoints without exhausting one shared counter
  /// while a flood of one route class is still throttled. Keyed by the auth
  /// identity digest; unauthenticated requests never reach it.
  final TokenBucketRateLimiter _tokenBucketLimiter = TokenBucketRateLimiter();

  late final HostAuth _auth;
  late final EventSocketHub _sockets;
  late final EventFanOut _fanOut;
  late final CorsAllowList _corsAllowList;

  /// SHA-256 host fingerprint surfaced in `/api/info` and desktop QR codes.
  late final String _serverFingerprint;

  /// long-running operation manager. Autofocus, plate-solve,
  /// center-on-target, polar alignment, and similar multi-minute ops
  /// register as Jobs and return `{jobId}` immediately rather than
  /// holding the HTTP connection open.
  late final JobManager _jobManager;

  /// Periodic sweep that evicts terminated jobs older than the
  /// manager's retention window (default 24h). 5-minute cadence to keep
  /// the worst-case age bounded without busy-looping.
  Timer? _jobSweepTimer;

  /// Unattended driver that auto-completes a Collaborative Sky
  /// collaborative mosaic (owner: assemble + publish; participant: pull the
  /// finished mosaic) so a multi-rig collaborative night finishes with nobody
  /// watching. Started in [_startServer], stopped in [_stopServer].
  CollaborativeMosaicPoller? _collabMosaicPoller;

  /// tracks which client currently owns the rig. Destructive
  /// endpoints (sequencer start, mount slew, dome open, ...) require
  /// the caller to be the operator or return 409 with a take-over hint.
  late final SessionOwnershipManager _sessionOwnership;

  LoggingService get _logger => container.read(loggingServiceProvider);

  String _requestIdFrom(Request request) => ctx.requestIdFrom(request);

  void _logInfo(String message, {Map<String, Object?>? fields}) =>
      _logger.info(message, source: 'HeadlessApiServer', fields: fields);
  void _logWarning(String message, {Map<String, Object?>? fields}) =>
      _logger.warning(message, source: 'HeadlessApiServer', fields: fields);
  void _logError(String message, {Map<String, Object?>? fields}) =>
      _logger.error(message, source: 'HeadlessApiServer', fields: fields);

  late final RouteTable _routeTable;
  late final HostHttpMiddleware _http;

  // The handler classes the server itself calls into, beyond routing.
  late final EquipmentHandlers _equipmentHandlers;
  late final StackingHandlers _stackingHandlers;
  late final LiveViewStreamHandlers _liveViewStreamHandlers;
  late final LiveViewStreamHub _liveViewStreamHub;
  late final WebRtcLiveViewHandlers _webRtcLiveViewHandlers;

  UpdateHandlers? _updateHandlers;
  StreamSubscription<UpdateEvent>? _updateEventSubscription;

  HeadlessApiServer({
    required this.port,
    required this.container,
    this.bindLocalOnly = true,
    this.showApiCapturesInPreview = false,
    this.hostMode = SkotiqHostMode.headless,
    this.authToken,
    this.requireAuth = false,
    this.allowUnauthenticated = false,
    this.scopedAuthTokens = const {},
    this.fineGrainedAuthTokens = const {},
    this.webSocketHeartbeatInterval = const Duration(seconds: 30),
    this.webSocketHeartbeatTimeout = const Duration(seconds: 90),
    this.corsAllowedOrigins = const [],
    this.pairingPrintCodes = false,
    this.pairingMode = PairingMode.lanOpen,
    this.tlsContext,
    this.tlsPublicKeyFingerprint,
    this.identitySecret,
    this.eventReplayBufferSize = 5000,
    PairingService? pairingService,
    PairingService Function()? pairingServiceFactory,
    String? serverInstanceId,
    LanPushBroadcaster? lanPushBroadcaster,
    RemotePushDelivery? remotePushDelivery,
  }) {
    _sockets = EventSocketHub(
      container: container,
      collaborationManager: _collaborationManager,
      heartbeatInterval: webSocketHeartbeatInterval,
      heartbeatTimeout: webSocketHeartbeatTimeout,
    );
    _fanOut = EventFanOut(
      container: container,
      hub: _sockets,
      collaborationManager: _collaborationManager,
      serverInstanceId: serverInstanceId ?? const Uuid().v4(),
      replayCapacity: eventReplayBufferSize,
      serverFingerprint: () => _serverFingerprint,
      lanPushBroadcaster: lanPushBroadcaster,
      remotePushDelivery: remotePushDelivery,
    );
    _auth = HostAuth(
      container: container,
      authToken: authToken,
      requireAuth: requireAuth,
      allowUnauthenticated: allowUnauthenticated,
      scopedAuthTokens: scopedAuthTokens,
      fineGrainedAuthTokens: fineGrainedAuthTokens,
      pairingService: pairingService,
      pairingServiceFactory: pairingServiceFactory,
    );

    // With TLS the certificate's SubjectPublicKeyInfo SHA-256 is the identity
    // a client pins (raw hex of the DER, 64 chars). Over plain HTTP it is
    // sha256("skotiq-remote-v1:" + identitySecret).
    final tlsPin = tlsPublicKeyFingerprint?.trim();
    final secret = identitySecret?.trim();
    _serverFingerprint = tlsPin != null && tlsPin.isNotEmpty
        ? tlsPin
        : computeServerFingerprint(
            secret != null && secret.isNotEmpty ? secret : randomHostToken(),
          );

    _corsAllowList = CorsAllowList.fromConfig(
      additionalOrigins: corsAllowedOrigins,
    );

    _routeTable = RouteTable(_initializeHandlers());
    _http = HostHttpMiddleware(
      container: container,
      corsAllowList: _corsAllowList,
      forgetSharedStatus: () => _equipmentHandlers.forgetSharedStatus(),
    );
  }

  Future<void> start() => _startServer();

  Future<void> stop() => _stopServer();

  /// Stamp and fan an event out to the WebSocket clients and replay buffer,
  /// returning the stamped event so a caller can also hand the SAME stamped
  /// copy to the run-watch SSE fan-out. Callers that only broadcast may
  /// ignore the result.
  SkotiqEvent? broadcastEvent(dynamic event) => _fanOut.broadcastEvent(event);

  void setPushNotificationStream(
    Stream<Map<String, dynamic>> notificationStream,
  ) => _fanOut.setPushNotificationStream(notificationStream);

  void setLanPushBroadcaster(LanPushBroadcaster? broadcaster) =>
      _fanOut.setLanPushBroadcaster(broadcaster);

  void setRemotePushDelivery(RemotePushDelivery? delivery) =>
      _fanOut.setRemotePushDelivery(delivery);

  /// A [PushTokenStore] over this server's pairing DB — the recipient list the
  /// FCM/APNs/mock deliveries enumerate. Lazily constructs the
  /// [PairingService] (and thus opens the Drift DB) on first call, so only
  /// deployments that actually wire cellular push pay the DB-open cost.
  PushTokenStore get pushTokenStore =>
      DatabasePushTokenStore(_auth.ensurePairingService().database);

  /// Load [PushConfig] from [appSupportDir] (or the
  /// `SKOTIQ_PUSH_CONFIG` env override) and wire the resulting delivery:
  ///
  ///  * a real FCM and/or APNs delivery when the operator has dropped a valid
  ///    `push_config.json` pointing at the service-account JSON / `.p8` key
  ///    (the "real when configured" path),
  ///  * an explicit [MockRemotePushDelivery] only when `mock:true`, or
  ///  * no cellular delivery when no channel is configured.
  ///
  /// All deliveries share [pushTokenStore], so each enumerates the same
  /// `device_push_tokens` rows filtered by `device_push_prefs`. Returns the
  /// wired delivery, or `null` when no real channel (and no explicit mock) is
  /// configured. Never claims a mock would-send as real delivery.
  Future<RemotePushDelivery?> wireRemotePushDelivery({
    required String appSupportDir,
    void Function(String message)? log,
  }) async {
    final store = pushTokenStore;
    PushConfig config;
    try {
      config = await PushConfig.load(appSupportDir: appSupportDir);
    } on FileSystemException catch (e) {
      log?.call('Push configuration unreadable, remote push is off: $e');
      config = PushConfig.disabled;
    }
    final delivery = config.mock && !config.hasCloudChannel
        ? MockRemotePushDelivery(store: store, log: log)
        : buildRemotePushDelivery(config, store);
    if (delivery != null) {
      _fanOut.setRemotePushDelivery(delivery);
    }
    return delivery;
  }

  /// Binds an [UpdateController]: its events are broadcast as system events,
  /// and its routes are served from the next [start()]. Null detaches it, as
  /// at shutdown.
  void setUpdateController(UpdateController? controller) {
    _updateEventSubscription?.cancel();
    _updateEventSubscription = null;
    if (controller == null) {
      _updateHandlers = null;
      return;
    }
    _updateHandlers = UpdateHandlers(
      controller: controller,
      jobManager: _jobManager,
    );
    _updateEventSubscription = controller.events.listen(
      (event) {
        final severity =
            event is UpdateFailedEvent || event is UpdateVerificationFailedEvent
            ? EventSeverity.error
            : EventSeverity.info;
        broadcastEvent(
          SkotiqEvent(
            timestamp: DateTime.now().millisecondsSinceEpoch,
            severity: severity,
            category: EventCategory.system,
            eventType: event.type,
            data: event.data,
          ),
        );
      },
      onError: (Object error, StackTrace stackTrace) {
        _logError('UpdateController event stream error: $error');
      },
    );
  }

  /// Get the current authentication token (for logging/debugging).
  /// Returns null if authentication is disabled.
  String? get effectiveAuthToken => _auth.effectiveAuthToken;

  /// How often the paired-token sweep runs.
  Duration get tokenSweepInterval => _auth.tokenSweepInterval;

  /// The bound HTTP port. Useful when the server was started with port 0.
  int get actualPort => _server?.port ?? port;

  /// The same SHA-256 hex digest the server surfaces from `GET /api/info`.
  ///
  /// Either the TLS SubjectPublicKeyInfo digest when TLS is active or the
  /// [identitySecret] digest otherwise. Exposed so
  /// the mDNS advertiser can publish the value as a TXT record,
  /// keeping the QR `fingerprint`, the `/api/info` `fingerprint`, and the
  /// mDNS `fingerprint` aligned.
  String get serverFingerprint => _serverFingerprint;

  /// `true` when the server is bound with a TLS context. The mDNS `scheme`
  /// TXT record reads this so the advertised transport matches reality.
  bool get isTlsActive => tlsContext != null;

  /// `true` when a request needs a bearer token for anything beyond the
  /// public pairing and discovery surface. Only an operator's
  /// `--allow-unauthenticated` on a server with no configured token opens it;
  /// a server with no token and no opt-in is closed until a device pairs.
  bool get isAuthRequired => _auth.isAuthRequired;

  /// random UUID identifying this server instance. Returned by
  /// /api/info and stamped on every outbound event.
  String get serverInstanceId => _fanOut.serverInstanceId;

  /// current monotonic event sequence counter. 0 before any event
  /// has been broadcast.
  int get currentEventSeq => _fanOut.eventSeq;

  /// oldest event seq retained in the replay buffer, or null when
  /// no events have been emitted yet.
  int? get eventReplayBufferOldestSeq => _fanOut.eventReplayBuffer.oldestSeq;

  /// in-memory job manager. Exposed so the GUI / tests can
  /// drive it directly without going through HTTP, and so handlers in
  /// other modules can register long-running operations through the
  /// same manager.
  JobManager get jobManager => _jobManager;

  /// operator-slot manager. Exposed so the GUI can subscribe to
  /// ownership-change events for the desktop status-bar badge, and so
  /// tests can introspect the slot without going through HTTP.
  SessionOwnershipManager get sessionOwnership => _sessionOwnership;

  /// The collaboration manager, whose state stream drives the desktop
  /// status-bar viewer badge.
  LiveCollaborationSessionManager get collaborationManager =>
      _collaborationManager;

  /// Number of remote clients currently holding an event socket open.
  int get connectedClientCount => _sockets.connectedClientCount;

  /// Emits [connectedClientCount] whenever a client attaches or drops.
  Stream<int> get connectedClientCountStream =>
      _sockets.connectedClientCountStream;
}
