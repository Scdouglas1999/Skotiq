"""The appliance has one mDNS advertiser: the daemon's avahi-publish-service,
fed by HostAdvert.toTxt(). Its packaging ships the tool and no static Avahi
service file."""
import re
import unittest
from pathlib import Path

APPLIANCE = Path(__file__).resolve().parents[1] / 'packaging' / 'appliance'
INSTALL = APPLIANCE / 'systemd' / 'install.sh'
UNINSTALL = APPLIANCE / 'systemd' / 'uninstall.sh'
PI_IMAGE = APPLIANCE / 'pi' / 'build_pi_image.sh'
FIRSTBOOT = APPLIANCE / 'pi' / 'firstboot' / 'skotiq-firstboot.sh'
OLD_FILE = '/etc/avahi/services/skotiq.service'


def code_lines(path):
    return [line for line in path.read_text().splitlines()
            if line.strip() and not line.lstrip().startswith('#')]


class ApplianceMdnsTest(unittest.TestCase):
    def test_no_packaging_installs_a_static_avahi_service(self):
        self.assertEqual(list(APPLIANCE.rglob('avahi/*')), [])
        for path in (INSTALL, PI_IMAGE):
            for line in code_lines(path):
                self.assertFalse(re.search(r'^\s*install\b.*avahi', line), '%s: %s' % (path.name, line))

    def test_the_pi_image_ships_the_advertiser(self):
        bake = [line for line in code_lines(PI_IMAGE) if 'apt-get install' in line]
        self.assertTrue(bake)
        self.assertTrue(all('avahi-utils' in line for line in bake), bake)
        self.assertIn('avahi-utils', FIRSTBOOT.read_text())
        self.assertIn('command -v avahi-publish-service', FIRSTBOOT.read_text())

    def test_install_and_uninstall_remove_an_old_static_file(self):
        for path in (INSTALL, UNINSTALL):
            self.assertIn('rm -f %s' % OLD_FILE, path.read_text(), path.name)

    def test_install_says_when_the_advertiser_is_missing(self):
        self.assertIn('command -v avahi-publish-service', INSTALL.read_text())


if __name__ == '__main__':
    unittest.main()
