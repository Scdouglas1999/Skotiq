import shutil
import tempfile
import unittest
from pathlib import Path

import version_file


class VersionFileTest(unittest.TestCase):
    def test_reads_every_field(self):
        self.assertEqual(
            version_file.read('version: "9.3.5"\nbuild_number: 46\nchannel: "stable"  # note\n'),
            {"version": "9.3.5", "build_number": 46, "channel": "stable"},
        )

    def test_reads_unquoted_and_commented_values(self):
        fields = version_file.read("version: 9.4.0 # next\nbuild_number: 47\nchannel: beta\n")
        self.assertEqual((fields["version"], fields["build_number"], fields["channel"]),
                         ("9.4.0", 47, "beta"))

    def test_a_missing_or_repeated_field_is_none(self):
        fields = version_file.read("channel: stable\nchannel: beta\n")
        self.assertEqual(fields, {"version": None, "build_number": None, "channel": None})

    def test_the_tree_declares_every_field(self):
        root = Path(__file__).resolve().parent.parent
        fields = version_file.read((root / "version.yaml").read_text())
        self.assertNotIn(None, fields.values())


class StampTest(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        for name in {name for name, *_ in version_file.STAMPED}:
            (self.root / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(version_file.ROOT / name, self.root / name)

    def test_set_stamps_the_release_into_every_copy(self):
        written = version_file.stamp(self.root, "10.2.3", 77)
        self.assertEqual(written, sorted({name for name, *_ in version_file.STAMPED}))
        self.assertEqual(version_file.read((self.root / "version.yaml").read_text()),
                         {"version": "10.2.3", "build_number": 77, "channel": "stable"})
        self.assertIn('version: "10.2.3"', (self.root / "version.yaml").read_text())
        for pubspec in ("apps/desktop/pubspec.yaml", "apps/mobile/pubspec.yaml"):
            self.assertIn("\nversion: 10.2.3+77\n", (self.root / pubspec).read_text())
        self.assertIn('#define MyAppVersion "10.2.3"',
                      (self.root / "apps/desktop/installer/installer.iss").read_text())
        self.assertIn("const String skotiqRelease = '10.2.3';",
                      (self.root / "packages/skotiq_remote_protocol/lib/src/link_version.dart").read_text())
        for docker in ("packaging/appliance/docker/docker-compose.yml",
                       "packaging/appliance/docker/Dockerfile"):
            text = (self.root / docker).read_text()
            self.assertIn("skotiq-linux-x64-10.2.3.tar.gz", text)
            self.assertNotRegex(text, r"skotiq-linux-x64-(?!10\.2\.3)\d+\.\d+\.\d+\.tar\.gz")

    def test_set_back_restores_the_tree(self):
        before = {name: (self.root / name).read_text() for name, *_ in version_file.STAMPED}
        fields = version_file.read(before["version.yaml"])
        version_file.stamp(self.root, "10.2.3", 77)
        version_file.stamp(self.root, fields["version"], fields["build_number"])
        for name, text in before.items():
            self.assertEqual((self.root / name).read_text(), text, name)

    def test_a_missing_copy_writes_nothing(self):
        iss = self.root / "apps/desktop/installer/installer.iss"
        iss.write_text(iss.read_text().replace("#define MyAppVersion", "#define AppVer"))
        before = (self.root / "version.yaml").read_text()
        with self.assertRaises(ValueError):
            version_file.stamp(self.root, "10.2.3", 77)
        self.assertEqual((self.root / "version.yaml").read_text(), before)

    def test_set_refuses_a_non_release(self):
        for bad in ("10.2", "v10.2.3", "10.2.3-beta"):
            with self.assertRaises(ValueError):
                version_file.stamp(self.root, bad, 77)


if __name__ == "__main__":
    unittest.main()
