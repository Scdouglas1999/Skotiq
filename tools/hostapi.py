"""The request rules of a Skotiq host's REST API, for the Python tools.

A host answers `GET /api/info` to anyone; that document names the host's
release. Every other `/api/` request names the sender's release in the
`x-skotiq-version` header (`LinkVersion.header` in
packages/skotiq_remote_protocol/lib/src/link_version.dart) and presents its
token as the bearer. tools/live_rig/test_hostapi.py pins these words to the
Dart sources.

`headers()` is the rule alone, for a tool with its own transport (curl inside a
container); `Host` sends requests with urllib.
"""
import json
import time
import urllib.error
import urllib.parse
import urllib.request

RELEASE_HEADER = 'x-skotiq-version'
INFO_PATH = '/api/info'


def names_release(path):
    """Whether a request to [path] must name its release."""
    return urllib.parse.urlsplit(path).path != INFO_PATH


def headers(path, release, token=None):
    """The headers of a request to [path] on a host of [release]."""
    out = {'Content-Type': 'application/json'}
    if names_release(path):
        out[RELEASE_HEADER] = release
    if token:
        out['Authorization'] = 'Bearer ' + token
    return out


def release_of(info):
    """The release an `/api/info` document names."""
    return info['version']


class Reply:
    """What a host answered. [status] is None when no answer came; [error]
    then says why."""

    def __init__(self, status, raw='', error=None, elapsed_ms=0):
        self.status = status
        self.raw = raw
        self.error = error
        self.elapsed_ms = elapsed_ms
        try:
            self.json = json.loads(raw) if raw else None
            self.is_json = bool(raw)
        except ValueError:
            self.json = None
            self.is_json = False

    @property
    def body(self):
        """The JSON body, else the text, else None."""
        if self.is_json:
            return self.json
        return self.raw or None


class Host:
    """A host at [base] (`http://127.0.0.1:8080`).

    The release is read from `/api/info` once, or before every request with
    [reread_release] (a tool that updates the host changes it).
    """

    def __init__(self, base, token=None, timeout=30, reread_release=False):
        self.base = base.rstrip('/')
        self.token = token
        self.timeout = timeout
        self.reread_release = reread_release
        self._release = None

    def release(self):
        if self._release is None or self.reread_release:
            with urllib.request.urlopen(self.base + INFO_PATH, timeout=10) as resp:
                release = release_of(json.load(resp))
            if self.reread_release:
                return release
            self._release = release
        return self._release

    def send(self, method, path, body=None, timeout=None):
        """Sends one request. A transport failure, including one reading the
        release, is a Reply with no status."""
        started = time.time()

        def elapsed():
            return int((time.time() - started) * 1000)

        try:
            release = self.release() if names_release(path) else None
            req = urllib.request.Request(
                self.base + path,
                data=None if body is None else json.dumps(body).encode(),
                method=method,
                headers=headers(path, release, self.token))
            with urllib.request.urlopen(req, timeout=timeout or self.timeout) as resp:
                return Reply(resp.status, resp.read().decode('utf-8', 'replace'),
                             elapsed_ms=elapsed())
        except urllib.error.HTTPError as exc:
            with exc:
                return Reply(exc.code, exc.read().decode('utf-8', 'replace'),
                             elapsed_ms=elapsed())
        except Exception as exc:  # noqa: BLE001 - every transport failure is a Reply
            return Reply(None, error=str(exc), elapsed_ms=elapsed())

    def call(self, method, path, body=None, timeout=None, ok=(200,)):
        """Sends one request and returns its body; raises unless the status
        is in [ok]."""
        reply = self.send(method, path, body, timeout)
        if reply.status not in ok:
            detail = reply.error if reply.status is None else reply.raw[:400]
            raise RuntimeError(f'{method} {path} -> {reply.status}: {detail}')
        return reply.body
