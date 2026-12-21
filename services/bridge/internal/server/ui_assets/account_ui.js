(function () {
  let acctState = { loggedIn: false, tokens: [], relayUrl: 'https://relay.meshdeskai.com' };
  let acctMode = 'login';
  let isWelcomePrompt = false;
  let otpCooldown = 0;
  let otpTimer = null;
  let acctLoading = null;
  let lastAcctSyncAt = 0;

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

  const USER_IC_SVG = '<svg class="nav-ic" viewBox="0 0 24 24"><path d="M20 21v-2a4 4 0 0 0-4-4H8a4 4 0 0 0-4 4v2"/><circle cx="12" cy="7" r="4"/></svg>';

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
      if (sub) { sub.textContent = plan; sub.classList.add('authed'); }
      btn.title = em + ' · ' + plan + '（点击管理 MeshDesk Cloud 账号）';
    } else {
      if (av) { av.innerHTML = USER_IC_SVG; av.classList.remove('authed'); }
      if (name) name.textContent = '云端账号';
      if (sub) { sub.textContent = '登录'; sub.classList.remove('authed'); }
      btn.title = 'MeshDesk Cloud 外网 5G 加密通道（可选，本机接管官方助手免登录）';
    }
  }

  function getCloudRelayState() {
    const cs = window.__relayCloudState || {};
    return { active: Boolean(cs.active), connected: Boolean(cs.active && cs.connected) };
  }

  function renderRelayAccountStrip() {
    const box = document.getElementById('cloudAccountBox');
    const manualBox = document.getElementById('cloudManualTokenBox');
    if (!box) return;
    if (acctState.loggedIn && acctState.user) {
      const u = acctState.user;
      const tokens = Array.isArray(acctState.tokens) ? acctState.tokens : [];
      const activeTok = tokens.find(t => t.status === 'active');
      const plan = String(u.plan || 'free').toUpperCase();
      const cs = getCloudRelayState();
      if (manualBox) manualBox.style.display = (activeTok && cs.active) ? 'none' : '';
      const desc = activeTok
        ? `有效凭证 ···${esc(activeTok.tokenTail || '')} · 到期 ${esc(String(activeTok.expiresAt || '').slice(0, 10))}`
        : '暂无有效加密云通道凭证，可在账号弹窗中兑换体验码';
      let cloudActionHtml = '';
      if (activeTok) {
        if (cs.connected) {
          cloudActionHtml = `<span class="tag-cur" style="display:inline-flex;align-items:center;gap:5px;padding:4px 10px;font-size:12px">● Cloud 已启用</span>`;
        } else if (cs.active) {
          cloudActionHtml = `<button class="btn sm" type="button" onclick="desktopApplyAccountRelay()">重新同步 Cloud</button>`;
        } else {
          cloudActionHtml = `<button class="btn primary sm" type="button" onclick="desktopApplyAccountRelay()">一键启用 Cloud</button>`;
        }
      }
      box.innerHTML = `
        <div class="wb-acct-strip">
          <div style="min-width:0;flex:1">
            <div style="font-size:13px;font-weight:600">已登录 <span class="mono">${esc(u.email)}</span> <span class="badge" style="margin-left:4px">${esc(plan)}</span></div>
            <div class="muted mono" style="font-size:11.5px;margin-top:2px">${desc}</div>
          </div>
          <div style="display:flex;gap:6px;align-items:center;flex-shrink:0">
            ${cloudActionHtml}
            <button class="btn sm" type="button" onclick="openDesktopAccountModal()">管理账号</button>
          </div>
        </div>`;
      return;
    }
    if (manualBox) manualBox.style.display = '';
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
      const cs = getCloudRelayState();
      const modalCloudBtn = activeTok
        ? (cs.connected
            ? `<button class="btn" style="width:100%;margin-bottom:10px" type="button" onclick="desktopApplyAccountRelay()">● MeshDesk Cloud 已启用（点击重新同步凭证）</button>`
            : `<button class="btn primary" style="width:100%;margin-bottom:10px" type="button" onclick="desktopApplyAccountRelay()">一键同步并启用 MeshDesk Cloud</button>`)
        : '';
      body.innerHTML = `
        <div class="wb-acct-hd">
          <img src="/local/ui/brand-studio.svg?v=md" alt="" width="44" height="44" style="border-radius:11px;flex-shrink:0" />
          <div style="min-width:0;flex:1">
            <div style="font-size:15px;font-weight:700;overflow:hidden;text-overflow:ellipsis">${esc(u.email)}</div>
            <div class="muted" style="font-size:12px;margin-top:2px">MeshDesk Studio · <span class="badge">${esc(plan)}</span></div>
          </div>
          <button class="task-close" onclick="closeDesktopAccountModal()" aria-label="关闭">×</button>
        </div>
        <div class="wb-acct-card mono">${tokText}</div>
        ${modalCloudBtn}
        ${typeof acctState.hostBound === 'boolean' ? `<button class="btn sm" type="button" onclick="desktopHostBinding(this)">${acctState.hostBound ? '从账号解绑此电脑' : '绑定此电脑到账号'}</button>` : ''}
        <div class="wb-acct-redeem">
          <input id="deskRedeemIn" class="mono wb-acct-redeem-in" placeholder="输入体验码 / 卡密（MDK-XXXX-XXXX）" />
          <button class="btn wb-acct-redeem-btn" type="button" onclick="desktopAccountRedeem()">兑换</button>
        </div>
        <div class="wb-acct-foot">
          <button class="link-btn" type="button" onclick="openAgentHomepage('https://account.meshdeskai.com')">打开网页用户中心 ↗</button>
          <div style="display:flex;gap:8px;align-items:center">
            <button class="btn sm" type="button" onclick="refreshDesktopAccountNow()">刷新状态</button>
            <button class="btn danger sm" type="button" onclick="desktopAccountLogout()">退出登录</button>
          </div>
        </div>`;
      return;
    }
    const title = isWelcomePrompt ? '欢迎使用 MeshDesk Studio' : '登录 MeshDesk 账号';
    body.innerHTML = `
      <div class="wb-acct-hero">
        <button class="task-close wb-acct-x" onclick="skipDesktopAccountModal()" aria-label="关闭">×</button>
        <img src="/local/ui/brand-studio.svg?v=md" alt="MeshDesk Studio" width="52" height="52" style="border-radius:13px;box-shadow:0 8px 20px rgba(0,0,0,.18)" />
        <h3>${title}</h3>
        <p class="muted">登录后同步 MeshDesk Cloud 加密云直连与多端设备</p>
      </div>
      <div class="wb-acct-form">
        <input id="deskAcctEmail" class="wb-acct-input" type="email" autocomplete="email" placeholder="邮箱地址" />
        <input id="deskAcctPass" class="wb-acct-input" type="password" autocomplete="current-password" placeholder="输入密码" onkeydown="if(event.key==='Enter')desktopAccountSubmit()" />
        <button class="btn primary wb-acct-submit" id="deskBtnAcctSubmit" type="button" onclick="desktopAccountSubmit()">登录</button>
      </div>
      <div class="wb-acct-foot">
        <div class="wb-acct-links">
          <button class="link-btn" type="button" onclick="openAgentHomepage('https://account.meshdeskai.com/?mode=signup')">注册账号 ↗</button>
          <span class="wb-acct-dot" aria-hidden="true">·</span>
          <button class="link-btn" type="button" onclick="openAgentHomepage('https://account.meshdeskai.com/?mode=reset')">忘记密码 ↗</button>
        </div>
        <button class="link-btn wb-acct-skip-btn" type="button" onclick="skipDesktopAccountModal()">跳过</button>
      </div>`;
  }

  function syncAllAccountUI() {
    renderSidebarAccount();
    renderRelayAccountStrip();
    renderAccountModal();
  }

  function refreshRelayUI() {
    if (typeof loadState === 'function') loadState();
    if (typeof loadRelays === 'function') loadRelays(false);
  }

  async function loadDesktopAccountState(_checkFirstLaunch) {
    if (acctLoading) return acctLoading;
    acctLoading = (async () => {
      try {
        const next = await api('/state');
        if (next && !next.error) {
          acctState = next;
          lastAcctSyncAt = Date.now();
        } else if (!acctState.loggedIn) {
          acctState = next || { loggedIn: false, tokens: [], relayUrl: 'https://relay.meshdeskai.com' };
        }
      } catch (_) {
        if (!acctState.loggedIn) {
          acctState = { loggedIn: false, tokens: [], relayUrl: 'https://relay.meshdeskai.com' };
        }
      } finally {
        acctLoading = null;
      }
      syncAllAccountUI();
      if (acctState.relayAutoSynced) refreshRelayUI();
    })();
    return acctLoading;
  }

  function refreshAccountIfStale(minAgeMs) {
    if (document.hidden || !acctState.loggedIn) return;
    if (Date.now() - lastAcctSyncAt < minAgeMs) return;
    loadDesktopAccountState(false);
  }

  window.desktopHostBinding = async function (button) {
    const bind = !acctState.hostBound;
    if (!bind && !confirm('解绑后此电脑将从账号目录移除。已配对设备仍有访问权限，需在设备列表中单独撤销。')) return;
    button.disabled = true;
    try {
      const next = await api(bind ? '/bind-host' : '/unbind-host', 'POST', {});
      acctState.hostBound = next.hostBound;
      syncAllAccountUI();
      toast(bind ? '已绑定，可在手机主机页扫码授权' : '已从账号解绑');
    } catch (err) { toast(err.message); }
    finally { button.disabled = false; }
  };

  window.refreshDesktopAccountNow = async function () {
    await loadDesktopAccountState(false);
    toast('已同步最新账号与套餐状态');
  };

  window.openDesktopAccountModal = function (welcome) {
    isWelcomePrompt = Boolean(welcome);
    renderAccountModal();
    document.getElementById('accountModal')?.classList.add('show');
    if (acctState.loggedIn) loadDesktopAccountState(false);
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

  async function syncAccountRelay(message, redeemedToken) {
    await loadDesktopAccountState(false);
    if (!acctState.loggedIn) return toast(message + '，暂时无法刷新云端账号');
    if (acctState.relayAutoSynced) return toast(message + '，已更新 MeshDesk Cloud 凭证');
    const tokens = Array.isArray(acctState.tokens) ? acctState.tokens : [];
    const token = tokens.find(t => t.status === 'active' && t.token?.startsWith('mdk1.'))?.token || redeemedToken;
    if (!token) return toast(message);
    try {
      const result = await api('/apply-relay', 'POST', { relayUrl: acctState.relayUrl, token, automatic: true });
      if (!result.applied) return toast(message + '，已保留当前连接设置');
      refreshRelayUI();
      toast(message + '，已启用 MeshDesk Cloud');
    } catch (e) {
      toast(message + '，云中继启用失败，' + e.message);
    }
  }

  window.desktopAccountSubmit = async function () {
    const email = (document.getElementById('deskAcctEmail')?.value || '').trim();
    const password = document.getElementById('deskAcctPass')?.value || '';
    if (!email || !password) { toast('请填写邮箱与密码'); return; }
    const btn = document.getElementById('deskBtnAcctSubmit');
    if (btn) btn.disabled = true;
    try {
      await api('/login', 'POST', { email, password });
      localStorage.setItem('meshdesk_auth_skipped', '1');
      await syncAccountRelay('登录成功');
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
      await syncAccountRelay('体验码兑换成功', res?.token?.token);
    } catch (e) {
      toast(e.message || '兑换失败');
    }
  };

  window.desktopApplyAccountRelay = async function () {
    try {
      await api('/apply-relay', 'POST', { relayUrl: acctState.relayUrl });
      refreshRelayUI();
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

  window.syncDesktopAccountUI = syncAllAccountUI;
  window.loadDesktopAccountState = loadDesktopAccountState;
  window.addEventListener('focus', () => refreshAccountIfStale(10000));
  document.addEventListener('visibilitychange', () => { if (!document.hidden) refreshAccountIfStale(10000); });
  document.addEventListener('click', (e) => {
    if (e.target.closest('[data-view="relay"]')) refreshAccountIfStale(5000);
  });
  setInterval(() => refreshAccountIfStale(55000), 60000);
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', () => loadDesktopAccountState(true));
  else loadDesktopAccountState(true);
})();
