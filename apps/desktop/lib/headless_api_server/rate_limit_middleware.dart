part of '../headless_api_server.dart';

/// Rate limiting and the high-risk audit trail.
extension _HeadlessApiServerRateLimitMiddleware on HeadlessApiServer {
  Middleware _rateLimitMiddleware() {
    return createMiddleware(
      requestHandler: (request) {
        final path = '/${request.url.path}';
        // An authenticated request is limited per token and route class
        // (keyed by the principal, so clients behind one NAT do not share a
        // budget). The endpoint window below then applies to every request.
        final identity = ctx.authIdentityFrom(request);
        final routeClass = authRouteClassFrom(request);
        if (identity != null && routeClass != null) {
          final tokenDecision = _tokenBucketLimiter.tryConsume(
            tokenId: identity,
            routeClass: routeClass,
          );
          if (!tokenDecision.allowed) {
            return _denyRateLimited(
              request: request,
              path: path,
              decision: tokenDecision,
              bucketLabel: routeClass.wireName,
              identity: identity,
            );
          }
        }

        // Per client and endpoint.
        final decision = _rateLimiter.check(
          clientKey: hostClientKey(request),
          method: request.method,
          path: path,
          tier: RouteTable.of(request).policy.rate,
        );
        if (decision.allowed) {
          return null;
        }

        return _denyRateLimited(
          request: request,
          path: path,
          decision: decision,
          bucketLabel: 'endpoint',
          identity: identity,
        );
      },
    );
  }

  /// The 429 both buckets answer ([rateLimited], with the bucket and its
  /// ceiling).
  Response _denyRateLimited({
    required Request request,
    required String path,
    required RateLimitDecision decision,
    required String bucketLabel,
    String? identity,
  }) {
    final requestId = _requestIdFrom(request);
    // Redacted form of the principal for log lines: the digest is itself
    // safe to log (it's not a credential) but it's noisy. We surface
    // only the first eight hex chars in human-readable logs while
    // retaining the full digest in the structured fields so log search
    // can correlate across requests.
    final principalLog = identity == null
        ? 'anonymous'
        : identity.substring(0, identity.length < 8 ? identity.length : 8);
    final principalForBody = identity == null
        ? 'anonymous'
        : 'token-$principalLog';
    final message = 'Token $principalForBody exceeded $bucketLabel bucket';
    _logWarning(
      '[RATE][$requestId] ${request.method} $path limited '
      'bucket=$bucketLabel principal=$principalLog '
      'max=${decision.maxRequests} retry=${decision.retryAfterSeconds}s',
      fields: {
        'requestId': requestId,
        'method': request.method,
        'path': path,
        'bucket': bucketLabel,
        'principal': identity,
        'maxRequests': decision.maxRequests,
        'retryAfterSeconds': decision.retryAfterSeconds,
      },
    );
    return rateLimited(
      message: message,
      retryAfterSecs: decision.retryAfterSeconds,
      requestId: requestId,
      details: {'bucket': bucketLabel, 'maxRequests': decision.maxRequests},
    );
  }

  Middleware _highRiskAuditMiddleware() {
    return (innerHandler) {
      return (request) async {
        final path = '/${request.url.path}';
        final auditAction = RouteTable.of(request).policy.audit;
        if (auditAction == null) {
          return innerHandler(request);
        }

        final requestId = _requestIdFrom(request);
        final clientKey = hostClientKey(request);
        _logger.info(
          '[AUDIT][$requestId] $auditAction requested '
          'method=${request.method} path=$path client=$clientKey',
          source: 'HeadlessApiAudit',
          fields: {
            'requestId': requestId,
            'auditAction': auditAction,
            'method': request.method,
            'path': path,
            'client': clientKey,
            'phase': 'requested',
          },
        );

        final response = await innerHandler(request);
        _logger.info(
          '[AUDIT][$requestId] $auditAction completed '
          'status=${response.statusCode}',
          source: 'HeadlessApiAudit',
          fields: {
            'requestId': requestId,
            'auditAction': auditAction,
            'method': request.method,
            'path': path,
            'client': clientKey,
            'phase': 'completed',
            'statusCode': response.statusCode,
          },
        );
        return response;
      };
    };
  }
}
