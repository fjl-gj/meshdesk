(() => {
  const el = id => document.getElementById(id);
  const t = (zh, en) => window.t ? window.t(zh, en) : zh;
  let seq = 0, busy = false, timer, editing = false, current;
  // Studio starts on other tabs too. Serialize locale writes separately from
  // card polling so a language change cannot submit or discard a draft.
  let localeWrite = Promise.resolve(), lastSynced, retry;
  function syncLanguage(language) {
    clearTimeout(retry);
    localeWrite = localeWrite.then(async () => {
      if (language === lastSynced || language !== t('zh','en')) return;
      try {
        const response = await fetch('/local/telegram/language', {
          method:'POST', headers:{'Content-Type':'application/json'}, body:JSON.stringify({language}),
        });
        if (response.ok) {
          lastSynced = language;
          return;
        }
        if (response.status === 404) return;
      } catch { /* Studio may still be starting. */ }
      lastSynced = undefined;
      if (language === t('zh','en')) retry = setTimeout(() => syncLanguage(language), 5000);
    });
  }
  window.addEventListener('meshdesk-language', e => {
    syncLanguage(e.detail);
    if (!current || busy) return;
    // Keep any unsaved choices and reuse the credential inputs in place.
    if (editing) {
      const panel = el('tgPanel');
      const draft = {
        level:el('tgLevel').value, language:el('tgLanguage').value,
        checks:[...panel.querySelectorAll('input[type=checkbox]')].map(c => c.checked),
        token:panel.querySelector('input[type=password]'), proxy:panel.querySelector('input[placeholder]'),
      };
      render(current);
      form(current, current.state === 'idle', draft);
    } else render(current);
  });
  const errors = {
    language: ['请选择跟随 Studio、简体中文或英文。','Choose Studio, Chinese or English.'],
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
      if (payload) await localeWrite;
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
      if (path === 'settings' && !data.topicFallback && !data.topicError) toast(t('设置已保存', 'Settings saved'));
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

  function projectScope(projects, settings) {
    const levels = ['notify','view','chat','control'];
    const labels = [t('仅通知','Notifications only'), t('仅查看','View only'), t('只读对话','Read-only chat'), t('可控制','Control')];
    const selected = new Set(settings.dirs || []);
    const counts = [0,0,0,0];
    for (const project of projects || []) {
      if (!settings.followStudio && !selected.has(project.dir)) continue;
      const level = Math.min(levels.indexOf(project.access), levels.indexOf(settings.level));
      if (level >= 0) counts[level]++;
    }
    const total = counts.reduce((sum,n) => sum+n, 0);
    const parts = counts.flatMap((n,i) => n ? [labels[i] + ' ' + n] : []);
    if (!settings.followStudio && selected.size > total) parts.push(t('失效目录 ','Unavailable ') + (selected.size - total));
    return {
      total, chat:counts[2] + counts[3],
      text: [t('实际权限','Effective access'), ...parts].join(' · ') +
        (total ? '' : t(' · 暂无可用项目',' · No available projects')),
    };
  }

  function form(st, binding, draft) {
    editing = true;
    ++seq;
    clearTimeout(timer);
    error('');
    const box = el('tgPanel');
    box.replaceChildren();
    el('tgActions').replaceChildren(btn(t('取消', 'Cancel'), () => { editing = false; render(st); load(); }));
    const cfg = binding ? { level:'chat', dirs:[], followStudio:true, topics:true, progress:true, success:true, failure:true, approval:true, language:'auto' } : st.settings;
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
      guide.append(node('span', t('在 ', 'In ')), link, node('span', t(' 用 /newbot 为本机创建专用 Bot。', ', use /newbot to create a bot for this computer.')));
      box.append(guide);
      token = draft?.token || node('input');
      token.type = 'password';
      token.autocomplete = 'new-password';
      token.spellcheck = false;
      token.maxLength = 160;
      field('Bot Token', token);
      proxy = draft?.proxy || node('input');
      proxy.placeholder = 'socks5://127.0.0.1:1080';
      field(t('可选代理，留空使用系统环境设置', 'Optional proxy, otherwise use environment settings'), proxy);
    }
    const language = node('select', '', 'pref-select');
    language.id = 'tgLanguage';
    for (const [key,label] of [['auto',t('跟随 Studio','Follow Studio')], ['zh','简体中文'], ['en','English']]) {
      language.append(new Option(label,key));
    }
    language.value = cfg.language || 'auto';
    field(t('Bot 消息语言','Bot message language'), language);
    const level = node('select', '', 'pref-select');
    level.id = 'tgLevel';
    for (const [id, zh, en] of [['notify','仅接收订阅通知','Subscriptions only'],['view','查看会话','View sessions'],['chat','对话 · 只读执行','Chat · read-only execution'],['control','允许项目控制 · 仍需在 Studio 或 Go 审批','Project control · approvals in Studio or Go']]) {
      const item = node('option', t(zh,en));
      item.value = id;
      level.append(item);
    }
    level.value = cfg.level;
    field(t('Telegram 权限上限', 'Telegram permission limit'), level);
    box.append(node('div', t('每个项目以 Studio 和 Telegram 中较低的权限为准。', 'Each project uses the more restrictive of Studio and Telegram permissions.'), 'muted'));
    const follow = check(box,t('跟随 Studio 项目范围（包括以后新增的项目）','Follow Studio projects, including future projects'),cfg.followStudio);
    follow.id = 'tgFollowStudio';
    const dirs = node('div', '', 'tg-dirs');
    const access = {view:t('查看','View'), chat:t('对话','Chat'), control:t('控制','Control')};
    const picks = (st.projects || []).map(p => [p.dir, check(dirs, p.dir + ' · ' + (access[p.access] || p.access), cfg.dirs?.includes(p.dir))]);
    if (!picks.length) dirs.append(node('span', t('请先在「设置 → 服务与目录」授权项目。', 'Authorize a workspace in Settings first.')));
    box.append(dirs);
    const scope = node('div', '', 'muted');
    scope.id = 'tgEffective';
    const selection = () => ({level:level.value, language:language.value, followStudio:follow.checked, dirs:follow.checked ? [] : picks.filter(([,c]) => c.checked).map(([d]) => d)});
    follow.onchange = level.onchange = dirs.onchange = () => {
      dirs.hidden = follow.checked;
      scope.textContent = projectScope(st.projects, selection()).text;
    };
    box.append(scope);
    const opts = node('div', '', 'tg-row tg-options');
    const choices = {};
    for (const [id,zh,en] of [['progress','进度更新','Progress'],['success','完成通知','Completion'],['failure','失败通知','Failure'],['approval','待审批提醒','Approval alerts']]) {
      choices[id] = check(opts,t(zh,en),cfg[id]);
    }
    box.append(opts);
    choices.topics = check(box,t('自动开启独立话题','Enable separate topics automatically'),cfg.topics);
    choices.topics.id = 'tgTopics';
    box.append(node('div', t('确认后在 Telegram 开启私聊话题，每个会话使用独立话题。取消勾选只关闭本机的话题模式。', 'On confirmation, enable private topics on Telegram and use one per session. Unchecking only disables local routing.'), 'muted'));
    const reset = !binding && st.topicSupport ? check(box,t('重置话题关联，保留 Telegram 历史', 'Reset topic links without deleting chat history'), false) : null;
    if (!binding) box.append(node('div', t('调整权限或重置话题会取消受影响的 Telegram 任务。','Permission or topic changes cancel affected Telegram tasks.'), 'muted'));
    box.append(btn(binding ? t('验证并生成二维码', 'Verify and show QR') : t('保存设置', 'Save settings'), () => {
      const settings = selection();
      for (const [k,v] of Object.entries(choices)) settings[k] = v.checked;
      if (!settings.followStudio && !settings.dirs.length) return error('projects');
      if (!binding) {
        const save = () => request('settings', { revision:st.revision, settings, resetTopics:!!reset?.checked });
        if (settings.topics !== cfg.topics || reset?.checked) return confirmTopics(save, settings.topics && !cfg.topics);
        return save();
      }
      const secret = token.value.trim();
      if (!secret) return error('invalid_token');
      token.value = '';
      request('bind', { token:secret, proxy:proxy.value.trim(), settings });
    }, true));
    if (draft) {
      box.querySelectorAll('input[type=checkbox]').forEach((field,i) => { field.checked = draft.checks[i]; });
      level.value = draft.level;
      language.value = draft.language;
    }
    follow.onchange();
    // On a small screen, opening the keyboard would push the scope controls
    // out of view before the user has chosen to enter a token.
    if (binding && !draft && !matchMedia('(max-width: 480px)').matches) token.focus();
  }

  function confirmTopics(save, enabling) {
    const title = enabling ? t('开启独立话题','Enable topics') : t('更改话题设置','Change topic settings');
    const desc = (enabling ? t('将为这个 Bot 开启 Telegram 私聊话题。','Enable private chat topics for this bot. ') : '') +
      t('切换或重置话题会取消此连接发起的运行中和排队任务。Telegram 历史消息会保留。', 'Changing or resetting topics cancels active and queued tasks from this connection. Telegram history is preserved.');
    if (window.openStudioConfirm) window.openStudioConfirm({title,desc,okText:title,onConfirm:save});
    else if (window.confirm(desc)) save();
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
      const identity = node('div', '', 'tg-identity');
      identity.append(node('span',t('请核对本人账号','Verify your account'), 'muted'), node('bdi',st.account));
      box.append(identity);
      if (st.settings?.topics) box.append(node('span',t('确认后将尝试自动开启独立话题。','Studio will try to enable topics after confirmation.'), 'muted'));
      box.append(btn(t('确认绑定','Confirm account'), () => request('confirm',{candidate:st.candidate}),true));
    } else if (connected) {
      const identity = node('div', '', 'tg-identity');
      identity.append(node('bdi', '@' + st.bot), node('span',t('绑定账号','Account'), 'muted'), node('bdi',st.account));
      const info = node('div','','tg-identity muted');
      const language = {zh:'简体中文', en:'English'}[st.settings.language] || t('跟随 Studio','Follow Studio');
      const topics = st.settings.topics && st.topicSupport && !st.topicFallback;
      const sidebar = topics && st.topicSidebar;
      const scope = projectScope(st.projects, st.settings);
      info.append(node('span', topics ? t('独立话题','Topics') : t('普通私聊','Private chat'), 'wx-pill'),
        node('span', (st.settings.followStudio ? t('跟随 Studio · 目录 ','Studio · Directories ') : t('授权目录 ','Directories ')) + scope.total),
        node('span', scope.text),
        node('span', t('消息语言 ','Language ') + language));
      if (sidebar) info.append(node('span', t('话题侧栏已开启','Topics sidebar enabled')));
      if (st.last) info.append(node('span', t('最近活动 ','Last update ') + new Date(st.last*1000).toLocaleString(t('zh-CN','en'))));
      meta.replaceChildren(identity,info);
      const help = node('div','','tg-row');
      if (st.settings.level !== 'notify' && !sidebar) {
        const enable = () => request('settings', {revision:st.revision,settings:{...st.settings,topics:true}});
        const label = topics ? t('重试开启侧栏','Retry sidebar') : st.topicFallback ? t('重试开启独立话题','Retry · Enable topics') : t('开启独立话题','Enable topics');
        help.append(btn(label, () => topics ? enable() : confirmTopics(enable, true)));
      }
      const hint = !scope.total ? t('请在权限设置中选择可用项目。','Choose an available project in Settings.') :
        st.settings.level === 'notify' ? t('发送 /menu 管理项目订阅。','Send /menu to manage subscriptions.') :
        !scope.chat ? t('发送 /menu 选择会话并查看记录。','Send /menu to choose a session and view history.') :
        topics ? t('发送 /menu 选择会话，自动创建或复用对应话题。','Send /menu to select a session and open its topic.') :
        t('发送 /menu 选择会话，再在私聊中发消息。','Send /menu to select a session before sending messages.');
      help.append(node('span',hint,'muted'));
      box.append(help);
      if (st.topicFallback || st.topicError || (topics && st.topicSidebar === false)) {
        const reason = {
          unsupported:t('此 Bot 暂不支持自动开启。','This bot does not support automatic setup.'),
          network:t('无法确认 Telegram 设置，请检查网络或代理。','Could not verify Telegram settings. Check the network or proxy.'),
          rejected:t('Telegram 拒绝了设置请求。','Telegram declined the settings request.'),
          disabled:t('Telegram 端的话题已关闭。','Topics were turned off on Telegram.'),
        }[st.topicError] || '';
        const advice = topics ? t('独立话题仍可使用，侧栏尚未开启。','Topics still work. The sidebar is not enabled.') :
          t('仍可使用普通私聊。可重试，或在 BotFather 开启私聊 Topics 后再试。','Private chat still works. Retry or enable private Topics in BotFather first.');
        const note = node('div', [reason,advice].filter(Boolean).join(' '), 'tg-warning');
        note.setAttribute('role','status');
        box.append(note);
      }
      if (st.volatile) box.append(node('span', t('系统凭证库不可用，重启后需重新绑定。','Credential store unavailable. Pair again after restart.')));
      actions.append(btn(t('测试连接','Test'), () => request('test',{})),btn(t('权限设置','Settings'), () => form(st,false),true));
    }
  }
  if (el('panel-conn')?.classList.contains('active')) load();
})();
