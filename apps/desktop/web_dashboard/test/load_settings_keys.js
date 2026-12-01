'use strict';

// The dashboard reads SKOTIQ_SETTINGS from the script the host serves as
// js/settings-keys.js. The host builds it from the settings table;
// fixtures/settings-keys.js is that script (kept equal by
// apps/desktop/test/headless_api/settings_keys_script_fixture_test.dart).
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const SETTINGS_KEYS_SOURCE = fs.readFileSync(
  path.join(__dirname, 'fixtures', 'settings-keys.js'), 'utf8');

if (typeof globalThis.SKOTIQ_SETTINGS === 'undefined') {
  globalThis.SKOTIQ_SETTINGS =
    vm.runInThisContext(`${SETTINGS_KEYS_SOURCE}\nSKOTIQ_SETTINGS;`);
}

module.exports = { SETTINGS_KEYS_SOURCE };
