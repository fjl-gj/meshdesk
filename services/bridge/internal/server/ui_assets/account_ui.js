(function () {
  let acctState = { loggedIn: false, tokens: [], relayUrl: 'https://relay.meshdeskai.com' };
  let acctMode = 'login';
  let otpCooldown = 0;
  let otpTimer = null;

  async function api(path, method, body) {
    const opts = { method: method || 'GET', headers: { Accept: 'application/json' } };
    if (body !== undefined) {
      opts.headers['Content-Type'] = 'application/json';
      opts.body = JSON.stringify(body);
    }
    const res = await fetch('/local/account' + path, opts);
    const data = await res.json().catch(() => ({}));
    if (!res.ok) throw new Error(data.error || ('请求失败 (' + res.status + ')'));
    return data;
  }

  function renderAccountBox() {
    const box = document.getElementById('cloudAccountBox');
    if (!box) return;
    if (acctState.loggedIn && acctState.user) {
      const u = acctState.user;
      const tokens = Array.isArray(acctState.tokens) ? acctState.tokens : [];
      const activeTok = tokens.find(t => t.status === 'active');
      const plan = String(u.plan || 'free').toUpperCase();
      const tokSummary = activeTok
        ? `有效凭证 ···${esc(activeTok.tokenTail || '')} · 到期 ${esc(String(activeTok.expiresAt || '').slice(0, 10))}`
        : '当前账号暂无有效官方中继凭证（可下方兑换体验码）';
      box.innerHTML = `
        <div class="box-hd">
          <span>MeshDesk 云端账号 · <strong class="mono">${esc(u.email)}</strong> <span class="badge" style="margin-left:6px">${esc(plan)}</span></span>
          <div style="display:flex;gap:6px;align-items:center">
            <button class="link-btn" type="button" onclick="openAgentHomepage('https://account.meshdeskai.com')">用户中心 ↗</button>
            <button class="btn sm" type="button" onclick="desktopAccountLogout()">退出</button>
          </div>
        </div>
        <div style="display:flex;flex-wrap:wrap;gap:8px;align-items:center;justify-content:space-between;margin-bottom:10px">
          <span class="muted mono" style="font-size:12px">${tokSummary}</span>
          ${activeTok ? `<button class="btn primary sm" type="button" onclick="desktopApplyAccountRelay()">一键同步并启用官方中继</button>` : ''}
        </div>
        <div style="display:flex;flex-wrap:wrap;gap:8px;align-items:center">
          <input id="deskRedeemIn" class="mono" style="flex:1;min-width:180px" placeholder="输入体验码 / 卡密（如 MDK-XXXX-XXXX）" />
          <button class="btn sm" type="button" onclick="desktopAccountRedeem()">兑换并启用</button>
        </div>`;
      return;
    }
    const needOtp = acctMode !== 'login';
    const title = acctMode === 'register' ? '创建账号' : acctMode === 'reset' ? '重置密码' : '登录云端账号';
    const btnLbl = acctMode === 'register' ? '创建并登录' : acctMode === 'reset' ? '重置并登录' : '登录';
    box.innerHTML = `
      <div class="box-hd">
        <span>MeshDesk 云端账号（可选 · 登录后自动拉取官方中继凭证）</span>
        <div style="display:flex;gap:8px;align-items:center">
          <button class="link-btn" type="button" onclick="setDesktopAcctMode('login')" style="${acctMode==='login'?'font-weight:700':''}">登录</button>
          <button class="link-btn" type="button" onclick="setDesktopAcctMode('register')" style="${acctMode==='register'?'font-weight:700':''}">注册</button>
          <button class="link-btn" type="button" onclick="setDesktopAcctMode('reset')" style="${acctMode==='reset'?'font-weight:700':''}">忘记密码</button>
        </div>
      </div>
      <div style="display:flex;flex-wrap:wrap;gap:8px;align-items:center">
        <input id="deskAcctEmail" type="email" style="flex:1;min-width:180px" placeholder="邮箱地址" />
        ${needOtp ? `<input id="deskAcctOtp" class="mono" maxlength="6" style="width:120px" placeholder="6 位验证码" />
          <button class="btn sm" id="deskBtnSendOtp" type="button" onclick="desktopAccountSendOtp()">${otpCooldown>0?(otpCooldown+'s'):'获取验证码'}</button>` : ''}
        <input id="deskAcctPass" type="password" style="flex:1;min-width:150px" placeholder="${needOtp?'设置新密码（≥8位）':'账号密码'}" />
        <button class="btn primary sm" id="deskBtnAcctSubmit" type="button" onclick="desktopAccountSubmit()">${btnLbl}</button>
      </div>
      <div class="cloud-tip">
        <span>${title}后可与手机端 / account.meshdeskai.com 账号互通；局域网与自建中继无需登录。</span>
        <button class="link-btn" type="button" onclick="openAgentHomepage('https://account.meshdeskai.com')">网页用户中心 ↗</button>
      </div>`;
  }

  async function loadDesktopAccountState() {
    try {
      acctState = await api('/state');
    } catch (e) {
      acctState = { loggedIn: false, tokens: [], relayUrl: 'https://relay.meshdeskai.com' };
    }
    renderAccountBox();
  }

  window.setDesktopAcctMode = function (mode) {
    acctMode = mode === 'register' || mode === 'reset' ? mode : 'login';
    renderAccountBox();
  };

  window.desktopAccountSendOtp = async function () {
    const email = (document.getElementById('deskAcctEmail')?.value || '').trim();
    if (!email) { toast('请输入邮箱地址'); return; }
    const btn = document.getElementById('deskBtnSendOtp');
    if (btn) btn.disabled = true;
    try {
      const res = await api('/request-code', 'POST', { email, purpose: acctMode === 'reset' ? 'reset' : 'register' });
      toast('验证码已发送，请查收邮箱');
      otpCooldown = Number(res.cooldownSec || 60);
      clearInterval(otpTimer);
      otpTimer = setInterval(() => {
        otpCooldown -= 1;
        const b = document.getElementById('deskBtnSendOtp');
        if (otpCooldown <= 0) { clearInterval(otpTimer); if (b) { b.disabled = false; b.textContent = '获取验证码'; } }
        else if (b) { b.disabled = true; b.textContent = otpCooldown + 's'; }
      }, 1000);
    } catch (e) {
      if (btn) btn.disabled = false;
      toast(e.message || '发送验证码失败');
    }
  };

  window.desktopAccountSubmit = async function () {
    const email = (document.getElementById('deskAcctEmail')?.value || '').trim();
    const password = document.getElementById('deskAcctPass')?.value || '';
    const code = (document.getElementById('deskAcctOtp')?.value || '').trim();
    if (!email || !password) { toast('请填写邮箱与密码'); return; }
    if (acctMode !== 'login' && code.length !== 6) { toast('请输入 6 位邮箱验证码'); return; }
    const btn = document.getElementById('deskBtnAcctSubmit');
    if (btn) btn.disabled = true;
    try {
      const ep = acctMode === 'register' ? '/register' : acctMode === 'reset' ? '/reset-password' : '/login';
      await api(ep, 'POST', acctMode === 'login' ? { email, password } : { email, code, password });
      await loadDesktopAccountState();
      toast('账号登录成功');
    } catch (e) {
      toast(e.message || '登录失败');
    } finally {
      if (btn) btn.disabled = false;
    }
  };

  window.desktopAccountRedeem = async function () {
    const code = (document.getElementById('deskRedeemIn')?.value || '').trim();
    if (!code) { toast('请输入体验码'); return; }
    try {
      const res = await api('/redeem', 'POST', { code });
      await loadDesktopAccountState();
      const tok = res?.token?.token;
      if (tok) {
        await api('/apply-relay', 'POST', { relayUrl: acctState.relayUrl, token: tok });
        if (typeof loadState === 'function') loadState();
        toast('体验码兑换成功，已自动启用官方中继');
      } else {
        toast('体验码兑换成功');
      }
    } catch (e) {
      toast(e.message || '兑换失败');
    }
  };

  window.desktopApplyAccountRelay = async function () {
    try {
      await api('/apply-relay', 'POST', { relayUrl: acctState.relayUrl });
      if (typeof loadState === 'function') loadState();
      toast('已同步账号凭证并启用官方云中继');
    } catch (e) {
      toast(e.message || '启用失败');
    }
  };

  window.desktopAccountLogout = async function () {
    await api('/logout', 'POST', {}).catch(() => {});
    await loadDesktopAccountState();
    toast('已退出云端账号');
  };

  window.loadDesktopAccountState = loadDesktopAccountState;
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', loadDesktopAccountState);
  else loadDesktopAccountState();
})();
