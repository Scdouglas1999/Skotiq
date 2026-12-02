"""`package_linux.sh libs --libraw ldconfig` on a fake bundle and a fake ldconfig."""

import os
import shutil
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "scripts" / "package_linux.sh"

# A real `ldconfig -p` lists thousands of libraries. Printing more than a pipe
# buffer holds after the libraw line means a reader that stops early leaves
# the writer blocked or killed by SIGPIPE, as it would be on a real host.
FILLER_LINES = 20000


def _write_executable(path: Path, text: str) -> None:
    path.write_text(text)
    path.chmod(path.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)


@unittest.skipUnless(os.name == "posix" and shutil.which("bash"), "a Linux packaging step")
class LibrawFromLdconfigTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        tmp = Path(self._tmp.name)
        self.bundle = tmp / "bundle"
        lib = self.bundle / "lib"
        lib.mkdir(parents=True)
        (lib / "libskotiq_bridge.so").write_bytes(b"bridge")
        (lib / "libsqlite3.so").write_bytes(b"sqlite")
        _write_executable(self.bundle / "skotiq", "#!/bin/sh\n")

        self.libraw = tmp / "system" / "libraw.so.25"
        self.libraw.parent.mkdir()
        self.libraw.write_bytes(b"libraw")

        fake_bin = tmp / "bin"
        fake_bin.mkdir()
        _write_executable(fake_bin / "ldconfig", (
            "#!/usr/bin/env bash\n"
            f"echo '{FILLER_LINES + 1} libs found in cache `/etc/ld.so.cache`'\n"
            "printf '\\tlibraw1394.so.11 (libc6,x86-64) => /usr/lib/libraw1394.so.11\\n'\n"
            f"printf '\\tlibraw.so.25 (libc6,x86-64) => %s\\n' '{self.libraw}'\n"
            f"for i in $(seq 1 {FILLER_LINES}); do\n"
            "  printf '\\tlibfiller%d.so.1 (libc6,x86-64) => /usr/lib/libfiller%d.so.1\\n' \"$i\" \"$i\"\n"
            "done\n"
        ))
        self.env = {**os.environ, "PATH": f"{fake_bin}{os.pathsep}{os.environ['PATH']}"}

    def tearDown(self):
        self._tmp.cleanup()

    def test_copies_the_first_libraw_and_exits_zero(self):
        result = subprocess.run(
            ["bash", str(SCRIPT), "libs", str(self.bundle), "--libraw", "ldconfig"],
            cwd=ROOT, env=self.env, capture_output=True, text=True, timeout=120)

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.bundle / "lib" / "libraw.so.25").read_bytes(), b"libraw")
        self.assertFalse((self.bundle / "lib" / "libraw1394.so.11").exists())
        self.assertTrue((self.bundle / "skotiq.bin").exists())
        self.assertIn('exec "$HERE/skotiq.bin"', (self.bundle / "skotiq").read_text())


if __name__ == "__main__":
    unittest.main()
