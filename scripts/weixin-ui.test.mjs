import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

function studio(response) {
  const elements = new Map();
  const document = {
    addEventListener() {},
    getElementById(id) {
      if (!elements.has(id)) elements.set(id, {
        style: {}, classList: { add() {}, remove() {} }, removeAttribute() {},
      });
      return elements.get(id);
    },
  };
  const calls = [], messages = [];
  let connected = true;
  const ctx = vm.createContext({
    document, clearInterval, setInterval, console,
    toast: text => messages.push(text),
    async fetch(url, options) {
      if (url === '/local/weixin/status') {
        return Response.json({ connected, state: connected ? 'connected' : 'idle' });
      }
      calls.push([url, options.method]);
      const result = await response;
      if (result.ok) connected = false;
      return result;
    },
  });
  ctx.window = ctx;
  for (const name of ['agents_ui.js', 'weixin_ui.js']) {
    const url = new URL('../services/bridge/internal/server/ui_assets/' + name, import.meta.url);
    vm.runInContext(readFileSync(url, 'utf8'), ctx, { filename: name });
  }
  return { ctx, calls, messages, el: document.getElementById };
}

const settle = () => new Promise(resolve => setImmediate(resolve));

test('Weixin disconnect requires confirmation and submits exactly once', async () => {
  const { promise, resolve } = Promise.withResolvers();
  const { ctx, calls, messages, el } = studio(promise);
  ctx.disconnectWeixinBot();
  assert.equal(el('agConfirmTitle').textContent, '断开微信直连');
  assert.match(el('agConfirmDesc').textContent, /ClawBot/);
  ctx.closeStudioConfirm();
  ctx.runStudioConfirmOk();
  assert.equal(calls.length, 0);
  ctx.disconnectWeixinBot();
  ctx.runStudioConfirmOk();
  ctx.runStudioConfirmOk();
  ctx.disconnectWeixinBot();
  assert.equal(el('btnWxDisconnect').disabled, true);
  assert.equal(el('btnWxBind').disabled, true);
  resolve(Response.json({ connected: false, state: 'idle' }));
  await settle();
  assert.deepEqual(calls, [['/local/weixin/disconnect', 'POST']]);
  assert.match(messages[0], /已断开/);
  assert.match(el('wxStatusBadge').textContent, /未连接/);
  assert.equal(el('btnWxDisconnect').style.display, 'none');
  assert.equal(el('btnWxBind').disabled, false);
});

test('Weixin disconnect error keeps retry available without false success', async () => {
  const { ctx, el, messages } = studio(Response.json({ error: '清理失败' }, { status: 500 }));
  ctx.disconnectWeixinBot();
  ctx.runStudioConfirmOk();
  await settle();
  assert.deepEqual(messages, ['断开失败：清理失败']);
  assert.match(el('wxStatusBadge').textContent, /已连接/);
  assert.equal(el('btnWxDisconnect').disabled, false);
});
