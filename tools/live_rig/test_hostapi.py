"""The host-API clients (tools/hostapi.py, tools/hostapi.sh) and the tools that
use them, against the protocol sources and a fake host (fake_host.py)."""
import re
import subprocess
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
TOOLS = HERE.parent
ROOT = TOOLS.parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(TOOLS))
import hostapi  # noqa: E402
import fake_host  # noqa: E402
from fake_host import declared_routes  # noqa: E402

HOSTAPI_SH = TOOLS / 'hostapi.sh'
PYTHON_CLIENTS = [
    TOOLS / 'live_rig' / 'drive_api.py',
    TOOLS / 'harness' / 'sim_night_soak' / 'soak.py',
    TOOLS / 'harness' / 'eon_sim' / 'run.py',
    TOOLS / 'ota_rehearsal' / 'rehearse_linux.py',
    ROOT / 'scripts' / 'verify_linux_package.py',
]
SHELL_CLIENTS = sorted((TOOLS / 'harness' / 'd1_sim_night').glob('*.sh'))
INSTALL_SH = ROOT / 'packaging' / 'appliance' / 'systemd' / 'install.sh'


def info_route_path():
    source = (fake_host.ROUTES / 'system_api.dart').read_text()
    return re.search(r"\binfo\(\s*ApiRoute\.get\(\s*'([^']+)'", source).group(1)


def shell_var(name):
    match = re.search(r'^%s=(\S+)$' % name, HOSTAPI_SH.read_text(), re.M)
    return match.group(1) if match else None


def segments(path):
    """Path segments; a placeholder ({x}, <x>, $X, an f-string field) is None."""
    return [None if re.search(r'[{<$]', part) else part
            for part in path.split('?')[0].strip('/').split('/')]


def is_declared(path, routes):
    wanted = segments(path)
    for _, declared in routes:
        have = segments(declared)
        if len(have) == len(wanted) and all(
                a is None or b is None or a == b for a, b in zip(wanted, have)):
            return True
    return False


def python_paths(source):
    return re.findall(r"""f?["'](/api/[^"'\s]*)["']""", source)


def shell_paths(source):
    return re.findall(r'\$B(/api/[^"\'\s]*)', source)


class ProtocolWordsTest(unittest.TestCase):
    def test_the_python_client_uses_the_protocol_words(self):
        self.assertEqual(hostapi.RELEASE_HEADER, fake_host.RELEASE_HEADER)
        self.assertEqual(hostapi.INFO_PATH, info_route_path())

    def test_the_shell_client_uses_the_protocol_words(self):
        self.assertEqual(shell_var('HOSTAPI_RELEASE_HEADER'), fake_host.RELEASE_HEADER)
        self.assertEqual(shell_var('HOSTAPI_INFO_PATH'), info_route_path())

    def test_only_the_identity_route_goes_without_the_release(self):
        self.assertEqual(hostapi.headers('/api/info', None),
                         {'Content-Type': 'application/json'})
        for path in ('/api/status', '/api/system/version', '/api/system/update/status'):
            self.assertEqual(hostapi.headers(path, '9.1.0', 't'), {
                'Content-Type': 'application/json',
                hostapi.RELEASE_HEADER: '9.1.0',
                'Authorization': 'Bearer t'})


class PythonClientTest(unittest.TestCase):
    def test_a_request_names_the_hosts_release(self):
        with fake_host.fake_host() as host:
            reply = hostapi.Host(host.base, 't').send('GET', '/api/status')
        self.assertEqual(reply.status, 200)
        self.assertEqual(reply.json, {'status': 'ok'})
        self.assertEqual(host.refused, [])

    def test_a_rereading_client_follows_a_host_that_changed_release(self):
        with fake_host.fake_host() as host:
            client = hostapi.Host(host.base, 't', reread_release=True)
            self.assertEqual(client.send('GET', '/api/status').status, 200)
            host.release = '9.2.0'
            self.assertEqual(client.send('GET', '/api/status').status, 200)
        self.assertEqual(host.refused, [])

    def test_a_caching_client_keeps_the_release_it_read(self):
        with fake_host.fake_host() as host:
            client = hostapi.Host(host.base, 't')
            client.send('GET', '/api/status')
            host.release = '9.2.0'
            self.assertEqual(client.send('GET', '/api/status').status, 426)

    def test_no_answer_is_a_reply_without_status(self):
        reply = hostapi.Host('http://127.0.0.1:9', 't', timeout=2).send('GET', '/api/status')
        self.assertIsNone(reply.status)
        self.assertTrue(reply.error)

    def test_call_raises_outside_the_accepted_statuses(self):
        with fake_host.fake_host() as host:
            client = hostapi.Host(host.base, 't')
            self.assertEqual(client.call('GET', '/api/status'), {'status': 'ok'})
            with self.assertRaisesRegex(RuntimeError, '/api/nope -> 404'):
                client.call('GET', '/api/nope')


class ShellClientTest(unittest.TestCase):
    def curl(self, host, path):
        script = '. "%s"; HOSTAPI_BASE=%s HOSTAPI_TOKEN=t; hostapi_curl -sf "%s%s"' % (
            HOSTAPI_SH, host.base, host.base, path)
        return subprocess.run(['bash', '-c', script], capture_output=True, text=True,
                              timeout=30)

    def test_a_request_names_the_hosts_release(self):
        with fake_host.fake_host() as host:
            done = self.curl(host, '/api/status')
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(host.refused, [])


class ToolRoutesTest(unittest.TestCase):
    """Tools that need a running host cannot run against the fake one; every
    path they name must still be a declared route."""

    def check(self, files, extract):
        routes = declared_routes()
        for path in files:
            found = extract(path.read_text())
            self.assertTrue(found, '%s names no /api/ path' % path)
            unknown = [p for p in found if not is_declared(p, routes)]
            self.assertEqual(unknown, [], '%s names undeclared routes' % path.name)

    def test_every_python_tool_names_declared_routes(self):
        self.check(PYTHON_CLIENTS, python_paths)

    def test_every_shell_tool_names_declared_routes(self):
        self.check(SHELL_CLIENTS, shell_paths)

    def test_the_route_check_catches_an_undeclared_path(self):
        self.assertFalse(is_declared('/api/sequencer/no-such-thing/here', declared_routes()))

    def test_every_client_goes_through_the_shared_client(self):
        for path in PYTHON_CLIENTS:
            text = path.read_text()
            self.assertIn('import hostapi', text, path.name)
            self.assertNotIn(fake_host.RELEASE_HEADER, text, path.name)
        for path in SHELL_CLIENTS:
            text = path.read_text()
            if shell_paths(text):
                self.assertIn('hostapi.sh', text, path.name)
                self.assertNotIn(fake_host.RELEASE_HEADER, text, path.name)


class InstallHintTest(unittest.TestCase):
    def test_the_install_hint_is_answered_without_a_token_or_release(self):
        hints = re.findall(r'curl http://127\.0\.0\.1:[^/]*(/api/[^\s"]+)', INSTALL_SH.read_text())
        self.assertTrue(hints)
        with fake_host.fake_host() as host:
            for path in hints:
                done = subprocess.run(['curl', '-sf', host.base + path],
                                      capture_output=True, text=True, timeout=30)
                self.assertEqual(done.returncode, 0, '%s: %s' % (path, host.refused))


if __name__ == '__main__':
    unittest.main()
