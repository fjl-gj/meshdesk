import { agentLogoHtml, providerLabel, providerTag } from './icons.js?v=7';
import { escHtml, renderMarkdown } from './markdown.js';

const PROVIDER_ORDER = ['antigravity', 'codex', 'dsh', 'workbuddy', 'opencode', 'claude'];

function isUngrouped(name) {
  const n = String(name || '').trim().toLowerCase();
  return !n || n === '未分组' || n === '默认工作区' || n === 'ungrouped';
}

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
const INBOX_SVG = '<svg class="ic" viewBox="0 0 24 24"><polyline points="22 12 16 12 14 15 10 15 8 12 2 12"/><path d="M5.45 5.11L2 12v6a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2v-6l-3.45-6.89A2 2 0 0 0 16.76 4H7.24a2 2 0 0 0-1.79 1.11z"/></svg>';
const PLUS_SVG = '<svg class="ic" style="width:16px;height:16px" viewBox="0 0 24 24"><path d="M12 5v14M5 12h14"/></svg>';
const CHEV_R_SVG = '<svg class="ic muted" style="width:16px;height:16px" viewBox="0 0 24 24"><polyline points="9 18 15 12 9 6"/></svg>';
const CHEV_D_SVG = '<svg class="ic muted" style="width:18px;height:18px" viewBox="0 0 24 24"><polyline points="6 9 12 15 18 9"/></svg>';
const CHECK_SVG = '<svg class="ic prov-opt-check" viewBox="0 0 24 24"><polyline points="20 6 9 17 4 12"/></svg>';
const MONITOR_SVG = '<svg class="ic" viewBox="0 0 24 24"><rect x="2" y="3" width="20" height="14" rx="2"/><line x1="8" y1="21" x2="16" y2="21"/><line x1="12" y1="17" x2="12" y2="21"/></svg>';
const TERM_SVG = '<svg class="ic" viewBox="0 0 24 24"><polyline points="4 17 10 11 4 5"/><line x1="12" y1="19" x2="20" y2="19"/></svg>';

export function renderHosts(root, hosts, activeId, statuses) {
  if (!hosts.length) {
    root.innerHTML = `<div class="stack">
      <div class="hero-card">
        <div class="hero-hd">
          <img src="/assets/brand-go.svg?v=md" alt="MeshDesk AI" class="hero-logo" />
          <div class="bar-title-wrap">
            <div class="hero-title">远程掌控你的 Agent</div>
            <div class="hero-sub">扫码安全配对自建 Bridge，支持局域网与云端中继</div>
          </div>
        </div>
        <button type="button" class="btn btn-grad full" data-action="open-scan">扫码添加主机</button>
        <button type="button" class="btn outline full" style="height:44px" data-action="open-pair">粘贴链接或配置直连地址</button>
        <button type="button" class="btn ghost full" style="height:40px" data-action="open-account-login">登录账号恢复已绑定电脑</button>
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

export const canControl = s => !!s && ['', 'control'].includes(s.projectAccess ?? '');
export const canSend = s => canControl(s) || s?.projectAccess === 'chat';
export const canView = s => canSend(s) || s?.projectAccess === 'view';

function renderSessionTile(s, showProject) {
  const title = s.title || s.firstPrompt || '未命名会话';
  const rel = formatRelTime(s.updatedAt || s.createdAt);
  const subParts = [];
  if (!canView(s)) subParts.push('需在电脑端调整项目权限');
  else if (!canSend(s)) subParts.push('仅查看');
  else if (!canControl(s)) subParts.push('可对话');
  if (!s.workdir && s.projectName) subParts.push(s.projectName);
  if (showProject && s.workdir) subParts.push(projectNameOf(s.workdir));
  if (!showProject && s.model) subParts.push(s.model);
  subParts.push(providerLabel(s.providerId));
  return `<div class="sess-row" data-action="${canView(s) ? 'open-sess' : 'locked-sess'}" data-id="${escHtml(s.id)}">
    ${agentLogoHtml(s.providerId, 28)}
    <div class="sess-info">
      <div class="sess-title">${escHtml(title)}</div>
      <div class="sess-sub mono truncate">${escHtml(subParts.filter(Boolean).join(' · '))}</div>
    </div>
    ${s.running ? '<span class="dot pulse"></span>' : ''}
    <span class="muted mono" style="font-size:11px;flex-shrink:0">${escHtml(rel)}</span>
  </div>`;
}

function renderProjectRows(itemsByProj, showBadge, expandedSet, keyPrefix, q, provId) {
  return itemsByProj.map(([pName, items], idx) => {
    const ungrouped = isUngrouped(pName);
    const rowKey = `${keyPrefix}::${projectDirKey(items[0])}`;
    const isOpen = q ? true : expandedSet.has(rowKey);
    const hasRun = items.some((s) => s.running);
    const rel = formatRelTime(items[0].updatedAt || items[0].createdAt);
    const tags = showBadge ? [...new Set(items.map((s) => providerTag(s.providerId)))].join(' / ') : '';
    const subText = `${tags ? `${tags} · ` : ''}${items.length} 条会话${rel ? ` · ${rel}` : ''}`;
    if (ungrouped) {
      const topSep = idx > 0 ? '<div class="proj-ungrouped-sep"></div>' : '';
      const flatTray = isOpen
        ? `<div class="proj-ungrouped-tray">${items.map((s) => renderSessionTile(s, false)).join('<div class="sess-divider"></div>')}</div>`
        : '';
      return `${topSep}<div class="proj-ungrouped-hd" data-action="toggle-proj" data-proj="${escHtml(rowKey)}">
          <span class="proj-ungrouped-label">未分组</span>
          <span class="proj-ungrouped-cnt mono">${items.length}</span>
          ${hasRun && !isOpen ? '<span class="pill live">运行中</span>' : ''}
          <span class="proj-ungrouped-chev" style="transform:rotate(${isOpen ? 90 : 0}deg)">${CHEV_R_SVG}</span>
        </div>${flatTray}`;
    }
    const icSvg = isOpen ? FOLDER_OPEN_SVG : FOLDER_SVG;
    const workdir = items[0].workdir || '';
    const tray = isOpen ? `<div class="proj-tray">${items.map((s) => renderSessionTile(s, false)).join('<div class="sess-divider"></div>')}</div>` : '';
    const addBtn = workdir.trim() && items.every(s => canSend(s) && s.workdir === workdir)
      ? `<button type="button" class="proj-add-btn" data-action="new-in-proj" data-dir="${escHtml(workdir)}" data-prov="${escHtml(provId || items[0].providerId || '')}" title="在此项目新建会话">${PLUS_SVG}</button>` : '';
    const nextIsUngrouped = idx + 1 < itemsByProj.length && isUngrouped(itemsByProj[idx + 1][0]);
    const div = (idx < itemsByProj.length - 1 && !nextIsUngrouped) ? '<div class="proj-divider"></div>' : '';
    return `<div class="proj-row-hd" data-action="toggle-proj" data-proj="${escHtml(rowKey)}">
        <div class="proj-ic ${hasRun ? 'run' : ''}">${icSvg}</div>
        <div class="proj-meta">
          <div class="bar-title-row">
            <span class="proj-name">${escHtml(pName)}</span>
            ${hasRun && !isOpen ? '<span class="pill live">运行中</span>' : ''}
          </div>
          <div class="proj-sub mono">${escHtml(subText)}</div>
        </div>
        ${addBtn}
        <span style="display:inline-flex;transform:rotate(${isOpen ? 90 : 0}deg);transition:transform .16s">${CHEV_R_SVG}</span>
      </div>${tray}${div}`;
  }).join('');
}

export function projectDirKey(s) {
  const raw = String(s.workdir || '');
  const path = raw.startsWith('/') ? raw : raw.replace(/\\/g, '/');
  return path.replace(/\/+$/, '') || raw;
}

function groupByProject(list) {
  const map = new Map();
  for (const s of list) {
    const dir = projectDirKey(s);
    if (!map.has(dir)) map.set(dir, []);
    map.get(dir).push(s);
  }
  const suffixCount = new Map();
  const parts = [...map.keys()].map(dir => dir.split('/'));
  for (const path of parts) {
    for (let i = 1; i <= path.length; ++i) {
      const suffix = path.slice(-i).join('/');
      suffixCount.set(suffix, (suffixCount.get(suffix) || 0) + 1);
    }
  }
  return [...map.entries()].map(([dir, items], index) => {
    const path = parts[index];
    let n = 1;
    while (n < path.length && suffixCount.get(path.slice(-n).join('/')) > 1) ++n;
    return [path.slice(-n).join('/') || projectNameOf(dir), items];
  }).sort(([a], [b]) => Number(isUngrouped(a)) - Number(isUngrouped(b)));
}

export function renderProviderPicker(btnEl, listEl, providers, sessions, selectedId) {
  const counts = {};
  for (const s of (sessions || [])) counts[s.providerId] = (counts[s.providerId] || 0) + 1;
  const availIds = new Set((providers || []).filter((p) => p.available).map((p) => p.id));
  const opts = [
    { id: '', label: '全部应用', count: (sessions || []).length, online: false },
    { id: 'antigravity', label: 'Antigravity', count: counts.antigravity || 0, online: availIds.has('antigravity') },
    { id: 'codex', label: 'Codex', count: counts.codex || 0, online: availIds.has('codex') },
    { id: 'dsh', label: 'DeepSeek', count: counts.dsh || 0, online: availIds.has('dsh') },
    { id: 'workbuddy', label: 'WorkBuddy', count: counts.workbuddy || 0, online: availIds.has('workbuddy') },
    { id: 'opencode', label: 'OpenCode', count: counts.opencode || 0, online: availIds.has('opencode') },
    { id: 'claude', label: 'Claude', count: counts.claude || 0, online: availIds.has('claude') },
  ];
  const seen = new Set(opts.map((o) => o.id));
  for (const p of (providers || [])) if (p.id && !seen.has(p.id)) { seen.add(p.id); opts.push({ id: p.id, label: p.name || p.id, count: counts[p.id] || 0, online: !!p.available }); }
  const activeKey = (!selectedId || selectedId === 'all') ? '' : selectedId;
  const cur = opts.find((o) => o.id === activeKey) || opts[0];
  if (btnEl) {
    btnEl.innerHTML = `${agentLogoHtml(cur.id || '', 26)}<span class="prov-drop-main">${escHtml(cur.label)}</span>` +
      `${cur.online ? '<span class="prov-online">在线</span>' : ''}${cur.count > 0 ? `<span class="prov-cnt">${cur.count}</span>` : ''}${CHEV_D_SVG}`;
  }
  if (listEl) {
    listEl.innerHTML = opts.map((o) => {
      const active = o.id === activeKey;
      return `<button type="button" class="prov-opt ${active ? 'active' : ''}" data-action="pick-prov" data-id="${escHtml(o.id || 'all')}">
        ${agentLogoHtml(o.id || '', 30)}<span class="prov-opt-name">${escHtml(o.label)}</span>
        ${o.online ? '<span class="prov-online">在线</span>' : ''}${o.count > 0 ? `<span class="prov-cnt">${o.count}</span>` : ''}${active ? CHECK_SVG : ''}
      </button>`;
    }).join('');
  }
}

export function renderSessions(root, sessions, query, provFilter, hasHost, viewMode, expandedSet, collapsedProvSet = new Set()) {
  const projLbl = document.getElementById('segProjectsLabel');
  const recLbl = document.getElementById('segRecentLabel');
  if (!hasHost) {
    if (projLbl) projLbl.textContent = '项目';
    if (recLbl) recLbl.textContent = '最近';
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
    if (provFilter && provFilter !== 'all' && s.providerId !== provFilter) return false;
    if (!q) return true;
    const hay = `${s.title || ''} ${s.workdir || ''} ${s.providerId || ''} ${s.model || ''} ${providerTag(s.providerId)}`.toLowerCase();
    return hay.includes(q);
  }).sort((a, b) => Date.parse(b.updatedAt || b.createdAt || 0) - Date.parse(a.updatedAt || a.createdAt || 0));

  let projCount = 0;
  if (provFilter && provFilter !== 'all') projCount = groupByProject(filtered).length;
  else {
    const byP = new Set();
    for (const s of filtered) byP.add(`${s.providerId}::${projectDirKey(s)}`);
    projCount = byP.size;
  }
  if (projLbl) projLbl.textContent = `项目 (${projCount})`;
  if (recLbl) recLbl.textContent = `最近 (${filtered.length})`;

  if (!filtered.length) {
    root.innerHTML = `<div class="empty-center"><strong>暂无匹配会话</strong><button type="button" class="btn btn-grad sm" data-action="open-new-sess">+ 新建远程会话</button></div>`;
    return;
  }
  if (viewMode === 'recent') {
    root.innerHTML = `<div class="proj-group-card" style="padding:4px">${filtered.map((s) => renderSessionTile(s, true)).join('<div class="sess-divider"></div>')}</div>`;
    return;
  }
  if (provFilter && provFilter !== 'all') {
    const projs = groupByProject(filtered);
    root.innerHTML = `<div class="proj-group-card">${renderProjectRows(projs, false, expandedSet, provFilter, q, provFilter)}</div>`;
    return;
  }
  const byProv = new Map();
  for (const s of filtered) {
    const pid = s.providerId || 'other';
    if (!byProv.has(pid)) byProv.set(pid, []);
    byProv.get(pid).push(s);
  }
  const provIds = [...byProv.keys()].sort((a, b) => {
    const ia = PROVIDER_ORDER.indexOf(a), ib = PROVIDER_ORDER.indexOf(b);
    return (ia < 0 ? 99 : ia) - (ib < 0 ? 99 : ib);
  });
  root.innerHTML = provIds.map((pid) => {
    const list = byProv.get(pid);
    const projs = groupByProject(list);
    const open = !collapsedProvSet.has(pid) || !!q;
    const hasRun = list.some((s) => s.running);
    const body = open ? `<div class="proj-group-card">${renderProjectRows(projs, false, expandedSet, pid, q, pid)}</div>` : '';
    return `<div class="prov-sec">
      <div class="prov-sec-hd" data-action="toggle-prov" data-prov="${escHtml(pid)}">
        ${agentLogoHtml(pid, 22)}<span class="prov-sec-name">${escHtml(providerTag(pid))}</span>
        <span class="prov-sec-sum">${projs.length} 个项目 · ${list.length} 条会话</span>
        ${hasRun && !open ? '<span class="dot pulse"></span>' : ''}
        <span style="display:inline-flex;transform:rotate(${open ? 90 : 0}deg);transition:transform .16s">${CHEV_R_SVG}</span>
      </div>${body}</div>`;
  }).join('');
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
    files.map((f) => `<div class="diff-file" data-action="open-diff-file" data-untracked="${f.untracked ? '1' : '0'}">
      <span class="mono truncate" style="white-space:pre"></span>
      <span class="mono muted">+${f.added || 0} -${f.deleted || 0}</span>
    </div>`).join('') + `<div id="diffCodeArea"></div>`;
  const label = p => /(^|\/)\s|\s(\/|$)|[\x00-\x1f"\\]/.test(p) ? JSON.stringify(p) : p;
  root.querySelectorAll('.diff-file').forEach((row, i) => {
    const file = files[i];
    row.dataset.path = file.path;
    row.dataset.version = file.version || '';
    const from = file.originalPath ? label(file.originalPath) + ' → ' : '';
    row.firstElementChild.textContent = (file.status || 'M') + ' ' + from + label(file.path);
  });
}

export function renderAccountCard(root, acct, hostCount) {
  if (!root) return;
  if (!acct?.user) {
    root.innerHTML = `<div class="acct-row">
        <div>
          <strong style="font-size:14px">零知识云端同步（未登录）</strong>
          <div class="acct-meta">局域网与自建中继永久免登录；登录邮箱可跨设备加密同步已配对主机与 mdk1.* 凭证。</div>
        </div>
      </div>
      <button type="button" class="btn btn-mono-cta full" data-action="open-account-login">登录 / 注册</button>`;
    return;
  }
  const tokens = Array.isArray(acct.tokens) ? acct.tokens : [];
  const tokenHtml = tokens.length ? tokens.slice(0, 3).map((t) => {
    const exp = String(t.expiresAt || '').slice(0, 10);
    return `<div class="token-chip">
      <div style="min-width:0">
        <div class="mono truncate" style="font-size:12.5px">mdk1.***${escHtml(t.tokenTail || '')} <span class="pill ${t.status === 'active' ? 'live' : ''}">${escHtml(t.plan || 'trial')}</span></div>
        <div class="acct-meta">到期 ${escHtml(exp || '-')} · ${escHtml(t.status || 'active')}</div>
      </div>
      ${t.token ? `<button type="button" class="btn outline sm" data-copy-code="${encodeURIComponent(t.token)}">复制</button>` : ''}
    </div>`;
  }).join('') : `<div class="acct-meta">暂无已激活的云中继凭证，输入早鸟体验码即可领取。</div>`;

  const hasVault = acct.vaultVersion > 0;
  root.innerHTML = `<div class="acct-row">
      <div style="min-width:0">
        <div class="bar-title-row">
          <strong class="truncate" style="font-size:14px">${escHtml(acct.user.email)}</strong>
          <span class="pill live">${escHtml(acct.user.plan || 'free')}</span>
        </div>
        <div class="acct-meta">云端钥匙串：${hasVault ? `已加密存储 (v${acct.vaultVersion})` : '尚未上传备份'} · 本机 ${hostCount} 台主机</div>
      </div>
      <div class="acct-hd-acts">
        <button type="button" class="btn ghost sm" data-action="account-refresh">刷新</button>
        <button type="button" class="btn ghost sm" data-action="account-logout">退出</button>
      </div>
    </div>
    ${acct.hosts?.length ? `<div class="acct-meta">账号主机（${acct.hosts.length}）· ${acct.hosts.map((h) => escHtml(h.name)).join('、')}</div>` : ''}
    ${tokenHtml}
    <div class="code-row">
      <input id="redeemCodeIn" class="inp mono" placeholder="早鸟体验码 MDK-XXXX-XXXX" />
      <button type="button" class="btn outline sm" data-action="redeem-code">兑换</button>
    </div>
    <div class="row-gap">
      <button type="button" class="btn btn-grad sm" style="flex:1" data-action="open-vault" data-mode="upload">上传加密备份</button>
      ${hasVault ? `<button type="button" class="btn outline sm" style="flex:1" data-action="open-vault" data-mode="unlock">从云端恢复</button>` : ''}
      ${hasVault ? `<button type="button" class="btn danger sm" data-action="open-vault" data-mode="reset">重置</button>` : ''}
    </div>`;
}
