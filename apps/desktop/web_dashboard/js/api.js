/**
 * Skotiq Headless API Client
 *
 * The dashboard's calls to the host, by route, over the shared browser client
 * (js/client.js), plus the event WebSocket.
 */

class SkotiqApi extends SkotiqClient {
  constructor() {
    super({
      // The release of the host that served this page (js/release.js). The
      // host refuses a request from another release (426 version_mismatch),
      // which is what a tab left open across a host update sends.
      release: SKOTIQ_RELEASE,
      requestIdPrefix: 'dash',
      // Cookies ride every request: the "remember" path is an HttpOnly
      // cookie, and cross-origin use is still gated by the host's
      // Access-Control-Allow-Credentials.
      credentials: 'include',
      timeoutMs: 8000,
      jsonContentType: 'always',
      emptyWriteBody: true,
      rateLimitSubject: 'session',
    });
    this._ws = null;
    this._wsReconnectTimer = null;
    this._wsReconnectDelay = 1000;
    this._maxReconnectDelay = 30000;
    this._wsHeartbeatTimer = null;
    this._lastWsMessageAt = 0;
    this._wsHeartbeatTimeoutMs = 90000;
    this._connectionTimeoutMs = 4000;
    this._eventListeners = new Map();
    this._connected = false;
    this._wsConnected = false;
  }

  /**
   * Configure the API base URL and auth token.
   * @param {string} baseUrl - e.g. "http://192.168.1.8:8080"
   * @param {string} authToken - Bearer token (empty string if auth disabled)
   * @param {string} deviceId - Paired device identifier for authenticated access
   */
  configure(baseUrl, authToken, deviceId) {
    this._baseUrl = baseUrl.replace(/\/+$/, '');
    this._authToken = authToken || '';
    this._deviceId = deviceId || '';
    this._connected = false;
    // A new credential ends any cookie session; the caller re-establishes it
    // through beginCookieSession.
    this._csrfToken = '';
    this._useSessionCookie = false;
  }

  get isConnected() { return this._connected; }
  get isWsConnected() { return this._wsConnected; }
  get usesHeaderAuth() {
    return !this._useSessionCookie && Boolean(this._authToken);
  }

  // =========================================================================
  // HTTP helpers
  // =========================================================================

  /// Call route [name] ([SkotiqClient.request]): `params`, `query`, `body`,
  /// `timeoutMs`.
  async _call(name, opts) {
    return this.request(name, opts);
  }

  /// Follow a job the host queued to its end and return its result.
  ///
  /// A job-returning action answers `{jobId, status}` at once and does the
  /// work afterwards; `started` is that answer. A host that ran the work
  /// before answering sends the result itself, which is returned as it is.
  /// A job that fails or is cancelled is thrown with the host's reason, kind
  /// `job_failed` / `job_cancelled`; one still running after `timeoutMs` is
  /// thrown as `job_timeout` and keeps running on the host.
  async followJob(started, opts) {
    const jobId = started && started.jobId;
    if (!jobId) return started;
    const o = opts || {};
    const timeoutMs = o.timeoutMs != null ? o.timeoutMs : 600000;
    const pollMs = o.pollMs != null ? o.pollMs : 1000;
    const deadline = Date.now() + timeoutMs;
    for (;;) {
      const job = await this._call('JobApi.getJob', { params: { jobId } });
      const state = job && job.state;
      if (state === 'succeeded') return job.result || {};
      if (state === 'failed' || state === 'cancelled') {
        const error = (job && job.error) || {};
        throw new SkotiqApiError(
          state === 'failed' ? 'job_failed' : 'job_cancelled',
          error.message || (state === 'failed' ? 'The host reported a failure' : 'Cancelled'),
          { jobId, code: error.code, details: error.details },
        );
      }
      if (o.onProgress) o.onProgress(job);
      if (Date.now() >= deadline) {
        throw new SkotiqApiError(
          'job_timeout',
          'No result after ' + Math.round(timeoutMs / 60000) +
            ' min; it is still running on the host',
          { jobId },
        );
      }
      await new Promise((resolve) => setTimeout(resolve, pollMs));
    }
  }

  /// A file download from route [name]: the blob and its
  /// content-disposition. Not held by the rate-limit window (a 429 still
  /// opens it).
  async _getBlob(name, opts) {
    const o = opts || {};
    const route = skotiqRoute(name, o.params, o.query);
    const resp = await this._fetch('GET', route.path, {
      timeoutMs: o.timeoutMs,
      ungated: true,
    });
    if (resp.status === 429) {
      const secs = SkotiqClient.retryAfterSecs(
        SkotiqClient.parseJson(await resp.text()), resp.headers.get('retry-after'));
      this._rateLimitedUntil = Date.now() + secs * 1000;
      throw new SkotiqApiError(
        'rate_limited',
        'Server is rate-limiting this session',
        { retryAfterSecs: secs, path: route.path },
      );
    }
    this._rateLimitedUntil = 0;
    if (!resp.ok) {
      const text = await resp.text();
      const refusal = SkotiqClient.versionRefusal(
        resp.status, SkotiqClient.parseJson(text), 'GET', route.path);
      if (refusal) throw refusal;
      throw new SkotiqApiError(
        'http_error',
        'GET ' + route.path + ' failed (' + resp.status + '): ' + text,
        { status: resp.status, path: route.path, body: text },
      );
    }
    return {
      blob: await resp.blob(),
      contentDisposition: resp.headers.get('content-disposition') || '',
    };
  }

  /// A binary read from route [name] with the time limit [timeoutMs]: the
  /// Response, or the refusal thrown. 404 and the statuses in [plainStatuses]
  /// come back for the caller to read.
  async _getBinary(name, query, timeoutMs, plainStatuses) {
    const route = skotiqRoute(name, null, query);
    const resp = await this._fetch('GET', route.path, { timeoutMs, plain: true });
    if (resp.ok || plainStatuses.includes(resp.status)) return { resp, path: route.path };
    const text = await resp.text();
    const refusal = SkotiqClient.versionRefusal(
      resp.status, SkotiqClient.parseJson(text), 'GET', route.path);
    if (refusal) throw refusal;
    throw new Error('GET ' + route.path + ' failed (' + resp.status + '): ' + text);
  }

  // =========================================================================
  // Core
  // =========================================================================

  async getInfo() { return this._call('SystemApi.info'); }
  async getStatus() { return this._call('SystemApi.status'); }

  // =========================================================================
  // Devices
  // =========================================================================

  /** The devices the host knows about, with their state and the last scan. */
  async getDevices() {
    return this._call('DeviceDiscoveryApi.getDevices');
  }

  async connectDevice(deviceId, deviceType) {
    return this._call('DeviceApi.connectDevice', { body: { deviceId, deviceType } });
  }

  async disconnectDevice(deviceId, deviceType) {
    return this._call('DeviceApi.disconnectDevice', { body: { deviceId, deviceType } });
  }

  // =========================================================================
  // Camera
  // =========================================================================

  async cameraExpose(deviceId, exposureTime, opts) {
    return this._call('DeviceApi.cameraExpose', { body: {
      deviceId,
      exposureTime,
      frameType: (opts && opts.frameType) || 'light',
      gain: opts && opts.gain,
      offset: opts && opts.offset,
      binX: (opts && opts.binX) || 1,
      binY: (opts && opts.binY) || 1,
      // Subframe x/y/width/height pass through whenever the dashboard panel
      // has explicit values entered — undefined falls back to full-frame on
      // the backend, which is the same default as the desktop UI.
      x: opts && opts.x,
      y: opts && opts.y,
      width: opts && opts.width,
      height: opts && opts.height,
    } });
  }

  async cameraAbort(deviceId) {
    return this._call('DeviceApi.cameraAbort', { body: { deviceId } });
  }

  async cameraGetLastImage(deviceId) {
    return this._call('DeviceApi.cameraGetLastImage', { query: { deviceId: String(deviceId) } });
  }

  /**
   * JPEG preview of the last capture (preferred for browser clients).
   * Stats/histogram arrive in the `x-image-meta` header (base64 JSON).
   */
  async cameraGetLastImageJpeg(deviceId, opts) {
    const o = opts || {};
    const { resp } = await this._getBinary(
      'DeviceApi.cameraGetLastImageJpeg',
      { deviceId: deviceId || '', maxWidth: o.maxWidth, quality: o.quality },
      this._requestTimeoutMs,
      [404],
    );
    if (resp.status === 404) {
      return { image: null, blob: null, meta: null };
    }
    const metaHeader = resp.headers.get('x-image-meta');
    let meta = null;
    if (metaHeader) {
      try {
        const json = atob(metaHeader);
        meta = JSON.parse(json);
      } catch (_) {
        meta = null;
      }
    }
    const blob = await resp.blob();
    return { image: meta, blob, meta };
  }

  /**
   * Host-authoritative 16-bit raw pixels for the last capture (little-endian u16).
   */
  async getLastRawImageData(deviceId) {
    const { resp, path } = await this._getBinary(
      'ImagingApi.getLastRawImageData',
      { deviceId: deviceId || '' },
      Math.max(this._requestTimeoutMs, 60000),
      [404, 503],
    );
    if (resp.status === 404 || resp.status === 503) {
      const err = new Error('GET ' + path + ' failed (' + resp.status + ')');
      err.status = resp.status;
      throw err;
    }
    const buffer = await resp.arrayBuffer();
    if (buffer.byteLength % 2 !== 0) {
      throw new Error(
        'GET ' + path + ' returned an odd-length 16-bit payload (' +
        buffer.byteLength + ' bytes)',
      );
    }
    // The wire contract is explicitly little-endian. Uint16Array uses the
    // browser host's native byte order, so decode through DataView instead.
    const view = new DataView(buffer);
    const pixels = new Uint16Array(buffer.byteLength / 2);
    for (let i = 0; i < pixels.length; i += 1) {
      pixels[i] = view.getUint16(i * 2, true);
    }
    return pixels;
  }

  async cameraSetCooling(deviceId, enabled, targetTemp) {
    return this._call('DeviceApi.cameraSetCooling', { body: { deviceId, enabled, targetTemp } });
  }

  // What the camera's sensitivity control takes: `isoSpeeds` lists a DSLR
  // or mirrorless body's ISO speeds (the gain it takes is the ISO number);
  // empty for a gain camera.
  async cameraGetCapabilities(deviceId) {
    return this._call('EquipmentApi.cameraCapabilities', { query: { deviceId: deviceId || '' } });
  }

  async cameraSetGain(deviceId, gain) {
    return this._call('DeviceApi.cameraSetGain', { body: { deviceId, gain } });
  }

  async cameraSetOffset(deviceId, offset) {
    return this._call('DeviceApi.cameraSetOffset', { body: { deviceId, offset } });
  }

  // Dedicated cooling-state endpoint. Source of truth is the camera status
  // model; this endpoint just projects the four cooling fields so the cooling
  // panel can poll at its own cadence without pulling the full status blob.
  async cameraGetCooling(deviceId) {
    return this._call('DeviceApi.cameraGetCooling', { query: { deviceId: deviceId || '' } });
  }

  // Binning and subframe are committed by cameraExpose's binX/binY/x/y/
  // width/height body fields. Why no separate /api/camera/binning or
  // /api/camera/subframe endpoint: ASCOM cameras only commit these at
  // StartExposure time, so a standalone setter would either no-op or
  // fight the next expose body. The dashboard sends them per-expose.
  // These no-op shims keep the endpoint names alive in the
  // client surface so future code can call them uniformly.
  async cameraSetBinning(_deviceId, _binX, _binY) {
    return { status: 'queued', message: 'Binning applies on next Expose' };
  }

  async cameraSetSubframe(_deviceId, _x, _y, _width, _height) {
    return { status: 'queued', message: 'Subframe applies on next Expose' };
  }

  // Reset any pending subframe state — currently a no-op (subframe lives in
  // the input fields), kept so callers can express intent uniformly.
  clearPendingSubframe() { /* nothing to clear today */ }

  // =========================================================================
  // Equipment Status
  // =========================================================================

  async getCameraStatus(deviceId) {
    return this._call('EquipmentApi.cameraStatus', { query: { deviceId: deviceId || '' } });
  }

  async getMountStatus(deviceId) {
    return this._call('EquipmentApi.mountStatus', { query: { deviceId: deviceId || '' } });
  }

  async getFocuserStatus(deviceId) {
    return this._call('EquipmentApi.focuserStatus', { query: { deviceId: deviceId || '' } });
  }

  async getFilterWheelStatus(deviceId) {
    return this._call('EquipmentApi.filterWheelStatus', { query: { deviceId: deviceId || '' } });
  }

  async getRotatorStatus(deviceId) {
    return this._call('EquipmentApi.rotatorStatus', { query: { deviceId: deviceId || '' } });
  }

  // =========================================================================
  // Mount
  // =========================================================================

  /// Send a mount move. The host stops the guider first and says what the
  /// guider did. A park or home that went ahead with the guider silent
  /// carries a `notice`, handed to `onMoveNotice`. A GoTo the host refused
  /// because the guider is not answering (409 `guider_not_answering`) asks
  /// the operator once through `confirmSilentGuider` and, on a yes, is sent
  /// again with the guider's silence accepted; on a no it throws
  /// `guider_not_answering`.
  async _mountMove(name, body) {
    // The host waits up to 10 s for the guider before it answers a move.
    const moveTimeoutMs = 20000;
    let result;
    try {
      result = await this._call(name, { body, timeoutMs: moveTimeoutMs });
    } catch (e) {
      if (!SkotiqApi._isGuiderNotAnswering(e)) throw e;
      const ask = this.confirmSilentGuider || ((question) => window.confirm(question));
      const moveAnyway = await ask(
        'The guider is not answering, so guiding cannot be stopped first. ' +
        'A guider that is still guiding will chase the move and lose its star. ' +
        'Move anyway?',
      );
      if (!moveAnyway) {
        throw new SkotiqApiError(
          'guider_not_answering',
          'The guider is not answering, so the mount was not moved',
          e.detail,
        );
      }
      result = await this._call(name, {
        body: Object.assign({}, body, { guiderSilentOk: true }),
        timeoutMs: moveTimeoutMs,
      });
    }
    if (result && result.notice && this.onMoveNotice) this.onMoveNotice(result.notice);
    return result;
  }

  static _isGuiderNotAnswering(e) {
    if (!(e instanceof SkotiqApiError) || e.status !== 409) return false;
    try {
      return JSON.parse(e.detail.body).error ===
        WIRE_ERROR_CODES.guiderNotAnswering;
    } catch (_) {
      return false;
    }
  }

  async mountSlew(deviceId, ra, dec) {
    return this._mountMove('DeviceApi.mountSlew', { deviceId, ra, dec });
  }

  async mountSync(deviceId, ra, dec) {
    return this._call('DeviceApi.mountSync', { body: { deviceId, ra, dec } });
  }

  async mountPark(deviceId) {
    return this._mountMove('DeviceApi.mountPark', { deviceId });
  }

  async mountUnpark(deviceId) {
    return this._call('DeviceApi.mountUnpark', { body: { deviceId } });
  }

  async mountSetTracking(deviceId, enabled) {
    return this._call('DeviceApi.mountSetTracking', { body: { deviceId, enabled } });
  }

  async mountAbort(deviceId) {
    return this._call('DeviceApi.mountAbort', { body: { deviceId } });
  }

  async mountGetStatus(deviceId) {
    return this._call('DeviceApi.mountGetStatus', { query: { deviceId: deviceId || '' } });
  }

  async mountMoveAxis(deviceId, axis, rate) {
    return this._call('DeviceApi.mountMoveAxis', { body: { deviceId, axis, rate } });
  }

  // =========================================================================
  // Focuser
  // =========================================================================

  async focuserMoveTo(deviceId, position) {
    return this._call('DeviceApi.focuserMoveTo', { body: { deviceId, position } });
  }

  async focuserMoveRelative(deviceId, delta) {
    return this._call('DeviceApi.focuserMoveRelative', { body: { deviceId, delta } });
  }

  async focuserHalt(deviceId) {
    return this._call('DeviceApi.focuserHalt', { body: { deviceId } });
  }

  // Returns FocuserStatus (position, moving, temperature). Why a wrapper:
  // the dashboard reads from /api/equipment/focuser/status and renders
  // position/temp from the same payload — keeping the call here matches the
  // mountGetStatus/cameraGetStatus pattern.
  async focuserGetStatus(deviceId) {
    return this._call('EquipmentApi.focuserStatus', { query: { deviceId: deviceId || '' } });
  }

  // Autofocus requires a camera + exposure parameters; the dashboard sends
  // sensible defaults from the connected camera's last gain and a 3s sub.
  // Step sizes mirror the desktop AutofocusDialog defaults. Answers as soon
  // as the sweep is queued; `followJob` gives its result.
  async autofocusStart(deviceId, cameraId, opts) {
    return this._call('DeviceApi.autofocusStart', { body: {
      deviceId,
      cameraId,
      exposureTime: (opts && opts.exposureTime) || 3.0,
      stepSize: (opts && opts.stepSize) || 50,
      stepsOut: (opts && opts.stepsOut) || 5,
      method: (opts && opts.method) || 'VCurve',
      binning: (opts && opts.binning) || 2,
    } });
  }

  async autofocusCancel(deviceId) {
    return this._call('DeviceApi.autofocusCancel', { body: { deviceId } });
  }

  // =========================================================================
  // Filter Wheel
  // =========================================================================

  async filterWheelSetPosition(deviceId, position) {
    return this._call('DeviceApi.filterWheelSetPosition', { body: { deviceId, position } });
  }

  async filterWheelGetNames(deviceId) {
    return this._call('DeviceApi.filterWheelGetNames', { query: { deviceId: deviceId || '' } });
  }

  async filterWheelSetByName(deviceId, filterName) {
    // The backend payload key is `name` (see handleFilterWheelSetByName).
    // Sending `filterName` instead trips the validator with
    // "field 'name' required".
    return this._call('DeviceApi.filterWheelSetByName', { body: { deviceId, name: filterName } });
  }

  // Combined "list of positions with names + offsets" for the click-to-rotate
  // panel. Filter offsets come from /api/focus-model/filter-offsets (the
  // single source of truth shared with the autofocus model). Why two GETs:
  // there is no combined endpoint and we want offsets to survive even when
  // a wheel reports placeholder names like "Filter 1" .. "Filter 8".
  async filterWheelGetPositions(deviceId) {
    const [namesResp, status, offsetsResp] = await Promise.all([
      this.filterWheelGetNames(deviceId),
      this._call('EquipmentApi.filterWheelStatus', { query: { deviceId: deviceId || '' } }),
      // Why catch: the focus model offsets endpoint requires an active
      // profile; on a fresh install it can 404. Treat that as "no offsets"
      // rather than failing the whole panel render.
      this._call('FocusModelApi.getFilterOffsets').catch(() => ({})),
    ]);
    const names = (namesResp && namesResp.names) || [];
    const offsets = (offsetsResp && (offsetsResp.offsets || offsetsResp)) || {};
    const positions = names.map((name, idx) => ({
      position: idx,
      name: name || ('Slot ' + idx),
      // offsets is keyed by filter name in the focus model service
      offset: offsets && offsets[name] != null ? Number(offsets[name]) : null,
    }));
    return {
      positions,
      currentPosition: status && status.position != null ? Number(status.position) : -1,
      filterCount: positions.length,
    };
  }

  // =========================================================================
  // Rotator
  // =========================================================================

  async rotatorMoveTo(deviceId, angle) {
    return this._call('DeviceApi.rotatorMoveTo', { body: { deviceId, angle } });
  }

  async rotatorMoveRelative(deviceId, delta) {
    return this._call('DeviceApi.rotatorMoveRelative', { body: { deviceId, delta } });
  }

  async rotatorHalt(deviceId) {
    return this._call('DeviceApi.rotatorHalt', { body: { deviceId } });
  }

  async rotatorGetAngle(deviceId) {
    return this._call('DeviceApi.rotatorGetStatus', { query: { deviceId: deviceId || '' } });
  }

  async rotatorGetStatus(deviceId) {
    return this._call('EquipmentApi.rotatorStatus', { query: { deviceId: deviceId || '' } });
  }

  // POST /api/rotator/sync — Sync rotator's reported sky angle to the
  // supplied position-angle without moving the hardware. Canonical field is
  // `positionAngle` (matches plate-solve terminology); the handler also
  // accepts `angle` as an alias for older clients.
  async rotatorSync(deviceId, positionAngle) {
    return this._call('DeviceApi.rotatorSync', { body: { deviceId, positionAngle } });
  }

  // =========================================================================
  // Targets (autocomplete)
  // =========================================================================

  async targetsSearch(query) {
    // Search both user-saved targets and the installed star/DSO catalogs.
    // The dashboard labels this surface "Target Catalog" and the framing
    // wizard promises catalog IDs; querying only /api/targets/search made M31
    // return no matches on a host with a fully installed catalog.
    const [savedResult, catalogResult] = await Promise.allSettled([
      this._call('TargetApi.searchTargets', { query: { query: query || '' } }),
      this._call('PlanetariumApi.catalogSearch', { query: { query: query || '' } }),
    ]);
    if (savedResult.status === 'rejected'
        && catalogResult.status === 'rejected') {
      throw savedResult.reason;
    }

    const saved = savedResult.status === 'fulfilled'
      ? ((savedResult.value && savedResult.value.targets) || [])
      : [];
    const catalog = catalogResult.status === 'fulfilled'
      ? ((catalogResult.value && catalogResult.value.results) || [])
      : [];
    const targets = saved.slice();
    const seen = new Set(saved.map((target) => String(
      target.catalogId || target.name || '',
    ).trim().toLowerCase()));

    for (const object of catalog) {
      const key = String(object.catalogId || object.name || '')
        .trim().toLowerCase();
      if (key && seen.has(key)) continue;
      if (key) seen.add(key);
      targets.push({
        // Catalog entries are not target-table rows until the user saves one.
        // Keep id null so framing save creates a row instead of PUTting a
        // synthetic catalog identifier to /api/targets/<id>.
        id: null,
        name: object.name,
        catalogId: object.catalogId,
        ra: object.raHours,
        dec: object.dec,
        objectType: object.type,
        constellation: object.constellation,
        magnitude: object.magnitude,
        sizeArcmin: object.size,
      });
    }
    return { targets };
  }

  // mountSlewToRaDec and mountAbortSlew are aliases over mountSlew /
  // mountAbort to keep app.js handlers readable.
  async mountSlewToRaDec(deviceId, raHours, decDeg) {
    return this.mountSlew(deviceId, raHours, decDeg);
  }

  async mountAbortSlew(deviceId) {
    return this.mountAbort(deviceId);
  }

  // =========================================================================
  // Guiding: the host's guider (PHD2 or the built-in guider), and PHD2's
  // connection
  // =========================================================================

  async phd2Connect(host, port) {
    return this._call('GuidingApi.phd2Connect', { body: { host: host || 'localhost', port: port || 4400 } });
  }

  async phd2Disconnect() {
    return this._call('GuidingApi.phd2Disconnect', { body: {} });
  }

  async guiderStartGuiding(settlePixels, settleTime, settleTimeout) {
    return this._call('GuidingApi.guiderStartGuiding', { body: {
      settlePixels: settlePixels || 1.0,
      settleTime: settleTime || 10.0,
      settleTimeout: settleTimeout || 60.0,
    } });
  }

  async guiderStopGuiding() {
    return this._call('GuidingApi.guiderStopGuiding', { body: {} });
  }

  async guiderGetStatus() {
    return this._call('GuidingApi.guiderGetStatus');
  }

  async guiderDither(amount) {
    return this._call('GuidingApi.guiderDither', { body: { amount: amount || 5.0 } });
  }

  async guiderSetPaused(paused) {
    return this._call('GuidingApi.guiderSetPaused', { body: { paused } });
  }

  // =========================================================================
  // Sequencer
  // =========================================================================

  async sequencerGetStatus() {
    return this._call('SequencerApi.status');
  }

  async sequencerStart() {
    return this._call('SequencerApi.start', { body: {} });
  }

  async sequencerStop() {
    return this._call('SequencerApi.stop', { body: {} });
  }

  async sequencerPause() {
    return this._call('SequencerApi.pause', { body: {} });
  }

  async sequencerResume() {
    return this._call('SequencerApi.resume', { body: {} });
  }

  async sequencerSkip() {
    return this._call('SequencerApi.skip', { body: {} });
  }

  async sequencerReset() {
    return this._call('SequencerApi.reset', { body: {} });
  }

  async sequencerLoad(sequenceData) {
    return this._call('SequencerApi.load', { body: sequenceData });
  }

  // =========================================================================
  // Profiles
  // =========================================================================

  async getProfiles() { return this._call('ProfileApi.getProfiles'); }
  async getActiveProfile() { return this._call('ProfileApi.getActiveProfile'); }

  // =========================================================================
  // Settings
  // =========================================================================

  async getSettings() { return this._call('ProfileApi.getSettings'); }
  async getLocation() { return this._call('ProfileApi.getLocation'); }

  // =========================================================================
  // Weather
  // =========================================================================

  async getWeatherSafeImaging() { return this._call('WeatherApi.checkSafeImaging'); }

  async weatherGetCurrent() {
    return this._call('WeatherApi.getCurrent');
  }

  // =========================================================================
  // Safety — ops panels
  // =========================================================================

  // Aggregate safety status across all connected safety monitors.
  // Returns { isSafe, monitorsConnected, monitors[], failModeWarning, ... }
  async safetyGetStatus() {
    return this._call('SafetyMonitorApi.safetyStatus');
  }

  // =========================================================================
  // Sequences — listing + load by id (ops panels)
  // =========================================================================

  // List sequences saved in the database. Excludes templates (handled by a
  // separate endpoint). Each entry: { id, name, description, rootNodeId,
  // isTemplate, createdAt, updatedAt }.
  async sequencerList() {
    return this._call('SequenceManagementApi.getAllSequences');
  }

  // Load and start atomically on the host. The host owns both the persisted
  // sequence schema and native-executor serialization; browser-side database
  // DTOs are intentionally not treated as native sequence definitions.
  async sequencerLoadAndStart(sequenceId) {
    const parsedId = Number(sequenceId);
    if (!Number.isInteger(parsedId) || parsedId < 1) {
      throw new Error('Invalid sequence id: ' + sequenceId);
    }
    return this._call('SequencerApi.loadAndStart', { body: {
      sequenceId: parsedId,
    } });
  }

  // Abort = stop. The dashboard UI labels this control "Abort"; the server
  // route is "stop". The alias lets each side keep its own vocabulary.
  async sequencerAbort() {
    return this.sequencerStop();
  }

  // =========================================================================
  // Checkpoint resume — ops panels
  // =========================================================================

  // TODO: the sequencer supports a single active checkpoint, not a list.
  // /api/sequencer/checkpoint/has + /api/sequencer/checkpoint/info return
  // that single entry. The UI renders a picker, so normalise the response to
  // an array of length 0 or 1; multi-checkpoint support would change the wire
  // format here and nothing in the UI, which already iterates over an array.
  async sequencerListCheckpoints() {
    const hasResp = await this._call('SequencerApi.hasCheckpoint');
    if (!hasResp || !hasResp.hasCheckpoint) {
      return { checkpoints: [] };
    }
    const infoResp = await this._call('SequencerApi.getCheckpointInfo');
    const info = infoResp && infoResp.info;
    if (!info) {
      return { checkpoints: [] };
    }
    return { checkpoints: [info] };
  }

  async sequencerResumeCheckpoint() {
    return this._call('SequencerApi.resumeFromCheckpoint', { body: {} });
  }

  async sequencerDiscardCheckpoint() {
    return this._call('SequencerApi.discardCheckpoint', { body: {} });
  }

  // =========================================================================
  // Dome — ops panels
  // =========================================================================

  async domeOpen(deviceId) {
    return this._call('DomeApi.open', { body: { deviceId } });
  }

  async domeClose(deviceId) {
    return this._call('DomeApi.close', { body: { deviceId } });
  }

  async domeSlew(deviceId, azimuth) {
    return this._call('DomeApi.slew', { body: { deviceId, azimuth } });
  }

  async domePark(deviceId) {
    return this._call('DomeApi.park', { body: { deviceId } });
  }

  async domeGetStatus(deviceId) {
    return this._call('DomeApi.status', { query: { deviceId: deviceId || '' } });
  }

  // The host payload key is `enable` (matching NetworkBackend and
  // DomeHandlers). Sending `enabled` made the server apply its default `true`,
  // so turning this toggle off silently re-enabled dome slaving.
  async domeSyncToMount(deviceId, enabled) {
    return this._call('DomeApi.domeSync', { body: { deviceId, enable: enabled } });
  }

  // =========================================================================
  // Profiles — ops panels
  // =========================================================================

  async profilesGetList() {
    return this._call('ProfileApi.getProfiles');
  }

  async profilesGetActive() {
    return this._call('ProfileApi.getActiveProfile');
  }

  async profilesActivate(profileId) {
    return this._call('ProfileApi.loadProfile', { params: { profileId }, body: {} });
  }

  // TODO: no /api/profiles/reload endpoint exists. The desktop UI re-reads
  // the active profile to pick up out-of-band edits; re-activating the active
  // profile id has equivalent effect here, forcing device caches + filter
  // offsets to repopulate from disk.
  async profilesReload() {
    const active = await this.profilesGetActive();
    const profile = active && active.profile;
    if (!profile || !profile.id) {
      throw new Error('No active profile to reload');
    }
    return this.profilesActivate(profile.id);
  }

  // =========================================================================
  // Analytics — session summary (ops panels)
  // =========================================================================

  // TODO: there is no /api/analytics/session-summary endpoint. The closest
  // are /api/sessions/active (the row with totalExposures /
  // totalIntegrationSecs / avgHfr) and the science bundle (the transparency
  // sample series behind the sparkline). Compose them so the dashboard panel
  // has both the headline stats and the transparency trend without a new
  // server route.
  async analyticsGetSessionSummary() {
    const active = await this._call('AnalyticsApi.getActiveSession');
    const session = active && active.session;
    if (!session) {
      return {
        session: null,
        transparency: [],
      };
    }
    let transparency = [];
    try {
      const bundle = await this._call('ScienceApi.getSessionBundle', {
        params: { sessionId: session.id },
      });
      transparency = (bundle && bundle.transparency) || [];
    } catch (e) {
      // Why swallow: science telemetry is optional — many sessions are
      // imaging-only and have no transparency samples recorded. A 404 or
      // empty bundle is not an error condition for the analytics panel.
      transparency = [];
    }
    return { session, transparency };
  }
  // =========================================================================
  // Plate Solve
  // =========================================================================

  // /api/plate-solve takes a file system path. The web dashboard finds the
  // path by querying /api/images/recent?limit=1 for the most recently
  // captured image (the desktop's AutoSaveService writes it to disk before
  // the row lands in the images table) and feeds the resulting filePath in.
  async plateSolve(imagePath, hint) {
    const started = await this._call('ImagingApi.plateSolve', { body: {
      imagePath,
      ra: hint && hint.ra,
      dec: hint && hint.dec,
      fov: hint && hint.fov,
    } });
    return this.followJob(started, { timeoutMs: 330000 });
  }

  // Most-recent captured image — used so the plate-solve panel can solve
  // "the current frame" without the operator typing a filesystem path.
  async imagesGetRecent(limit) {
    return this._call('SessionApi.getRecentImages', { query: { limit: limit || 1 } });
  }

  // =========================================================================
  // Image gallery + log tail
  //
  // The gallery panel uses /api/images?limit=N (full listing) plus
  // /api/images/{id}/thumbnail for the per-row image. The log panel
  // uses /api/logs/tail (SSE) — EventSource doesn't accept custom
  // headers so the bearer goes through ?access_token=, the query-param
  // fallback the server accepts on SSE endpoints (see
  // headless_api_server.dart).
  // =========================================================================

  /// Paginated list of captured images, newest first. The query mirrors
  /// the desktop's image-history panel so the JSON shape is reused
  /// without a new wire type. Defaults limit to 24 — enough rows to
  /// fill a typical 6-wide gallery on a laptop without paginating.
  async imagesGetAll(opts) {
    const o = opts || {};
    return this._call('SessionApi.getAllImages', {
      query: {
        limit: o.limit != null ? o.limit : 24,
        offset: o.offset,
        sessionId: o.sessionId,
        targetId: o.targetId,
      },
    });
  }

  /// Build the URL for the per-image thumbnail. We do NOT fetch the
  /// blob here — `<img src>` lets the browser cache it across re-
  /// renders, which is much friendlier on slow LAN links than blob
  /// URL juggling.
  imageThumbnailUrl(imageId, opts) {
    return this._baseUrl + this._thumbnailRoute(imageId, opts).path;
  }

  _thumbnailRoute(imageId, opts) {
    const o = opts || {};
    return skotiqRoute('SessionApi.getImageThumbnail', { imageId },
      { maxWidth: o.maxWidth, quality: o.quality });
  }

  async imageThumbnailBlob(imageId, opts) {
    const o = opts || {};
    return this._getBlob('SessionApi.getImageThumbnail', {
      params: { imageId },
      query: { maxWidth: o.maxWidth, quality: o.quality },
      timeoutMs: 60000,
    });
  }

  /// Build the download URL for cookie/no-auth sessions. Bearer-only browser
  /// sessions must use imageDownloadBlob() because URL navigation cannot add
  /// an Authorization header and the server intentionally rejects bearer
  /// tokens in general query strings.
  imageDownloadUrl(imageId) {
    return this._baseUrl +
      skotiqRoute('SessionApi.downloadImage', { imageId }).path;
  }

  async imageDownloadBlob(imageId) {
    return this._getBlob('SessionApi.downloadImage', {
      params: { imageId },
      timeoutMs: 120000,
    });
  }

  /// Subscribe to /api/logs/tail (SSE). Returns the [EventSource] so
  /// the caller can `.close()` it on teardown.
  ///
  /// TWO things about this endpoint are not the SSE defaults, and getting
  /// either wrong produces a stream that opens cleanly and tells you nothing.
  ///
  /// 1. Its frames are NAMED. `log_handlers.dart` writes
  ///    `id: …\nevent: log\ndata: {…}` per entry and `event: replay-done`
  ///    once the ring-buffer replay is finished — and says why in its own
  ///    comment ("A custom event name is used so default `message` listeners
  ///    don't see it"). `EventSource.onmessage` fires only for frames with NO
  ///    event name, so a client wired to onmessage receives nothing at all.
  ///    Listen per name.
  /// 2. The severity parameter is `severity`, and it is an allow-LIST of exact
  ///    level names — not the `minSeverity` floor that /api/logs/recent reads.
  ///    Sending `minSeverity` here is not an error, it is silently ignored.
  ///    [minSeverity] is expanded to the levels at or above it, which is
  ///    what the control promises.
  ///
  /// Why we send the bearer via ?access_token: EventSource has no
  /// header API, so the server's SSE handler accepts the token as a
  /// query parameter for this endpoint specifically (same convention
  /// as run-watch SSE).
  subscribeLogTail(minSeverity, onEntry, onError, onReplayDone) {
    const severities = SkotiqApi.logSeveritiesAtOrAbove(minSeverity);
    const source = new EventSource(this.eventStreamUrl('LogApi.tail', {
      severity: severities.length ? severities.join(',') : null,
    }));
    source.addEventListener('log', (msg) => {
      if (!msg || !msg.data) return;
      try {
        const payload = JSON.parse(msg.data);
        onEntry(payload);
      } catch (_) {
        // A frame whose data will not parse is not an entry we can render.
      }
    });
    if (typeof onReplayDone === 'function') {
      source.addEventListener('replay-done', () => onReplayDone());
    }
    if (typeof onError === 'function') {
      source.onerror = (err) => onError(err);
    }
    return source;
  }

  /// `LogLevel` as the server declares it (logging_service.dart), in order.
  ///
  /// `trace` and `warn` are NOT members: `LoggingService.parseLogLevel` matches
  /// `LogLevel.values` by exact name, so those two were rejected outright by
  /// any endpoint that reads them. The dashboard's own selector offered both.
  static get logLevels() {
    return ['debug', 'info', 'warning', 'error', 'critical'];
  }

  /// The allow-list the tail wants for a "minimum severity" of [minSeverity].
  ///
  /// An unknown name yields the empty list, which sends no filter at all —
  /// every entry, rather than a silently narrowed stream the operator did not
  /// ask for.
  static logSeveritiesAtOrAbove(minSeverity) {
    const levels = SkotiqApi.logLevels;
    const at = levels.indexOf(String(minSeverity || '').toLowerCase());
    return at < 0 ? [] : levels.slice(at);
  }

  // Save the camera's last in-memory capture to disk as FITS so the plate
  // solver can read it. The server already exposes this endpoint for the
  // desktop's auto-save fallback; the web client reuses it for "plate-solve
  // current frame" when no DB-tracked image exists yet.
  async imagingSaveFitsFromCapture(deviceId, filePath, headerData) {
    return this._call('ImagingApi.saveFitsFromLastCapture', { body: {
      deviceId,
      filePath,
      headerData: headerData || {},
    } });
  }

  // =========================================================================
  // Polar Alignment
  // =========================================================================

  // The desktop backend uses snake_case for the polar alignment payload (see
  // SessionHandlers.handleStartPolarAlignment). Keep the wire shape identical
  // here rather than auto-camelCasing — the validator on the server side
  // rejects unknown fields.
  async polarAlignmentStart(opts) {
    const o = opts || {};
    return this._call('SessionApi.startPolarAlignment', { body: {
      exposure_time: o.exposureTime != null ? o.exposureTime : 3.0,
      step_size: o.stepSize != null ? o.stepSize : 5.0,
      binning: o.binning != null ? o.binning : 2,
      is_north: o.isNorth != null ? o.isNorth : true,
      manual_rotation: o.manualRotation != null ? o.manualRotation : false,
      rotate_east: o.rotateEast != null ? o.rotateEast : true,
      gain: o.gain,
      offset: o.offset,
      solve_timeout: o.solveTimeout,
      start_from_current: o.startFromCurrent,
    } });
  }

  async polarAlignmentStop() {
    return this._call('SessionApi.stopPolarAlignment', { body: {} });
  }

  async polarAlignmentStartAllSky(opts) {
    const o = opts || {};
    return this._call('SessionApi.startAllSkyPolarAlignment', { body: {
      exposure_time: o.exposureTime != null ? o.exposureTime : 3.0,
      solve_timeout: o.solveTimeout != null ? o.solveTimeout : 60.0,
      binning: o.binning != null ? o.binning : 2,
      is_north: o.isNorth != null ? o.isNorth : true,
      acceptance_threshold_arcsec: o.acceptanceThresholdArcsec != null
        ? o.acceptanceThresholdArcsec : 120.0,
      iteration_cadence_secs: o.iterationCadenceSecs != null
        ? o.iterationCadenceSecs : 30.0,
      gain: o.gain,
      offset: o.offset,
    } });
  }

  // =========================================================================
  // Flat Wizard
  // =========================================================================

  // Multi-filter ADU calibration. Returns an array of FlatResult JSON objects
  // — one per filter — each carrying the converged exposure for the chosen
  // ADU target. Streams progress via `imaging` / `sequencer` WebSocket events
  // while running (the backend's FlatWizardService emits them through the
  // shared event bus).
  async flatWizardCalibrateMulti(deviceId, filters, opts) {
    const o = opts || {};
    return this._call('FlatWizardApi.calibrateMultipleFilters', { body: {
      deviceId,
      filters,
      targetAdu: o.targetAdu != null ? o.targetAdu : 30000,
      tolerance: o.tolerance != null ? o.tolerance : 10.0,
      minExposure: o.minExposure != null ? o.minExposure : 0.001,
      maxExposure: o.maxExposure != null ? o.maxExposure : 30.0,
      maxIterations: o.maxIterations != null ? o.maxIterations : 10,
      binX: o.binX != null ? o.binX : 1,
      binY: o.binY != null ? o.binY : 1,
    // ADU calibration can run many iterations per filter; the default 8s
    // _requestTimeoutMs would abort before any real wheel can settle.
    }, timeoutMs: 300000 });
  }

  // Quick single-filter calibration — useful as the simplest panel-flat path.
  async flatWizardQuickCalibrate(deviceId, filter, opts) {
    const o = opts || {};
    return this._call('FlatWizardApi.quickCalibrate', { body: {
      deviceId,
      filter,
      targetAdu: o.targetAdu != null ? o.targetAdu : 30000,
      tolerancePercent: o.tolerancePercent != null ? o.tolerancePercent : 10.0,
      binX: o.binX != null ? o.binX : 1,
      binY: o.binY != null ? o.binY : 1,
    }, timeoutMs: 120000 });
  }

  // Turn a set of calibrations into a full flat-frame sequence the operator
  // can hand to the sequencer.
  async flatWizardGenerateSequence(calibrations, opts) {
    const o = opts || {};
    return this._call('FlatWizardApi.generateSequence', { body: {
      calibrations,
      framesPerFilter: o.framesPerFilter != null ? o.framesPerFilter : 20,
      sequenceName: o.sequenceName || 'Flat Frame Sequence',
      description: o.description,
      binX: o.binX != null ? o.binX : 1,
      binY: o.binY != null ? o.binY : 1,
      gain: o.gain,
      offset: o.offset,
      onlySuccessful: o.onlySuccessful != null ? o.onlySuccessful : true,
    } });
  }

  // =========================================================================
  // Mosaic Planner
  // =========================================================================

  // Compute the panel centers for a mosaic — useful for the preview step
  // before committing to a sequence.
  async mosaicGeneratePanels(config) {
    return this._call('MosaicApi.generatePanels', { body: { config } });
  }

  // Time estimate for the mosaic. Surfaced in the wizard preview step so
  // operators see "this will take 4h12m" before pressing Build.
  async mosaicEstimateTime(config, exposure, overheadPerPanelSecs) {
    const body = { config, exposure };
    if (overheadPerPanelSecs != null) {
      body.overheadPerPanelSecs = overheadPerPanelSecs;
    }
    return this._call('MosaicApi.estimateTime', { body: body });
  }

  async mosaicRecommendedExposure() {
    return this._call('MosaicApi.recommendExposure');
  }

  async mosaicValidate(config) {
    return this._call('MosaicApi.validateMosaic', { body: { config } });
  }

  // Generate the full mosaic sequence (panel slews + per-panel exposures).
  // The dashboard's mosaic wizard hands the result off to the sequencer load
  // endpoint so the operator can press Start immediately.
  async mosaicGenerateSequence(opts) {
    const o = opts || {};
    return this._call('MosaicApi.generateSequence', { body: {
      mosaicName: o.mosaicName || 'Mosaic',
      config: o.config,
      exposure: o.exposure,
      options: o.options || {},
    } });
  }

  // =========================================================================
  // Framing Assistant
  // =========================================================================

  // Slew without solve-and-correct — the cheap "go close to" path.
  async framingSlewToTarget(ra, dec) {
    return this._mountMove('FramingApi.slewToTarget', { ra, dec });
  }

  // Iterative plate-solve-and-correct centering. The server uses the
  // configured plate-solver settings to drive the mount onto the target.
  async framingCenterOnTarget(ra, dec, opts) {
    const o = opts || {};
    const started = await this._call('FramingApi.centerOnTarget', { body: {
      ra,
      dec,
      maxIterations: o.maxIterations != null ? o.maxIterations : 5,
      toleranceArcsec: o.toleranceArcsec != null ? o.toleranceArcsec : 30.0,
      exposureTime: o.exposureTime != null ? o.exposureTime : 3.0,
      binning: o.binning != null ? o.binning : 2,
      gain: o.gain != null ? o.gain : 100,
      syncMount: o.syncMount != null ? o.syncMount : false,
      // This page does not mirror the run to the host, so the host shows it.
      publish: true,
    } });
    // Centering can iterate up to maxIterations plate-solves; allow a long
    // window so a 5-iteration run with 3s exposures + a slow solver completes.
    return this.followJob(started, { timeoutMs: 600000, onProgress: o.onProgress });
  }

  // Rotate to a chosen sky PA — used by the framing wizard's rotation step
  // when a rotator is connected.
  async framingRotateTo(angle) {
    return this._call('FramingApi.rotateTo', { body: { angle } });
  }

  // Mount sync to the framing-chosen coordinates (i.e. "the scope is HERE
  // now"). Optional — the wizard offers it as a sanity step after centering.
  async framingSyncMount(ra, dec) {
    return this._call('FramingApi.syncMount', { body: { ra, dec } });
  }

  async framingSave(payload) {
    return this._call('FramingApi.saveFraming', { body: payload });
  }

  async planetariumSlewTo(ra, dec) {
    return this._mountMove('PlanetariumApi.slewTo', { ra, dec });
  }

  async planetariumGetMountPosition() {
    return this._call('PlanetariumApi.getMountPosition');
  }

  // =========================================================================
  // Planetarium / FOV
  // =========================================================================

  // Returns the effective FOV (width/height in degrees) for the active
  // profile + camera. The framing wizard renders the FOV box on a sky chart
  // and the mosaic wizard auto-fills panelWidth/panelHeight from this.
  async getFovConfig() {
    return this._call('PlanetariumApi.getFovConfig');
  }

  // =========================================================================
  // Targets (CRUD subset — used by the framing wizard to persist framing)
  // =========================================================================

  // Update an existing target (the framing wizard PUTs ra/dec/positionAngle
  // onto a previously-saved target row).
  async targetsUpdate(targetId, payload) {
    return this._call('TargetApi.updateTarget', { params: { id: targetId }, body: payload });
  }

  // Create a new target row. Used as the fallback path when the framing
  // wizard saves an ad-hoc framing for coordinates the operator typed in
  // without first selecting a target from the catalog.
  async targetsCreate(payload) {
    return this._call('TargetApi.createTarget', { body: payload });
  }


  /**
   * Start a pairing session. The server prints a pairing code to its console;
   * the operator then types it into the dashboard's pairing modal.
   * @returns {Promise<{expiresAt:string, expiresInSeconds:number}>}
   */
  async pairingStart() {
    return this._call('PairingApi.start', { body: {} });
  }

  /**
   * Complete pairing by submitting the code shown on the desktop
   * console. On success the server returns a bearer token and scope.
   * The server expects field name `code` (not `pairingCode`).
   * @param {string} code Pairing code
   * @param {string} deviceName Human-readable browser identity
   * @param {string} deviceId Stable identifier for this browser profile
   */
  async pairWithCode(code, deviceName, deviceId) {
    return this._call('PairingApi.verify', {
      body: SkotiqClient.pairingVerifyBody(code, deviceName, deviceId),
    });
  }

  /**
   * Request a single-use 60-second WebSocket auth ticket. Used so the bearer
   * token never has to appear as a query parameter on the /events upgrade
   * (which would leak it into HTTP/proxy logs). Requires an authenticated
   * session — the server's auth middleware verifies the bearer first.
   * @returns {Promise<{ticket:string, expiresInSeconds:number}>}
   */
  async issueWebSocketTicket() {
    return this._call('AuthApi.wsTicketIssue', { body: {} });
  }

  // =========================================================================
  // WebSocket Events
  // =========================================================================

  /**
   * Connect to the event WebSocket.
   * Events are dispatched to listeners registered via on().
   *
   * Why a ticket: a bearer in the URL leaks into HTTP/proxy access logs, so
   * the upgrade carries a single-use 60-second ticket. A failed mint is
   * retried with the socket's own reconnect backoff.
   */
  async connectWebSocket() {
    if (this._ws && (this._ws.readyState === WebSocket.OPEN || this._ws.readyState === WebSocket.CONNECTING)) {
      return;
    }

    let ticket = '';
    if (this._authToken || this._useSessionCookie) {
      try {
        const result = await this.issueWebSocketTicket();
        ticket = String(result.ticket);
      } catch (e) {
        this._scheduleReconnect();
        throw e;
      }
    }

    const wsUrl = this._baseUrl.replace(/^http/, 'ws') +
      skotiqRoute('WebSocketApi.events', null, {
        ticket: ticket || null,
        deviceId: this._deviceId || null,
        version: this._policy.release,
      }).path;
    this._ws = new WebSocket(wsUrl);

    this._ws.onopen = () => {
      this._wsConnected = true;
      this._wsReconnectDelay = 1000;
      this._lastWsMessageAt = Date.now();
      this._startWebSocketHeartbeatMonitor();
      this._emit('ws:connected', {});
    };

    this._ws.onclose = () => {
      this._wsConnected = false;
      this._stopWebSocketHeartbeatMonitor();
      this._emit('ws:disconnected', {});
      this._scheduleReconnect();
    };

    this._ws.onerror = (err) => {
      this._wsConnected = false;
      this._emit('ws:error', { error: err });
    };

    this._ws.onmessage = (msg) => {
      try {
        const data = JSON.parse(msg.data);
        this._lastWsMessageAt = Date.now();
        // Heartbeat ping/pong frames are real proof that the socket is alive.
        // Surface that activity before the early returns below so consumers
        // do not mistake a healthy, quiet connection for a dead event stream.
        this._emit('ws:activity', { type: data.type || 'event' });

        if (data.type === 'ping') {
          this._ws.send(JSON.stringify({
            type: 'pong',
            timestamp: new Date().toISOString(),
          }));
          return;
        }

        if (data.type === 'pong') {
          return;
        }

        this._emit('event', data);

        // Also emit by category if present
        if (data.category) {
          this._emit('event:' + data.category, data);
        }
      } catch (e) {
        // Non-JSON message, emit as raw
        this._emit('event:raw', { raw: msg.data });
      }
    };
  }

  disconnectWebSocket() {
    if (this._wsReconnectTimer) {
      clearTimeout(this._wsReconnectTimer);
      this._wsReconnectTimer = null;
    }
    this._stopWebSocketHeartbeatMonitor();
    if (this._ws) {
      this._ws.close();
      this._ws = null;
    }
    this._wsConnected = false;
  }

  _scheduleReconnect() {
    if (this._wsReconnectTimer) return;
    this._wsReconnectTimer = setTimeout(() => {
      this._wsReconnectTimer = null;
      // Why fire-and-forget: connectWebSocket is async because it requests an
      // auth ticket first. Failures here are surfaced via ws:error events.
      this.connectWebSocket().catch((err) => {
        this._emit('ws:error', { error: err });
      });
    }, this._wsReconnectDelay);
    // Exponential backoff
    this._wsReconnectDelay = Math.min(this._wsReconnectDelay * 1.5, this._maxReconnectDelay);
  }

  /** Send a ping to keep the WebSocket alive */
  sendPing() {
    if (this._ws && this._ws.readyState === WebSocket.OPEN) {
      this._ws.send(JSON.stringify({
        type: 'ping',
        timestamp: new Date().toISOString(),
      }));
    }
  }

  _startWebSocketHeartbeatMonitor() {
    this._stopWebSocketHeartbeatMonitor();
    this._wsHeartbeatTimer = setInterval(() => {
      if (!this._ws || this._ws.readyState !== WebSocket.OPEN) return;
      if (Date.now() - this._lastWsMessageAt <= this._wsHeartbeatTimeoutMs) {
        return;
      }

      this._emit('ws:error', { error: new Error('WebSocket heartbeat timed out') });
      this._ws.close();
    }, 15000);
  }

  _stopWebSocketHeartbeatMonitor() {
    if (this._wsHeartbeatTimer) {
      clearInterval(this._wsHeartbeatTimer);
      this._wsHeartbeatTimer = null;
    }
  }

  // =========================================================================
  // Event Emitter
  // =========================================================================

  /**
   * Listen for events.
   * @param {string} eventName - e.g. 'event', 'event:camera', 'ws:connected'
   * @param {Function} callback
   */
  on(eventName, callback) {
    if (!this._eventListeners.has(eventName)) {
      this._eventListeners.set(eventName, []);
    }
    this._eventListeners.get(eventName).push(callback);
  }

  off(eventName, callback) {
    const listeners = this._eventListeners.get(eventName);
    if (listeners) {
      const idx = listeners.indexOf(callback);
      if (idx >= 0) listeners.splice(idx, 1);
    }
  }

  /**
   * Remove all registered event listeners.
   * Call this before re-registering listeners on reconnect to prevent duplicates.
   */
  removeAllListeners() {
    this._eventListeners.clear();
  }

  _emit(eventName, data) {
    const listeners = this._eventListeners.get(eventName);
    if (listeners) {
      for (const cb of listeners) {
        try { cb(data); } catch (e) { console.error('Event listener error:', e); }
      }
    }
  }

  // =========================================================================
  // Connection test
  // =========================================================================

  /**
   * Test connectivity by hitting /api/info (public, no auth required).
   * Returns the info response or throws on failure.
   */
  async testConnection() {
    const info = await this._call('SystemApi.info', { timeoutMs: this._connectionTimeoutMs });
    return info;
  }

  setConnectionState(isConnected) {
    this._connected = Boolean(isConnected);
  }
}

// Singleton instance
const api = new SkotiqApi();
