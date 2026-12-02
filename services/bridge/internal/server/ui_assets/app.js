let curUri = '';
let expireMs = 0;

function toast(msg) {
  const el = document.getElementById('toast');
  el.textContent = msg;
  el.classList.add('show');
  clearTimeout(window._toastTimer);
  window._toastTimer = setTimeout(() => el.classList.remove('show'), 2400);
}

function esc(s) {
  return String(s || '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}

function provGlyph(id) {
  if (id === 'antigravity') return 'AG';
  if (id === 'codex') return 'CX';
  if (id === 'claude') return 'CL';
  return 'SH';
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

  const provs = s.providers || [];
  const onlineCount = provs.filter(p => p.available).length;
  const totalModels = provs.reduce((acc, p) => acc + ((p.models || []).length), 0);

  document.getElementById('meta').textContent = `${s.deviceName} · v${s.version}`;
  document.getElementById('kpiAgy').textContent = s.agySessionCount ?? 0;
  document.getElementById('kpiCdx').textContent = s.codexSessionCount ?? 0;
  document.getElementById('kpiCli').textContent = `${onlineCount} / ${totalModels}`;
  document.getElementById('kpiDev').textContent = (s.devices || []).length;
  document.getElementById('qrImg').src = '/local/qr.png?t=' + Date.now();

  const agyCount = s.agySessionCount || 0;
  document.getElementById('provList').innerHTML = provs.map(p => {
    const models = p.models || [];
    let badge = '<span class="badge b-off">未安装 CLI</span>';
    let extra = '';
    if (p.available) {
      badge = '<span class="badge b-ok">CLI 在线</span>';
    } else if (p.id === 'antigravity' && agyCount > 0) {
      badge = '<span class="badge b-part">仅历史同步 · 缺 CLI</span>';
      extra = '<button class="btn secondary sm" onclick="copyInstallAgy()">复制安装命令</button>';
    }
    const verChip = p.version ? `<span class="ver-chip mono">${esc(p.version)}</span>` : '';
    const modelChip = models.length ? `<span class="model-chip mono">${models.length} 模型</span>` : '';
    return `
      <div class="list-item">
        <div class="prov-left">
          <div class="prov-icon mono ${p.available ? 'ok' : ''}">${provGlyph(p.id)}</div>
          <div>
            <div class="prov-title">${esc(p.name)} ${verChip} ${modelChip}</div>
            <div class="hint">${esc(p.description || '')}</div>
          </div>
        </div>
        <div style="display:flex;align-items:center;gap:8px">${extra}${badge}</div>
      </div>`;
  }).join('');

  document.getElementById('dirList').innerHTML = (s.allowedDirs || []).map(d => `
    <div class="list-item">
      <span class="path-code mono">${esc(d)}</span>
      <button class="btn danger sm" onclick="removeDir(${JSON.stringify(d)})">移除</button>
    </div>`).join('');

  const devs = s.devices || [];
  document.getElementById('devList').innerHTML = devs.length ? devs.map(d => `
    <div class="list-item">
      <div>
        <div style="font-weight:600">${esc(d.name || d.id)}</div>
        <div class="hint mono">ID: ${esc(d.id)}</div>
      </div>
      <button class="btn danger sm" onclick="revokeDev('${esc(d.id)}')">吊销授权</button>
    </div>`).join('') : '<div class="empty-box">暂未绑定移动设备，请使用左侧 MeshDesk 配对码扫码授权。</div>';

  if (notify) toast('状态已刷新');
}

async function refreshPair() {
  await fetch('/local/pair/refresh', { method: 'POST' });
  await loadState();
  toast('已生成新的一次性 E2EE 配对二维码');
}

function copyUri() {
  if (!curUri) return;
  navigator.clipboard.writeText(curUri);
  toast('已复制一次性配对链接');
}

function copyInstallAgy() {
  navigator.clipboard.writeText('irm https://antigravity.google/cli/install.ps1 | iex');
  toast('已复制 agy CLI 安装命令');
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
  toast('已放行目录');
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
  toast('已吊销该设备授权');
}

async function checkUpdate() {
  const el = document.getElementById('updMeta');
  el.textContent = '正在检查 GitHub Releases...';
  try {
    const r = await (await fetch('/local/update/check')).json();
    if (r.error) throw new Error(r.error);
    const rText = r.relayEnabled ? ` · Relay ${r.relayVersion || '旧版'}` : '';
    el.textContent = `最新 ${r.latest} · 当前 ${r.current}${rText}`;
    toast(r.hasUpdate ? `发现新版本 ${r.latest}` : `已是最新版本 (${r.latest})`);
  } catch (e) {
    el.textContent = '检查失败';
    toast(e.message || '检查更新失败');
  }
}

async function updateBridge() {
  const btn = document.getElementById('btnUpdBridge');
  const ghProxy = document.getElementById('ghProxyInput').value.trim();
  btn.disabled = true;
  toast('正在下载新版 MeshDesk Bridge 并自动重启...');
  try {
    const res = await fetch('/local/update/bridge', {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ ghProxy })
    });
    const r = await res.json();
    if (!res.ok) throw new Error(r.error || '更新失败');
    toast(r.message || '更新成功，正在重启...');
    setTimeout(() => location.reload(), 3000);
  } catch (e) {
    toast(e.message || 'Bridge 更新失败');
    btn.disabled = false;
  }
}

async function updateRelay() {
  const btn = document.getElementById('btnUpdRelay');
  const ghProxy = document.getElementById('ghProxyInput').value.trim();
  btn.disabled = true;
  toast('正在指令云端 Relay 下载覆盖并重启...');
  try {
    const res = await fetch('/local/update/relay', {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ ghProxy })
    });
    const r = await res.json();
    if (!res.ok) throw new Error(r.error || '云端中继更新失败');
    toast(r.message || '云端中继更新成功，约 3 秒自动恢复');
  } catch (e) {
    toast(e.message || '云端中继更新失败');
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
