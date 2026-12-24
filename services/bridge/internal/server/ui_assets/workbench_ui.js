(function () {
  let curSess = null;
  let panelVersion = 0, diffVersion = 0;
  const canControl = () => curSess?.id && (!curSess.projectAccess || curSess.projectAccess === 'control');
  let drawerOpen = false;
  let drawerTab = 'diff';
  let sessListCollapsed = localStorage.getItem('meshdesk_sess_list_collapsed') === '1';
  let termCwd = '';
  let termRunId = '';
  let atFiles = [];
  let atTimer = null;
  let cmdIdx = 0;

  const $ = (id) => document.getElementById(id);
  const esc = (s) => String(s || '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

  function applySessListState() {
    const col = $('sessListCol');
    const btn = $('btnToggleSessList');
    if (col) col.classList.toggle('collapsed', sessListCollapsed);
    if (btn) btn.classList.toggle('active', sessListCollapsed);
  }

  window.wbToggleSessList = function (force) {
    sessListCollapsed = typeof force === 'boolean' ? force : !sessListCollapsed;
    localStorage.setItem('meshdesk_sess_list_collapsed', sessListCollapsed ? '1' : '0');
    applySessListState();
  };

  window.onWorkbenchSessionChange = function (sess) {
    if (curSess?.id !== sess?.id) {
      panelVersion++;
      clearTimeout(atTimer);
      atFiles = []; termCwd = ''; termRunId = '';
      for (const id of ['wbGitFileList','wbGitDiffCode','wbCheckpointList','wbGitBranchBar','deskTermOut','deskTermCwd','deskAtMenu']) {
        if ($(id)) $(id).replaceChildren();
      }
      for (const id of ['deskTermInput','wbCommitMsg']) { if ($(id)) $(id).value = ''; }
      if ($('deskTermStopBtn')) $('deskTermStopBtn').style.display = 'none';
      if ($('deskAtMenu')) $('deskAtMenu').style.display = 'none';
      if (drawerOpen) window.wbToggleDiffDrawer(false);
    }
    curSess = sess || null;
    const has = canControl();
    if ($('deskPermSel')) {
      $('deskPermSel').style.display = has ? '' : 'none';
      if (has) $('deskPermSel').value = curSess.permissionMode || 'supervised';
    }
    if ($('deskDiffToggleBtn')) $('deskDiffToggleBtn').style.display = has ? '' : 'none';
    if ($('deskTermShortcutBtn')) $('deskTermShortcutBtn').style.display = has ? '' : 'none';
    if (has && curSess.workdir) {
      termCwd = curSess.workdir;
      if ($('deskTermCwd')) $('deskTermCwd').textContent = termCwd;
    }
    if (has) window.wbRefreshGitPanel(true);
  };

  window.wbChangePermission = async function (mode) {
    const view = panelVersion;
    if (!canControl()) return;
    try {
      const r = await fetch('/local/sessions/' + encodeURIComponent(curSess.id) + '/permission', {
        method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ mode }),
      });
      if (view !== panelVersion) return;
      if (r.ok) {
        curSess.permissionMode = mode;
        const lbl = mode === 'full_access' ? '全自动模式' : mode === 'auto_edits' ? '自动编辑模式' : '审批模式';
        if (window.showToast) window.showToast('当前会话已切换为：' + lbl);
      }
    } catch (_) {}
  };

  window.wbToggleDiffDrawer = function (force) {
    drawerOpen = typeof force === 'boolean' ? force : !drawerOpen;
    const el = $('deskDiffDrawer');
    if (el) el.style.display = drawerOpen ? 'flex' : 'none';
    $('deskDiffToggleBtn')?.classList.toggle('active', drawerOpen);
    if (drawerOpen) {
      if (drawerTab === 'terminal') $('deskTermInput')?.focus();
      else window.wbRefreshGitPanel(false);
    }
  };

  window.wbOpenRightTab = function (tab) {
    if (!drawerOpen) window.wbToggleDiffDrawer(true);
    window.wbSwitchDrawerTab(tab);
  };

  window.wbSwitchDrawerTab = function (tab) {
    drawerTab = tab === 'checkpoints' ? 'checkpoints' : tab === 'terminal' ? 'terminal' : 'diff';
    $('wbTabDiff')?.classList.toggle('active', drawerTab === 'diff');
    $('wbTabTerm')?.classList.toggle('active', drawerTab === 'terminal');
    $('wbTabCp')?.classList.toggle('active', drawerTab === 'checkpoints');
    if ($('wbDiffPane')) $('wbDiffPane').style.display = drawerTab === 'diff' ? 'flex' : 'none';
    if ($('wbTermPane')) $('wbTermPane').style.display = drawerTab === 'terminal' ? 'flex' : 'none';
    if ($('wbCpPane')) $('wbCpPane').style.display = drawerTab === 'checkpoints' ? 'flex' : 'none';
    if (drawerTab === 'checkpoints') window.wbLoadCheckpoints();
    else if (drawerTab === 'terminal') setTimeout(() => $('deskTermInput')?.focus(), 20);
    else window.wbRefreshGitPanel(false);
  };

  function renderDiffLines(raw) {
    if (!raw) return '<span class="muted">（无差异内容）</span>';
    return raw.split('\n').map(line => {
      const cls = line.startsWith('+') && !line.startsWith('+++') ? 'diff-add'
        : line.startsWith('-') && !line.startsWith('---') ? 'diff-del'
        : line.startsWith('@@') ? 'diff-hunk' : '';
      return `<div class="${cls}">${esc(line)}</div>`;
    }).join('');
  }

  window.wbRefreshGitPanel = async function (badgeOnly) {
    const view = panelVersion;
    if (!canControl()) return;
    try {
      const r = await fetch('/local/sessions/' + encodeURIComponent(curSess.id) + '/git/status');
      if (!r.ok) return;
      const d = await r.json();
      if (view !== panelVersion) return;
      const files = Array.isArray(d.files) ? d.files : [];
      const add = files.reduce((a, f) => a + (f.added || 0), 0);
      const del = files.reduce((a, f) => a + (f.deleted || 0), 0);
      const btn = $('deskDiffToggleBtn');
      if (btn) {
        btn.innerHTML = d.isGitRepo && files.length
          ? `工作区 <strong>${files.length}</strong> <span class="wb-add">+${add}</span> <span class="wb-del">-${del}</span>`
          : '工作区';
      }
      if (badgeOnly && !drawerOpen) return;
      const bar = $('wbGitBranchBar');
      if (bar) {
        bar.innerHTML = d.isGitRepo
          ? `<span>⎇ ${esc(d.branch || 'HEAD')}${d.isWorktree ? ' (Worktree)' : ''}</span>${d.isWorktree ? `<button class="link-btn" type="button" onclick="wbCleanupWorktree()">清理 Worktree</button>` : ''}`
          : '<span>当前目录非 Git 仓库</span>';
      }
      const listEl = $('wbGitFileList');
      if (listEl) {
        listEl.innerHTML = !files.length
          ? '<div class="muted" style="padding:10px;font-size:12px">工作区干净，暂无未提交改动</div>'
          : files.map(f => `
            <div class="wb-file-row" onclick="wbOpenFileDiff('${esc(f.path)}', ${f.untracked ? 'true' : 'false'})">
              <span class="wb-fstat">${esc(f.status || 'M')}</span>
              <span class="wb-fpath mono" title="${esc(f.path)}">${esc(f.path)}</span>
              <span class="wb-fnum mono"><i class="wb-add">+${f.added || 0}</i> <i class="wb-del">-${f.deleted || 0}</i></span>
              <button class="link-btn" type="button" title="撤销改动" onclick="event.stopPropagation();wbDiscardFile('${esc(f.path)}', ${f.untracked ? 'true' : 'false'})">撤销</button>
            </div>`).join('');
      }
      if (drawerTab === 'checkpoints') window.wbLoadCheckpoints();
    } catch (_) {}
  };

  window.wbOpenFileDiff = async function (relPath, untracked) {
    const view = panelVersion, diff = ++diffVersion;
    if (!canControl()) return;
    const el = $('wbGitDiffCode');
    if (el) el.innerHTML = '<span class="muted">加载 Diff 中...</span>';
    try {
      const r = await fetch(`/local/sessions/${encodeURIComponent(curSess.id)}/git/diff?path=${encodeURIComponent(relPath)}&untracked=${untracked ? '1' : '0'}`);
      const d = await r.json();
      if (diff !== diffVersion || view !== panelVersion) return;
      if (el) el.innerHTML = r.ok ? renderDiffLines(d.diff || '') : `<span class="wb-del">${esc(d.error || '加载失败')}</span>`;
    } catch (e) { if (view === panelVersion && diff === diffVersion && el) el.textContent = String(e); }
  };

  window.wbDiscardFile = async function (relPath, untracked) {
    if (!canControl() || !confirm('确认撤销文件改动：' + relPath + ' ？')) return;
    const r = await fetch(`/local/sessions/${encodeURIComponent(curSess.id)}/git/discard`, {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ path: relPath, untracked }),
    });
    if (r.ok) { if (window.showToast) window.showToast('已撤销：' + relPath); window.wbRefreshGitPanel(false); }
  };

  window.wbCommitAll = async function () {
    const view = panelVersion;
    if (!canControl()) return;
    const inp = $('wbCommitMsg');
    const msg = (inp?.value || '').trim();
    if (!msg) { if (window.showToast) window.showToast('请输入提交说明'); return; }
    const r = await fetch(`/local/sessions/${encodeURIComponent(curSess.id)}/git/commit`, {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ message: msg, stageAll: true }),
    });
    const d = await r.json().catch(() => ({}));
    if (view !== panelVersion) return;
    if (!r.ok) { if (window.showToast) window.showToast(d.error || '提交失败'); return; }
    if (inp) inp.value = '';
    if (window.showToast) window.showToast('提交成功 (' + (d.commitHash || '') + ')');
    window.wbRefreshGitPanel(false);
  };

  window.wbLoadCheckpoints = async function () {
    const view = panelVersion;
    if (!canControl()) return;
    const box = $('wbCheckpointList');
    if (!box) return;
    try {
      const r = await fetch(`/local/sessions/${encodeURIComponent(curSess.id)}/checkpoints`);
      const d = await r.json();
      if (view !== panelVersion) return;
      const list = Array.isArray(d.checkpoints) ? d.checkpoints : [];
      box.innerHTML = !list.length
        ? '<div class="muted" style="padding:10px;font-size:12px">暂无轮次快照；每轮对话结束会自动生成</div>'
        : list.map(cp => `
          <div class="wb-cp-item">
            <div style="min-width:0;flex:1">
              <div style="font-size:12.5px;font-weight:600">${esc(cp.summary || 'Turn 快照')}</div>
              <div class="muted mono" style="font-size:11px">${esc(cp.hash)} · ${esc(String(cp.createdAt || '').replace('T', ' ').slice(0, 19))}</div>
            </div>
            <button class="btn sm" type="button" onclick="wbRevertCheckpoint('${esc(cp.ref)}')">回滚</button>
          </div>`).join('');
    } catch (_) {}
  };

  window.wbCreateCheckpoint = async function () {
    if (!canControl()) return;
    const r = await fetch(`/local/sessions/${encodeURIComponent(curSess.id)}/checkpoints`, {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ summary: '手动快照' }),
    });
    if (r.ok) { if (window.showToast) window.showToast('已创建隐藏 Git 快照'); window.wbLoadCheckpoints(); }
  };

  window.wbRevertCheckpoint = async function (ref) {
    if (!canControl() || !confirm('确认将当前工作区文件还原到此快照？未保存修改将被覆盖。')) return;
    const r = await fetch(`/local/sessions/${encodeURIComponent(curSess.id)}/checkpoints/revert`, {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ ref }),
    });
    const d = await r.json().catch(() => ({}));
    if (!r.ok) { if (window.showToast) window.showToast(d.error || '回滚失败'); return; }
    if (window.showToast) window.showToast('已安全还原到指定快照');
    window.wbRefreshGitPanel(false);
  };

  window.wbCleanupWorktree = async function () {
    if (!curSess?.workdir || !confirm('确认移除当前隔离 Worktree 工作区？')) return;
    const repoDir = curSess.workdir.split(/[\\/]\.meshdesk-worktrees[\\/]/)[0];
    const r = await fetch('/local/git/worktrees', {
      method: 'DELETE', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ workdir: repoDir, worktreePath: curSess.workdir, force: true }),
    });
    const d = await r.json().catch(() => ({}));
    if (window.showToast) window.showToast(r.ok ? '已清理隔离 Worktree' : (d.error || '清理失败'));
  };

  window.wbToggleTerminal = function (force) {
    if (force === false) { window.wbToggleDiffDrawer(false); return; }
    if (drawerOpen && drawerTab === 'terminal' && force !== true) { window.wbToggleDiffDrawer(false); return; }
    window.wbOpenRightTab('terminal');
  };
  window.wbClearTerminal = function () { if ($('deskTermOut')) $('deskTermOut').textContent = ''; };
  window.wbStopTerminal = async function () {
    if (!termRunId) return;
    await fetch('/local/terminal/cancel', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ runId: termRunId }) }).catch(() => {});
  };

  window.wbRunTerminalCmd = async function () {
    const view = panelVersion;
    const inp = $('deskTermInput'), out = $('deskTermOut'), stopBtn = $('deskTermStopBtn');
    const cmd = (inp?.value || '').trim();
    if (!cmd || termRunId || !canControl()) return;
    inp.value = '';
    termRunId = 'term_' + Date.now();
    if (out) { out.textContent += (out.textContent ? '\n' : '') + '$ ' + cmd + '\n'; out.scrollTop = out.scrollHeight; }
    if (stopBtn) stopBtn.style.display = '';
    try {
      const resp = await fetch('/local/terminal/exec', {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ command: cmd, cwd: termCwd || curSess?.workdir || '', runId: termRunId }),
      });
      if (view !== panelVersion) return;
      if (!resp.ok || !resp.body) { if (out) out.textContent += '[执行失败 HTTP ' + resp.status + ']\n'; return; }
      const reader = resp.body.getReader(), dec = new TextDecoder();
      let buf = '';
      while (true) {
        const { value, done } = await reader.read();
        if (view !== panelVersion) { await reader.cancel(); break; }
        if (done) break;
        buf += dec.decode(value, { stream: true });
        const parts = buf.split('\n\n');
        buf = parts.pop() || '';
        for (const chunk of parts) {
          const ln = chunk.split('\n').find(l => l.startsWith('data:'));
          if (!ln) continue;
          try {
            const ev = JSON.parse(ln.slice(5).trim());
            if (ev.type === 'cwd' && ev.cwd) { termCwd = ev.cwd; if ($('deskTermCwd')) $('deskTermCwd').textContent = termCwd; }
            else if ((ev.type === 'stdout' || ev.type === 'stderr' || ev.type === 'error') && out) {
              out.textContent += ev.text || '';
              out.scrollTop = out.scrollHeight;
            }
          } catch (_) {}
        }
      }
    } finally {
      if (view === panelVersion) {
        termRunId = '';
      if (stopBtn) stopBtn.style.display = 'none';
        if (drawerOpen) window.wbRefreshGitPanel(false);
      }
    }
  };

  window.wbHandleAtInput = function (inp) {
    const view = panelVersion;
    const menu = $('deskAtMenu');
    if (!menu || !curSess?.id || !['control','chat'].includes(curSess.projectAccess || 'control')) return;
    const val = inp.value || '', m = val.match(/(?:^|\s)@([^\s]*)$/);
    if (!m) { menu.style.display = 'none'; atFiles = []; return; }
    const q = m[1] || '';
    clearTimeout(atTimer);
    atTimer = setTimeout(async () => {
      try {
        const r = await fetch(`/local/sessions/${encodeURIComponent(curSess.id)}/files?q=${encodeURIComponent(q)}`);
        const d = await r.json();
        if (view !== panelVersion || inp.value !== val) return;
        atFiles = Array.isArray(d.files) ? d.files.slice(0, 10) : [];
        if (!atFiles.length) { menu.style.display = 'none'; return; }
        menu.innerHTML = atFiles.map(f => `<button type="button" class="wb-at-item mono" onclick="wbPickAtFile('${esc(f)}')">@${esc(f)}</button>`).join('');
        menu.style.display = 'flex';
      } catch (_) {}
    }, 120);
  };

  window.wbPickAtFile = function (rel) {
    const inp = $('deskChatInput'), menu = $('deskAtMenu');
    if (inp) { inp.value = inp.value.replace(/(^|\s)@[^\s]*$/, '$1@' + rel + ' '); inp.focus(); }
    if (menu) menu.style.display = 'none';
    atFiles = [];
  };

  window.wbHandleChatKeydown = function (e) {
    if (e.key === 'Escape' && $('deskAtMenu')) { $('deskAtMenu').style.display = 'none'; return; }
    if (e.key === 'Tab' && atFiles.length && $('deskAtMenu')?.style.display !== 'none') {
      e.preventDefault(); window.wbPickAtFile(atFiles[0]); return;
    }
    if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); if (typeof window.sendDesktopChat === 'function') window.sendDesktopChat(); }
  };

  function getCmdItems() {
    const q = ($('wbCmdInput')?.value || '').trim().toLowerCase();
    const base = [
      { label: '折叠 / 展开会话列表 (Ctrl+B)', hint: 'Layout', run: () => { switchTab('sessions'); wbToggleSessList(); } },
      { label: '新建隔离 Worktree 会话', hint: 'Session', run: () => { switchTab('sessions'); openNewDesktopSessionModal(); } },
      { label: '打开右侧代码变更 Diff', hint: 'Git', run: () => { switchTab('sessions'); wbOpenRightTab('diff'); } },
      { label: '打开右侧全高终端 (Ctrl+`)', hint: 'Terminal', run: () => { switchTab('sessions'); wbOpenRightTab('terminal'); } },
      { label: '打开右侧轮次快照回滚', hint: 'Checkpoint', run: () => { switchTab('sessions'); wbOpenRightTab('checkpoints'); } },
      { label: '打开 MeshDesk 账号登录 / 管理', hint: 'Account', run: () => openDesktopAccountModal() },
      { label: '打开 MeshDesk Cloud 加密云直连', hint: 'Cloud', run: () => switchTab('relay') },
      { label: '打开设置与电源保活', hint: 'Settings', run: () => { switchTab('settings'); switchSettingsSubTab('service'); } },
    ];
    const sessList = (typeof window.__getDeskSessions === 'function' ? window.__getDeskSessions() : []) || [];
    for (const s of sessList.slice(0, 30)) {
      base.push({
        label: (s.title || s.id) + (s.worktreeBranch ? ` [⎇ ${s.worktreeBranch}]` : ''),
        hint: s.projectName || s.providerId || '会话',
        run: () => { switchTab('sessions'); openDesktopSession(s.id); },
      });
    }
    return q ? base.filter(it => it.label.toLowerCase().includes(q) || it.hint.toLowerCase().includes(q)) : base.slice(0, 12);
  }

  window.wbOpenCmdPalette = function () {
    const m = $('cmdPaletteModal');
    if (!m) return;
    cmdIdx = 0;
    if ($('wbCmdInput')) $('wbCmdInput').value = '';
    m.classList.add('show');
    window.wbRenderCmdPalette();
    setTimeout(() => $('wbCmdInput')?.focus(), 20);
  };
  window.wbCloseCmdPalette = function () { $('cmdPaletteModal')?.classList.remove('show'); };
  window.wbRenderCmdPalette = function () {
    const list = getCmdItems(), box = $('wbCmdList');
    if (!box) return;
    if (cmdIdx >= list.length) cmdIdx = 0;
    box.innerHTML = !list.length ? '<div class="muted" style="padding:12px;font-size:12px">无匹配命令或会话</div>'
      : list.map((it, i) => `<button type="button" class="wb-cmd-row ${i === cmdIdx ? 'active' : ''}" data-idx="${i}"><span>${esc(it.label)}</span><span class="muted mono" style="font-size:11px">${esc(it.hint)}</span></button>`).join('');
    box.querySelectorAll('.wb-cmd-row').forEach(btn => {
      btn.onclick = () => { const it = list[Number(btn.dataset.idx)]; wbCloseCmdPalette(); if (it) it.run(); };
    });
  };
  window.wbCmdKeydown = function (e) {
    const list = getCmdItems();
    if (e.key === 'Escape') { wbCloseCmdPalette(); return; }
    if (e.key === 'ArrowDown') { e.preventDefault(); cmdIdx = (cmdIdx + 1) % Math.max(list.length, 1); wbRenderCmdPalette(); }
    else if (e.key === 'ArrowUp') { e.preventDefault(); cmdIdx = (cmdIdx - 1 + Math.max(list.length, 1)) % Math.max(list.length, 1); wbRenderCmdPalette(); }
    else if (e.key === 'Enter' && list[cmdIdx]) { e.preventDefault(); const it = list[cmdIdx]; wbCloseCmdPalette(); it.run(); }
  };

  window.wbToggleKeepAwake = async function (on) {
    try {
      const r = await fetch('/local/keep-awake', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ enabled: Boolean(on) }) });
      const d = await r.json();
      if (window.showToast) window.showToast(d.enabled ? '已开启防休眠保活（支持息屏锁屏）' : '已关闭防休眠保活');
    } catch (_) {}
  };

  document.addEventListener('keydown', (e) => {
    if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'k') { e.preventDefault(); window.wbOpenCmdPalette(); }
    else if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'b') { e.preventDefault(); switchTab('sessions'); window.wbToggleSessList(); }
    else if ((e.ctrlKey || e.metaKey) && e.key === '`') { e.preventDefault(); switchTab('sessions'); window.wbToggleTerminal(); }
  });

  applySessListState();
  fetch('/local/keep-awake').then(r => r.json()).then(d => {
    const cb = $('optKeepAwake');
    if (cb && typeof d.enabled === 'boolean') cb.checked = d.enabled;
  }).catch(() => {});
})();
