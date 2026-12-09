import { escHtml, renderMarkdown } from './markdown.js';

export function formatRelTime(iso) {
  if (!iso) return '';
  const ts = Date.parse(iso);
  if (Number.isNaN(ts)) return '';
  const sec = Math.max(0, Math.floor((Date.now() - ts) / 1000));
  if (sec < 60) return '刚刚';
  if (sec < 3600) return `${Math.floor(sec / 60)} 分钟前`;
  if (sec < 86400) return `${Math.floor(sec / 3600)} 小时前`;
  return `${Math.floor(sec / 86400)} 天前`;
}

function shortDir(workdir) {
  const s = String(workdir || '').replace(/\\/g, '/').replace(/\/+$/, '');
  if (!s) return '默认工作区';
  const parts = s.split('/').filter(Boolean);
  return parts.length >= 2 ? parts.slice(-2).join('/') : s;
}

export function renderHosts(root, hosts, activeId, statuses) {
  if (!hosts.length) {
    root.innerHTML = `<div class="empty-box">
      <strong>还没有配对电脑主机</strong>
      <span>在电脑端打开 MeshDesk AI → 设备连接 → 复制配对链接或扫码接入</span>
      <button class="btn primary sm" data-action="open-pair">+ 配对新主机</button>
    </div>`;
    return;
  }
  root.innerHTML = hosts.map((h) => {
    const st = statuses[h.id];
    const online = st?.online === true;
    const active = h.id === activeId;
    const dotCls = st ? (online ? 'ok' : 'err') : '';
    const stText = !st ? '检测中...' : (online ? `在线 · ${st.latencyMs}ms` : '离线 / 不可达');
    const isRelay = /\/r\//.test(h.baseUrl);
    return `<div class="card host-card ${active ? 'active' : ''}">
      <div class="sess-top">
        <div class="bar-left">
          <span class="dot ${dotCls}"></span>
          <strong class="truncate">${escHtml(h.name || '未命名主机')}</strong>
        </div>
        <span class="pill ${online ? 'live' : ''}">${isRelay ? 'Relay' : 'LAN'}</span>
      </div>
      <div class="sess-meta mono truncate">${escHtml(stText)}${h.version ? ` · v${escHtml(h.version)}` : ''}</div>
      <div class="row-gap">
        ${active
          ? '<span class="pill live">当前连接</span>'
          : `<button class="btn primary sm" data-action="use-host" data-id="${escHtml(h.id)}">切换连接</button>`}
        <button class="btn outline sm" data-action="ping-host" data-id="${escHtml(h.id)}">测速</button>
        <button class="btn danger sm" data-action="del-host" data-id="${escHtml(h.id)}">移除</button>
      </div>
    </div>`;
  }).join('');
}

export function renderSessions(root, sessions, query, provFilter, providerMap, hasHost) {
  if (!hasHost) {
    root.innerHTML = `<div class="empty-box">
      <strong>欢迎使用 MeshDesk AI Web Beta</strong>
      <span>先配对你的电脑端，即可在 iPhone / 浏览器远程端到端加密控制本机 AI 编程助手。</span>
      <button class="btn primary sm" data-action="open-pair">立即配对电脑</button>
    </div>`;
    return;
  }
  const q = String(query || '').trim().toLowerCase();
  const filtered = (sessions || []).filter((s) => {
    if (provFilter !== 'all' && s.providerId !== provFilter) return false;
    if (!q) return true;
    const hay = `${s.title || ''} ${s.workdir || ''} ${s.providerId || ''} ${s.model || ''}`.toLowerCase();
    return hay.includes(q);
  });
  if (!filtered.length) {
    root.innerHTML = `<div class="empty-box">
      <strong>暂无匹配会话</strong>
      <button class="btn primary sm" data-action="open-new-sess">+ 新建远程会话</button>
    </div>`;
    return;
  }
  const groups = new Map();
  for (const s of filtered) {
    const provName = providerMap[s.providerId]?.name || s.providerId || 'Agent';
    const key = `${provName} · ${shortDir(s.workdir)}`;
    if (!groups.has(key)) groups.set(key, []);
    groups.get(key).push(s);
  }
  let html = '';
  for (const [label, items] of groups.entries()) {
    html += `<div class="group-hd"><span class="truncate">${escHtml(label)}</span><span class="mono">${items.length}</span></div>`;
    html += items.map((s) => {
      const title = s.title || s.firstPrompt || '未命名会话';
      const rel = formatRelTime(s.updatedAt || s.createdAt);
      const model = s.model ? `<span class="pill">${escHtml(s.model)}</span>` : '';
      const runBadge = s.running ? '<span class="pill live">运行中</span>' : '';
      return `<div class="card sess-card" data-action="open-sess" data-id="${escHtml(s.id)}">
        <div class="sess-top">
          <div class="sess-title">${escHtml(title)}</div>
          ${runBadge}
        </div>
        <div class="sess-meta">
          ${model}
          <span class="mono">${escHtml(rel)}</span>
        </div>
      </div>`;
    }).join('');
  }
  root.innerHTML = html;
}

function renderTraceBlock(thought, toolSteps, isOpen = false) {
  const hasThought = Boolean(thought && thought.trim());
  const tools = Array.isArray(toolSteps) ? toolSteps : [];
  if (!hasThought && !tools.length) return '';
  const summaryParts = [];
  if (hasThought) summaryParts.push('思考过程');
  if (tools.length) summaryParts.push(`${tools.length} 次工具调用`);
  const toolsHtml = tools.map((t) =>
    `<div class="tool-item mono"><strong>${escHtml(t.toolName || 'tool')}</strong> ${escHtml(t.summary || t.text || '')}</div>`
  ).join('');
  return `<details class="trace-box" ${isOpen ? 'open' : ''}>
    <summary>${escHtml(summaryParts.join(' · '))}</summary>
    <div class="trace-body">
      ${hasThought ? `<div>${escHtml(thought)}</div>` : ''}
      ${toolsHtml}
    </div>
  </details>`;
}

export function renderChatMessages(root, messages, streaming) {
  const list = Array.isArray(messages) ? messages : [];
  if (!list.length && !streaming) {
    root.innerHTML = `<div class="empty-box">
      <strong>开始对话</strong>
      <span>发送指令给电脑端智能体，实时查看思考过程、工具调用与代码改动。</span>
    </div>`;
    return;
  }
  let html = list.map((m) => {
    const role = m.role === 'user' ? 'user' : 'assistant';
    const content = m.content ?? m.text ?? '';
    if (role === 'user') {
      return `<div class="msg user"><div class="bubble">${escHtml(content).replace(/\n/g, '<br>')}</div></div>`;
    }
    const trace = renderTraceBlock(m.thought, m.toolSteps, false);
    return `<div class="msg assistant">
      ${trace}
      <div class="bubble">${renderMarkdown(content)}</div>
    </div>`;
  }).join('');

  if (streaming) {
    const trace = renderTraceBlock(streaming.thought, streaming.toolSteps, true);
    const body = streaming.text
      ? renderMarkdown(streaming.text)
      : `<span class="muted">${escHtml(streaming.status || '智能体思考中...')}</span>`;
    html += `<div class="msg assistant">
      ${trace}
      <div class="bubble">${body}</div>
    </div>`;
  }
  root.innerHTML = html;
}

export function renderApprovals(bannerEl, list) {
  if (!list || !list.length) {
    bannerEl.style.display = 'none';
    bannerEl.innerHTML = '';
    return;
  }
  const item = list[0];
  bannerEl.style.display = 'flex';
  bannerEl.innerHTML = `<div class="sess-top">
      <strong>高风险操作待审批 (${list.length})</strong>
      <span class="pill">${escHtml(item.riskLevel || 'high')}</span>
    </div>
    <div class="muted">${escHtml(item.title || item.reason || '请确认是否放行')}</div>
    ${item.command ? `<code class="inline-code mono">${escHtml(item.command)}</code>` : ''}
    <div class="row-gap">
      <button class="btn primary sm" data-action="approve-yes" data-id="${escHtml(item.id)}">批准执行</button>
      <button class="btn danger sm" data-action="approve-no" data-id="${escHtml(item.id)}">拒绝</button>
    </div>`;
}

export function renderDiffLines(diffText) {
  const lines = String(diffText || '').split('\n');
  return lines.map((ln) => {
    const cls = ln.startsWith('+') && !ln.startsWith('+++') ? 'd-add'
      : ln.startsWith('-') && !ln.startsWith('---') ? 'd-del'
      : ln.startsWith('@@') ? 'd-hunk' : '';
    return cls ? `<span class="${cls}">${escHtml(ln)}</span>` : escHtml(ln);
  }).join('\n');
}

export function renderGitStatus(root, res) {
  if (!res || !res.isGitRepo) {
    root.innerHTML = `<div class="empty-box"><strong>当前目录不是 Git 仓库</strong></div>`;
    return;
  }
  const files = res.files || [];
  if (!files.length) {
    root.innerHTML = `<div class="empty-box"><strong>工作区干净 (${escHtml(res.branch || 'HEAD')})</strong><span>暂无未提交改动</span></div>`;
    return;
  }
  root.innerHTML = `<div class="sess-meta mono">分支：${escHtml(res.branch || 'HEAD')} · ${files.length} 个变更文件</div>` +
    files.map((f) => `<div class="diff-file" data-action="open-diff-file" data-path="${escHtml(f.path)}" data-untracked="${f.untracked ? '1' : '0'}">
      <span class="mono truncate">${escHtml(f.status || 'M')} ${escHtml(f.path)}</span>
      <span class="mono muted">+${f.added || 0} -${f.deleted || 0}</span>
    </div>`).join('') +
    `<div id="diffCodeArea"></div>`;
}
