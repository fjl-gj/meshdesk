(() => {
  /* 1. Real WebCrypto AES-256-GCM Live E2EE Microscope */
  let aesKey = null;
  const toHex = (buf) => Array.from(new Uint8Array(buf), (b) => b.toString(16).padStart(2, '0')).join('');

  async function ensureKey(forceNew = false) {
    if (!window.crypto?.subtle) return null;
    if (!aesKey || forceNew) {
      aesKey = await crypto.subtle.generateKey({ name: 'AES-GCM', length: 256 }, false, ['encrypt', 'decrypt']);
    }
    return aesKey;
  }

  async function runE2EE(forceNewKey = false) {
    const input = document.getElementById('e2eeInput');
    const plainEl = document.getElementById('e2eePlain');
    const cipherEl = document.getElementById('e2eeCipher');
    const decEl = document.getElementById('e2eeDec');
    if (!input || !plainEl || !cipherEl || !decEl) return;
    const text = input.value || ' ';
    plainEl.textContent = text;
    try {
      const key = await ensureKey(forceNewKey);
      if (!key) throw new Error('WebCrypto requires HTTPS');
      const iv = crypto.getRandomValues(new Uint8Array(12));
      const enc = new TextEncoder();
      const t0 = performance.now();
      const ct = await crypto.subtle.encrypt({ name: 'AES-GCM', iv }, key, enc.encode(text));
      const pt = await crypto.subtle.decrypt({ name: 'AES-GCM', iv }, key, ct);
      const dt = Math.max(0.1, performance.now() - t0).toFixed(1);
      cipherEl.textContent = `nonce:${toHex(iv)}\ncipher:${toHex(ct).slice(0, 72)}...`;
      decEl.textContent = `${new TextDecoder().decode(pt)}  (${dt} ms)`;
    } catch (e) {
      cipherEl.textContent = 'WebCrypto unavailable: ' + (e.message || e);
      decEl.textContent = text;
    }
  }

  const e2eeToggle = document.getElementById('e2eeToggle');
  const e2eeLab = document.getElementById('e2eeLab');
  function openE2EELab() {
    if (!e2eeLab) return;
    e2eeLab.classList.add('open');
    runE2EE(false);
  }
  e2eeToggle?.addEventListener('click', () => {
    const opening = !e2eeLab?.classList.contains('open');
    e2eeLab?.classList.toggle('open', opening);
    if (opening) runE2EE(false);
  });
  document.getElementById('e2eeInput')?.addEventListener('input', () => runE2EE(false));
  document.getElementById('e2eeReencrypt')?.addEventListener('click', () => runE2EE(true));

  /* 2. Real Live Hong Kong Relay & Mirror Telemetry */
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
      if (r.ok && r.data?.version) {
        span.textContent = `HK · v${r.data.version} · ${r.ms}ms`;
      } else {
        span.textContent = 'HK · relay.meshdeskai.com';
      }
    }
  }
  document.getElementById('relayTelemetry')?.addEventListener('click', refreshRelayPill);
  refreshRelayPill();

  /* 3. Self-Host Relay Command Mode Tabs (secret vs managed mdk1.*) */
  let cmdMode = 'secret';
  function renderRelayCmd() {
    const code = document.getElementById('relayCmd');
    if (!code) return;
    const isGithub = document.querySelector('.route-btn.active')?.dataset.route === 'github';
    const base = isGithub
      ? 'https://github.com/fjl-gj/meshdesk/releases/latest/download/'
      : 'https://dl.meshdeskai.com/latest/';
    if (cmdMode === 'managed') {
      code.textContent = `curl -fSL ${base}install-relay-ubuntu.sh -o /tmp/r.sh && sudo MESHDESK_TOKEN_KEY=$(openssl rand -hex 32) bash /tmp/r.sh 9443`;
    } else {
      code.textContent = `curl -fSL ${base}install-relay-ubuntu.sh -o /tmp/r.sh && sudo bash /tmp/r.sh 9443 <SECRET>`;
    }
  }
  document.querySelectorAll('.cmd-tab').forEach((btn) => {
    btn.addEventListener('click', () => {
      cmdMode = btn.dataset.cmdMode || 'secret';
      document.querySelectorAll('.cmd-tab').forEach((b) => b.classList.toggle('active', b === btn));
      renderRelayCmd();
    });
  });
  document.querySelectorAll('.route-btn').forEach((b) => b.addEventListener('click', () => setTimeout(renderRelayCmd, 0)));

  /* 4. Footer Giant Ghost Wordmark Spotlight */
  const ghostWrap = document.getElementById('ghostWrap');
  ghostWrap?.addEventListener('pointermove', (e) => {
    const r = ghostWrap.getBoundingClientRect();
    ghostWrap.style.setProperty('--mx', `${e.clientX - r.left}px`);
    ghostWrap.style.setProperty('--my', `${e.clientY - r.top}px`);
  }, { passive: true });

  /* 5. Global Geek Command Palette (Ctrl+K / Cmd+K) */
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
    { key: 'download', desc: '下载当前系统对应的 MeshDesk 客户端', run: () => {
      const link = document.querySelector('.dl-card.featured .dl-link') || document.querySelector('.dl-link');
      closeCmdk();
      if (link) window.location.href = link.href;
    }},
    { key: 'e2ee', desc: '打开浏览器端真实 AES-256-GCM 加密显微镜', run: () => {
      closeCmdk();
      openE2EELab();
      document.getElementById('e2eeLab')?.scrollIntoView({ behavior: 'smooth', block: 'center' });
    }},
    { key: 'relay', desc: '复制 Ubuntu 零知识中继一键安装命令', run: async () => {
      const txt = document.getElementById('relayCmd')?.textContent || '';
      try { await navigator.clipboard.writeText(txt); } catch (_) {}
      showOut('已复制命令：\n' + txt);
    }},
    { key: 'lang', desc: '切换网站语言（中文 / English）', run: () => {
      document.getElementById('langToggle')?.click();
      closeCmdk();
    }},
    { key: 'coffee', desc: '彩蛋 · 200 OK', run: () => {
      showOut('200 OK · 去泡杯咖啡吧，代码和命令审批交给手机盯。');
    }},
  ];

  function showOut(text) {
    if (!outEl) return;
    outEl.textContent = text;
    outEl.classList.add('show');
  }

  function filtered() {
    const q = (input?.value || '').trim().toLowerCase();
    return q ? COMMANDS.filter((c) => c.key.includes(q) || c.desc.toLowerCase().includes(q)) : COMMANDS;
  }

  function renderCmdk() {
    if (!listEl) return;
    const items = filtered();
    if (activeIdx >= items.length) activeIdx = 0;
    listEl.innerHTML = items.map((c, i) =>
      `<li class="cmdk-item ${i === activeIdx ? 'active' : ''}" data-idx="${i}"><strong>${c.key}</strong><span>${c.desc}</span></li>`
    ).join('');
    listEl.querySelectorAll('.cmdk-item').forEach((li) => {
      li.addEventListener('click', () => {
        const idx = Number(li.dataset.idx);
        const item = filtered()[idx];
        if (item) item.run();
      });
    });
  }

  function openCmdk() {
    if (!mask || !input) return;
    mask.classList.add('open');
    outEl?.classList.remove('show');
    input.value = '';
    activeIdx = 0;
    renderCmdk();
    setTimeout(() => input.focus(), 10);
  }
  function closeCmdk() { mask?.classList.remove('open'); }

  document.getElementById('cmdkTrigger')?.addEventListener('click', openCmdk);
  mask?.addEventListener('click', (e) => { if (e.target === mask) closeCmdk(); });
  input?.addEventListener('input', () => { activeIdx = 0; renderCmdk(); });
  document.addEventListener('keydown', (e) => {
    if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'k') {
      e.preventDefault();
      mask?.classList.contains('open') ? closeCmdk() : openCmdk();
      return;
    }
    if (!mask?.classList.contains('open')) return;
    const items = filtered();
    if (e.key === 'Escape') { closeCmdk(); }
    else if (e.key === 'ArrowDown' && items.length) { e.preventDefault(); activeIdx = (activeIdx + 1) % items.length; renderCmdk(); }
    else if (e.key === 'ArrowUp' && items.length) { e.preventDefault(); activeIdx = (activeIdx - 1 + items.length) % items.length; renderCmdk(); }
    else if (e.key === 'Enter' && items[activeIdx]) { e.preventDefault(); items[activeIdx].run(); }
  });
})();
