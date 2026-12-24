async function reqAccount(path, method = 'GET', body) {
  const opts = { method, credentials: 'same-origin', headers: { Accept: 'application/json' } };
  if (body !== undefined) {
    opts.headers['Content-Type'] = 'application/json';
    opts.body = JSON.stringify(body);
  }
  const res = await fetch('/account-api' + path, opts);
  const data = await res.json().catch(() => ({}));
  if (!res.ok) {
    const err = new Error(data.error || `请求失败 (${res.status})`);
    err.status = res.status;
    err.data = data;
    throw err;
  }
  return data;
}

export const accountStatus = () => reqAccount('/status');
export const accountMe = () => reqAccount('/auth/me');
export const accountHosts = () => reqAccount('/hosts');
export const requestEmailCode = (email, purpose = 'register') => reqAccount('/auth/request-code', 'POST', { email, purpose });
export const verifyEmailCode = (email, code) => reqAccount('/auth/verify-code', 'POST', { email, code, deviceLabel: 'Web PWA' });
export const accountLogin = (email, password) => reqAccount('/auth/login', 'POST', { email, password, deviceLabel: 'Web PWA' });
export const accountRegister = (email, code, password) => reqAccount('/auth/register', 'POST', { email, code, password, deviceLabel: 'Web PWA' });
export const accountResetPassword = (email, code, newPassword) => reqAccount('/auth/reset-password', 'POST', { email, code, newPassword, deviceLabel: 'Web PWA' });
export const accountLogout = (all = false) => reqAccount(all ? '/auth/logout-all' : '/auth/logout', 'POST', {});
export const fetchAccountTokens = () => reqAccount('/tokens');
export const redeemEarlyCode = (code) => reqAccount('/tokens/redeem', 'POST', { code });
export const fetchCloudVault = () => reqAccount('/vault');
export const uploadCloudVault = (payload) => reqAccount('/vault', 'PUT', payload);
export const resetCloudVault = () => reqAccount('/vault', 'DELETE', {});

export function mergeHostLists(localHosts, remoteHosts) {
  const out = [...(Array.isArray(localHosts) ? localHosts : [])];
  for (const r of (Array.isArray(remoteHosts) ? remoteHosts : [])) {
    if (!r || !r.baseUrl || !r.sharedKey) continue;
    const idx = out.findIndex((h) => h.id === r.id || (h.baseUrl === r.baseUrl && h.deviceId === r.deviceId));
    if (idx >= 0) out[idx] = { ...out[idx], ...r };
    else out.push(r);
  }
  return out;
}
