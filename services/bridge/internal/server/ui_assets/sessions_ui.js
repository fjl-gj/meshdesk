(() => {
  let deskSessions = [];
  let activeSessId = '';
  let activeProviderFilter = 'all';
  let provMenuOpen = false;
  const collapsedProjects = new Set();
  const provExpandOverrides = new Map();
  const projectExpandOverrides = new Map();
  let deskMsgs = [];
  let deskQueue = [];
  let liveES = null;
  let liveStreaming = false;
  let pollTimer = null;
  let hubES = null;
  let hubConnected = false;

  function escHtml(s) {
    return String(s || '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  }

  function renderInlineMd(text) {
    return String(text || '')
      .replace(/`([^`\n]+)`/g, '<code>$1</code>')
      .replace(/\*\*([^*\n]+)\*\*/g, '<strong>$1</strong>');
  }

  function renderLiteMarkdown(raw) {
    const blocks = [];
    let s = escHtml(raw || '');
    s = s.replace(/```[^\n]*\n([\s\S]*?)```/g, (_, code) => {
      blocks.push('<pre><code>' + code + '</code></pre>');
      return '@@BLOCK_' + (blocks.length - 1) + '@@';
    });
    // Render GFM pipe tables cleanly
    const lines = s.split('\n');
    const out = [];
    const isSep = (ln) => /^\s*\|?(\s*:?-{3,}:?\s*\|)+\s*:?-{3,}:?\s*\|?\s*$/.test(ln);
    const splitCells = (ln) => ln.trim().replace(/^\|/, '').replace(/\|$/, '').split('|').map(c => renderInlineMd(c.trim()));
    for (let i = 0; i < lines.length; i++) {
      if (i + 1 < lines.length && lines[i].includes('|') && isSep(lines[i + 1])) {
        const heads = splitCells(lines[i]);
        i += 2;
        const bodyRows = [];
        while (i < lines.length && lines[i].includes('|') && lines[i].trim() !== '') {
          bodyRows.push(splitCells(lines[i]));
          i++;
        }
        i--;
        const thead = '<thead><tr>' + heads.map(h => `<th>${h}</th>`).join('') + '</tr></thead>';
        const tbody = bodyRows.length
          ? '<tbody>' + bodyRows.map(r => '<tr>' + heads.map((_, idx) => `<td>${r[idx] || ''}</td>`).join('') + '</tr>').join('') + '</tbody>'
          : '';
        blocks.push(`<div class="dmsg-tbl-wrap"><table class="dmsg-tbl">${thead}${tbody}</table></div>`);
        out.push('@@BLOCK_' + (blocks.length - 1) + '@@');
        continue;
      }
      out.push(lines[i]);
    }
    s = out.join('\n');
    s = renderInlineMd(s);
    s = s.replace(/^###\s+(.+)$/gm, '<h3>$1</h3>');
    s = s.replace(/^##\s+(.+)$/gm, '<h2>$1</h2>');
    s = s.replace(/^#\s+(.+)$/gm, '<h1>$1</h1>');
    s = s.replace(/^\s*---+\s*$/gm, '<hr class="dmsg-hr" />');
    s = s.replace(/@@BLOCK_(\d+)@@/g, (_, idx) => blocks[Number(idx)] || '');
    return s;
  }

  function setLiveState(running, hint = '') {
    liveStreaming = running;
    const badge = document.getElementById('deskLiveBadge');
    const stopBtn = document.getElementById('deskBtnStop');
    const steerBtn = document.getElementById('deskBtnSteer');
    const sendBtn = document.getElementById('deskBtnSend');
    const statusEl = document.getElementById('deskChatStatus');
    if (badge) badge.style.display = running ? 'inline-flex' : 'none';
    if (stopBtn) stopBtn.style.display = running ? 'inline-flex' : 'none';
    if (steerBtn) steerBtn.style.display = running ? 'inline-flex' : 'none';
    if (sendBtn) sendBtn.textContent = running ? (window.t ? window.t('排队', 'Queue') : '排队') : (window.t ? window.t('发送', 'Send') : '发送');
    if (statusEl) statusEl.textContent = hint || '';
  }

  function closeLiveES() {
    if (liveES) { liveES.close(); liveES = null; }
  }

  function renderQueue() {
    const box = document.getElementById('deskQueueBox');
    if (!box) return;
    if (!deskQueue.length) {
      box.style.display = 'none';
      box.innerHTML = '';
      return;
    }
    box.style.display = 'block';
    const rows = deskQueue.slice(0, 4).map((q, i) => {
      const tag = q.source === 'mobile' ? '[手机] ' : (q.source === 'desktop' ? '[桌面] ' : '');
      return `<div class="sess-q-item"><span class="muted mono">${i + 1}.</span><span class="sess-q-text">${escHtml(tag + (q.prompt || ''))}</span><button class="link-btn" onclick="removeDesktopQueue('${escHtml(q.id)}')">×</button></div>`;
    }).join('');
    box.innerHTML = `<div class="sess-q-hd"><span>待发送队列 (${deskQueue.length})</span><button class="link-btn" onclick="removeDesktopQueue('')">清空</button></div>${rows}`;
  }

  function normalizeToolItems(m) {
    const out = [];
    if (Array.isArray(m.tools) && m.tools.length) {
      for (const t of m.tools) out.push(String(t));
    } else if (Array.isArray(m.toolSteps) && m.toolSteps.length) {
      for (const st of m.toolSteps) {
        const name = (st && st.toolName) || 'tool';
        const sum = (st && st.summary) ? ': ' + st.summary : '';
        out.push(name + sum);
      }
    }
    return out;
  }

  function renderTraceHtml(m) {
    const thought = String(m.thought || '').trim();
    const tools = normalizeToolItems(m);
    if (!thought && !tools.length) return '';
    const parts = [];
    if (thought) parts.push('思考推理');
    if (tools.length) parts.push(`${tools.length} 步工具调用`);
    let inner = '';
    if (thought) {
      inner += `<div class="dmsg-thought">${escHtml(thought)}</div>`;
    }
    if (tools.length) {
      inner += '<div class="dmsg-tools mono">' + tools.map(t => '▸ ' + escHtml(t)).join('<br/>') + '</div>';
    }
    return `<details class="dmsg-trace"><summary>${escHtml(parts.join(' · '))}</summary>${inner}</details>`;
  }

  function renderMsgs() {
    const box = document.getElementById('deskChatMsgs');
    if (!box) return;
    if (!deskMsgs.length) {
      box.innerHTML = '<div class="empty">暂无消息，在下方输入指令即可与手机端同步执行</div>';
      return;
    }
    box.innerHTML = deskMsgs.map(m => {
      const cls = m.role === 'user' ? 'user' : (m.role === 'error' ? 'error' : 'assistant');
      const trace = cls === 'assistant' ? renderTraceHtml(m) : '';
      const body = cls === 'assistant' ? renderLiteMarkdown(m.content || '') : escHtml(m.content || '');
      return `<div class="dmsg ${cls}">${trace}${body}</div>`;
    }).join('');
    box.scrollTop = box.scrollHeight;
  }

  const folderSvg = '<svg class="sess-proj-ic" viewBox="0 0 24 24"><path d="M4 20h16a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.93a2 2 0 0 1-1.66-.9l-.82-1.2A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13c0 1.1.9 2 2 2Z"/></svg>';
  const chevSvg = '<svg class="sess-proj-chev" viewBox="0 0 24 24"><polyline points="6 9 12 15 18 9"/></svg>';
  const miniFolderSvg = '<svg viewBox="0 0 24 24"><path d="M4 20h16a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.93a2 2 0 0 1-1.66-.9l-.82-1.2A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13c0 1.1.9 2 2 2Z"/></svg>';
  const PROV_ORDER = ['antigravity', 'codex', 'dsh', 'workbuddy', 'claude'];

  function logoOf(id, sz) {
    return typeof window.agentLogoSvg === 'function' ? window.agentLogoSvg(id, sz) : '';
  }
  function nameOf(id) {
    return typeof window.agentDisplayName === 'function' ? window.agentDisplayName(id) : (id || 'ACP');
  }
  function fmtSessTime(iso) {
    if (!iso) return '';
    const t = Date.parse(iso);
    if (!Number.isFinite(t) || t <= 0) return '';
    const d = Math.max(0, Math.floor((Date.now() - t) / 1000));
    if (d < 60) return '刚刚';
    if (d < 3600) return Math.floor(d / 60) + 'm';
    if (d < 86400) return Math.floor(d / 3600) + 'h';
    const dt = new Date(t);
    return `${String(dt.getMonth() + 1).padStart(2, '0')}-${String(dt.getDate()).padStart(2, '0')}`;
  }

  window.toggleSessProvMenu = function (e) {
    if (e) e.stopPropagation();
    provMenuOpen = !provMenuOpen;
    const m = document.getElementById('sessProvMenu');
    if (m) m.classList.toggle('show', provMenuOpen);
  };

  window.setDesktopProviderFilter = function (pid) {
    activeProviderFilter = pid || 'all';
    provMenuOpen = false;
    window.renderDesktopSessions();
  };

  window.jumpToProviderSessions = function (pid) {
    activeProviderFilter = pid || 'all';
    if (pid) provExpandOverrides.set(pid, true);
    provMenuOpen = false;
    if (typeof window.switchTab === 'function') window.switchTab('sessions');
    window.renderDesktopSessions();
  };

  window.toggleDesktopProviderGroup = function (pid) {
    const btn = document.querySelector(`#desktopSessList .sess-prov-hd[data-pid="${CSS.escape(pid)}"]`);
    const currentlyCollapsed = btn ? btn.classList.contains('collapsed') : true;
    provExpandOverrides.set(pid, currentlyCollapsed);
    window.renderDesktopSessions();
  };

  function isUngroupedProj(name) {
    const n = String(name || '').trim().toLowerCase();
    return !n || n === '未分组' || n === 'ungrouped' || n === '默认工作区' || n === 'default workspace';
  }

  function renderSessItemHtml(s, flat = false) {
    const active = s.id === activeSessId ? 'active' : '';
    const indicator = s.hasPendingApproval
      ? '<i class="dot warn wb-pulse" title="等待审批确认"></i>'
      : s.running
        ? '<i class="dot info wb-pulse" title="运行中"></i>'
        : (flat ? '' : '<i class="sess-leaf-dot"></i>');
    const wtBadge = s.worktreeBranch ? `<span class="wb-wt-tag mono" title="隔离 Worktree 分支: ${escHtml(s.worktreeBranch)}">${escHtml(s.worktreeBranch)}</span>` : '';
    const when = fmtSessTime(s.updatedAt);
    return `<div class="sess-item ${flat ? 'sess-item-flat ' : ''}${active}" title="${escHtml(s.title || s.id)}" onclick="openDesktopSession('${escHtml(s.id)}')">
      ${indicator}
      <span class="sess-item-title">${escHtml(s.title || s.id)}</span>
      ${wtBadge}
      ${when ? `<span class="sess-item-time">${escHtml(when)}</span>` : ''}
    </div>`;
  }

  window.toggleAllDesktopProjects = function () {
    const provBtns = Array.from(document.querySelectorAll('#desktopSessList .sess-prov-hd'));
    const projBtns = Array.from(document.querySelectorAll('#desktopSessList .sess-proj-hd, #desktopSessList .sess-ungrouped-hd'));
    const anyOpen = projBtns.some(el => !el.classList.contains('collapsed')) ||
      (provBtns.length > 0 && projBtns.length === 0 && provBtns.some(el => !el.classList.contains('collapsed')));
    for (const el of provBtns) {
      const pid = el.dataset.pid;
      if (pid) provExpandOverrides.set(pid, !anyOpen);
    }
    for (const el of projBtns) {
      const key = el.dataset.projKey;
      if (!key) continue;
      projectExpandOverrides.set(key, !anyOpen);
    }
    window.renderDesktopSessions();
  };

  window.toggleDesktopProject = function (projKey) {
    const sel = `#desktopSessList [data-proj-key="${CSS.escape(projKey)}"]`;
    const btn = document.querySelector(sel);
    const currentlyCollapsed = btn ? btn.classList.contains('collapsed') : true;
    projectExpandOverrides.set(projKey, currentlyCollapsed);
    window.renderDesktopSessions();
  };

  document.addEventListener('click', (e) => {
    if (!provMenuOpen) return;
    const wrap = document.getElementById('sessProvWrap');
    if (wrap && !wrap.contains(e.target)) {
      provMenuOpen = false;
      document.getElementById('sessProvMenu')?.classList.remove('show');
    }
  });

  async function loadDesktopSyncPrefs() {
    try {
      const r = await fetch('/local/sync');
      if (!r.ok) return;
      const d = await r.json();
      if (Array.isArray(d.collapsedProjects)) {
        collapsedProjects.clear();
        for (const p of d.collapsedProjects) collapsedProjects.add(String(p));
      }
    } catch (_) {}
  }

  function renderProviderTabs(anyExpanded) {
    const tabBox = document.getElementById('desktopSessTabs');
    if (!tabBox) return;
    const counts = new Map();
    for (const s of deskSessions) {
      const k = (s.providerId || 'other').toLowerCase();
      counts.set(k, (counts.get(k) || 0) + 1);
    }
    const ordered = [];
    for (const p of PROV_ORDER) if (counts.has(p)) ordered.push(p);
    for (const k of counts.keys()) if (!ordered.includes(k)) ordered.push(k);
    if (activeProviderFilter !== 'all' && !counts.has(activeProviderFilter)) {
      activeProviderFilter = 'all';
    }
    const curLabel = activeProviderFilter === 'all' ? '全部智能体' : nameOf(activeProviderFilter);
    const curCount = activeProviderFilter === 'all' ? deskSessions.length : (counts.get(activeProviderFilter) || 0);
    const curLogo = activeProviderFilter === 'all'
      ? '<svg class="sess-all-ic" viewBox="0 0 24 24"><rect x="3" y="3" width="7" height="7" rx="1.5"/><rect x="14" y="3" width="7" height="7" rx="1.5"/><rect x="3" y="14" width="7" height="7" rx="1.5"/><rect x="14" y="14" width="7" height="7" rx="1.5"/></svg>'
      : logoOf(activeProviderFilter, 16);
    const itemsHtml = [
      `<button type="button" class="sess-dd-item ${activeProviderFilter === 'all' ? 'active' : ''}" onclick="setDesktopProviderFilter('all')"><svg class="sess-all-ic" viewBox="0 0 24 24"><rect x="3" y="3" width="7" height="7" rx="1.5"/><rect x="14" y="3" width="7" height="7" rx="1.5"/><rect x="3" y="14" width="7" height="7" rx="1.5"/><rect x="14" y="14" width="7" height="7" rx="1.5"/></svg><span class="sess-dd-name">全部智能体</span><span class="sess-dd-cnt mono">${deskSessions.length}</span></button>`,
      ...ordered.map(pid => `<button type="button" class="sess-dd-item ${activeProviderFilter === pid ? 'active' : ''}" onclick="setDesktopProviderFilter('${escHtml(pid)}')">${logoOf(pid, 16)}<span class="sess-dd-name">${escHtml(nameOf(pid))}</span><span class="sess-dd-cnt mono">${counts.get(pid)}</span></button>`),
    ].join('');
    const foldLabel = anyExpanded ? '全部折叠' : '全部展开';
    tabBox.innerHTML = `
      <div class="sess-dd-wrap" id="sessProvWrap">
        <button type="button" class="sess-dd-trigger" onclick="toggleSessProvMenu(event)">
          ${curLogo}
          <span class="sess-dd-label">${escHtml(curLabel)}</span>
          <span class="sess-dd-cnt mono">${curCount}</span>
          <svg class="sess-dd-chev" viewBox="0 0 24 24"><polyline points="6 9 12 15 18 9"/></svg>
        </button>
        <div class="sess-dd-menu ${provMenuOpen ? 'show' : ''}" id="sessProvMenu" role="listbox">${itemsHtml}</div>
      </div>
      <button type="button" class="sess-fold-btn" onclick="toggleAllDesktopProjects()" title="${foldLabel}">${foldLabel}</button>`;
  }

  window.renderDesktopSessions = function () {
    const el = document.getElementById('desktopSessList');
    if (!el) return;
    const q = (document.getElementById('sessSearch')?.value || '').trim().toLowerCase();
    const list = deskSessions.filter(s => {
      const pid = (s.providerId || '').toLowerCase();
      if (activeProviderFilter !== 'all' && pid !== activeProviderFilter) return false;
      if (!q) return true;
      return (s.title || '').toLowerCase().includes(q) ||
        (s.projectName || '').toLowerCase().includes(q) ||
        pid.includes(q) ||
        nameOf(pid).toLowerCase().includes(q);
    });
    if (!list.length) {
      renderProviderTabs(false);
      el.innerHTML = '<div class="empty" style="text-align:center;padding:24px 8px">暂无匹配会话</div>';
      return;
    }
    const buildProjectsHtml = (pid, items, q, allowDefaultFirst) => {
      const groups = new Map();
      const ungrouped = [];
      for (const s of items) {
        if (isUngroupedProj(s.projectName)) {
          ungrouped.push(s);
          continue;
        }
        const proj = String(s.projectName).trim();
        if (!groups.has(proj)) groups.set(proj, []);
        groups.get(proj).push(s);
      }
      const entries = Array.from(groups.entries());
      let out = '';
      let expandedAny = false;
      for (let i = 0; i < entries.length; i++) {
        const [proj, pItems] = entries[i];
        const key = `${pid}::${proj}`;
        const hasActiveOrRun = pItems.some(s => s.id === activeSessId || s.running);
        let isExpanded;
        if (q) isExpanded = true;
        else if (projectExpandOverrides.has(key)) isExpanded = projectExpandOverrides.get(key);
        else isExpanded = hasActiveOrRun || (allowDefaultFirst && i === 0);
        if (isExpanded) expandedAny = true;
        out += `<div class="sess-proj-group">`;
        out += `<button class="sess-proj-hd ${isExpanded ? '' : 'collapsed'}" data-proj-key="${escHtml(key)}" onclick="toggleDesktopProject(this.dataset.projKey)">${chevSvg}${folderSvg}<span class="sess-proj-name" title="${escHtml(proj)}">${escHtml(proj)}</span><span class="sess-proj-cnt">${pItems.length}</span></button>`;
        if (isExpanded) {
          out += `<div class="sess-proj-children">${pItems.map(s => renderSessItemHtml(s, false)).join('')}</div>`;
        }
        out += `</div>`;
      }
      if (ungrouped.length) {
        const uKey = `${pid}::__ungrouped__`;
        const hasActiveOrRun = ungrouped.some(s => s.id === activeSessId || s.running);
        let uExpanded;
        if (q) uExpanded = true;
        else if (projectExpandOverrides.has(uKey)) uExpanded = projectExpandOverrides.get(uKey);
        else uExpanded = hasActiveOrRun || allowDefaultFirst || entries.length === 0;
        if (uExpanded) expandedAny = true;
        const uLabel = window.t ? window.t('未分组', 'Ungrouped') : '未分组';
        out += `<div class="sess-ungrouped-sec ${entries.length ? 'has-above' : ''}">`;
        if (entries.length) out += `<div class="sess-ungrouped-div" aria-hidden="true"></div>`;
        out += `<button type="button" class="sess-ungrouped-hd ${uExpanded ? '' : 'collapsed'}" data-proj-key="${escHtml(uKey)}" onclick="toggleDesktopProject(this.dataset.projKey)">${chevSvg}<span class="sess-ungrouped-title">${escHtml(uLabel)}</span><span class="sess-proj-cnt">${ungrouped.length}</span></button>`;
        if (uExpanded) {
          out += `<div class="sess-ungrouped-list">${ungrouped.map(s => renderSessItemHtml(s, true)).join('')}</div>`;
        }
        out += `</div>`;
      }
      return { html: out, expandedAny };
    };

    let anyExpanded = false;
    let html = '';
    if (activeProviderFilter !== 'all') {
      const res = buildProjectsHtml(activeProviderFilter, list, q, true);
      html = res.html;
      anyExpanded = res.expandedAny;
    } else {
      const byProv = new Map();
      for (const s of list) {
        const pid = (s.providerId || 'other').toLowerCase();
        if (!byProv.has(pid)) byProv.set(pid, []);
        byProv.get(pid).push(s);
      }
      const ordered = [];
      for (const p of PROV_ORDER) if (byProv.has(p)) ordered.push(p);
      for (const k of byProv.keys()) if (!ordered.includes(k)) ordered.push(k);
      for (let pi = 0; pi < ordered.length; pi++) {
        const pid = ordered[pi];
        const pList = byProv.get(pid);
        const hasActiveOrRun = pList.some(s => s.id === activeSessId || s.running);
        let provOpen;
        if (q) provOpen = true;
        else if (provExpandOverrides.has(pid)) provOpen = provExpandOverrides.get(pid);
        else provOpen = hasActiveOrRun || pi === 0;
        if (provOpen) anyExpanded = true;
        html += `<div class="sess-prov-group">`;
        html += `<button class="sess-prov-hd ${provOpen ? '' : 'collapsed'}" data-pid="${escHtml(pid)}" onclick="toggleDesktopProviderGroup(this.dataset.pid)">${chevSvg}${logoOf(pid, 16)}<span class="sess-prov-name">${escHtml(nameOf(pid))}</span><span class="sess-prov-cnt mono">${pList.length}</span></button>`;
        if (provOpen) {
          const res = buildProjectsHtml(pid, pList, q, pi === 0);
          html += `<div class="sess-prov-body">${res.html}</div>`;
        }
        html += `</div>`;
      }
    }
    renderProviderTabs(anyExpanded);
    el.innerHTML = html;
  };

  window.loadDesktopSessions = async function (notify = false) {
    try {
      if (notify) {
        await fetch('/local/cache/flush', { method: 'POST' }).catch(() => {});
      }
      await loadDesktopSyncPrefs();
      const r = await fetch('/local/sessions');
      if (!r.ok) return;
      const d = await r.json();
      deskSessions = d.sessions || [];
      window.renderDesktopSessions();
      if (notify && typeof toast === 'function') toast('会话已刷盘并刷新');
    } catch (_) {}
  };

  function applyLiveEvent(evt, assistantMsg) {
    if (!evt || evt.type === 'idle') return false;
    if (evt.type === 'user_prompt' && evt.text) {
      const prev = deskMsgs[deskMsgs.length - 2];
      if (!prev || prev.role !== 'user' || prev.content.trim() !== evt.text.trim()) {
        deskMsgs.splice(deskMsgs.length - 1, 0, { role: 'user', content: evt.text });
      }
    } else if (evt.type === 'status') {
      setLiveState(true, evt.text || '');
    } else if (evt.type === 'thought') {
      assistantMsg.thought = (assistantMsg.thought || '') + (evt.text || '');
      setLiveState(true, '深度思考推理中...');
    } else if (evt.type === 'tool') {
      const detail = (evt.toolName || 'tool') + (evt.text ? ': ' + evt.text : '');
      assistantMsg.tools = assistantMsg.tools || [];
      assistantMsg.tools.push(detail);
      setLiveState(true, '执行 ' + detail);
    } else if (evt.type === 'delta') {
      assistantMsg.content = (assistantMsg.content || '') + (evt.text || '');
    } else if (evt.type === 'error') {
      assistantMsg.role = 'error';
      assistantMsg.content = evt.text || '执行失败';
      setLiveState(false, '');
    } else if (evt.type === 'done') {
      setLiveState(false, '');
    }
    renderMsgs();
    return true;
  }

  function attachDesktopStream(id) {
    closeLiveES();
    const assistantMsg = { role: 'assistant', content: '', tools: [] };
    let started = false;
    const esUrl = typeof window.meshdeskStreamURL === 'function'
      ? window.meshdeskStreamURL('/local/sessions/' + encodeURIComponent(id) + '/stream')
      : ('/local/sessions/' + encodeURIComponent(id) + '/stream' + (window.__meshdeskLocalToken ? '?token=' + encodeURIComponent(window.__meshdeskLocalToken) : ''));
    liveES = new EventSource(esUrl);
    liveES.onmessage = (e) => {
      try {
        const evt = JSON.parse(e.data);
        if (evt.type === 'idle') { closeLiveES(); return; }
        if (!started) {
          started = true;
          deskMsgs.push(assistantMsg);
          setLiveState(true, '实时同屏连接中...');
        }
        applyLiveEvent(evt, assistantMsg);
        if (evt.type === 'done' || evt.type === 'error') {
          closeLiveES();
          setTimeout(() => window.openDesktopSession(id, true), 350);
        }
      } catch (_) {}
    };
    liveES.onerror = () => { closeLiveES(); if (started) setLiveState(false, ''); };
  }

  window.openDesktopSession = async function (id, silent = false) {
    activeSessId = id;
    if (!silent) closeLiveES();
    window.renderDesktopSessions();
    try {
      const r = await fetch('/local/sessions/' + encodeURIComponent(id) + '?limit=30');
      if (!r.ok) return;
      const d = await r.json();
      const s = d.session || {};
      document.getElementById('deskChatTitle').textContent = s.title || id;
      const avatarEl = document.getElementById('deskChatAvatar');
      if (avatarEl) {
        avatarEl.style.display = 'flex';
        avatarEl.innerHTML = logoOf(s.providerId, 30);
      }
      const metaEl = document.getElementById('deskChatMeta');
      if (metaEl) {
        const pills = [];
        if (s.projectName) pills.push(`<span class="sess-pill" title="${escHtml(s.workdir || s.projectName)}">${miniFolderSvg}${escHtml(s.projectName)}</span>`);
        if (s.worktreeBranch) pills.push(`<span class="sess-pill mono wb-wt-pill" title="Git Worktree 隔离分支">⎇ ${escHtml(s.worktreeBranch)}</span>`);
        if (s.providerId) pills.push(`<span class="sess-pill">${escHtml(nameOf(s.providerId))}</span>`);
        if (s.originForm === 'desktop' || s.originForm === 'cli') {
          const olab = s.originForm === 'desktop' ? 'Desktop' : 'CLI';
          const otip = s.originForm === 'desktop' ? '源自官方桌面端，续聊将自动保持桌面端会话通道' : '源自官方 CLI，续聊将自动保持 CLI 会话通道';
          pills.push(`<span class="sess-pill mono sess-pill-origin" title="${otip}">${olab}</span>`);
        }
        if (s.model) pills.push(`<span class="sess-pill mono" title="${escHtml(s.model)}">${escHtml(s.model)}</span>`);
        metaEl.innerHTML = pills.join('');
      }
      deskMsgs = (s.messages || []).map(m => ({
        role: m.role,
        content: m.content,
        thought: m.thought || '',
        toolSteps: Array.isArray(m.toolSteps) ? m.toolSteps : [],
      }));
      deskQueue = d.queue || [];
      renderMsgs();
      renderQueue();
      setLiveState(Boolean(s.running || d.hasLiveRun));
      if (d.hasLiveRun && !liveES) attachDesktopStream(id);
      if (typeof window.onWorkbenchSessionChange === 'function') window.onWorkbenchSessionChange(s);
    } catch (_) {}
  };

  window.removeDesktopQueue = async function (qid) {
    if (!activeSessId) return;
    const qs = qid ? ('?qid=' + encodeURIComponent(qid)) : '';
    try {
      const r = await fetch('/local/sessions/' + encodeURIComponent(activeSessId) + '/queue' + qs, { method: 'DELETE' });
      if (r.ok) {
        const d = await r.json();
        deskQueue = d.queue || [];
        renderQueue();
      }
    } catch (_) {}
  };

  window.sendDesktopChat = async function () {
    const inp = document.getElementById('deskChatInput');
    const prompt = (inp?.value || '').trim();
    if (!activeSessId || !prompt) return;
    inp.value = '';
    if (liveStreaming) {
      try {
        const resp = await fetch('/local/sessions/' + encodeURIComponent(activeSessId) + '/messages', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ prompt }),
        });
        if (resp.status === 202) {
          const d = await resp.json();
          deskQueue = d.queue || [];
          renderQueue();
          if (typeof toast === 'function') toast('已加入发送队列');
          return;
        }
      } catch (_) {}
      return;
    }
    closeLiveES();
    deskMsgs.push({ role: 'user', content: prompt });
    const assistantMsg = { role: 'assistant', content: '', tools: [] };
    deskMsgs.push(assistantMsg);
    renderMsgs();
    setLiveState(true, '正在执行...');
    try {
      const resp = await fetch('/local/sessions/' + encodeURIComponent(activeSessId) + '/messages', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ prompt }),
      });
      if (resp.status === 202) {
        const d = await resp.json();
        deskQueue = d.queue || [];
        renderQueue();
        attachDesktopStream(activeSessId);
        return;
      }
      const reader = resp.body.getReader();
      const dec = new TextDecoder();
      let buf = '';
      while (true) {
        const { value, done } = await reader.read();
        if (done) break;
        buf += dec.decode(value, { stream: true });
        let idx;
        while ((idx = buf.indexOf('\n')) >= 0) {
          const line = buf.slice(0, idx).trim();
          buf = buf.slice(idx + 1);
          if (!line.startsWith('data:')) continue;
          try { applyLiveEvent(JSON.parse(line.slice(5).trim()), assistantMsg); } catch (_) {}
        }
      }
    } catch (err) {
      assistantMsg.role = 'error';
      assistantMsg.content = String(err);
      renderMsgs();
    } finally {
      setLiveState(false, '');
      setTimeout(() => window.openDesktopSession(activeSessId, true), 300);
      window.loadDesktopSessions(false);
    }
  };

  window.cancelDesktopChat = async function () {
    if (!activeSessId) return;
    await fetch('/local/sessions/' + encodeURIComponent(activeSessId) + '/cancel', { method: 'POST' });
    closeLiveES();
    setLiveState(false, '');
    if (typeof toast === 'function') toast('已中断当前任务');
  };

  window.loadDesktopApprovals = async function () {
    const box = document.getElementById('deskApprovalBox');
    if (!box) return;
    try {
      const r = await fetch('/local/approvals');
      const d = await r.json();
      const items = d.items || [];
      if (!items.length) {
        box.style.display = 'none';
        box.innerHTML = '';
        return;
      }
      box.style.display = 'flex';
      box.innerHTML = items.map((it) => `
        <div class="sess-apr-card">
          <div class="sess-apr-top">
            <span class="sess-apr-tag">${it.riskLevel === 'critical' ? '极危操作' : '高风险'}</span>
            <span>${escHtml(it.reason || it.title || '高风险操作审批')}</span>
          </div>
          ${it.command ? `<div class="sess-apr-cmd mono">${escHtml(it.command)}</div>` : ''}
          <div class="sess-apr-acts">
            <button class="btn sm" onclick="decideDesktopApproval('${escHtml(it.id)}', false)">拒绝</button>
            <button class="btn danger sm" onclick="decideDesktopApproval('${escHtml(it.id)}', true)">允许执行</button>
          </div>
        </div>
      `).join('');
    } catch (_) {}
  };

  window.decideDesktopApproval = async function (id, approve) {
    try {
      await fetch('/local/approvals/' + encodeURIComponent(id) + '/decide', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ decision: approve ? 'approve' : 'reject' }),
      });
      if (typeof toast === 'function') toast(approve ? '已批准高风险操作' : '已拒绝高风险操作');
      window.loadDesktopApprovals();
    } catch (_) {}
  };

  function ensureHubEvents(forceReconnect = false) {
    if (forceReconnect && hubES) {
      try { hubES.close(); } catch (_) {}
      hubES = null;
      hubConnected = false;
    }
    if (hubES) return;
    // In Wails desktop mode, wait briefly for GetLocalStreamInfo() so EventSource hits Go's real HTTP server with http.Flusher.
    if (window.go && window.go.main && window.go.main.DesktopApp && !window.__meshdeskStreamBase && !forceReconnect) {
      return;
    }
    try {
      const esUrl = typeof window.meshdeskStreamURL === 'function'
        ? window.meshdeskStreamURL('/local/events')
        : ('/local/events' + (window.__meshdeskLocalToken ? '?token=' + encodeURIComponent(window.__meshdeskLocalToken) : ''));
      hubES = new EventSource(esUrl);
      hubES.onmessage = (e) => {
        try {
          const evt = JSON.parse(e.data || '{}');
          if (evt.type === 'connected' || evt.type === 'heartbeat') {
            hubConnected = true;
            return;
          }
          hubConnected = true;
          if (evt.type === 'device_paired') {
            if (typeof window.loadDevicesFast === 'function') window.loadDevicesFast();
            if (typeof window.loadState === 'function') window.loadState(false);
            const pm = document.getElementById('pairModal');
            if (pm && pm.classList.contains('show') && typeof window.closePairModal === 'function') window.closePairModal();
            if (typeof window.toast === 'function') window.toast('已绑定新设备' + (evt.title ? '：' + evt.title : ''));
            return;
          }
          if (evt.type === 'approval_requested' || evt.type === 'approval_resolved') {
            window.loadDesktopApprovals();
            window.loadDesktopSessions(false);
          }
          if (evt.type === 'checkpoint_created' || evt.type === 'session_finished') {
            if (evt.sessionId && evt.sessionId === activeSessId && typeof window.wbRefreshGitPanel === 'function') {
              window.wbRefreshGitPanel(true);
            }
          }
          const panel = document.getElementById('panel-sessions');
          if (!panel || !panel.classList.contains('active')) return;
          if (
            evt.type === 'session_started' ||
            evt.type === 'session_finished' ||
            evt.type === 'session_created' ||
            evt.type === 'session_deleted' ||
            evt.type === 'queue_changed'
          ) {
            window.loadDesktopSessions(false);
            if (evt.sessionId && evt.sessionId === activeSessId && !liveStreaming && !liveES) {
              window.openDesktopSession(activeSessId, true);
            }
          }
        } catch (_) {}
      };
      hubES.onerror = () => { hubConnected = false; };
    } catch (_) {}
  }

  window.openNewDesktopSessionModal = function (preselectProviderId = '') {
    const provSel = document.getElementById('newSessProvider');
    const dirSel = document.getElementById('newSessWorkdir');
    const titleInp = document.getElementById('newSessTitle');
    const modal = document.getElementById('newSessModal');
    if (!provSel || !dirSel || !modal) return;
    const allProvs = window.__lastProviders || [];
    const provs = allProvs.filter(p => p && p.available && (!p.disabled || p.id === preselectProviderId));
    const list = provs.length ? provs : allProvs.filter(p => p && !p.disabled);
    provSel.innerHTML = (list.length ? list : allProvs).map(p =>
      `<option value="${escHtml(p.id)}">${escHtml(p.name || nameOf(p.id))}${p.available ? '' : ' (未安装)'}</option>`
    ).join('');
    if (preselectProviderId && Array.from(provSel.options).some(o => o.value === preselectProviderId)) {
      provSel.value = preselectProviderId;
    }
    const dirs = window.__lastAllowedDirs || [];
    dirSel.innerHTML = dirs.length
      ? dirs.map(d => `<option value="${escHtml(d)}">${escHtml(d)}</option>`).join('')
      : '<option value="">默认授权目录</option>';
    if (titleInp) titleInp.value = '';
    modal.classList.add('show');
  };

  window.closeNewDesktopSessionModal = function () {
    const modal = document.getElementById('newSessModal');
    if (modal) modal.classList.remove('show');
  };

  window.submitNewDesktopSession = async function () {
    const provSel = document.getElementById('newSessProvider');
    const dirSel = document.getElementById('newSessWorkdir');
    const titleInp = document.getElementById('newSessTitle');
    const wtInp = document.getElementById('newSessWorktree');
    const permSel = document.getElementById('newSessPerm');
    const btn = document.getElementById('btnCreateDeskSess');
    const providerId = (provSel?.value || '').trim();
    if (!providerId) {
      if (window.showToast) window.showToast('请先安装并选择一个智能体');
      return;
    }
    if (btn) btn.disabled = true;
    try {
      const chosenProv = (window.__lastProviders || []).find(p => p && p.id === providerId);
      const resp = await fetch('/local/sessions', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          providerId,
          model: (chosenProv && chosenProv.defaultModel) || '',
          workdir: (dirSel?.value || '').trim(),
          title: (titleInp?.value || '').trim(),
          worktreeBranch: (wtInp?.value || '').trim(),
          permissionMode: (permSel?.value || 'supervised').trim(),
        }),
      });
      const data = await resp.json().catch(() => ({}));
      if (!resp.ok || !data.session?.id) {
        if (window.showToast) window.showToast(data.error || ('创建失败 HTTP ' + resp.status));
        return;
      }
      window.closeNewDesktopSessionModal();
      await window.loadDesktopSessions(false);
      await window.openDesktopSession(data.session.id, false);
      const inp = document.getElementById('deskChatInput');
      if (inp) inp.focus();
      if (window.showToast) window.showToast('已创建会话，手机端已实时同步');
    } catch (e) {
      if (window.showToast) window.showToast('创建失败：' + e.message);
    } finally {
      if (btn) btn.disabled = false;
    }
  };

  window.onDesktopSessionsTabActive = function () {
    ensureHubEvents();
    window.loadDesktopSessions(false);
    window.loadDesktopApprovals();
    if (!pollTimer) {
      let tick = 0;
      pollTimer = setInterval(async () => {
        tick++;
        const panel = document.getElementById('panel-sessions');
        if (!panel || !panel.classList.contains('active')) return;
        if (hubConnected && tick % 5 !== 0) return;
        await window.loadDesktopSessions(false);
        if (activeSessId && !liveStreaming && !liveES) {
          await window.openDesktopSession(activeSessId, true);
        }
      }, 3000);
    }
  };
  window.__getDeskSessions = () => deskSessions;
  window.steerDesktopChat = async function () {
    const inp = document.getElementById('deskChatInput');
    const prompt = (inp?.value || '').trim();
    if (!activeSessId || !prompt) { if (window.showToast) window.showToast('请先输入新的转向指令'); return; }
    inp.value = '';
    closeLiveES();
    setLiveState(true, '正在中断当前轮并转向执行...');
    deskMsgs.push({ role: 'user', content: prompt });
    deskMsgs.push({ role: 'assistant', content: '', thought: '', toolSteps: [] });
    renderMsgs();
    try {
      const resp = await fetch('/local/sessions/' + encodeURIComponent(activeSessId) + '/steer', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ prompt }),
      });
      if (!resp.ok || !resp.body) { setLiveState(false, ''); return; }
      const reader = resp.body.getReader();
      const dec = new TextDecoder();
      let buf = '';
      while (true) {
        const { value, done } = await reader.read();
        if (done) break;
        buf += dec.decode(value, { stream: true });
        const parts = buf.split('\n\n');
        buf = parts.pop() || '';
        for (const chunk of parts) {
          const line = chunk.split('\n').find(l => l.startsWith('data:'));
          if (!line) continue;
          try {
            const ev = JSON.parse(line.slice(5).trim());
            const last = deskMsgs[deskMsgs.length - 1];
            if (ev.type === 'delta' && last) { last.content += ev.text || ''; renderMsgs(); }
            else if (ev.type === 'thought' && last) { last.thought += ev.text || ''; renderMsgs(); }
            else if (ev.type === 'error' && last) { last.content += '\n[错误] ' + (ev.text || ''); renderMsgs(); }
          } catch (_) {}
        }
      }
    } finally {
      setLiveState(false, '');
      window.openDesktopSession(activeSessId, true);
    }
  };
  window.reconnectHubEvents = function () { ensureHubEvents(true); };
  setTimeout(() => ensureHubEvents(false), 300);
})();
