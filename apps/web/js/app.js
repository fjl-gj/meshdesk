import { createAccountController } from './account_ui.js?v=16';
import { BridgeApi, pairHost } from './api.js?v=15';
import { randomHex } from './crypto.js?v=7';
import { escHtml } from './markdown.js';
import {
  extractPairUri, getActiveHostId, getTheme, loadHosts, removeHost,
  setActiveHostId, setTheme, upsertHost,
} from './store.js?v=8';
import {
  renderApprovals, renderChatMessages, renderDiffLines, renderGitStatus,
  projectDirKey, renderHosts, renderProviderPicker, renderSessions, renderTerminalHub,
  canView, canSend, canControl,
} from './views.js?v=14';

const $ = (id) => document.getElementById(id);
const TAB_INDEX = { sessions: 0, hosts: 1, terminal: 2, settings: 3 };

const state = {
  hosts: [],
  activeHostId: '',
  hostEpoch: 0,
  statuses: {},
  providers: [],
  providerMap: {},
  provFilter: 'all',
  sessions: [],
  projects: [],
  viewMode: 'projects',
  expandedProjs: new Set(),
  collapsedProvs: new Set(),
  seededHostKey: '',
  activeSession: null,
  streaming: null,
  refreshAbort: null,
  chatAbort: null,
  eventsAbort: null,
  termHostId: '',
  termLogs: {},
  termCwds: {},
  termAbort: null,
  termRunId: '',
  lastVisibleAt: 0,
  qrEpoch: 0,
  qrStream: null,
  qrTimer: null,
  account: { smtpConfigured: false, user: null, vaultVersion: 0, tokens: [], relayUrl: '', unlockedPassphrase: '' },
};

const acct = createAccountController({
  $, state, toast, openModal, closeModal,
  async onHostsRestored(merged) {
    state.hosts = merged;
    if (!state.activeHostId && merged[0]) state.activeHostId = merged[0].id;
    if (state.activeHostId) { switchActiveHost(state.activeHostId); startEventsLoop(); }
    await refreshAll();
    if (state.hosts.length) switchTab('sessions');
  },
});

let toastTimer = null;
function toast(msg) {
  const el = $('toast');
  el.textContent = msg;
  el.classList.add('show');
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => el.classList.remove('show'), 2600);
}

function activeHost() {
  return state.hosts.find((h) => h.id === state.activeHostId) || null;
}

function openModal(id) {
  if (id === 'pairModal') showQrHint('');
  $(id).style.display = 'flex';
}
function showQrHint(msg) {
  const el = $('qrHint');
  if (!el) return;
  el.textContent = msg || '';
  el.style.display = msg ? 'block' : 'none';
}
function closeModal(id) {
  $(id).style.display = 'none';
  if (id === 'newSessModal') newSessionTarget = null;
  if (id === 'pairModal') stopQrCamera();
}

function updateHeaderAndBadges() {
  const h = activeHost();
  const st = h ? state.statuses[h.id] : null;
  $('btnNewSess').style.display = h ? 'inline-flex' : 'none';
  if (!h) {
    $('sessHostTitle').textContent = '会话';
    $('sessHostSub').innerHTML = '<span class="dot"></span>未连接主机';
  } else {
    $('sessHostTitle').textContent = h.name || '主机';
    const dotCls = st ? (st.online ? 'ok' : 'err') : '';
    const txt = !st ? '连接中...' : st.online ? `在线 · ${st.latencyMs}ms` : '离线';
    $('sessHostSub').innerHTML = `<span class="dot ${dotCls}"></span>${escHtml(txt)}`;
  }
  const hasRunning = state.sessions.some((s) => s.running);
  $('badge-sessions').style.display = hasRunning ? 'block' : 'none';
  const hasOffline = state.hosts.some((x) => state.statuses[x.id]?.online === false);
  $('badge-hosts').style.display = hasOffline ? 'block' : 'none';

  const chips = $('sessHostChips');
  if (state.hosts.length > 1) {
    chips.style.display = 'flex';
    chips.innerHTML = state.hosts.map((x) =>
      `<button type="button" class="host-chip ${x.id === state.activeHostId ? 'active' : ''}" data-action="use-host" data-id="${escHtml(x.id)}">${escHtml(x.name || '主机')}</button>`
    ).join('');
  } else {
    chips.style.display = 'none';
    chips.innerHTML = '';
  }
}

function switchActiveHost(nextId) {
  leaveChat();
  closeModal('newSessModal');
  $('nsDir').value = $('nsTitle').value = '';
  $('sessionsRoot').replaceChildren();
  state.hostEpoch += 1;
  if (state.refreshAbort) state.refreshAbort.abort();
  if (state.eventsAbort) state.eventsAbort.abort();
  state.refreshAbort = null;
  state.eventsAbort = null;
  state.sessions = [];
  state.projects = [];
  state.providers = [];
  state.providerMap = {};
  state.provFilter = 'all';
  state.expandedProjs.clear();
  state.collapsedProvs.clear();
  state.seededHostKey = '';

  renderApprovals($('approvalBanner'), []);
  state.activeHostId = nextId || '';
  setActiveHostId(state.activeHostId);
}

async function pingHost(h) {
  try {
    const res = await BridgeApi.health(h);
    if (!state.hosts.some((x) => x.id === h.id)) return;
    state.statuses[h.id] = { online: true, latencyMs: res.latencyMs };
  } catch {
    if (!state.hosts.some((x) => x.id === h.id)) return;
    state.statuses[h.id] = { online: false, latencyMs: 0 };
  }
  updateHeaderAndBadges();
  renderHosts($('hostsRoot'), state.hosts, state.activeHostId, state.statuses);
  renderTerminalHub($('termHubRoot'), state.hosts, state.statuses);
}

let approvalRequest = 0;
async function refreshApprovals(signal = undefined) {
  const request = ++approvalRequest;
  const h = activeHost();
  const epoch = state.hostEpoch;
  if (!h) { renderApprovals($('approvalBanner'), []); return; }
  try {
    const res = await BridgeApi.approvals(h, signal);
    if (epoch !== state.hostEpoch || request !== approvalRequest) return;
    renderApprovals($('approvalBanner'), res.items || []);
  } catch {}
}

function startEventsLoop() {
  if (state.eventsAbort) state.eventsAbort.abort();
  const h = activeHost();
  const epoch = state.hostEpoch;
  if (!h) return;
  const ac = new AbortController();
  state.eventsAbort = ac;
  (async () => {
    while (!ac.signal.aborted && epoch === state.hostEpoch) {
      try {
        await BridgeApi.eventsStream(h, (evt) => {
          if (ac.signal.aborted || epoch !== state.hostEpoch || !evt || !evt.type) return;
          if (evt.type === 'project_access_changed') {
            // A host-wide change does not identify the affected project.
            // Lock immediately, even if a previous check is still in flight.
            if (requestedChatId) openChat(requestedChatId, true);
            closeModal('newSessModal');
            refreshSessions(true);
            refreshApprovals();
          }
          if (evt.type.startsWith('approval_')) refreshApprovals();
          if (['session_created', 'session_deleted', 'session_updated', 'session_started', 'session_finished', 'queue_changed'].includes(evt.type)) {
            refreshSessions(true);
            if (state.activeSession && evt.sessionId &&
                [state.activeSession.id, state.activeSession.canonicalSessionId].includes(evt.sessionId) &&
                (!state.streaming || evt.type === 'queue_changed')) {
              reloadActiveSession();
            }
          }
        }, ac.signal);
      } catch {}
      if (ac.signal.aborted || epoch !== state.hostEpoch) break;
      await new Promise((r) => setTimeout(r, 3500));
    }
  })();
}

function syncProviderSelects() {
  const avail = state.providers.filter((p) => p.available);
  renderProviderPicker($('provFilterBtn'), $('provPickerList'), state.providers, state.sessions, state.provFilter);

  const nsProv = $('nsProv');
  const prev = nsProv.value, model = $('nsModel').value;
  const list = avail.length ? avail : state.providers;
  nsProv.innerHTML = list.map((p) => `<option value="${escHtml(p.id)}">${escHtml(p.name)}</option>`).join('');
  if ([...nsProv.options].some(o => o.value === prev)) nsProv.value = prev;
  syncNewSessionModels();
  if (nsProv.value === prev && [...$('nsModel').options].some(o => o.value === model)) $('nsModel').value = model;
}

function seedDefaultExpandedProjects() {
  if (!state.activeHostId || !state.sessions.length || state.seededHostKey === state.activeHostId) return;
  state.seededHostKey = state.activeHostId;
  const sorted = [...state.sessions].sort((a, b) => Date.parse(b.updatedAt || b.createdAt || 0) - Date.parse(a.updatedAt || a.createdAt || 0));
  const seenProv = new Set();
  for (const s of sorted) {
    const pid = s.providerId || 'other';
    const pName = projectDirKey(s);
    if (!seenProv.has(pid)) { seenProv.add(pid); state.expandedProjs.add(`${pid}::${pName}`); }
  }
}

function syncNewSessionModels() {
  const p = state.providerMap[$('nsProv').value];
  const models = p?.models || [];
  $('nsModel').innerHTML = '<option value="">使用默认模型</option>' +
    models.map((m) => `<option value="${escHtml(m.id)}">${escHtml(m.name || m.id)}</option>`).join('');
}

function renderSessionsList() {
  renderProviderPicker($('provFilterBtn'), $('provPickerList'), state.providers, state.sessions, state.provFilter);
  renderSessions(
    $('sessionsRoot'), state.sessions, $('sessSearch').value, state.provFilter,
    Boolean(activeHost()), state.viewMode, state.expandedProjs, state.collapsedProvs,
  );
}

let sessionRequest = 0;
async function refreshSessions(silent = false, signal = undefined) {
  const request = ++sessionRequest;
  const h = activeHost();
  const epoch = state.hostEpoch;
  if (!h) {
    renderSessionsList();
    return;
  }
  try {
    const [pRes, sRes] = await Promise.all([
      BridgeApi.providers(h, signal).catch(() => ({ providers: state.providers })),
      BridgeApi.sessions(h, signal),
    ]);
    if (epoch !== state.hostEpoch || request !== sessionRequest) return;
    state.providers = pRes.providers || [];
    state.providerMap = Object.fromEntries(state.providers.map((p) => [p.id, p]));
    state.sessions = sRes.sessions || [];
    state.projects = sRes.projects || [];
    seedDefaultExpandedProjects();
    syncProviderSelects();
    updateHeaderAndBadges();
    renderSessionsList();
  } catch (err) {
    if (epoch === state.hostEpoch && !silent && err?.name !== 'AbortError') {
      toast(err.message || '刷新会话失败');
    }
  }
}

async function refreshAll() {
  const h = activeHost();
  const epoch = state.hostEpoch;
  if (state.refreshAbort) state.refreshAbort.abort();
  const ac = h ? new AbortController() : null;
  state.refreshAbort = ac;
  renderHosts($('hostsRoot'), state.hosts, state.activeHostId, state.statuses);
  renderTerminalHub($('termHubRoot'), state.hosts, state.statuses);
  renderSessionsList();
  updateHeaderAndBadges();
  if (!h) return;
  await pingHost(h);
  if (epoch !== state.hostEpoch) return;
  await Promise.all([refreshSessions(true, ac.signal), refreshApprovals(ac.signal)]);
}

function syncChatModelControls(sess) {
  const prov = state.providerMap[sess.providerId];
  const models = prov?.models || [];
  const sel = $('chatModel');
  sel.innerHTML = '<option value="">默认模型</option>' +
    models.map((m) => `<option value="${escHtml(m.id)}">${escHtml(m.name || m.id)}</option>`).join('');
  if (sess.model && !models.some((m) => m.id === sess.model)) {
    sel.insertAdjacentHTML('beforeend', `<option value="${escHtml(sess.model)}">${escHtml(sess.model)}</option>`);
  }
  sel.value = sess.model || '';
  updateChatEffortOptions();
}

function updateChatEffortOptions() {
  const sess = state.activeSession;
  const prov = sess ? state.providerMap[sess.providerId] : null;
  const m = prov?.models?.find((x) => x.id === $('chatModel').value);
  const levels = m?.reasoningLevels || [];
  const eff = $('chatEffort');
  if (!levels.length) { eff.style.display = 'none'; eff.innerHTML = ''; return; }
  eff.style.display = 'inline-block';
  eff.innerHTML = levels.map((lv) => `<option value="${escHtml(lv)}">${escHtml(lv)}</option>`).join('');
  if (m.defaultReasoning && levels.includes(m.defaultReasoning)) eff.value = m.defaultReasoning;
}

function setChatStreamingUI(active, label = '') {
  const s = state.activeSession;
  const writable = canSend(s);
  const stop = stopRequests.get(composerKey);
  $('ackStopWarning').hidden = !writable || !stop?.unconfirmed;
  $('chatInput').disabled = !writable;
  $('chatInput').placeholder = !s ? '正在加载…' : writable ? '输入指令发送给电脑端智能体...' : '此项目仅可查看';
  $('btnChatGit').style.display = canControl(s) ? '' : 'none';
  $('chatModel').disabled = $('chatEffort').disabled = !writable;
  $('btnChatSend').style.display = !active && writable ? 'flex' : 'none';
  const stream = state.streaming;
  const awaitingStop = stream?.runId && stream.runId === stop?.runId;
  $('btnChatStop').style.display = active && writable && stream?.runId && stream.canCancel && !awaitingStop ? 'flex' : 'none';
  $('taskCompatibility').hidden = !writable || !(
    (active && !s.targetedStop) || s.queue?.some(q => !q.id || typeof q.canRemove !== 'boolean'));
  $('btnChatStop').disabled = !!state.streaming?.stopping;
  $('chatStatus').style.display = active ? 'inline' : 'none';
  $('chatStatus').textContent = awaitingStop ? '正在确认停止结果…' : label || '生成中...';
}

function scrollChatBottom() {
  const el = $('chatMessages');
  el.scrollTop = el.scrollHeight;
}

// Bind the composer and all asynchronous callbacks to one view.
let chatVersion = 0, detailRequest, composerKey, requestedChatId;
const drafts = new Map();
// A denied detail request has no session body. Remember the last verified
// target for that host and route only for invalidation, never for restoring.
const verifiedTargets = new Map();
const chatRoute = (host, id) => JSON.stringify([host.id, id]);
// Keep each POST with its original composer until an acknowledgement arrives.
// Cancelling a reader on navigation does not prove the POST was rejected.
const retainedDrafts = new Map();
function retainDraft(key, draft) {
  if (!retainedDrafts.has(key)) retainedDrafts.set(key, new Set());
  retainedDrafts.get(key).add(draft);
}
function discardDraft(key, draft) {
  const items = retainedDrafts.get(key);
  if (!items?.delete(draft)) return;
  if (!items.size) retainedDrafts.delete(key);
  if (composerKey === key) showRecovery();
}
function recoverableDraft() {
  for (const draft of retainedDrafts.get(composerKey) || []) {
    if (!draft.signal || draft.signal.aborted) return draft;
  }
}
function clearComposer(key) {
  if (!key) return;
  drafts.delete(key);
  retainedDrafts.delete(key);
  stopRequests.delete(key);
  for (const [route, target] of verifiedTargets) {
    if (target === key) verifiedTargets.delete(route);
  }
}
// A refresh, recovery or return to a project cannot silently grant a
// chat-only draft control access. Clearing the field starts a new draft.
let chatOnlyDraft = false;
function captureDraft() {
  return {text: $('chatInput').value, chatOnly: chatOnlyDraft || state.activeSession?.projectAccess !== 'control'};
}
function restoreDraft(draft) {
  chatOnlyDraft = !!draft?.chatOnly;
  const input = $('chatInput');
  input.value = draft?.text || '';
  input.dispatchEvent(new Event('input'));
}
// The stream can be replaced while its stop request is still outstanding.
// Scope the intent to the paired host, project, native origin and run.
const stopRequests = new Map();
function reconcileStop(session) {
  const stop = stopRequests.get(composerKey);
  if (!stop || stop.unconfirmed || (session.running && session.runId === stop.runId)) return;
  // Idle confirms that the run left the queue, not how it ended. Do not
  // let a late callback render output over another task.
  stop.unconfirmed = true;
  if (canSend(session)) toast('停止结果未确认，请在电脑端核对，避免重复执行');
}
const chatKey = (host, s) => JSON.stringify([host.id, s.providerId, s.workdir || '', s.canonicalSessionId || s.id, s.originForm || '']);
function clearHostDrafts(id) {
  for (const map of [drafts, retainedDrafts, stopRequests, verifiedTargets]) {
    for (const key of map.keys()) if (JSON.parse(key)[0] === id) map.delete(key);
  }
}

function sessionDetail(res) {
  const s = res.session;
  if (!s) return null;
  // Some older bridges sent run IDs for display only. Require an explicit
  // capability, or the per-task flag used before versioning was introduced.
  const targetedStop = res.taskControlVersion == null
    ? typeof res.canCancel === 'boolean' : res.taskControlVersion >= 2;
  return { ...s, running: res.hasLiveRun ?? s.running,
    canonicalSessionId: res.canonicalSessionId || s.canonicalSessionId || s.id,
    targetedStop, runId: res.runId || '',
    canCancel: targetedStop && !!res.runId && res.canCancel === true,
    queue: res.queue || [] };
}

function showRecovery() {
  $('recoverPrompt').hidden = !canSend(state.activeSession) || !recoverableDraft();
}

function renderQueue() {
  const s = state.activeSession;
  const queue = canSend(s) ? s.queue || [] : [];
  const el = $('chatQueue');
  el.hidden = !queue.length;
  const removable = q => q.id && q.canRemove === true;
  el.innerHTML = queue.length ? `<div class="bar-title-row">排队消息 (${queue.length})
    ${queue.some(removable) ? `<button type="button" class="link-btn" data-clear>${canControl(s) ? '清空' : '清除我的'}</button>` : ''}
    </div>` + queue.map(q => `<div class="bar-title-row">
      <span class="truncate">${q.interrupted ? (q.wasRunning ? '已中断，请先核对' : '未启动，请手动重发') + ' · ' : ''}${escHtml(q.prompt || '')}</span>
      ${q.id && removable(q) ? `<button type="button" class="link-btn" data-qid="${escHtml(q.id)}">移除</button>` : ''}
    </div>`).join('') : '';
}

async function removeQueued(e) {
  const btn = e.target.closest('[data-qid],[data-clear]');
  const h = activeHost(), s = state.activeSession;
  if (!btn || !btn.isConnected || !h || !canSend(s) || composerKey !== chatKey(h, s)) return;
  const version = chatVersion;
  const ids = (s.queue || []).filter(q => q.id && q.canRemove === true &&
    (btn.hasAttribute('data-clear') || q.id === btn.dataset.qid)).map(q => q.id);
  btn.disabled = true;
  try {
    for (const qid of ids) {
      if (version !== chatVersion || composerKey !== chatKey(h, s)) return;
      const result = await BridgeApi.removeQueued(h, s.id, qid);
      if (!Object.hasOwn(result, 'queue')) throw new Error('队列更改未确认，请刷新核对');
    }
    if (version === chatVersion) await reloadActiveSession();
  } catch (err) {
    if (version === chatVersion) toast(err.message || '队列更改未确认，请刷新核对');
  } finally { btn.disabled = false; }
}

function leaveChat(keepDraft = true) {
  ++chatVersion;
  if (keepDraft && composerKey && canSend(state.activeSession)) {
    const draft = captureDraft();
    if (draft.text) drafts.set(composerKey, draft);
    else drafts.delete(composerKey);
  }
  chatOnlyDraft = false;
  if (!keepDraft) clearComposer(composerKey);
  detailRequest?.abort();
  state.chatAbort?.abort();
  state.chatAbort = state.streaming = state.activeSession = null;
  const input = $('chatInput');
  composerKey = requestedChatId = null;
  input.value = '';
  input.disabled = true;
  input.style.height = 'auto';
  clearGitModal();
  $('diffBody').replaceChildren();
  $('chatMessages').replaceChildren();
  $('chatView').classList.remove('open');
  renderQueue();
  showRecovery();
  setChatStreamingUI(false);
}

async function openChat(sessionId, recheck = false) {
  const h = activeHost();
  if (!h || !sessionId) return;
  leaveChat();
  requestedChatId = sessionId;
  const route = chatRoute(h, sessionId);
  const previousKey = verifiedTargets.get(route);
  const version = chatVersion;
  const ac = detailRequest = new AbortController();
  $('chatTitle').textContent = '正在加载…';
  $('chatSub').textContent = '';
  $('chatView').classList.add('open');
  try {
    const res = await BridgeApi.sessionDetail(h, sessionId, 80, ac.signal);
    if (version !== chatVersion || ac.signal.aborted) return;
    const next = sessionDetail(res);
    if (next?.id !== sessionId) throw new Error('会话已变化，请重新选择');
    const key = chatKey(h, next);
    if (recheck && previousKey && previousKey !== key) {
      throw new Error('会话项目或来源已变化，请重新选择原会话');
    }
    verifiedTargets.set(route, key);
    verifiedTargets.set(chatRoute(h, next.canonicalSessionId), key);
    if (!canSend(next)) clearComposer(key);
    if (!canView(next)) {
      throw new Error('会话已变化，请重新选择');
    }
    state.activeSession = next;
    composerKey = key;
    reconcileStop(state.activeSession);
    setChatStreamingUI(false);
    renderQueue();
    showRecovery();
    if (canSend(state.activeSession)) restoreDraft(drafts.get(composerKey));
    $('chatTitle').textContent = res.session.title || '会话';
    const provName = state.providerMap[res.session.providerId]?.name || res.session.providerId;
    const originTag = res.session.originForm === 'desktop' ? 'Desktop' : (res.session.originForm === 'cli' ? 'CLI' : '');
    $('chatSub').textContent = [provName, originTag, res.session.workdir || ''].filter(Boolean).join(' · ');
    syncChatModelControls(res.session);
    $('chatView').classList.add('open');
    renderChatMessages($('chatMessages'), res.session.messages || [], null);
    scrollChatBottom();
    if (state.activeSession.running) attachActiveStream(sessionId);
  } catch (err) {
    if (version === chatVersion && !ac.signal.aborted) {
      if ([401,403,404].includes(err.status)) clearComposer(previousKey);
      leaveChat();
      toast(err.message || '无法加载会话');
    }
  }
}

async function reloadActiveSession(finished = null) {
  const h = activeHost();
  const sid = state.activeSession?.id;
  if (!h || !sid) return;
  // A detail request started before a POST acknowledgement cannot disprove
  // the run ID that arrived while that request was in flight.
  const pending = state.streaming?.own && !state.streaming.runId ? state.streaming : null;
  detailRequest?.abort();
  const ac = detailRequest = new AbortController();
  try {
    const res = await BridgeApi.sessionDetail(h, sid, 80, ac.signal);
    if (ac.signal.aborted) return;
    const next = sessionDetail(res);
    if (next?.id !== sid || chatKey(h, next) !== composerKey) {
      leaveChat();
      toast('会话项目或来源已变化，请重新选择原会话');
      return;
    }
    if (!canView(next)) {
      leaveChat(false);
      return;
    }
    if (!canSend(next)) {
      clearComposer(composerKey);
      restoreDraft(null);
    } else {
      verifiedTargets.set(chatRoute(h, sid), composerKey);
      verifiedTargets.set(chatRoute(h, next.canonicalSessionId), composerKey);
      if ($('chatInput').value && next.projectAccess !== 'control') chatOnlyDraft = true;
    }
    const previous = state.streaming;
    const awaitingSend = pending && previous === pending && !previous.terminal &&
      (!previous.runId || previous.runId !== next.runId);
    if (awaitingSend && previous.runId) {
      next.running = true;
      next.runId = previous.runId;
      next.canCancel = canSend(next) && next.targetedStop && previous.canCancel;
    }
    state.activeSession = next;
    if (!canControl(next)) clearGitModal();
    reconcileStop(next);
    // A fresh snapshot may already describe the next queued task even if
    // the previous stream ended normally. Never replay a POST to attach.
    const idle = res.hasLiveRun === false ||
      (res.hasLiveRun == null && res.session.running === false);
    const replaced = previous?.runId && next.running && next.runId && previous.runId !== next.runId;
    if (previous && !awaitingSend && (idle || replaced || previous.terminal)) {
      const old = state.chatAbort;
      state.streaming = state.chatAbort = null;
      old?.abort();
    }
    if (state.streaming) {
      // Keep the latest server permission separate from the pending request.
      // A failed stop must not require another refresh to restore the button.
      state.streaming.canCancel = state.streaming.runId === next.runId && next.canCancel;
    }
    setChatStreamingUI(!!state.streaming, $('chatStatus').textContent);
    renderQueue();
    showRecovery();
    renderChatMessages($('chatMessages'), res.session.messages || [], state.streaming);
    scrollChatBottom();
    if (next.running && !state.streaming) {
      const changed = next.runId && next.runId !== finished?.runId;
      // Retry the same interrupted subscription at most once. A normal
      // completion followed by a stale snapshot must not spin.
      if (changed || finished?.retry) attachActiveStream(sid, !!changed);
    }
    return next;
  } catch (err) {
    if (!ac.signal.aborted && [401,403,404].includes(err.status)) {
      leaveChat(false);
      toast(err.message);
    }
  }
}

function streamHandler(ac) {
  return evt => {
    if (state.chatAbort === ac && !ac.signal.aborted) applyStreamEvent(evt);
  };
}

function applyStreamEvent(evt) {
  if (!state.streaming || !evt) return;
  if (evt.runId && state.streaming.runId !== evt.runId) {
    if (state.streaming.runId) {
      // The subscription raced a task rollover. Reload before displaying or controlling it.
      state.streaming.canCancel = false;
      state.streaming.rolledOver = true;
      state.chatAbort?.abort();
      return;
    }
    state.streaming.runId = evt.runId;
    state.streaming.canCancel = state.streaming.own && state.activeSession.targetedStop;
    setChatStreamingUI(true);
  }
  if (['done', 'error', 'queued', 'idle'].includes(evt.type)) {
    state.streaming.terminal = true;
    state.streaming.canCancel = false;
    if ((evt.type === 'done' || evt.type === 'error') && evt.runId &&
        stopRequests.get(composerKey)?.runId === evt.runId) {
      stopRequests.delete(composerKey);
    }
    setChatStreamingUI(true);
  }
  if (evt.type === 'thought') { state.streaming.thought += evt.text || ''; setChatStreamingUI(true, '思考中...'); }
  else if (evt.type === 'delta') { state.streaming.text += evt.text || ''; setChatStreamingUI(true, '输出中...'); }
  else if (evt.type === 'tool') {
    state.streaming.toolSteps.push({ toolName: evt.toolName || 'tool', summary: evt.text || '' });
    setChatStreamingUI(true, `工具: ${evt.toolName || 'running'}`);
  } else if (evt.type === 'status') { state.streaming.status = evt.text || ''; setChatStreamingUI(true, evt.text || '执行中...'); }
  else if (evt.type === 'queued') { toast(evt.text || '已加入电脑端队列'); }
  else if (evt.type === 'error') { toast(evt.text || '执行出错'); }
  renderChatMessages($('chatMessages'), state.activeSession?.messages || [], state.streaming);
  scrollChatBottom();
}

async function attachActiveStream(sessionId, retry = true) {
  const h = activeHost();
  if (!h) return;
  if (state.chatAbort) state.chatAbort.abort();
  const ac = new AbortController();
  state.chatAbort = ac;
  const stopRequested = stopRequests.get(composerKey)?.runId === state.activeSession.runId;
  state.streaming = { thought: '', text: '', toolSteps: [], status: '正在同步实时输出...',
    runId: state.activeSession.runId, stopRequested, canCancel: state.activeSession.canCancel };
  setChatStreamingUI(true, '实时同步中...');
  let interrupted = false;
  try { await BridgeApi.attachStream(h, sessionId, streamHandler(ac), ac.signal); }
  catch { interrupted = !ac.signal.aborted; }
  if (state.chatAbort !== ac) return;
  const finished = { runId: state.streaming?.runId, retry: retry && (interrupted || state.streaming?.rolledOver) };
  state.chatAbort = null;
  state.streaming = null;
  setChatStreamingUI(false);
  await reloadActiveSession(finished);
}

async function stopActiveRun() {
  const h = activeHost(), s = state.activeSession, stream = state.streaming, ac = state.chatAbort;
  if (!h || !canSend(s) || !stream?.runId || !stream.canCancel || stream.stopping || !ac || composerKey !== chatKey(h, s)) return;
  const runId = stream.runId;
  const key = composerKey;
  if (stopRequests.get(key)?.runId === runId) return;
  const stop = {runId};
  stopRequests.set(key, stop);
  stream.stopping = true;
  setChatStreamingUI(true, '正在请求停止…');
  try {
    const result = await BridgeApi.cancelSession(h, s.id, runId);
    if (stopRequests.get(key) !== stop) return;
    if (result?.cancelled !== true) throw new Error('停止未确认，请核对电脑端任务状态');
    if (state.streaming !== stream || stream.runId !== runId) return;
    // The host accepted a targeted stop. Keep listening for the actual
    // outcome, including an interruption that could not be confirmed.
    stream.stopRequested = true;
    stream.canCancel = false;
    setChatStreamingUI(true, '已请求停止，等待任务结果…');
  } catch (err) {
    if (stopRequests.get(key) !== stop || stop.unconfirmed) return;
    stopRequests.delete(key);
    if (composerKey === key && state.streaming?.runId === runId) {
      state.streaming.stopRequested = false;
      toast(err.message || '停止未确认，请核对电脑端任务状态');
      setChatStreamingUI(true, '停止未确认，继续同步');
    }
  } finally {
    stream.stopping = false;
    if (state.streaming === stream) $('btnChatStop').disabled = false;
  }
}

async function sendChatPrompt(e) {
  e.preventDefault();
  const h = activeHost();
  const sess = state.activeSession;
  const draft = captureDraft();
  const prompt = draft.text.trim();
  if (!h || !canSend(sess) || !prompt || state.streaming || $('chatInput').disabled || composerKey !== chatKey(h, sess)) return;
  drafts.delete(composerKey);
  detailRequest?.abort();
  $('chatInput').value = '';
  chatOnlyDraft = false;
  $('chatInput').style.height = 'auto';
  sess.messages = [...(sess.messages || []), { role: 'user', content: prompt }];
  state.streaming = { thought: '', text: '', toolSteps: [], status: '已加密发送，等待智能体响应...',
    own: true, runId: '', canCancel: false };
  renderChatMessages($('chatMessages'), sess.messages, state.streaming);
  scrollChatBottom();
  if (state.chatAbort) state.chatAbort.abort();
  const ac = new AbortController();
  state.chatAbort = ac;
  setChatStreamingUI(true, '思考中...');
  const key = composerKey;
  draft.signal = ac.signal;
  retainDraft(key, draft);
  const onEvent = streamHandler(ac);
  try {
    await BridgeApi.sendMessageStream(h, sess.id, {
      prompt,
      expectedTarget: {
        providerId: sess.providerId, workdir: sess.workdir || '', originForm: sess.originForm || '',
        canonicalSessionId: sess.canonicalSessionId || sess.id, projectAccess: draft.chatOnly ? 'chat' : 'control',
      },
      model: $('chatModel').value || '',
      reasoningEffort: $('chatEffort').style.display !== 'none' ? $('chatEffort').value : '',
    }, evt => {
      if (evt.type !== 'error' || evt.runId) discardDraft(key, draft);
      onEvent(evt);
    }, ac.signal);
  } catch (err) {
    if (!ac.signal.aborted && state.chatAbort === ac) toast(err.message || '发送失败');
  } finally {
    // A late completion can only settle its own copy, never re-create one
    // cleared on revocation or write into a newer composer.
    if (retainedDrafts.get(key)?.has(draft)) {
      draft.signal = null;
      if (state.chatAbort === ac && canSend(state.activeSession) && !$('chatInput').value) {
        discardDraft(key, draft);
        restoreDraft(draft);
      }
      if (key === composerKey && canSend(state.activeSession)) {
        showRecovery();
        toast('发送未确认，草稿已保留。重发前请先核对会话');
      }
    }
    if (state.chatAbort !== ac) return;
    const finished = { runId: state.streaming?.runId, retry: !ac.signal.aborted };
    state.chatAbort = null;
    state.streaming = null;
    setChatStreamingUI(false);
    await reloadActiveSession(finished);
    refreshSessions(true);
  }
}

let gitRequest = 0;
function clearGitModal() {
  ++gitRequest;
  closeModal('diffModal');
  $('diffBody').replaceChildren();
}

async function openGitModal() {
  const h = activeHost();
  const sess = state.activeSession;
  if (!h || !canControl(sess)) return;
  const request = ++gitRequest;
  $('diffTitle').textContent = 'Git 变更';
  $('diffBody').innerHTML = '<div class="muted">正在读取工作区变更...</div>';
  openModal('diffModal');
  try {
    const res = await BridgeApi.gitStatus(h, sess.id);
    if (request !== gitRequest) return;
    if (res.isGitRepo && (!res.workdir || projectDirKey(res) !== projectDirKey(sess))) {
      throw Error('项目已变化，请重新打开会话');
    }
    renderGitStatus($('diffBody'), res);
  } catch (err) {
    if (request !== gitRequest) return;
    $('diffBody').innerHTML = `<div class="callout">${escHtml(err.message || '读取失败')}</div>`;
  }
}

function stopQrCamera() {
  state.qrEpoch++;
  const video = $('qrVideo');
  video.pause();
  video.srcObject = null;
  clearInterval(state.qrTimer);
  state.qrTimer = null;
  if (state.qrStream) {
    state.qrStream.getTracks().forEach((t) => t.stop());
    state.qrStream = null;
  }
  $('qrCamWrap').style.display = 'none';
}

async function buildQrDecoder(maxEdge = 1024) {
  if ('BarcodeDetector' in window && typeof window.BarcodeDetector.getSupportedFormats === 'function') {
    try {
      const fmts = await window.BarcodeDetector.getSupportedFormats();
      if (Array.isArray(fmts) && fmts.includes('qr_code')) {
        const det = new window.BarcodeDetector({ formats: ['qr_code'] });
        return async (src, canvas, ctx) => {
          const codes = await det.detect(src);
          return codes.find((c) => c.rawValue)?.rawValue || '';
        };
      }
    } catch {}
  }
  const scanCrop = (canvas, ctx, src, sx, sy, sw, sh, tw, th) => {
    canvas.width = tw; canvas.height = th;
    ctx.drawImage(src, sx, sy, sw, sh, 0, 0, tw, th);
    const img = ctx.getImageData(0, 0, tw, th);
    return window.jsQR(img.data, tw, th, { inversionAttempts: 'attemptBoth' })?.data || '';
  };
  return async (src, canvas, ctx) => {
    if (typeof window.jsQR !== 'function') return '';
    const sw = src.videoWidth || src.naturalWidth || src.width || 0;
    const sh = src.videoHeight || src.naturalHeight || src.height || 0;
    if (!sw || !sh) return '';
    const scale = Math.min(1, maxEdge / Math.max(sw, sh));
    const w = Math.max(1, Math.round(sw * scale)), h = Math.max(1, Math.round(sh * scale));
    const full = scanCrop(canvas, ctx, src, 0, 0, sw, sh, w, h);
    if (full) return full;
    const cw = Math.round(sw * 0.65), ch = Math.round(sh * 0.65);
    const cx = Math.round((sw - cw) / 2), cy = Math.round((sh - ch) / 2);
    const scale2 = Math.min(1, maxEdge / Math.max(cw, ch));
    return scanCrop(canvas, ctx, src, cx, cy, cw, ch, Math.max(1, Math.round(cw * scale2)), Math.max(1, Math.round(ch * scale2)));
  };
}

function handleScannedQr(raw) {
  const uri = extractPairUri(raw);
  if (!uri || !/^meshdesk-pair:\/\//i.test(uri)) return false;
  $('pairUri').value = uri;
  stopQrCamera();
  showQrHint('');
  toast('已识别二维码，正在建立加密配对...');
  onDoPair();
  return true;
}

async function startQrCamera() {
  stopQrCamera();
  const epoch = state.qrEpoch;
  showQrHint('');
  if (!window.isSecureContext || !navigator.mediaDevices?.getUserMedia) {
    showQrHint('当前浏览器环境不支持网页相机调用，请点击「拍照 / 相册识图」或直接粘贴配对链接。');
    return;
  }
  try {
    let stream;
    try {
      stream = await navigator.mediaDevices.getUserMedia({ video: { facingMode: { ideal: 'environment' }, width: { ideal: 1280 } }, audio: false });
    } catch (e) {
      if (epoch !== state.qrEpoch) return;
      if (e?.name === 'OverconstrainedError' || e?.name === 'ConstraintNotSatisfiedError') {
        stream = await navigator.mediaDevices.getUserMedia({ video: true, audio: false });
      } else throw e;
    }
    if (epoch !== state.qrEpoch) {
      stream.getTracks().forEach(track => track.stop());
      return;
    }
    state.qrStream = stream;
    const vid = $('qrVideo');
    vid.muted = true; vid.playsInline = true; vid.setAttribute('playsinline', '');
    $('qrCamWrap').style.display = 'flex';
    vid.srcObject = stream;
    $('qrCamWrap').scrollIntoView({ block: 'nearest' });
    await vid.play();
    if (epoch !== state.qrEpoch) return;
    const decode = await buildQrDecoder();
    if (epoch !== state.qrEpoch) return;
    const canvas = document.createElement('canvas');
    const ctx = canvas.getContext('2d', { willReadFrequently: true });
    let decoding = false;
    state.qrTimer = setInterval(async () => {
      if (decoding || vid.readyState < 2 || epoch !== state.qrEpoch) return;
      decoding = true;
      try {
        const result = await decode(vid, canvas, ctx);
        if (epoch === state.qrEpoch) handleScannedQr(result);
      } catch {
        // A frame can disappear during rotation or camera shutdown.
      } finally {
        decoding = false;
      }
    }, 260);
  } catch (err) {
    if (epoch !== state.qrEpoch) return;
    stopQrCamera();
    const name = err?.name || '';
    if (name === 'NotAllowedError' || name === 'PermissionDeniedError') {
      showQrHint('未授予相机权限：请在浏览器地址栏或系统设置中允许访问相机，或使用下方「拍照 / 相册识图」。');
    } else if (name === 'NotFoundError' || name === 'DevicesNotFoundError') {
      showQrHint('未检测到可用摄像头，请使用「拍照 / 相册识图」或直接粘贴配对链接。');
    } else if (name === 'NotReadableError' || name === 'TrackStartError') {
      showQrHint('相机正被其他应用占用，请关闭占用后重试，或点击「拍照 / 相册识图」。');
    } else {
      showQrHint('无法在当前浏览器直接预览相机（若在微信/小红书内打开，请改用系统浏览器或点「拍照 / 相册识图」）。');
    }
  }
}

async function decodeQrImageFile(file) {
  if (!file) return;
  showQrHint('');
  const url = URL.createObjectURL(file);
  try {
    const img = new Image();
    await new Promise((res, rej) => { img.onload = res; img.onerror = rej; img.src = url; });
    const decode = await buildQrDecoder(1600);
    const canvas = document.createElement('canvas');
    const ctx = canvas.getContext('2d', { willReadFrequently: true });
    const val = await decode(img, canvas, ctx);
    if (!handleScannedQr(val)) showQrHint('未在图片中识别到有效的 meshdesk-pair:// 配对二维码，请重试。');
  } catch { showQrHint('图片解析失败，请直接粘贴配对链接。'); }
  finally { URL.revokeObjectURL(url); }
}

function openScanFlow() {
  openModal('pairModal');
  startQrCamera();
}

function appendTermLog(hostId, chunk) {
  const prev = state.termLogs[hostId] ?? 'E2EE 加密穿透终端已就绪。';
  let next = prev + chunk;
  if (next.length > 65536) next = next.slice(-65536);
  state.termLogs[hostId] = next;
  if (state.termHostId === hostId) {
    const out = $('termOut');
    out.textContent = next;
    out.scrollTop = out.scrollHeight;
  }
}

function openTermHost(hostId) {
  const h = state.hosts.find((x) => x.id === hostId);
  if (!h) return;
  if (state.termHostId && state.termHostId !== hostId && state.termAbort) {
    const prevHost = state.hosts.find((x) => x.id === state.termHostId);
    state.termAbort.abort();
    if (prevHost && state.termRunId) BridgeApi.terminalCancel(prevHost, state.termRunId).catch(() => {});
  }
  state.termHostId = h.id;
  $('termTitle').textContent = `${h.name || '主机'} · Shell`;
  const cwd = state.termCwds[h.id] || '';
  $('termCwd').value = cwd;
  $('termCwdLabel').textContent = cwd || '~';
  const out = $('termOut');
  out.textContent = state.termLogs[h.id] ?? 'E2EE 加密穿透终端已就绪。';
  out.scrollTop = out.scrollHeight;
  $('termView').classList.add('open');
}

async function execTermCommand(cmd) {
  const targetId = state.termHostId || state.activeHostId;
  const h = state.hosts.find((x) => x.id === targetId) || activeHost();
  if (!h) { toast('请先配对并连接电脑主机'); return; }
  if (cmd === 'clear') {
    state.termLogs[h.id] = '';
    if (state.termHostId === h.id) $('termOut').textContent = '';
    return;
  }
  if (state.termAbort) {
    state.termAbort.abort();
    if (state.termRunId) BridgeApi.terminalCancel(h, state.termRunId).catch(() => {});
  }
  appendTermLog(h.id, `\n$ ${cmd}\n`);
  const ac = new AbortController();
  state.termAbort = ac;
  state.termRunId = 'tr_' + randomHex(6);
  $('btnTermRun').textContent = '运行中';
  try {
    await BridgeApi.terminalExec(h, state.termCwds[h.id] || '', cmd, state.termRunId, (evt) => {
      if (evt.type === 'cwd' && evt.cwd) {
        state.termCwds[h.id] = evt.cwd;
        if (state.termHostId === h.id) { $('termCwd').value = evt.cwd; $('termCwdLabel').textContent = evt.cwd; }
      }
      if (evt.type === 'stdout' || evt.type === 'stderr' || evt.type === 'error') appendTermLog(h.id, evt.text || '');
      else if (evt.type === 'exit' && evt.code) appendTermLog(h.id, `\n[exit ${evt.code}]\n`);
    }, ac.signal);
  } catch (err) {
    if (!ac.signal.aborted) appendTermLog(h.id, `\n[error] ${err.message}\n`);
  } finally {
    if (state.termAbort === ac) {
      $('btnTermRun').textContent = '运行';
      state.termAbort = null;
      state.termRunId = '';
    }
  }
}

function switchTab(tab) {
  const idx = TAB_INDEX[tab] ?? 0;
  document.querySelectorAll('.tab-pane').forEach((el) => el.classList.toggle('active', el.id === `tab-${tab}`));
  document.querySelectorAll('.dock-btn').forEach((b) => b.classList.toggle('active', b.dataset.tab === tab));
  $('dockSlider').style.transform = `translateX(${idx * 100}%)`;
  if (tab === 'settings') acct.refresh(false);
}

function applyThemeUI(t) {
  setTheme(t);
  document.querySelectorAll('#themeSeg .seg-btn').forEach((b) => b.classList.toggle('active', b.dataset.theme === t));
}

function bindEvents() {
  document.querySelectorAll('.dock-btn').forEach((b) => b.addEventListener('click', () => switchTab(b.dataset.tab)));
  document.querySelectorAll('[data-close]').forEach((b) => b.addEventListener('click', () => closeModal(b.dataset.close)));
  $('btnScanOrb').addEventListener('click', openScanFlow);
  $('btnRefresh').addEventListener('click', () => refreshAll());
  $('btnAddHost').addEventListener('click', () => openModal('pairModal'));
  $('btnNewSess').addEventListener('click', () => openNewSession());
  $('nsProject').addEventListener('change', () => { $('nsDir').value = $('nsProject').value; });
  $('nsDir').addEventListener('input', () => { $('nsProject').value = $('nsDir').value; });
  $('nsProv').addEventListener('change', syncNewSessionModels);
  $('sessSearch').addEventListener('input', (e) => {
    $('btnClearSearch').style.display = e.target.value ? 'inline-flex' : 'none';
    renderSessionsList();
  });
  $('btnClearSearch').addEventListener('click', () => {
    $('sessSearch').value = '';
    $('btnClearSearch').style.display = 'none';
    renderSessionsList();
  });
  $('provFilterBtn').addEventListener('click', () => {
    renderProviderPicker($('provFilterBtn'), $('provPickerList'), state.providers, state.sessions, state.provFilter);
    openModal('provPickerModal');
  });
  document.querySelectorAll('.modal').forEach((m) => m.addEventListener('click', (e) => {
    if (e.target === m) closeModal(m.id);
  }));
  document.querySelectorAll('#viewSeg .seg-btn').forEach((b) => b.addEventListener('click', () => {
    state.viewMode = b.dataset.view;
    document.querySelectorAll('#viewSeg .seg-btn').forEach((x) => x.classList.toggle('active', x === b));
    renderSessionsList();
  }));
  document.querySelectorAll('#themeSeg .seg-btn').forEach((b) => b.addEventListener('click', () => applyThemeUI(b.dataset.theme)));
  $('btnPasteUri').addEventListener('click', async () => {
    try { $('pairUri').value = await navigator.clipboard.readText(); toast('已粘贴配对链接'); }
    catch { toast('请长按输入框手动粘贴'); }
  });
  $('btnScanQr').addEventListener('click', startQrCamera);
  $('btnPickQrImg').addEventListener('click', () => $('qrFileInput').click());
  $('qrFileInput').addEventListener('change', (e) => {
    const f = e.target.files?.[0];
    e.target.value = '';
    if (f) decodeQrImageFile(f);
  });
  $('btnStopQr').addEventListener('click', stopQrCamera);
  $('btnDoPair').addEventListener('click', onDoPair);
  $('btnDoNewSess').addEventListener('click', onDoNewSess);
  $('btnChatBack').addEventListener('click', () => {
    leaveChat();
  });
  $('btnChatRefresh').addEventListener('click', () => reloadActiveSession());
  $('ackStopWarning').addEventListener('click', () => {
    if (stopRequests.get(composerKey)?.unconfirmed) stopRequests.delete(composerKey);
    $('ackStopWarning').hidden = true;
  });
  $('btnChatGit').addEventListener('click', openGitModal);
  $('chatModel').addEventListener('change', updateChatEffortOptions);
  $('chatForm').addEventListener('submit', sendChatPrompt);
  $('chatInput').addEventListener('input', (e) => {
    chatOnlyDraft = !!e.target.value && (chatOnlyDraft || state.activeSession?.projectAccess !== 'control');
    e.target.style.height = 'auto';
    e.target.style.height = Math.min(120, e.target.scrollHeight) + 'px';
  });
  $('btnChatStop').addEventListener('click', stopActiveRun);
  $('chatQueue').addEventListener('click', removeQueued);
  $('recoverPrompt').addEventListener('click', () => {
    const draft = recoverableDraft();
    if (!draft || !canSend(state.activeSession)) return;
    const input = $('chatInput');
    if (input.value) retainDraft(composerKey, captureDraft());
    discardDraft(composerKey, draft);
    restoreDraft(draft);
    input.focus();
    showRecovery();
  });
  $('btnTermBack').addEventListener('click', () => $('termView').classList.remove('open'));
  $('btnTermClear').addEventListener('click', () => {
    if (state.termHostId) state.termLogs[state.termHostId] = '';
    $('termOut').textContent = '';
  });
  $('termForm').addEventListener('submit', (e) => { e.preventDefault(); const c = $('termCmd').value.trim(); if (c) { $('termCmd').value = ''; execTermCommand(c); } });
  document.querySelectorAll('[data-term-cmd]').forEach((b) => b.addEventListener('click', () => execTermCommand(b.dataset.termCmd)));
  $('btnClearLocal').addEventListener('click', () => {
    if (confirm('确定清除本机所有已保存的主机配对密钥吗？')) { localStorage.clear(); location.reload(); }
  });
  acct.bind();
  document.body.addEventListener('click', onDelegatedClick);
}

async function onDoPair() {
  const btn = $('btnDoPair');
  btn.disabled = true;
  showQrHint('');
  try {
    const host = await pairHost($('pairUri').value, $('pairName').value);
    state.hosts = upsertHost(host);
    if (state.account.user) void acct.refresh(true);
    switchActiveHost(host.id);
    $('pairUri').value = '';
    $('pairName').value = '';
    closeModal('pairModal');
    toast(`已配对 ${host.name}`);
    acct.renderCard();
    switchTab('sessions');
    await refreshAll();
    startEventsLoop();
  } catch (err) {
    const msg = err.message || '配对失败';
    showQrHint(msg);
    toast(msg);
  } finally {
    btn.disabled = false;
  }
}

let newSessionTarget = null;

function openNewSession(dir = '', provider = '') {
  const h = activeHost();
  if (!h) return;
  const dirs = new Set(state.sessions.filter(canSend).map(s => s.workdir).filter(d => d?.trim()));
  for (const p of state.projects) {
    if (!p.dir?.trim()) continue;
    if (['chat', 'control'].includes(p.access)) dirs.add(p.dir);
    else dirs.delete(p.dir);
  }
  if (dir && !dirs.has(dir)) return toast('项目权限已变化，请刷新后重试');
  newSessionTarget = { hostId: h.id, dir };
  const chosen = dir || (dirs.size === 1 ? [...dirs][0] : '');
  $('nsProject').replaceChildren(new Option('选择项目或输入完整路径', ''),
    ...[...dirs].map(d => new Option(d, d)));
  $('nsProject').value = chosen;
  $('nsProjectField').hidden = !!dir || !dirs.size;
  $('nsDir').value = chosen;
  $('nsDir').readOnly = !!dir;
  $('nsTitle').value = '';
  if (provider && [...$('nsProv').options].some(o => o.value === provider)) {
    $('nsProv').value = provider;
    syncNewSessionModels();
  }
  openModal('newSessModal');
}

async function onDoNewSess() {
  const h = activeHost();
  const target = newSessionTarget;
  if (!h || !target || target.hostId !== h.id) return;
  const workdir = target.dir || $('nsDir').value.trim();
  if (!workdir) return toast('请选择项目或填写完整目录');
  if (!$('nsProv').value) return toast('当前没有可用的智能体，请刷新后重试');
  const version = chatVersion;
  const btn = $('btnDoNewSess');
  btn.disabled = true;
  try {
    const res = await BridgeApi.createSession(h, {
      providerId: $('nsProv').value, model: $('nsModel').value || '',
      workdir, title: $('nsTitle').value.trim(),
    });
    if (version !== chatVersion || target !== newSessionTarget) return;
    closeModal('newSessModal');
    $('nsTitle').value = '';
    await refreshSessions(true);
    if (version === chatVersion && res.session?.id) openChat(res.session.id);
  } catch (err) {
    if (target === newSessionTarget) toast(err.message || '创建会话失败');
  } finally {
    btn.disabled = false;
  }
}

async function onDelegatedClick(e) {
  const copyCode = e.target.closest('[data-copy-code]');
  if (copyCode) { await navigator.clipboard.writeText(decodeURIComponent(copyCode.dataset.copyCode)).catch(() => {}); toast('已复制代码'); return; }
  const copyMsg = e.target.closest('[data-copy-text]');
  if (copyMsg) { await navigator.clipboard.writeText(decodeURIComponent(copyMsg.dataset.copyText)).catch(() => {}); toast('已复制'); return; }
  const el = e.target.closest('[data-action]');
  if (!el) return;
  const act = el.dataset.action;
  const id = el.dataset.id;
  const h = activeHost();
  if (act === 'open-scan') openScanFlow();
  else if (act === 'open-pair') openModal('pairModal');
  else if (act === 'open-account-login') acct.openLogin('login');
  else if (act === 'account-refresh') { await acct.refresh(true); toast('已刷新账号与权益状态'); }
  else if (act === 'account-logout') await acct.logout();
  else if (act === 'redeem-code') await acct.redeem();
  else if (act === 'open-vault') acct.openVault(el.dataset.mode || 'unlock');
  else if (act === 'open-new-sess') openNewSession();
  else if (act === 'locked-sess') toast('请在电脑端调整此项目的权限后刷新');
  else if (act === 'new-in-proj') {
    e.stopPropagation();
    if (el.dataset.dir?.trim()) openNewSession(el.dataset.dir, el.dataset.prov);
  } else if (act === 'pick-prov') {
    state.provFilter = id || 'all';
    closeModal('provPickerModal');
    renderSessionsList();
  } else if (act === 'toggle-prov') {
    const prov = el.dataset.prov;
    if (state.collapsedProvs.has(prov)) state.collapsedProvs.delete(prov); else state.collapsedProvs.add(prov);
    renderSessionsList();
  } else if (act === 'open-sess') openChat(id);
  else if (act === 'open-term-host') openTermHost(id);
  else if (act === 'toggle-proj') {
    const p = el.dataset.proj;
    if (state.expandedProjs.has(p)) state.expandedProjs.delete(p); else state.expandedProjs.add(p);
    renderSessionsList();
  } else if (act === 'connect-host' || act === 'use-host') {
    if (id !== state.activeHostId) {
      switchActiveHost(id);
      await refreshAll();
      startEventsLoop();
    }
    if (act === 'connect-host') switchTab('sessions');
  } else if (act === 'ping-host') {
    e.stopPropagation();
    const target = state.hosts.find((x) => x.id === id);
    if (target) await pingHost(target);
  } else if (act === 'del-host') {
    e.stopPropagation();
    delete state.statuses[id];
    delete state.termLogs[id];
    delete state.termCwds[id];
    if (state.termHostId === id) {
      if (state.termAbort) state.termAbort.abort();
      state.termHostId = '';
      $('termView').classList.remove('open');
    }
    const wasActive = state.activeHostId === id;
    if (wasActive) leaveChat(false);
    clearHostDrafts(id);
    state.hosts = removeHost(id);
    const nextId = getActiveHostId();
    if (wasActive || nextId !== state.activeHostId) {
      switchActiveHost(nextId);
      startEventsLoop();
    }
    await refreshAll();
    acct.renderCard();
  } else if ((act === 'approve-yes' || act === 'approve-no') && h) {
    const epoch = state.hostEpoch;
    const banner = $('approvalBanner');
    const buttons = banner.querySelectorAll('button');
    buttons.forEach((b) => { b.disabled = true; });
    try {
      const result = await BridgeApi.decideApproval(h, id, act === 'approve-yes');
      if (result.ok && epoch === state.hostEpoch) {
        ++approvalRequest;
        if (banner.contains(el)) renderApprovals(banner, []);
      }
    } catch (err) {
      if (epoch === state.hostEpoch) toast(err.message || '审批提交失败，请刷新重试');
    } finally {
      buttons.forEach((b) => { b.disabled = false; });
      if (epoch === state.hostEpoch) await refreshApprovals();
    }
  } else if (act === 'open-diff-file' && h && canControl(state.activeSession) && $('diffBody').contains(el)) {
    const request = ++gitRequest;
    const area = $('diffCodeArea'); area.innerHTML = '<div class="muted">加载差异中...</div>';
    try {
      const res = await BridgeApi.gitDiff(h, state.activeSession.id, el.dataset.path, el.dataset.untracked === '1', el.dataset.version);
      if (request !== gitRequest) return;
      area.innerHTML = `<pre class="diff-pre">${renderDiffLines(res.diff || '(无差异内容)')}</pre>`;
    } catch (err) { if (request === gitRequest) area.innerHTML = `<div class="callout">${escHtml(err.message || '读取 Diff 失败')}</div>`; }
  }
}

// Safari can move and shrink the visual viewport independently of the
// layout viewport when the keyboard or browser chrome appears.
function trackVisibleViewport() {
  const viewport = window.visualViewport;
  if (!viewport) return;
  const style = document.documentElement.style;
  let frame;
  const update = () => {
    frame = null;
    if (viewport.height <= 0 || Math.abs(viewport.scale - 1) > 0.01) return;
    style.setProperty('--visible-height', Math.floor(viewport.height) + 'px');
    style.setProperty('--view-top', Math.max(0, Math.round(viewport.offsetTop)) + 'px');
  };
  const schedule = () => { frame ??= requestAnimationFrame(update); };
  viewport.addEventListener('resize', schedule);
  viewport.addEventListener('scroll', schedule);
  window.addEventListener('resize', schedule);
  window.addEventListener('pageshow', schedule);
  update();
}

async function boot() {
  trackVisibleViewport();
  applyThemeUI(getTheme());
  if ('serviceWorker' in navigator && location.protocol === 'https:') {
    navigator.serviceWorker.register('/sw.js').catch(() => {});
  }
  state.hosts = loadHosts();
  state.activeHostId = getActiveHostId() || state.hosts[0]?.id || '';
  if (state.activeHostId) setActiveHostId(state.activeHostId);
  bindEvents();
  window.addEventListener('pagehide', stopQrCamera);
  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState !== 'visible') return;
    const now = Date.now();
    if (now - state.lastVisibleAt < 2000) return;
    state.lastVisibleAt = now;
    if (!activeHost()) return;
    refreshAll();
    startEventsLoop();
    if ($('chatView').classList.contains('open') && !state.streaming) {
      reloadActiveSession();
    }
  });
  switchTab(state.hosts.length ? 'sessions' : 'hosts');
  const hashPair = extractPairUri(location.href);
  if (hashPair && /^meshdesk-pair:\/\//i.test(hashPair)) {
    history.replaceState(null, '', location.pathname + location.search);
    openModal('pairModal');
    $('pairUri').value = hashPair;
  }
  await refreshAll();
  initA2HS();
  acct.refresh();
  if (activeHost()) startEventsLoop();
}

function initA2HS() {
  const banner = $('a2hsBanner');
  const titleEl = $('a2hsTitle');
  const descEl = $('a2hsDesc');
  const btnInst = $('btnA2hsInstall');
  const btnClose = $('btnA2hsClose');
  const setStatus = $('a2hsSetStatus');
  const btnSetInst = $('btnA2hsSetInstall');
  const pcBar = $('pcSwitchBar');
  const ua = navigator.userAgent || '';
  const isIOS = /iphone|ipad|ipod/i.test(ua);
  const isMobile = isIOS || /android|mobile|harmonyos|micromessenger/i.test(ua) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1) || window.innerWidth <= 820;
  const isStandalone = window.matchMedia?.('(display-mode: standalone)')?.matches || window.navigator.standalone === true;
  if (pcBar) pcBar.style.display = (!isStandalone && !isMobile && window.innerWidth > 820) ? 'flex' : 'none';
  if (!banner) return;

  const DISMISS_KEY = 'meshdesk_a2hs_dismissed_at';
  const SEVEN_DAYS = 7 * 24 * 60 * 60 * 1000;
  let deferredPrompt = null;

  const isDismissed = () => {
    const ts = Number(localStorage.getItem(DISMISS_KEY) || 0);
    return ts > 0 && Date.now() - ts < SEVEN_DAYS;
  };
  const hideBanner = () => { banner.style.display = 'none'; };
  const syncBanner = () => {
    if (isStandalone || !isMobile) { hideBanner(); return; }
    if (isStandalone) return;
    if (isIOS) {
      titleEl.textContent = '添加到主屏幕，下次免开官网';
      descEl.textContent = '点击 Safari 底部「共享」→「添加到主屏幕」';
      btnInst.style.display = 'none';
      if (setStatus) setStatus.textContent = 'Safari 共享 → 添加到主屏幕';
    } else if (deferredPrompt) {
      titleEl.textContent = '添加到手机桌面，一键直达';
      descEl.textContent = '像原生 App 一样全屏运行，无需再打开官网';
      btnInst.style.display = 'inline-flex';
      if (btnSetInst) btnSetInst.style.display = 'inline-flex';
      if (setStatus) setStatus.textContent = '可一键安装到桌面';
    } else {
      titleEl.textContent = '添加到手机桌面，一键直达';
      descEl.textContent = '打开浏览器右上角菜单 →「添加到主屏幕」';
      btnInst.style.display = 'none';
      if (setStatus) setStatus.textContent = '浏览器菜单 → 添加到主屏幕';
    }
    banner.style.display = isDismissed() ? 'none' : 'flex';
  };

  if (isStandalone) {
    hideBanner();
    if (setStatus) setStatus.textContent = '已添加到主屏幕';
    if (btnSetInst) btnSetInst.style.display = 'none';
    return;
  }

  const triggerInstall = async () => {
    if (!deferredPrompt) return;
    deferredPrompt.prompt();
    const res = await deferredPrompt.userChoice.catch(() => null);
    deferredPrompt = null;
    if (res?.outcome === 'accepted') {
      hideBanner();
      if (btnSetInst) btnSetInst.style.display = 'none';
      if (setStatus) setStatus.textContent = '已添加到主屏幕';
      toast('已添加到主屏幕');
    } else {
      syncBanner();
    }
  };

  window.addEventListener('beforeinstallprompt', (e) => {
    e.preventDefault();
    deferredPrompt = e;
    syncBanner();
  });
  window.addEventListener('appinstalled', () => {
    deferredPrompt = null;
    hideBanner();
    if (btnSetInst) btnSetInst.style.display = 'none';
    if (setStatus) setStatus.textContent = '已添加到主屏幕';
    toast('已添加到主屏幕');
  });
  btnClose?.addEventListener('click', () => {
    localStorage.setItem(DISMISS_KEY, String(Date.now()));
    hideBanner();
  });
  btnInst?.addEventListener('click', triggerInstall);
  btnSetInst?.addEventListener('click', triggerInstall);
  syncBanner();
}

boot();
