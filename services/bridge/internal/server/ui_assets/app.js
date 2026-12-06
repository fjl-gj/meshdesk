let curUri = '';
let curMode = 'relay';
let expireMs = 0;

function toast(msg) {
  const el = document.getElementById('toast');
  el.textContent = msg;
  el.classList.add('show');
  clearTimeout(window._toastTimer);
  window._toastTimer = setTimeout(() => el.classList.remove('show'), 2200);
}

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

function agentLogoSvg(id, size = 22) {
  const k = (id || '').toLowerCase();
  const icon = Math.max(11, Math.round(size * 0.62));
  const rad = Math.max(4, Math.round(size * 0.28));
  const box = (bg, fg, inner) =>
    `<span class="agent-logo" style="display:inline-flex;align-items:center;justify-content:center;width:${size}px;height:${size}px;border-radius:${rad}px;background:${bg};color:${fg};flex-shrink:0">${inner}</span>`;
  if (k === 'antigravity') {
    return box('rgba(59,130,246,.14)', '#3B82F6',
      `<svg width="${icon}" height="${icon}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.1" stroke-linecap="round"><ellipse cx="12" cy="12" rx="9" ry="4.6" transform="rotate(-24 12 12)"/><path d="M12 4.5l1.6 4.4L18 10.5l-4.4 1.6L12 16.5l-1.6-4.4L6 10.5l4.4-1.6z" fill="currentColor" stroke="none"/></svg>`);
  }
  if (k === 'codex') {
    return box('rgba(16,185,129,.14)', '#10B981',
      `<svg width="${icon}" height="${icon}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.3" stroke-linecap="round" stroke-linejoin="round"><polyline points="5 8 10 12 5 16"/><line x1="12" y1="16" x2="19" y2="16"/></svg>`);
  }
  if (k === 'dsh' || k === 'deepseek') {
    return box('rgba(14,165,233,.14)', '#0EA5E9',
      `<svg width="${icon}" height="${icon}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><path d="M4 14c2-4.5 6.5-6.5 11.5-5 1.8.5 3.2 1.8 4.5 3.5-2.2 2.2-5 3.5-8.5 3.5-3.2 0-5.8-.7-7.5-2z" fill="currentColor" fill-opacity=".22"/><circle cx="14.5" cy="11.5" r="1.2" fill="currentColor" stroke="none"/></svg>`);
  }
  if (k === 'workbuddy') {
    return box('rgba(139,92,246,.14)', '#8B5CF6',
      `<svg width="${icon}" height="${icon}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round"><rect x="4" y="6" width="16" height="12" rx="4"/><circle cx="9.5" cy="12" r="1.2" fill="currentColor" stroke="none"/><circle cx="14.5" cy="12" r="1.2" fill="currentColor" stroke="none"/></svg>`);
  }
  if (k === 'claude') {
    return box('rgba(217,119,6,.14)', '#D97706',
      `<svg width="${icon}" height="${icon}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"><path d="M12 3v18M4.2 7.5l15.6 9M19.8 7.5l-15.6 9"/></svg>`);
  }
  return box('rgba(99,102,241,.14)', '#6366F1',
    `<svg width="${icon}" height="${icon}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.1" stroke-linecap="round"><circle cx="7" cy="12" r="3"/><circle cx="17" cy="12" r="3"/><line x1="10" y1="12" x2="14" y2="12"/></svg>`);
}
window.agentLogoSvg = agentLogoSvg;
window.agentDisplayName = agentDisplayName;

function switchTab(tab) {
  if (!['sessions', 'agents', 'conn', 'relay'].includes(tab)) tab = 'agents';
  ['sessions', 'agents', 'conn', 'relay'].forEach(t => {
    const nav = document.getElementById('nav-' + t);
    const pnl = document.getElementById('panel-' + t);
    if (nav) nav.classList.toggle('active', t === tab);
    if (pnl) pnl.classList.toggle('active', t === tab);
  });
  localStorage.setItem('meshdesk_ui_tab', tab);
  if (tab === 'relay') loadRelays(true);
  if (tab === 'sessions' && typeof window.onDesktopSessionsTabActive === 'function') {
    window.onDesktopSessionsTabActive();
  }
}

function syncModeButtons(hasRelay) {
  const rb = document.getElementById('mode-relay');
  const lb = document.getElementById('mode-lan');
  if (!rb || !lb) return;
  rb.disabled = !hasRelay;
  rb.classList.toggle('active', curMode === 'relay' && hasRelay);
  lb.classList.toggle('active', curMode === 'lan' || !hasRelay);
}

async function loadState(notify = false) {
  let s;
  try {
    const res = await fetch('/local/state');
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
  document.getElementById('metaHost').textContent = (s.deviceName || '') + (s.listenPort ? ` :${s.listenPort}` : '');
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
  document.getElementById('kpiDev').textContent = (s.devices || []).length;
  document.getElementById('qrImg').src = '/local/qr.png?t=' + Date.now();

  const agyCnt = s.agySessionCount || 0;
  const cdxCnt = s.codexSessionCount || 0;
  const sessCounts = s.sessionCounts || { antigravity: agyCnt, codex: cdxCnt };
  window.__gatewayKey = s.gatewayKey || '';
  const provs = s.providers || [];

  document.getElementById('provList').innerHTML = provs.map(p => {
    const models = (p.models || []).length;
    const sess = sessCounts[p.id] || 0;
    const parts = [];
    if (p.protocol) parts.push(p.protocol.toUpperCase());
    if (p.version) parts.push(esc(p.version));
    if (sess > 0) parts.push(`${sess} 会话`);
    if (models > 0) parts.push(`${models} 模型`);

    const managed = p.protocol === 'acp' || p.protocol === 'app-server';
    let dot = '';
    let st = '<span>未安装</span>';
    let act = '';
    if (p.available) {
      if (managed) {
        if (p.running) {
          dot = 'ok';
          st = `<span class="state-ok">运行中${p.pid ? ' #' + p.pid : ''}</span>`;
          act = `<button class="btn sm" onclick="stopProviderDaemon('${esc(p.id)}')">停止</button>`;
        } else {
          dot = '';
          st = '<span>待机</span>';
          act = `<button class="btn primary sm" onclick="startProviderDaemon('${esc(p.id)}')">启动</button>`;
        }
      } else {
        dot = 'ok';
        st = '<span class="state-ok">就绪</span>';
      }
    } else if (p.id === 'antigravity' && agyCnt > 0) {
      dot = 'warn';
      st = '<span class="state-warn">缺 CLI</span>';
      act = '<button class="btn sm" onclick="copyInstallAgy()">安装命令</button>';
    }
    if (p.custom) {
      act += ` <button class="btn danger sm" onclick="deleteCustomAcp('${esc(p.id)}')">删除</button>`;
    }
    return `
      <div class="row">
        <div class="row-main">
          ${agentLogoSvg(p.id)}
          <span class="dot ${dot}"></span>
          <span class="row-title">${esc(p.name)}</span>
        </div>
        <div class="row-meta mono">
          <span>${parts.join(' · ')}</span>
          ${act}
          ${st}
        </div>
      </div>`;
  }).join('');
  const gwEl = document.getElementById('localGatewayUrl');
  if (gwEl) gwEl.textContent = `http://127.0.0.1:${window.__listenPort || 7890}/local/v1`;

  document.getElementById('dirList').innerHTML = (s.allowedDirs || []).map(d => `
    <div class="row">
      <span class="path mono">${esc(d)}</span>
      <button class="btn danger sm" data-dir="${esc(d)}" onclick="removeDir(this.dataset.dir)">移除</button>
    </div>`).join('');

  const devs = s.devices || [];
  const phoneSvg = '<svg viewBox="0 0 24 24"><rect x="6" y="2" width="12" height="20" rx="2.2"/><line x1="12" y1="18" x2="12.01" y2="18"/></svg>';
  const usbSvg = '<svg viewBox="0 0 24 24"><circle cx="10" cy="7" r="1.5"/><circle cx="4" cy="20" r="1.5"/><path d="M4.7 19.3 19 5m2-2-3 1 2 2Z"/><path d="M9.26 7.68 5 12l2 5"/><path d="m10 14 5 2 3.5-3.5"/><path d="m18 12 1-1 1 1-1 1Z"/></svg>';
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
  document.getElementById('devList').innerHTML = devs.length ? devs.map(d => {
    const m = d.meta || {};
    const name = (d.name || d.id || '').trim();
    const rawOs = (m.androidVer || '').trim();
    const shortOs = rawOs.replace(/\s*\(API\s*\d+\)\s*$/i, '').trim();
    const lastSeenMs = d.lastSeenAt ? Date.parse(d.lastSeenAt) : 0;
    const activeNow = Number.isFinite(lastSeenMs) && lastSeenMs > 0 && (Date.now() - lastSeenMs) < 10 * 60 * 1000;
    const rel = fmtRelTime(d.lastSeenAt || d.pairedAt);
    const kv = [];
    if (m.model && !name.toLowerCase().includes(String(m.model).toLowerCase())) {
      kv.push(['型号', m.model]);
    }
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
          <button class="btn-revoke" data-id="${esc(d.id)}" data-name="${esc(name)}" onclick="revokeDev(this.dataset.id, this.dataset.name)">吊销</button>
        </div>
      </div>`;
  }).join('') : `<div class="dev-empty">${phoneSvg}<div>暂无已绑定设备，请使用手机端扫码配对</div></div>`;

  const adbs = s.adbDevices || [];
  const adbBox = document.getElementById('adbBox');
  if (adbBox) {
    adbBox.style.display = adbs.length ? 'block' : 'none';
    document.getElementById('kpiAdb').textContent = adbs.length;
    document.getElementById('adbList').innerHTML = adbs.map(a => {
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

  if (notify) toast('已刷新');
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

async function loadRelays(autoProbe = false) {
  const r = await (await fetch('/local/relays')).json();
  activeRelayId = r.activeId || '';
  relayItems = r.items || [];
  const tun = r.tunnel || {};
  const tEl = document.getElementById('relayTunnelText');
  if (tEl) {
    if (!activeRelayId) tEl.textContent = '纯局域网模式';
    else if (tun.connected) tEl.textContent = '当前隧道已连接';
    else tEl.textContent = tun.lastError ? `隧道异常: ${tun.lastError}` : '隧道连接中...';
  }
  renderRelays();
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
    const hasVer = pr && pr.version;
    const updDisabled = pr && pr.remoteUpdateEnabled === false;
    const rCmp = hasVer && relayLatestVer ? cmpVer(relayLatestVer, pr.version) : 0;
    const updBtn = updDisabled
      ? '<button class="btn sm" disabled title="服务端已启用 RELAY_DISABLE_UPDATE=1">禁升级</button>'
      : (rCmp > 0
          ? `<button class="btn primary sm" onclick="updateRelay('${esc(it.id)}')">升级 ${esc(relayLatestVer)}</button>`
          : (rCmp < 0
              ? `<button class="btn sm" onclick="updateRelay('${esc(it.id)}')">回退 ${esc(relayLatestVer)}</button>`
              : '<button class="btn sm" disabled>已是最新</button>'));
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
            <button class="btn sm" onclick="openRelaySshPanel('${esc(it.id)}')">SSH 运维</button>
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
  document.getElementById('relayNodeInput').value = it ? (it.nodeId || '') : (document.getElementById('metaHost').textContent || '').toLowerCase();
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
  const res = await fetch('/local/relays', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      id: document.getElementById('relayEditId').value.trim(),
      name: document.getElementById('relayNameInput').value.trim(),
      url: document.getElementById('relayUrlInput').value.trim(),
      secret: document.getElementById('relaySecretInput').value.trim(),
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
  const existing = relayItems.find(x => (x.url || '').replace(/\/+$/, '') === url.replace(/\/+$/, ''));
  const nodeId = (document.getElementById('metaHost')?.textContent || 'meshdesk').toLowerCase().replace(/[^a-z0-9_-]/g, '');
  const saveResp = await fetch('/local/relays', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      id: existing ? existing.id : '',
      name: 'MeshDesk Cloud',
      url,
      secret: token,
      nodeId: (existing && existing.nodeId) || nodeId || 'host',
    }),
  });
  const saved = await saveResp.json();
  if (!saveResp.ok || !saved.id) {
    return toast(saved.error || '保存官方中继失败');
  }
  await fetch('/local/relays/activate', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ id: saved.id }),
  });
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
  if (!confirm(`确定要吊销「${label}」的授权吗？吊销后需重新扫码配对。`)) return;
  await fetch('/local/devices/revoke', {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ deviceId: id })
  });
  await loadState();
  toast('已吊销设备');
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

const uiPrefs = {
  theme: localStorage.getItem('meshdesk_theme') || 'system',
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
    const b = document.getElementById('theme-' + t);
    if (b) b.classList.toggle('active', t === mode);
  });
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

function openSettingsModal() {
  const pop = document.getElementById('notifPop');
  if (pop) pop.classList.remove('show');
  document.getElementById('settingsModal').classList.add('show');
  setTheme(uiPrefs.theme);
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

function closeSettingsModal() {
  document.getElementById('settingsModal').classList.remove('show');
}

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
  const pop = document.getElementById('notifPop');
  if (pop) pop.classList.remove('show');
});

function toggleSidebar() {
  const el = document.getElementById('appLayout');
  if (!el) return;
  const collapsed = el.classList.toggle('collapsed');
  localStorage.setItem('meshdesk_side_collapsed', collapsed ? '1' : '0');
}

function detectDesktopEnv() {
  const a = desktopApi();
  if (!a) return;
  document.body.classList.add('is-desktop');
  if (typeof a.GetPlatform === 'function') {
    a.GetPlatform().then((os) => {
      if (os && os !== 'windows') document.body.classList.add('native-titlebar');
    }).catch(() => {});
  }
}
detectDesktopEnv();
setTimeout(detectDesktopEnv, 250);

const savedProxy = localStorage.getItem('meshdesk_gh_proxy');
if (savedProxy !== null) syncProxyInput(savedProxy);
if (localStorage.getItem('meshdesk_side_collapsed') === '1') {
  const el = document.getElementById('appLayout');
  if (el) el.classList.add('collapsed');
}
setTheme(uiPrefs.theme);
renderNotifs();
switchTab(localStorage.getItem('meshdesk_ui_tab') || 'agents');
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

async function startProviderDaemon(id) {
  showToast(`正在启动 ${id} 常驻进程...`);
  try {
    const r = await fetch('/local/providers/start', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ id }),
    });
    const j = await r.json();
    if (!r.ok || j.error) throw new Error(j.error || `HTTP ${r.status}`);
    showToast(`${id} 常驻进程已启动`);
    loadState(true);
  } catch (e) {
    showToast(`启动失败：${e.message || e}`, true);
  }
}

async function stopProviderDaemon(id) {
  try {
    const r = await fetch('/local/providers/stop', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ id }),
    });
    const j = await r.json();
    if (!r.ok || j.error) throw new Error(j.error || `HTTP ${r.status}`);
    showToast(`${id} 常驻进程已停止`);
    loadState(true);
  } catch (e) {
    showToast(`停止失败：${e.message || e}`, true);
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
  if (!id || !rawCmd) { showToast('请填写 ID 和启动命令', true); return; }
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
    showToast(`已添加自定义 ACP: ${id}`);
    loadState(true);
  } catch (e) {
    showToast(`保存失败：${e.message || e}`, true);
  }
}

async function deleteCustomAcp(id) {
  try {
    const r = await fetch(`/local/acp-agents/${encodeURIComponent(id)}`, { method: 'DELETE' });
    const j = await r.json();
    if (!r.ok || j.error) throw new Error(j.error || `HTTP ${r.status}`);
    showToast(`已移除自定义 ACP: ${id}`);
    loadState(true);
  } catch (e) {
    showToast(`移除失败：${e.message || e}`, true);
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
