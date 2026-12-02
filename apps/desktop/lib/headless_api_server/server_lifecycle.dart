part of '../headless_api_server.dart';

extension _HeadlessApiServerLifecycle on HeadlessApiServer {
  Future<void> _startServer() async {
    final handler = Pipeline()
        // First, so every middleware below reads the request's policy from
        // the route it matched.
        .addMiddleware(_routeTable.resolveMiddleware)
        .addMiddleware(_http.requestTracking())
        // Inside request tracking, so a request answered by its budget is
        // still logged as completed with status 503.
        .addMiddleware(
          handlerTimeoutMiddleware(
            onTimeout: (request, budget) => _logWarning(
              '[REQ][${_requestIdFrom(request)}] ${request.method} '
              '/${request.url.path} did not finish within '
              '${budget.inSeconds} s; answered 503 and closed the connection',
            ),
          ),
        )
        // Error translation must wrap downstream so
        // BadRequestError thrown anywhere lower becomes a structured 400.
        // It must be _outside_ auth/CORS so 4xx auth responses keep their
        // intended status (errorTranslationMiddleware only intercepts
        // exceptions, not non-2xx responses).
        .addMiddleware(
          errorTranslationMiddleware(
            logError: _logError,
            logWarning: _logWarning,
            requestIdFor: _requestIdFrom,
            shouldBypass: (request) => RouteTable.of(request).isWebSocket,
          ),
        )
        .addMiddleware(_http.cors())
        // The declared-Content-Length ceiling (header-only, no body read)
        // stays ahead of auth so an over-large declared upload is still
        // rejected with 413 without credentials; the chunked-body buffering is
        // deferred to the chunked-body limit below, AFTER auth, so an
        // unauthenticated client cannot force the server to buffer a body up to
        // the per-path cap before its token is checked.
        .addMiddleware(_http.contentLengthLimit())
        .addMiddleware(_http.linkVersion())
        .addMiddleware(_auth.pairedTokenHydrationGate())
        .addMiddleware(_auth.authMiddleware())
        .addMiddleware(_http.linkedWindow())
        .addMiddleware(_http.chunkedBodyLimit())
        .addMiddleware(_rateLimitMiddleware())
        .addMiddleware(_highRiskAuditMiddleware())
        // ownership gate runs AFTER auth so we only check ownership
        // for requests that already presented a valid token. Placed
        // before the router so the 409 short-circuits the handler.
        .addMiddleware(HostAuth.sessionOwnershipMiddleware(_sessionOwnership))
        .addMiddleware(_http.statusShare())
        .addHandler(_routeTable.dispatch);

    // Paired session tokens load from the pairing database, whose file only
    // opens on the first query. Start that before binding and hold requests
    // behind it: a request that arrived first would be judged against an
    // empty map, answered 403 "Invalid authentication token", and a remote
    // client takes that answer as final and asks its operator to re-pair.
    // Hydration catches its own errors, so a broken database still lets the
    // server come up and print its connect URL; the self-test reports it.
    final hydration = _auth.beginHydration();

    final bindAddress = bindLocalOnly
        ? InternetAddress.loopbackIPv4
        : InternetAddress.anyIPv4;
    // With a TLS SecurityContext the server binds HTTPS, and the WebSocket
    // layer is WSS because the underlying HttpServer is secure.
    final tls = tlsContext;
    final server = tls == null
        ? await HttpServer.bind(bindAddress, port)
        : await HttpServer.bindSecure(bindAddress, port, tls);
    // Requests are handled in the error zone the server starts in, the one
    // the host's providers were built in. shelf_io.serve would handle them in
    // a guarded zone of its own, and a provider future that failed in the
    // host's zone never completes for an await in another error zone: the
    // request then hangs until its time budget runs out.
    server.listen((request) => shelf_io.handleRequest(request, handler));
    _server = server;
    final scheme = tlsContext != null ? 'https' : 'http';
    _logInfo(
      'Headless API server running on $scheme://${_server!.address.host}:${_server!.port}',
    );
    if (tlsContext != null) {
      _logInfo(
        '[TLS] Transport encryption is ENABLED. Bearer tokens and pairing codes are protected on the wire.',
      );
    }
    if (_auth.hasConfiguredTokens) {
      _logInfo(
        '[AUTH] Authentication is ENABLED. All requests require Bearer token.',
      );
    } else if (allowUnauthenticated) {
      // The operator explicitly opted into the legacy fully-open behavior.
      // Surface it loudly so an accidental `--allow-unauthenticated` in a
      // production unit is impossible to miss in the logs.
      _logWarning(
        '[AUTH] UNAUTHENTICATED ACCESS IS ENABLED via --allow-unauthenticated '
        '(SKOTIQ_ALLOW_UNAUTHENTICATED). EVERY endpoint is served WITHOUT a '
        'token. Only use this on a fully trusted LAN or for local development.',
      );
      if (!bindLocalOnly) {
        _logWarning(
          '[AUTH] The open server is also bound to the LAN. Any device on the '
          'network can control this rig. This is unsafe for normal use.',
        );
      }
    } else {
      // FAIL CLOSED (default): no tokens configured, no opt-in. Privileged
      // endpoints reject with 401 until the appliance is paired or a token is
      // set; only the pairing/discovery/dashboard bootstrap surface is open.
      _logInfo(
        '[AUTH] No tokens configured. Server is FAIL CLOSED: only the pairing '
        'and dashboard bootstrap endpoints are reachable. Pair a device (or set '
        'SKOTIQ_AUTH_TOKEN / --auth-token) to unlock control. To deliberately '
        'serve everything unauthenticated on a trusted LAN, pass '
        '--allow-unauthenticated (SKOTIQ_ALLOW_UNAUTHENTICATED=1).',
      );
    }

    // Finish loading the paired session tokens (started before the bind) and
    // register a revocation listener so revokeDevice() / token expiry / the
    // periodic sweep all evict the in-memory entry synchronously without a
    // server restart.
    await _auth.finishHydration(hydration);
    // Best-effort: learn our own tailnet address so /api/info can hand it to a
    // remote client (no more reading the MagicDNS name off the appliance log).
    await _discoverTailscaleHostBestEffort();
    _auth.installRevocationListener();
    _auth.scheduleTokenSweep();

    // purge terminated jobs older than the manager's
    // retention window. 5-minute cadence keeps the worst-case age at
    // `retention + 5min` which is well within the documented 24h budget.
    _jobSweepTimer?.cancel();
    _jobSweepTimer = Timer.periodic(const Duration(minutes: 5), (_) {
      try {
        _jobManager.evictExpired();
      } catch (e) {
        _logWarning('JobManager sweep failed: $e');
      }
    });

    // Arm the unattended collaborative-mosaic driver so an owner appliance
    // auto-assembles (and a participant auto-downloads) the finished mosaic
    // with nobody watching. Reuses the same hub-credentialed
    // [CollaborativeMosaicService] the headless mosaic endpoints drive; a
    // no-hub config simply makes each refresh a quiet auth no-op until the
    // operator signs in.
    _collabMosaicPoller?.stop();
    final collabSettings = container.read(settingsDaoProvider);
    _collabMosaicPoller = CollaborativeMosaicPoller(
      service: container.read(collaborativeMosaicServiceProvider),
      projectsDao: container.read(mosaicProjectsDaoProvider),
      panelsDao: container.read(mosaicPanelsDaoProvider),
      logger: container.read(loggingServiceProvider),
      // Auto-upload an unattended rig's integrated panels only under the
      // operator's recorded unattended-upload consent (license + attribution +
      // auto opt-in); absence keeps uploads manual.
      uploadConsentResolver: () => resolveMosaicUploadConsent(collabSettings),
    )..start();

    // The Darkroom delivery retry sweep is deliberately NOT armed here. It
    // belongs to delivery, not to remote access: this start only runs when the
    // operator has switched the embedded server on, which is off on a fresh
    // install, so arming it here left a desktop GUI with no periodic sweep at
    // all while a stopped dawn pass promised the operator that "the retry sweep
    // resumes them". `resumeDarkroomWork` in the desktop bootstrap arms it in
    // every mode that owns the journal — including this daemon, which runs that
    // seam too — and `start()` is idempotent, so there is one timer either way.

    _fanOut.subscribeSources(
      onEquipmentEvent: _equipmentHandlers.forgetSharedStatus,
    );

    // start the LAN UDP push broadcaster (when wired). We start it
    // only when the server is non-loopback — loopback-only deployments
    // have no LAN to fan out on, so the bind would just waste sockets.
    final broadcaster = _fanOut.lanPushBroadcaster;
    if (broadcaster != null && !bindLocalOnly && !broadcaster.isStarted) {
      try {
        await broadcaster.start();
        _logInfo(
          '[push] LAN push broadcaster started '
          '(port=${broadcaster.port}, interfaces=${broadcaster.activeSinkCount})',
        );
      } catch (e, st) {
        // Bind failure is not fatal — UDP push is a supplement to the WS
        // fan-out. Surface a warning so the operator knows phones won't
        // wake on critical alerts when the WS is broken.
        _logWarning(
          '[push] LAN push broadcaster failed to start: $e\n$st — '
          'critical alerts will only reach phones via the WebSocket.',
        );
      }
    } else if (broadcaster != null && bindLocalOnly) {
      _logInfo(
        '[push] LAN push broadcaster supplied but server is loopback-only; '
        'broadcaster will not start.',
      );
    }
  }

  /// Scan local interfaces for a Tailscale CGNAT address (100.64.0.0/10 IPv4 or
  /// fd7a:115c::/32 IPv6) and cache it as the rig's tailnet host. Best-effort:
  /// any failure leaves the hint null and `/api/info` simply omits it.
  Future<void> _discoverTailscaleHostBestEffort() async {
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        type: InternetAddressType.any,
      );
      final address = LocalAddresses.tailnet(interfaces);
      if (address != null) {
        _tailscaleHost = address.address;
        _logInfo('[remote] tailnet address detected: ${address.address}');
      }
    } catch (e) {
      _logWarning('[remote] tailnet address scan failed: $e');
    }
  }

  Future<void> _stopServer() async {
    _sockets.stopHeartbeat();
    await _fanOut.stopSources();
    // The token sweep stops before the pairing database is torn down.
    await _auth.stopTokenSweep();
    _fanOut.eventReplayBuffer.clear();
    // Any in-flight job observes the cancellation flag and exits its next poll.
    _jobSweepTimer?.cancel();
    _jobSweepTimer = null;
    // In-flight stitches own their own cleanup; only the scheduling stops.
    _collabMosaicPoller?.stop();
    _collabMosaicPoller = null;
    // The Darkroom delivery retry sweep is not stopped here. It is armed by
    // `resumeDarkroomWork`, not by this start, and switching remote access off
    // is not a decision to stop delivering the night's files. It is closed
    // with the provider container when the process ends.
    await _jobManager.dispose();
    await _sessionOwnership.dispose();
    _auth.clearRevocationListener();
    await _fanOut.closeRunWatch();
    // WebRTC sessions go before the hub, so a datachannel send during the
    // hub's final detach does not race libwebrtc's close.
    await _webRtcLiveViewHandlers.dispose();
    // The live-view hub goes before the HTTP server, so an in-flight producer
    // tick sees the disposal flag and stops touching the backend.
    await _liveViewStreamHub.dispose();
    await _server?.close(force: true);
    _server = null;
    await _sockets.closeAll();
    // The collaboration manager lives as long as the server object: start
    // listens to it again. The pairing database is closed so a restart does
    // not leak its file handles.
    await _auth.closePairing();
  }
}
