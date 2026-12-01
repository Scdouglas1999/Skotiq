"""drive_api.py against a fake host that serves the real route table
(fake_host.py)."""
import contextlib
import io
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import drive_api  # noqa: E402
from fake_host import declared_routes, fake_host  # noqa: E402


def run_driver(host, *extra):
    with tempfile.TemporaryDirectory() as out:
        argv = ['drive_api.py', '--host', '127.0.0.1', '--port', str(host.server_address[1]),
                '--token', 't', '--out', out, *extra]
        with mock.patch.object(sys, 'argv', argv), mock.patch.object(drive_api.time, 'sleep'), \
                contextlib.redirect_stdout(io.StringIO()) as printed:
            code = drive_api.main()
    return code, printed.getvalue()


ALL_STEPS = ('--expose', '1', '--move-focuser', '10', '--set-filter', '2')


class DriveApiTest(unittest.TestCase):
    def test_every_call_is_a_declared_route(self):
        with fake_host(declared_routes()) as host:
            code, printed = run_driver(host, *ALL_STEPS)
        self.assertEqual(host.not_found, [])
        self.assertEqual(host.refused, [])
        self.assertEqual(code, 0, printed)
        self.assertGreater(len(host.requests), 10)

    def test_a_404_fails_the_run(self):
        with fake_host(declared_routes(), missing={('GET', '/api/system/disk-space')}) as host:
            code, printed = run_driver(host)
        self.assertEqual(code, 1)
        self.assertIn('/api/system/disk-space -> 404', printed)

    def test_a_path_outside_the_route_table_is_not_sent(self):
        routes = declared_routes() - {('GET', '/api/status')}
        with fake_host(routes) as host:
            code, printed = run_driver(host)
        self.assertEqual(code, 1)
        self.assertNotIn(('GET', '/api/status'), host.requests)
        self.assertIn('not in the host route table', printed)


if __name__ == '__main__':
    unittest.main()
