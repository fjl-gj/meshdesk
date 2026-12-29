import {
  accountHosts, accountLogin, accountLogout, accountMe, accountRegister, accountResetPassword,
  accountStatus, fetchAccountTokens, fetchCloudVault, mergeHostLists,
  redeemEarlyCode, requestEmailCode, resetCloudVault, uploadCloudVault,
} from './account.js?v=12';
import { decryptVault, encryptVault } from './crypto.js?v=7';
import { getLang, getTheme, loadHosts, saveHosts, setActiveHostId, setLang } from './store.js?v=8';
import { renderAccountCard } from './views.js?v=14';

const EYE_OPEN = '<svg class="ic" viewBox="0 0 24 24"><path d="M1 12s4-8 11-8 11 8 11 8-4 8-11 8-11-8-11-8z"/><circle cx="12" cy="12" r="3"/></svg>';
const EYE_OFF = '<svg class="ic" viewBox="0 0 24 24"><path d="M17.94 17.94A10.07 10.07 0 0 1 12 20c-7 0-11-8-11-8a18.45 18.45 0 0 1 5.06-5.94"/><path d="M9.9 4.24A9.12 9.12 0 0 1 12 4c7 0 11 8 11 8a18.5 18.5 0 0 1-2.16 3.19"/><line x1="1" y1="1" x2="23" y2="23"/></svg>';

export function createAccountController({ $, state, toast, openModal, closeModal, onHostsRestored }) {
  let otpWait = 0, otpTimer = null, vaultMode = 'unlock', acctMode = 'login';
  let lastRefreshAt = 0, refreshInFlight = null, autoRefreshTimer = null;
  const renderCard = () => renderAccountCard($('accountCard'), state.account, state.hosts.length);

  function setBanner(msg = '', kind = 'err') {
    const el = $('acctBanner');
    if (!el) return;
    if (!msg) { el.style.display = 'none'; el.textContent = ''; el.className = 'auth-banner'; return; }
    el.textContent = msg;
    el.className = 'auth-banner ' + (kind === 'ok' ? 'ok' : 'err');
    el.style.display = '';
  }

  function setAcctMode(mode) {
    acctMode = mode === 'register' || mode === 'reset' ? mode : 'login';
    setBanner('');
    const needOtp = acctMode !== 'login';
    if ($('acctOtpWrap')) $('acctOtpWrap').style.display = needOtp ? '' : 'none';
    if ($('acctForgotRow')) $('acctForgotRow').style.display = acctMode === 'login' ? '' : 'none';
    if ($('acctModalTitle')) $('acctModalTitle').textContent = acctMode === 'register' ? '创建 MeshDesk 账号' : acctMode === 'reset' ? '重置密码' : '登录 MeshDesk';
    if ($('acctModeHint')) $('acctModeHint').textContent = acctMode === 'register'
      ? '验证 6 位邮箱验证码后设置登录密码'
      : acctMode === 'reset'
        ? '通过邮箱验证码重置密码并自动登录'
        : '与 account.meshdeskai.com 账号互通';
    if ($('acctPassIn')) {
      $('acctPassIn').autocomplete = needOtp ? 'new-password' : 'current-password';
      $('acctPassIn').placeholder = acctMode === 'reset' ? '设置新密码（至少 8 位）' : acctMode === 'register' ? '设置登录密码（至少 8 位）' : '登录密码';
    }
    if ($('btnAcctSubmit')) $('btnAcctSubmit').textContent = acctMode === 'register' ? '创建账号并登录' : acctMode === 'reset' ? '重置密码并登录' : '登录';
    if ($('acctFootLead')) $('acctFootLead').textContent = acctMode === 'login' ? '还没有账号？' : '已有账号？';
    if ($('btnAcctFootSwitch')) $('btnAcctFootSwitch').textContent = acctMode === 'login' ? '立即注册' : '返回登录';
  }

  async function refresh(force = false) {
    const now = Date.now();
    if (!force && lastRefreshAt && now - lastRefreshAt < 10000) return;
    if (refreshInFlight) {
      if (!force) return refreshInFlight;
      await refreshInFlight;
      return refresh(true);
    }
    refreshInFlight = (async () => {
      try {
        const [st, me] = await Promise.all([accountStatus().catch(() => ({})), accountMe()]);
        state.account.smtpConfigured = Boolean(st?.smtpConfigured);
        state.account.relayUrl = st?.relayUrl || '';
        if (me?.authenticated && me.user) {
          if (state.account.user?.id !== me.user.id) {
            state.account.unlockedPassphrase = '';
            state.account.hosts = [];
            state.account.tokens = [];
          }
          state.account.user = me.user;
          state.account.vaultVersion = me.vaultVersion || 0;
          const [tokRes, directory] = await Promise.all([
            fetchAccountTokens().catch(() => null), accountHosts().catch(() => null),
          ]);
          if (tokRes) state.account.tokens = tokRes.tokens || [];
          if (Array.isArray(directory?.hosts)) state.account.hosts = directory.hosts;
        } else if (me?.authenticated === false) {
          state.account.hosts = [];
          state.account.user = null; state.account.vaultVersion = 0; state.account.tokens = []; state.account.unlockedPassphrase = '';
        }
        lastRefreshAt = Date.now();
      } catch {}
      renderCard();
    })();
    try { await refreshInFlight; } finally { refreshInFlight = null; }
  }

  function startOtpTimer(sec = 60) {
    otpWait = sec;
    const btn = $('btnSendOtp');
    clearInterval(otpTimer);
    const tick = () => {
      if (!btn) return;
      if (otpWait <= 0) { clearInterval(otpTimer); btn.disabled = false; btn.textContent = '获取验证码'; return; }
      btn.disabled = true; btn.textContent = `${otpWait}s`; otpWait -= 1;
    };
    tick(); otpTimer = setInterval(tick, 1000);
  }

  async function onSendOtp() {
    setBanner('');
    const email = $('acctEmailIn').value.trim();
    if (!email) { setBanner('请输入邮箱地址'); return; }
    $('btnSendOtp').disabled = true;
    try {
      const purpose = acctMode === 'reset' ? 'reset' : 'register';
      const res = await requestEmailCode(email, purpose);
      setBanner('验证码已发送，请查收邮箱（10 分钟内有效）', 'ok');
      startOtpTimer(res.cooldownSec || 60);
    } catch (e) { $('btnSendOtp').disabled = false; setBanner(e.message || '发送失败'); }
  }

  async function onAcctSubmit() {
    setBanner('');
    const email = $('acctEmailIn').value.trim();
    const pass = $('acctPassIn').value;
    const code = $('acctOtpIn').value.trim();
    if (!email) { setBanner('请输入邮箱地址'); return; }
    if (acctMode === 'login') {
      if (!pass) { setBanner('请输入登录密码'); return; }
    } else {
      if (code.length !== 6) { setBanner('请输入 6 位邮箱验证码'); return; }
      if (pass.length < 8) { setBanner('密码长度至少需要 8 位'); return; }
    }
    $('btnAcctSubmit').disabled = true;
    try {
      if (acctMode === 'register') await accountRegister(email, code, pass);
      else if (acctMode === 'reset') await accountResetPassword(email, code, pass);
      else await accountLogin(email, pass);
      $('acctOtpIn').value = '';
      $('acctPassIn').value = '';
      closeModal('accountLoginModal');
      await refresh(true);
      toast(acctMode === 'register' ? '账号创建成功' : acctMode === 'reset' ? '密码已重置并登录' : '登录成功');
      if (state.account.vaultVersion > 0 && !state.hosts.length) openVault('unlock');
    } catch (e) { setBanner(e.message || '操作失败'); } finally { $('btnAcctSubmit').disabled = false; }
  }

  function openVault(mode) {
    vaultMode = mode;
    $('vaultPassIn').value = state.account.unlockedPassphrase || '';
    const isReset = mode === 'reset', isUp = mode === 'upload';
    $('vaultModalTitle').textContent = isReset ? '重置云端加密密钥库' : isUp ? '上传加密备份到云端' : '从云端解密恢复主机';
    $('vaultPassField').style.display = isReset ? 'none' : 'flex';
    $('vaultWarnText').textContent = isReset
      ? '清空云端密文不影响本机已配对电脑；之后可重新设置口令再次上传。'
      : '同步口令仅在本地浏览器用于 PBKDF2 + AES-256-GCM 加解密，服务器不保存口令且无法找回。';
    $('btnVaultSubmit').textContent = isReset ? '确认清空云端密钥库' : isUp ? '加密并上传' : '解密并恢复主机';
    openModal('vaultModal');
  }

  async function onVaultSubmit() {
    const u = state.account.user;
    if (!u) return;
    $('btnVaultSubmit').disabled = true;
    try {
      if (vaultMode === 'reset') {
        await resetCloudVault(); state.account.vaultVersion = 0; state.account.unlockedPassphrase = '';
        closeModal('vaultModal'); renderCard(); toast('已重置云端密钥库'); return;
      }
      const pass = $('vaultPassIn').value;
      if (vaultMode === 'upload') {
        const nextVer = (state.account.vaultVersion || 0) + 1;
        const env = await encryptVault(pass, { hosts: loadHosts(), prefs: { theme: getTheme(), lang: getLang() } }, u.id, nextVer);
        const res = await uploadCloudVault({ baseVersion: state.account.vaultVersion || 0, ...env });
        state.account.vaultVersion = res.version; state.account.unlockedPassphrase = pass;
        closeModal('vaultModal'); renderCard(); toast(`加密备份成功 (v${res.version})`);
      } else {
        const res = await fetchCloudVault();
        if (!res.exists || !res.vault) { toast('云端尚无加密备份'); return; }
        const data = await decryptVault(pass, res.vault, u.id);
        const merged = mergeHostLists(loadHosts(), data.hosts || []);
        saveHosts(merged);
        if (data.prefs?.lang) setLang(data.prefs.lang);
        if (merged.length && !state.activeHostId) setActiveHostId(merged[0].id);
        state.account.vaultVersion = res.vault.version; state.account.unlockedPassphrase = pass;
        closeModal('vaultModal'); renderCard(); toast(`已恢复 ${merged.length} 台主机`);
        await onHostsRestored(merged);
      }
    } catch (e) {
      if (e.status === 409) { state.account.vaultVersion = e.data?.currentVersion || state.account.vaultVersion; toast('云端版本已更新，请先恢复或重试上传'); }
      else toast(e.message?.includes('decrypt') || e.name === 'OperationError' ? '同步口令错误或密文损坏' : (e.message || '操作失败'));
    } finally { $('btnVaultSubmit').disabled = false; }
  }

  function openLogin(mode = 'login') {
    const pwdEl = $('acctPassIn');
    const eyeBtn = $('btnToggleAcctPwd');
    if (pwdEl) pwdEl.type = 'password';
    if (eyeBtn) { eyeBtn.setAttribute('aria-pressed', 'false'); eyeBtn.innerHTML = EYE_OPEN; }
    setAcctMode(mode);
    openModal('accountLoginModal');
  }

  return {
    bind() {
      $('btnForgotPwd')?.addEventListener('click', () => setAcctMode('reset'));
      $('btnAcctFootSwitch')?.addEventListener('click', () => setAcctMode(acctMode === 'login' ? 'register' : 'login'));
      $('btnToggleAcctPwd')?.addEventListener('click', () => {
        const pwdEl = $('acctPassIn');
        const btn = $('btnToggleAcctPwd');
        if (!pwdEl || !btn) return;
        const show = pwdEl.type === 'password';
        pwdEl.type = show ? 'text' : 'password';
        btn.setAttribute('aria-pressed', show ? 'true' : 'false');
        btn.setAttribute('aria-label', show ? '隐藏密码' : '显示密码');
        btn.innerHTML = show ? EYE_OFF : EYE_OPEN;
      });
      ['acctEmailIn', 'acctOtpIn', 'acctPassIn'].forEach((id) => {
        $(id)?.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); onAcctSubmit(); } });
      });
      $('btnSendOtp')?.addEventListener('click', onSendOtp);
      $('btnAcctSubmit')?.addEventListener('click', onAcctSubmit);
      $('btnVaultSubmit')?.addEventListener('click', onVaultSubmit);
      window.addEventListener('focus', () => { if (state.account.user) refresh(false); });
      document.addEventListener('visibilitychange', () => { if (!document.hidden && state.account.user) refresh(false); });
      if (!autoRefreshTimer) {
        autoRefreshTimer = setInterval(() => { if (!document.hidden && state.account.user) refresh(false); }, 60000);
      }
      setAcctMode('login');
    },
    refresh, renderCard, openVault, openLogin,
    async redeem() {
      const code = $('redeemCodeIn')?.value.trim();
      if (!code) { toast('请输入体验码'); return; }
      try { await redeemEarlyCode(code); await refresh(true); toast('兑换成功，已签发 mdk1.* 凭证'); }
      catch (e) { toast(e.message || '兑换失败'); }
    },
    async logout() {
      try {
        await accountLogout(false);
        if (refreshInFlight) await refreshInFlight;
        Object.assign(state.account, { user: null, hosts: [], tokens: [], vaultVersion: 0, unlockedPassphrase: '' });
        renderCard();
        toast('已退出云端账号');
      } catch (err) { toast(err.message || '退出失败，请重试'); }
    },
  };
}
