import {
  accountLogin, accountLogout, accountMe, accountRegister, accountResetPassword,
  accountStatus, fetchAccountTokens, fetchCloudVault, mergeHostLists,
  redeemEarlyCode, requestEmailCode, resetCloudVault, uploadCloudVault,
} from './account.js?v=11';
import { decryptVault, encryptVault } from './crypto.js?v=7';
import { getLang, getTheme, loadHosts, saveHosts, setActiveHostId, setLang } from './store.js?v=7';
import { renderAccountCard } from './views.js?v=7';

export function createAccountController({ $, state, toast, openModal, closeModal, onHostsRestored }) {
  let otpWait = 0, otpTimer = null, vaultMode = 'unlock', acctMode = 'login';
  const renderCard = () => renderAccountCard($('accountCard'), state.account, state.hosts.length);

  function setAcctMode(mode) {
    acctMode = mode === 'register' || mode === 'reset' ? mode : 'login';
    document.querySelectorAll('#acctModeSeg [data-acct-mode]').forEach((b) => b.classList.toggle('active', b.dataset.acctMode === acctMode));
    const needOtp = acctMode !== 'login';
    if ($('acctOtpWrap')) $('acctOtpWrap').style.display = needOtp ? '' : 'none';
    if ($('acctModalTitle')) $('acctModalTitle').textContent = acctMode === 'register' ? '创建 MeshDesk 账号' : acctMode === 'reset' ? '重置账号密码' : '登录 MeshDesk 账号';
    if ($('acctModeHint')) $('acctModeHint').textContent = acctMode === 'register'
      ? '输入邮箱并校验 6 位验证码后设置密码，与 account.meshdeskai.com 互通。'
      : acctMode === 'reset'
        ? '通过邮箱验证码重置密码，重置成功后自动登录当前设备。'
        : '与 account.meshdeskai.com 账号互通；局域网与开源自建可继续免登录使用。';
    if ($('acctPassLbl')) $('acctPassLbl').textContent = acctMode === 'reset' ? '新密码（至少 8 位）' : acctMode === 'register' ? '设置密码（至少 8 位）' : '密码';
    if ($('acctPassIn')) {
      $('acctPassIn').autocomplete = needOtp ? 'new-password' : 'current-password';
      $('acctPassIn').placeholder = needOtp ? '设置至少 8 位密码' : '输入账号密码';
    }
    if ($('btnAcctSubmit')) $('btnAcctSubmit').textContent = acctMode === 'register' ? '创建账号并登录' : acctMode === 'reset' ? '重置密码并登录' : '登录';
  }

  async function refresh() {
    try {
      const [st, me] = await Promise.all([accountStatus().catch(() => ({})), accountMe().catch(() => ({ authenticated: false }))]);
      state.account.smtpConfigured = Boolean(st?.smtpConfigured);
      state.account.relayUrl = st?.relayUrl || '';
      if (me?.authenticated && me.user) {
        state.account.user = me.user;
        state.account.vaultVersion = me.vaultVersion || 0;
        const tokRes = await fetchAccountTokens().catch(() => ({ tokens: [] }));
        state.account.tokens = tokRes.tokens || [];
      } else {
        state.account.user = null; state.account.vaultVersion = 0; state.account.tokens = []; state.account.unlockedPassphrase = '';
      }
    } catch {}
    renderCard();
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
    const email = $('acctEmailIn').value.trim();
    if (!email) { toast('请输入邮箱地址'); return; }
    $('btnSendOtp').disabled = true;
    try {
      const purpose = acctMode === 'reset' ? 'reset' : 'register';
      const res = await requestEmailCode(email, purpose);
      toast('验证码已发送，请查收邮箱');
      startOtpTimer(res.cooldownSec || 60);
    } catch (e) { $('btnSendOtp').disabled = false; toast(e.message || '发送失败'); }
  }

  async function onAcctSubmit() {
    const email = $('acctEmailIn').value.trim();
    const pass = $('acctPassIn').value;
    const code = $('acctOtpIn').value.trim();
    if (!email) { toast('请输入邮箱地址'); return; }
    if (acctMode === 'login') {
      if (!pass) { toast('请输入密码'); return; }
    } else {
      if (code.length !== 6) { toast('请输入 6 位邮箱验证码'); return; }
      if (pass.length < 8) { toast('密码长度至少需要 8 位'); return; }
    }
    $('btnAcctSubmit').disabled = true;
    try {
      if (acctMode === 'register') await accountRegister(email, code, pass);
      else if (acctMode === 'reset') await accountResetPassword(email, code, pass);
      else await accountLogin(email, pass);
      $('acctOtpIn').value = '';
      $('acctPassIn').value = '';
      closeModal('accountLoginModal');
      await refresh();
      toast(acctMode === 'register' ? '账号创建成功' : acctMode === 'reset' ? '密码已重置并登录' : '登录成功');
      if (state.account.vaultVersion > 0 && !state.hosts.length) openVault('unlock');
    } catch (e) { toast(e.message || '操作失败'); } finally { $('btnAcctSubmit').disabled = false; }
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

  return {
    bind() {
      $('acctModeSeg')?.addEventListener('click', (e) => {
        const b = e.target.closest('[data-acct-mode]');
        if (b) setAcctMode(b.dataset.acctMode);
      });
      $('btnSendOtp')?.addEventListener('click', onSendOtp);
      $('btnAcctSubmit')?.addEventListener('click', onAcctSubmit);
      $('btnVaultSubmit')?.addEventListener('click', onVaultSubmit);
      setAcctMode('login');
    },
    refresh, renderCard, openVault,
    async redeem() {
      const code = $('redeemCodeIn')?.value.trim();
      if (!code) { toast('请输入体验码'); return; }
      try { await redeemEarlyCode(code); await refresh(); toast('兑换成功，已签发 mdk1.* 凭证'); }
      catch (e) { toast(e.message || '兑换失败'); }
    },
    async logout() { await accountLogout(false).catch(() => {}); await refresh(); toast('已退出云端账号'); },
  };
}
