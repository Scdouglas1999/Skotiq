'use strict';

/*
 * The browser client of the Skotiq host, loaded by the dashboard, run-watch
 * and /pair (served as js/client.js under each page's prefix, after
 * js/routes.js).
 *
 * Pages name routes by their declaration ('SequencerApi.status', from
 * SKOTIQ_ROUTES) and never write a path. The client carries the credential
 * (a bearer, or the HttpOnly session cookie with the CSRF token bound to it),
 * holds requests inside the host's rate-limit window, and turns every failed
 * exchange into a typed SkotiqApiError. What differs between the pages is
 * passed in as policy ([SkotiqClient] constructor).
 */

/**
 * Typed failure of an exchange with the host. Callers switch on `kind`
 * instead of pattern-matching message text:
 *
 *   'unreachable'   the fetch never completed: the server is gone, not slow.
 *   'timeout'       the request was aborted at the client's time limit.
 *   'rate_limited'  429. `retryAfterSecs` is the host's own window.
 *   'scope_denied'  403 that NAMES the capability it refused on
 *                   (`requiredResource` + `requiredLevel`, from
 *                   `HeadlessAuthPolicy.scopeDenialBody`). The credential was
 *                   ACCEPTED and is not permitted here, a different event
 *                   from one the host would not accept at all. `detail`
 *                   carries the host's `resource`/`requiredLevel`/`tokenLevel`.
 *   'version_mismatch'
 *                   426: the page is from another Skotiq release.
 *   'http_error'    any other non-2xx, including a 401 and any 403 that named
 *                   no capability (an unknown bearer answers that way).
 *   'bad_json'      2xx whose body would not parse.
 *   'unusable_answer'
 *                   2xx that parsed and carries no answer a page can read: an
 *                   empty body, or a body that is not a JSON object. Every
 *                   route answers with an object and every caller reads named
 *                   fields off it, so the exchange FAILED and no panel may
 *                   render a positive state off the back of it.
 */
class SkotiqApiError extends Error {
  constructor(kind, message, detail) {
    super(message);
    this.name = 'SkotiqApiError';
    this.kind = kind;
    this.detail = detail || {};
    if (this.detail.retryAfterSecs != null) {
      this.retryAfterSecs = this.detail.retryAfterSecs;
    }
    if (this.detail.status != null) this.status = this.detail.status;
  }
}

/// The method and path of route [name] ('<Area>.<name>' in SKOTIQ_ROUTES),
/// each `<param>` filled from [params] as one percent-encoded segment, and
/// [query] appended. A query value of null or undefined is left out.
function skotiqRoute(name, params, query) {
  const entry = SKOTIQ_ROUTES[name];
  if (!entry) throw new Error('No route is named ' + name);
  const path = entry[1].replace(/<([^>|]+)(?:\|[^>]*)?>/g, (_, key) => {
    const value = params ? params[key] : undefined;
    if (value == null) {
      throw new Error('Route ' + name + ' needs a value for <' + key + '>');
    }
    return encodeURIComponent(String(value));
  });
  return { method: entry[0], path: path + skotiqQuery(query) };
}

/// `?k=v&...` for the entries of [query] that hold a value, or ''.
function skotiqQuery(query) {
  if (!query) return '';
  const parts = [];
  for (const key of Object.keys(query)) {
    const value = query[key];
    if (value == null) continue;
    parts.push(encodeURIComponent(key) + '=' + encodeURIComponent(String(value)));
  }
  return parts.length ? '?' + parts.join('&') : '';
}

/// A guide distance (an RMS, a peak) of [px] guide-camera pixels, as both
/// pages show it: arcseconds (`0.42″`) when the guider reports its pixel
/// scale [arcsecPerPixel], pixels (`0.31 px`) otherwise. Both guiders report
/// guide errors in pixels; this is the desktop's rule (`guideDistanceText`).
function skotiqGuideDistanceText(px, arcsecPerPixel) {
  const scale = typeof arcsecPerPixel === 'number' && isFinite(arcsecPerPixel) &&
    arcsecPerPixel > 0 ? arcsecPerPixel : null;
  return scale == null
    ? px.toFixed(2) + ' px'
    : (px * scale).toFixed(2) + '″';
}

class SkotiqClient {
  /**
   * [policy] is what a page does differently:
   *   release          its Skotiq release, sent as X-Skotiq-Version; null
   *                    sends none (the host then accepts the page by its
   *                    Origin).
   *   requestIdPrefix  prefix of the X-Request-ID it sends; null sends none.
   *   credentials      the fetch `credentials` mode.
   *   timeoutMs        default time limit of a request; null for none.
   *   jsonContentType  'always', or 'withBody' to label only a request that
   *                    carries one.
   *   emptyWriteBody   send `{}` on a POST or PUT that has no body.
   *   rateLimitSubject what the host is limiting, in the refusal message
   *                    ('session', 'device').
   *   credential       a function answering `{bearer, csrf}` for a page that
   *                    keeps its own credential; otherwise the client holds it
   *                    ([useBearer], [beginCookieSession]).
   */
  constructor(policy) {
    const p = policy || {};
    this._policy = {
      release: p.release == null ? null : p.release,
      requestIdPrefix: p.requestIdPrefix || null,
      credentials: p.credentials || 'include',
      jsonContentType: p.jsonContentType || 'always',
      emptyWriteBody: Boolean(p.emptyWriteBody),
      rateLimitSubject: p.rateLimitSubject || 'session',
      credential: p.credential || null,
    };
    this._baseUrl = '';
    this._authToken = '';
    this._deviceId = '';
    // The CSRF token bound to the HttpOnly session cookie, in memory only. The
    // cookie is unreadable from JS; echoing this token on a write is what
    // proves the request came from the page rather than from a site that
    // tricked the browser into sending the cookie.
    this._csrfToken = '';
    // On the cookie path the browser attaches the session cookie and no
    // bearer is sent.
    this._useSessionCookie = false;
    this._requestTimeoutMs = p.timeoutMs != null ? p.timeoutMs : null;
    this._requestCounter = 0;
    // Epoch ms before which no request is sent, from the host's own
    // `retryAfterSecs`. A request inside the window is refused here rather
    // than hammering the limiter.
    this._rateLimitedUntil = 0;
    // Epoch ms of the last completed exchange, whatever the status code: a
    // response, even a 500, proves the host is there.
    this._lastContactAt = 0;
  }

  get baseUrl() { return this._baseUrl; }
  get hasSessionCookie() { return this._useSessionCookie; }

  /** Epoch ms of the last completed HTTP exchange, or 0 if there has been none. */
  get lastContactAt() { return this._lastContactAt; }

  /** Whole seconds left on the host's rate-limit window; 0 when clear. */
  get rateLimitRemainingSecs() {
    const ms = this._rateLimitedUntil - Date.now();
    return ms > 0 ? Math.ceil(ms / 1000) : 0;
  }

  /// The credential a request carries: a bearer, or on the cookie path the
  /// CSRF token (the browser carries the cookie itself).
  _credential() {
    if (this._policy.credential) return this._policy.credential() || {};
    return this._useSessionCookie
      ? { bearer: '', csrf: this._csrfToken }
      : { bearer: this._authToken, csrf: '' };
  }

  /// [o].anonymous sends no credential; [o].bearer sends that bearer in
  /// place of the page's own.
  _headers(method, hasBody, o = {}) {
    const h = {};
    if (this._policy.jsonContentType === 'always' || hasBody) {
      h['Content-Type'] = 'application/json';
    }
    if (this._policy.release != null) h['X-Skotiq-Version'] = this._policy.release;
    if (this._policy.requestIdPrefix) h['X-Request-ID'] = this._nextRequestId();
    const credential = o.bearer != null
      ? { bearer: o.bearer }
      : (o.anonymous ? {} : this._credential());
    if (credential.bearer) {
      h['Authorization'] = 'Bearer ' + credential.bearer;
    } else if (credential.csrf && method !== 'GET' && method !== 'HEAD') {
      // A read needs no CSRF token: a cross-site GET cannot change anything.
      h['X-Skotiq-CSRF'] = credential.csrf;
    }
    if (this._deviceId) h['X-Skotiq-Device-Id'] = this._deviceId;
    return h;
  }

  _nextRequestId() {
    this._requestCounter = (this._requestCounter + 1) % 1048575;
    return this._policy.requestIdPrefix + '-' + Date.now().toString(36) + '-' +
      this._requestCounter.toString(36);
  }

  _rateLimitRefusal(retryAfterSecs, method, path) {
    return new SkotiqApiError(
      'rate_limited',
      'Server is rate-limiting this ' + this._policy.rateLimitSubject,
      { retryAfterSecs, method, path },
    );
  }

  /**
   * Fetch [method] [path] with the page's headers and credential.
   *
   * [o]: `body` (sent as JSON), `timeoutMs`, `cache`, `ungated` (sent even
   * inside the rate-limit window), `anonymous` and `bearer` (see [_headers])
   * and `plain`. A plain exchange is a bare
   * fetch: no rate-limit window, no typed transport failure, no contact
   * record. The pairing wall and the frame downloads use it, because what
   * they show for a refusal or a lost link is their own.
   */
  async _fetch(method, path, o) {
    if (!o.plain && !o.ungated) {
      const waiting = this.rateLimitRemainingSecs;
      if (waiting > 0) throw this._rateLimitRefusal(waiting, method, path);
    }
    const write = method === 'POST' || method === 'PUT';
    const body = o.body != null
      ? JSON.stringify(o.body)
      : (this._policy.emptyWriteBody && write ? '{}' : undefined);
    const init = {
      method,
      headers: this._headers(method, body !== undefined, o),
      credentials: this._policy.credentials,
    };
    if (body !== undefined) init.body = body;
    if (o.cache) init.cache = o.cache;
    const limitMs = o.timeoutMs || this._requestTimeoutMs;
    const controller = limitMs ? new AbortController() : null;
    const timer = controller ? setTimeout(() => controller.abort(), limitMs) : null;
    if (controller) init.signal = controller.signal;
    if (o.plain) {
      try {
        return await fetch(this._baseUrl + path, init);
      } finally {
        if (timer) clearTimeout(timer);
      }
    }
    let res;
    try {
      res = await fetch(this._baseUrl + path, init);
    } catch (e) {
      if (e && e.name === 'AbortError') {
        throw new SkotiqApiError('timeout', method + ' ' + path + ' timed out',
          { method, path });
      }
      throw new SkotiqApiError(
        'unreachable',
        method + ' ' + path + ' could not reach the server',
        { method, path, cause: e },
      );
    } finally {
      if (timer) clearTimeout(timer);
    }
    this._lastContactAt = Date.now();
    return res;
  }

  /**
   * Call route [name] and answer the Response. A 429 is thrown as
   * `rate_limited` and opens the host's window; any other answer closes it
   * and is the caller's to read.
   *
   * [o]: `params`, `query`, `body`, `timeoutMs`, `cache`, `plain`
   * (see [_fetch]; a plain exchange also leaves a 429 to the caller).
   */
  async send(name, o) {
    const opts = o || {};
    const route = skotiqRoute(name, opts.params, opts.query);
    const res = await this._fetch(route.method, route.path, opts);
    if (opts.plain) return res;
    if (res.status === 429) {
      const secs = SkotiqClient.retryAfterSecs(
        await SkotiqClient.readJsonCopy(res), res.headers.get('retry-after'));
      this._rateLimitedUntil = Date.now() + secs * 1000;
      throw this._rateLimitRefusal(secs, route.method, route.path);
    }
    this._rateLimitedUntil = 0;
    return res;
  }

  /**
   * Call route [name] and answer its JSON object. Every failure is thrown
   * typed (see [SkotiqApiError]); a 2xx with an empty body or a body that is
   * not an object is `unusable_answer`, never an empty success.
   */
  async request(name, o) {
    const opts = o || {};
    const route = skotiqRoute(name, opts.params, opts.query);
    return this.requestPath(route.method, route.path, opts.body, opts.timeoutMs);
  }

  /// [request] for a route already resolved to [method] and [path].
  async requestPath(method, path, body, timeoutMs) {
    const resp = await this._fetch(method, path, { body, timeoutMs });
    const text = await resp.text();
    if (resp.status === 429) {
      const secs = SkotiqClient.retryAfterSecs(
        SkotiqClient.parseJson(text), resp.headers.get('retry-after'));
      this._rateLimitedUntil = Date.now() + secs * 1000;
      // The body is not carried into the message: a rate-limit refusal is a
      // cadence problem, and its JSON in the operator's log teaches nothing.
      throw this._rateLimitRefusal(secs, method, path);
    }
    this._rateLimitedUntil = 0;
    if (!resp.ok) throw SkotiqClient.refusal(resp.status, text, method, path);
    if (!text) {
      throw new SkotiqApiError(
        'unusable_answer',
        method + ' ' + path + ' answered ' + resp.status + ' with an empty body',
        { status: resp.status, method, path },
      );
    }
    let payload;
    try {
      payload = JSON.parse(text);
    } catch (_) {
      throw new SkotiqApiError('bad_json', method + ' ' + path + ' returned invalid JSON',
        { method, path });
    }
    if (!payload || typeof payload !== 'object' || Array.isArray(payload)) {
      throw new SkotiqApiError(
        'unusable_answer',
        method + ' ' + path + ' answered ' + resp.status + ' and ' +
          SkotiqClient.describeWireValue(payload),
        { status: resp.status, method, path },
      );
    }
    return payload;
  }

  /// The typed error for a non-2xx answer whose body was [text].
  static refusal(status, text, method, path) {
    const body = SkotiqClient.parseJson(text);
    const version = SkotiqClient.versionRefusal(status, body, method, path);
    if (version) return version;
    const scope = SkotiqClient.scopeRefusal(status, body);
    if (scope) {
      return new SkotiqApiError(
        'scope_denied',
        method + ' ' + path + ' is not permitted for this credential',
        Object.assign({ status, method, path }, scope),
      );
    }
    return new SkotiqApiError(
      'http_error',
      method + ' ' + path + ' failed (' + status + '): ' + text,
      { status, method, path, body: text },
    );
  }

  /// [text] parsed as JSON, or null when it does not parse.
  static parseJson(text) {
    if (!text) return null;
    try { return JSON.parse(text); } catch (_) { return null; }
  }

  /// The JSON body of [res] read from a copy, so the caller can still read
  /// it; null when there is none.
  static async readJsonCopy(res) {
    try { return await res.clone().json(); } catch (_) { return null; }
  }

  /**
   * The retry window of a 429: the body's `retryAfterSecs` first, then the
   * `retry-after` header, then one second. Capped so a hostile or buggy value
   * cannot park a page for hours.
   */
  static retryAfterSecs(body, retryAfterHeader) {
    let secs = null;
    const raw = body && body.retryAfterSecs;
    if (typeof raw === 'number' && isFinite(raw) && raw > 0) secs = raw;
    if (secs == null) {
      const header = Number(retryAfterHeader);
      if (isFinite(header) && header > 0) secs = header;
    }
    return secs == null ? 1 : Math.min(Math.ceil(secs), 300);
  }

  /**
   * The capability a 403 refused on, or null when the answer named none.
   *
   * 401 says the credential was not accepted; 403 says it WAS accepted and is
   * not permitted here. The status alone does not separate them, because the
   * host also answers an unknown bearer with 403 ("Invalid authentication
   * token"), so what is keyed on is the body NAMING the requirement:
   * `requiredResource` + `requiredLevel`, which only the scope refusal sends.
   */
  static scopeRefusal(status, body) {
    if (status !== 403 || !body || typeof body !== 'object') return null;
    const resource = body.requiredResource;
    const requiredLevel = body.requiredLevel;
    if (typeof resource !== 'string' || !resource) return null;
    if (typeof requiredLevel !== 'string' || !requiredLevel) return null;
    return {
      resource,
      requiredLevel,
      tokenLevel: typeof body.tokenLevel === 'string' ? body.tokenLevel : null,
    };
  }

  /// The host's refusal of a page from another Skotiq release, or null.
  static versionRefusal(status, body, method, path) {
    if (status !== 426 || !body || body.code !== WIRE_ERROR_CODES.versionMismatch) {
      return null;
    }
    const host = String(body.hostVersion);
    const page = typeof body.clientVersion === 'string' ? body.clientVersion : '';
    return new SkotiqApiError(
      'version_mismatch',
      'This page is from Skotiq ' + page + ' and the host now runs Skotiq ' +
        host + '. Reload the page to use the host’s own dashboard.',
      { status, method, path, hostVersion: host, pageVersion: page },
    );
  }

  /// What a 2xx body that is not a JSON object was, in words. The value
  /// itself is never interpolated: a hostile body must not reach the
  /// operator's screen through an error string.
  static describeWireValue(v) {
    if (v === null) return 'the body is null';
    if (Array.isArray(v)) return 'the body is a list';
    if (v === '') return 'the body is an empty string';
    if (typeof v === 'string') return 'the body is a string';
    if (typeof v === 'boolean') return 'the body is the boolean ' + v;
    if (typeof v === 'number') return 'the body is a number';
    return 'the body is a ' + typeof v;
  }

  // =========================================================================
  // Credentials
  // =========================================================================

  /// Send [token] as the bearer from now on (the client's own credential).
  useBearer(token) {
    this._authToken = token || '';
  }

  /**
   * Exchange the bearer for the HttpOnly session cookie and its CSRF token.
   * The host needs the raw bearer to mint a cookie; afterwards no bearer is
   * sent, and the in-memory one is dropped so a page script cannot leak it.
   */
  async beginCookieSession() {
    if (!this._authToken) {
      throw new Error('No bearer token to upgrade — pair first.');
    }
    const result = await this.request('AuthApi.cookieIssue', { body: {} });
    const csrf = result && result.csrfToken ? String(result.csrfToken) : '';
    if (!csrf) {
      throw new Error('Server did not return a CSRF token.');
    }
    this._csrfToken = csrf;
    this._useSessionCookie = true;
    this._authToken = '';
    return { csrfToken: csrf, expiresInSeconds: result.expiresInSeconds };
  }

  /**
   * Adopt the session cookie this browser already carries, or answer null
   * when it carries none. The cookie is HttpOnly, so only the host can say:
   * `GET /api/auth/csrf` answers the bound CSRF token, or 401.
   */
  async tryResumeCookieSession() {
    try {
      const result = await this.request('AuthApi.csrfFetch');
      const csrf = result && result.csrfToken ? String(result.csrfToken) : '';
      if (!csrf) {
        return null;
      }
      this._csrfToken = csrf;
      this._useSessionCookie = true;
      this._authToken = '';
      return { csrfToken: csrf, expiresInSeconds: result.expiresInSeconds };
    } catch (e) {
      return null;
    }
  }

  /**
   * Revoke the session cookie (logout). Best effort: the CSRF token is
   * forgotten whether or not the host answered.
   */
  async endCookieSession() {
    if (!this._useSessionCookie) {
      return;
    }
    try {
      await this.request('AuthApi.logout', { body: {} });
    } catch (_) {
      // The page stops sending the token either way.
    }
    this._csrfToken = '';
    this._useSessionCookie = false;
  }

  // =========================================================================
  // Pairing
  // =========================================================================

  /// The body `POST /api/pairing/verify` takes. The field is `code`, and
  /// the page is paired as a browser.
  static pairingVerifyBody(code, deviceName, deviceId) {
    return { code, deviceName, deviceId, deviceType: 'browser' };
  }

  // =========================================================================
  // Event streams
  // =========================================================================

  /**
   * The URL of the server-sent event stream [name]. EventSource cannot set
   * headers, so a bearer goes as `?access_token=` (the host accepts it there
   * only on the stream routes); on the cookie path the browser carries the
   * cookie.
   */
  eventStreamUrl(name, query) {
    const bearer = this._credential().bearer;
    const withToken = Object.assign({}, query || {});
    if (bearer) withToken.access_token = bearer;
    return this._baseUrl + skotiqRoute(name, null, withToken).path;
  }
}
