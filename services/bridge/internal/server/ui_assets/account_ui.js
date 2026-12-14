(function () {
  let acctState = { loggedIn: false, tokens: [], relayUrl: 'https://relay.meshdeskai.com' };
  let acctMode = 'login';
  let isWelcomePrompt = false;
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

  function renderSidebarAccount() {
    const av = document.getElementById('sideAcctAv');
    const name = document.getElementById('sideAcctName');
    const sub = document.getElementById('sideAcctSub');
    const btn = document.getElementById('sideAccountBtn');
    if (!btn) return;
    if (acctState.loggedIn && acctState.user) {
      const em = String(acctState.user.email || '');
      const plan = String(acctState.user.plan || 'free').toUpperCase();
      if (av) { av.textContent = (em[0] || 'U').toUpperCase(); av.classList.add('authed'); }
      if (name) name.textContent = em.split('@')[0] || em;
      if (sub) sub.textContent = plan + ' · 已登录';
    } else {
      if (av) { av.textContent = 'M'; av.classList.remove('authed'); }
      if (name) name.textContent = '登录账号';
      if (sub) sub.textContent = '同步加密云直连';
    }
  }

  function renderRelayAccountStrip() {
    const box = document.getElementById('cloudAccountBox');
    if (!box) return;
    if (acctState.loggedIn && acctState.user) {
      const u = acctState.user;
      const tokens = Array.isArray(acctState.tokens) ? acctState.tokens : [];
      const activeTok = tokens.find(t => t.status === 'active');
      const plan = String(u.plan || 'free').toUpperCase();
      const desc = activeTok
        ? `有效凭证 ···${esc(activeTok.tokenTail || '')} · 到期 ${esc(String(activeTok.expiresAt || '').slice(0, 10))}`
        : '暂无有效加密云通道凭证，可在账号弹窗中兑换体验码';
      box.innerHTML = `
        <div class="wb-acct-strip">
          <div style="min-width:0;flex:1">
            <div style="font-size:13px;font-weight:600">已登录 <span class="mono">${esc(u.email)}</span> <span class="badge" style="margin-left:4px">${esc(plan)}</span></div>
            <div class="muted mono" style="font-size:11.5px;margin-top:2px">${desc}</div>
          </div>
          <div style="display:flex;gap:6px;flex-shrink:0">
            ${activeTok ? `<button class="btn primary sm" type="button" onclick="desktopApplyAccountRelay()">一键启用 Cloud</button>` : ''}
            <button class="btn sm" type="button" onclick="openDesktopAccountModal()">管理账号</button>
          </div>
        </div>`;
      return;
    }
    box.innerHTML = `
      <div class="wb-acct-strip">
        <div style="min-width:0;flex:1">
          <div style="font-size:13px;font-weight:600">登录 MeshDesk 账号 · 自动同步 MeshDesk Cloud 加密云直连</div>
          <div class="muted" style="font-size:12px;margin-top:2px">同 Wi-Fi 局域网与 MeshDesk Private 私有自建节点可免登录免费使用</div>
        </div>
        <button class="btn primary sm" type="button" onclick="openDesktopAccountModal()">登录 / 注册</button>
      </div>`;
  }

  function renderAccountModal() {
    const body = document.getElementById('accountModalBody');
    if (!body) return;
    if (acctState.loggedIn && acctState.user) {
      const u = acctState.user;
      const tokens = Array.isArray(acctState.tokens) ? acctState.tokens : [];
      const activeTok = tokens.find(t => t.status === 'active');
      const plan = String(u.plan || 'free').toUpperCase();
      const tokText = activeTok
        ? `有效凭证 ···${esc(activeTok.tokenTail || '')} · 到期 ${esc(String(activeTok.expiresAt || '').slice(0, 10))}`
        : '当前账号暂无有效官方加密云直连凭证';
      body.innerHTML = `
        <div class="wb-acct-hd">
          <img src="/local/ui/brand-studio.svg" alt="" width="44" height="44" style="border-radius:11px;flex-shrink:0" />
          <div style="min-width:0;flex:1">
            <div style="font-size:15px;font-weight:700;overflow:hidden;text-overflow:ellipsis">${esc(u.email)}</div>
            <div class="muted" style="font-size:12px;margin-top:2px">MeshDesk Studio · <span class="badge">${esc(plan)}</span></div>
          </div>
          <button class="task-close" onclick="closeDesktopAccountModal()" aria-label="关闭">×</button>
        </div>
        <div class="wb-acct-card mono">${tokText}</div>
        ${activeTok ? `<button class="btn primary" style="width:100%;margin-bottom:10px" type="button" onclick="desktopApplyAccountRelay()">一键同步并启用 MeshDesk Cloud</button>` : ''}
        <div style="display:flex;gap:8px;margin-bottom:14px">
          <input id="deskRedeemIn" class="mono" style="flex:1;min-width:0" placeholder="输入体验码 / 卡密（MDK-XXXX-XXXX）" />
          <button class="btn sm" type="button" onclick="desktopAccountRedeem()">兑换</button>
        </div>
        <div class="wb-acct-foot">
          <button class="link-btn" type="button" onclick="openAgentHomepage('https://account.meshdeskai.com')">打开网页用户中心 ↗</button>
          <button class="btn danger sm" type="button" onclick="desktopAccountLogout()">退出登录</button>
        </div>`;
      return;
    }
    const needOtp = acctMode !== 'login';
    const title = isWelcomePrompt ? '欢迎使用 MeshDesk Studio' : (acctMode === 'register' ? '创建 MeshDesk 账号' : acctMode === 'reset' ? '重置账号密码' : '登录 MeshDesk 账号');
    const btnLbl = acctMode === 'register' ? '创建账号并登录' : acctMode === 'reset' ? '重置密码并登录' : '登录';
    body.innerHTML = `
      <div class="wb-acct-hero">
        <button class="task-close wb-acct-x" onclick="skipDesktopAccountModal()" aria-label="关闭">×</button>
        <img src="/local/ui/brand-studio.svg" alt="MeshDesk Studio" width="56" height="56" style="border-radius:14px;box-shadow:0 8px 20px rgba(0,0,0,.18)" />
        <h3>${title}</h3>
        <p class="muted">登录后自动同步 MeshDesk Cloud 加密云直连与多端设备</p>
      </div>
      <div class="wb-acct-tabs">
        <button type="button" class="${acctMode==='login'?'active':''}" onclick="setDesktopAcctMode('login')">登录</button>
        <button type="button" class="${acctMode==='register'?'active':''}" onclick="setDesktopAcctMode('register')">创建账号</button>
        <button type="button" class="${acctMode==='reset'?'active':''}" onclick="setDesktopAcctMode('reset')">忘记密码</button>
      </div>
      <div style="display:flex;flex-direction:column;gap:10px;margin:12px 0 14px">
        <input id="deskAcctEmail" type="email" placeholder="邮箱地址" />
        ${needOtp ? `<div style="display:flex;gap:8px">
          <input id="deskAcctOtp" class="mono" maxlength="6" style="flex:1" placeholder="6 位邮箱验证码" />
          <button class="btn sm" id="deskBtnSendOtp" type="button" onclick="desktopAccountSendOtp()">${otpCooldown>0?(otpCooldown+'s'):'获取验证码'}</button>
        </div>` : ''}
        <input id="deskAcctPass" type="password" placeholder="${needOtp?'设置密码（至少 8 位）':'输入账号密码'}" onkeydown="if(event.key==='Enter')desktopAccountSubmit()" />
        <button class="btn primary" id="deskBtnAcctSubmit" style="width:100%" type="button" onclick="desktopAccountSubmit()">${btnLbl}</button>
      </div>
      <div class="wb-acct-skip">
        <button class="link-btn" type="button" onclick="skipDesktopAccountModal()">先跳过，仅使用局域网 / 本地模式 →</button>
      </div>`;
  }

  function syncAllAccountUI() {
    renderSidebarAccount();
    renderRelayAccountStrip();
    renderAccountModal();
  }

  async function loadDesktopAccountState(checkFirstLaunch) {
    try {
      acctState = await api('/state');
    } catch (_) {
      acctState = { loggedIn: false, tokens: [], relayUrl: 'https://relay.meshdeskai.com' };
    }
    syncAllAccountUI();
    if (checkFirstLaunch && !acctState.loggedIn && localStorage.getItem('meshdesk_auth_skipped') !== '1') {
      isWelcomePrompt = true;
      window.openDesktopAccountModal(true);
    }
  }

  window.openDesktopAccountModal = function (welcome) {
    isWelcomePrompt = Boolean(welcome);
    renderAccountModal();
    document.getElementById('accountModal')?.classList.add('show');
    setTimeout(() => document.getElementById('deskAcctEmail')?.focus(), 30);
  };

  window.closeDesktopAccountModal = function () {
    document.getElementById('accountModal')?.classList.remove('show');
    isWelcomePrompt = false;
  };

  window.skipDesktopAccountModal = function () {
    localStorage.setItem('meshdesk_auth_skipped', '1');
    window.closeDesktopAccountModal();
  };

  window.setDesktopAcctMode = function (mode) {
    acctMode = mode === 'register' || mode === 'reset' ? mode : 'login';
    renderAccountModal();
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
      localStorage.setItem('meshdesk_auth_skipped', '1');
      await loadDesktopAccountState(false);
      toast('登录成功');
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
      await loadDesktopAccountState(false);
      const tok = res?.token?.token;
      if (tok) {
        await api('/apply-relay', 'POST', { relayUrl: acctState.relayUrl, token: tok });
        if (typeof loadState === 'function') loadState();
        toast('体验码兑换成功，已自动启用 MeshDesk Cloud');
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
      window.closeDesktopAccountModal();
      toast('已同步账号凭证并启用 MeshDesk Cloud');
    } catch (e) {
      toast(e.message || '启用失败');
    }
  };

  window.desktopAccountLogout = async function () {
    await api('/logout', 'POST', {}).catch(() => {});
    await loadDesktopAccountState(false);
    toast('已退出云端账号');
  };

  window.loadDesktopAccountState = loadDesktopAccountState;
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', () => loadDesktopAccountState(true));
  else loadDesktopAccountState(true);
})();
