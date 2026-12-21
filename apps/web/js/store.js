import { randomHex } from './crypto.js?v=7';

const HOSTS_KEY = 'meshdesk_web_hosts_v1';
const ACTIVE_KEY = 'meshdesk_web_active_host_v1';
const DEVICE_ID_KEY = 'meshdesk_web_device_id_v1';
const THEME_KEY = 'meshdesk_web_theme_v1';
const LANG_KEY = 'meshdesk_web_lang_v1';

export function getWebDeviceId() {
  let id = localStorage.getItem(DEVICE_ID_KEY);
  if (!id) {
    id = 'web_' + randomHex(8);
    localStorage.setItem(DEVICE_ID_KEY, id);
  }
  return id;
}

export function getTheme() {
  return localStorage.getItem(THEME_KEY) || 'dark';
}
export function setTheme(t) {
  localStorage.setItem(THEME_KEY, t);
  document.documentElement.classList.toggle('dark', t === 'dark');
  const meta = document.querySelector('meta[name="theme-color"]');
  if (meta) meta.setAttribute('content', t === 'dark' ? '#09090b' : '#ffffff');
}

export function getLang() {
  return localStorage.getItem(LANG_KEY) || (navigator.language?.startsWith('zh') ? 'zh' : 'en');
}
export function setLang(l) {
  localStorage.setItem(LANG_KEY, l);
}

export function loadHosts() {
  try {
    const raw = JSON.parse(localStorage.getItem(HOSTS_KEY) || '[]');
    return Array.isArray(raw) ? raw : [];
  } catch {
    return [];
  }
}

export function saveHosts(list) {
  localStorage.setItem(HOSTS_KEY, JSON.stringify(list));
}

export function getActiveHostId() {
  return localStorage.getItem(ACTIVE_KEY) || '';
}

export function setActiveHostId(id) {
  localStorage.setItem(ACTIVE_KEY, id || '');
}

export function upsertHost(host) {
  const list = loadHosts();
  const idx = list.findIndex((h) => h.id === host.id || (h.baseUrl === host.baseUrl && h.deviceId === host.deviceId));
  if (idx >= 0) list[idx] = { ...list[idx], ...host };
  else list.unshift(host);
  saveHosts(list);
  setActiveHostId(host.id);
  return list;
}

export function removeHost(id) {
  const list = loadHosts().filter((h) => h.id !== id);
  saveHosts(list);
  if (getActiveHostId() === id) setActiveHostId(list[0]?.id || '');
  return list;
}

// Extract `meshdesk-pair://...` directly or from `#pair=` / `?pair=` wrapper URLs
export function extractPairUri(raw) {
  const s = String(raw || '').trim();
  if (!s) return '';
  if (/^meshdesk-pair:\/\//i.test(s)) return s;
  try {
    const u = new URL(s);
    const hash = u.hash ? u.hash.replace(/^#/, '') : '';
    const fromHash = hash ? new URLSearchParams(hash).get('pair') : '';
    const cand = fromHash || u.searchParams.get('pair') || '';
    if (cand && /^meshdesk-pair:\/\//i.test(cand)) return cand;
  } catch {}
  return s;
}

// Parse `meshdesk-pair://host/r/node?code=...&name=...&pub=...&tls=1`
export function parsePairUri(raw) {
  const input = extractPairUri(raw);
  if (!input) throw new Error('请粘贴配对链接');
  if (!/^meshdesk-pair:\/\//i.test(input)) {
    throw new Error('仅支持 meshdesk-pair:// 端到端加密配对链接');
  }
  const normalized = input.replace(/^meshdesk-pair:\/\//i, 'https://');
  const u = new URL(normalized);
  const code = u.searchParams.get('code') || '';
  const pub = u.searchParams.get('pub') || '';
  const name = u.searchParams.get('name') || u.hostname;
  const tlsParam = u.searchParams.get('tls');
  const isPrivate = /^(10\.|127\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|localhost$)/i.test(u.hostname);
  const useTls = tlsParam === '1' || tlsParam === 'true' || (tlsParam !== '0' && !isPrivate);
  if (!code || !pub) throw new Error('配对链接缺少 code 或 pub 参数');
  const path = u.pathname.replace(/\/+$/, '');
  const baseUrl = `${useTls ? 'https' : 'http'}://${u.host}${path}`;
  return { baseUrl, code, pub, name, useTls };
}
