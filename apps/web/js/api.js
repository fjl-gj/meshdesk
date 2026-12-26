import { decryptJson, encryptJson, preparePairing, randomHex, signRequest } from './crypto.js?v=7';
import { getWebDeviceId, parsePairUri } from './store.js?v=8';

function detectClientLabel() {
  const ua = navigator.userAgent || '';
  if (/iPhone/i.test(ua)) return 'iPhone Web PWA';
  if (/iPad/i.test(ua)) return 'iPad Web PWA';
  if (/Android/i.test(ua)) return 'Android Web PWA';
  if (/Macintosh/i.test(ua)) return 'macOS Browser';
  return 'Web Browser PWA';
}

export async function pairHost(rawUri, customName = '') {
  const parsed = parsePairUri(rawUri);
  if (globalThis.location?.protocol === 'https:' && parsed.baseUrl.startsWith('http://')) {
    throw new Error('网页版受浏览器 HTTPS 安全限制，无法直连局域网 http:// 地址；请在电脑端将配对二维码切到「云端中继」模式后再扫码或粘贴链接。');
  }
  const deviceId = getWebDeviceId();
  const mat = await preparePairing({
    bridgePubB64: parsed.pub,
    pairCode: parsed.code,
    deviceId,
  });
  const resp = await safeFetch(`${parsed.baseUrl}/api/v1/pair`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      deviceId,
      deviceName: detectClientLabel(),
      clientPub: mat.clientPubB64,
      pairCode: parsed.code,
      proof: mat.proofB64,
      meta: { model: detectClientLabel(), androidVer: 'Web/PWA', appVersion: '0.12.37' },
    }),
  });
  const data = await resp.json().catch(() => ({}));
  if (!resp.ok || !data.paired) {
    throw new Error(data.error || `配对失败 (HTTP ${resp.status})`);
  }
  return {
    id: 'h_' + randomHex(6),
    name: customName.trim() || data.bridgeName || parsed.name,
    baseUrl: parsed.baseUrl,
    deviceId,
    sharedKey: mat.sharedKeyB64,
    version: data.version || '',
    pairedAt: new Date().toISOString(),
  };
}

function formatHttpError(status, decoded) {
  const code = decoded?.code;
  if (code === 'token_revoked') return decoded.error || '该主机的官方中继凭证已被吊销';
  if (code === 'token_expired') return decoded.error || '该主机的官方中继凭证已到期，请续费或切换模式';
  if (code === 'rate_limited') return '请求过于频繁，请稍后重试';
  if (code === 'node_busy') return '电脑端并发任务已满，请稍后重试';
  if (status === 502) return '电脑端当前离线或正在重连 (HTTP 502)';
  return decoded?.error || `请求失败 (HTTP ${status})`;
}

async function safeFetch(url, opts) {
  try {
    return await fetch(url, opts);
  } catch (err) {
    if (err?.name === 'AbortError') throw err;
    throw new Error('无法连接主机（网络断开或主机已离线）');
  }
}

export async function signedJson(host, method, pathWithQuery, payload = null, signal = undefined) {
  const hasBody = payload !== null && payload !== undefined;
  const ctx = await signRequest({
    deviceId: host.deviceId,
    sharedKey: host.sharedKey,
    method,
    pathWithQuery,
    jsonBody: hasBody,
    sse: false,
  });
  let body;
  if (hasBody) {
    const env = await encryptJson(host.sharedKey, payload, ctx.aad);
    body = JSON.stringify(env);
  }
  const resp = await safeFetch(`${host.baseUrl}${pathWithQuery}`, {
    method,
    headers: ctx.headers,
    body,
    signal,
  });
  const text = (await resp.text()).trim();
  if (!text) {
    if (resp.status === 502) throw new Error(formatHttpError(502, null));
    throw new Error(`服务端空响应 (HTTP ${resp.status})`);
  }
  let raw;
  try { raw = JSON.parse(text); } catch {
    throw new Error(formatHttpError(resp.status, null));
  }
  const decoded = (raw && raw.v === 1 && raw.n && raw.c)
    ? await decryptJson(host.sharedKey, raw, ctx.aad)
    : raw;
  if (!resp.ok) {
    throw Object.assign(new Error(formatHttpError(resp.status, decoded)), { status: resp.status });
  }
  return decoded;
}

export async function openEncryptedSSE(host, method, pathWithQuery, payload, onEvent, signal) {
  const hasBody = payload !== null && payload !== undefined;
  const ctx = await signRequest({
    deviceId: host.deviceId,
    sharedKey: host.sharedKey,
    method,
    pathWithQuery,
    jsonBody: hasBody,
    sse: true,
  });
  let body;
  if (hasBody) {
    const env = await encryptJson(host.sharedKey, payload, ctx.aad);
    body = JSON.stringify(env);
  }
  const resp = await safeFetch(`${host.baseUrl}${pathWithQuery}`, {
    method,
    headers: ctx.headers,
    body,
    signal,
  });
  if (!resp.ok) {
    const errText = await resp.text().catch(() => '');
    let dec = null;
    try {
      const parsed = JSON.parse(errText);
      dec = parsed?.v === 1 ? await decryptJson(host.sharedKey, parsed, ctx.aad) : parsed;
    } catch {}
    throw Object.assign(new Error(formatHttpError(resp.status, dec)), { status: resp.status });
  }
  if (!resp.body) throw new Error('浏览器不支持流式读取');
  const reader = resp.body.getReader();
  const dec = new TextDecoder();
  let buf = '';
  const sessionStream = pathWithQuery.startsWith('/api/v1/sessions/');
  let next = 1;
  while (true) {
    const { done, value } = await reader.read();
    if (done) {
      if (sessionStream) throw new Error('输出中断，请核对会话状态');
      break;
    }
    buf += dec.decode(value, { stream: true });
    const frames = buf.split('\n\n');
    buf = frames.pop() || '';
    for (const frame of frames) {
      for (const line of frame.split('\n')) {
        const trimmed = line.trim();
        if (!trimmed.startsWith('data:')) continue;
        const jsonStr = trimmed.slice(5).trim();
        if (!jsonStr) continue;
        try {
          const obj = JSON.parse(jsonStr);
          const evt = (obj && obj.v === 1 && obj.n && obj.c)
            ? await decryptJson(host.sharedKey, obj, ctx.aad)
            : obj;
          if (sessionStream) {
            if (evt.seq !== undefined || evt.through !== undefined || next > 1) {
              const through = evt.through ?? evt.seq;
              if (evt.seq !== next || !Number.isSafeInteger(through) || through < next) throw new Error();
              next = through + 1;
            }
          }
          onEvent(evt);
          // Bridge sends a single queued receipt without a run ID. Like the
          // other session terminal frames it is conclusive even if EOF stalls.
          if (sessionStream && ['done', 'error', 'idle', 'queued'].includes(evt.type)) {
            reader.cancel().catch(() => {});
            return;
          }
        } catch {
          if (sessionStream) {
            await reader.cancel().catch(() => {});
            throw new Error('输出不完整，正在重新核对会话');
          }
        }
      }
    }
  }
}

export const BridgeApi = {
  async health(host) {
    const t0 = performance.now();
    const data = await signedJson(host, 'GET', '/health');
    return { ...data, latencyMs: Math.round(performance.now() - t0) };
  },
  providers: (host, signal) => signedJson(host, 'GET', '/api/v1/providers', null, signal),
  sessions: (host, signal) => signedJson(host, 'GET', '/api/v1/sessions', null, signal),
  sessionDetail: (host, id, limit = 60, signal) => signedJson(host, 'GET', `/api/v1/sessions/${encodeURIComponent(id)}?limit=${limit}`, null, signal),
  createSession: (host, body) => signedJson(host, 'POST', '/api/v1/sessions', body),
  deleteSession: (host, id) => signedJson(host, 'DELETE', `/api/v1/sessions/${encodeURIComponent(id)}`),
  cancelSession: (host, id, runId) => signedJson(host, 'POST',
    `/api/v1/sessions/${encodeURIComponent(id)}/cancel` + (runId ? '?runId=' + encodeURIComponent(runId) : ''), {}),
  removeQueued: (host, id, qid) => signedJson(host, 'DELETE',
    `/api/v1/sessions/${encodeURIComponent(id)}/queue` + (qid ? '?qid=' + encodeURIComponent(qid) : '')),
  sendMessageStream: (host, id, body, onEvent, signal) =>
    openEncryptedSSE(host, 'POST', `/api/v1/sessions/${encodeURIComponent(id)}/messages`, body, onEvent, signal),
  attachStream: (host, id, onEvent, signal) =>
    openEncryptedSSE(host, 'GET', `/api/v1/sessions/${encodeURIComponent(id)}/stream`, null, onEvent, signal),
  eventsStream: (host, onEvent, signal) =>
    openEncryptedSSE(host, 'GET', '/api/v1/events', null, onEvent, signal),
  approvals: (host, signal) => signedJson(host, 'GET', '/api/v1/approvals', null, signal),
  decideApproval: (host, id, approved) =>
    signedJson(host, 'POST', `/api/v1/approvals/${encodeURIComponent(id)}/decide`, { decision: approved ? 'approve' : 'reject' }),
  gitStatus: (host, id) => signedJson(host, 'GET', `/api/v1/sessions/${encodeURIComponent(id)}/git/status`),
  gitDiff: (host, id, path = '', untracked = false, version = '') =>
    signedJson(host, 'POST', `/api/v1/sessions/${encodeURIComponent(id)}/git/diff`, { path, untracked, version }),
  terminalExec: (host, cwd, command, runId, onEvent, signal) =>
    openEncryptedSSE(host, 'POST', '/api/v1/terminal/exec', { cwd, command, runId }, onEvent, signal),
  terminalCancel: (host, runId) =>
    signedJson(host, 'POST', '/api/v1/terminal/cancel', { runId }),
};
