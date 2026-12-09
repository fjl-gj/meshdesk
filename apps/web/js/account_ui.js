import {
  accountLogout, accountMe, accountStatus, fetchAccountTokens,
  fetchCloudVault, mergeHostLists, redeemEarlyCode, requestEmailCode,
  resetCloudVault, uploadCloudVault, verifyEmailCode,
} from './account.js?v=7';
import { decryptVault, encryptVault } from './crypto.js?v=7';
import { getLang, getTheme, loadHosts, saveHosts, setActiveHostId, setLang } from './store.js?v=7';
import { renderAccountCard } from './views.js?v=7';

export function createAccountController({ $, state, toast, openModal, closeModal, onHostsRestored }) {
  let otpWait = 0, otpTimer = null, vaultMode = 'unlock';
  const renderCard = () => renderAccountCard($('accountCard'), state.account, state.hosts.length);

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
    try { const res = await requestEmailCode(email); toast('验证码已发送，请查收邮箱'); startOtpTimer(res.cooldownSec || 60); }
    catch (e) { $('btnSendOtp').disabled = false; toast(e.message || '发送失败'); }
  }

  async function onVerifyOtp() {
    const email = $('acctEmailIn').value.trim(), code = $('acctOtpIn').value.trim();
    if (!email || code.length !== 6) { toast('请输入邮箱与 6 位验证码'); return; }
    $('btnVerifyOtp').disabled = true;
    try {
      await verifyEmailCode(email, code);
      $('acctOtpIn').value = '';
      closeModal('accountLoginModal');
      await refresh();
      toast('登录成功');
      if (state.account.vaultVersion > 0 && !state.hosts.length) openVault('unlock');
    } catch (e) { toast(e.message || '验证码无效'); } finally { $('btnVerifyOtp').disabled = false; }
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
      $('btnSendOtp')?.addEventListener('click', onSendOtp);
      $('btnVerifyOtp')?.addEventListener('click', onVerifyOtp);
      $('btnVaultSubmit')?.addEventListener('click', onVaultSubmit);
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
