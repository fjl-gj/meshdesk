(() => {
  /* 1. Live Hong Kong Relay & Mirror Telemetry */
  async function probeEndpoint(url) {
    const t0 = performance.now();
    const ctrl = new AbortController();
    const timer = setTimeout(() => ctrl.abort(), 5000);
    try {
      const res = await fetch(url, { cache: 'no-store', signal: ctrl.signal });
      clearTimeout(timer);
      const ms = Math.round(performance.now() - t0);
      const data = await res.json().catch(() => ({}));
      return { ok: res.ok, ms, data };
    } catch (_) {
      clearTimeout(timer);
      return { ok: false, ms: 0, data: {} };
    }
  }

  async function refreshRelayPill() {
    const pill = document.getElementById('relayTelemetry');
    if (!pill) return;
    const span = pill.querySelector('span');
    if (span) span.textContent = 'HK · 测速中...';
    const r = await probeEndpoint('https://relay.meshdeskai.com/_relay/health');
    if (span) {
      span.textContent = (r.ok && r.data?.version)
        ? `HK · v${r.data.version} · ${r.ms}ms`
        : 'HK · Online';
    }
  }
  document.getElementById('relayTelemetry')?.addEventListener('click', refreshRelayPill);
  refreshRelayPill();

  /* 2. Self-Host Relay Command Mode Tabs */
  let cmdMode = 'secret';
  function renderRelayCmd() {
    const code = document.getElementById('relayCmd');
    if (!code) return;
    const isGithub = document.querySelector('.route-btn.active')?.dataset.route === 'github';
    const base = isGithub
      ? 'https://github.com/fjl-gj/meshdesk/releases/latest/download/'
      : 'https://dl.meshdeskai.com/latest/';
    code.textContent = cmdMode === 'managed'
      ? `curl -fSL ${base}install-relay-ubuntu.sh -o /tmp/r.sh && sudo MESHDESK_TOKEN_KEY=$(openssl rand -hex 32) bash /tmp/r.sh 9443`
      : `curl -fSL ${base}install-relay-ubuntu.sh -o /tmp/r.sh && sudo bash /tmp/r.sh 9443 <SECRET>`;
  }
  document.querySelectorAll('.cmd-tab').forEach((btn) => {
    btn.addEventListener('click', () => {
      cmdMode = btn.dataset.cmdMode || 'secret';
      document.querySelectorAll('.cmd-tab').forEach((b) => b.classList.toggle('active', b === btn));
      renderRelayCmd();
    });
  });
  document.querySelectorAll('.route-btn').forEach((b) => b.addEventListener('click', () => setTimeout(renderRelayCmd, 0)));

  /* 3. Footer MESHDESK AI Spotlight Sweep */
  const ghostWrap = document.getElementById('ghostWrap');
  ghostWrap?.addEventListener('pointermove', (e) => {
    const r = ghostWrap.getBoundingClientRect();
    ghostWrap.style.setProperty('--mx', `${e.clientX - r.left}px`);
    ghostWrap.style.setProperty('--my', `${e.clientY - r.top}px`);
  }, { passive: true });

  /* 4. Global Command Palette (Ctrl+K / Cmd+K) */
  const mask = document.getElementById('cmdkMask');
  const input = document.getElementById('cmdkInput');
  const listEl = document.getElementById('cmdkList');
  const outEl = document.getElementById('cmdkOut');
  let activeIdx = 0;

  const COMMANDS = [
    { key: 'ping', desc: '实测香港中继 & 下载镜像实时延迟', run: async () => {
      showOut('正在并发测速 relay.meshdeskai.com 与 dl.meshdeskai.com ...');
      const [hk, dl] = await Promise.all([
        probeEndpoint('https://relay.meshdeskai.com/_relay/health'),
        probeEndpoint('https://dl.meshdeskai.com/health'),
      ]);
      const l1 = hk.ok ? `OK  relay.meshdeskai.com  v${hk.data.version || '?'}  ${hk.ms}ms  zeroKnowledge=${hk.data.zeroKnowledge}` : 'ERR relay.meshdeskai.com unreachable';
      const l2 = dl.ok ? `OK  dl.meshdeskai.com     mirror   ${dl.ms}ms  repo=${dl.data.repo || 'fjl-gj/meshdesk'}` : 'ERR dl.meshdeskai.com unreachable';
      showOut(`${l1}\n${l2}`);
    }},
    { key: 'product', desc: '打开产品页（支持全部 6 款本地 AI 编程应用）', run: () => { window.location.href = '/product'; }},
    { key: 'docs', desc: '打开文档页（快速安装、扫码配对与自建中继）', run: () => { window.location.href = '/docs'; }},
    { key: 'developers', desc: '打开开发者页（协议适配、ACP 与本地网关）', run: () => { window.location.href = '/developers'; }},
    { key: 'pricing', desc: '打开定价页（开源自建 vs 官方香港中继）', run: () => { window.location.href = '/pricing'; }},
    { key: 'download', desc: '下载当前系统对应的 MeshDesk AI 客户端', run: () => {
      const link = document.querySelector('.dl-card.featured .dl-link') || document.querySelector('.dl-link');
      closeCmdk(); window.location.href = link ? link.href : '/#download';
    }},
    { key: 'relay', desc: '复制 Ubuntu 零知识中继一键安装命令', run: async () => {
      const fallback = 'curl -fSL https://dl.meshdeskai.com/latest/install-relay-ubuntu.sh -o /tmp/r.sh && sudo bash /tmp/r.sh 9443 <SECRET>';
      const txt = document.getElementById('relayCmd')?.textContent || fallback;
      try { await navigator.clipboard.writeText(txt); } catch (_) {}
      showOut('已复制命令：\n' + txt);
    }},
    { key: 'lang', desc: '切换网站语言（中文 / English）', run: () => { document.getElementById('langToggle')?.click(); closeCmdk(); }},
    { key: 'coffee', desc: '彩蛋 · 200 OK', run: () => showOut('200 OK · 去泡杯咖啡吧，代码和命令审批交给手机盯。') },
  ];

  function showOut(text) { if (outEl) { outEl.textContent = text; outEl.classList.add('show'); } }
  function filtered() {
    const q = (input?.value || '').trim().toLowerCase();
    return q ? COMMANDS.filter((c) => c.key.includes(q) || c.desc.toLowerCase().includes(q)) : COMMANDS;
  }
  function renderCmdk() {
    if (!listEl) return;
    const items = filtered();
    if (activeIdx >= items.length) activeIdx = 0;
    listEl.innerHTML = items.map((c, i) => `<li class="cmdk-item ${i === activeIdx ? 'active' : ''}" data-idx="${i}"><strong>${c.key}</strong><span>${c.desc}</span></li>`).join('');
    listEl.querySelectorAll('.cmdk-item').forEach((li) => li.addEventListener('click', () => { const it = filtered()[Number(li.dataset.idx)]; if (it) it.run(); }));
  }
  function openCmdk() {
    if (!mask || !input) return;
    mask.classList.add('open'); outEl?.classList.remove('show'); input.value = ''; activeIdx = 0; renderCmdk(); setTimeout(() => input.focus(), 10);
  }
  function closeCmdk() { mask?.classList.remove('open'); }

  document.getElementById('cmdkTrigger')?.addEventListener('click', openCmdk);
  mask?.addEventListener('click', (e) => { if (e.target === mask) closeCmdk(); });
  input?.addEventListener('input', () => { activeIdx = 0; renderCmdk(); });
  document.addEventListener('keydown', (e) => {
    if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'k') { e.preventDefault(); mask?.classList.contains('open') ? closeCmdk() : openCmdk(); return; }
    if (!mask?.classList.contains('open')) return;
    const items = filtered();
    if (e.key === 'Escape') closeCmdk();
    else if (e.key === 'ArrowDown' && items.length) { e.preventDefault(); activeIdx = (activeIdx + 1) % items.length; renderCmdk(); }
    else if (e.key === 'ArrowUp' && items.length) { e.preventDefault(); activeIdx = (activeIdx - 1 + items.length) % items.length; renderCmdk(); }
    else if (e.key === 'Enter' && items[activeIdx]) { e.preventDefault(); items[activeIdx].run(); }
  });
})();
