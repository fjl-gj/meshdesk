let curUri = '';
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
  ['agents', 'conn'].forEach(t => {
    document.getElementById('nav-' + t).classList.toggle('active', t === tab);
    document.getElementById('panel-' + t).classList.toggle('active', t === tab);
  });
  localStorage.setItem('meshdesk_ui_tab', tab);
}

async function loadState(notify = false) {
  const s = await (await fetch('/local/state')).json();
  curUri = s.pairUri || '';
  expireMs = s.expiresUnixMs || (Date.now() + 120000);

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

async function refreshPair() {
  await fetch('/local/pair/refresh', { method: 'POST' });
  await loadState();
  toast('配对码已刷新');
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
