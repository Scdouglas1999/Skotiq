'use strict';

// The /pair page (an inline page in system_pair_page_handler.dart) driven
// through its real script and the shared client it loads.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
require('./load_wire_errors');
const { ROUTES_SOURCE } = require('./load_routes');
const { makeDocument } = require('./dom_shim');

const DESKTOP = path.join(__dirname, '..', '..');
const DART = fs.readFileSync(path.join(
  DESKTOP, 'lib', 'headless_api', 'handlers', 'system_pair_page_handler.dart'), 'utf8');
const HTML = DART.slice(DART.indexOf("r'''") + 4, DART.lastIndexOf("'''"));
const CLIENT = fs.readFileSync(path.join(DESKTOP, 'web_common', 'client.js'), 'utf8');
const INLINE = HTML.match(/<script>([\s\S]*?)<\/script>/)[1];

const IDS = [
  'mode-badge', 'rig-name', 'lan-open', 'code-required', 'result',
  'lan-claim-btn', 'start-btn', 'code-entry', 'verify-btn', 'code-input',
  'expiry-note',
];

function loadPairPage(answer) {
  const doc = makeDocument(IDS);
  const clicks = {};
  for (const id of IDS) {
    doc.getElementById(id).addEventListener = (type, fn) => { clicks[id] = fn; };
  }
  // The result banner is the one place the page writes markup.
  Object.defineProperty(doc.getElementById('result'), 'innerHTML',
    { value: '', writable: true });
  const requests = [];
  const fetch = async (url, init) => {
    requests.push({
      url,
      method: init.method,
      headers: new Headers(init.headers),
      body: init.body === undefined ? undefined : JSON.parse(init.body),
      cache: init.cache,
    });
    const { status, body } = answer(url, init);
    return { ok: status >= 200 && status < 300, status, json: async () => body };
  };
  // eslint-disable-next-line no-new-func
  new Function('document', 'fetch', ROUTES_SOURCE + CLIENT + INLINE)(doc, fetch);
  return { doc, clicks, requests };
}

const settle = () => new Promise((resolve) => setImmediate(resolve));

test('the page loads the shared client before its own script', () => {
  const routes = HTML.indexOf('<script src="/dashboard/js/routes.js"></script>');
  const client = HTML.indexOf('<script src="/dashboard/js/client.js"></script>');
  const own = HTML.indexOf('<script>');
  assert.ok(routes >= 0 && routes < client && client < own);
});

test('a code pairing verifies the code, then trades the token for the cookie', async () => {
  const { doc, clicks, requests } = loadPairPage((url) => {
    if (url === '/api/info') {
      return { status: 200, body: { name: 'Rig', version: '9.6.0', pairingMode: 'code-required' } };
    }
    if (url === '/api/pairing/start') return { status: 200, body: { expiresInSeconds: 300 } };
    if (url === '/api/pairing/verify') return { status: 200, body: { token: 'tok-9' } };
    if (url === '/api/auth/cookie') return { status: 200, body: { csrfToken: 'c' } };
    return { status: 404, body: {} };
  });
  await settle();
  assert.equal(requests[0].url, '/api/info');
  assert.equal(requests[0].cache, 'no-store');
  assert.equal(doc.getElementById('mode-badge').textContent, 'code-required');

  clicks['start-btn']();
  await settle();
  assert.equal(requests[1].method, 'POST');
  assert.equal(requests[1].url, '/api/pairing/start');
  assert.equal(requests[1].body, undefined);

  doc.getElementById('code-input').value = ' STAR-LYRA-1234 ';
  clicks['verify-btn']();
  await settle();
  await settle();
  assert.deepEqual(requests[2].body,
    { code: 'STAR-LYRA-1234', deviceName: 'Browser', deviceType: 'browser' });
  assert.equal(requests[2].headers.get('Authorization'), null);

  const cookie = requests[3];
  assert.equal(cookie.url, '/api/auth/cookie');
  assert.equal(cookie.method, 'POST');
  assert.equal(cookie.headers.get('Authorization'), 'Bearer tok-9');
  assert.deepEqual(cookie.body, {});
  await settle();
  assert.match(doc.getElementById('result').innerHTML, /Open dashboard/);
  assert.doesNotMatch(doc.getElementById('result').innerHTML, /tok-9/);
});

test('a refused one-tap claim off the local network falls back to the code', async () => {
  const { doc, clicks, requests } = loadPairPage((url) => {
    if (url === '/api/info') {
      return { status: 200, body: { name: 'Rig', version: '9.6.0', pairingMode: 'lan-open' } };
    }
    return {
      status: 403,
      body: { error: 'not_local_network', message: 'Not on the local network.' },
    };
  });
  await settle();
  clicks['lan-claim-btn']();
  await settle();
  await settle();
  assert.equal(requests[1].url, '/api/pairing/lan-claim');
  assert.deepEqual(requests[1].body, { deviceName: 'Browser', deviceType: 'browser' });
  assert.match(doc.getElementById('result').innerHTML, /Not on the local network/);
  assert.ok(doc.getElementById('lan-open').classList.contains('hidden'));
  assert.ok(!doc.getElementById('code-required').classList.contains('hidden'));
});
