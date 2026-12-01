"""A fake Skotiq host that serves the real route table, for the tool tests.

It answers every route declared in
packages/skotiq_remote_protocol/lib/src/wire/routes/ and 404s anything else,
and holds requests to the host's release rule: every `/api/` request but
`/api/info` names a release in `x-skotiq-version`, and outside the routes open
to other releases it must be the host's.
"""
import contextlib
import json
import re
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
PROTOCOL = ROOT / 'packages' / 'skotiq_remote_protocol' / 'lib' / 'src'
ROUTES = PROTOCOL / 'wire' / 'routes'

RELEASE = '9.1.0'
CONNECTED = {'devices': [
    {'id': 'native:zwo:0', 'deviceType': 'camera'},
    {'id': 'native:zwo_efw:0', 'deviceType': 'filterWheel'},
    {'id': 'native:zwo_eaf:0', 'deviceType': 'focuser'},
]}


def declared_routes():
    """(METHOD, OpenAPI path) for every ApiRoute in the Dart route table."""
    routes = set()
    for source in ROUTES.glob('*.dart'):
        for method, path in re.findall(
                r"ApiRoute\.(get|post|put|delete|patch)\(\s*'([^']+)'", source.read_text()):
            routes.add((method.upper(), re.sub(r'<([^>|]+)(?:\|[^>]+)?>', r'{\1}', path)))
    return routes


def dart_const(source, name):
    """The string a `static const <name> = '...'` declares in [source]."""
    match = re.search(r"static const %s = '([^']*)'" % re.escape(name),
                      (PROTOCOL / source).read_text())
    if not match:
        raise AssertionError('%s declares no const %s' % (source, name))
    return match.group(1)


INFO_PATH = '/api/info'
RELEASE_HEADER = dart_const('link_version.dart', 'header')
OPEN_PATHS = {INFO_PATH, '/api/system/version'}
OPEN_PREFIX = dart_const('wire/routes/update_api.dart', 'pathPrefix')


class FakeHost(ThreadingHTTPServer):
    def __init__(self, routes, missing=(), release=RELEASE):
        super().__init__(('127.0.0.1', 0), Handler)
        self.routes = [
            (method, re.compile('^' + re.sub(r'\{[^}]+\}', '[^/]+', path) + '$'))
            for method, path in routes]
        self.listed = routes
        self.missing = set(missing)
        self.release = release
        self.requests = []
        self.not_found = []
        self.refused = []

    @property
    def base(self):
        return 'http://127.0.0.1:%d' % self.server_address[1]

    @staticmethod
    def spec(routes):
        paths = {}
        for method, path in routes:
            paths.setdefault(path, {})[method.lower()] = {}
        return {'paths': paths}

    def refusal(self, path, named):
        """The release_required / version_mismatch code, or None."""
        if not path.startswith('/api/') or path == INFO_PATH:
            return None
        if named is None:
            return 'release_required'
        if named != self.release and not (
                path in OPEN_PATHS or path.startswith(OPEN_PREFIX)):
            return 'version_mismatch'
        return None


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def answer(self):
        host = self.server
        path = self.path.split('?')[0]
        host.requests.append((self.command, self.path))
        length = int(self.headers.get('Content-Length') or 0)
        if length:
            self.rfile.read(length)
        known = any(m == self.command and r.match(path) for m, r in host.routes)
        refused = host.refusal(path, self.headers.get(RELEASE_HEADER))
        if refused:
            status, body = 426, {'code': refused, 'hostVersion': host.release}
            host.refused.append((self.command, path, refused))
        elif path == INFO_PATH:
            status, body = 200, {'version': host.release}
        elif not known or (self.command, path) in host.missing:
            status, body = 404, {'error': 'not_found'}
            host.not_found.append((self.command, path))
        elif path == '/api/openapi.json':
            status, body = 200, FakeHost.spec(host.listed)
        elif path == '/api/devices/connected':
            status, body = 200, CONNECTED
        else:
            status, body = 200, {'status': 'ok'}
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    do_GET = do_POST = do_PUT = do_DELETE = do_PATCH = answer


@contextlib.contextmanager
def fake_host(routes=None, missing=(), release=RELEASE):
    host = FakeHost(declared_routes() if routes is None else routes, missing, release)
    thread = threading.Thread(target=host.serve_forever, daemon=True)
    thread.start()
    try:
        yield host
    finally:
        host.shutdown()
        host.server_close()
