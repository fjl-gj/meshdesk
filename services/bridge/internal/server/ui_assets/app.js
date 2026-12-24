(function initLocalSessionAuth() {
  const meta = document.querySelector('meta[name="meshdesk-local-token"]');
  const tok = meta ? (meta.getAttribute('content') || '').trim() : '';
  window.__meshdeskLocalToken = tok;
  window.__meshdeskStreamBase = '';
  const isStreamPath = (p) =>
    p === '/local/terminal/exec' ||
    p === '/local/providers/install' ||
    /^\/local\/sessions\/[^/?#]+\/(messages|steer)$/.test(p);

  window.meshdeskStreamURL = function (path) {
    const base = window.__meshdeskStreamBase || '';
    const t = window.__meshdeskLocalToken || '';
    if (!t) return base + path;
    const sep = path.includes('?') ? '&' : '?';
    return base + path + sep + 'token=' + encodeURIComponent(t);
  };

  if (typeof window.fetch !== 'function') return;
  const origFetch = window.fetch.bind(window);
  window.fetch = function (input, init) {
    const urlStr = typeof input === 'string' ? input : (input && input.url ? input.url : '');
    const isLocalRel = urlStr.startsWith('/local/');
    const isLocalAbs = urlStr.startsWith(window.location.origin + '/local/') ||
      (window.__meshdeskStreamBase && urlStr.startsWith(window.__meshdeskStreamBase + '/local/'));
    if (!isLocalRel && !isLocalAbs) return origFetch(input, init);
    const nextInit = Object.assign({ cache: 'no-store' }, init || {});
    if (!nextInit.cache) nextInit.cache = 'no-store';
    const hdrs = new Headers(nextInit.headers || (typeof input !== 'string' && input && input.headers ? input.headers : undefined));
    const curTok = window.__meshdeskLocalToken || '';
    if (curTok && !hdrs.has('X-MeshDesk-Local-Token')) hdrs.set('X-MeshDesk-Local-Token', curTok);
    nextInit.headers = hdrs;
    let target = input;
    if (typeof input === 'string' && isLocalRel && window.__meshdeskStreamBase && curTok && isStreamPath(input.split('?')[0])) {
      target = window.__meshdeskStreamBase + input;
    }
    return origFetch(target, nextInit);
  };
})();

let curUri = '';
let curMode = 'relay';
let expireMs = 0;

function toast(msg) {
  const el = document.getElementById('toast');
  el.textContent = msg;
  el.classList.add('show');
  clearTimeout(window._toastTimer);
  window._toastTimer = setTimeout(() => el.classList.remove('show'), 2600);
}
window.showToast = toast;

function esc(s) {
  return String(s || '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}

function agentDisplayName(id) {
  const k = (id || '').toLowerCase();
  if (k === 'antigravity') return 'Antigravity';
  if (k === 'codex') return 'Codex';
  if (k === 'dsh' || k === 'deepseek') return 'DeepSeek';
  if (k === 'workbuddy') return 'WorkBuddy';
  if (k === 'claude') return 'Claude';
  if (k === 'opencode') return 'OpenCode';
  return id || 'ACP';
}

function agentLogoSvg(id, size = 26) {
  const k = (id || '').toLowerCase();
  const icon = Math.max(14, Math.round(size * 0.68));
  const rad = Math.max(6, Math.round(size * 0.28));
  const map = {
    antigravity: ['antigravity.svg', false],
    codex: ['openai.svg', true],
    claude: ['claude.svg', false],
    dsh: ['deepseek.svg', false],
    deepseek: ['deepseek.svg', false],
    opencode: ['opencode.svg', true],
    workbuddy: ['workbuddy.svg', false],
  };
  const hit = map[k];
  if (hit) {
    const [file, isMono] = hit;
    return `<span class="agent-logo" style="width:${size}px;height:${size}px;border-radius:${rad}px"><img class="${isMono ? 'brand-mono' : ''}" src="/local/ui/brands/${file}" alt="" width="${icon}" height="${icon}" /></span>`;
  }
  return `<span class="agent-logo" style="width:${size}px;height:${size}px;border-radius:${rad}px;color:var(--accent)"><svg width="${icon}" height="${icon}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><circle cx="7" cy="12" r="3"/><circle cx="17" cy="12" r="3"/><line x1="10" y1="12" x2="14" y2="12"/></svg></span>`;
}
window.agentLogoSvg = agentLogoSvg;
window.agentDisplayName = agentDisplayName;

let __returnTab = 'agents';
function switchTab(tab) {
  const tabs = ['sessions', 'agents', 'conn', 'relay', 'settings'];
  if (!tabs.includes(tab)) tab = 'agents';
  const curActive = tabs.find(t => document.getElementById('panel-' + t)?.classList.contains('active'));
  if (tab === 'settings' && curActive && curActive !== 'settings') {
    __returnTab = curActive;
  }
  tabs.forEach(t => {
    const nav = document.getElementById('nav-' + t);
    const pnl = document.getElementById('panel-' + t);
    if (nav) nav.classList.toggle('active', t === tab);
    if (pnl) pnl.classList.toggle('active', t === tab);
  });
  const mainSide = document.getElementById('sideMainNav');
  const setSide = document.getElementById('sideSettingsNav');
  if (mainSide && setSide) {
    mainSide.style.display = tab === 'settings' ? 'none' : 'flex';
    setSide.style.display = tab === 'settings' ? 'flex' : 'none';
  }
  localStorage.setItem('meshdesk_ui_tab', tab);
  if (tab === 'conn') {
    loadDevicesFast();
    loadState(false);
    if (typeof loadWeixinStatus === 'function') loadWeixinStatus();
    window.loadTelegramStatus?.();
  }
  if (tab === 'relay') loadRelays(true);
  if (tab === 'settings') syncSettingsPane();
  if (tab === 'sessions' && typeof window.onDesktopSessionsTabActive === 'function') {
    window.onDesktopSessionsTabActive();
  }
}

function exitSettings() {
  switchTab(__returnTab && __returnTab !== 'settings' ? __returnTab : 'agents');
}

function switchSettingsSubTab(tab) {
  if (tab === 'dirs' || tab === 'network' || tab === 'api') tab = 'service';
  const tabs = ['general', 'appearance', 'service'];
  if (!tabs.includes(tab)) tab = 'general';
  tabs.forEach(k => {
    document.getElementById('setSubTab-' + k)?.classList.toggle('active', k === tab);
    document.getElementById('setPane-' + k)?.classList.toggle('active', k === tab);
  });
}

let _pairPollTimer = null;
let _pairBaseIds = null;
function stopPairPoll() {
  if (_pairPollTimer) { clearInterval(_pairPollTimer); _pairPollTimer = null; }
  _pairBaseIds = null;
}
function openPairModal() {
  const m = document.getElementById('pairModal');
  if (m) m.classList.add('show');
  if (!curUri || Date.now() >= expireMs - 5000) {
    refreshPair();
  }
  stopPairPoll();
  _pairBaseIds = new Set((window.__lastDevices || []).map(d => d.id));
  _pairPollTimer = setInterval(async () => {
    const pm = document.getElementById('pairModal');
    if (!pm || !pm.classList.contains('show')) { stopPairPoll(); return; }
    const devs = await loadDevicesFast();
    if (!devs || !_pairBaseIds) return;
    const added = devs.find(d => d && d.id && !_pairBaseIds.has(d.id));
    if (added) {
      closePairModal();
      toast('已绑定新设备' + (added.name ? '：' + added.name : ''));
      loadState(false);
    }
  }, 2000);
}
function closePairModal() {
  stopPairPoll();
  const m = document.getElementById('pairModal');
  if (m) m.classList.remove('show');
}
window.loadState = loadState;
window.loadDevicesFast = loadDevicesFast;
window.closePairModal = closePairModal;

function syncModeButtons(hasRelay) {
  const rb = document.getElementById('mode-relay');
  const lb = document.getElementById('mode-lan');
  if (!rb || !lb) return;
  rb.disabled = !hasRelay;
  rb.classList.toggle('active', curMode === 'relay' && hasRelay);
  lb.classList.toggle('active', curMode === 'lan' || !hasRelay);
}

async function loadState(notify = false, forceRefresh = false) {
  let s;
  try {
    const res = await fetch('/local/state' + (forceRefresh ? '?refresh=1' : ''));
    if (!res.ok) throw new Error('HTTP ' + res.status);
    s = await res.json();
  } catch (e) {
    if (notify) toast('刷新失败：' + (e.message || '连接断开'));
    return;
  }
  curUri = s.pairUri || '';
  curMode = s.pairMode || (s.relayUrl ? 'relay' : 'lan');
  expireMs = s.expiresUnixMs || (Date.now() + 120000);
  syncModeButtons(Boolean(s.relayUrl));

  const ver = String(s.version || '').split('-')[0];
  window.__listenPort = s.listenPort || 7890;
  document.getElementById('metaVer').textContent = ver ? 'v' + ver : '';
  const hostEl = document.getElementById('metaHost');
  const devName = s.deviceName || 'localhost';
  const portTxt = s.listenPort ? `:${s.listenPort}` : '';
  hostEl.dataset.device = devName;
  hostEl.title = `${devName} ${portTxt}`.trim();
  hostEl.innerHTML = `<i class="dot ok"></i><span class="side-host-name">${esc(devName)}</span><span class="side-host-port">${esc(portTxt)}</span>`;
  const portInput = document.getElementById('settingsPortInput');
  if (portInput && document.activeElement !== portInput) portInput.value = String(window.__listenPort);
  const noticeEl = document.getElementById('portNoticeBanner');
  if (noticeEl) {
    if (s.portNotice) {
      noticeEl.style.display = 'block';
      noticeEl.textContent = '⚠️ ' + s.portNotice + '（可在右上角「设置」中固定自定义端口）';
    } else {
      noticeEl.style.display = 'none';
    }
  }
  const devCnt = (s.devices || []).length;
  document.getElementById('kpiDev').textContent = devCnt;
  const railDev = document.getElementById('railDevCount');
  if (railDev) railDev.textContent = `${devCnt} 台`;
  const railConn = document.getElementById('railConnMode');
  if (railConn) railConn.textContent = s.relayUrl ? '云端中继' : '局域网直连';
  const dirs = s.allowedDirs || [];
  const railDir = document.getElementById('railDirSummary');
  if (railDir) {
    if (!dirs.length) railDir.textContent = '尚未授权目录';
    else if (dirs.length === 1) railDir.textContent = dirs[0].split(/[\\/]/).filter(Boolean).pop() || dirs[0];
    else railDir.textContent = `已授权 ${dirs.length} 个项目目录`;
  }
  const qrTok = window.__meshdeskLocalToken ? '&token=' + encodeURIComponent(window.__meshdeskLocalToken) : '';
  document.getElementById('qrImg').src = '/local/qr.png?t=' + Date.now() + qrTok;

  const agyCnt = s.agySessionCount || 0;
  const cdxCnt = s.codexSessionCount || 0;
  const sessCounts = s.sessionCounts || { antigravity: agyCnt, codex: cdxCnt };
  window.__gatewayKey = s.gatewayKey || '';
  window.__lastProviders = s.providers || [];
  window.__lastAllowedDirs = s.allowedDirs || [];
  window.__lastSessionCounts = sessCounts;
  window.__lastProjectCounts = s.projectCounts || {};
  window.__lastAgyCount = agyCnt;
  if (typeof window.renderProvidersList === 'function') window.renderProvidersList();
  if (typeof window.loadAgentEnv === 'function') window.loadAgentEnv(forceRefresh);
  if (typeof window.renderDownloadsDirHint === 'function') window.renderDownloadsDirHint(s.autoSessionDirs?.length ? [] : s.allowedDirs || []);
  const gwEl = document.getElementById('localGatewayUrl');
  if (gwEl) gwEl.textContent = `http://127.0.0.1:${window.__listenPort || 7890}/local/v1`;

  renderSessionAccess(s.sessionAccess || 'manual');
  renderProjectAccess(dirs,s.projectAccess || {});
  window.__autoSessionDirs = new Set(s.autoSessionDirs || []);
  window.__projectAccess = {...s.projectAccess};
  for (const dir of window.__autoSessionDirs) window.__projectAccess[dir] = s.sessionAccess;
  window.__lastAllowedDirs = dirs.filter(dir => ['control','chat'].includes(s.projectAccess?.[dir] || 'control')).concat([...window.__autoSessionDirs]);

  applyDevicesState(s.devices || [], s.adbDevices || []);

  if (notify) toast('已刷新');
}

function applyDevicesState(devs, adbs) {
  const list = Array.isArray(devs) ? devs : [];
  const adbList = Array.isArray(adbs) ? adbs : [];
  const kpiDev = document.getElementById('kpiDev');
  if (kpiDev) kpiDev.textContent = list.length;
  const railDev = document.getElementById('railDevCount');
  if (railDev) railDev.textContent = `${list.length} 台`;
  window.__lastDevices = list;
  renderBoundDevices();

  const usbSvg = '<svg viewBox="0 0 24 24"><circle cx="10" cy="7" r="1.5"/><circle cx="4" cy="20" r="1.5"/><path d="M4.7 19.3 19 5m2-2-3 1 2 2Z"/><path d="M9.26 7.68 5 12l2 5"/><path d="m10 14 5 2 3.5-3.5"/><path d="m18 12 1-1 1 1-1 1Z"/></svg>';
  const adbBox = document.getElementById('adbBox');
  if (adbBox) {
    adbBox.style.display = adbList.length ? 'block' : 'none';
    const kpiAdb = document.getElementById('kpiAdb');
    if (kpiAdb) kpiAdb.textContent = adbList.length;
    const adbEl = document.getElementById('adbList');
    if (adbEl) {
      adbEl.innerHTML = adbList.map(a => {
        const kv = [];
        if (a.model) kv.push(['型号', a.model]);
        if (a.device) kv.push(['代号', a.device]);
        if (a.product) kv.push(['产品', a.product]);
        const ok = a.state === 'device';
        return `
          <div class="dev-row">
            <div class="dev-avatar">
              ${usbSvg}
              ${ok ? '<span class="dev-online"></span>' : ''}
            </div>
            <div class="dev-body">
              <div class="dev-head">
                <span class="dev-name mono">${esc(a.serial)}</span>
              </div>
              <div class="dev-sub mono">
                ${kv.length ? kv.map(([k, v]) => `<span class="dev-kv">${esc(k)} <b>${esc(v)}</b></span>`).join('') : `<span class="dev-kv">${esc(a.state)}</span>`}
              </div>
            </div>
            <div class="dev-actions">
              <span class="dev-badge mono ${ok ? 'ok' : ''}">${esc(a.state)}</span>
            </div>
          </div>`;
      }).join('');
    }
  }
}

async function loadDevicesFast() {
  try {
    const res = await fetch('/local/devices', { cache: 'no-store' });
    if (!res.ok) return null;
    const data = await res.json();
    const devs = data.devices || [];
    applyDevicesState(devs, data.adbDevices || []);
    return devs;
  } catch (_) {
    return null;
  }
}

async function setPairMode(mode) {
  curMode = mode;
  await fetch('/local/pair/refresh', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ mode }),
  });
  await loadState();
  toast(mode === 'lan' ? '已切换为局域网直连配对码' : '已切换为云端中继配对码');
}

async function refreshPair() {
  await fetch('/local/pair/refresh', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ mode: curMode }),
  });
  await loadState();
  toast('配对码已刷新');
}

let relayItems = [];
let activeRelayId = '';
const relayProbes = {};

function isOfficialCloudRelay(it) {
  if (!it) return false;
  const u = String(it.url || '').toLowerCase();
  const n = String(it.name || '').trim().toLowerCase();
  return u.includes('relay.meshdeskai.com') || n === 'meshdesk cloud';
}

async function loadRelays(autoProbe = false) {
  const r = await (await fetch('/local/relays')).json();
  activeRelayId = r.activeId || '';
  relayItems = r.items || [];
  const tun = r.tunnel || {};
  const activeItem = relayItems.find(it => it.id === activeRelayId);
  window.__relayCloudState = {
    active: Boolean(activeItem && isOfficialCloudRelay(activeItem)),
    connected: Boolean(tun.connected),
    lastError: tun.lastError || '',
    relayUrl: activeItem?.url || '',
  };
  const tEl = document.getElementById('relayTunnelText');
  if (tEl) {
    if (!activeRelayId) tEl.textContent = '纯局域网模式';
    else if (tun.connected) tEl.textContent = '当前隧道已连接';
    else tEl.textContent = tun.lastError ? `隧道异常: ${tun.lastError}` : '隧道连接中...';
  }
  renderRelays();
  if (typeof window.syncDesktopAccountUI === 'function') window.syncDesktopAccountUI();
  if (autoProbe && relayItems.length) probeAllRelays(false);
}

function renderRelays() {
  const el = document.getElementById('relayList');
  if (!el) return;
  if (!relayItems.length) {
    el.innerHTML = '<div class="empty">暂无云端中继，点击右上角「新增中继」添加（不添加则使用纯局域网模式）</div>';
    return;
  }
  el.innerHTML = relayItems.map(it => {
    const cur = it.id === activeRelayId;
    const pr = relayProbes[it.id];
    let dot = '', diagHtml = '<span class="muted">未测速</span>';
    if (pr) {
      const cls = pr.ok ? (pr.code === 'ok' ? 'diag-ok' : 'diag-warn') : 'diag-err';
      dot = pr.ok ? (pr.code === 'ok' ? 'ok' : 'warn') : '';
      const ms = pr.latencyMs != null ? `${pr.latencyMs}ms · ` : '';
      const ver = pr.version ? `v${pr.version} · ` : '';
      const nds = (pr.nodes || []).map(n => n.id).join(', ');
      const ndStr = nds ? ` · 节点: ${esc(nds)}` : '';
      diagHtml = `<span class="${cls}">${ms}${ver}${esc(pr.diagnosis || '')}${ndStr}</span>`;
    }
    const official = isOfficialCloudRelay(it);
    const hasVer = pr && pr.version;
    const updDisabled = pr && pr.remoteUpdateEnabled === false;
    const rCmp = hasVer && relayLatestVer ? cmpVer(relayLatestVer, pr.version) : 0;
    const updBtn = official
      ? ''
      : (updDisabled
          ? '<button class="btn sm" disabled title="服务端已启用 RELAY_DISABLE_UPDATE=1">禁升级</button>'
          : (rCmp > 0
              ? `<button class="btn primary sm" onclick="updateRelay('${esc(it.id)}')">升级 ${esc(relayLatestVer)}</button>`
              : (rCmp < 0
                  ? `<button class="btn sm" onclick="updateRelay('${esc(it.id)}')">回退 ${esc(relayLatestVer)}</button>`
                  : '<button class="btn sm" disabled>已是最新</button>')));
    const sshBtn = official ? '' : `<button class="btn sm" onclick="openRelaySshPanel('${esc(it.id)}')">SSH 运维</button>`;
    return `
      <div class="row relay-row">
        <div class="relay-top">
          <div class="row-main">
            <span class="dot ${dot}"></span>
            <span class="row-title">${esc(it.name)}</span>
            ${cur ? '<span class="tag-cur">当前</span>' : ''}
          </div>
          <div class="actions">
            ${cur
              ? '<button class="btn sm" onclick="activateRelay(\'\')">断开</button>'
              : `<button class="btn primary sm" onclick="activateRelay('${esc(it.id)}')">启用</button>`}
            ${updBtn}
            ${sshBtn}
            <button class="btn sm" onclick="probeRelay('${esc(it.id)}', true)">测速</button>
            <button class="btn sm" onclick="openRelayForm('${esc(it.id)}')">编辑</button>
            <button class="btn danger sm" onclick="deleteRelay('${esc(it.id)}')">删除</button>
          </div>
        </div>
        <div class="relay-sub mono">
          <span>${esc(it.url)}${it.nodeId ? ' · 节点名: ' + esc(it.nodeId) : ''}</span>
          <span>${diagHtml}</span>
        </div>
      </div>`;
  }).join('');
}

async function probeRelay(id, notify = false) {
  relayProbes[id] = { ok: true, code: 'checking', diagnosis: '测速中...' };
  renderRelays();
  const r = await (await fetch('/local/relays/probe', {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ id }),
  })).json();
  relayProbes[id] = r;
  renderRelays();
  if (notify) toast(r.diagnosis || (r.ok ? '连接正常' : '连接异常'));
}

async function probeAllRelays(notify = true) {
  await Promise.all(relayItems.map(it => probeRelay(it.id, false)));
  if (notify) toast('全部中继测速完成');
}

async function activateRelay(id) {
  await fetch('/local/relays/activate', {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ id }),
  });
  toast(id ? '已切换中继并热重连' : '已断开中继，切回局域网模式');
  setTimeout(() => { loadState(); loadRelays(true); }, 900);
}

async function deleteRelay(id) {
  await fetch('/local/relays', {
    method: 'DELETE', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ id }),
  });
  delete relayProbes[id];
  toast('已删除中继');
  await loadState();
  await loadRelays(false);
}

function openRelayForm(id = '') {
  const it = relayItems.find(x => x.id === id);
  document.getElementById('relayFormBox').style.display = 'block';
  document.getElementById('relayFormTitle').textContent = it ? '编辑中继' : '新增中继';
  document.getElementById('relayEditId').value = it ? it.id : '';
  document.getElementById('relayNameInput').value = it ? it.name : '';
  document.getElementById('relayUrlInput').value = it ? it.url : '';
  document.getElementById('relaySecretInput').value = '';
  document.getElementById('relayNodeInput').value = it ? (it.nodeId || '') : (document.getElementById('metaHost').dataset.device || '').toLowerCase();
  document.getElementById('relaySshHostInput').value = it ? (it.sshHost || '') : '';
  document.getElementById('relaySshUserInput').value = it ? (it.sshUser || '') : '';
  document.getElementById('relaySshPortInput').value = it && it.sshPort ? String(it.sshPort) : '';
  document.getElementById('relaySshKeyInput').value = it ? (it.sshKeyPath || '') : '';
  document.getElementById('relayProbeDiag').textContent = '';
}

function closeRelayForm() {
  document.getElementById('relayFormBox').style.display = 'none';
}

async function testRelayForm() {
  const diag = document.getElementById('relayProbeDiag');
  diag.className = 'muted mono';
  diag.textContent = '正在握手诊断...';
  const r = await (await fetch('/local/relays/probe', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      id: document.getElementById('relayEditId').value.trim(),
      url: document.getElementById('relayUrlInput').value.trim(),
      secret: document.getElementById('relaySecretInput').value.trim(),
    }),
  })).json();
  diag.className = 'mono ' + (r.ok ? (r.code === 'ok' ? 'diag-ok' : 'diag-warn') : 'diag-err');
  diag.textContent = `${r.latencyMs != null ? r.latencyMs + 'ms · ' : ''}${r.diagnosis || ''}`;
}

async function saveRelayForm() {
  const secretVal = document.getElementById('relaySecretInput').value.trim();
  let urlVal = document.getElementById('relayUrlInput').value.trim();
  let nameVal = document.getElementById('relayNameInput').value.trim();
  if (!urlVal && secretVal.startsWith('mdk1.')) {
    urlVal = 'https://relay.meshdeskai.com';
    document.getElementById('relayUrlInput').value = urlVal;
    if (!nameVal) {
      nameVal = 'MeshDesk Cloud';
      document.getElementById('relayNameInput').value = nameVal;
    }
  }
  const res = await fetch('/local/relays', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      id: document.getElementById('relayEditId').value.trim(),
      name: nameVal,
      url: urlVal,
      secret: secretVal,
      nodeId: document.getElementById('relayNodeInput').value.trim(),
      sshHost: document.getElementById('relaySshHostInput').value.trim(),
      sshUser: document.getElementById('relaySshUserInput').value.trim(),
      sshPort: parseInt(document.getElementById('relaySshPortInput').value.trim(), 10) || 0,
      sshKeyPath: document.getElementById('relaySshKeyInput').value.trim(),
    }),
  });
  const r = await res.json();
  if (!res.ok) return toast(r.error || '保存失败');
  closeRelayForm();
  toast('已保存中继');
  await loadRelays(true);
}

async function activateCloudRelayToken() {
  const url = (document.getElementById('cloudRelayUrlInput')?.value || '').trim() || 'https://relay.meshdeskai.com';
  const token = (document.getElementById('cloudRelayTokenInput')?.value || '').trim();
  const diag = document.getElementById('cloudTokenDiag');
  if (!token || !token.startsWith('mdk1.')) {
    toast('请粘贴有效的 mdk1. 开头官方中继凭证');
    return;
  }
  if (diag) {
    diag.className = 'muted mono';
    diag.textContent = '正在校验官方凭证...';
  }
  const probe = await (await fetch('/local/relays/probe', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ url, secret: token }),
  })).json();
  if (!probe.ok) {
    if (diag) {
      diag.className = 'mono diag-err';
      diag.textContent = probe.diagnosis || '官方凭证校验失败';
    }
    return toast(probe.diagnosis || '官方凭证校验失败');
  }
  const nodeId = (document.getElementById('metaHost')?.dataset?.device || 'meshdesk').toLowerCase().replace(/[^a-z0-9_-]/g, '');
  const saveResp = await fetch('/local/account/apply-relay', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ relayUrl: url, token, nodeId: nodeId || 'host' }),
  });
  const saved = await saveResp.json();
  if (!saveResp.ok || !saved.applied) {
    return toast(saved.error || '启用官方中继失败');
  }
  if (diag) {
    diag.className = 'mono diag-ok';
    diag.textContent = probe.diagnosis || '官方云中继已启用';
  }
  document.getElementById('cloudRelayTokenInput').value = '';
  toast('MeshDesk Cloud 官方中继已启用，现在可直接扫码 5G 连接');
  setTimeout(() => { loadState(); loadRelays(true); }, 900);
}

function copyRelayInstall() {
  const cmd = 'curl -fSL "https://gh-proxy.org/https://github.com/fjl-gj/meshdesk/releases/latest/download/install-relay-ubuntu.sh" -o /tmp/install-relay-ubuntu.sh && sudo GH_PROXY="https://gh-proxy.org/" FORCE_UPDATE=1 bash /tmp/install-relay-ubuntu.sh 9443';
  navigator.clipboard.writeText(cmd);
  toast('已复制 Ubuntu 中继一键安装命令');
}

function copyUri() {
  if (!curUri) return;
  navigator.clipboard.writeText(curUri);
  toast('已复制配对链接');
}

function copyInstallAgy() {
  navigator.clipboard.writeText('irm https://antigravity.google/cli/install.ps1 | iex');
  toast('已复制安装命令');
}

function renderSessionAccess(mode) {
  const field = document.getElementById('sessionAccess');
  if (!field || field.dataset.busy) return;
  field.disabled = false;
  field.value = mode;
  field.onchange = async () => {
    const next = field.value;
    const t = (zh,en) => window.t ? window.t(zh,en) : zh;
    if (next === 'control' && !confirm(t('已配对设备和直连账号将能修改已发现项目的代码。手动限制仍有效，确认开启？',
      'Paired devices and linked accounts will be able to edit discovered projects. Manual restrictions remain. Enable control?'))) {
      field.value = mode;
      return;
    }
    field.disabled = true;
    field.dataset.busy = '1';
    try {
      const result = await fetch('/local/session-access', {method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({mode:next})});
      if (!result.ok || (await result.json()).mode !== next) throw new Error();
      mode = next;
      toast(t('会话项目权限已更新','Session project access updated'));
      window.loadTelegramStatus?.();
    } catch {
      toast(t('修改未确认，请刷新核对','Change unconfirmed. Refresh to verify.'));
    } finally {
      delete field.dataset.busy;
      renderSessionAccess(mode);
      loadState();
    }
  };
}

function renderProjectAccess(dirs, levels) {
  const list = document.getElementById('dirList');
  list.replaceChildren();
  for (const dir of dirs) {
    const row = document.createElement('div');
    row.className = 'row access-row';
    const path = document.createElement('span');
    path.className = 'path mono';
    path.textContent = dir;
    const select = document.createElement('select');
    select.setAttribute('aria-label', dir + ' 项目权限');
    const labels = {hidden:'不可见', view:'仅查看', chat:'可对话', control:'完全控制'};
    for (const [key,label] of Object.entries(labels)) select.add(new Option(label,key));
    const previous = levels[dir] || 'control';
    select.value = previous;
    select.onchange = async () => {
      const access = select.value;
      if (['hidden','view'].includes(access) && ['chat','control'].includes(previous)
          && !confirm('将停止此项目的运行任务并清空排队消息，确认修改？')) {
        select.value = previous;
        return;
      }
      select.disabled = true;
      try {
        const r = await fetch('/local/project-access',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({dir,access})});
        const data = await r.json();
        if (!r.ok || !data.ok) throw new Error(data.error || '权限更新失败');
        toast('项目权限已更新');
        await loadState();
      } catch(e) {select.value = previous; toast(e.message);}
      finally {select.disabled = false;}
    };
    const remove = document.createElement('button');
    remove.className = 'btn danger sm';
    remove.textContent = '移除';
    remove.onclick = () => {
      if (confirm('确认移除该目录？若父目录已授权，将继承父目录权限。')) removeDir(dir);
    };
    row.append(path,select,remove);
    list.append(row);
  }
}

async function addDir() {
  const input = document.getElementById('dirInput');
  const v = input.value.trim();
  if (!v) return;
  await fetch('/local/allow-dirs', {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ dir: v })
  });
  input.value = '';
  await loadState();
  toast('已添加目录');
}

async function removeDir(dir) {
  const res = await fetch('/local/allow-dirs', {
    method: 'DELETE', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ dir })
  });
  const r = await res.json().catch(() => ({}));
  await loadState();
  toast(r && r.ok === false ? (r.error || '至少需保留一个允许目录') : '已移除目录');
}

async function revokeDev(id, name) {
  const label = name || id;
  if (!confirm(`确定要移除「${label}」吗？移除后需重新扫码配对。`)) return;
  await fetch('/local/devices/revoke', {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ deviceId: id })
  });
  await loadState();
  toast('已移除设备');
}

let latestTag = '';
let bridgeLatestVer = '';
let relayLatestVer = '';
let mobileLatestVer = '';

function cmpVer(a, b) {
  const pa = String(a || '').replace(/^v/i, '').split('-')[0].split('.').map(n => parseInt(n, 10) || 0);
  const pb = String(b || '').replace(/^v/i, '').split('-')[0].split('.').map(n => parseInt(n, 10) || 0);
  for (let i = 0; i < 3; i++) {
    const va = pa[i] || 0, vb = pb[i] || 0;
    if (va !== vb) return va > vb ? 1 : -1;
  }
  return 0;
}

function openUpdateModal() {
  document.getElementById('updateModal').classList.add('show');
  checkUpdate(false);
}

function closeUpdateModal() {
  document.getElementById('updateModal').classList.remove('show');
}

async function checkUpdate(notify = false) {
  const el = document.getElementById('updMeta');
  const deskEl = document.getElementById('updDeskVer');
  const mobEl = document.getElementById('updMobileVer');
  const deskBtn = document.getElementById('btnUpdBridge');
  if (el) el.textContent = '检查中...';
  try {
    const qp = encodeURIComponent(currentGhProxy());
    const r = await (await fetch(`/local/update/check?ghProxy=${qp}`)).json();
    if (r.error) throw new Error(r.error);
    latestTag = r.latest || '';
    bridgeLatestVer = r.bridgeLatest || latestTag;
    relayLatestVer = r.relayLatest || latestTag;
    mobileLatestVer = r.mobileLatest || latestTag;
    const cmp = cmpVer(bridgeLatestVer, r.current);
    const deskState = cmp > 0 ? '（可更新）' : (cmp === 0 ? '（已是最新）' : '（本地超前）');
    if (el) el.textContent = `最新 ${bridgeLatestVer}`;
    if (deskEl) deskEl.textContent = `当前 v${r.current} · 最新 ${bridgeLatestVer}${deskState}`;
    if (mobEl) mobEl.textContent = `最新 ${mobileLatestVer}（可在手机端内直接 OTA 更新）`;
    if (deskBtn) {
      deskBtn.className = cmp > 0 ? 'btn primary sm' : 'btn sm';
      deskBtn.disabled = cmp === 0;
      deskBtn.textContent = cmp > 0 ? '更新 Desk' : (cmp === 0 ? '已是最新' : `回退 ${bridgeLatestVer}`);
    }
    const apkBtn = document.getElementById('btnDownloadApk');
    if (apkBtn) {
      const rawApk = latestTag
        ? `https://github.com/fjl-gj/meshdesk/releases/download/${latestTag}/meshdesk-android-arm64.apk`
        : 'https://github.com/fjl-gj/meshdesk/releases/latest/download/meshdesk-android-arm64.apk';
      apkBtn.href = `${normalizeProxy(currentGhProxy())}${rawApk}`;
    }
    const dot = document.getElementById('updDot');
    if (dot) dot.classList.toggle('show', cmp > 0);
    renderRelays();
    if (notify) toast(cmp > 0 ? `发现 Desk 新版本 ${bridgeLatestVer}` : `Desk 当前已是最新 (v${r.current})`);
  } catch (e) {
    if (el) el.textContent = '检查失败';
    if (notify) toast(e.message || '检查失败');
  }
}

let taskTimer = null;
let taskAutoClose = null;
let taskStart = 0;
let taskHovering = false;
let taskFinalState = '';

if (localStorage.getItem('meshdesk_font') === 'mono' && !localStorage.getItem('meshdesk_font_migrated_v2')) {
  localStorage.setItem('meshdesk_font', 'bundled');
  localStorage.setItem('meshdesk_font_migrated_v2', '1');
}

const uiPrefs = {
  theme: localStorage.getItem('meshdesk_theme') || 'light',
  skin: localStorage.getItem('meshdesk_skin') || 'soft',
  accent: localStorage.getItem('meshdesk_accent') || 'ink',
  scale: localStorage.getItem('meshdesk_scale') || '100',
  motion: localStorage.getItem('meshdesk_motion') || 'subtle',
  font: localStorage.getItem('meshdesk_font') || 'bundled',
  fontCustom: localStorage.getItem('meshdesk_font_custom') || '',
  autoDismiss: localStorage.getItem('meshdesk_auto_dismiss') !== '0',
  desktopNotif: localStorage.getItem('meshdesk_desktop_notif') === '1',
};

let notifList = [];
try { notifList = JSON.parse(localStorage.getItem('meshdesk_notifs') || '[]') || []; } catch (_) {}
let notifUnread = Number(localStorage.getItem('meshdesk_notifs_unread') || '0') || 0;

function formatNowTime() {
  const d = new Date();
  return `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}:${String(d.getSeconds()).padStart(2, '0')}`;
}

function renderNotifs() {
  const dot = document.getElementById('notifDot');
  if (dot) dot.classList.toggle('show', notifUnread > 0);
  const el = document.getElementById('notifList');
  if (!el) return;
  if (!notifList.length) {
    el.innerHTML = '<div class="empty">暂无通知记录</div>';
    return;
  }
  el.innerHTML = notifList.map(n => `
    <div class="notif-item">
      <div class="notif-item-hd">
        <span class="dot ${n.state === 'ok' ? 'ok' : (n.state === 'err' ? 'warn' : '')}"></span>
        <span>${esc(n.title)}</span>
        <span class="muted mono">${esc(n.time)}</span>
      </div>
      <div class="notif-item-msg">${esc(n.msg)}</div>
    </div>`).join('');
}

function pushNotif(state, title, msg) {
  notifList.unshift({ state, title, msg, time: formatNowTime() });
  if (notifList.length > 30) notifList.length = 30;
  notifUnread += 1;
  localStorage.setItem('meshdesk_notifs', JSON.stringify(notifList));
  localStorage.setItem('meshdesk_notifs_unread', String(notifUnread));
  renderNotifs();
  if (uiPrefs.desktopNotif && 'Notification' in window && Notification.permission === 'granted') {
    try { new Notification(`MeshDesk · ${title}`, { body: msg }); } catch (_) {}
  }
}

function toggleNotifPanel(e) {
  if (e) e.stopPropagation();
  const pop = document.getElementById('notifPop');
  if (!pop) return;
  const next = !pop.classList.contains('show');
  pop.classList.toggle('show', next);
  if (next) {
    notifUnread = 0;
    localStorage.setItem('meshdesk_notifs_unread', '0');
    renderNotifs();
  }
}

function clearNotifs() {
  notifList = [];
  notifUnread = 0;
  localStorage.removeItem('meshdesk_notifs');
  localStorage.setItem('meshdesk_notifs_unread', '0');
  renderNotifs();
}

function scheduleTaskAutoClose() {
  if (taskAutoClose) { clearTimeout(taskAutoClose); taskAutoClose = null; }
  if (taskFinalState === 'ok' && uiPrefs.autoDismiss && !taskHovering) {
    taskAutoClose = setTimeout(() => closeTask(), 4000);
  }
}

function showTask(title, msg, pct, state = '') {
  const card = document.getElementById('taskCard');
  card.className = 'task-card show' + (state ? ' ' + state : '');
  document.getElementById('taskTitle').textContent = title;
  document.getElementById('taskMsg').textContent = msg;
  document.getElementById('taskBar').style.width = `${pct}%`;
  taskFinalState = state;
  if (taskAutoClose) { clearTimeout(taskAutoClose); taskAutoClose = null; }
  if (!state && !taskTimer) {
    taskStart = Date.now();
    document.getElementById('taskElapsed').textContent = '0s';
    taskTimer = setInterval(() => {
      const sec = Math.floor((Date.now() - taskStart) / 1000);
      document.getElementById('taskElapsed').textContent = `${sec}s`;
    }, 500);
  } else if (state) {
    if (taskTimer) { clearInterval(taskTimer); taskTimer = null; }
    pushNotif(state, title, msg);
    scheduleTaskAutoClose();
  }
}

function closeTask() {
  if (taskTimer) { clearInterval(taskTimer); taskTimer = null; }
  if (taskAutoClose) { clearTimeout(taskAutoClose); taskAutoClose = null; }
  taskFinalState = '';
  document.getElementById('taskCard').className = 'task-card';
}

function normalizeProxy(p) {
  const s = String(p || '').trim();
  if (!s) return '';
  return s.endsWith('/') ? s : s + '/';
}

function currentGhProxy() {
  const el = document.getElementById('ghProxyInput');
  return el ? el.value.trim() : '';
}

function openExternal(e, url) {
  const a = desktopApi();
  if (a && typeof a.OpenExternalURL === 'function') {
    if (e) e.preventDefault();
    a.OpenExternalURL(url);
    return false;
  }
  return true;
}

async function updateBridge() {
  const btn = document.getElementById('btnUpdBridge');
  const ghProxy = currentGhProxy();
  const prevVer = (document.getElementById('metaVer')?.textContent || '').replace(/^v/i, '').trim();
  btn.disabled = true;
  showTask('更新本机 Bridge', '[1/3] 正在从 GitHub Releases 下载并覆盖新版二进制...', 30);
  try {
    const res = await fetch('/local/update/bridge', {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ ghProxy })
    });
    const r = await res.json();
    if (!res.ok) throw new Error(r.error || '更新失败');
    const targetVer = String(r.version || '').replace(/^v/i, '').trim();
    showTask('更新本机 Bridge', `[2/3] 已覆盖至 ${r.version || '新版'}，正在等待新进程重启就绪...`, 72);
    await new Promise(ok => setTimeout(ok, 1400));
    for (let i = 0; i < 20; i++) {
      await new Promise(ok => setTimeout(ok, 900));
      try {
        const st = await (await fetch('/local/state')).json();
        const gotVer = String(st?.version || '').replace(/^v/i, '').trim();
        if (gotVer && (!targetVer || gotVer === targetVer || gotVer !== prevVer || i >= 4)) {
          showTask('Bridge 更新完成', `[3/3] 新进程已上线 (v${gotVer})，即将刷新页面...`, 100, 'ok');
          setTimeout(() => location.reload(), 900);
          return;
        }
      } catch (_) {}
    }
    location.reload();
  } catch (e) {
    showTask('Bridge 更新失败', e.message || '下载或重启失败', 100, 'err');
    btn.disabled = false;
  }
}

async function updateRelay(id = '') {
  const ghProxy = currentGhProxy();
  showTask('更新云端 Relay', '[1/3] 正在下发升级指令，云端服务器下载中（约 10~30s）...', 28);
  try {
    const res = await fetch('/local/update/relay', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ id, ghProxy }),
    });
    const r = await res.json();
    if (!res.ok) throw new Error(r.error || '更新失败');
    showTask('更新云端 Relay', '[2/3] 云端已覆盖完成，正在等待 systemd 自动重启恢复...', 70);
    for (let i = 0; i < 15; i++) {
      await new Promise(ok => setTimeout(ok, 1200));
      try {
        const pr = await (await fetch('/local/relays/probe', {
          method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ id }),
        })).json();
        if (pr && pr.ok) {
          relayProbes[id] = pr;
          renderRelays();
          const nds = (pr.nodes || []).map(n => n.id).join(', ');
          const extra = nds ? ` · 在线节点: ${nds}` : '';
          showTask('云端 Relay 更新完成', `[3/3] 已重启恢复 · v${pr.version || '最新'} (${pr.latencyMs ?? 0}ms${extra})`, 100, 'ok');
          return;
        }
      } catch (_) {}
    }
    showTask('云端 Relay 已重启', '升级指令已执行，请点击「测速」确认最新版本号', 100, 'ok');
  } catch (e) {
    showTask('云端 Relay 更新失败', e.message || '更新失败', 100, 'err');
  }
}

setInterval(() => {
  const left = Math.max(0, Math.round((expireMs - Date.now()) / 1000));
  document.getElementById('expText').textContent = left > 0 ? `${left}s` : '已过期';
  document.getElementById('progBar').style.width = `${Math.min(100, (left / 120) * 100)}%`;
}, 1000);

function setTheme(mode) {
  uiPrefs.theme = mode;
  localStorage.setItem('meshdesk_theme', mode);
  if (mode === 'system') document.documentElement.removeAttribute('data-theme');
  else document.documentElement.setAttribute('data-theme', mode);
  ['system', 'dark', 'light'].forEach(t => {
    document.getElementById('theme-' + t)?.classList.toggle('active', t === mode);
  });
}

function setSkin(skin) {
  if (!['comfort', 'minimal', 'soft'].includes(skin)) skin = 'soft';
  uiPrefs.skin = skin;
  localStorage.setItem('meshdesk_skin', skin);
  document.documentElement.setAttribute('data-skin', skin);
  ['comfort', 'minimal', 'soft'].forEach(k => {
    document.getElementById('skin-' + k)?.classList.toggle('active', k === skin);
  });
}

function setAccent(accent) {
  if (!['ink', 'blue', 'violet', 'green', 'amber'].includes(accent)) accent = 'ink';
  uiPrefs.accent = accent;
  localStorage.setItem('meshdesk_accent', accent);
  document.documentElement.setAttribute('data-accent', accent);
  ['ink', 'blue', 'violet', 'green', 'amber'].forEach(k => {
    document.getElementById('accent-' + k)?.classList.toggle('active', k === accent);
  });
}

function setUiScale(scale) {
  if (!['95', '100', '108'].includes(String(scale))) scale = '100';
  uiPrefs.scale = String(scale);
  localStorage.setItem('meshdesk_scale', uiPrefs.scale);
  document.documentElement.setAttribute('data-scale', uiPrefs.scale);
  ['95', '100', '108'].forEach(k => {
    document.getElementById('scale-' + k)?.classList.toggle('active', k === uiPrefs.scale);
  });
}

function setMotion(motion) {
  if (!['standard', 'subtle', 'off'].includes(motion)) motion = 'subtle';
  uiPrefs.motion = motion;
  localStorage.setItem('meshdesk_motion', motion);
  document.documentElement.setAttribute('data-motion', motion);
  ['standard', 'subtle', 'off'].forEach(k => {
    document.getElementById('motion-' + k)?.classList.toggle('active', k === motion);
  });
}

const UI_FONT_STACKS = {
  bundled: '"Inter", "MiSans", "PingFang SC", "HarmonyOS Sans SC", "Microsoft YaHei UI", "Microsoft YaHei", system-ui, sans-serif',
  system: '-apple-system, BlinkMacSystemFont, "Segoe UI", "PingFang SC", "Microsoft YaHei UI", "Microsoft YaHei", system-ui, sans-serif',
  'source-han': '"Source Han Sans SC", "思源黑体", "Noto Sans CJK SC", "Noto Sans SC", "PingFang SC", "Microsoft YaHei", sans-serif',
  yahei: '"Microsoft YaHei UI", "Microsoft YaHei", "微软雅黑", "PingFang SC", sans-serif',
  serif: '"Noto Serif CJK SC", "Source Han Serif SC", "思源宋体", "Songti SC", "SimSun", Georgia, serif',
  mono: '"JetBrains Mono", "MiSans", "PingFang SC", "Microsoft YaHei", ui-monospace, monospace',
};

function applyFontStack() {
  const root = document.documentElement;
  if (uiPrefs.font === 'custom' && uiPrefs.fontCustom.trim()) {
    const clean = uiPrefs.fontCustom.replace(/[;{}<>]/g, '').trim();
    root.style.setProperty('--font-sans', `${clean}, "Inter", "PingFang SC", "Microsoft YaHei", sans-serif`);
  } else {
    root.style.setProperty('--font-sans', UI_FONT_STACKS[uiPrefs.font] || UI_FONT_STACKS.bundled);
  }
  const sel = document.getElementById('uiFontSelect');
  if (sel && sel.value !== uiPrefs.font) sel.value = uiPrefs.font;
  const inp = document.getElementById('uiFontCustomInput');
  if (inp) {
    inp.style.display = uiPrefs.font === 'custom' ? 'block' : 'none';
    if (document.activeElement !== inp && inp.value !== uiPrefs.fontCustom) inp.value = uiPrefs.fontCustom;
  }
}

function setUiFont(font) {
  if (!UI_FONT_STACKS[font] && font !== 'custom') font = 'bundled';
  uiPrefs.font = font;
  localStorage.setItem('meshdesk_font', font);
  applyFontStack();
  if (font === 'custom') document.getElementById('uiFontCustomInput')?.focus();
}

function setCustomUiFont(val) {
  uiPrefs.fontCustom = String(val || '');
  localStorage.setItem('meshdesk_font_custom', uiPrefs.fontCustom);
  applyFontStack();
}

function applyAllAppearance() {
  setTheme(uiPrefs.theme);
  setSkin(uiPrefs.skin);
  setAccent(uiPrefs.accent);
  setUiScale(uiPrefs.scale);
  setMotion(uiPrefs.motion);
  applyFontStack();
}

function resetAppearance() {
  setSkin('soft');
  setTheme('light');
  setAccent('ink');
  setUiScale('100');
  setMotion('subtle');
  uiPrefs.fontCustom = '';
  localStorage.removeItem('meshdesk_font_custom');
  setUiFont('bundled');
  toast('已恢复默认外观设置');
}

function syncProxyInput(val) {
  localStorage.setItem('meshdesk_gh_proxy', val);
  const a = document.getElementById('ghProxyInput');
  const b = document.getElementById('settingsProxyInput');
  if (a && a.value !== val) a.value = val;
  if (b && b.value !== val) b.value = val;
}

function saveSettingToggle(key, val) {
  uiPrefs[key] = val;
  localStorage.setItem(key === 'autoDismiss' ? 'meshdesk_auto_dismiss' : 'meshdesk_desktop_notif', val ? '1' : '0');
}

async function toggleDesktopNotif(val) {
  if (val && 'Notification' in window && Notification.permission === 'default') {
    const perm = await Notification.requestPermission();
    if (perm !== 'granted') {
      const cb = document.getElementById('optDesktopNotif');
      if (cb) cb.checked = false;
      saveSettingToggle('desktopNotif', false);
      toast('浏览器未授予系统通知权限');
      return;
    }
  }
  saveSettingToggle('desktopNotif', val);
  toast(val ? '已开启桌面系统通知' : '已关闭桌面系统通知');
}

function desktopApi() {
  return window.go && window.go.main && window.go.main.DesktopApp ? window.go.main.DesktopApp : null;
}

function desktopMinimize() { const a = desktopApi(); if (a) a.Minimize(); }
function desktopToggleMax(e) {
  if (e && e.target && e.target.closest('button, input, a')) return;
  const a = desktopApi();
  if (a) a.ToggleMaximise();
}
function desktopHideToTray() { const a = desktopApi(); if (a) a.HideToTray(); }
function desktopQuit() { const a = desktopApi(); if (a) a.QuitApp(); }

async function browseDir() {
  const a = desktopApi();
  if (!a) return;
  try {
    const dir = await a.PickDirectory();
    if (dir) {
      document.getElementById('dirInput').value = dir;
      await addDir();
    }
  } catch (e) { toast(e.message || '打开目录失败'); }
}

async function toggleAutoStart(val) {
  const a = desktopApi();
  if (!a) return;
  try {
    await a.SetAutoStart(val);
    toast(val ? '已开启开机自动启动' : '已关闭开机自动启动');
  } catch (e) {
    toast('设置开机自启失败');
    const cb = document.getElementById('optAutoStart');
    if (cb) cb.checked = !val;
  }
}

function renderBoundDevices() {
  const listEl = document.getElementById('devList');
  if (!listEl) return;
  const phoneSvg = '<svg viewBox="0 0 24 24"><rect x="6" y="2" width="12" height="20" rx="2.2"/><line x1="12" y1="18" x2="12.01" y2="18"/></svg>';
  const allDevs = (window.__lastDevices || []).slice().sort((a, b) => {
    const ta = Date.parse(a.lastSeenAt || a.pairedAt || '') || 0;
    const tb = Date.parse(b.lastSeenAt || b.pairedAt || '') || 0;
    return tb - ta;
  });
  const q = (document.getElementById('devSearchInput')?.value || '').trim().toLowerCase();
  const devs = q ? allDevs.filter(d => {
    const m = d.meta || {};
    const hay = [d.name, d.id, m.model, m.device, m.androidVer, m.lastIp, m.mac, m.androidId].join(' ').toLowerCase();
    return hay.includes(q);
  }) : allDevs;
  const fmtRelTime = (iso) => {
    if (!iso) return '';
    const t = Date.parse(iso);
    if (!Number.isFinite(t) || t <= 0) return '';
    const diff = Math.max(0, Math.floor((Date.now() - t) / 1000));
    if (diff < 90) return '刚刚活跃';
    if (diff < 3600) return `${Math.floor(diff / 60)} 分钟前`;
    if (diff < 86400) return `${Math.floor(diff / 3600)} 小时前`;
    const dt = new Date(t);
    return `${String(dt.getMonth() + 1).padStart(2, '0')}-${String(dt.getDate()).padStart(2, '0')}`;
  };
  if (!allDevs.length) {
    listEl.innerHTML = `<div class="dev-empty">${phoneSvg}<div>暂无已绑定设备，点击扫码绑定你的手机或平板</div><button class="btn primary sm" style="margin-top:8px" onclick="openPairModal()">立即扫码绑定</button></div>`;
    return;
  }
  if (!devs.length) {
    listEl.innerHTML = `<div class="dev-empty"><div>未找到匹配 “${esc(q)}” 的设备</div></div>`;
    return;
  }
  listEl.innerHTML = devs.map(d => {
    const m = d.meta || {};
    const name = (d.name || d.id || '').trim();
    const rawOs = (m.androidVer || '').trim();
    const shortOs = rawOs.replace(/\s*\(API\s*\d+\)\s*$/i, '').trim();
    const lastSeenMs = d.lastSeenAt ? Date.parse(d.lastSeenAt) : 0;
    const activeNow = Number.isFinite(lastSeenMs) && lastSeenMs > 0 && (Date.now() - lastSeenMs) < 10 * 60 * 1000;
    const rel = fmtRelTime(d.lastSeenAt || d.pairedAt);
    const kv = [];
    if (m.model && !name.toLowerCase().includes(String(m.model).toLowerCase())) kv.push(['型号', m.model]);
    if (m.device && m.device !== m.model) kv.push(['代号', m.device]);
    if (m.mac) kv.push(['MAC', m.mac]);
    else if (m.lastIp) kv.push(['IP', m.lastIp]);
    if (m.adbSerial) kv.push(['ADB', m.adbSerial]);
    kv.push(['ID', m.androidId ? m.androidId.slice(0, 8) : String(d.id || '').slice(0, 8)]);
    if (rel && !activeNow) kv.push(['活跃', rel]);
    return `
      <div class="dev-row">
        <div class="dev-avatar" title="${esc(rawOs || name)}">
          ${phoneSvg}
          ${activeNow ? '<span class="dev-online" title="近期活跃"></span>' : ''}
        </div>
        <div class="dev-body">
          <div class="dev-head">
            <span class="dev-name" title="${esc(name)}">${esc(name)}</span>
            ${shortOs ? `<span class="dev-badge" title="${esc(rawOs)}">${esc(shortOs)}</span>` : ''}
            ${m.appVersion ? `<span class="dev-badge mono">v${esc(String(m.appVersion).replace(/^v/i, ''))}</span>` : ''}
            ${activeNow ? `<span class="dev-badge ok">${esc(rel || '在线')}</span>` : ''}
          </div>
          <div class="dev-sub mono">
            ${kv.map(([k, v]) => `<span class="dev-kv">${esc(k)} <b>${esc(v)}</b></span>`).join('')}
          </div>
        </div>
        <div class="dev-actions">
          <button class="btn-revoke" data-id="${esc(d.id)}" data-name="${esc(name)}" onclick="revokeDev(this.dataset.id, this.dataset.name)">移除</button>
        </div>
      </div>`;
  }).join('');
}

function syncSettingsPane() {
  applyAllAppearance();
  const ad = document.getElementById('optAutoDismiss');
  const dn = document.getElementById('optDesktopNotif');
  if (ad) ad.checked = uiPrefs.autoDismiss;
  if (dn) dn.checked = uiPrefs.desktopNotif;
  const a = desktopApi();
  if (a) {
    a.GetAutoStart().then(v => {
      const cb = document.getElementById('optAutoStart');
      if (cb) cb.checked = !!v;
    }).catch(() => {});
  }
}

function openSettingsModal() {
  const pop = document.getElementById('notifPop');
  if (pop) pop.classList.remove('show');
  switchTab('settings');
}

function closeSettingsModal() {}

const taskCardEl = document.getElementById('taskCard');
if (taskCardEl) {
  taskCardEl.addEventListener('mouseenter', () => {
    taskHovering = true;
    if (taskAutoClose) { clearTimeout(taskAutoClose); taskAutoClose = null; }
  });
  taskCardEl.addEventListener('mouseleave', () => {
    taskHovering = false;
    scheduleTaskAutoClose();
  });
}
document.addEventListener('click', (e) => {
  const pop = document.getElementById('notifPop');
  const btn = document.getElementById('btnNotif');
  if (pop && pop.classList.contains('show') && !pop.contains(e.target) && (!btn || !btn.contains(e.target))) {
    pop.classList.remove('show');
  }
});
document.addEventListener('keydown', (e) => {
  if (e.key !== 'Escape') return;
  closeUpdateModal();
  closeSettingsModal();
  closePairModal();
  const pop = document.getElementById('notifPop');
  if (pop) pop.classList.remove('show');
});

function toggleSidebar() {
  const el = document.getElementById('appLayout');
  if (!el) return;
  const collapsed = el.classList.toggle('collapsed');
  localStorage.setItem('meshdesk_side_collapsed', collapsed ? '1' : '0');
}

let _desktopStreamInited = false;
function detectDesktopEnv() {
  const a = desktopApi();
  if (!a) return;
  document.body.classList.add('is-desktop');
  if (typeof a.GetPlatform === 'function') {
    a.GetPlatform().then((os) => {
      if (os && os !== 'windows') document.body.classList.add('native-titlebar');
    }).catch(() => {});
  }
  if (!_desktopStreamInited && typeof a.GetLocalStreamInfo === 'function') {
    _desktopStreamInited = true;
    a.GetLocalStreamInfo().then((info) => {
      if (!info) return;
      if (info.baseUrl) window.__meshdeskStreamBase = String(info.baseUrl).replace(/\/+$/, '');
      if (info.token && !window.__meshdeskLocalToken) window.__meshdeskLocalToken = String(info.token);
      if (typeof window.reconnectHubEvents === 'function') window.reconnectHubEvents();
    }).catch(() => { _desktopStreamInited = false; });
  }
}
detectDesktopEnv();
setTimeout(detectDesktopEnv, 250);
window.addEventListener('focus', () => {
  if (document.getElementById('panel-conn')?.classList.contains('active')) loadDevicesFast();
});
document.addEventListener('visibilitychange', () => {
  if (!document.hidden && document.getElementById('panel-conn')?.classList.contains('active')) loadDevicesFast();
});

const savedProxy = localStorage.getItem('meshdesk_gh_proxy');
if (savedProxy !== null) syncProxyInput(savedProxy);
if (localStorage.getItem('meshdesk_side_collapsed') === '1') {
  const el = document.getElementById('appLayout');
  if (el) el.classList.add('collapsed');
}
applyAllAppearance();
renderNotifs();
switchTab(localStorage.getItem('meshdesk_ui_tab') || 'agents');
loadDevicesFast();
loadRelays(false);
loadState();
fetch(`/local/update/check?ghProxy=${encodeURIComponent(currentGhProxy())}`).then(r => r.json()).then(r => {
  if (!r || r.error) return;
  latestTag = r.latest || '';
  bridgeLatestVer = r.bridgeLatest || latestTag;
  relayLatestVer = r.relayLatest || latestTag;
  mobileLatestVer = r.mobileLatest || latestTag;
  const dot = document.getElementById('updDot');
  if (dot && r.hasUpdate) dot.classList.add('show');
  renderRelays();
}).catch(() => {});

async function startProviderDaemon(id, btnEl) {
  const oldTxt = btnEl ? btnEl.textContent : '';
  if (btnEl) { btnEl.disabled = true; btnEl.textContent = window.t ? window.t('启动中...', 'Starting...') : '启动中...'; }
  toast(window.t ? window.t(`正在启动 ${id} 常驻进程...`, `Starting ${id}...`) : `正在启动 ${id} 常驻进程...`);
  try {
    const r = await fetch('/local/providers/start', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ id }),
    });
    const j = await r.json();
    if (!r.ok || j.error) throw new Error(j.error || `HTTP ${r.status}`);
    toast(window.t ? window.t(`${id} 后台常驻服务已启动（如需命令行交互请点「CLI版」打开终端）`, `${id} background daemon started (click CLI chip for terminal)`) : `${id} 后台常驻服务已启动（如需命令行交互请点「CLI版」打开终端）`);
    await loadState(false, true);
  } catch (e) {
    toast(`启动失败：${e.message || e}`);
  } finally {
    if (btnEl && btnEl.isConnected) { btnEl.disabled = false; btnEl.textContent = oldTxt; }
  }
}

async function stopProviderDaemon(id, btnEl) {
  const oldTxt = btnEl ? btnEl.textContent : '';
  if (btnEl) { btnEl.disabled = true; btnEl.textContent = window.t ? window.t('停止中...', 'Stopping...') : '停止中...'; }
  try {
    const r = await fetch('/local/providers/stop', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ id }),
    });
    const j = await r.json();
    if (!r.ok || j.error) throw new Error(j.error || `HTTP ${r.status}`);
    toast(window.t ? window.t(`${id} 常驻进程已停止`, `${id} stopped`) : `${id} 常驻进程已停止`);
    await loadState(false, true);
  } catch (e) {
    toast(`停止失败：${e.message || e}`);
  } finally {
    if (btnEl && btnEl.isConnected) { btnEl.disabled = false; btnEl.textContent = oldTxt; }
  }
}

function toggleAddAcpRow() {
  const row = document.getElementById('addAcpRow');
  if (!row) return;
  row.style.display = row.style.display === 'none' ? 'flex' : 'none';
}

async function saveCustomAcp() {
  const id = (document.getElementById('acpIdInput')?.value || '').trim();
  const name = (document.getElementById('acpNameInput')?.value || '').trim();
  const rawCmd = (document.getElementById('acpCmdInput')?.value || '').trim();
  if (!id || !rawCmd) { toast('请填写 ID 和启动命令'); return; }
  const tokens = rawCmd.split(/\s+/).filter(Boolean);
  const command = tokens[0];
  const args = tokens.slice(1);
  try {
    const r = await fetch('/local/acp-agents', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ id, name: name || id, command, args }),
    });
    const j = await r.json();
    if (!r.ok || j.error) throw new Error(j.error || `HTTP ${r.status}`);
    document.getElementById('acpIdInput').value = '';
    document.getElementById('acpNameInput').value = '';
    document.getElementById('acpCmdInput').value = '';
    toggleAddAcpRow();
    toast(`已添加自定义 ACP: ${id}`);
    loadState(true);
  } catch (e) {
    toast(`保存失败：${e.message || e}`);
  }
}

async function deleteCustomAcp(id) {
  try {
    const r = await fetch(`/local/acp-agents/${encodeURIComponent(id)}`, { method: 'DELETE' });
    const j = await r.json();
    if (!r.ok || j.error) throw new Error(j.error || `HTTP ${r.status}`);
    toast(`已移除自定义 ACP: ${id}`);
    loadState(true);
  } catch (e) {
    toast(`移除失败：${e.message || e}`);
  }
}

function gatewayBaseUrl() {
  return `http://127.0.0.1:${window.__listenPort || 7890}/local/v1`;
}

function copyGatewayUrl() {
  navigator.clipboard.writeText(gatewayBaseUrl()).then(() => toast('已复制网关 Base URL'));
}

function copyGatewayKey() {
  const k = window.__gatewayKey || '';
  if (!k) { toast('尚未生成本机网关 Key'); return; }
  navigator.clipboard.writeText(k).then(() => toast('已复制本机网关 API Key'));
}

function copyGatewayCurl() {
  const k = window.__gatewayKey || '<YOUR_LOCAL_KEY>';
  const cmd = `curl ${gatewayBaseUrl()}/chat/completions -H "Content-Type: application/json" -H "Authorization: Bearer ${k}" -H "X-MeshDesk-Session-Key: demo:1" -H "X-MeshDesk-Mode: readonly" -d "{\\"model\\":\\"dsh/deepseek-v4-pro\\",\\"stream\\":true,\\"messages\\":[{\\"role\\":\\"user\\",\\"content\\":\\"Hello\\"}]}"`;
  navigator.clipboard.writeText(cmd).then(() => toast('已复制带鉴权的 OpenRouter 网关调用示例'));
}

async function saveBridgePort() {
  const inp = document.getElementById('settingsPortInput');
  const p = parseInt((inp && inp.value) || '', 10);
  if (!p || p < 1024 || p > 65535) { toast('端口必须在 1024-65535 之间'); return; }
  try {
    const res = await fetch('/local/port', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ port: p }),
    });
    const j = await res.json();
    if (!j.ok) throw new Error(j.error || '保存失败');
    toast(`已保存首选端口 ${p}，重启 MeshDesk 后生效`);
  } catch (e) {
    toast('保存端口失败：' + (e.message || e));
  }
}

let relaySshBusy = false;

function relayHostFromUrl(rawUrl) {
  try { return new URL(rawUrl).hostname; } catch (_) { return ''; }
}

async function openRelaySshPanel(id) {
  const it = relayItems.find(x => x.id === id);
  if (!it) return;
  const box = document.getElementById('relaySshBox');
  if (!box) return;
  box.style.display = 'block';
  document.getElementById('relaySshId').value = it.id;
  document.getElementById('relaySshTitle').textContent = `线上 Relay SSH 运维 · ${it.name}`;
  const host = it.sshHost || relayHostFromUrl(it.url) || '未配置主机';
  const user = it.sshUser || 'root';
  const port = it.sshPort || 22;
  document.getElementById('relaySshTargetLabel').textContent = `${user}@${host}:${port}`;
  document.getElementById('relaySshSetupRow').style.display = 'none';
  document.getElementById('relaySshPassInput').value = '';
  document.getElementById('relaySshOut').textContent = '就绪：点击上方按钮即可免密查看状态、拉取日志、重启或一键部署 Relay。';
  box.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
  await loadLocalSshKeyInfo(it.sshKeyPath || '');
}

function closeRelaySshPanel() {
  const box = document.getElementById('relaySshBox');
  if (box) box.style.display = 'none';
}

function toggleRelaySshSetup() {
  const row = document.getElementById('relaySshSetupRow');
  if (!row) return;
  row.style.display = row.style.display === 'none' ? 'block' : 'none';
  if (row.style.display === 'block') {
    document.getElementById('relaySshPassInput')?.focus();
  }
}

async function loadLocalSshKeyInfo(keyPath = '') {
  const el = document.getElementById('relaySshKeyStatus');
  const genBtn = document.getElementById('relaySshKeygenBtn');
  if (!el) return;
  try {
    const q = keyPath ? `?keyPath=${encodeURIComponent(keyPath)}` : '';
    const r = await (await fetch('/local/relays/ssh/pubkey' + q)).json();
    if (r.exists) {
      el.textContent = `本机密钥已就绪: ${r.privateKey} (${r.fingerprint})`;
      if (genBtn) genBtn.style.display = 'none';
    } else {
      el.textContent = `未检测到本机密钥 (${r.privateKey || '~/.ssh/id_ed25519'})，可先一键生成`;
      if (genBtn) genBtn.style.display = '';
    }
  } catch (e) {
    el.textContent = '读取本机密钥失败: ' + e;
  }
}

async function generateLocalSshKey() {
  const id = document.getElementById('relaySshId').value;
  const it = relayItems.find(x => x.id === id);
  const res = await fetch('/local/relays/ssh/keygen', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ keyPath: it?.sshKeyPath || '' }),
  });
  const r = await res.json();
  if (!res.ok || !r.ok) return toast(r.error || '生成密钥失败');
  toast('已生成 Ed25519 密钥对');
  await loadLocalSshKeyInfo(it?.sshKeyPath || '');
}

async function setupRelaySshPasswordless() {
  if (relaySshBusy) return;
  const id = document.getElementById('relaySshId').value;
  const passEl = document.getElementById('relaySshPassInput');
  const password = passEl?.value || '';
  if (!password) return toast('请先输入一次性服务器 SSH 密码');
  const outEl = document.getElementById('relaySshOut');
  relaySshBusy = true;
  outEl.textContent = '正在通过 SSH 推送本机公钥并验证免密登录...';
  try {
    const res = await fetch('/local/relays/ssh/setup-key', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ id, password }),
    });
    const r = await res.json();
    if (passEl) passEl.value = '';
    if (!res.ok || !r.ok) {
      outEl.textContent = `[失败] ${r.error || '配置免密失败'}\n${r.output || ''}`.trim();
      toast(r.error || '配置免密失败');
    } else {
      outEl.textContent = `${r.verified ? '✅ 免密配置并验证成功' : '⚠️ 公钥已写入但复测未通过'}\n指纹: ${r.fingerprint || ''}\n${r.output || ''}`.trim();
      toast(r.verified ? 'SSH 免密配置成功' : '公钥已写入，请查看输出');
      if (r.verified) document.getElementById('relaySshSetupRow').style.display = 'none';
      const it = relayItems.find(x => x.id === id);
      await loadLocalSshKeyInfo(it?.sshKeyPath || '');
    }
  } catch (e) {
    outEl.textContent = '请求异常: ' + e;
  } finally {
    relaySshBusy = false;
  }
}

async function runRelaySshAction(action) {
  if (relaySshBusy) return toast('上一条 SSH 运维任务正在执行...');
  const id = document.getElementById('relaySshId').value;
  if (!id) return;
  if (action === 'stop' && !confirm('确定停止线上 meshdesk-relay 服务？停止后通过该中继的远程连接将断开。')) return;
  if (action === 'deploy' && !confirm('确定通过 SSH 一键安装/重装线上 Relay？将自动绑定当前配置的端口和通道口令。')) return;
  const outEl = document.getElementById('relaySshOut');
  relaySshBusy = true;
  outEl.textContent = `[${action}] 正在通过 SSH 免密执行，请稍候...`;
  try {
    const res = await fetch('/local/relays/ssh/exec', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ id, action }),
    });
    const r = await res.json();
    const head = r.ok ? `✅ [${action}] ${r.target || ''}` : `❌ [${action}] ${r.error || '执行失败'}`;
    outEl.textContent = `${head}\n\n${r.output || '(无输出)'}`;
    if (r.ok && (action === 'restart' || action === 'deploy' || action === 'stop')) {
      setTimeout(() => probeRelay(id, false), 1500);
    }
  } catch (e) {
    outEl.textContent = '执行异常: ' + e;
  } finally {
    relaySshBusy = false;
  }
}

function copyRelaySshOutput() {
  const txt = document.getElementById('relaySshOut')?.textContent || '';
  if (!txt) return;
  navigator.clipboard.writeText(txt);
  toast('已复制 SSH 输出');
}
