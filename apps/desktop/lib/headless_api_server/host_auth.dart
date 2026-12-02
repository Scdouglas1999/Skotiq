// The generated auth token is printed to stdout once, never written to the
// log file; these two prints are the only stdout writes of the host server.
// ignore_for_file: avoid_print

/// The host's authentication: the configured token table, the paired session
/// tokens loaded from the pairing database, socket tickets and session
/// cookies, the pairing attempt limiter, and the auth and operator-slot
/// middleware.
library;

import 'dart:async';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shelf/shelf.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_remote_protocol/host.dart';
import 'package:skotiq_remote_protocol/wire.dart';

import '../headless_api/auth/auth_cookie.dart';
import '../headless_api/auth/pairing_attempt_tracker.dart';
import '../headless_api/auth/pairing_service.dart';
import '../headless_api/auth/timing.dart';
import '../headless_api/auth/token_resolver.dart';
import '../headless_api/auth/ws_ticket_manager.dart';
import '../headless_api/auth_policy.dart';
import '../headless_api/bounded_window.dart';
import '../headless_api/handlers/pairing_handlers.dart'
    show headlessRateLimitClientKey;
import '../headless_api/request_context.dart' as ctx;
import '../headless_api/response_helpers.dart';
import '../headless_api/route_table.dart';
import '../headless_api/session_ownership.dart';
import '../launch_arguments.dart' show LaunchVariable;

/// Whether the rate limiter / pairing lockout should believe the
/// `x-forwarded-for` / `x-real-ip` forwarding headers (and only when the
/// socket peer is loopback).
///
/// OFF by default. In the direct-bind deployment those headers are
/// attacker-controlled, so the lockout/limiter key is derived from the real TCP
/// socket peer instead. Set `SKOTIQ_TRUST_PROXY=true` (or `1`/`yes`) ONLY
/// when the appliance runs behind the loopback nginx reverse proxy documented
/// in `docs/remote-control.md` (the "TLS with nginx" section), which binds
/// loopback and injects the forwarding headers itself; in that topology the
/// flag MUST be set or every proxied client collapses into one rate-limit /
/// lockout bucket. Even then the headers are believed only when the socket peer
/// is loopback (see [headlessRateLimitClientKey]). Evaluated once per process.
final bool _rateLimitTrustProxyHeaders = LaunchVariable.trustProxy
    .environmentFlag();

/// Stable key for the rate limiter and the pairing brute-force lockout.
///
/// This MUST derive from the real TCP socket peer rather than the
/// client-supplied `x-forwarded-for` / `x-real-ip` headers. In the default
/// direct-bind deployment those headers are attacker-controlled, so keying
/// off them lets a client rotate the header to evade both the pairing
/// lockout and the bearer-token failure limiter. Forwarding headers are
/// honored only when the appliance is explicitly configured to sit behind
/// the documented loopback reverse proxy (see [_rateLimitTrustProxyHeaders]).
String hostClientKey(Request request) {
  return headlessRateLimitClientKey(
    request,
    trustForwardedHeaders: _rateLimitTrustProxyHeaders,
  );
}

/// The [ApiBucket] the auth middleware classified [request] into, or null
/// when it did not run.
ApiBucket? authRouteClassFrom(Request request) {
  final value = request.context[ctx.authRouteClassContextKey];
  return value is ApiBucket ? value : null;
}

/// A random token of [length] letters and digits.
String randomHostToken({int length = 32}) {
  const chars =
      'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
  final random = Random.secure();
  return List.generate(
    length,
    (_) => chars[random.nextInt(chars.length)],
  ).join();
}

/// The host's credentials and the middleware that checks them.
class HostAuth {
  HostAuth({
    required this.container,
    required String? authToken,
    required bool requireAuth,
    required this.allowUnauthenticated,
    required Map<String, ApiScope> scopedAuthTokens,
    required Map<String, HeadlessAuthGrant> fineGrainedAuthTokens,
    PairingService? pairingService,
    PairingService Function()? pairingServiceFactory,
  }) : _pairingService = pairingService,
       _pairingServiceFactory = pairingServiceFactory {
    final tokensByValue = <String, HeadlessAuthGrant>{};

    if (authToken != null) {
      effectiveAuthToken = authToken;
      tokensByValue[authToken] = HeadlessAuthGrant.admin();
    } else if (requireAuth) {
      final generated = randomHostToken();
      effectiveAuthToken = generated;
      tokensByValue[generated] = HeadlessAuthGrant.admin();
      // The operator needs the generated token once to configure a client;
      // anyone who can read the log file must not get admin from it.
      print('[AUTH] Generated authentication token: $generated');
      print(
        '[AUTH] Use this token in the Authorization header: Bearer $generated',
      );
      _logWarning(
        '[AUTH] Auto-generated token (first run): ${ctx.redactBearer(generated)}',
      );
    } else {
      effectiveAuthToken = null;
    }

    for (final entry in scopedAuthTokens.entries) {
      final token = entry.key.trim();
      if (token.isNotEmpty) {
        tokensByValue[token] = HeadlessAuthGrant.fromCoarse(entry.value);
      }
    }
    // Fine-grained tokens last so an explicit per-resource grant wins over a
    // coarse entry sharing the same value.
    for (final entry in fineGrainedAuthTokens.entries) {
      final token = entry.key.trim();
      if (token.isNotEmpty) {
        tokensByValue[token] = entry.value;
      }
    }
    _tokensByValue = Map.unmodifiable(tokensByValue);
    // Constant-time comparison over the whole configured table; paired
    // session tokens are scanned the same way beside it.
    tokenResolver = TokenResolver(tokensByValue: _tokensByValue);
  }

  final ProviderContainer container;

  /// Explicit opt-in to the fully open server; see
  /// `HeadlessApiServer.allowUnauthenticated`.
  final bool allowUnauthenticated;

  /// The configured admin token (given or generated), null when none.
  late final String? effectiveAuthToken;
  late final Map<String, HeadlessAuthGrant> _tokensByValue;
  late final TokenResolver tokenResolver;
  final WsTicketManager wsTicketManager = WsTicketManager();
  final AuthCookieManager authCookieManager = AuthCookieManager();
  final PairingAttemptTracker pairingAttempts = PairingAttemptTracker();

  PairingService? _pairingService;

  /// Supplies the lazily created [PairingService] when none was injected
  /// (e.g. one over an in-memory [PairingDatabase] in tests), instead of
  /// `PairingService()`, whose default database is the real on-disk store.
  final PairingService Function()? _pairingServiceFactory;

  /// Tokens minted by completed pairing flows and their grants. Separate from
  /// the configured table because pairing tokens live in the pairing database
  /// and come and go while the server runs.
  ///
  /// Loaded from `PairedDevices` at start, so a restart keeps paired clients;
  /// entries leave through [evictPairedSessionToken] when the TokenManager
  /// reports a revoke or expiry.
  ///
  /// Bounded with LRU-on-write eviction so a pairing flood, or a very
  /// long-lived appliance, cannot grow it without bound: every authenticated
  /// request scans this map. The mint routes are rate-limited; the cap is the
  /// backstop, far above any realistic paired-device count.
  final RecencyBoundedMap<String, HeadlessAuthGrant> pairedSessionTokens =
      RecencyBoundedMap(maxEntries: 1024);

  /// Pending while start is still loading [pairedSessionTokens] from the
  /// pairing database, null once it has finished. Requests wait on it (see
  /// [pairedTokenHydrationGate]) instead of being judged against a map that
  /// is still empty.
  Future<void>? _pairedTokenHydration;

  /// Whether the last hydration could not read the pairing database, which
  /// leaves every paired device refused until it pairs again. The self-test
  /// reports it.
  bool pairedTokenHydrationFailed = false;

  /// The longest a request waits on [_pairedTokenHydration]. Reading the
  /// pairing database takes milliseconds; one that never answers (a stuck
  /// disk) must not hold every request, the public connect and pairing
  /// endpoints included, for as long as the process lives. Past this a
  /// request is judged on the tokens loaded so far.
  static const Duration _pairedTokenHydrationWaitLimit = Duration(seconds: 10);

  /// When each paired session token last had its device row stamped as seen.
  ///
  /// The middleware authenticates against the in-memory [pairedSessionTokens]
  /// map, so `TokenManager.verifySessionToken` — the only other writer of
  /// `paired_devices.last_connected_at` — never runs. This map carries the
  /// stamp instead, throttled to at most one write per token per
  /// [_lastConnectedThrottle] so an actively polling client does not issue an
  /// UPDATE per request.
  final Map<String, DateTime> _pairedDeviceSeenStamps = <String, DateTime>{};
  static const Duration _lastConnectedThrottle = Duration(minutes: 1);

  /// Periodic sweep that walks `PairedDevices` and drops expired rows and
  /// evicts revoked entries from [pairedSessionTokens].
  Timer? _tokenSweepTimer;
  Future<void>? _tokenSweepFuture;
  Duration get tokenSweepInterval => const Duration(seconds: 60);

  LoggingService get _logger => container.read(loggingServiceProvider);

  void _logInfo(String message, {Map<String, Object?>? fields}) =>
      _logger.info(message, source: 'HeadlessApiServer', fields: fields);
  void _logWarning(String message, {Map<String, Object?>? fields}) =>
      _logger.warning(message, source: 'HeadlessApiServer', fields: fields);
  void _logError(String message, {Map<String, Object?>? fields}) =>
      _logger.error(message, source: 'HeadlessApiServer', fields: fields);

  /// Whether any token is configured.
  bool get hasConfiguredTokens => _tokensByValue.isNotEmpty;

  /// `true` when a request needs a bearer token for anything beyond the
  /// public pairing and discovery surface. Only an operator's
  /// `--allow-unauthenticated` on a server with no configured token opens it;
  /// a server with no token and no opt-in is closed until a device pairs.
  bool get isAuthRequired => !allowUnauthenticated || hasConfiguredTokens;

  /// Sorted, deduplicated scope names of the configured tokens, for
  /// /api/info and /api/self-test.
  List<String> availableAuthScopes() {
    final scopes = _tokensByValue.values
        .map((grant) => grant.coarseScope.name)
        .toSet()
        .toList();
    scopes.sort();
    return scopes;
  }

  /// The pairing service the pairing database is reached through, made on
  /// first use (the constructor cannot await a database open) and reused for
  /// the server's lifetime. A service made here gets the revocation listener
  /// the start would have installed.
  PairingService ensurePairingService() {
    final existing = _pairingService;
    if (existing != null) return existing;
    final created = (_pairingServiceFactory ?? PairingService.new)();
    _pairingService = created;
    created.tokenManager.setRevocationListener(evictPairedSessionToken);
    return created;
  }

  /// Whether [method] mutates state and therefore requires CSRF when the
  /// caller is using a cookie.
  static bool _methodNeedsCsrf(String method) {
    final upper = method.toUpperCase();
    return upper == 'POST' ||
        upper == 'PUT' ||
        upper == 'DELETE' ||
        upper == 'PATCH';
  }

  /// Starts loading the paired session tokens and holds requests behind it
  /// (see [pairedTokenHydrationGate]) until [finishHydration].
  Future<void> beginHydration() {
    final hydration = _hydratePairedSessionTokens();
    _pairedTokenHydration = hydration;
    return hydration;
  }

  /// Waits for [hydration] and lets requests through unheld again.
  Future<void> finishHydration(Future<void> hydration) async {
    await hydration;
    _pairedTokenHydration = null;
  }

  /// Holds each request until start has loaded the paired session tokens,
  /// so the auth check never refuses a valid paired device because the
  /// pairing database had not been read yet. The hold is bounded (see
  /// [_pairedTokenHydrationWaitLimit]) so a database that never answers cannot
  /// hang every request.
  Middleware pairedTokenHydrationGate() {
    return (innerHandler) {
      return (request) async {
        final pending = _pairedTokenHydration;
        if (pending != null) {
          await pending.timeout(
            _pairedTokenHydrationWaitLimit,
            onTimeout: () {},
          );
        }
        return innerHandler(request);
      };
    };
  }

  /// Middleware that validates Bearer token authentication.
  ///
  /// A route is served without a token when it is declared
  /// `ApiScope.public`; `GET /api/info` lists those same routes as
  /// `publicEndpoints`.
  ///
  /// Every other route takes the credential [_credentialFrom] reads, answered
  /// by [_admit].
  Middleware authMiddleware() {
    return (innerHandler) {
      return (request) {
        // Open only behind `--allow-unauthenticated` with no configured token
        // ([isAuthRequired], which GET /api/info also publishes). Restored
        // pairing sessions do not re-lock a server the operator opened.
        if (!isAuthRequired) {
          return innerHandler(
            request.change(
              context: {ctx.authGrantContextKey: HeadlessAuthGrant.admin()},
            ),
          );
        }

        // Skip auth for the declared public surface (exact paths plus the two
        // SPA bundle roots) — the same declaration /api/info publishes.
        final requestId = ctx.requestIdFrom(request);
        final path = '/${request.url.path}';
        final route = RouteTable.of(request).policy;
        if (route.scope == ApiScope.public) {
          return innerHandler(request);
        }

        final credential = _credentialFrom(request, route);
        if (credential != null) {
          return _admit(
            innerHandler,
            request,
            requestId,
            path,
            route,
            credential,
          );
        }
        _logWarning(
          '[AUTH][$requestId] Rejected request to $path - no Authorization header or session cookie',
        );
        return _authenticationRequired(
          requestId,
          ApiErrorCodes.authRequired,
          'Missing Authorization header or session cookie',
        );
      };
    };
  }

  /// The credential [request] presents for [route], or null for none.
  ///
  /// A socket upgrade may carry a single-use `?ticket=` (then nothing else is
  /// read, so a replayed ticket is never masked by a working bearer). Else one
  /// bearer: `?access_token=` on the routes that take it (browser EventSource
  /// cannot set headers), else the Authorization header, else the
  /// `skotiq_session` cookie set by `POST /api/auth/cookie`.
  _Credential? _credentialFrom(Request request, ApiRoute route) {
    final query = request.url.queryParameters;
    if (route.method == ApiMethod.ws) {
      final ticket = query['ticket'];
      if (ticket != null && ticket.isNotEmpty) return _Ticket(ticket);
    }
    final sessionCookie = AuthCookieManager.extractCookie(
      request.headers['cookie'],
    );
    final accessToken = route.queryToken ? query['access_token'] : null;
    final authHeader = request.headers['authorization'];
    if (accessToken != null && accessToken.isNotEmpty) {
      return _Bearer(accessToken, sessionCookie: sessionCookie);
    }
    if (authHeader != null) {
      return authHeader.startsWith('Bearer ')
          ? _Bearer(authHeader.substring(7), sessionCookie: sessionCookie)
          : const _MalformedHeader();
    }
    if (sessionCookie == null) return null;
    final cookieBearer = authCookieManager.resolveBearer(sessionCookie);
    if (cookieBearer == null) return null;
    return _Bearer(
      cookieBearer,
      sessionCookie: sessionCookie,
      fromCookie: true,
    );
  }

  /// The answer to [credential]: the request passed on with its principal,
  /// or a refusal.
  ///
  /// What differs between the forms:
  ///  * a ticket is checked against no failure limiter (it is single use and
  ///    already consumed), its principal must still be active, and its
  ///    device is not marked seen;
  ///  * a bearer from the cookie must carry the CSRF header on a
  ///    state-changing method (except logout); a recognized bearer clears the
  ///    client's failures and marks its device seen before the scope check.
  FutureOr<Response> _admit(
    Handler innerHandler,
    Request request,
    String requestId,
    String path,
    ApiRoute route,
    _Credential credential,
  ) {
    switch (credential) {
      case _Ticket(:final ticket):
        // The ticket resolves to the digest of the token that minted it,
        // which is the socket's identity.
        final identity = wsTicketManager.consume(ticket);
        if (identity == null) {
          _logWarning(
            '[AUTH][$requestId] Rejected WS upgrade to $path - invalid or expired ticket',
          );
          return _authenticationRequired(
            requestId,
            ApiErrorCodes.invalidTicket,
            'Invalid or expired WebSocket ticket',
          );
        }
        final grant = identity.isEmpty ? null : _grantForIdentity(identity);
        if (grant == null) {
          _logWarning(
            '[AUTH][$requestId] Rejected WS upgrade to $path - '
            'ticket principal is no longer active',
          );
          return _authenticationRequired(
            requestId,
            ApiErrorCodes.invalidTicket,
            'Invalid or expired WebSocket ticket',
          );
        }
        if (!HeadlessAuthPolicy.permits(grant: grant, route: route)) {
          _logWarning(
            '[AUTH][$requestId] Rejected WS upgrade to $path - '
            'insufficient scope for ticket principal',
          );
          return _scopeDenied(requestId, grant, route);
        }
        return _admitted(innerHandler, request, route, identity, grant);

      case _MalformedHeader():
        _logWarning(
          '[AUTH][$requestId] Rejected request to $path - invalid auth format',
        );
        return _authenticationRequired(
          requestId,
          ApiErrorCodes.invalidAuthHeader,
          'Invalid Authorization header format. Expected: Bearer <token>',
        );

      case _Bearer(:final token, :final fromCookie, :final sessionCookie):
        // Only cookie requests need CSRF: the browser attaches the cookie to
        // every same-site request on its own, a header it never does. Reads
        // change nothing, and logout stays open after the CSRF lifetime so an
        // idle tab can still drop its cookie.
        final isLogout =
            request.method.toUpperCase() == 'POST' &&
            path == AuthApi.logout.route.path;
        if (fromCookie &&
            !isLogout &&
            _methodNeedsCsrf(request.method) &&
            !authCookieManager.validateCsrf(
              cookieToken: sessionCookie,
              presented:
                  request.headers[AuthCookieManager.csrfHeader.toLowerCase()],
            )) {
          _logWarning(
            '[AUTH][$requestId] Rejected cookie request to $path - missing or invalid CSRF token',
          );
          return jsonForbidden(
            {
              'error': 'csrf_required',
              'message':
                  'A valid ${AuthCookieManager.csrfHeader} header is required for this method.',
            },
            headers: {ctx.requestIdHeader: requestId},
          );
        }
        // The token lookup is a constant-time scan of every token; the
        // limiter sheds a client spamming bad tokens before it runs.
        final clientKey = hostClientKey(request);
        if (tokenResolver.isRateLimited(clientKey)) {
          _logWarning(
            '[AUTH][$requestId] Rate-limited token comparisons from $clientKey on $path',
          );
          return _authenticationRateLimited(requestId);
        }
        final grant = _grantForToken(token);
        if (grant == null) {
          tokenResolver.recordFailure(clientKey);
          _logWarning(
            '[AUTH][$requestId] Rejected request to $path - invalid token',
          );
          return jsonForbidden(
            const ApiErrorBody(
              code: ApiErrorBody.invalidToken,
              message: 'Invalid authentication token',
              layout: ApiErrorLayout.codeAsError,
            ).toJson(),
            headers: {ctx.requestIdHeader: requestId},
          );
        }
        tokenResolver.clearFailures(clientKey);
        _touchPairedDeviceSeen(token);
        if (!HeadlessAuthPolicy.permits(grant: grant, route: route)) {
          final requiredCapability = HeadlessAuthPolicy.requiredCapabilityFor(
            route,
          );
          final requiredScope = HeadlessAuthPolicy.requiredScopeFor(route);
          _logWarning(
            '[AUTH][$requestId] Rejected request to $path - '
            'scope=${grant.coarseScope.name} '
            'required=${requiredScope.name} '
            'resource=${requiredCapability.resource.wireName} '
            'level=${requiredCapability.level.name}',
          );
          return _scopeDenied(requestId, grant, route);
        }
        return _admitted(
          innerHandler,
          request,
          route,
          computeServerFingerprint(token),
          grant,
        );
    }
  }

  /// The request passed on with its principal: the token's digest (never the
  /// raw token), the route class and the grant.
  FutureOr<Response> _admitted(
    Handler innerHandler,
    Request request,
    ApiRoute route,
    String identity,
    HeadlessAuthGrant grant,
  ) => innerHandler(
    request.change(
      context: {
        ctx.authIdentityContextKey: identity,
        ctx.authRouteClassContextKey: route.bucket,
        ctx.authGrantContextKey: grant,
      },
    ),
  );

  /// 403 built from the grant and the route that refused it, by
  /// [HeadlessAuthPolicy], so the body cannot drift from the decision.
  Response _scopeDenied(
    String requestId,
    HeadlessAuthGrant grant,
    ApiRoute route,
  ) => jsonForbidden(
    HeadlessAuthPolicy.scopeDenialBody(grant: grant, route: route),
    headers: {ctx.requestIdHeader: requestId},
  );

  /// 401 for a request whose credential is missing or unusable, coded by
  /// which.
  Response _authenticationRequired(
    String requestId,
    String code,
    String message,
  ) => jsonUnauthorized(
    {'error': 'Authentication required', 'code': code, 'message': message},
    headers: {ctx.requestIdHeader: requestId},
  );

  /// 429 for a client whose bad tokens tripped the failure limiter.
  Response _authenticationRateLimited(String requestId) => rateLimited(
    message: 'Too many authentication failures',
    retryAfterSecs: tokenResolver.failureWindow.inSeconds,
    requestId: requestId,
  );

  /// The identity the operator slot knows [request]'s client by: the one the
  /// auth middleware let it in with, or, on a server that asks for no token,
  /// one name for every client ([ctx.actionHolderFor]).
  static String sessionIdentityOf(Request request) =>
      ctx.actionHolderFor(ctx.authIdentityFrom(request));

  /// While a client holds the operator slot, a `sessionOwner` route answers
  /// 409 to everyone else; the holder's own call refreshes its heartbeat.
  static Middleware sessionOwnershipMiddleware(
    SessionOwnershipManager sessionOwnership,
  ) {
    return createMiddleware(
      requestHandler: (request) {
        if (!RouteTable.of(request).policy.sessionOwner) {
          return null;
        }
        // An unclaimed rig takes any control client, so a dashboard that has
        // not claimed the session yet can still drive it.
        final owner = sessionOwnership.current;
        if (owner == null) {
          return null;
        }
        final identity = sessionIdentityOf(request);
        if (!sessionOwnership.isOwner(identity)) {
          return jsonConflict({
            'error': 'not_session_owner',
            'message':
                'Another client is the operator. POST /api/session/take-over '
                'with a reason to displace them.',
            'currentOwner': owner.toJson(),
            'retryWithTakeOver': true,
          });
        }
        sessionOwnership.touchHeartbeat(identity);
        return null;
      },
    );
  }

  /// Resolve [token] to its [HeadlessAuthGrant], or null when unrecognized.
  ///
  /// Constant-time and full-iteration: a naive Map[token] short-circuits on
  /// hash mismatch, leaking per-character timing of the bearer token to a
  /// network attacker. The paired-session scan below is completed whatever
  /// the static table answered, so which table matched is not observable.
  HeadlessAuthGrant? _grantForToken(String? token) {
    if (token == null || token.isEmpty) {
      return null;
    }
    final staticGrant = tokenResolver.resolve(token);
    HeadlessAuthGrant? pairedMatch;
    for (final entry in pairedSessionTokens.entries) {
      if (constantTimeCompareStrings(entry.key, token)) {
        pairedMatch = entry.value;
      }
    }
    return staticGrant ?? pairedMatch;
  }

  /// The grant of the token whose digest is [identity], the form a socket
  /// keeps its principal in (the raw bearer is never stored on it). Null when
  /// no configured or paired token has that digest any more.
  HeadlessAuthGrant? _grantForIdentity(String identity) {
    HeadlessAuthGrant? match;
    for (final entry in _tokensByValue.entries) {
      if (constantTimeCompareStrings(
        computeServerFingerprint(entry.key),
        identity,
      )) {
        match = entry.value;
      }
    }
    for (final entry in pairedSessionTokens.entries) {
      if (constantTimeCompareStrings(
        computeServerFingerprint(entry.key),
        identity,
      )) {
        match ??= entry.value;
      }
    }
    return match;
  }

  /// Coarse projection of [_grantForToken] for the recognized-token check of
  /// `POST /api/auth/cookie`. Null iff the token is unknown.
  ApiScope? scopeForToken(String? token) {
    return _grantForToken(token)?.coarseScope;
  }

  /// Record that the device holding [token] is talking to us right now.
  ///
  /// Fire-and-forget: a paired client's request must never wait on, or fail
  /// because of, a bookkeeping write. Requests authenticated by a configured
  /// (non-pairing) token match no row and cost one throttled read.
  ///
  /// Goes through [TokenManager.verifySessionToken] rather than writing the
  /// column directly because that method is the auditable pairing-token check —
  /// it re-tests `is_active` and expiry in constant time and stamps
  /// `last_connected_at` as its documented effect — so this cannot record a
  /// device as seen on the strength of a credential the pairing layer would
  /// reject.
  void _touchPairedDeviceSeen(String? token) {
    if (token == null || token.isEmpty) return;
    final service = _pairingService;
    // Never lazily construct the service here: on a GUI host with no pairing DB
    // that would open Drift purely to bookkeep.
    if (service == null) return;

    final now = DateTime.now();
    final last = _pairedDeviceSeenStamps[token];
    if (last != null && now.difference(last) < _lastConnectedThrottle) {
      return;
    }
    _pairedDeviceSeenStamps[token] = now;
    // Bounded alongside the token map it shadows: entries whose token is no
    // longer paired (revoked, expired, evicted) can never be refreshed, so drop
    // everything stale rather than let a long-lived appliance accumulate.
    if (_pairedDeviceSeenStamps.length > pairedSessionTokens.maxEntries) {
      _pairedDeviceSeenStamps.removeWhere(
        (_, stamped) => now.difference(stamped) >= _lastConnectedThrottle,
      );
    }

    unawaited(
      Future<void>(() async {
        try {
          final rows = await service.tokenManager
              .getActiveUnexpiredPairedDevices();
          String? deviceId;
          for (final row in rows) {
            if (constantTimeCompareStrings(row.sessionToken, token)) {
              deviceId = row.deviceId;
            }
          }
          if (deviceId == null) return;
          await service.tokenManager.verifySessionToken(
            deviceId: deviceId,
            token: token,
          );
        } catch (e) {
          // Let the next request retry instead of waiting out the throttle.
          _pairedDeviceSeenStamps.remove(token);
          _logWarning('[AUTH] Could not record paired-device activity: $e');
        }
      }),
    );
  }

  /// Load all active, unexpired pairing tokens from the pairing database into
  /// [pairedSessionTokens], so a restart keeps every paired client. The
  /// paired-device row stores the canonical grant spec, so an admin or
  /// fine-grained pairing keeps exactly the same authority after a restart.
  Future<void> _hydratePairedSessionTokens() async {
    // Made here when none was injected: `PairingDatabase()` wraps a
    // `LazyDatabase`, so no file opens until the query below, which runs inside
    // the try, and a binding without path_provider only logs the failure.
    // Hydration always runs, because a thin client never calls a pairing
    // endpoint that would load the tokens later.
    final service = ensurePairingService();
    pairedTokenHydrationFailed = false;
    try {
      final rows = await service.tokenManager.getActiveUnexpiredPairedDevices();
      var restored = 0;
      var rejected = 0;
      for (final row in rows) {
        final grant = HeadlessAuthGrant.parseSpec(row.authGrantSpec);
        if (grant == null) {
          // Never guess when a persisted authorization record is corrupt. A
          // skipped bearer forces re-pairing and cannot accidentally escalate
          // to admin or broad control authority.
          rejected++;
          _logWarning(
            '[AUTH] Refusing paired session for device=${row.deviceId}: '
            'stored grant spec is malformed',
          );
          continue;
        }
        pairedSessionTokens[row.sessionToken] = grant;
        restored++;
      }
      _logInfo(
        '[AUTH] Restored $restored paired session '
        'token${restored == 1 ? '' : 's'} from disk',
        fields: {'restored': restored, 'rejectedMalformed': rejected},
      );
    } catch (e, st) {
      // A restart that quietly loses every paired client looks like the
      // phones broke; the log tells the operator they may need to re-pair.
      pairedTokenHydrationFailed = true;
      _logError(
        '[AUTH] Failed to hydrate paired session tokens from disk: $e\n$st',
      );
    }
  }

  /// Register the [TokenManager] revocation listener so revocations from any
  /// code path (`TokenManager.revokeDevice`, the periodic sweep, the expiry
  /// path in `verifySessionToken`) propagate to the in-memory map. Skipped
  /// when no pairing service exists; [ensurePairingService] installs it on
  /// the one it makes.
  void installRevocationListener() {
    final service = _pairingService;
    if (service == null) return;
    service.tokenManager.setRevocationListener(evictPairedSessionToken);
  }

  /// Drops the revocation listener, so it holds no reference past stop.
  void clearRevocationListener() {
    _pairingService?.tokenManager.setRevocationListener(null);
  }

  /// Remove a paired-session token from the in-memory map. Idempotent: if
  /// the token is unknown (already evicted, or never present) the call is a
  /// no-op so concurrent sweep + verify paths cannot fight.
  void evictPairedSessionToken(String sessionToken) {
    final grant = pairedSessionTokens.remove(sessionToken);
    if (grant != null) {
      _logInfo(
        '[AUTH] Evicted paired session token (${ctx.redactBearer(sessionToken)}) '
        'from in-memory map (scope=${grant.toSpec()})',
      );
    }
  }

  /// Periodic sweep that calls `TokenManager.purgeExpiredAndRevokedSessions`.
  /// Revocation propagation is bounded by its interval: direct revokes evict
  /// at once, but a token that reaches `expires_at` between requests is only
  /// found by the sweep.
  void scheduleTokenSweep() {
    _tokenSweepTimer?.cancel();
    _tokenSweepTimer = Timer.periodic(tokenSweepInterval, (_) {
      if (_tokenSweepFuture != null) return;
      final sweep = _runTokenSweep();
      _tokenSweepFuture = sweep;
      unawaited(
        sweep.whenComplete(() {
          if (identical(_tokenSweepFuture, sweep)) {
            _tokenSweepFuture = null;
          }
        }),
      );
    });
  }

  Future<void> _runTokenSweep() async {
    final service = _pairingService;
    if (service == null) return;
    try {
      final result = await service.tokenManager
          .purgeExpiredAndRevokedSessions();
      if (!result.isEmpty) {
        _logInfo(
          '[AUTH] Token sweep purged ${result.expiredTokens.length} expired '
          'and ${result.revokedTokens.length} revoked session '
          'token${result.revokedTokens.length == 1 ? '' : 's'}',
        );
      }
    } catch (e, st) {
      _logWarning('[AUTH] Token sweep failed: $e\n$st');
    }
  }

  /// Stops the token sweep and waits for a running one: a slow purge must
  /// finish before the pairing database is closed, and the single-flight gate
  /// keeps ticks from piling up writes when storage is degraded.
  Future<void> stopTokenSweep() async {
    _tokenSweepTimer?.cancel();
    _tokenSweepTimer = null;
    final tokenSweep = _tokenSweepFuture;
    if (tokenSweep != null) await tokenSweep;
    _tokenSweepFuture = null;
  }

  /// Closes the pairing database; the next use opens a new service. A
  /// database that never opened rethrows its open error on close, which is
  /// logged: nothing is open to close.
  Future<void> closePairing() async {
    final pairing = _pairingService;
    if (pairing == null) return;
    try {
      await pairing.close();
    } catch (e, st) {
      _logWarning('[AUTH] Pairing database close failed during stop: $e\n$st');
    }
    _pairingService = null;
  }
}

/// A credential a request presents; see `_credentialFrom`.
sealed class _Credential {
  const _Credential();
}

/// A socket's single-use `?ticket=`.
final class _Ticket extends _Credential {
  const _Ticket(this.ticket);
  final String ticket;
}

/// An Authorization header that is not `Bearer <token>`.
final class _MalformedHeader extends _Credential {
  const _MalformedHeader();
}

/// A bearer token from `?access_token=`, the Authorization header or the
/// session cookie ([fromCookie]); [sessionCookie] is the request's cookie,
/// which the CSRF check reads.
final class _Bearer extends _Credential {
  const _Bearer(this.token, {this.sessionCookie, this.fromCookie = false});
  final String token;
  final String? sessionCookie;
  final bool fromCookie;
}
