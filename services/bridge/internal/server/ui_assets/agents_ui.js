// Agent Quick-Install, Host Env Check, Version Manager & First-Run Workspace Guide
(function () {
  window.__agentEnv = null;
  window.__agentUpdates = {};
  window.__agentInstallBusy = false;

  function openAgentUrl(url) {
    if (!url) return;
    if (typeof window.openExternal === 'function') {
      window.openExternal(null, url);
      return;
    }
    window.open(url, '_blank', 'noopener');
  }
  window.openAgentHomepage = openAgentUrl;

  function useCnNpmMirror() {
    const el = document.getElementById('optNpmCnMirror');
    return el ? el.checked : true;
  }

  function renderEnvBar(env) {
    const box = document.getElementById('agentEnvBar');
    if (!box || !env || !env.tools) return;
    const node = env.tools.node || {};
    const npm = env.tools.npm || {};
    const git = env.tools.git || {};
    const winget = env.tools.winget || {};
    const savedMirror = localStorage.getItem('meshdesk_npm_cn_mirror');
    const checked = savedMirror === null ? true : savedMirror === '1';

    const pill = (label, t) => {
      const cls = t.available ? 'env-ok' : 'env-miss';
      const v = t.available ? (String(t.version || '').split(/\s+/)[0] || '已安装') : '未安装';
      return `<span class="env-pill ${cls}"><i></i>${label}: ${esc(v)}</span>`;
    };

    let fixAct = '';
    if (!node.available || !npm.available) {
      if (winget.available) {
        fixAct += `<button class="btn primary sm" onclick="installAgentTarget('nodejs','Node.js LTS','install')">一键安装 Node.js</button>`;
      }
      fixAct += `<button class="btn sm" onclick="openAgentHomepage('https://nodejs.org/')">下载 Node.js</button>`;
    }

    box.style.display = 'flex';
    box.className = (!node.available || !npm.available) ? 'env-bar warn' : 'env-bar';
    box.innerHTML = `
      <div class="env-pills">
        ${pill('Node.js', node)}
        ${pill('npm', npm)}
        ${pill('Git', git)}
      </div>
      <div class="env-right">
        <label class="env-mirror" title="国内推荐使用 npmmirror 镜像加速安装与升级">
          <input type="checkbox" id="optNpmCnMirror" ${checked ? 'checked' : ''} onchange="localStorage.setItem('meshdesk_npm_cn_mirror', this.checked ? '1' : '0')" />
          <span>npmmirror 加速</span>
        </label>
        ${fixAct}
      </div>`;
  }

  window.loadAgentEnv = async function (forceRefresh = false) {
    try {
      const r = await fetch('/local/providers/env' + (forceRefresh ? '?refresh=1' : ''));
      if (!r.ok) return;
      window.__agentEnv = await r.json();
      renderEnvBar(window.__agentEnv);
    } catch (_) {}
  };

  window.checkAllAgentUpdates = async function (silent = false) {
    const btn = document.getElementById('btnCheckAgentUpdates');
    if (btn) { btn.disabled = true; btn.textContent = '检查中...'; }
    try {
      const r = await fetch('/local/providers/updates');
      const d = await r.json();
      if (!r.ok) throw new Error(d.error || 'HTTP ' + r.status);
      window.__agentUpdates = d.updates || {};
      const updCnt = Object.values(window.__agentUpdates).filter(u => u && u.hasUpdate).length;
      if (typeof window.rerenderProvidersList === 'function') window.rerenderProvidersList();
      if (!silent) {
        toast(updCnt > 0 ? `发现 ${updCnt} 个智能体可升级` : '所有受管 CLI 智能体均已是最新版本');
      }
    } catch (e) {
      if (!silent) toast('检查更新失败：' + (e.message || '网络异常'));
    } finally {
      if (btn) { btn.disabled = false; btn.textContent = '检查更新'; }
    }
  };

  window.closeAgentInstallModal = function () {
    if (window.__agentInstallBusy) {
      toast('正在安装中，请等待当前任务完成');
      return;
    }
    const m = document.getElementById('agentInstallModal');
    if (m) m.classList.remove('show');
  };

  window.installAgentTarget = async function (id, title, action = 'install', loginHint = '') {
    if (window.__agentInstallBusy) {
      toast('已有安装任务正在执行，请稍候');
      return;
    }
    const modal = document.getElementById('agentInstallModal');
    const titleEl = document.getElementById('agentInstallTitle');
    const statusEl = document.getElementById('agentInstallStatus');
    const logEl = document.getElementById('agentInstallLog');
    const hintEl = document.getElementById('agentInstallLoginHint');
    const closeBtn = document.getElementById('agentInstallCloseBtn');

    if (!modal || !logEl) return;
    window.__agentInstallBusy = true;
    const actText = action === 'upgrade' ? '升级' : '安装';
    titleEl.textContent = `${actText} ${title || id}`;
    statusEl.textContent = `正在${actText}...`;
    statusEl.className = 'mono muted';
    logEl.textContent = '';
    if (hintEl) { hintEl.style.display = 'none'; hintEl.innerHTML = ''; }
    if (closeBtn) closeBtn.disabled = true;
    modal.classList.add('show');

    const appendLog = (line) => {
      logEl.textContent += (logEl.textContent ? '\n' : '') + line;
      logEl.scrollTop = logEl.scrollHeight;
    };

    try {
      const resp = await fetch('/local/providers/install', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ id, action, useCnMirror: useCnNpmMirror() }),
      });
      const ct = resp.headers.get('content-type') || '';
      if (!resp.ok || !ct.includes('text/event-stream')) {
        const errData = await resp.json().catch(() => ({}));
        throw new Error(errData.error || ('HTTP ' + resp.status));
      }
      const reader = resp.body.getReader();
      const dec = new TextDecoder();
      let buf = '';
      let ok = false;
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        buf += dec.decode(value, { stream: true });
        const chunks = buf.split('\n\n');
        buf = chunks.pop() || '';
        for (const chunk of chunks) {
          const line = chunk.trim();
          if (!line.startsWith('data:')) continue;
          let evt;
          try { evt = JSON.parse(line.slice(5).trim()); } catch (_) { continue; }
          if (evt.type === 'log' && evt.text) appendLog(evt.text);
          else if (evt.type === 'status' && evt.text) statusEl.textContent = evt.text;
          else if (evt.type === 'error') {
            statusEl.textContent = evt.text || '安装失败';
            statusEl.className = 'mono state-warn';
            appendLog('[ERROR] ' + (evt.text || '安装失败'));
          } else if (evt.type === 'done') {
            ok = true;
            statusEl.textContent = evt.text || `${actText}成功`;
            statusEl.className = 'mono state-ok';
            appendLog('[OK] ' + (evt.text || `${actText}完成`));
            if (evt.env) { window.__agentEnv = evt.env; renderEnvBar(evt.env); }
            if (id !== 'nodejs' && window.__agentUpdates[id]) {
              window.__agentUpdates[id].hasUpdate = false;
            }
          }
        }
      }
      if (ok) {
        if (loginHint && hintEl) {
          hintEl.style.display = 'block';
          hintEl.innerHTML = `首次使用请在电脑终端运行 <code>${esc(loginHint)}</code> 完成账号登录，随后即可通过手机远程派活。`;
        }
        toast(`${title || id} ${actText}成功`);
        if (typeof window.loadState === 'function') await window.loadState(false, true);
      }
    } catch (e) {
      statusEl.textContent = '失败：' + (e.message || '未知错误');
      statusEl.className = 'mono state-warn';
      appendLog('[ERROR] ' + (e.message || '未知错误'));
    } finally {
      window.__agentInstallBusy = false;
      if (closeBtn) closeBtn.disabled = false;
    }
  };

  window.renderDownloadsDirHint = function (dirs) {
    const el = document.getElementById('downloadsDirHint');
    if (!el) return;
    const onlyDownloads = Array.isArray(dirs) && dirs.length === 1 &&
      /[\\/]downloads$/i.test(String(dirs[0] || '').trim());
    el.style.display = onlyDownloads ? 'flex' : 'none';
  };
})();

window.renderProvidersList = function () {
  const listEl = document.getElementById('provList');
  if (!listEl) return;
  const provs = window.__lastProviders || [];
  const sessCounts = window.__lastSessionCounts || {};
  const agyCnt = window.__lastAgyCount || 0;
  const updates = window.__agentUpdates || {};

  listEl.innerHTML = provs.map(p => {
    const models = (p.models || []).length;
    const sess = sessCounts[p.id] || 0;
    const parts = [];
    if (p.protocol) parts.push(p.protocol.toUpperCase());
    if (p.cleanVersion) parts.push('v' + esc(p.cleanVersion));
    else if (p.version) parts.push(esc(p.version));
    if (sess > 0) parts.push(`${sess} 会话`);
    if (models > 0) parts.push(`${models} 模型`);

    const upd = updates[p.id];
    const hasUpd = Boolean(p.available && upd && upd.hasUpdate && upd.latestVersion);
    const updBadge = hasUpd ? `<span class="upd-badge">→ v${esc(upd.latestVersion)}</span>` : '';

    const managed = p.protocol === 'acp' || p.protocol === 'app-server';
    let dot = '';
    let st = '<span>未安装</span>';
    let act = '';
    const safeName = esc(p.name || p.id).replace(/'/g, '&#39;');
    const safeLogin = esc(p.loginHint || '').replace(/'/g, '&#39;');
    const safeHome = esc(p.homepage || '').replace(/'/g, '&#39;');

    if (p.available) {
      if (hasUpd && p.installMethod === 'npm') {
        act += `<button class="btn primary sm" onclick="installAgentTarget('${esc(p.id)}','${safeName}','upgrade','${safeLogin}')">一键升级</button> `;
      } else if (p.installMethod === 'npm') {
        act += `<button class="btn sm" title="升级到最新版本" onclick="installAgentTarget('${esc(p.id)}','${safeName}','upgrade','${safeLogin}')">升级</button> `;
      }
      if (managed) {
        if (p.running) {
          dot = 'ok';
          st = `<span class="state-ok">运行中${p.pid ? ' #' + p.pid : ''}</span>`;
          act += `<button class="btn sm" onclick="stopProviderDaemon('${esc(p.id)}')">停止</button>`;
        } else {
          dot = '';
          st = '<span>待机</span>';
          act += `<button class="btn primary sm" onclick="startProviderDaemon('${esc(p.id)}')">启动</button>`;
        }
      } else {
        dot = 'ok';
        st = '<span class="state-ok">就绪</span>';
      }
    } else if (p.installMethod === 'npm') {
      act = `<button class="btn primary sm" onclick="installAgentTarget('${esc(p.id)}','${safeName}','install','${safeLogin}')">一键安装</button>`;
      if (safeHome) {
        act += ` <button class="btn sm" onclick="openAgentHomepage('${safeHome}')">官网</button>`;
      }
    } else if (p.id === 'antigravity' && agyCnt > 0) {
      dot = 'warn';
      st = '<span class="state-warn">缺 CLI</span>';
      act = '<button class="btn sm" onclick="copyInstallAgy()">安装命令</button>';
      if (safeHome) act += ` <button class="btn sm" onclick="openAgentHomepage('${safeHome}')">官网</button>`;
    } else if (safeHome) {
      act = `<button class="btn sm" onclick="openAgentHomepage('${safeHome}')">去官网下载</button>`;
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
          ${updBadge}
        </div>
        <div class="row-meta mono">
          <span>${parts.join(' · ')}</span>
          ${act}
          ${st}
        </div>
      </div>`;
  }).join('');
};
window.rerenderProvidersList = window.renderProvidersList;
if (Array.isArray(window.__lastProviders)) {
  window.renderProvidersList();
}
if (!window.__agentEnv && typeof window.loadAgentEnv === 'function') {
  window.loadAgentEnv(false);
}
