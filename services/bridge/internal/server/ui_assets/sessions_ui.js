(() => {
  let deskSessions = [];
  let activeSessId = '';
  let canonicalId = '';
  let runId = '', canCancel = false, cancelling = '';
  const tr = (zh, en) => window.t ? window.t(zh, en) : zh;
  let activeAccess = 'locked';
  let viewVersion = 0, fetchVersion = 0, listVersion = 0, approvalVersion = 0, queueVersion = 0;
  const drafts = new Map();
  const retainedDrafts = new Map();
  // A reload clears draftKey while the composer is locked. Keep the last
  // verified route separately so even a second 403 can invalidate the
  // correct drafts. Restoration always requires a fresh session detail.
  const verifiedTargets = new Map();
  function clearDrafts(key) {
    if (!key) return;
    drafts.delete(key);
    retainedDrafts.delete(key);
    for (const [route, target] of verifiedTargets) {
      if (target === key) verifiedTargets.delete(route);
    }
  }
  let draftKey = '';
  let chatOnlyDraft = false;
  let promptTarget = null;
  function sessionTarget(s, canonical) {
    return {providerId:s.providerId, workdir:s.workdir, originForm:s.originForm || '',
      canonicalSessionId:canonical || s.id, projectAccess:s.projectAccess || 'chat'};
  }
  const targetKey = t => JSON.stringify([t.providerId, t.workdir, t.originForm, t.canonicalSessionId]);
  const canChat = () => activeAccess === 'control' || activeAccess === 'chat';
  function captureDraft(input) {
    return {text:input.value, chatOnly:chatOnlyDraft || activeAccess !== 'control'};
  }
  function restoreDraft(input, draft) {
    input.value = draft?.text || '';
    chatOnlyDraft = !!draft?.chatOnly;
  }
  function rememberDraft(input) {
    if (!draftKey || !input || !canChat()) return;
    if (input.value) drafts.set(draftKey, captureDraft(input));
    else drafts.delete(draftKey);
  }
  // Store requests before POST. Changing views invalidates the reader, but
  // each receipt still belongs to one request in the original project.
  function retainDraft(key, draft) {
    if (!retainedDrafts.has(key)) retainedDrafts.set(key, new Set());
    retainedDrafts.get(key).add(draft);
  }
  function discardDraft(key, draft) {
    const items = retainedDrafts.get(key);
    if (!items?.delete(draft)) return;
    if (!items.size) retainedDrafts.delete(key);
    if (draftKey === key) showRecovery();
  }
  function recoverableDraft() {
    for (const draft of retainedDrafts.get(draftKey) || []) {
      if (draft.pendingView !== viewVersion) return draft;
    }
  }
  function showRecovery() {
    let button = document.getElementById('deskRecoverPrompt');
    const visible = canChat() && !!recoverableDraft();
    if (!button && visible) {
      button = document.createElement('button');
      button.id = 'deskRecoverPrompt';
      button.type = 'button';
      button.className = 'link-btn';
      button.textContent = tr('切换至保留的草稿 · 重发前请核对会话', 'Switch to saved draft · Check the chat before resending');
      button.onclick = () => {
        const input = document.getElementById('deskChatInput');
        const draft = recoverableDraft();
        if (!input || !canChat() || !draft) return;
        if (input.value) retainDraft(draftKey, captureDraft(input));
        discardDraft(draftKey, draft);
        restoreDraft(input, draft);
        if (activeAccess === 'chat') chatOnlyDraft = true;
        input.focus();
      };
      document.getElementById('deskQueueBox')?.after(button);
    }
    if (button) button.hidden = !visible;
  }
  document.addEventListener('input', e => {
    if (e.target.id === 'deskChatInput') chatOnlyDraft = !!e.target.value && (chatOnlyDraft || activeAccess !== 'control');
  });
  function setAccess(level) {
    activeAccess = level;
    showRecovery();
    const input = document.getElementById('deskChatInput');
    if (input) {
      input.disabled = !canChat();
      input.placeholder = canChat() ? '输入消息，Enter 发送' : (level === 'view' ? '此项目仅可查看' : '请先选择已授权的会话');
    }
    const send = document.getElementById('deskBtnSend');
    if (send) send.disabled = !canChat();
  }
  const accessName = {locked:'需授权',view:'仅查看',chat:'可对话',control:'完全控制'};

  let activeProviderFilter = 'all';
  let provMenuOpen = false;
  const collapsedProjects = new Set();
  const originOf = s => ['cli', 'desktop'].includes(s.originForm) ? s.originForm : '';
  const originName = id => id === 'cli' ? 'CLI' : id === 'desktop' ? tr('桌面端', 'Desktop') : tr('待识别', 'Unknown');
  let orderMode = 'native', beforeSearch = null;
  let pinned = new Set();
  try {
    const saved = localStorage.getItem('meshdesk.sidebar.sort');
    if (['name','recent'].includes(saved)) orderMode = saved;
    const savedPins = JSON.parse(localStorage.getItem('meshdesk.sidebar.pins') || '[]');
    if (Array.isArray(savedPins)) pinned = new Set(savedPins);
  } catch (_) {}
  const activity = s => Date.parse(s.updatedAt) || 0;
  const rank = n => Number.isSafeInteger(n) && n >= 0 ? n : Infinity;
  const projectKey = (pid, origin, dir) => JSON.stringify([pid, origin, dir]);
  const newerThread = (a,b) => (orderMode === 'native' ? rank(a.threadOrder) - rank(b.threadOrder) : 0)
    || activity(b) - activity(a) || a.id.localeCompare(b.id);
  window.changeDesktopOrder = value => {
    orderMode = value;
    try { localStorage.setItem('meshdesk.sidebar.sort', orderMode); } catch (_) {}
    window.renderDesktopSessions();
  };
  window.pinDesktopProject = key => {
    if (!pinned.delete(key)) pinned.add(key);
    try { localStorage.setItem('meshdesk.sidebar.pins', JSON.stringify([...pinned])); } catch (_) {}
    window.renderDesktopSessions();
  };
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
    if (!running) {
      runId = cancelling = '';
      canCancel = false;
    }
    const badge = document.getElementById('deskLiveBadge');
    const stopBtn = document.getElementById('deskBtnStop');
    const steerBtn = document.getElementById('deskBtnSteer');
    const sendBtn = document.getElementById('deskBtnSend');
    const statusEl = document.getElementById('deskChatStatus');
    if (badge) badge.style.display = running ? 'inline-flex' : 'none';
    if (stopBtn) stopBtn.style.display = running && runId && canCancel && canChat() && cancelling !== runId ? 'inline-flex' : 'none';
    if (steerBtn) steerBtn.style.display = running && runId && activeAccess === 'control' && cancelling !== runId ? 'inline-flex' : 'none';
    if (sendBtn) sendBtn.textContent = running ? (window.t ? window.t('排队', 'Queue') : '排队') : (window.t ? window.t('发送', 'Send') : '发送');
    if (statusEl) statusEl.textContent = hint || '';
  }

  function updateRunControls(id, allowed) {
    runId = id || '';
    canCancel = Boolean(allowed);
    setLiveState(true, document.getElementById('deskChatStatus')?.textContent);
  }

  function closeLiveES() {
    if (liveES) { liveES.close(); liveES = null; }
  }

  function renderQueue() {
    const box = document.getElementById('deskQueueBox');
    if (!box) return;
    if (!deskQueue.length || !canChat()) {
      box.style.display = 'none';
      box.innerHTML = '';
      return;
    }
    box.style.display = 'block';
    const rows = deskQueue.map((q, i) => {
      const tag = q.source === 'telegram' ? '[Telegram] ' : q.source === 'weixin' ? '[微信] ' : q.source === 'mobile' ? '[手机] ' : (q.source === 'desktop' ? '[桌面] ' : '');
      const status = q.interrupted ? tr('已中断，不会自动重发', 'Interrupted · no automatic retry') : '';
      const recover = q.interrupted && q.canRemove ? `<button class="link-btn" data-recover="${escHtml(q.id)}" onclick="recoverDesktopDraft(this.dataset.recover)">${tr('填入草稿','Copy to draft')}</button>` : '';
      const remove = q.canRemove ? `<button class="link-btn" data-qid="${escHtml(q.id)}" onclick="removeDesktopQueue(this.dataset.qid)">${tr('移除','Remove')}</button>` : '';
      return `<div class="sess-q-item"><span class="muted mono">${i + 1}.</span>${status ? '<strong>' + status + '</strong>' : ''}<span class="sess-q-text" title="${escHtml(q.prompt)}">${escHtml(tag + (q.prompt || ''))}</span>${recover}${remove}</div>`;
    }).join('');
    const label = deskQueue.every(q => q.canRemove) ? tr('清空全部','Clear all') : tr('清空可移除任务','Clear removable tasks');
    const clear = deskQueue.some(q => q.canRemove) ? `<button class="link-btn" onclick="removeDesktopQueue('')">${label}</button>` : '';
    box.innerHTML = `<div class="sess-q-hd"><span>${tr('任务队列','Queue')} (${deskQueue.length})</span>${clear}</div>${rows}`;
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
    const when = s.projectAccess === 'locked' ? '' : fmtSessTime(s.updatedAt);
    return `<div class="sess-item ${flat ? 'sess-item-flat ' : ''}${active}" title="${escHtml(s.title || s.id)}" data-sess-id="${escHtml(s.id)}" onclick="openDesktopSession(this.dataset.sessId)">
      ${indicator}
      <span class="sess-item-title">${escHtml(s.title || s.id)}</span>
      ${wtBadge}
      ${['view','chat'].includes(s.projectAccess) ? '<span class="sess-item-time">'+accessName[s.projectAccess]+'</span>' : ''}
      ${when ? `<span class="sess-item-time">${escHtml(when)}</span>` : ''}
    </div>`;
  }

  window.toggleAllDesktopProjects = function () {
    const open = !document.querySelector('#desktopSessList [data-proj-key]:not(.collapsed),#desktopSessList .sess-prov-hd:not(.collapsed)');
    for (const s of deskSessions) {
      const pid = (s.providerId || 'other').toLowerCase();
      if (activeProviderFilter !== 'all' && pid !== activeProviderFilter) continue;
      provExpandOverrides.set(pid, open);
      const form = originOf(s);
      projectExpandOverrides.set(projectKey(pid, form, null), open);
      projectExpandOverrides.set(projectKey(pid, form, s.workdir || (isUngroupedProj(s.projectName) ? '' : s.projectName)), open);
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
      ...ordered.map(pid => `<button type="button" class="sess-dd-item ${activeProviderFilter === pid ? 'active' : ''}" data-provider="${escHtml(pid)}" onclick="setDesktopProviderFilter(this.dataset.provider)">${logoOf(pid, 16)}<span class="sess-dd-name">${escHtml(nameOf(pid))}</span><span class="sess-dd-cnt mono">${counts.get(pid)}</span></button>`),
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
      <label class="sess-order" title="${tr('项目排序','Sort projects')}">
        <svg viewBox="0 0 24 24"><path d="M4 6h10M4 12h7M4 18h4M18 5v14m-3-3 3 3 3-3"/></svg>
        <select aria-label="${tr('项目排序','Sort projects')}" onchange="changeDesktopOrder(this.value)">
          ${[['native',tr('跟随桌面','Desktop order')],['recent',tr('最近活动','Last active')],['name',tr('项目名称','Project name')]].map(([v,t])=>`<option value="${v}" ${orderMode===v?'selected':''}>${t}</option>`).join('')}
        </select>
      </label>
      <button type="button" class="sess-fold-btn" onclick="toggleAllDesktopProjects()" title="${foldLabel}">${foldLabel}</button>`;
  }

  window.renderDesktopSessions = function () {
    const el = document.getElementById('desktopSessList');
    if (!el) return;
    const q = (document.getElementById('sessSearch')?.value || '').trim().toLowerCase();
    if (q && beforeSearch === null) beforeSearch = el.scrollTop;
    if (activeProviderFilter !== 'all' && !deskSessions.some(s => s.providerId === activeProviderFilter)) activeProviderFilter = 'all';
    const list = deskSessions.filter(s => {
      const pid = (s.providerId || '').toLowerCase();
      if (activeProviderFilter !== 'all' && pid !== activeProviderFilter) return false;
      if (!q) return true;
      return (s.title || '').toLowerCase().includes(q) ||
        (s.projectName || '').toLowerCase().includes(q) ||
        (s.workdir || '').toLowerCase().includes(q) ||
        originName(originOf(s)).toLowerCase().includes(q) || originOf(s).includes(q) ||
        pid.includes(q) ||
        nameOf(pid).toLowerCase().includes(q);
    });
    if (!list.length) {
      renderProviderTabs(false);
      el.__sessionTree = null;
      el.innerHTML = '<div class="empty" style="text-align:center;padding:24px 8px">暂无匹配会话</div>';
      return;
    }
    const pathsByName = new Map();
    for (const item of deskSessions) {
      if (!item.workdir) continue;
      if (!pathsByName.has(item.projectName)) pathsByName.set(item.projectName, new Set());
      pathsByName.get(item.projectName).add(item.workdir);
    }
    const renderProjects = (pid, origin, items, allowDefaultFirst) => {
      const groups = new Map();
      const ungrouped = [];
      for (const s of items) {
        if (!s.workdir && isUngroupedProj(s.projectName)) {
          ungrouped.push(s);
          continue;
        }
        const proj = s.workdir || String(s.projectName).trim();
        if (!groups.has(proj)) groups.set(proj, []);
        groups.get(proj).push(s);
      }
      const entries = [...groups].map(([path, rows]) => ({
        path, rows, key: projectKey(pid, origin, path),
        position: rows.reduce((n,r) => Math.min(n, rank(r.projectOrder)), Infinity),
        latest: rows.reduce((n,r) => Math.max(n, activity(r)), 0)
      }));
      const byName = (a,b) => (a.rows[0].projectName || a.path).toLowerCase().localeCompare((b.rows[0].projectName || b.path).toLowerCase());
      entries.sort((a,b) => Number(pinned.has(b.key)) - Number(pinned.has(a.key))
        || (orderMode === 'native' ? a.position - b.position : 0)
        || (orderMode === 'name' ? 0 : b.latest - a.latest) || byName(a,b) || a.path.localeCompare(b.path));
      let out = '';
      let expandedAny = false;
      for (let i = 0; i < entries.length; i++) {
        const {path, rows:pItems, key} = entries[i];
        pItems.sort(newerThread);
        const rawName = pItems[0].projectName;
        const proj = pathsByName.get(rawName)?.size > 1 && pItems[0].workdir ? path : rawName || path;
        const hasActiveOrRun = pItems.some(s => s.id === activeSessId || s.running);
        let isExpanded;
        if (q) isExpanded = true;
        else if (projectExpandOverrides.has(key)) isExpanded = projectExpandOverrides.get(key);
        else isExpanded = hasActiveOrRun || (allowDefaultFirst && i === 0 && !collapsedProjects.has(key));
        if (isExpanded) expandedAny = true;
        out += `<div class="sess-proj-group"><div class="sess-proj-line">`;
        out += `<button class="sess-proj-hd ${isExpanded ? '' : 'collapsed'}" data-proj-key="${escHtml(key)}" onclick="toggleDesktopProject(this.dataset.projKey)">${chevSvg}${folderSvg}<span class="sess-proj-name" title="${escHtml(proj)}">${escHtml(proj)}</span><span class="sess-proj-cnt">${pItems.length}</span></button>`;
        const canWrite = pItems.every(s => s.workdir === path && ['chat','control'].includes(s.projectAccess));
        if (pItems[0].workdir) {
          const pinLabel = pinned.has(key) ? tr('取消置顶','Unpin') : tr('置顶项目','Pin project');
          out += `<button type="button" title="${pinLabel}" aria-label="${pinLabel}" aria-pressed="${pinned.has(key)}" class="sess-proj-pin" data-key="${escHtml(key)}" onclick="pinDesktopProject(this.dataset.key)"><svg viewBox="0 0 24 24"><path d="m15 3 6 6-3 1-4 5-1 5-9-9 5-1 5-4 1-3ZM4 20l5-5"/></svg></button>`;
        }
        if (canWrite) out += `<button type="button" class="sess-proj-add" title="${tr('在此项目新建会话','New session here')}" data-pid="${escHtml(pid)}" data-dir="${escHtml(path)}" data-origin="${origin}" onclick="openNewDesktopSessionModal(this.dataset.pid,this.dataset.dir,this.dataset.origin)">+</button>`;
        out += '</div>';
        if (isExpanded) {
          out += `<div class="sess-proj-children">${pItems.map(s => renderSessItemHtml(s, false)).join('')}</div>`;
        }
        out += `</div>`;
      }
      if (ungrouped.length) {
        const uKey = projectKey(pid, origin, '');
        ungrouped.sort(newerThread);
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

    const buildProjectsHtml = (pid, items, query, first) => {
      const buckets = new Map();
      for (const s of items) {
        const origin = originOf(s);
        if (!buckets.has(origin)) buckets.set(origin, []);
        buckets.get(origin).push(s);
      }
      let html = '', expandedAny = false;
      for (const origin of ['cli','desktop','']) {
        const rows = buckets.get(origin);
        if (!rows) continue;
        if (buckets.size === 1 && !['codex','antigravity'].includes(pid)) return renderProjects(pid, origin, rows, first);
        const key = projectKey(pid, origin, null);
        const open = !!query || (projectExpandOverrides.get(key) ?? true);
        html += `<button type="button" class="sess-origin-hd ${open?'':'collapsed'}" data-proj-key="${escHtml(key)}" aria-expanded="${open}" onclick="toggleDesktopProject(this.dataset.projKey)">${chevSvg}<span>${originName(origin)}</span><span class="sess-prov-cnt">${rows.length}</span></button>`;
        if (open) {
          const group = renderProjects(pid,origin,rows,first);
          html += group.html;
          expandedAny = true;
        }
        first = false;
      }
      return {html,expandedAny};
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
    if (el.__sessionTree !== html) {
      el.innerHTML = html;
      el.__sessionTree = html;
    }
    if (!q && beforeSearch !== null) {
      el.scrollTop = beforeSearch;
      beforeSearch = null;
    }
  };

  window.loadDesktopSessions = async function (notify = false) {
    try {
      const version = ++listVersion;
      if (notify) {
        await fetch('/local/cache/flush', { method: 'POST' }).catch(() => {});
      }
      await loadDesktopSyncPrefs();
      const r = await fetch('/local/sessions');
      if (!r.ok) return;
      const d = await r.json();
      if (version !== listVersion) return;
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

  // A replay can merge consecutive deltas into one inclusive range.
  // Old Bridges may omit both fields for the entire stream.
  function sessionSequence() {
    let next = 1;
    return evt => {
      if (evt.seq === undefined && evt.through === undefined && next === 1) return;
      const through = evt.through ?? evt.seq;
      if (evt.seq !== next || !Number.isSafeInteger(through) || through < next) {
        throw new Error('输出不完整，正在重新核对会话');
      }
      next = through + 1;
    };
  }

  function attachDesktopStream(id, retry = true) {
    closeLiveES();
    const assistantMsg = { role: 'assistant', content: '', tools: [] };
    let started = false;
    const esUrl = typeof window.meshdeskStreamURL === 'function'
      ? window.meshdeskStreamURL('/local/sessions/' + encodeURIComponent(id) + '/stream')
      : ('/local/sessions/' + encodeURIComponent(id) + '/stream' + (window.__meshdeskLocalToken ? '?token=' + encodeURIComponent(window.__meshdeskLocalToken) : ''));
    liveES = new EventSource(esUrl);
    const owner = liveES, view = viewVersion, check = sessionSequence();
    const recover = () => {
      if (liveES !== owner || view !== viewVersion || id !== activeSessId) return;
      closeLiveES();
      setLiveState(false, retry ? '输出中断，正在核对会话…' : '连接已中断，等待刷新');
      if (!retry) return;
      const version = fetchVersion;
      setTimeout(() => {
        if (view === viewVersion && version === fetchVersion && id === activeSessId && !liveES && !liveStreaming) {
          window.openDesktopSession(id, true, false);
        }
      }, 500);
    };
    liveES.onmessage = (e) => {
      if (view !== viewVersion || liveES !== owner || activeSessId !== id) return;
      try {
        const evt = JSON.parse(e.data);
        if (evt.runId && runId && evt.runId !== runId) { recover(); return; }
        check(evt);
        if (evt.type === 'idle') { recover(); return; }
        if (!started) {
          started = true;
          deskMsgs.push(assistantMsg);
          setLiveState(true, '实时同屏连接中...');
        }
        applyLiveEvent(evt, assistantMsg);
        if (evt.type === 'done' || evt.type === 'error') {
          closeLiveES();
          setTimeout(() => { if(view === viewVersion && id === activeSessId) window.openDesktopSession(id,true); },350);
        }
      } catch (_) { recover(); }
    };
    liveES.onerror = recover;
  }

  window.openDesktopSession = async function (id, silent = false, retry = true, {recheck = false} = {}) {
    if (silent && id !== activeSessId) return;
    const version = ++fetchVersion;
    const previousKey = verifiedTargets.get(id);
    const input = document.getElementById('deskChatInput');
    if (!silent || activeSessId !== id) {
      // A repeated click still locks the view and fetches fresh permissions.
      // Keep the editor suspended only while reopening the very same route.
      const reopeningId = activeSessId === id ? id : '';
      ++viewVersion;
      rememberDraft(input);
      draftKey = '';
      promptTarget = null;
      activeSessId = id;
      canonicalId = id;
      closeLiveES();
      setAccess('locked');
      if (input) restoreDraft(input, null);
      deskMsgs = []; deskQueue = [];
      renderQueue(); renderMsgs(); setLiveState(false,'');
      document.getElementById('deskChatTitle').textContent = '正在打开会话…';
      document.getElementById('deskChatMeta').replaceChildren();
      document.getElementById('deskChatAvatar').style.display = 'none';
      window.onWorkbenchSessionChange?.(null, reopeningId);
    }
    window.renderDesktopSessions();
    try {
      const r = await fetch('/local/sessions/' + encodeURIComponent(id) + '?limit=30');
      if (id !== activeSessId || version !== fetchVersion) return;
      if ([401,403,404].includes(r.status)) {
        clearDrafts(previousKey);
        draftKey = '';
        throw new Error(tr('会话不可用，请刷新列表', 'Session unavailable. Refresh the list.'));
      }
      const d = await r.json();
      if (id !== activeSessId || version !== fetchVersion) return;
      if (!r.ok || d.session?.id !== id) throw new Error(d.error || '会话不可用，请刷新列表');
      const s = d.session;
      const target = sessionTarget(s, d.canonicalSessionId);
      const key = targetKey(target);
      if ((silent && promptTarget && promptTarget.workdir !== target.workdir) ||
          ((recheck || (silent && !promptTarget)) && previousKey && previousKey !== key)) {
        throw new Error(tr('会话项目或来源已改变，请重新选择','The project or source changed. Select the session again.'));
      }
      canonicalId = target.canonicalSessionId;
      const writable = ['chat','control'].includes(target.projectAccess);
      if (silent && draftKey && (key !== draftKey || (canChat() && !writable))) {
        ++viewVersion;
        closeLiveES();
      }
      const restore = !canChat() || key !== draftKey;
      if (input && draftKey && canChat() && (restore || !writable)) {
        rememberDraft(input);
        input.value = '';
      }
      draftKey = key;
      verifiedTargets.set(id, key);
      verifiedTargets.set(canonicalId, key);
      if (!writable) clearDrafts(key);
      if (restore && input) restoreDraft(input, drafts.get(key));
      // Cap only the current draft, leaving new messages and task controls
      // on the latest server permission.
      if (input?.value && target.projectAccess !== 'control') chatOnlyDraft = true;
      promptTarget = Object.freeze(target);
      setAccess(target.projectAccess);
      document.getElementById('deskChatTitle').textContent = s.title || id;
      const avatarEl = document.getElementById('deskChatAvatar');
      if (avatarEl) {
        avatarEl.style.display = 'flex';
        avatarEl.innerHTML = logoOf(s.providerId, 30);
      }
      const metaEl = document.getElementById('deskChatMeta');
      if (metaEl) {
        const pills = [];
        if (activeAccess !== 'control') pills.push('<span class="sess-pill">'+accessName[activeAccess]+'</span>');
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
      // A native file timestamp is only an activity hint. No Bridge stream
      // owns this view, so keep polling for progress and the final answer.
      if (d.hasLiveRun) {
        if (liveES && runId !== d.runId) closeLiveES();
        updateRunControls(d.runId, d.canCancel);
        if (!liveES) attachDesktopStream(id, retry);
      } else {
        closeLiveES();
        setLiveState(false, s.running ? tr('原生会话近期有活动，正在自动刷新','Recent native activity · refreshing') : '');
      }
      if (typeof window.onWorkbenchSessionChange === 'function') window.onWorkbenchSessionChange({...s, projectAccess:activeAccess, expectedTarget:promptTarget});
    } catch (err) {
      if (version !== fetchVersion || activeSessId !== id) return;
      ++viewVersion;
      rememberDraft(input);
      closeLiveES(); setAccess('locked'); setLiveState(false,'');
      if(input) input.value = '';
      deskMsgs=[]; deskQueue=[]; renderQueue();
      document.getElementById('deskChatMsgs').textContent = err.message;
      document.getElementById('deskChatTitle').textContent = '会话不可用';
      document.getElementById('deskChatMeta').replaceChildren();
      window.onWorkbenchSessionChange?.(null);
    }
  };

  // While an SSE reader owns the transcript, refresh controls independently.
  // In particular, queued messages from other devices must appear mid-turn.
  async function refreshTasks() {
    const view = viewVersion, change = ++queueVersion, id = activeSessId, expected = runId;
    try {
      const r = await fetch('/local/sessions/' + encodeURIComponent(id) + '?limit=1');
      const d = await r.json();
      if (view !== viewVersion || change !== queueVersion || !liveStreaming || runId !== expected) return;
      if (!r.ok || d.session?.id !== id || targetKey(sessionTarget(d.session,d.canonicalSessionId)) !== draftKey ||
          (d.session.projectAccess && d.session.projectAccess !== activeAccess) ||
          (expected && (!d.hasLiveRun || expected !== d.runId))) {
        await window.openDesktopSession(id,true);
        return;
      }
      deskQueue = d.queue || [];
      renderQueue();
      if (d.hasLiveRun && (!expected || expected === d.runId)) updateRunControls(d.runId, d.canCancel);
    } catch (_) { /* Next scheduled refresh retries without disturbing the stream. */ }
  }

  window.recoverDesktopDraft = function (qid) {
    const input = document.getElementById('deskChatInput');
    const item = deskQueue.find(q => q.interrupted && q.canRemove && q.id === qid);
    if (!input || !item || !canChat()) return;
    if (input.value) return window.toast?.(tr('请先保留或清空当前草稿','Save or clear the current draft first'));
    input.value = item.prompt || '';
    input.focus();
  };

  window.removeDesktopQueue = async function (qid) {
    if (!activeSessId || !canChat()) return;
    const ids = deskQueue.filter(q => q.id && q.canRemove && (!qid || q.id === qid)).map(q => q.id);
    if (!ids.length) return;
    const view = viewVersion;
    const change = ++queueVersion;
    try {
      for (const id of ids) {
        if (view !== viewVersion || !canChat()) return;
        const qs = '?qid=' + encodeURIComponent(id);
        const r = await fetch('/local/sessions/' + encodeURIComponent(activeSessId) + '/queue' + qs, { method: 'DELETE' });
        const d = await r.json();
        if (view !== viewVersion) return;
        if (!r.ok) throw new Error(d.error || tr('移除失败，请刷新队列','Could not remove task. Refresh the queue.'));
        if (change === queueVersion) {
          deskQueue = d.queue || [];
          renderQueue();
        }
      }
    } catch (e) {
      if (view === viewVersion) window.toast?.(e.message);
    }
  };

  window.sendDesktopChat = async function (steer = false) {
    const input = document.getElementById('deskChatInput');
    const prompt = input?.value.trim();
    const id = activeSessId;
    if (!id || !prompt || !promptTarget || !canChat() || (steer && (activeAccess !== 'control' || !runId || cancelling))) return;
    const key = draftKey;
    const draft = captureDraft(input);
    if (steer && draft.chatOnly) return window.toast?.(tr('此草稿仅可对话，请使用发送', 'This draft is chat-only. Use Send.'));
    const expectedTarget = draft.chatOnly ? {...promptTarget, projectAccess:'chat'} : promptTarget;
    const route = steer ? '/steer?runId=' + encodeURIComponent(runId) : '/messages';
    let view = steer ? ++viewVersion : viewVersion;
    const current = () => view === viewVersion && id === activeSessId && draftKey === targetKey(expectedTarget);
    ++fetchVersion;
    const change = ++queueVersion;
    draft.pendingView = view;
    retainDraft(key, draft);
    restoreDraft(input, null);
    drafts.delete(key);
    showRecovery();
    const wasLive = liveStreaming && !steer;
    if (!wasLive) {closeLiveES(); updateRunControls('', false); setLiveState(true,'正在发送…');}
    let ownsStream = false;
    let rejected = false;
    try {
      const resp = await fetch('/local/sessions/' + encodeURIComponent(id) + route, {
        method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({prompt, expectedTarget}),
      });
      if (!resp.ok) {
        rejected = true;
        throw new Error((await resp.json().catch(() => ({}))).error || '发送失败');
      }
      discardDraft(key, draft);
      if (!current()) {await resp.body?.cancel(); return;}
      if (resp.status === 202) {
        const d = await resp.json();
        if (!current()) return;
        if (change === queueVersion) {deskQueue = d.queue || []; renderQueue();}
        window.toast?.('已加入当前会话队列');
        if (!wasLive && !liveES) await window.openDesktopSession(id, true);
        return;
      }
      ownsStream = true;
      // The previous run may have finished between typing and POST. Its
      // reader must never clear the new run's controls on a late EOF.
      if (wasLive) view = ++viewVersion;
      closeLiveES();
      updateRunControls(resp.headers?.get('X-MeshDesk-Run-ID'), resp.headers?.get('X-MeshDesk-Can-Cancel') === 'true');
      const assistantMsg = {role:'assistant',content:'',tools:[]};
      deskMsgs.push({role:'user',content:prompt},assistantMsg);
      renderMsgs(); setLiveState(true,'正在执行…');
      const reader=resp.body.getReader(), dec=new TextDecoder();
      let buf='', terminal=false;
      const check = sessionSequence();
      while (current()) {
        const {value,done}=await reader.read();
        if (!current()) {await reader.cancel(); break;}
        if (done) {
          if (!terminal) throw new Error('输出中断，正在核对会话');
          break;
        }
        buf+=dec.decode(value,{stream:true});
        const lines=buf.split('\n');
        buf=lines.pop();
        for (const line of lines) {
          if (!line.startsWith('data:')) continue;
          try {
            const evt=JSON.parse(line.slice(5).trim());
            if (terminal || (evt.runId && runId && evt.runId !== runId)) throw new Error('任务已变化');
            if (!runId && evt.runId) updateRunControls(evt.runId, true);
            check(evt);
            terminal=evt.type==='done' || evt.type==='error';
            applyLiveEvent(evt,assistantMsg);
            if (evt.type==='error') window.toast?.(evt.text || '执行失败');
          } catch (_) {
            await reader.cancel().catch(() => {});
            throw new Error('输出不完整，正在重新核对会话');
          }
        }
      }
    } catch(err) {
      if (retainedDrafts.get(key)?.has(draft)) {
        draft.pendingView = null;
        if (key === draftKey && canChat()) {
          if (current() && !input.value) {
            discardDraft(key, draft);
            restoreDraft(input, draft);
          } else showRecovery();
        } else if (rejected && !drafts.has(key)) {
          // Only an explicit rejection may populate an inactive composer.
          // Unknown delivery stays available for manual recovery instead.
          discardDraft(key, draft);
          drafts.set(key, draft);
        }
      }
      if (!current()) return;
      if (!wasLive && !runId && !liveES) setLiveState(false,'');
      window.toast?.(rejected || ownsStream ? err.message : tr('发送未确认，重发前请核对会话', 'Send unconfirmed. Check the chat before resending.'));
    } finally {
      if (current() && ownsStream) {
        setLiveState(false,'');
        setTimeout(() => {if(current() && !liveStreaming) window.openDesktopSession(id,true);},300);
        window.loadDesktopSessions(false);
      }
    }
  };

  window.cancelDesktopChat = async function () {
    if (!activeSessId || !canChat() || !canCancel || !runId || cancelling) return;
    const view = viewVersion, expected = runId;
    cancelling = expected;
    setLiveState(true, tr('正在停止…','Stopping…'));
    try {
      const r = await fetch('/local/sessions/' + encodeURIComponent(activeSessId) + '/cancel?runId=' + encodeURIComponent(expected), {method:'POST'});
      const data = await r.json();
      if (view !== viewVersion || expected !== runId) return;
      if (!r.ok || !data.cancelled) throw new Error(data.error || tr('任务已结束或已切换','Task has ended or changed'));
      // Keep reading until the terminal event, including the last output.
      window.toast?.(tr('已请求停止当前任务','Stop requested'));
    } catch (e) {
      if (view !== viewVersion || expected !== runId) return;
      cancelling = '';
      setLiveState(true, '');
      window.toast?.(e.message);
      refreshTasks();
    }
  };

  window.loadDesktopApprovals = async function () {
    const version=++approvalVersion;
    const box = document.getElementById('deskApprovalBox');
    if (!box) return;
    try {
      const r = await fetch('/local/approvals');
      const d = await r.json();
      if (version !== approvalVersion) return;
      const items = d.items || [];
      if (!items.length) {
        box.style.display = 'none';
        box.innerHTML = '';
        return;
      }
      box.style.display = 'flex';
      box.innerHTML = items.map((it) => `
        <div class="sess-apr-card">
          <div class="sess-apr-context">${[it.projectName, it.providerId, it.sessionId?.slice(-8)].filter(Boolean).map(escHtml).join(' · ')}</div>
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
      const response = await fetch('/local/approvals/' + encodeURIComponent(id) + '/decide', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ decision: approve ? 'approve' : 'reject' }),
      });
      if (!response.ok) {
        window.toast?.('审批已处理、已过期或权限已变化');
        window.loadDesktopApprovals();
        return;
      }
      if (typeof toast === 'function') toast(approve ? '已批准高风险操作' : '已拒绝高风险操作');
      window.loadDesktopApprovals();
    } catch (_) { window.toast?.('审批结果未确认，请刷新后核对'); }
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
      const owner = hubES;
      hubES.onmessage = (e) => {
        if (owner !== hubES) return;
        try {
          const evt = JSON.parse(e.data || '{}');
          if (evt.type === 'connected' || evt.type === 'heartbeat') {
            hubConnected = true;
            return;
          }
          hubConnected = true;
          if (evt.type === 'project_access_changed') {
            // The event is host-wide. Reopen locks the composer immediately
            // and checks access before restoring or purging this chat's drafts.
            if (activeSessId) window.openDesktopSession(activeSessId, false, true, {recheck:true});
            window.loadDesktopSessions(false);
            window.loadDesktopApprovals();
            return;
          }
          if(evt.type === 'weixin_connected' || evt.type === 'weixin_disconnected') window.loadWeixinStatus?.();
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
            if (evt.sessionId && evt.sessionId === canonicalId && typeof window.wbRefreshGitPanel === 'function') {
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
            if (evt.sessionId && evt.sessionId === canonicalId) {
              if (!liveStreaming && !liveES) window.openDesktopSession(activeSessId, true);
              else if (evt.type === 'queue_changed') refreshTasks();
            }
          }
        } catch (_) {}
      };
      hubES.onerror = () => { if (owner === hubES) hubConnected = false; };
    } catch (_) {}
  }

  let modalVersion = 0;
  window.openNewDesktopSessionModal = function (preselectProviderId = '', projectDir = '', origin = '') {
    const source = document.getElementById('newSessOrigin');
    const sourceRow = document.getElementById('newSessOriginRow');
    const provSel = document.getElementById('newSessProvider');
    const dirSel = document.getElementById('newSessWorkdir');
    const titleInp = document.getElementById('newSessTitle');
    const modal = document.getElementById('newSessModal');
    if (!provSel || !dirSel || !modal) return;
    const allProvs = window.__lastProviders || [];
    const list = allProvs.filter(p => p?.available && !p.disabled);
    const scoped = projectDir && deskSessions.find(s => s.workdir === projectDir &&
      s.providerId === preselectProviderId && originOf(s) === origin && ['chat','control'].includes(s.projectAccess));
    const dirs = scoped ? [projectDir] : [...new Set(window.__lastAllowedDirs || [])];
    if ((preselectProviderId && !list.some(p => p.id === preselectProviderId)) ||
        (projectDir && !scoped)) {
      window.showToast?.(tr('目标智能体或项目已不可用，请刷新','Agent or project unavailable. Refresh the list.'));
      return;
    }
    ++modalVersion;
    provSel.replaceChildren(...list.map(p => new Option(p.name || nameOf(p.id),p.id)));
    if (preselectProviderId) provSel.value = preselectProviderId;
    provSel.disabled = !!projectDir;
    dirSel.disabled = !!projectDir;
    dirSel.replaceChildren();
    if (dirs.length !== 1) dirSel.add(new Option(dirs.length ? '请先选择项目目录' : '请先在设置中授权可对话的项目', ''));
    for (const dir of dirs) {
      const suffix = (scoped?.projectAccess || window.__projectAccess?.[dir]) === 'chat' ? ' · 可对话' : '';
      dirSel.add(new Option(dir + suffix, dir));
    }
    if (projectDir) dirSel.value = projectDir;
    const worktree = document.getElementById('newSessWorktree');
    const permission = document.getElementById('newSessPerm');
    const create = document.getElementById('btnCreateDeskSess');
    dirSel.onchange = () => {
      const control = dirSel.value && (scoped?.projectAccess || window.__projectAccess?.[dirSel.value] || 'control') === 'control';
      if (worktree) {worktree.value = ''; worktree.disabled = !control || window.__autoSessionDirs?.has(dirSel.value) === true ||
        !window.__lastAllowedDirs?.includes(dirSel.value);}
      if (permission) {
        permission.value = 'supervised';
        permission.disabled = !control || provSel.value !== 'codex';
        permission.parentElement.hidden = permission.disabled;
      }
      if (create) create.disabled = !dirSel.value || !provSel.value;
    };
    provSel.onchange = () => {
      const provider = list.find(p => p.id === provSel.value);
      if (source) {
        const dual = ['codex','antigravity'].includes(provSel.value);
        if (sourceRow) sourceRow.hidden = !dual;
        source.replaceChildren(new Option(tr('跟随智能体设置','Use agent preference'),''));
        if (dual) {
          for (const id of ['desktop','cli']) {
            const available = id === 'desktop' ? provider?.hasDesktop : provider?.hasCli;
            if (available || origin === id) source.add(new Option(originName(id),id));
          }
        }
        source.value = dual ? origin : '';
        source.disabled = !!origin;
      }
      dirSel.onchange();
    };
    provSel.onchange();
    if (titleInp) titleInp.value = '';
    modal.classList.add('show');
  };

  window.closeNewDesktopSessionModal = function () {
    ++modalVersion;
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
    if (!dirSel?.value || btn?.disabled) return;
    const owner = viewVersion, modal = modalVersion;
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
          originForm: document.getElementById('newSessOrigin')?.value || '',
          model: (chosenProv && chosenProv.defaultModel) || '',
          workdir: (dirSel?.value || '').trim(),
          title: (titleInp?.value || '').trim(),
          worktreeBranch: (wtInp?.value || '').trim(),
          permissionMode: (permSel?.value || 'supervised').trim(),
        }),
      });
      const data = await resp.json().catch(() => ({}));
      if (modal !== modalVersion) {
        if (resp.ok) await window.loadDesktopSessions(false);
        return;
      }
      if (!resp.ok || !data.session?.id) {
        if (window.showToast) window.showToast(data.error || ('创建失败 HTTP ' + resp.status));
        return;
      }
      window.closeNewDesktopSessionModal();
      await window.loadDesktopSessions(false);
      if (owner !== viewVersion) return;
      await window.openDesktopSession(data.session.id, false);
      const inp = document.getElementById('deskChatInput');
      if (inp) inp.focus();
      if (window.showToast) window.showToast('已创建会话，手机端已实时同步');
    } catch (e) {
      if (window.showToast) window.showToast('创建失败：' + e.message);
    } finally {
      if (btn && modal === modalVersion) btn.disabled = false;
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
        } else if (activeSessId && liveStreaming) await refreshTasks();
      }, 3000);
    }
  };
  window.__getDeskSessions = () => deskSessions;
  window.steerDesktopChat = () => window.sendDesktopChat(true);
  window.reconnectHubEvents = function () { ensureHubEvents(true); };
  setTimeout(() => ensureHubEvents(false), 300);
})();
