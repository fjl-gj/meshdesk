let _wxRequest = 0;
let _wxBusy = false;
let _wxPollTimer = null;
let _wxCountdownTimer = null;
let _wxQrExpiresMs = 0;
let _wxQrURL = '';
let _wxPollFails = 0;

function wxQrImageURL() {
  const tok = window.__meshdeskLocalToken
    ? '&token=' + encodeURIComponent(window.__meshdeskLocalToken)
    : '';
  return '/local/weixin/qr.png?t=' + Date.now() + tok;
}

function stopWeixinTimers() {
  if (_wxPollTimer) { clearInterval(_wxPollTimer); _wxPollTimer = null; }
  if (_wxCountdownTimer) { clearInterval(_wxCountdownTimer); _wxCountdownTimer = null; }
}

function updateWeixinCountdown() {
  const el = document.getElementById('wxQrCountdown');
  if (!el) return;
  const rem = Math.max(0, Math.ceil((_wxQrExpiresMs - Date.now()) / 1000));
  if (rem <= 0) {
    el.textContent = '二维码已过期，请点击「刷新二维码」';
    return;
  }
  el.textContent = `请在 ${rem} 秒内使用手机微信扫码并点确认`;
}

function renderWeixinStatus(st) {
  const dot = document.getElementById('wxDotIcon');
  const badge = document.getElementById('wxStatusBadge');
  const meta = document.getElementById('wxMetaText');
  const qrWrap = document.getElementById('wxQrWrap');
  const btnBind = document.getElementById('btnWxBind');
  const btnDis = document.getElementById('btnWxDisconnect');
  if (!badge || !meta) return;

  const state = (st && st.state) || 'idle';
  if (state === 'connected' && st.connected) {
    _wxQrURL = '';
    document.getElementById('wxQrImg')?.removeAttribute('src');
    stopWeixinTimers();
    if (dot) dot.className = 'wx-dot-icon ok';
    badge.className = 'wx-pill ok';
    badge.textContent = '● 已连接';
    const parts = [];
    if (st.ownerMasked) parts.push('绑定微信：' + st.ownerMasked);
    if (st.activeTitle) parts.push('当前锁定：' + (st.activeProvider || '') + ' · ' + st.activeTitle);
    else parts.push('发「列表」选择会话，发「全部进度」查看任务，发「帮助」查看指令');
    meta.textContent = parts.join(' ｜ ');
    if (qrWrap) qrWrap.style.display = 'none';
    if (btnBind) { btnBind.textContent = '重新扫码'; btnBind.style.display = ''; }
    if (btnDis) btnDis.style.display = '';
    return;
  }

  if (state === 'qr_waiting' || state === 'qr_scanned') {
    if (dot) dot.className = 'wx-dot-icon warn';
    badge.className = 'wx-pill warn';
    badge.textContent = state === 'qr_scanned' ? '● 已扫码，请在手机确认' : '● 等待微信扫码';
    meta.textContent = '手机微信扫描下方二维码确认后，聊天列表将出现专属 AI 对话框';
    if (qrWrap) qrWrap.style.display = 'flex';
    const qrImg = document.getElementById('wxQrImg');
    if(qrImg && _wxQrURL !== st.qrUrl) qrImg.src = wxQrImageURL();
    if (btnBind) { btnBind.textContent = '刷新二维码'; btnBind.style.display = ''; }
    if (btnDis) btnDis.style.display = 'none';
    _wxQrURL = (st && st.qrUrl) || '';
    const btnCopy = document.getElementById('btnWxCopyUrl');
    if (btnCopy) btnCopy.style.display = _wxQrURL ? '' : 'none';
    if (st.qrExpiresAt) {
      _wxQrExpiresMs = Date.parse(st.qrExpiresAt) || (Date.now() + 120000);
      updateWeixinCountdown();
      if (!_wxCountdownTimer) _wxCountdownTimer = setInterval(updateWeixinCountdown, 1000);
    }
    if (!_wxPollTimer) _wxPollTimer = setInterval(loadWeixinStatus, 2000);
    return;
  }

  stopWeixinTimers();
  if (dot) dot.className = 'wx-dot-icon';
  badge.className = 'wx-pill';
  badge.textContent = st && st.qrStatus === 'expired' ? '● 二维码已过期' : '● 未连接';
  meta.textContent = (st && st.lastError)
    ? ('上次异常：' + st.lastError)
    : '扫码连接后可查进度、发送任务和订阅项目通知';
  if (qrWrap) qrWrap.style.display = 'none';
  if (btnBind) { btnBind.textContent = '扫码连接微信'; btnBind.style.display = ''; }
  if (btnDis) btnDis.style.display = 'none';
  _wxQrURL = '';
  const btnCopy = document.getElementById('btnWxCopyUrl');
  if (btnCopy) btnCopy.style.display = 'none';
}

function copyWeixinQRUrl() {
  if (!_wxQrURL) return;
  if (navigator.clipboard && navigator.clipboard.writeText) {
    navigator.clipboard.writeText(_wxQrURL).then(() => {
      toast('已复制微信授权链接，可直接发给微信文件传输助手点开');
    }).catch(() => toast('复制失败，请手动重试', true));
  }
}

async function loadWeixinStatus() {
  if (_wxBusy) return;
  const request = ++_wxRequest;
  try {
    const r = await fetch('/local/weixin/status');
    if (!r.ok) return;
    _wxPollFails = 0;
    const state = await r.json();
    if(request === _wxRequest) renderWeixinStatus(state);
  } catch (_) {
    if(request !== _wxRequest) return;
    _wxPollFails++;
    if (_wxPollFails >= 2) {
      stopWeixinTimers();
      const dot = document.getElementById('wxDotIcon');
      const badge = document.getElementById('wxStatusBadge');
      const meta = document.getElementById('wxMetaText');
      if (dot) dot.className = 'wx-dot-icon';
      if (badge) { badge.className = 'wx-pill'; badge.textContent = '● 本地服务已断开'; }
      if (meta) meta.textContent = '请重新启动 MeshDesk Studio 后刷新页面再扫码连接';
    }
  }
}

async function startWeixinQR() {
  if (_wxBusy) return;
  _wxBusy = true;
  stopWeixinTimers();
  const request = ++_wxRequest;
  const btn = document.getElementById('btnWxBind');
  if (btn) btn.disabled = true;
  try {
    const r = await fetch('/local/weixin/qr', { method: 'POST' });
    const d = await r.json();
    if (request !== _wxRequest) return;
    if (!r.ok) {
      toast('获取微信二维码失败：' + (d.error || r.status), true);
      return;
    }

    renderWeixinStatus(d);
  } catch (e) {
    toast('请求微信二维码异常：' + e.message, true);
  } finally {
    _wxBusy = false;
    if (btn) btn.disabled = false;
    loadWeixinStatus();
  }
}

function disconnectWeixinBot() {
  if (_wxBusy) return;
  const run = async () => {
    if (_wxBusy) return;
    _wxBusy = true;
    stopWeixinTimers();
    const request = ++_wxRequest;
    const unbind = document.getElementById('btnWxDisconnect');
    const bind = document.getElementById('btnWxBind');
    if (unbind) { unbind.disabled = true; unbind.textContent = '正在解绑…'; }
    if (bind) bind.disabled = true;
    try {
      const r = await fetch('/local/weixin/disconnect', { method: 'POST' });
      const d = await r.json();
      if (request !== _wxRequest) return;
      if (!r.ok || d.connected !== false) throw new Error(d.error || '未确认解绑状态，请刷新后重试');
      renderWeixinStatus(d);
      toast('已断开并清除本机微信直连凭证');
    } catch (e) {
      toast('断开失败：' + e.message, true);
    } finally {
      if (unbind) { unbind.disabled = false; unbind.textContent = '断开解绑'; }
      if (bind) bind.disabled = false;
      _wxBusy = false;
      loadWeixinStatus();
    }
  };
  const desc = '将停止监听微信消息并清除本机保存的 ClawBot 凭证。已绑定的手机不受影响，后续可重新扫码连接。';
  if (typeof window.openStudioConfirm === 'function') {
    window.openStudioConfirm({
      title: '断开微信直连', desc, okText: '确认解绑', danger: true, onConfirm: run,
    });
  } else if (window.confirm(desc)) {
    run();
  }
}
