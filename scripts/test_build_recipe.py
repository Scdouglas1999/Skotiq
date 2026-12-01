"""The release bundles scripts/build.dart builds, step by step (--dry-run)."""

import shutil
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
KEY = "--dart-define=SKOTIQ_UPDATE_PUBLIC_KEY=key"


def plan(*args):
    """The steps `build.dart` prints for `args`; it runs none of them."""
    own, passthrough = list(args), []
    if "--" in own:
        at = own.index("--")
        own, passthrough = own[:at], own[at:]
    result = subprocess.run(
        ["dart", "scripts/build.dart", *own, "--dry-run", *passthrough],
        cwd=ROOT, capture_output=True, text=True, check=True)
    return [line.removeprefix("==> ") for line in result.stdout.splitlines()]


@unittest.skipUnless(shutil.which("dart"), "needs the Dart SDK")
class ReleaseRecipeTest(unittest.TestCase):
    def test_linux_release_builds_then_packages_the_bundle(self):
        bundle = "apps/desktop/build/linux/x64/release/bundle"
        self.assertEqual(plan("release", "linux", "--source", "abc123", "--", KEY), [
            "cargo build --locked --release --package skotiq_bridge  (native/skotiq_native)",
            f"flutter build linux --release {KEY}  (apps/desktop)",
            f"bash scripts/package_linux.sh libs {bundle} --libraw stage  (.)",
            f"bash scripts/package_linux.sh updater {bundle}  (.)",
            f"bash scripts/package_linux.sh glibc-floor {bundle} --versioned-libs  (.)",
            f"bash scripts/package_linux.sh notices {bundle} abc123 --desktop-entry  (.)",
        ])

    def test_windows_release_stages_the_dlls_and_the_updater(self):
        steps = plan("release", "windows", "--", KEY)
        stage = steps[2].split(" ", 1)
        self.assertIn(stage[0], ("pwsh", "powershell"))
        self.assertEqual([*steps[:2], stage[1], *steps[3:]], [
            "cargo build --locked --release --package skotiq_bridge  (native/skotiq_native)",
            f"flutter build windows --release {KEY}  (apps/desktop)",
            "-ExecutionPolicy Bypass -File scripts/stage_windows_release.ps1 -Profile Release  (.)",
            "cargo build --locked --release --package skotiq_updater  (native/skotiq_native)",
            "copy native/skotiq_native/target/release/updater.exe"
            " -> apps/desktop/build/windows/x64/runner/Release/updater.exe",
        ])

    def test_a_windows_desktop_build_stages_the_dlls(self):
        steps = plan("desktop", "windows")
        self.assertEqual(len(steps), 3)
        self.assertTrue(steps[2].endswith(
            "-File scripts/stage_windows_release.ps1 -Profile Release  (.)"), steps[2])

    def test_generate_check_runs_every_generator_in_check_mode(self):
        steps = plan("generate", "--check")
        self.assertEqual(len(steps), 5)
        for step in steps:
            self.assertRegex(step, r"^dart run \S+\.dart --check  \(")


if __name__ == "__main__":
    unittest.main()
