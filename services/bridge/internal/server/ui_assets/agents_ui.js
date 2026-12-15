// Agent Quick-Install, Host Env Check, Version Manager & First-Run Workspace Guide
(function () {
  window.__agentEnv = null;
  window.__agentUpdates = {};
  window.__agentInstallBusy = false;

  function openAgentUrl(url) {
    if (!url) return;
    if (typeof window.openExternal === 'function' && window.openExternal(null, url) === false) {
      return;
    }
    window.open(url, '_blank', 'noopener');
  }
  window.openAgentHomepage = openAgentUrl;

  function useCnNpmMirror() {
    const el = document.getElementById('optNpmCnMirror');
    return el ? el.checked : true;
  }

  window.switchAgentSubTab = function (tab) {
    if (tab !== 'deps') tab = 'apps';
    ['apps', 'deps'].forEach(k => {
      document.getElementById('agSubTab-' + k)?.classList.toggle('active', k === tab);
      document.getElementById('agPane-' + k)?.classList.toggle('active', k === tab);
      const act = document.getElementById('agActs-' + k);
      if (act) act.style.display = k === tab ? 'flex' : 'none';
    });
  };

  window.pickRuntimeDir = async function () {
    let dir = '';
    const api = typeof window.desktopApi === 'function' ? window.desktopApi() : null;
    if (api && typeof api.PickDirectory === 'function') {
      try { dir = await api.PickDirectory(); } catch (_) {}
    } else {
      const cur = (window.__agentEnv && window.__agentEnv.runtimeDir) || '';
      dir = window.prompt('输入内置运行时（Node.js / Git / CLI）安装目录：', cur) || '';
    }
    if (!dir || !dir.trim()) return;
    try {
      const r = await fetch('/local/providers/runtime-dir', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ runtimeDir: dir.trim() }),
      });
      const d = await r.json();
      if (!r.ok) throw new Error(d.error || 'HTTP ' + r.status);
      window.__agentEnv = d.env || window.__agentEnv;
      renderEnvBar(window.__agentEnv);
      toast('已更新运行环境目录：' + d.runtimeDir);
      if (typeof window.loadState === 'function') await window.loadState(false, true);
    } catch (e) {
      toast('设置目录失败：' + (e.message || '无写权限'));
    }
  };

  function renderEnvBar(env) {
    const box = document.getElementById('agentEnvBar');
    if (!box || !env || !env.tools) return;
    const node = env.tools.node || {};
    const npm = env.tools.npm || {};
    const git = env.tools.git || {};
    const savedMirror = localStorage.getItem('meshdesk_npm_cn_mirror');
    const checked = savedMirror === null ? true : savedMirror === '1';
    const mirrorEl = document.getElementById('optNpmCnMirror');
    if (mirrorEl) mirrorEl.checked = checked;

    const verOf = (t) => {
      if (!t.available) return '';
      const m = String(t.version || '').match(/\d+\.\d+\.\d+/);
      return m ? 'v' + m[0] : (String(t.version || '').split(/\s+/)[0] || '已安装');
    };

    const rows = [
      {
        name: 'Node.js',
        tag: 'LTS',
        desc: node.available ? (node.path || '已检测到系统或内置 Node.js') : '运行 CLI 智能体必备基础环境（免管理员便携安装）',
        t: node,
        action: node.available
          ? `<button class="btn sm ag-act-btn" onclick="installAgentTarget('nodejs','Node.js LTS','install')">更新内置</button>`
          : `<button class="btn primary sm ag-act-btn" onclick="installAgentTarget('nodejs','Node.js LTS','install')">一键配置</button>`,
      },
      {
        name: 'npm',
        tag: '包管理',
        desc: npm.available ? (npm.path || '已随 Node.js 就绪') : '随 Node.js 自动安装，用于一键安装与升级 CLI 工具',
        t: npm,
        action: npm.available
          ? `<span class="ag-act-placeholder">随 Node 就绪</span>`
          : `<button class="btn sm ag-act-btn" onclick="installAgentTarget('nodejs','Node.js LTS','install')">配置 Node</button>`,
      },
      {
        name: 'Git',
        tag: '版本控制',
        desc: git.available ? (git.path || '已检测到系统或内置 Git') : '用于手机端审阅代码 Diff 与安全提交',
        t: git,
        action: git.available
          ? `<span class="ag-act-placeholder">已就绪</span>`
          : `<button class="btn primary sm ag-act-btn" onclick="installAgentTarget('git','Git','install')">一键配置</button>`,
      },
    ];

    const rdir = env.runtimeDir || '';
    const needDep = !node.available || !npm.available || !git.available;
    const depDot = document.getElementById('depTabDot');
    if (depDot) depDot.style.display = needDep ? 'inline-block' : 'none';
    const navDot = document.getElementById('navAgentsDot');
    if (navDot) navDot.style.display = needDep ? 'inline-block' : 'none';
    const kpiEnv = document.getElementById('kpiEnvSummary');
    if (kpiEnv) {
      if (!needDep) {
        kpiEnv.innerHTML = `<i class="dot ok"></i><span class="mono">Node ${esc(verOf(node))} · Git</span><span class="ag-kpi-meta">已就绪</span>`;
      } else {
        const miss = [!node.available ? 'Node.js' : '', !git.available ? 'Git' : ''].filter(Boolean).join(' / ');
        kpiEnv.innerHTML = `<i class="dot warn"></i><span>缺少 ${esc(miss || '依赖')}</span><span class="ag-kpi-meta">去配置 ↗</span>`;
      }
    }

    const listHtml = rows.map(item => {
      const ok = Boolean(item.t.available);
      const stCls = ok ? 'ag-st-ok' : 'ag-st-warn';
      const stTxt = ok ? verOf(item.t) : '未安装';
      return `
        <div class="dep-row">
          <div class="ag-col-main">
            <div class="ag-name-wrap">
              <div class="ag-name-line">
                <span class="row-title">${item.name}</span>
                <span class="form-chip${ok ? ' on' : ''}">${item.tag}</span>
              </div>
              <div class="ag-sub mono" title="${esc(item.desc)}">${esc(item.desc)}</div>
            </div>
          </div>
          <div class="ag-col-status">
            <span class="ag-status ${stCls}"><i class="dot ${ok ? 'ok' : 'warn'}"></i>${esc(stTxt)}</span>
          </div>
          <div class="ag-col-action">${item.action}</div>
        </div>`;
    }).join('');

    box.style.display = 'block';
    box.innerHTML = `
      <div class="dep-list-hd">
        <span>依赖与路径（默认绿色随程序目录存放）</span>
        <span>状态</span>
        <span style="text-align:right">操作</span>
      </div>
      <div class="rows">${listHtml}</div>
      <div class="env-path-row" style="margin-top:10px">
        <span class="env-path-label">依赖存放目录</span>
        <code class="env-path-val mono" title="${esc(rdir)}">${esc(rdir)}</code>
        <button class="btn sm" type="button" onclick="pickRuntimeDir()">更改目录</button>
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

  window.checkSingleAgentUpdate = async function (id, name, btnEl) {
    if (!id) return;
    const oldText = btnEl ? btnEl.textContent : '';
    if (btnEl) { btnEl.disabled = true; btnEl.textContent = '…'; }
    try {
      const r = await fetch('/local/providers/updates?id=' + encodeURIComponent(id));
      const d = await r.json();
      if (!r.ok) throw new Error(d.error || 'HTTP ' + r.status);
      const upd = (d.updates || {})[id];
      if (upd) window.__agentUpdates[id] = upd;
      if (typeof window.rerenderProvidersList === 'function') window.rerenderProvidersList();
      if (upd && upd.error) {
        toast(`${name || id} 检查更新失败：${upd.error}`);
      } else if (upd && upd.hasUpdate && upd.latestVersion) {
        toast(`${name || id} 发现新版本 v${upd.latestVersion}，可点击「一键升级」`);
      } else {
        const cur = (upd && (upd.installedVersion || upd.latestVersion)) ? ` (v${upd.installedVersion || upd.latestVersion})` : '';
        toast(`${name || id} 已是最新版本${cur}`);
      }
    } catch (e) {
      toast(`${name || id} 检查更新失败：` + (e.message || '网络异常'));
    } finally {
      if (btnEl) { btnEl.disabled = false; btnEl.textContent = oldText; }
    }
  };

  window.checkAllAgentUpdates = async function (silent = false) {
    const provs = (window.__lastProviders || []).filter(p => p.available && p.installMethod === 'npm');
    if (provs.length === 0) {
      if (!silent) toast('当前尚未安装任何可托管的 CLI 智能体');
      return;
    }
    try {
      const r = await fetch('/local/providers/updates');
      const d = await r.json();
      if (!r.ok) throw new Error(d.error || 'HTTP ' + r.status);
      window.__agentUpdates = d.updates || {};
      const updCnt = Object.values(window.__agentUpdates).filter(u => u && u.hasUpdate).length;
      if (typeof window.rerenderProvidersList === 'function') window.rerenderProvidersList();
      if (!silent) {
        toast(updCnt > 0 ? `发现 ${updCnt} 个智能体可升级` : '已安装的 CLI 智能体均为最新版本');
      }
    } catch (e) {
      if (!silent) toast('检查更新失败：' + (e.message || '网络异常'));
    }
  };

  window.__agentInstallAbort = null;
  window.cancelAgentInstall = function () {
    if (window.__agentInstallAbort) {
      window.__agentInstallAbort.abort();
    }
  };

  window.closeAgentInstallModal = function () {
    if (window.__agentInstallBusy) {
      toast('安装进行中，可点击右下角「取消安装」中断');
      return;
    }
    const m = document.getElementById('agentInstallModal');
    if (m) m.classList.remove('show');
  };

  window.toggleAgentMoreMenu = function (id, e) {
    if (e) e.stopPropagation();
    const target = document.getElementById('agMoreMenu-' + id);
    const willShow = target && !target.classList.contains('show');
    document.querySelectorAll('.ag-more-menu.show').forEach(el => el.classList.remove('show'));
    if (willShow) target.classList.add('show');
  };
  document.addEventListener('click', () => {
    document.querySelectorAll('.ag-more-menu.show').forEach(el => el.classList.remove('show'));
  });
  document.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') {
      document.querySelectorAll('.ag-more-menu.show').forEach(el => el.classList.remove('show'));
    }
  });

  window.uninstallAgentTarget = function (id, title) {
    if (!confirm(`确定卸载托管目录中的 ${title || id} CLI？\n（卸载后可随时重新一键安装，不影响你的项目代码与历史会话）`)) return;
    window.installAgentTarget(id, title, 'uninstall', '');
  };

  window.openProviderTerminal = async function (id, title) {
    document.querySelectorAll('.ag-more-menu.show').forEach(el => el.classList.remove('show'));
    try {
      const r = await fetch('/local/providers/terminal', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ id: id || '' }),
      });
      const j = await r.json();
      if (!r.ok || j.error) throw new Error(j.error || 'HTTP ' + r.status);
      toast(window.t ? window.t(`已打开 ${title || id || 'MeshDesk'} 命令行终端`, `Opened terminal for ${title || id || 'MeshDesk'}`) : `已打开 ${title || id || 'MeshDesk'} 命令行终端`);
    } catch (e) {
      toast('打开终端失败：' + (e.message || e));
    }
  };

  window.installAgentTarget = async function (id, title, action = 'install', loginHint = '') {
    if (window.__agentInstallBusy) {
      toast('已有安装任务正在执行，请稍候');
      return;
    }
    const modal = document.getElementById('agentInstallModal');
    const titleEl = document.getElementById('agentInstallTitle');
    const statusEl = document.getElementById('agentInstallStatus');
    const timerEl = document.getElementById('agentInstallTimer');
    const progEl = document.getElementById('agentInstallProgress');
    const logEl = document.getElementById('agentInstallLog');
    const hintEl = document.getElementById('agentInstallLoginHint');
    const closeBtn = document.getElementById('agentInstallCloseBtn');
    const cancelBtn = document.getElementById('agentInstallCancelBtn');
    const doneBtn = document.getElementById('agentInstallDoneBtn');

    if (!modal || !logEl) return;
    window.__agentInstallBusy = true;
    const ctrl = new AbortController();
    window.__agentInstallAbort = ctrl;
    const actText = action === 'upgrade'
      ? '升级'
      : (action === 'reinstall'
          ? '重装'
          : (action === 'uninstall'
              ? '卸载'
              : (action === 'install_desktop' ? '安装桌面版' : '安装')));
    titleEl.textContent = `${actText} ${title || id}`;
    statusEl.textContent = `正在准备${actText}环境...`;
    statusEl.className = 'mono muted';
    if (progEl) progEl.className = 'install-progress running';
    const t0 = Date.now();
    if (timerEl) timerEl.textContent = '已用时 0s';
    const ticker = setInterval(() => {
      if (timerEl) timerEl.textContent = `已用时 ${Math.floor((Date.now() - t0) / 1000)}s`;
    }, 1000);
    logEl.textContent = `> 正在连接官方源并启动 ${title || id} ${actText}任务...`;
    if (hintEl) { hintEl.style.display = 'none'; hintEl.innerHTML = ''; }
    if (closeBtn) closeBtn.disabled = true;
    if (cancelBtn) { cancelBtn.style.display = 'inline-flex'; cancelBtn.disabled = false; }
    if (doneBtn) doneBtn.style.display = 'none';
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
        signal: ctrl.signal,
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
            if (progEl) progEl.className = 'install-progress fail';
            appendLog('[ERROR] ' + (evt.text || '安装失败'));
            if (evt.fallbackUrl && hintEl) {
              const safeUrl = esc(evt.fallbackUrl).replace(/'/g, '&#39;');
              hintEl.style.display = 'flex';
              hintEl.style.alignItems = 'center';
              hintEl.style.justifyContent = 'space-between';
              hintEl.style.gap = '10px';
              hintEl.innerHTML = `<span>自动安装未能完成，可直接前往官网下载官方安装程序：</span>`
                + `<button type="button" class="btn primary sm" style="flex-shrink:0" onclick="openAgentHomepage('${safeUrl}')">前往官网下载 ↗</button>`;
            }
          } else if (evt.type === 'done') {
            ok = true;
            statusEl.textContent = evt.text || `${actText}成功`;
            statusEl.className = 'mono state-ok';
            if (progEl) progEl.className = 'install-progress done';
            appendLog('[OK] ' + (evt.text || `${actText}完成`));
            if (evt.env) { window.__agentEnv = evt.env; renderEnvBar(evt.env); }
            if (id !== 'nodejs' && id !== 'git' && window.__agentUpdates[id]) {
              window.__agentUpdates[id].hasUpdate = false;
            }
          }
        }
      }
      if (ok) {
        if (loginHint && hintEl) {
          const safeId = esc(id).replace(/'/g, '&#39;');
          const safeTitle = esc(title || id).replace(/'/g, '&#39;');
          hintEl.style.display = 'flex';
          hintEl.style.alignItems = 'center';
          hintEl.style.justifyContent = 'space-between';
          hintEl.style.gap = '10px';
          hintEl.innerHTML = `<span>首次使用请在电脑终端运行 <code>${esc(loginHint)}</code> 完成账号登录，随后即可通过手机远程派活。</span>`
            + `<button type="button" class="btn sm" style="flex-shrink:0" onclick="openProviderTerminal('${safeId}','${safeTitle}')">打开终端</button>`;
        }
        toast(`${title || id} ${actText}成功`);
        if (typeof window.loadState === 'function') await window.loadState(false, true);
      }
    } catch (e) {
      const aborted = e && e.name === 'AbortError';
      statusEl.textContent = aborted ? '已取消安装' : ('失败：' + (e.message || '未知错误'));
      statusEl.className = 'mono state-warn';
      if (progEl) progEl.className = 'install-progress fail';
      appendLog(aborted ? '[CANCELLED] 用户已中止当前安装任务' : ('[ERROR] ' + (e.message || '未知错误')));
    } finally {
      clearInterval(ticker);
      window.__agentInstallBusy = false;
      window.__agentInstallAbort = null;
      if (closeBtn) closeBtn.disabled = false;
      if (cancelBtn) cancelBtn.style.display = 'none';
      if (doneBtn) doneBtn.style.display = 'inline-flex';
    }
  };

  window.renderDownloadsDirHint = function (dirs) {
    const el = document.getElementById('downloadsDirHint');
    const onlyDownloads = Array.isArray(dirs) && dirs.length === 1 &&
      /[\\/]downloads$/i.test(String(dirs[0] || '').trim());
    if (el) el.style.display = onlyDownloads ? 'flex' : 'none';
    const dot = document.getElementById('dirTabDot');
    if (dot) dot.style.display = onlyDownloads ? 'inline-block' : 'none';
    const sdot = document.getElementById('setDirDot');
    if (sdot) sdot.style.display = onlyDownloads ? 'inline-block' : 'none';
  };
})();

window.__openProviderCfgId = window.__openProviderCfgId || '';

window.toggleProviderConfigDrawer = function (id) {
  window.__openProviderCfgId = window.__openProviderCfgId === id ? '' : id;
  if (typeof window.renderProvidersList === 'function') window.renderProvidersList();
};

window.startSessionWithProvider = function (id) {
  if (typeof window.switchTab === 'function') window.switchTab('sessions');
  if (typeof window.openNewDesktopSessionModal === 'function') {
    window.openNewDesktopSessionModal(id);
  }
};

window.rescanOfficialSessions = async function () {
  try {
    if (typeof window.loadState === 'function') await window.loadState(true, true);
    if (typeof window.loadDesktopSessions === 'function') await window.loadDesktopSessions(true);
    toast('已重扫本机官方项目与会话');
  } catch (e) {
    toast('重扫失败：' + (e.message || e));
  }
};

window.saveProviderPrefs = async function (id, overridePatch) {
  const cur = (window.__lastProviders || []).find(x => x && x.id === id) || {};
  const deskBinEl = document.getElementById('agCfgDeskBin-' + id);
  const cliBinEl = document.getElementById('agCfgCliBin-' + id);
  const cmEl = document.getElementById('agCfgModels-' + id);
  const enEl = document.getElementById('agCfgEnabled-' + id);
  const payload = {
    id,
    disabled: overridePatch && typeof overridePatch.disabled === 'boolean'
      ? overridePatch.disabled
      : (enEl ? !enEl.checked : Boolean(cur.disabled)),
    binaryPath: overridePatch && typeof overridePatch.binaryPath === 'string'
      ? overridePatch.binaryPath
      : (cur.customBinaryPath || ''),
    preferredRuntime: overridePatch && typeof overridePatch.preferredRuntime === 'string'
      ? overridePatch.preferredRuntime
      : (cur.preferredRuntime || ''),
    desktopBinaryPath: overridePatch && typeof overridePatch.desktopBinaryPath === 'string'
      ? overridePatch.desktopBinaryPath
      : (deskBinEl ? deskBinEl.value.trim() : (cur.desktopBinaryPath || '')),
    cliBinaryPath: overridePatch && typeof overridePatch.cliBinaryPath === 'string'
      ? overridePatch.cliBinaryPath
      : (cliBinEl ? cliBinEl.value.trim() : (cur.cliBinaryPath || '')),
    customModels: overridePatch && Array.isArray(overridePatch.customModels)
      ? overridePatch.customModels
      : (cmEl ? cmEl.value.split(/[,，\n]+/).map(s => s.trim()).filter(Boolean) : (cur.customModels || [])),
    defaultModel: overridePatch && typeof overridePatch.defaultModel === 'string'
      ? overridePatch.defaultModel
      : (cur.defaultModel || ''),
  };
  try {
    const r = await fetch('/local/providers/prefs', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(payload),
    });
    const d = await r.json().catch(() => ({}));
    if (!r.ok || d.error) throw new Error(d.error || ('HTTP ' + r.status));
    if (Array.isArray(d.providers)) window.__lastProviders = d.providers;
    window.renderProvidersList();
    if (typeof window.renderDesktopSessions === 'function') window.renderDesktopSessions();
    toast('已保存智能体配置');
  } catch (e) {
    toast('保存失败：' + (e.message || e));
  }
};

window.pickProviderDefaultModel = function (id, modelId) {
  const cur = (window.__lastProviders || []).find(x => x && x.id === id) || {};
  const next = cur.defaultModel === modelId ? '' : modelId;
  window.saveProviderPrefs(id, { defaultModel: next });
};

function renderProviderConfigDrawer(p) {
  const id = esc(p.id);
  const models = Array.isArray(p.models) ? p.models : [];
  const customModelsStr = Array.isArray(p.customModels) ? p.customModels.join(', ') : '';
  const deskRT = p.desktopRuntime || {};
  const cliRT = p.cliRuntime || {};
  const prefRT = p.preferredRuntime || '';
  const managed = p.protocol === 'acp' || p.protocol === 'app-server';
  const rtOpts = [
    { v: '', label: '自动（按来源/版本）' },
    { v: 'desktop', label: '桌面版 Desktop' },
    { v: 'cli', label: '命令行 CLI' },
  ].map(o => `<button type="button" class="ag-rt-opt ${prefRT === o.v ? 'active' : ''}" onclick="saveProviderPrefs('${id}',{preferredRuntime:'${o.v}'})">${o.label}</button>`).join('');

  const modelChips = models.length
    ? models.map(m => {
        const mid = esc(m.id || m.name || '');
        const isDef = p.defaultModel && p.defaultModel === (m.id || m.name);
        return `<button type="button" class="ag-model-chip mono ${isDef ? 'is-def' : ''}" title="${isDef ? '点击取消默认模型' : '点击设为新建会话默认模型'}" onclick="pickProviderDefaultModel('${id}','${mid.replace(/'/g, '&#39;')}')">${isDef ? '★ ' : ''}${mid}</button>`;
      }).join('')
    : '<span class="muted" style="font-size:12px">暂无自动发现的模型，可在下方手动添加模型 ID</span>';

  const daemonBtn = managed && p.available && !p.disabled
    ? (p.running
        ? `<button class="btn sm" type="button" onclick="stopProviderDaemon('${id}',this)">停止常驻服务</button>`
        : `<button class="btn sm" type="button" onclick="startProviderDaemon('${id}',this)">预热官方服务</button>`)
    : '';

  return `
    <div class="ag-cfg-drawer">
      <div class="ag-cfg-row">
        <div class="ag-cfg-label">
          <div class="ag-cfg-title">在工作台与手机端启用</div>
          <div class="ag-cfg-desc">直接接管已登录的官方服务与真实会话；关闭后不在会话与 MeshDesk Go 显示</div>
        </div>
        <div style="display:flex;align-items:center;gap:8px;flex-shrink:0">
          ${daemonBtn}
          <button class="btn sm" type="button" onclick="rescanOfficialSessions()">重扫官方会话</button>
          <input id="agCfgEnabled-${id}" class="pref-toggle" type="checkbox" ${p.disabled ? '' : 'checked'} onchange="saveProviderPrefs('${id}',{disabled:!this.checked})" />
        </div>
      </div>
      <div class="ag-cfg-row">
        <div class="ag-cfg-label">
          <div class="ag-cfg-title">新建会话默认执行引擎</div>
          <div class="ag-cfg-desc">已有历史会话续聊时始终自动跟随原来源形态（Desktop / CLI），互不串台</div>
        </div>
        <div class="ag-rt-seg" role="group" aria-label="默认执行引擎">${rtOpts}</div>
      </div>
      <div class="ag-rt-grid">
        <div class="ag-rt-card">
          <div class="ag-rt-card-hd">
            <span class="ag-cfg-title">Desktop 桌面版</span>
            <span class="ag-rt-stat ${deskRT.available ? 'ok' : ''}">${deskRT.available ? ('已检测' + (deskRT.version ? ' · v' + esc(deskRT.version) : '')) : '未检测到'}</span>
          </div>
          <div class="ag-cfg-inrow">
            <input id="agCfgDeskBin-${id}" class="mono ag-cfg-in" value="${esc(p.desktopBinaryPath || '')}" placeholder="${esc(deskRT.binaryPath || '自动探测桌面端路径')}" />
            ${p.desktopBinaryPath ? `<button class="btn sm" type="button" onclick="saveProviderPrefs('${id}',{desktopBinaryPath:''})">自动</button>` : ''}
          </div>
        </div>
        <div class="ag-rt-card">
          <div class="ag-rt-card-hd">
            <span class="ag-cfg-title">CLI 命令行版</span>
            <span class="ag-rt-stat ${cliRT.available ? 'ok' : ''}">${cliRT.available ? ('已检测' + (cliRT.version ? ' · v' + esc(cliRT.version) : '')) : '未检测到'}</span>
          </div>
          <div class="ag-cfg-inrow">
            <input id="agCfgCliBin-${id}" class="mono ag-cfg-in" value="${esc(p.cliBinaryPath || '')}" placeholder="${esc(cliRT.binaryPath || '自动探测 CLI 路径（如 nvm / mise）')}" />
            ${p.cliBinaryPath ? `<button class="btn sm" type="button" onclick="saveProviderPrefs('${id}',{cliBinaryPath:''})">自动</button>` : ''}
          </div>
        </div>
      </div>
      <div class="ag-cfg-field">
        <div class="ag-cfg-title">可用模型 <span class="muted" style="font-weight:400">(${models.length} 个 · 点击设为默认模型)</span></div>
        <div class="ag-model-chips">${modelChips}</div>
        <div class="ag-cfg-inrow" style="margin-top:8px">
          <input id="agCfgModels-${id}" class="mono ag-cfg-in" value="${esc(customModelsStr)}" placeholder="追加自定义 / 中转模型 ID（逗号分隔，如 o4-mini, claude-opus-4-6）" />
          <button class="btn primary sm" type="button" onclick="saveProviderPrefs('${id}')">保存配置</button>
        </div>
      </div>
    </div>`;
}

let __studioConfirmCb = null;
window.openStudioConfirm = function ({ title, desc, okText = '确认', danger = false, onConfirm }) {
  __studioConfirmCb = typeof onConfirm === 'function' ? onConfirm : null;
  const t = document.getElementById('agConfirmTitle');
  const d = document.getElementById('agConfirmDesc');
  const ok = document.getElementById('agConfirmOkBtn');
  if (t) t.textContent = title || '确认操作';
  if (d) d.textContent = desc || '';
  if (ok) {
    ok.textContent = okText || '确认';
    ok.className = danger ? 'btn danger' : 'btn primary';
  }
  document.getElementById('agConfirmModal')?.classList.add('show');
};
window.closeStudioConfirm = function () {
  __studioConfirmCb = null;
  document.getElementById('agConfirmModal')?.classList.remove('show');
};
window.runStudioConfirmOk = function () {
  const cb = __studioConfirmCb;
  window.closeStudioConfirm();
  if (cb) cb();
};
window.confirmProviderChipAction = function (kind, id, title, extra) {
  if (kind === 'install_desktop') {
    window.openStudioConfirm({
      title: `安装 ${title} 桌面版`,
      desc: `将从官方源下载并安装 ${title} 桌面客户端，安装过程可能需要数分钟，是否继续？`,
      okText: '确认安装',
      onConfirm: () => window.installAgentTarget(id, title, 'install_desktop', ''),
    });
  } else if (kind === 'install_cli') {
    window.openStudioConfirm({
      title: `安装 ${title} CLI 版`,
      desc: `将在本机便携运行环境中安装 ${title} 命令行工具（CLI），是否继续？`,
      okText: '确认安装',
      onConfirm: () => window.installAgentTarget(id, title, 'install', extra || ''),
    });
  } else if (kind === 'terminal') {
    window.openStudioConfirm({
      title: `打开 ${title} 终端`,
      desc: `将在本机打开命令行终端窗口，并自动注入 ${title} 所需的内置 PATH 运行环境，是否继续？`,
      okText: '打开终端',
      onConfirm: () => window.openProviderTerminal(id, title),
    });
  } else if (kind === 'homepage') {
    window.openStudioConfirm({
      title: `前往 ${title} 官网`,
      desc: `将在系统默认浏览器中打开官方下载页（${extra || ''}），是否继续？`,
      okText: '前往官网 ↗',
      onConfirm: () => window.openAgentHomepage(extra || ''),
    });
  }
};

window.renderProvidersList = function () {
  const listEl = document.getElementById('provList');
  if (!listEl) return;
  const provs = window.__lastProviders || [];
  const sessCounts = window.__lastSessionCounts || {};
  const projCounts = window.__lastProjectCounts || {};
  const agyCnt = window.__lastAgyCount || 0;
  const updates = window.__agentUpdates || {};

  const readyCnt = provs.filter(p => p.available).length;
  const badgeEl = document.getElementById('agentCountBadge');
  if (badgeEl) badgeEl.textContent = `${readyCnt}/${provs.length}`;

  const kpiReady = document.getElementById('kpiReadyApps');
  if (kpiReady) kpiReady.textContent = `${readyCnt} / ${provs.length}`;
  const kpiModels = document.getElementById('kpiModelTotal');
  if (kpiModels) {
    const modelTotal = provs.filter(p => p.available).reduce((acc, p) => acc + ((p.models || []).length), 0);
    kpiModels.textContent = modelTotal > 0 ? `${modelTotal} 个` : '0 个';
  }
  const kpiSess = document.getElementById('kpiSessTotal');
  if (kpiSess) {
    const sessTotal = Object.values(sessCounts).reduce((a, b) => a + (Number(b) || 0), 0);
    kpiSess.textContent = String(sessTotal);
  }

  const renderRow = (p) => {
    const models = (p.models || []).length;
    const sess = sessCounts[p.id] || 0;
    const projs = projCounts[p.id] || 0;
    const safeName = esc(p.name || p.id).replace(/'/g, '&#39;');
    const safeLogin = esc(p.loginHint || '').replace(/'/g, '&#39;');
    const safeHome = esc(p.homepage || '').replace(/'/g, '&#39;');
    const canCliInstall = p.installMethod === 'npm' || p.installMethod === 'script';

    const desktopChip = p.hasDesktop
      ? `<span class="form-chip on" title="已检测到桌面版"><i class="chip-dot"></i>桌面版</span>`
      : (p.desktopInstallable
          ? `<button type="button" class="form-chip clickable installable" title="点击安装 ${safeName} 桌面版（将弹出确认）" onclick="confirmProviderChipAction('install_desktop','${esc(p.id)}','${safeName}','')">↓ 桌面版</button>`
          : (safeHome
              ? `<button type="button" class="form-chip clickable installable" title="点击前往官网下载桌面版（将弹出确认）" onclick="confirmProviderChipAction('homepage','${esc(p.id)}','${safeName}','${safeHome}')">↗ 官网</button>`
              : `<span class="form-chip" title="未检测到桌面版">桌面版</span>`));

    const cliChip = p.hasCli
      ? `<button type="button" class="form-chip on clickable" title="点击打开 ${safeName} 终端（将弹出确认）" onclick="confirmProviderChipAction('terminal','${esc(p.id)}','${safeName}','')"><i class="chip-dot"></i>CLI版</button>`
      : (canCliInstall
          ? `<button type="button" class="form-chip clickable installable" title="点击安装命令行 CLI 版（将弹出确认）" onclick="confirmProviderChipAction('install_cli','${esc(p.id)}','${safeName}','${safeLogin}')">↓ CLI版</button>`
          : (safeHome
              ? `<button type="button" class="form-chip clickable installable" title="前往官网获取命令行 CLI 版（将弹出确认）" onclick="confirmProviderChipAction('homepage','${esc(p.id)}','${safeName}','${safeHome}')">↗ CLI版</button>`
              : `<span class="form-chip" title="未检测到命令行 CLI 版">CLI版</span>`));

    const subParts = [];
    if (p.cleanVersion) subParts.push('v' + esc(p.cleanVersion));
    else if (p.version) subParts.push(esc(p.version));
    if (models > 0) subParts.push(`${models} 模型`);
    if (projs > 0) subParts.push(`${projs} 项目`);
    if (sess > 0) {
      subParts.push(`<button type="button" class="ag-sub-link" title="前往会话页查看 ${safeName} 的官方会话" onclick="jumpToProviderSessions('${esc(p.id)}')">${sess} 会话 ↗</button>`);
    }
    const subPlain = [p.cleanVersion ? ('v' + p.cleanVersion) : (p.version || ''), models > 0 ? `${models} 模型` : '', projs > 0 ? `${projs} 项目` : '', sess > 0 ? `${sess} 会话` : ''].filter(Boolean).join(' · ');

    const upd = updates[p.id];
    const hasUpd = Boolean(p.available && upd && upd.hasUpdate && upd.latestVersion);
    const updBadge = hasUpd ? `<span class="upd-badge">→ v${esc(upd.latestVersion)}</span>` : '';

    const managed = p.protocol === 'acp' || p.protocol === 'app-server';
    const isDisabled = Boolean(p.disabled);
    const isCfgOpen = window.__openProviderCfgId === p.id;
    let dot = '';
    let stText = '未安装';
    let stCls = 'ag-st-off';
    let primaryBtn = '';

    if (isDisabled) {
      dot = ''; stText = '已停用'; stCls = 'ag-st-off';
      primaryBtn = `<button class="btn sm ag-act-btn" type="button" onclick="saveProviderPrefs('${esc(p.id)}',{disabled:false})">重新启用</button>`;
    } else if (p.available) {
      if (managed && p.running) {
        dot = 'ok'; stText = '运行中'; stCls = 'ag-st-ok';
      } else if (hasUpd && p.installMethod === 'npm') {
        dot = 'ok'; stText = '可升级'; stCls = 'ag-st-ok';
      } else {
        dot = 'ok'; stText = '已就绪'; stCls = 'ag-st-ok';
      }
      if (hasUpd && p.installMethod === 'npm') {
        primaryBtn = `<button class="btn primary sm ag-act-btn" type="button" onclick="installAgentTarget('${esc(p.id)}','${safeName}','upgrade','${safeLogin}')">一键升级</button>`;
      } else {
        primaryBtn = `<button class="btn sm ag-act-btn" type="button" title="前往工作台使用 ${safeName} 新建会话" onclick="startSessionWithProvider('${esc(p.id)}')">新建会话</button>`;
      }
    } else if (canCliInstall) {
      if (p.hasDesktop || sess > 0) {
        dot = 'warn'; stText = '仅桌面历史'; stCls = 'ag-st-warn';
      }
      primaryBtn = `<button class="btn primary sm ag-act-btn" type="button" onclick="installAgentTarget('${esc(p.id)}','${safeName}','install','${safeLogin}')">${(p.hasDesktop || sess > 0) ? '安装 CLI' : '一键安装'}</button>`;
    } else if (safeHome) {
      if (p.hasDesktop || sess > 0) {
        dot = 'warn'; stText = '仅桌面历史'; stCls = 'ag-st-warn';
      }
      primaryBtn = `<button class="btn sm ag-act-btn" type="button" onclick="openAgentHomepage('${safeHome}')">官网下载</button>`;
    }

    const cfgBtn = `<button type="button" class="ag-icon-btn ${isCfgOpen ? 'active' : ''}" title="配置路径、模型与启停状态" aria-expanded="${isCfgOpen}" onclick="toggleProviderConfigDrawer('${esc(p.id)}')"><svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="3"/><path d="M19.4 15a1.65 1.65 0 0 0 .33 1.82l.06.06a2 2 0 1 1-2.83 2.83l-.06-.06a1.65 1.65 0 0 0-1.82-.33 1.65 1.65 0 0 0-1 1.51V21a2 2 0 0 1-4 0v-.09a1.65 1.65 0 0 0-1-1.51 1.65 1.65 0 0 0-1.82.33l-.06.06a2 2 0 1 1-2.83-2.83l.06-.06a1.65 1.65 0 0 0 .33-1.82 1.65 1.65 0 0 0-1.51-1H3a2 2 0 0 1 0-4h.09a1.65 1.65 0 0 0 1.51-1 1.65 1.65 0 0 0-.33-1.82l-.06-.06a2 2 0 1 1 2.83-2.83l.06.06a1.65 1.65 0 0 0 1.82.33H9a1.65 1.65 0 0 0 1-1.51V3a2 2 0 0 1 4 0v.09a1.65 1.65 0 0 0 1 1.51 1.65 1.65 0 0 0 1.82-.33l.06-.06a2 2 0 1 1 2.83 2.83l-.06.06a1.65 1.65 0 0 0-.33 1.82V9c.26.6.85 1 1.51 1H21a2 2 0 0 1 0 4h-.09a1.65 1.65 0 0 0-1.51 1z"/></svg></button>`;

    let auxBtn = cfgBtn;
    if (p.custom) {
      auxBtn = `${cfgBtn}<button class="ag-icon-btn danger" title="删除自定义智能体" onclick="deleteCustomAcp('${esc(p.id)}')">×</button>`;
    } else if (p.available) {
      const mItems = [];
      if (managed && !isDisabled) {
        if (p.running) mItems.push(`<button type="button" class="ag-more-item" onclick="stopProviderDaemon('${esc(p.id)}',this)">停止常驻服务</button>`);
        else mItems.push(`<button type="button" class="ag-more-item" onclick="startProviderDaemon('${esc(p.id)}',this)">后台预热常驻</button>`);
      }
      if (p.hasCli) mItems.push(`<button type="button" class="ag-more-item" onclick="openProviderTerminal('${esc(p.id)}','${safeName}')">打开终端</button>`);
      if (p.installMethod === 'npm') mItems.push(`<button type="button" class="ag-more-item" onclick="checkSingleAgentUpdate('${esc(p.id)}','${safeName}')">检查更新</button>`);
      if (canCliInstall) mItems.push(`<button type="button" class="ag-more-item" onclick="installAgentTarget('${esc(p.id)}','${safeName}','reinstall','${safeLogin}')">覆盖重装</button>`);
      if (safeHome) mItems.push(`<button type="button" class="ag-more-item" onclick="openAgentHomepage('${safeHome}')">前往官网 ↗</button>`);
      if (p.installMethod === 'npm') {
        mItems.push(`<div class="ag-more-sep"></div>`);
        mItems.push(`<button type="button" class="ag-more-item danger" onclick="uninstallAgentTarget('${esc(p.id)}','${safeName}')">卸载 CLI</button>`);
      }
      if (mItems.length) {
        auxBtn = `${cfgBtn}<div class="ag-more-wrap"><button type="button" class="ag-icon-btn" title="更多操作" onclick="toggleAgentMoreMenu('${esc(p.id)}',event)">⋯</button><div class="ag-more-menu" id="agMoreMenu-${esc(p.id)}" role="menu">${mItems.join('')}</div></div>`;
      }
    }

    const nameHtml = safeHome
      ? `<a class="row-title ag-name-link" href="${safeHome}" title="点击访问 ${safeName} 官网" onclick="event.preventDefault();openAgentHomepage('${safeHome}')">${esc(p.name)}</a>`
      : `<span class="row-title">${esc(p.name)}</span>`;

    const drawerHtml = isCfgOpen ? renderProviderConfigDrawer(p) : '';

    return `
      <div class="agent-item-wrap ${isDisabled ? 'is-disabled' : ''} ${isCfgOpen ? 'cfg-open' : ''}">
        <div class="agent-row">
          <div class="ag-col-main">
            ${agentLogoSvg(p.id, 34)}
            <div class="ag-name-wrap">
              <div class="ag-name-line">${nameHtml}${updBadge}${p.defaultModel ? `<span class="ag-def-tag mono" title="默认模型">${esc(p.defaultModel)}</span>` : ''}</div>
              <div class="ag-sub mono" title="${esc(subPlain)}">${subParts.join(' · ') || '支持一键安装 CLI 或接入桌面端'}</div>
            </div>
          </div>
          <div class="ag-col-forms">${desktopChip}${cliChip}</div>
          <div class="ag-col-status">
            <span class="ag-status ${stCls}"><i class="dot ${dot}"></i>${stText}</span>
          </div>
          <div class="ag-col-action">${auxBtn}${primaryBtn}</div>
        </div>
        ${drawerHtml}
      </div>`;
  };

  listEl.innerHTML = provs.map(renderRow).join('');
};
window.rerenderProvidersList = window.renderProvidersList;
if (Array.isArray(window.__lastProviders)) {
  window.renderProvidersList();
}
if (!window.__agentEnv && typeof window.loadAgentEnv === 'function') {
  window.loadAgentEnv(false);
}
