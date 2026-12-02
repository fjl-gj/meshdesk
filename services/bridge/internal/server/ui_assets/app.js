let curUri = '';
let expireMs = 0;

function toast(msg) {
  const el = document.getElementById('toast');
  el.textContent = msg;
  el.classList.add('show');
  setTimeout(() => el.classList.remove('show'), 2200);
}

function esc(s) {
  return String(s || '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}

async function loadState() {
  const s = await (await fetch('/local/state')).json();
  curUri = s.pairUri || '';
  expireMs = s.expiresUnixMs || (Date.now() + 120000);

  document.getElementById('meta').textContent = `${s.deviceName} · v${s.version}`;
  document.getElementById('kpiAgy').textContent = s.agySessionCount ?? 0;
  document.getElementById('kpiCdx').textContent = s.codexSessionCount ?? 0;
  document.getElementById('kpiDev').textContent = (s.devices || []).length;
  document.getElementById('qrImg').src = '/local/qr.png?t=' + Date.now();

  const agyCount = s.agySessionCount || 0;
  document.getElementById('provList').innerHTML = (s.providers || []).map(p => {
    let badge = '<span class="badge b-off">未安装 CLI</span>';
    let extra = '';
    if (p.available) {
      badge = '<span class="badge b-ok">CLI 在线</span>';
    } else if (p.id === 'antigravity' && agyCount > 0) {
      badge = `<span class="badge b-part">历史已同步 · 缺 agy CLI</span>`;
      extra = `<button class="sec sm" onclick="copyInstallAgy()">复制安装命令</button>`;
    }
    return `
      <div class="list-item">
        <div>
          <div style="font-weight:700">${esc(p.name)} <span class="hint">${esc(p.version || '')}</span></div>
          <div class="hint">${esc(p.description || '')}</div>
        </div>
        <div style="display:flex;align-items:center;gap:8px">${extra}${badge}</div>
      </div>`;
  }).join('');

  document.getElementById('dirList').innerHTML = (s.allowedDirs || []).map(d => `
    <div class="list-item">
      <span style="word-break:break-all;font-family:Consolas,monospace;font-size:12px">${esc(d)}</span>
      <button class="danger sm" onclick="removeDir(${JSON.stringify(d)})">移除</button>
    </div>`).join('');

  const devs = s.devices || [];
  document.getElementById('devList').innerHTML = devs.length ? devs.map(d => `
    <div class="list-item">
      <div>
        <div style="font-weight:600">${esc(d.name || d.id)}</div>
        <div class="hint">ID: ${esc(d.id)}</div>
      </div>
      <button class="danger sm" onclick="revokeDev('${esc(d.id)}')">吊销授权</button>
    </div>`).join('') : '<div class="hint">暂未绑定手机，请用左侧二维码扫码配对。</div>';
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
  toast('已复制 agy CLI 安装命令，请粘贴到 PowerShell 执行');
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
  toast('已吊销该手机授权');
}

setInterval(() => {
  const left = Math.max(0, Math.round((expireMs - Date.now()) / 1000));
  document.getElementById('expText').textContent = left > 0 ? `剩余 ${left}s` : '已过期，请刷新';
  document.getElementById('progBar').style.width = `${Math.min(100, (left / 120) * 100)}%`;
}, 1000);

loadState();
