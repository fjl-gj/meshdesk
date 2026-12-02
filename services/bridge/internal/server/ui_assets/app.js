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

function switchTab(tab) {
  if (!['agents', 'conn', 'relay'].includes(tab)) tab = 'agents';
  ['agents', 'conn', 'relay'].forEach(t => {
    document.getElementById('nav-' + t).classList.toggle('active', t === tab);
    document.getElementById('panel-' + t).classList.toggle('active', t === tab);
  });
  localStorage.setItem('meshdesk_ui_tab', tab);
  if (tab === 'relay') loadRelayStatus(false);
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
  const s = await (await fetch('/local/state')).json();
  curUri = s.pairUri || '';
  curMode = s.pairMode || (s.relayUrl ? 'relay' : 'lan');
  expireMs = s.expiresUnixMs || (Date.now() + 120000);
  syncModeButtons(Boolean(s.relayUrl));

  const ru = document.getElementById('relayUrlInput');
  const rn = document.getElementById('relayNodeInput');
  if (ru && !ru.value) ru.value = s.relayUrl || '';
  if (rn && !rn.value) rn.value = s.nodeId || '';

  const ver = String(s.version || '').split('-')[0];
  document.getElementById('metaVer').textContent = ver ? 'v' + ver : '';
  document.getElementById('metaHost').textContent = s.deviceName || '';
  document.getElementById('kpiDev').textContent = (s.devices || []).length;
  document.getElementById('qrImg').src = '/local/qr.png?t=' + Date.now();

  const agyCnt = s.agySessionCount || 0;
  const cdxCnt = s.codexSessionCount || 0;
  const provs = s.providers || [];

  document.getElementById('provList').innerHTML = provs.map(p => {
    const models = (p.models || []).length;
    const sess = p.id === 'antigravity' ? agyCnt : (p.id === 'codex' ? cdxCnt : 0);
    const parts = [];
    if (p.version) parts.push(esc(p.version));
    if (sess > 0) parts.push(`${sess} 会话`);
    if (models > 0) parts.push(`${models} 模型`);

    let dot = '';
    let st = '<span>未安装</span>';
    let act = '';
    if (p.available) {
      dot = 'ok';
      st = '<span class="state-ok">在线</span>';
    } else if (p.id === 'antigravity' && agyCnt > 0) {
      dot = 'warn';
      st = '<span class="state-warn">缺 CLI</span>';
      act = '<button class="btn sm" onclick="copyInstallAgy()">安装命令</button>';
    }
    return `
      <div class="row">
        <div class="row-main">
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

  document.getElementById('dirList').innerHTML = (s.allowedDirs || []).map(d => `
    <div class="row">
      <span class="path mono">${esc(d)}</span>
      <button class="btn danger sm" onclick="removeDir(${JSON.stringify(d)})">移除</button>
    </div>`).join('');

  const devs = s.devices || [];
  document.getElementById('devList').innerHTML = devs.length ? devs.map(d => `
    <div class="row">
      <div>
        <div class="row-title">${esc(d.name || d.id)}</div>
        <div class="muted mono">${esc(d.id)}</div>
      </div>
      <button class="btn danger sm" onclick="revokeDev('${esc(d.id)}')">吊销</button>
    </div>`).join('') : '<div class="empty">暂无已绑定设备</div>';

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

async function loadRelayStatus(notify = false) {
  const stEl = document.getElementById('relayStateText');
  const mtEl = document.getElementById('relayMetaText');
  const listEl = document.getElementById('relayNodesList');
  if (!stEl) return;
  stEl.textContent = '探测中...';
  try {
    const r = await (await fetch('/local/relay/status')).json();
    document.getElementById('relayUrlInput').value = r.relayUrl || '';
    document.getElementById('relayNodeInput').value = r.nodeId || '';
    if (!r.relayUrl) {
      stEl.textContent = '未启用（纯局域网）';
      mtEl.textContent = '';
      listEl.innerHTML = '<div class="empty">当前为纯局域网模式，填写中继地址并保存即可启用云端穿透</div>';
      return;
    }
    const tun = r.tunnelConnected ? '隧道已连' : (r.tunnelError ? '隧道异常' : '连接中');
    const ms = r.latencyMs != null ? ` · ${r.latencyMs}ms` : '';
    const ver = r.relayVersion ? ` · v${r.relayVersion}` : '';
    stEl.textContent = `${r.online ? '在线' : '不可达'} · ${tun}${ms}${ver}`;
    const nodes = r.nodes || [];
    mtEl.textContent = `${nodes.length} 个在线`;
    listEl.innerHTML = nodes.length ? nodes.map(n => `
      <div class="row">
        <div class="row-main"><span class="dot ok"></span><span class="row-title mono">${esc(n.id)}</span></div>
        <span class="muted mono">${esc((n.connectedAt || '').replace('T', ' ').replace('Z', ''))}</span>
      </div>`).join('') : '<div class="empty">暂未获取到节点列表（请确认中继已升级至 v0.7.0+）</div>';
    if (notify) toast(r.online ? '云端中继在线' : '无法连接到云端中继');
  } catch (e) {
    stEl.textContent = '探测失败';
  }
}

async function saveRelayConfig() {
  const relayUrl = document.getElementById('relayUrlInput').value.trim();
  const secret = document.getElementById('relaySecretInput').value.trim();
  const nodeId = document.getElementById('relayNodeInput').value.trim();
  await fetch('/local/relay/config', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ relayUrl, secret, nodeId }),
  });
  document.getElementById('relaySecretInput').value = '';
  toast(relayUrl ? '已保存并正在热重连中继...' : '已切换为纯局域网模式');
  setTimeout(() => { loadState(); loadRelayStatus(false); }, 1200);
}

async function disconnectRelay() {
  document.getElementById('relayUrlInput').value = '';
  await saveRelayConfig();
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
  await fetch('/local/allow-dirs', {
    method: 'DELETE', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ dir })
  });
  await loadState();
  toast('已移除目录');
}

async function revokeDev(id) {
  await fetch('/local/devices/revoke', {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ deviceId: id })
  });
  await loadState();
  toast('已吊销设备');
}

async function checkUpdate() {
  const el = document.getElementById('updMeta');
  el.textContent = '检查中...';
  try {
    const r = await (await fetch('/local/update/check')).json();
    if (r.error) throw new Error(r.error);
    const rv = r.relayEnabled ? ` · Relay ${r.relayVersion || '旧版'}` : '';
    el.textContent = `${r.latest}${rv}`;
    toast(r.hasUpdate ? `有新版本 ${r.latest}` : `已是最新 (${r.latest})`);
  } catch (e) {
    el.textContent = '';
    toast(e.message || '检查失败');
  }
}

async function updateBridge() {
  const btn = document.getElementById('btnUpdBridge');
  const ghProxy = document.getElementById('ghProxyInput').value.trim();
  btn.disabled = true;
  toast('正在更新 Bridge...');
  try {
    const res = await fetch('/local/update/bridge', {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ ghProxy })
    });
    const r = await res.json();
    if (!res.ok) throw new Error(r.error || '更新失败');
    toast('更新完成，正在重启...');
    setTimeout(() => location.reload(), 3000);
  } catch (e) {
    toast(e.message || '更新失败');
    btn.disabled = false;
  }
}

async function updateRelay() {
  const btn = document.getElementById('btnUpdRelay');
  const ghProxy = document.getElementById('ghProxyInput').value.trim();
  btn.disabled = true;
  toast('正在更新云端 Relay...');
  try {
    const res = await fetch('/local/update/relay', {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ ghProxy })
    });
    const r = await res.json();
    if (!res.ok) throw new Error(r.error || '更新失败');
    toast('云端 Relay 已更新');
  } catch (e) {
    toast(e.message || '更新失败');
  } finally {
    btn.disabled = false;
  }
}

setInterval(() => {
  const left = Math.max(0, Math.round((expireMs - Date.now()) / 1000));
  document.getElementById('expText').textContent = left > 0 ? `${left}s` : '已过期';
  document.getElementById('progBar').style.width = `${Math.min(100, (left / 120) * 100)}%`;
}, 1000);

switchTab(localStorage.getItem('meshdesk_ui_tab') || 'agents');
loadState();
