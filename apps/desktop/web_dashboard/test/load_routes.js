'use strict';

// The pages read SKOTIQ_ROUTES from the script the host serves as
// js/routes.js. The host builds it from apiRouteAreas; fixtures/routes.js is
// that script (kept equal by
// apps/desktop/test/headless_api/routes_script_fixture_test.dart).
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const ROUTES_SOURCE = fs.readFileSync(path.join(__dirname, 'fixtures', 'routes.js'), 'utf8');

if (typeof globalThis.SKOTIQ_ROUTES === 'undefined') {
  globalThis.SKOTIQ_ROUTES = vm.runInThisContext(`${ROUTES_SOURCE}\nSKOTIQ_ROUTES;`);
}

module.exports = { ROUTES_SOURCE };
