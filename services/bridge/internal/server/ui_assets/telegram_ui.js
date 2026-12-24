(() => {
  const el = id => document.getElementById(id);
  const t = (zh, en) => window.t ? window.t(zh, en) : zh;
  let seq = 0, busy = false, timer, editing = false, current;
  const errors = {
    network: ['无法连接 Telegram，请检查网络或代理。', 'Cannot reach Telegram. Check your network or proxy.'],
    invalid_token: ['Bot Token 无效或已撤销。', 'Invalid or revoked bot token.'],
    invalid_proxy: ['请输入无账号密码的 HTTP、HTTPS 或 SOCKS5 代理地址。', 'Enter an HTTP, HTTPS or SOCKS5 proxy without credentials.'],
    webhook: ['此 Bot 已配置 Webhook，请另建专用 Bot。', 'An existing webhook was found. Use a dedicated bot.'],
    conflict: ['其他程序正在使用这个 Bot。停止其他连接后重新绑定。', 'Another poller is using this bot. Stop it and reconnect.'],
    storage: ['本机状态读写失败，已暂停相关操作。', 'Cannot read or save local state.'],
    credentials: ['无法访问系统凭证库，请先解锁。', 'Unlock your system credential store.'],
    projects: ['请选择至少一个当前已授权的项目。', 'Choose an authorized project.'],
    expired: ['绑定或设置已变化，请刷新后重试。', 'Binding changed. Refresh and try again.'],
    rate_limit: ['Telegram 限流，请稍后重试。', 'Rate limited. Try again later.'],
    busy: ['已有连接，请先断开。', 'Disconnect the current bot first.'],
  };
  function error(code) {
    const hint = el('tgError');
    hint.hidden = !code;
    hint.textContent = code ? t(...(errors[code] || ['请求未完成，请刷新后重试。', 'Request failed. Refresh and try again.'])) : '';
  }
  function node(tag, text, cls) {
    const n = document.createElement(tag);
    if (cls) n.className = cls;
    if (text) n.textContent = text;
    return n;
  }
  function btn(text, fn, primary = false) {
    const b = node('button', text, 'btn sm' + (primary ? ' primary' : ''));
    b.type = 'button';
    b.onclick = () => { if (!busy) fn(); };
    return b;
  }
  function check(container, label, value) {
    const l = node('label', '', 'tg-check');
    const input = node('input');
    input.type = 'checkbox';
    input.checked = !!value;
    l.append(input, node('span', label));
    container.append(l);
    return input;
  }
  function updateDisabled(state) {
    for (const b of el('tgCard').querySelectorAll('button')) b.disabled = state;
  }
  function poll() {
    clearTimeout(timer);
    const pairing = ['waiting', 'confirm'].includes(current?.state);
    timer = setTimeout(() => {
      if (!editing && !busy && el('panel-conn')?.classList.contains('active')) load();
    }, pairing ? 1800 : 20000);
  }
  async function request(path, payload) {
    if (busy || (!payload && editing)) return;
    const ticket = ++seq;
    clearTimeout(timer);
    if (payload) { busy = true; updateDisabled(true); }
    try {
      const response = await fetch('/local/telegram/' + path, payload ? {
        method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(payload),
      } : {cache:'no-store'});
      const data = await response.json();
      if (seq !== ticket) return;
      if (!response.ok) {
        error(data.error || 'unknown');
        if (data.error === 'expired') editing = false;
        return;
      }
      editing = false;
      current = data;
      render(data);
      if (path === 'test') toast(t('已发送测试消息', 'Test message sent'));
      if (path === 'settings') toast(t('设置已保存', 'Settings saved'));
    } catch {
      if (seq === ticket) error('unknown');
    } finally {
      if (seq === ticket) {
        busy = false;
        updateDisabled(false);
        if (!editing) poll();
      }
    }
  }
  function load() { return request('status'); }
  window.loadTelegramStatus = load;

  function form(st, binding) {
    editing = true;
    ++seq;
    clearTimeout(timer);
    error('');
    const box = el('tgPanel');
    box.replaceChildren();
    el('tgActions').replaceChildren(btn(t('取消', 'Cancel'), () => { editing = false; render(st); load(); }));
    const cfg = binding ? { level:'chat', dirs:[], topics:true, progress:true, success:true, failure:true, approval:true, english:t(false,true) } : st.settings;
    const field = (name, input) => {
      const l = node('label', name, 'tg-field');
      l.append(input);
      box.append(l);
    };
    let token, proxy;
    if (binding) {
      const guide = node('div', '', 'tg-guide');
      const link = node('a', '@BotFather');
      link.href = 'https://t.me/BotFather';
      link.target = '_blank';
      link.rel = 'noopener noreferrer';
      guide.append(node('span', t('在 ', 'In ')), link, node('span', t(' 用 /newbot 为本机创建专用 Bot。需要独立话题时先开启 Topics。', ', use /newbot to create a bot for this computer. Enable Topics for separate chats.')));
      box.append(guide);
      token = node('input');
      token.type = 'password';
      token.autocomplete = 'new-password';
      token.spellcheck = false;
      token.maxLength = 160;
      field('Bot Token', token);
      proxy = node('input');
      proxy.placeholder = 'socks5://127.0.0.1:1080';
      field(t('可选代理，留空使用系统环境设置', 'Optional proxy, otherwise use environment settings'), proxy);
    }
    const level = node('select', '', 'pref-select');
    for (const [id, zh, en] of [['notify','仅接收订阅通知','Subscriptions only'],['view','查看会话','View sessions'],['chat','对话 · 只读执行','Chat · read-only execution'],['control','允许项目控制 · 仍需在 Studio 或 Go 审批','Project control · approvals in Studio or Go']]) {
      const item = node('option', t(zh,en));
      item.value = id;
      level.append(item);
    }
    level.value = cfg.level;
    field(t('Telegram 权限上限', 'Telegram permission limit'), level);
    box.append(node('div', t('仅允许勾选的目录，仍受电脑端权限限制。', 'Only selected directories are available. Studio restrictions still apply.'), 'muted'));
    const dirs = node('div', '', 'tg-dirs');
    const picks = (st.projects || []).map(p => [p.dir, check(dirs, p.dir + ' · ' + p.access, cfg.dirs?.includes(p.dir))]);
    if (!picks.length) dirs.append(node('span', t('请先在「设置 → 服务与目录」授权项目。', 'Authorize a workspace in Settings first.')));
    box.append(dirs);
    const opts = node('div', '', 'tg-row');
    const choices = {};
    for (const [id,zh,en] of [['topics','独立话题','Topics'],['progress','进度更新','Progress'],['success','完成通知','Completion'],['failure','失败通知','Failure'],['approval','待审批提醒','Approval alerts'],['english','英文消息','English messages']]) {
      choices[id] = check(opts,t(zh,en),cfg[id]);
    }
    if (!binding && !st.topicSupport) choices.topics.disabled = true;
    box.append(opts);
    if (binding || !st.topicSupport) box.append(node('span', t('Bot 未启用 Topics 时使用普通私聊。', 'Private chat is used if Topics are unavailable.'), 'muted'));
    const reset = !binding && st.topicSupport ? check(box,t('重置话题关联，保留 Telegram 历史', 'Reset topic links without deleting chat history'), false) : null;
    if (!binding) box.append(node('div', t('调整权限或重置话题会取消受影响的 Telegram 任务。','Permission or topic changes cancel affected Telegram tasks.'), 'muted'));
    box.append(btn(binding ? t('验证并生成二维码', 'Verify and show QR') : t('保存设置', 'Save settings'), () => {
      const settings = { level:level.value, dirs:picks.filter(([,c]) => c.checked).map(([d]) => d) };
      for (const [k,v] of Object.entries(choices)) settings[k] = v.checked;
      if (!settings.dirs.length) return error('projects');
      if (!binding) return request('settings', { revision:st.revision, settings, resetTopics:!!reset?.checked });
      const secret = token.value.trim();
      if (!secret) return error('invalid_token');
      token.value = '';
      request('bind', { token:secret, proxy:proxy.value.trim(), settings });
    }, true));
    if (binding) token.focus();
  }

  function render(st) {
    const badge = el('tgBadge'), meta = el('tgMeta'), box = el('tgPanel'), actions = el('tgActions');
    box.replaceChildren();
    actions.replaceChildren();
    error(st.error);
    const connected = st.state === 'connected';
    badge.className = 'wx-pill' + (st.error ? ' warn' : connected ? ' ok' : '');
    const states = { idle:t('未连接','Offline'), waiting:t('等待扫码','Scan QR'), confirm:t('等待确认','Confirm'), expired:t('已过期','Expired'), connected:t('已连接','Connected'), error:t('连接异常','Error') };
    badge.textContent = st.error ? states.error : states[st.state];
    meta.textContent = st.bot ? '@' + st.bot : t('通过专用 Bot 管理本机会话，接收进度和审批提醒。', 'Use a private bot to manage sessions and receive task alerts.');
    if (st.state === 'idle') {
      actions.append(btn(t('连接 Telegram','Connect Telegram'), () => form(st, true), true));
      return;
    }
    const disconnect = () => request('disconnect', { revision:st.revision });
    const cancel = ['waiting','confirm','expired'].includes(st.state);
    actions.append(btn(cancel ? t('取消绑定','Cancel') : t('断开解绑','Disconnect'), () => {
      if (cancel) return disconnect();
      const desc = t('停止接收消息，撤销原话题和排队请求，清除本机 Bot 凭证。', 'Stop polling, revoke topic links and queued requests, and remove local credentials.');
      if (window.openStudioConfirm) window.openStudioConfirm({ title:t('断开 Telegram','Disconnect Telegram'), desc, okText:t('确认解绑','Disconnect'), danger:true, onConfirm:disconnect });
      else if (window.confirm(desc)) disconnect();
    }));
    if (st.state === 'waiting') {
      const wrap = node('div','','wx-qr-wrap');
      const qr = node('img','','wx-qr-img');
      qr.alt = t('Telegram 一次性绑定二维码','One-time Telegram QR');
      qr.src = st.qr;
      const info = node('div','','wx-qr-info');
      const link = node('a',t('在 Telegram 中打开','Open in Telegram'));
      link.href = st.link;
      link.target = '_blank';
      link.rel = 'noopener noreferrer';
      info.append(node('span',t('扫码后点击 Start，再回到电脑确认。剩余 ','Scan and tap Start, then confirm on this computer. ') + Math.max(0,Math.ceil((st.expires-Date.now())/1000)) + 's'),link);
      wrap.append(qr,info);
      box.append(wrap);
    } else if (st.state === 'confirm') {
      box.append(node('span',t('仅确认你本人的账号  ','Only confirm your own account  ') + st.account));
      box.append(btn(t('确认绑定','Confirm account'), () => request('confirm',{candidate:st.candidate}),true));
    } else if (connected) {
      meta.textContent += ' · ' + st.account + ' · ' + (st.settings.topics ? t('独立话题','Topics') : t('普通私聊','Private chat')) +
        ' · ' + t('授权目录 ','Directories ') + (st.settings.dirs || []).length + ' · /menu';
      if (st.last) meta.textContent += ' · ' + t('最近活动 ','Last update ') + new Date(st.last*1000).toLocaleString();
      if (st.volatile) box.append(node('span', t('系统凭证库不可用，重启后需重新绑定。','Credential store unavailable. Pair again after restart.')));
      actions.append(btn(t('测试连接','Test'), () => request('test',{})),btn(t('权限设置','Settings'), () => form(st,false),true));
    }
  }
  if (el('panel-conn')?.classList.contains('active')) load();
})();
