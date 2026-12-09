import { agentLogoHtml, providerLabel, providerTag } from './icons.js';
import { escHtml, renderMarkdown } from './markdown.js';

export function formatRelTime(iso) {
  if (!iso) return '';
  const ts = Date.parse(iso);
  if (Number.isNaN(ts)) return '';
  const sec = Math.max(0, Math.floor((Date.now() - ts) / 1000));
  if (sec < 60) return '刚刚';
  if (sec < 3600) return `${Math.floor(sec / 60)}分钟前`;
  if (sec < 86400) return `${Math.floor(sec / 3600)}小时前`;
  if (sec < 172800) return '昨天';
  return `${Math.floor(sec / 86400)}天前`;
}

function projectNameOf(workdir) {
  const s = String(workdir || '').replace(/\\/g, '/').replace(/\/+$/, '');
  if (!s) return '未分组';
  const parts = s.split('/').filter(Boolean);
  return parts.length ? parts[parts.length - 1] : s;
}

const FOLDER_SVG = '<svg class="ic" viewBox="0 0 24 24"><path d="M22 19a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h5l2 3h9a2 2 0 0 1 2 2z"/></svg>';
const FOLDER_OPEN_SVG = '<svg class="ic" viewBox="0 0 24 24"><path d="M6 14l1.5-2.9A2 2 0 0 1 9.24 10H20a2 2 0 0 1 1.94 2.5l-1.54 6a2 2 0 0 1-1.95 1.5H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h3.9a2 2 0 0 1 1.69.9l.81 1.2a2 2 0 0 0 1.67.9H18a2 2 0 0 1 2 2v2"/></svg>';
const MONITOR_SVG = '<svg class="ic" viewBox="0 0 24 24"><rect x="2" y="3" width="20" height="14" rx="2"/><line x1="8" y1="21" x2="16" y2="21"/><line x1="12" y1="17" x2="12" y2="21"/></svg>';
const TERM_SVG = '<svg class="ic" viewBox="0 0 24 24"><polyline points="4 17 10 11 4 5"/><line x1="12" y1="19" x2="20" y2="19"/></svg>';

export function renderHosts(root, hosts, activeId, statuses) {
  if (!hosts.length) {
    root.innerHTML = `<div class="stack">
      <div class="hero-card">
        <div class="hero-hd">
          <img src="/icon.png" alt="MeshDesk AI" class="hero-logo" />
          <div class="bar-title-wrap">
            <div class="hero-title">远程掌控你的 Agent</div>
            <div class="hero-sub">扫码安全配对自建 Bridge，支持局域网与云端中继</div>
          </div>
        </div>
        <button type="button" class="btn btn-grad full" data-action="open-scan">扫码添加主机</button>
        <button type="button" class="btn outline full" style="height:44px" data-action="open-pair">粘贴链接或配置直连地址</button>
      </div>
      <div class="steps-card">
        <strong style="font-size:14px">3 步快速开始</strong>
        <div class="step-row"><span class="step-badge">1</span><span>在电脑端启动 MeshDesk AI 并打开「设备连接」</span></div>
        <div class="step-row"><span class="step-badge">2</span><span>点击上方按钮扫描一次性 E2EE 配对二维码或粘贴配对链接</span></div>
        <div class="step-row"><span class="step-badge">3</span><span>随时在手机统一调度 Antigravity / Codex / DeepSeek / Claude</span></div>
      </div>
    </div>`;
    return;
  }
  root.innerHTML = hosts.map((h) => {
    const st = statuses[h.id];
    const online = st?.online === true;
    const active = h.id === activeId;
    const dotCls = st ? (online ? 'ok' : 'err') : '';
    const stText = !st ? '检测中' : (online ? `在线 · ${st.latencyMs}ms` : '离线');
    const isRelay = /\/r\//.test(h.baseUrl);
    return `<div class="shad-card host-card ${active ? 'active' : ''}" data-action="connect-host" data-id="${escHtml(h.id)}">
      <div class="host-top">
        <div class="ic-sq">${MONITOR_SVG}</div>
        <div class="sess-info">
          <div class="bar-title-row">
            <strong class="truncate" style="font-size:15px">${escHtml(h.name || '未命名主机')}</strong>
            ${active ? '<span class="pill live">当前</span>' : ''}
          </div>
          <div class="sess-sub mono">
            <span class="dot ${dotCls}"></span>
            <span>${escHtml(stText)}</span>
            ${h.version ? `<span>· v${escHtml(h.version)}</span>` : ''}
          </div>
        </div>
        <span class="pill ${online ? 'live' : ''}">${isRelay ? 'Relay' : 'LAN'}</span>
      </div>
      <div class="row-gap">
        <button type="button" class="btn outline sm" data-action="ping-host" data-id="${escHtml(h.id)}">测速</button>
        <button type="button" class="btn danger sm" data-action="del-host" data-id="${escHtml(h.id)}">移除</button>
      </div>
    </div>`;
  }).join('');
}

export function renderTerminalHub(root, hosts, statuses) {
  if (!hosts.length) {
    root.innerHTML = `<div class="stack">
      <div class="sec-lbl">本机穿透终端（免配置 E2EE）</div>
      <div class="shad-card muted" style="font-size:13px">尚未绑定电脑端 MeshDesk，扫码配对后即可免配置穿透终端。</div>
    </div>`;
    return;
  }
  const rows = hosts.map((h) => {
    const online = statuses[h.id]?.online;
    return `<div class="term-hub-row" data-action="open-term-host" data-id="${escHtml(h.id)}">
      <div class="ic-sq" style="color:var(--direct)">${TERM_SVG}</div>
      <div class="sess-info">
        <div class="sess-title">${escHtml(h.name || '未命名主机')}</div>
        <div class="sess-sub">E2EE 加密穿透 · 无需公网 IP 与 SSH 密钥</div>
      </div>
      <span class="dot ${online === true ? 'ok' : (online === false ? 'err' : '')}"></span>
    </div>`;
  }).join('<div style="height:1px;background:var(--border)"></div>');
  root.innerHTML = `<div class="stack">
    <div class="sec-lbl">本机穿透终端（免配置 E2EE）</div>
    <div class="shad-card" style="padding:4px 14px">${rows}</div>
  </div>`;
}

function renderSessionTile(s, showProject) {
  const title = s.title || s.firstPrompt || '未命名会话';
  const rel = formatRelTime(s.updatedAt || s.createdAt);
  const subParts = [];
  if (showProject && s.workdir) subParts.push(projectNameOf(s.workdir));
  if (!showProject && s.model) subParts.push(s.model);
  subParts.push(providerLabel(s.providerId));
  return `<div class="sess-row" data-action="open-sess" data-id="${escHtml(s.id)}">
    ${agentLogoHtml(s.providerId, 28)}
    <div class="sess-info">
      <div class="sess-title">${escHtml(title)}</div>
      <div class="sess-sub mono truncate">${escHtml(subParts.filter(Boolean).join(' · '))}</div>
    </div>
    ${s.running ? '<span class="dot pulse"></span>' : ''}
    <span class="muted mono" style="font-size:11px;flex-shrink:0">${escHtml(rel)}</span>
  </div>`;
}

export function renderSessions(root, sessions, query, provFilter, hasHost, viewMode, expandedSet) {
  if (!hasHost) {
    root.innerHTML = `<div class="empty-center">
      <div class="ic-sq" style="width:52px;height:52px;border-radius:16px">
        <svg class="ic" style="width:24px;height:24px" viewBox="0 0 24 24"><path d="M21 15a2 2 0 0 1-2 2H7l-4 4V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2z"/></svg>
      </div>
      <strong>暂未连接主机</strong>
      <span style="font-size:13px">扫描电脑端 MeshDesk 配对二维码后，这里将直接展示全部项目与智能体会话。</span>
      <button type="button" class="btn btn-grad" data-action="open-scan">扫码连接主机</button>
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
    root.innerHTML = `<div class="empty-center">
      <strong>暂无匹配会话</strong>
      <button type="button" class="btn btn-grad sm" data-action="open-new-sess">+ 新建远程会话</button>
    </div>`;
    return;
  }
  if (viewMode === 'recent') {
    const sorted = [...filtered].sort((a, b) => Date.parse(b.updatedAt || b.createdAt || 0) - Date.parse(a.updatedAt || a.createdAt || 0));
    root.innerHTML = `<div class="shad-card" style="padding:6px">${sorted.map((s) => renderSessionTile(s, true)).join('')}</div>`;
    return;
  }
  const groups = new Map();
  for (const s of filtered) {
    const pName = projectNameOf(s.workdir);
    if (!groups.has(pName)) groups.set(pName, []);
    groups.get(pName).push(s);
  }
  let idx = 0;
  let html = '';
  for (const [pName, items] of groups.entries()) {
    const isOpen = expandedSet.has(pName) || (expandedSet.size === 0 && idx === 0);
    const hasRun = items.some((s) => s.running);
    const tags = [...new Set(items.map((s) => providerTag(s.providerId)))].join(' / ');
    const rel = formatRelTime(items[0].updatedAt || items[0].createdAt);
    html += `<div class="proj-card">
      <div class="proj-hd" data-action="toggle-proj" data-proj="${escHtml(pName)}">
        <div class="proj-ic ${hasRun ? 'run' : ''}">${isOpen ? FOLDER_OPEN_SVG : FOLDER_SVG}</div>
        <div class="proj-meta">
          <div class="bar-title-row">
            <span class="proj-name">${escHtml(pName)}</span>
            ${hasRun && !isOpen ? '<span class="pill live">运行中</span>' : ''}
          </div>
          <div class="proj-sub mono"><span>${escHtml(tags)}</span><span>· ${items.length}</span>${rel ? `<span>· ${escHtml(rel)}</span>` : ''}</div>
        </div>
        <svg class="ic muted" style="transform:rotate(${isOpen ? 90 : 0}deg);transition:transform .15s" viewBox="0 0 24 24"><polyline points="9 18 15 12 9 6"/></svg>
      </div>
      ${isOpen ? `<div class="proj-body">${items.map((s) => renderSessionTile(s, false)).join('')}</div>` : ''}
    </div>`;
    idx++;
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
    root.innerHTML = `<div class="empty-center">
      <strong>开始对话</strong>
      <span style="font-size:13px">发送指令给电脑端智能体，实时查看思考过程、工具调用与代码改动。</span>
    </div>`;
    return;
  }
  let html = list.map((m) => {
    const role = m.role === 'user' ? 'user' : 'assistant';
    const content = m.content ?? m.text ?? '';
    const copyChip = content.trim()
      ? `<div class="bubble-acts"><button type="button" class="copy-msg-btn" data-copy-text="${encodeURIComponent(content)}">复制</button></div>`
      : '';
    if (role === 'user') {
      return `<div class="msg user"><div class="bubble">${escHtml(content).replace(/\n/g, '<br>')}${copyChip}</div></div>`;
    }
    const trace = renderTraceBlock(m.thought, m.toolSteps, false);
    return `<div class="msg assistant">
      ${trace}
      <div class="bubble">${renderMarkdown(content)}${copyChip}</div>
    </div>`;
  }).join('');

  if (streaming) {
    const trace = renderTraceBlock(streaming.thought, streaming.toolSteps, true);
    const body = streaming.text
      ? `${renderMarkdown(streaming.text)}<span class="muted"> ▍</span>`
      : `<span class="muted">${escHtml(streaming.status || '思考中...')}</span>`;
    html += `<div class="msg assistant">${trace}<div class="bubble">${body}</div></div>`;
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
  bannerEl.innerHTML = `<div class="bar-title-row" style="justify-content:space-between">
      <strong>高风险操作待审批 (${list.length})</strong>
      <span class="pill">${escHtml(item.riskLevel || 'high')}</span>
    </div>
    <div class="muted" style="font-size:12.5px">${escHtml(item.title || item.reason || '请确认是否放行')}</div>
    ${item.command ? `<code class="inline-code mono">${escHtml(item.command)}</code>` : ''}
    <div class="row-gap">
      <button type="button" class="btn btn-grad sm" data-action="approve-yes" data-id="${escHtml(item.id)}">批准执行</button>
      <button type="button" class="btn danger sm" data-action="approve-no" data-id="${escHtml(item.id)}">拒绝</button>
    </div>`;
}

export function renderDiffLines(diffText) {
  return String(diffText || '').split('\n').map((ln) => {
    const cls = ln.startsWith('+') && !ln.startsWith('+++') ? 'd-add'
      : ln.startsWith('-') && !ln.startsWith('---') ? 'd-del'
      : ln.startsWith('@@') ? 'd-hunk' : '';
    return cls ? `<span class="${cls}">${escHtml(ln)}</span>` : escHtml(ln);
  }).join('\n');
}

export function renderGitStatus(root, res) {
  if (!res || !res.isGitRepo) {
    root.innerHTML = `<div class="empty-center"><strong>当前目录不是 Git 仓库</strong></div>`;
    return;
  }
  const files = res.files || [];
  if (!files.length) {
    root.innerHTML = `<div class="empty-center"><strong>工作区干净 (${escHtml(res.branch || 'HEAD')})</strong><span style="font-size:13px">暂无未提交改动</span></div>`;
    return;
  }
  root.innerHTML = `<div class="muted mono" style="font-size:12px">分支：${escHtml(res.branch || 'HEAD')} · ${files.length} 个变更文件</div>` +
    files.map((f) => `<div class="diff-file" data-action="open-diff-file" data-path="${escHtml(f.path)}" data-untracked="${f.untracked ? '1' : '0'}">
      <span class="mono truncate">${escHtml(f.status || 'M')} ${escHtml(f.path)}</span>
      <span class="mono muted">+${f.added || 0} -${f.deleted || 0}</span>
    </div>`).join('') + `<div id="diffCodeArea"></div>`;
}
