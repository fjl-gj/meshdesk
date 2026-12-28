(function () {
  let curSess = null;
  let panelVersion = 0, diffVersion = 0;
  const canControl = () => curSess?.id && (!curSess.projectAccess || curSess.projectAccess === 'control');
  let gitFiles = [], statusVersion = 0;
  // A write belongs to the working directory even if the drawer is closed
  // or another session opens it. Keep only pending and unreviewed results.
  const gitOperations = new Map();
  const reviewKey = workspace => 'meshdesk.git.review.v1:' + workspace;
  const unconfirmed = '操作结果未确认，请先在本机 Git 中核对提交、暂存区和文件。';
  // Editor and receipt details belong to one continuous, verified session.
  // Only the workspace write barrier is shared with other views.
  let gitSession = null, shownGitNotice = '';
  let checkpointVersion = 0, previewVersion = 0, restoreDialog = null;
  let replacements = new Set();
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

  window.onWorkbenchSessionChange = function (sess, recheckingId = '') {
    // Reselecting the current row and rechecking access both suspend this
    // route until its directory, owner and control permission are verified.
    // Navigation, a failed lookup or a downgrade discards it permanently.
    if (!sess) {
      if (!recheckingId || recheckingId !== gitSession?.id) gitSession = null;
      else if (curSess && gitAccess()) gitSession.text = $('wbCommitMsg')?.value || '';
    }
    if (curSess?.id !== sess?.id || curSess?.workdir !== sess?.workdir ||
        curSess?.providerId !== sess?.providerId ||
        curSess?.expectedTarget?.providerId !== sess?.expectedTarget?.providerId ||
        curSess?.expectedTarget?.originForm !== sess?.expectedTarget?.originForm ||
        curSess?.expectedTarget?.canonicalSessionId !== sess?.expectedTarget?.canonicalSessionId ||
        curSess?.expectedTarget?.projectAccess !== sess?.expectedTarget?.projectAccess ||
        curSess?.expectedTarget?.workdir !== sess?.expectedTarget?.workdir ||
        curSess?.projectAccess !== sess?.projectAccess || curSess?.originForm !== sess?.originForm) {
      panelVersion++;
      hideGitRecovery();
      // A receipt can still be on screen when access changes. Leave any
      // newer, unrelated application notification alone.
      const toast = $('toast');
      if (shownGitNotice && toast?.textContent === shownGitNotice) {
        toast.classList.remove('show');
        toast.replaceChildren();
      }
      shownGitNotice = '';
      $('wbGitRetained')?.replaceChildren();
      if ($('wbGitRetained')) $('wbGitRetained').hidden = true;
      resetGitList();
      if ($('deskDiffToggleBtn')) $('deskDiffToggleBtn').textContent = '工作区';
      clearTimeout(atTimer);
      atFiles = []; termCwd = ''; termRunId = '';
      for (const id of ['wbCheckpointList','deskTermOut','deskTermCwd','deskAtMenu']) {
        if ($(id)) $(id).replaceChildren();
      }
      for (const id of ['deskTermInput','wbCommitMsg']) { if ($(id)) $(id).value = ''; }
      if ($('deskTermStopBtn')) $('deskTermStopBtn').style.display = 'none';
      if ($('deskAtMenu')) $('deskAtMenu').style.display = 'none';
      if (drawerOpen) window.wbToggleDiffDrawer(false);
    }
    const reopening = !curSess;
    curSess = sess || null;
    const has = canControl();
    if (sess && gitAccess()) {
      const workspace = gitWorkspace(), owner = gitOwner();
      if (gitSession?.id !== sess.id || gitSession.workspace !== workspace || gitSession.owner !== owner) {
        gitSession = {id: sess.id, workspace, owner};
      } else if (gitSession.text !== undefined) {
        if ($('wbCommitMsg')) $('wbCommitMsg').value = gitSession.text;
        delete gitSession.text;
      }
      if (reopening) showGitReceipt(gitSession);
      // A page reload can interrupt a request before its first response.
      // Recover only a generic workspace barrier. Never persist the editor,
      // operation details, file list or response.
      if (!gitOperations.has(workspace)) {
        try {
          if (sessionStorage.getItem(reviewKey(workspace))) gitOperations.set(workspace, {message: unconfirmed});
        } catch (_) {
          gitOperations.set(workspace, {message: '无法读取核对记录，请检查浏览器存储。'});
        }
      }
    } else if (sess) gitSession = null;
    if ($('deskPermSel')) {
      $('deskPermSel').style.display = has && curSess.providerId === 'codex' ? '' : 'none';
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
    if (!canControl() || curSess.providerId !== 'codex') return;
    try {
      const r = await fetch('/local/sessions/' + encodeURIComponent(curSess.id) + '/permission', {
        method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ mode, expectedTarget: curSess.expectedTarget }),
      });
      if (view !== panelVersion) return;
      if (r.ok) {
        curSess.permissionMode = mode;
        const lbl = mode === 'full_access' ? '全自动模式' : mode === 'auto_edits' ? '自动编辑模式' : '审批模式';
        if (window.showToast) window.showToast('当前会话已切换为：' + lbl);
      } else {
        const d = await r.json().catch(() => ({}));
        if (view !== panelVersion) return;
        if ($('deskPermSel')) $('deskPermSel').value = curSess.permissionMode || 'supervised';
        window.showToast?.(d.error || '切换权限失败');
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
    } else {
      ++statusVersion;
      invalidateRestore();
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

  function displayPath(file) {
    const label = p => /(^|\/)\s|\s(\/|$)|[\x00-\x1f"\\]/.test(p) ? JSON.stringify(p) : p;
    return file.originalPath ? label(file.originalPath) + ' → ' + label(file.path) : label(file.path);
  }

  function gitDir(path) {
    return /^(?:[a-z]:[\\/]|\\\\)/i.test(path)
      ? path.replaceAll('\\', '/').toLowerCase().replace(/\/+$/, '') : path;
  }

  // Git always uses "/" in status paths. Treat both sides of a rename as
  // belonging to its row, without changing the names sent back to the server.
  function replacementRows(files, workdir) {
    const windows = /^(?:[a-z]:[\\/]|\\\\)/i.test(workdir);
    const rows = new Map(), grouped = new Set();
    for (const file of files) {
      for (const name of [file.path, file.originalPath]) {
        if (name) rows.set(windows ? name.toLowerCase() : name, file);
      }
    }
    for (const [name, file] of rows) {
      for (let i = name.indexOf('/'); i > 0; i = name.indexOf('/', i + 1)) {
        const parent = rows.get(name.slice(0, i));
        if (parent) grouped.add(file).add(parent);
      }
    }
    return grouped;
  }

  function discardBlock(file) {
    if (replacements.has(file)) return '文件与目录互换，不能单独撤销。请在 Git 中核对相关路径';
    if (file.status === 'R' || (file.status === 'A' && !file.untracked)) {
      return '请在 Git 中处理已暂存的新增或重命名文件';
    }
    return '';
  }

  function invalidateRestore() {
    ++previewVersion;
    if (!restoreDialog) return;
    restoreDialog.close();
    restoreDialog.remove();
    restoreDialog = null;
  }

  function resetGitList() {
    invalidateRestore();
    ++statusVersion;
    ++diffVersion;
    gitFiles = [];
    replacements.clear();
    $('wbGitBranchBar')?.replaceChildren();
    $('wbGitFileList')?.replaceChildren();
    $('wbGitDiffCode')?.replaceChildren();
    if ($('wbCommitBtn')) $('wbCommitBtn').disabled = true;
  }

  const gitWorkspace = () => gitDir(curSess?.workdir || curSess?.expectedTarget?.workdir || '');
  const gitAccess = () => canControl() && curSess.expectedTarget?.projectAccess === 'control' &&
    (!curSess.providerId || curSess.providerId === curSess.expectedTarget.providerId) &&
    (!curSess.originForm || curSess.originForm === curSess.expectedTarget.originForm) &&
    gitWorkspace() && gitWorkspace() === gitDir(curSess.expectedTarget.workdir || '');
  const gitOwner = () => {
    const t = curSess.expectedTarget;
    return JSON.stringify([t.providerId, t.originForm, t.canonicalSessionId || curSess.id]);
  };

  function hideGitRecovery() {
    const note = $('wbGitRecovery');
    if (!note) return;
    note.hidden = true;
    note.querySelector('span').textContent = '';
    note.querySelector('button').onclick = null;
  }

  function finishGitOperation(workspace, operation) {
    if (gitOperations.get(workspace) !== operation) return;
    try {
      sessionStorage.removeItem(reviewKey(workspace));
      gitOperations.delete(workspace);
    } catch (_) {
      operation.message = '无法更新核对记录，请检查浏览器存储。';
    }
  }

  function renderGitRecovery(verified) {
    const workspace = gitWorkspace(), view = panelVersion;
    const operation = gitOperations.get(workspace);
    if (!operation?.message || !gitAccess()) return hideGitRecovery();
    const message = verified && (!operation.owner || operation.owner === gitOwner()) ? operation.message
      : '该工作区有未核对的 Git 操作，请先在本机 Git 中检查暂存区和文件。';
    const note = $('wbGitRecovery');
    if (!note) return window.showToast?.(message);
    note.querySelector('span').textContent = message;
    note.hidden = false;
    const button = note.querySelector('button');
    const request = statusVersion;
    button.disabled = !verified;
    button.onclick = () => {
      if (!verified || view !== panelVersion || request !== statusVersion || !gitAccess() ||
          workspace !== gitWorkspace() || gitOperations.get(workspace) !== operation) return;
      // Keep the write barrier until this particular status read succeeds.
      window.wbRefreshGitPanel(false, operation);
    };
  }

  const gitWritable = () => gitAccess() && !gitOperations.has(gitWorkspace()) && gitFiles.length &&
    gitFiles.every(f => f.version);

  function canModifyWorkspace() {
    if (!gitAccess()) return false;
    const operation = gitOperations.get(gitWorkspace());
    if (!operation) return true;
    window.showToast?.(operation.message ? '请先在「变更」中核对 Git 操作' : 'Git 操作进行中，请稍候');
    return false;
  }

  window.wbRefreshGitPanel = async function (badgeOnly, acknowledged) {
    // Never replace the user's reviewed snapshot on a background session refresh.
    if (!canControl() || (badgeOnly && drawerOpen)) return;
    if (!badgeOnly) {
      resetGitList();
      renderGitRecovery(false);
    }
    const request = ++statusVersion, view = panelVersion, workspace = gitWorkspace();
    const btn = $('deskDiffToggleBtn');
    try {
      const r = await fetch('/local/sessions/' + encodeURIComponent(curSess.id) + '/git/status');
      const d = await r.json();
      if (request !== statusVersion || view !== panelVersion || workspace !== gitWorkspace()) return;
      if (!r.ok) throw Error(d.error || '无法读取 Git 状态');
      if (d.isGitRepo && (!d.workdir || gitDir(d.workdir) !== workspace)) {
        throw Error('项目已变化，请重新打开会话');
      }
      if (d.isGitRepo && (d.isGitRepo !== true || !Array.isArray(d.files) ||
          d.files.some(f => typeof f?.path !== 'string' || !f.path ||
            (f.originalPath != null && typeof f.originalPath !== 'string')))) {
        throw Error('Git 状态不完整，请刷新后重试');
      }
      const files = d.isGitRepo ? d.files : [];
      const add = files.reduce((a, f) => a + (f.added || 0), 0);
      const del = files.reduce((a, f) => a + (f.deleted || 0), 0);
      if (btn) {
        btn.innerHTML = d.isGitRepo && files.length
          ? `工作区 <strong>${files.length}</strong> <span class="wb-add">+${add}</span> <span class="wb-del">-${del}</span>`
          : '工作区';
      }
      if (badgeOnly) return;
      if (acknowledged && d.isGitRepo && gitAccess() && gitOperations.get(workspace) === acknowledged) {
        finishGitOperation(workspace, acknowledged);
      }
      renderGitRecovery(d.isGitRepo);
      gitFiles = files;
      replacements = replacementRows(files, d.workdir);
      const blockReason = d.isWorktree === true && typeof d.worktreeBlockReason === 'string'
        ? d.worktreeBlockReason.trim() : '';
      const writable = gitWritable();
      if ($('wbCommitBtn')) $('wbCommitBtn').disabled = !writable;
      const bar = $('wbGitBranchBar');
      if (bar) {
        bar.innerHTML = d.isGitRepo
          ? `<span>⎇ ${esc(d.branch || 'HEAD')}${d.isWorktree ? ' (Worktree)' : ''}</span>`
          : '<span>当前目录非 Git 仓库</span>';
        const operation = gitOperations.get(gitWorkspace());
        if (d.isGitRepo && d.isWorktree === true && gitAccess() && !operation) {
          const cleanup = document.createElement('button');
          cleanup.className = 'link-btn';
          cleanup.type = 'button';
          cleanup.textContent = '清理 Worktree';
          const review = typeof d.worktreeReview === 'string' && d.worktreeReview.trim() ? d.worktreeReview : '';
          cleanup.disabled = !!blockReason || files.length > 0 || !review;
          if (blockReason) cleanup.title = blockReason;
          else if (files.length) cleanup.title = '请先处理未提交的文件，再刷新工作区';
          else if (!review) cleanup.title = '缺少工作树核对信息，请刷新工作区或更新 Studio';
          else cleanup.onclick = () => window.wbCleanupWorktree(request, review, d.branch);
          bar.append(cleanup);
          if (blockReason || (!review && !files.length)) bar.append(' · ' + cleanup.title);
        }
        if (operation && !operation.message && gitAccess()) bar.append(' · Git 操作进行中…');
        else if (files.length && !writable && $('wbGitRecovery')?.hidden !== false) bar.append(' · 仅可查看，请核对权限或更新 Studio');
        else if (replacements.size) bar.append(' · 文件与目录互换，相关路径须一起提交，不能单独撤销');
      }
      const listEl = $('wbGitFileList');
      if (listEl) {
        if (!files.length && d.isGitRepo) listEl.textContent = blockReason
          ? 'Git 操作尚未结束，暂无文件变更' : '工作区干净，暂无未提交改动';
        for (const file of files) {
          const row = document.createElement('div');
          row.className = 'wb-file-row';
          row.innerHTML = '<span class="wb-fstat"></span><span class="wb-fpath mono"></span>' +
            '<span class="wb-fnum mono"><i class="wb-add"></i> <i class="wb-del"></i></span>' +
            '<button class="link-btn" type="button">撤销</button>';
          row.querySelector('.wb-fstat').textContent = file.status || 'M';
          const path = row.querySelector('.wb-fpath');
          path.style.whiteSpace = 'pre';
          path.textContent = path.title = displayPath(file);
          row.querySelector('.wb-add').textContent = '+' + (file.added || 0);
          row.querySelector('.wb-del').textContent = '-' + (file.deleted || 0);
          row.onclick = () => openFileDiff(file);
          const discard = row.querySelector('button');
          const reason = discardBlock(file);
          discard.disabled = !writable || !!reason;
          discard.title = reason || '撤销改动';
          discard.onclick = e => { e.stopPropagation(); discardFile(file); };
          listEl.append(row);
        }
      }
      if (drawerTab === 'checkpoints') window.wbLoadCheckpoints();
    } catch (e) {
      if (request !== statusVersion) return;
      if (btn) btn.textContent = '工作区';
      if (!badgeOnly && $('wbGitBranchBar')) $('wbGitBranchBar').textContent = e.message;
    }
  };

  async function openFileDiff(file) {
    if (!canControl() || !gitFiles.includes(file)) return;
    const diff = ++diffVersion;
    const el = $('wbGitDiffCode');
    if (el) el.textContent = '加载 Diff 中...';
    const query = new URLSearchParams({path: file.path, untracked: file.untracked ? '1' : '0'});
    if (file.version) query.set('version', file.version);
    try {
      const r = await fetch('/local/sessions/' + encodeURIComponent(curSess.id) + '/git/diff?' + query);
      const d = await r.json();
      if (diff !== diffVersion || !el) return;
      if (r.ok) el.innerHTML = renderDiffLines(d.diff || '');
      else el.textContent = d.error || '加载失败，请刷新';
    } catch (e) { if (diff === diffVersion && el) el.textContent = String(e); }
  }

  function writeGit(action, body, successMessage) {
    if (!gitWritable()) return;
    return runGitOperation('POST', '/local/sessions/' + encodeURIComponent(curSess.id) + '/git/' + action, body, successMessage,
      d => action === 'commit' ? !!d.commitHash : d.isGitRepo === true);
  }

  function showGitReceipt(session) {
    if (session !== gitSession || !gitAccess()) return;
    // Cleanup can remove the directory, so status might never succeed again.
    if (session.retained) showRetainedWorktree(session.retained);
    if (session.notice) {
      shownGitNotice = session.notice;
      window.showToast?.(session.notice);
      delete session.notice;
    }
  }

  async function runGitOperation(method, url, body, successMessage, confirmed = d => d.ok === true) {
    if (!canModifyWorkspace() || !gitSession) return;
    const session = gitSession, workspace = gitWorkspace();
    const operation = {owner: gitOwner(), message: ''};
    try {
      // Write ahead of the request, including an in-flight snapshot or cleanup.
      sessionStorage.setItem(reviewKey(workspace), '1');
    } catch (_) {
      window.showToast?.('无法保存核对记录，已停止操作。请检查浏览器存储。');
      return;
    }
    gitOperations.set(workspace, operation);
    resetGitList();
    if ($('wbGitFileList')) $('wbGitFileList').textContent = '处理中…';
    try {
      const r = await fetch(url, {
        method, headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ ...body, expectedTarget: curSess.expectedTarget }),
      });
      const d = await r.json();
      if (session === gitSession && method === 'DELETE' && d.recoveryPath &&
          (d.status === 'partial' || (r.ok && d.ok === true))) {
        session.retained = {status: d.status, recoveryPath: d.recoveryPath};
      }
      if (method === 'DELETE' && d.status === 'partial' && d.recoveryPath) {
        // The error can contain the same private path. Keep it out of the
        // workspace-wide review record, even after access is restored.
        operation.message = '工作树清理未完成，请勿重试，先在本机核对原目录和备份目录。';
      } else if (d.status === 'partial' || (!r.ok && d.backup)) {
        operation.message = (d.error || '操作已部分完成，请在 Git 中核对后再继续') + (d.backup ? '。备份 ' + d.backup : '');
      } else if (r.ok && d.ok !== false && confirmed(d)) {
        if (session === gitSession) session.notice = successMessage(d);
        return true;
      } else if (!r.ok && r.status >= 400 && r.status < 500 && r.status !== 408 && d.error) {
        if (session === gitSession) session.notice = d.error;
      } else {
        operation.message = unconfirmed;
      }
    } catch (_) {
      operation.message = unconfirmed;
    } finally {
      if (!operation.message) finishGitOperation(workspace, operation);
      showGitReceipt(session);
      if (gitAccess() && workspace === gitWorkspace()) {
        if (operation.message && drawerTab !== 'diff') window.showToast?.('请在「变更」中核对 Git 操作');
        window.wbRefreshGitPanel(false);
      }
    }
  }

  function discardFile(file) {
    if (!gitWritable() || !gitFiles.includes(file) || discardBlock(file)) return;
    const name = displayPath(file);
    if (!confirm((file.untracked ? '永久删除未跟踪文件 ' : '撤销文件改动 ') + name + '？')) return;
    return writeGit('discard', {path: file.path, untracked: !!file.untracked, version: file.version},
      () => '已撤销：' + name);
  }

  window.wbCommitAll = async function () {
    if (!gitWritable()) return;
    const inp = $('wbCommitMsg');
    const raw = inp?.value || '';
    const message = raw.trim();
    if (!message) { window.showToast?.('请输入提交说明'); return; }
    if (replacements.size && !confirm('文件与目录互换，以下路径将一起变更：\n' +
        [...replacements].map(displayPath).join('\n') + '\n确认提交列表中的全部改动？')) return;
    const versions = Object.fromEntries(gitFiles.map(f => [f.path, f.version]));
    const editor = gitSession;
    const accepted = await writeGit('commit', { message, stageAll: true, versions },
      d => '提交成功 (' + d.commitHash + ')');
    if (accepted && editor === gitSession) {
      if (editor.text === raw) delete editor.text;
      if (inp?.value === raw) inp.value = '';
    }
  };

  window.wbLoadCheckpoints = async function () {
    const view = panelVersion, request = ++checkpointVersion;
    if (!canControl()) return;
    const box = $('wbCheckpointList');
    if (!box) return;
    try {
      const r = await fetch(`/local/sessions/${encodeURIComponent(curSess.id)}/checkpoints`);
      const d = await r.json();
      if (view !== panelVersion || request !== checkpointVersion) return;
      const list = Array.isArray(d.checkpoints) ? d.checkpoints : [];
      box.innerHTML = !list.length
        ? '<div class="muted" style="padding:10px;font-size:12px">暂无轮次快照；每轮对话结束会自动生成</div>'
        : list.map(cp => `
          <div class="wb-cp-item">
            <div style="min-width:0;flex:1">
              <div style="font-size:12.5px;font-weight:600">${esc(cp.summary || 'Turn 快照')}</div>
              <div class="muted mono" style="font-size:11px">${esc(cp.hash)} · ${esc(String(cp.createdAt || '').replace('T', ' ').slice(0, 19))}</div>
            </div>
            <button class="btn sm" type="button">回滚</button>
          </div>`).join('');
      box.querySelectorAll('button').forEach((button, i) => {
        button.onclick = () => {
          if (view === panelVersion && request === checkpointVersion) window.wbRevertCheckpoint(list[i].ref);
        };
      });
    } catch (_) {}
  };

  window.wbCreateCheckpoint = function () {
    if (!gitAccess()) return;
    return runGitOperation('POST', `/local/sessions/${encodeURIComponent(curSess.id)}/checkpoints`,
      {summary: '手动快照'}, () => '已创建隐藏 Git 快照');
  };

  window.wbRevertCheckpoint = async function (ref) {
    if (!canModifyWorkspace()) return;
    invalidateRestore();
    const preview = previewVersion;
    const view = panelVersion, id = curSess.id, expectedTarget = curSess.expectedTarget;
    const current = () => view === panelVersion && preview === previewVersion &&
      curSess?.id === id && gitAccess() && !gitOperations.has(gitWorkspace());
    const url = `/local/sessions/${encodeURIComponent(id)}/checkpoints/`;
    let plan;
    try {
      const res = await fetch(url + 'preview', {
        method: 'POST', headers: {'Content-Type':'application/json'}, body: JSON.stringify({ref, expectedTarget}),
      });
      plan = await res.json();
      if (!res.ok || !plan.version) throw new Error(plan.error || '无法核对快照，请刷新');
    } catch (err) { if (current()) window.showToast?.(err.message); return; }
    if (!current()) return;
    const changed = plan.changed || [], added = plan.added || [], staged = plan.staged || [];
    if (!changed.length && !added.length) { window.showToast?.('工作区与快照一致'); return; }
    const modal = document.createElement('dialog');
    modal.className = 'wb-restore';
    const list = (files, select) => files.map((file,i) => `<label>${select ? '<input type="checkbox" value="'+i+'">' : ''}${esc(file)}</label>`).join('') || '无';
    modal.innerHTML = `<h3>恢复快照</h3>
      <p>恢复前会备份工作区和暂存区。当前分支和暂存内容保持不变。</p>
      <strong>勾选要覆盖或补回的文件 · ${changed.length}</strong>${list(changed,true)}
      <strong>快照后新增，默认保留 · ${added.length}</strong>${list(added,false)}
      <strong>当前已暂存，恢复后请复核差异 · ${staged.length}</strong>${list(staged,false)}
      <div class="row"><button class="btn sm" value="cancel">取消</button>
      <button class="btn sm" value="full">完整恢复</button>
      <button class="btn sm" value="overlay">覆盖全部并保留新增</button>
      <button class="btn primary sm" value="selected">仅恢复所选</button></div>`;
    document.body.append(modal);
    restoreDialog = modal;
    modal.onclose = () => {
      if (restoreDialog === modal) restoreDialog = null;
      modal.remove();
    };
    modal.addEventListener('click', e => {
      const mode = e.target.closest('button')?.value;
      if (!mode || !modal.open || modal !== restoreDialog) return;
      if (mode === 'cancel' || !current()) { modal.close(); return; }
      const paths = [...modal.querySelectorAll('input:checked')].map(el => changed[Number(el.value)]);
      if (mode === 'selected' && !paths.length) { window.showToast?.('请先勾选文件'); return; }
      const count = mode === 'selected' ? paths.length : changed.length;
      const effect = mode === 'full' ? `从工作区移除 ${added.length} 个新增文件，其内容保留在备份快照中` : '保留新增文件';
      if (!confirm(`确认覆盖或补回 ${count} 个文件，${effect}？暂存区不变。`) || !current()) return;
      modal.close();
      runGitOperation('POST', url + 'revert', {ref, mode, paths, version:plan.version},
        () => '已恢复并核对文件，暂存区未变。恢复前的备份可在快照列表查看。',
        d => d.ok === true && !!d.backup);
    });
    modal.showModal();
  };

  function showRetainedWorktree(result) {
    const note = $('wbGitRetained');
    if (!note) return;
    note.textContent = result.status === 'partial'
      ? '清理未完成。请勿重试，请在本机核对下方备份目录。'
      : '文件已保留。请打开以下目录中的 files 文件夹找回文件。';
    const path = document.createElement('div');
    path.className = 'mono';
    path.textContent = result.recoveryPath;
    note.append(path);
    note.hidden = false;
  }

  window.wbCleanupWorktree = function (request, worktreeReview, branch) {
    const current = () => drawerOpen && drawerTab === 'diff' && request === statusVersion &&
      worktreeReview && !gitFiles.length && canModifyWorkspace();
    if (!current() || !curSess.workdir) return;
    const worktreePath = curSess.workdir;
    // An outer worktree may itself be an explicitly selected project.
    const workdir = worktreePath.replace(/[\\/]\.meshdesk-worktrees[\\/][^\\/]+[\\/]?$/, '');
    if (workdir === worktreePath ||
        !confirm(`确认移除以下隔离工作区？\n${worktreePath}\n分支：${branch || 'HEAD'}\n有未提交、未跟踪或被忽略的文件时将停止清理。\n清理后文件将保留在本机 Git 备份目录。`) || !current()) return;
    return runGitOperation('DELETE', '/local/git/worktrees', { workdir, worktreePath, worktreeReview, sessionId: curSess.id },
      () => '已清理隔离 Worktree');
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
