import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { BridgeApi } from '../apps/web/js/api.js';
import { decryptJson } from '../apps/web/js/crypto.js';
import { createAccountController } from '../apps/web/js/account_ui.js';
import { accountResetPassword } from '../apps/web/js/account.js';

const json = (data) => Response.json(data);

test('session terminal frames settle without a transport EOF', { timeout: 5000 }, async (t) => {
  const host = {
    deviceId: 'browser', baseUrl: 'https://pc.example.invalid',
    sharedKey: Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString('base64url'),
  };
  let terminal, cancelled = 0;
  t.mock.method(globalThis, 'fetch', async () => new Response(new ReadableStream({
    start(c) { c.enqueue(new TextEncoder().encode(`data: ${JSON.stringify({ type: terminal })}\n\n`)); },
    cancel() { cancelled++; },
  })));
  for (terminal of ['queued', 'done', 'error', 'idle']) {
    const events = [];
    await BridgeApi.attachStream(host, 'A', e => events.push(e.type));
    assert.deepEqual(events, [terminal]);
  }
  assert.equal(cancelled, 4);
});

test('PWA approval decisions use the Bridge contract for the selected host', async (t) => {
  const host = {
    deviceId: 'browser', baseUrl: 'https://pc.example.invalid',
    sharedKey: Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString('base64url'),
  };
  const decisions = [];
  t.mock.method(globalThis, 'fetch', async (url, opts) => {
    const path = '/api/v1/approvals/one/decide';
    assert.equal(url, host.baseUrl + path);
    const aad = [host.deviceId, opts.headers['X-MeshDesk-Ts'], 'POST', path].join('|');
    decisions.push(await decryptJson(host.sharedKey, JSON.parse(opts.body), aad));
    return json({ ok: true });
  });
  await BridgeApi.decideApproval(host, 'one', true);
  await BridgeApi.decideApproval(host, 'one', false);
  assert.deepEqual(decisions, [{ decision: 'approve' }, { decision: 'reject' }]);
});

test('account PCs stay separate from local pairs and clear on logout', async (t) => {
  const card = {};
  const state = { hosts: [], account: {} };
  const acct = createAccountController({ $: () => card, state, toast() {} });
  let offline = false;
  t.mock.method(globalThis, 'fetch', async (url, opts) => {
    if (offline) throw new Error('offline');
    if (url.endsWith('/auth/me')) return json({ authenticated: true, user: { id: 'qa' } });
    if (url.endsWith('/hosts')) return json({ hosts: [{ name: 'Office <PC>' }, { name: 'Cloud' }] });
    if (url.endsWith('/auth/reset-password')) {
      assert.deepEqual(Object.keys(JSON.parse(opts.body)).sort(), ['code', 'deviceLabel', 'email', 'newPassword']);
    }
    return json({ ok: true });
  });
  await accountResetPassword('test@example.invalid', '000000', 'fixture');
  await acct.refresh(true);
  assert.match(card.innerHTML, /Office &lt;PC&gt;、Cloud/);
  assert.equal(state.hosts.length, 0);
  offline = true;
  await acct.refresh(true);
  assert.equal(state.account.user.id, 'qa');
  offline = false;
  await acct.logout();
  assert.equal(state.account.user, null);
  assert.doesNotMatch(card.innerHTML, /Office/);
});

test('PWA precache includes the exact entry point and all module imports', () => {
  const read = (file) => readFileSync(new URL('../apps/web/' + file, import.meta.url), 'utf8');
  const urls = [...read('sw.js').matchAll(/'(\/[^']*)'/g)].map((m) => m[1]);
  for (const [, url] of read('index.html').matchAll(/src="(\/js\/[^"]+)"/g)) assert.ok(urls.includes(url), url);
  for (const url of urls.filter((v) => v.startsWith('/js/'))) {
    const module = read(url.slice(1).split('?')[0]);
    for (const [, file] of module.matchAll(/from '\.\/([^']+)'/g)) {
      assert.ok(urls.includes('/js/' + file), file);
    }
  }
});
