(() => {
  let deskSessions = [];
  let activeSessId = '';
  let activeProviderFilter = 'all';
  const collapsedProjects = new Set();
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

  function renderLiteMarkdown(raw) {
    const blocks = [];
    let s = escHtml(raw || '');
    s = s.replace(/```[^\n]*\n([\s\S]*?)```/g, (_, code) => {
      blocks.push('<pre><code>' + code + '</code></pre>');
      return '@@CODEBLOCK_' + (blocks.length - 1) + '@@';
    });
    s = s.replace(/`([^`\n]+)`/g, '<code>$1</code>');
    s = s.replace(/\*\*([^*\n]+)\*\*/g, '<strong>$1</strong>');
    s = s.replace(/^###\s+(.+)$/gm, '<h3>$1</h3>');
    s = s.replace(/^##\s+(.+)$/gm, '<h2>$1</h2>');
    s = s.replace(/^#\s+(.+)$/gm, '<h1>$1</h1>');
    s = s.replace(/@@CODEBLOCK_(\d+)@@/g, (_, idx) => blocks[Number(idx)] || '');
    return s;
  }

  function setLiveState(running, hint = '') {
    liveStreaming = running;
    const badge = document.getElementById('deskLiveBadge');
    const stopBtn = document.getElementById('deskBtnStop');
    const sendBtn = document.getElementById('deskBtnSend');
    const statusEl = document.getElementById('deskChatStatus');
    if (badge) badge.style.display = running ? 'inline-flex' : 'none';
    if (stopBtn) stopBtn.style.display = running ? 'inline-flex' : 'none';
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

  window.setDesktopProviderFilter = function (pid) {
    activeProviderFilter = pid || 'all';
    window.renderDesktopSessions();
  };

  window.toggleDesktopProject = function (proj) {
    if (collapsedProjects.has(proj)) collapsedProjects.delete(proj);
    else collapsedProjects.add(proj);
    window.renderDesktopSessions();
    fetch('/local/sync', {
      method: 'PUT',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ collapsedProjects: Array.from(collapsedProjects) }),
    }).catch(() => {});
  };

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

  function renderProviderTabs() {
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
    let html = `<button class="sess-tab ${activeProviderFilter === 'all' ? 'active' : ''}" onclick="setDesktopProviderFilter('all')"><span>全部</span><span class="sess-tab-cnt">${deskSessions.length}</span></button>`;
    for (const pid of ordered) {
      const active = activeProviderFilter === pid ? 'active' : '';
      html += `<button class="sess-tab ${active}" onclick="setDesktopProviderFilter('${escHtml(pid)}')">${logoOf(pid, 15)}<span>${escHtml(nameOf(pid))}</span><span class="sess-tab-cnt">${counts.get(pid)}</span></button>`;
    }
    tabBox.innerHTML = html;
  }

  window.renderDesktopSessions = function () {
    const el = document.getElementById('desktopSessList');
    if (!el) return;
    renderProviderTabs();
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
    if (!list.length) { el.innerHTML = '<div class="empty" style="text-align:center;padding:24px 8px">暂无匹配会话</div>'; return; }
    const groups = new Map();
    for (const s of list) {
      const proj = s.projectName || '默认工作区';
      if (!groups.has(proj)) groups.set(proj, []);
      groups.get(proj).push(s);
    }
    let html = '';
    for (const [proj, items] of groups.entries()) {
      const isCol = !q && collapsedProjects.has(proj);
      html += `<button class="sess-proj-hd ${isCol ? 'collapsed' : ''}" data-proj="${escHtml(proj)}" onclick="toggleDesktopProject(this.dataset.proj)">${chevSvg}${folderSvg}<span class="sess-proj-name" title="${escHtml(proj)}">${escHtml(proj)}</span><span class="sess-proj-cnt">${items.length}</span></button>`;
      if (isCol) continue;
      for (const s of items) {
        const active = s.id === activeSessId ? 'active' : '';
        const live = s.running ? '<span class="live-badge"><i class="dot ok"></i>运行中</span>' : '';
        const when = fmtSessTime(s.updatedAt);
        html += `<div class="sess-item ${active}" onclick="openDesktopSession('${escHtml(s.id)}')">
          ${logoOf(s.providerId, 22)}
          <div class="sess-item-body">
            <div class="sess-item-top"><span class="sess-item-title" title="${escHtml(s.title || s.id)}">${escHtml(s.title || s.id)}</span>${live}</div>
            <div class="sess-item-sub"><span>${escHtml(nameOf(s.providerId))}</span>${when ? `<span class="sess-item-time">${escHtml(when)}</span>` : ''}</div>
          </div>
        </div>`;
      }
    }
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
    liveES = new EventSource('/local/sessions/' + encodeURIComponent(id) + '/stream');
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
        if (s.providerId) pills.push(`<span class="sess-pill">${escHtml(nameOf(s.providerId))}</span>`);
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

  function ensureHubEvents() {
    if (hubES) return;
    try {
      hubES = new EventSource('/local/events');
      hubES.onmessage = (e) => {
        try {
          const evt = JSON.parse(e.data || '{}');
          if (evt.type === 'connected' || evt.type === 'heartbeat') {
            hubConnected = true;
            return;
          }
          hubConnected = true;
          if (evt.type === 'approval_requested' || evt.type === 'approval_resolved') {
            window.loadDesktopApprovals();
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
})();
