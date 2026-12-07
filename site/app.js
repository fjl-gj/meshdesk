(() => {
  /* 1. 3D Rotating Encrypted Mesh Sphere + Traveling Signal Pulses (60fps Canvas) */
  function initMeshGlobe(canvasId, compact = false) {
    const canvas = document.getElementById(canvasId);
    if (!canvas) return;
    const ctx = canvas.getContext('2d');
    const reduced = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    const N = compact ? 54 : 112;
    const pts = [];
    const phi = Math.PI * (3 - Math.sqrt(5));
    for (let i = 0; i < N; i++) {
      const y = 1 - (i / (N - 1)) * 2;
      const r = Math.sqrt(Math.max(0, 1 - y * y));
      const th = phi * i;
      pts.push({ x: Math.cos(th) * r, y, z: Math.sin(th) * r });
    }
    const edges = [];
    const thresh = compact ? 0.62 : 0.44;
    for (let i = 0; i < N; i++) {
      for (let j = i + 1; j < N; j++) {
        const dx = pts[i].x - pts[j].x, dy = pts[i].y - pts[j].y, dz = pts[i].z - pts[j].z;
        if (dx * dx + dy * dy + dz * dz < thresh * thresh) edges.push([i, j]);
      }
    }
    const pulses = Array.from({ length: compact ? 6 : 16 }, (_, k) => ({
      e: (k * 13) % Math.max(1, edges.length),
      t: (k * 0.17) % 1,
      spd: 0.25 + (k % 4) * 0.08,
    }));

    let w = 0, h = 0, raf = 0;
    let mx = 0, my = 0, tx = 0, ty = 0;
    if (!compact && !reduced) {
      window.addEventListener('pointermove', (e) => {
        tx = ((e.clientX / Math.max(1, window.innerWidth)) - 0.5) * 0.45;
        ty = ((e.clientY / Math.max(1, window.innerHeight)) - 0.5) * 0.35;
      }, { passive: true });
    }

    function resize() {
      const rect = canvas.getBoundingClientRect();
      const dpr = Math.min(window.devicePixelRatio || 1, 2);
      w = Math.max(1, rect.width); h = Math.max(1, rect.height);
      canvas.width = Math.round(w * dpr); canvas.height = Math.round(h * dpr);
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    }

    function draw(sec) {
      mx += (tx - mx) * 0.04; my += (ty - my) * 0.04;
      ctx.clearRect(0, 0, w, h);
      const R = compact ? Math.min(w, h) * 0.44 : (w > 900 ? Math.min(w * 0.25, h * 0.36) : Math.min(w * 0.34, h * 0.24));
      const cx = compact ? w * 0.5 : (w > 900 ? w * 0.72 : w * 0.5);
      const cy = compact ? h * 0.5 : (w > 900 ? h * 0.43 : h * 0.64);
      const ay = sec * 0.22 + mx;
      const ax = 0.28 + my;
      const cy1 = Math.cos(ay), sy1 = Math.sin(ay);
      const cx1 = Math.cos(ax), sx1 = Math.sin(ax);

      const proj = pts.map((p) => {
        const x1 = p.x * cy1 - p.z * sy1;
        const z1 = p.x * sy1 + p.z * cy1;
        const y2 = p.y * cx1 - z1 * sx1;
        const z2 = p.y * sx1 + z1 * cx1;
        const sc = 2.6 / (2.6 - z2 * 0.85);
        return { x: cx + x1 * R * sc, y: cy + y2 * R * sc, z: z2, sc };
      });

      /* Batched 4-bucket stroke pass: cuts ~400 draw calls down to 4 per frame */
      ctx.lineWidth = 0.9;
      const buckets = [[], [], [], []];
      for (let k = 0; k < edges.length; k++) {
        const a = proj[edges[k][0]], b = proj[edges[k][1]];
        const depth = (a.z + b.z) * 0.5;
        if (depth < -0.55) continue;
        const bi = Math.min(3, Math.max(0, Math.floor((depth + 0.55) * 2.5)));
        buckets[bi].push(a.x, a.y, b.x, b.y);
      }
      const bucketAlphas = ['0.045', '0.095', '0.155', '0.22'];
      for (let bi = 0; bi < 4; bi++) {
        const segs = buckets[bi];
        if (!segs.length) continue;
        ctx.strokeStyle = `rgba(127, 200, 255, ${bucketAlphas[bi]})`;
        ctx.beginPath();
        for (let s = 0; s < segs.length; s += 4) { ctx.moveTo(segs[s], segs[s + 1]); ctx.lineTo(segs[s + 2], segs[s + 3]); }
        ctx.stroke();
      }

      for (let i = 0; i < proj.length; i++) {
        const p = proj[i];
        const al = Math.max(0.12, Math.min(0.92, (p.z + 1.15) * 0.44));
        const rad = (p.z > 0.35 ? 2.1 : 1.3) * p.sc * 0.85;
        ctx.fillStyle = `rgba(166, 216, 255, ${al.toFixed(2)})`;
        ctx.beginPath(); ctx.arc(p.x, p.y, rad, 0, Math.PI * 2); ctx.fill();
      }

      if (!reduced && edges.length) {
        ctx.fillStyle = 'rgba(52, 211, 153, 0.92)';
        ctx.beginPath();
        for (const pl of pulses) {
          pl.t = (pl.t + pl.spd * 0.016) % 1;
          const [ia, ib] = edges[pl.e];
          const a = proj[ia], b = proj[ib];
          if ((a.z + b.z) * 0.5 < -0.2) continue;
          const px = a.x + (b.x - a.x) * pl.t;
          const py = a.y + (b.y - a.y) * pl.t;
          ctx.moveTo(px + 2.3, py); ctx.arc(px, py, 2.3, 0, Math.PI * 2);
        }
        ctx.fill();
      }
    }

    resize();
    window.addEventListener('resize', resize, { passive: true });
    if (reduced) { draw(0.8); return; }
    let inView = true;
    const loop = (now) => {
      if (!inView || document.hidden) { raf = 0; return; }
      draw(now * 0.001);
      raf = requestAnimationFrame(loop);
    };
    const start = () => { if (!raf && inView && !document.hidden) raf = requestAnimationFrame(loop); };
    const stop = () => { if (raf) { cancelAnimationFrame(raf); raf = 0; } };
    if ('IntersectionObserver' in window) {
      new IntersectionObserver((entries) => {
        inView = entries[0]?.isIntersecting ?? true;
        inView ? start() : stop();
      }, { rootMargin: '120px 0px' }).observe(canvas);
    }
    document.addEventListener('visibilitychange', () => (document.hidden ? stop() : start()));
    start();
    window.addEventListener('beforeunload', stop);
  }

  /* 2. Authentic Supported AI Coding Apps Marquee (Official Brand SVGs) */
  function initMarquee() {
    const track = document.getElementById('marqueeTrack');
    if (!track) return;
    const apps = [
      ['Antigravity', 'assets/brands/antigravity.svg'],
      ['OpenAI Codex', 'assets/brands/openai-dark.svg'],
      ['Claude Code', 'assets/brands/claude.svg'],
      ['DeepSeek (dsh)', 'assets/brands/deepseek.svg'],
      ['OpenCode', 'assets/brands/opencode-dark.svg'],
      ['WorkBuddy', 'assets/brands/workbuddy.svg'],
    ];
    const row = apps.map(([name, src]) => `<span class="eco-logo"><span class="eco-badge"><img src="${src}" alt="" width="18" height="18" loading="eager" /></span><span>${name}</span></span>`).join('');
    track.innerHTML = row + row + row;
  }

  /* 3. Bilingual Dictionary */
  const EN = {
    navProduct: 'Product', navDocs: 'Docs', navDev: 'Developers', navPricing: 'Pricing',
    navDownloadBtn: 'Download', heroTitle: 'Step away,<br/>stay in control.',
    heroSub: 'Command your local coding workstation from your phone, end-to-end encrypted.',
    heroCta: 'Download Free ↗', heroSecondary: 'See how it feels',
    lcTitle: 'Not remote desktop. Built for your thumb.',
    stGovern: 'Approve', stDispatch: 'Voice', stSessions: 'Resume', stPreview: 'Preview',
    archTitle: 'One architecture.<br/>Secure and effortless.',
    archDesc: 'Code stays on your computer. Keys stay on your devices. Relays only move ciphertext with zero public ports.',
    svgPhone: 'Your Phone (5G / Wi-Fi)', svgPhoneAct1: 'Voice · Diff · Approve', svgPhoneAct2: 'Preview desktop localhost',
    svgPhoneKey: 'Keys stored locally only', svgLink1a: 'E2E Encrypted', svgLink1b: 'Ciphertext only',
    svgRelay: 'Relay Server', svgRelaySafe: '0 Keys · 0 Code · 0 Plaintext',
    svgLink2a: 'Outbound Tunnel', svgLink2b: 'No public IP needed',
    svgDesk: 'Your Workstation', svgBridge: 'MeshDesk AI Desktop', svgMore: 'DeepSeek · More', svgSandbox: 'Authorized workspace dirs only',
    c1Title: 'Direct to your local tools', c1Desc: 'Reuse desktop logins and sessions, or install missing CLIs in one click.',
    c2Title: 'Zero-knowledge encryption', c2Desc: '120s one-time QR key exchange. Relays never store keys or plaintext.',
    c3Title: 'Zero exposed ports', c3Desc: 'Outbound reverse tunnel lets you approve commands, commit diffs, and preview localhost over 5G.',
    dlTitle: 'Ready in 30 seconds.<br/>Scan once to connect.',
    routeMirror: 'China Mirror', routeGithub: 'GitHub', recBadge: 'This device',
    dlWinSpec: 'Portable .exe · built-in CLI manager', dlWinBtn: 'Download Windows ↗',
    dlAndSpec: 'Standalone APK · offline voice & 5G preview', dlAndBtn: 'Download Android APK ↗',
    dlMacSpec: 'Native desktop .app.zip bundle', dlMacBtn: 'Download macOS ↗',
    dlLinSpec: 'Native desktop & headless CLI mode', dlLinBtn: 'Download Linux ↗',
    dlTip: 'Unsigned Windows open-source build: click "More info → Run anyway" on first run if SmartScreen appears.',
    dlAll: 'All releases & SHA-256 ↗',
    cloudTitle: 'Free to self-host,<br/>or use Cloud Relay.',
    cloudSub: 'LAN and self-hosted relays are free forever. Want zero VPS ops? Connect via our managed relay.',
    tFreeTitle: 'Self-Host', tFreeSub: 'For developers with their own Linux VPS or LAN workflow', tFreeUnit: '/ forever free',
    tf1: 'Direct LAN connection, zero accounts', tf2: 'One-line Ubuntu relay setup in 30s', tf3: '100% Apache-2.0 open source for auditing',
    cmdTabSecret: 'Self-Host Secret', cmdTabManaged: 'Managed mdk1.*', copyBtn: 'Copy', tFreeCta: 'Browse GitHub Source ↗',
    tCloudTitle: 'Cloud Relay', tCloudBadge: 'Recommended', tCloudSub: 'Zero servers or TLS certs — connect over 5G in seconds', tCloudUnit: '/ mo · Early Bird',
    tc1: 'Paste mdk1.* token for instant 5G access', tc2: 'Low-latency official node (relay.meshdeskai.com)',
    tc3: 'Multi-host online quotas on one token', tc4: 'Same zero-knowledge E2EE: zero keys, zero plaintext',
    tCloudCta: 'Request Trial Token ↗', tIosCta: 'iOS Waitlist',
    kpi1: 'End-to-end encrypted · Zero plaintext', kpi2: 'Code stays local · Open-source auditable', kpi3: 'Zero exposed ports · Scan to connect',
    ctaFinal: 'Away from your desk,<br/><span>code keeps shipping.</span>',
  };

  const ZH = {};
  document.querySelectorAll('[data-i18n]').forEach((el) => {
    ZH[el.dataset.i18n] = el.namespaceURI === 'http://www.w3.org/2000/svg' ? el.textContent : el.innerHTML;
  });
  let currentLang = localStorage.getItem('meshdesk_lang') || ((navigator.language || '').toLowerCase().startsWith('zh') ? 'zh' : 'en');
  let activeStage = 'govern';
  let demoApproved = false;
  let stageTimer = null;

  const STAGES = {
    govern: { idx: 0, zh: { title: '审批', summary: '高危命令，手机点一下才执行。', desc: '改完代码先看差异，确认没问题再放行运行与提交。', cta: '立即下载 ↗', href: '#download' }, en: { title: 'Approve', summary: 'Nothing risky runs until you tap yes.', desc: 'Inspect diffs and shell commands cleanly before execution.', cta: 'Download ↗', href: '#download' } },
    dispatch: { idx: 1, zh: { title: '语音', summary: '按住说话，路上直接派活。', desc: '本地离线识别，不传云端，中英文代码混说都准确。', cta: '下载 Android ↗', href: '#download' }, en: { title: 'Voice', summary: 'Hold to speak. Tasks start immediately.', desc: 'On-device offline ASR for mixed code and natural speech.', cta: 'Get Android ↗', href: '#download' } },
    sessions: { idx: 2, zh: { title: '续聊', summary: '电脑上写到一半，手机接着聊。', desc: '自动同步本机所有工作区会话，一个入口管全部工具。', cta: '查看架构 ↗', href: '#architecture' }, en: { title: 'Resume', summary: 'Pick up any desktop session anywhere.', desc: 'Every local workspace thread stays synced and ready.', cta: 'Architecture ↗', href: '#architecture' } },
    preview: { idx: 3, zh: { title: '预览', summary: '5G 下直接打开电脑的 localhost。', desc: '不用配内网穿透、不暴露端口，点链接就能预览页面效果。', cta: '了解中继 ↗', href: '#cloud' }, en: { title: 'Preview', summary: 'Open desktop localhost over 5G safely.', desc: 'Tap any dev server link to preview over your encrypted tunnel.', cta: 'Cloud Relay ↗', href: '#cloud' } },
  };

  function renderStageVisual(stage) {
    const box = document.getElementById('lcVisual');
    if (!box) return;
    const zh = currentLang === 'zh';
    if (stage === 'govern') {
      const btnText = demoApproved ? (zh ? '✓ 已放行' : '✓ Approved') : (zh ? '批准执行' : 'Approve');
      box.innerHTML = `
        <div class="lc-shot-wrap">
          <img class="lc-phone-hero" src="assets/mobile-chat.png" alt="MeshDesk approval" />
          <div class="lc-mini-action">
            <div class="lc-approve-box ${demoApproved ? 'approved' : ''}">
              <div class="lc-approve-label">${demoApproved ? (zh ? '已安全提交' : 'Committed') : (zh ? '等待确认命令' : 'Pending approval')}</div>
              <div class="lc-cmd">git commit -m "fix: timeout"</div>
              <div class="lc-approve-btns">
                <button id="lcApproveBtn" class="btn btn-primary btn-sm" type="button">${btnText}</button>
                ${demoApproved ? `<button id="lcReplayBtn" class="btn btn-secondary btn-sm" type="button">${zh ? '重置' : 'Reset'}</button>` : ''}
              </div>
            </div>
          </div>
        </div>`;
      document.getElementById('lcApproveBtn')?.addEventListener('click', () => { demoApproved = true; renderStageVisual('govern'); });
      document.getElementById('lcReplayBtn')?.addEventListener('click', () => { demoApproved = false; renderStageVisual('govern'); });
      return;
    }
    const imgMap = {
      dispatch: ['assets/mobile-voice.png', 'MeshDesk voice'],
      sessions: ['assets/mobile-sessions.png', 'MeshDesk sessions'],
      preview: ['assets/mobile-chat.png', 'MeshDesk preview'],
    };
    const [src, alt] = imgMap[stage] || imgMap.sessions;
    box.innerHTML = `<img class="lc-phone-hero" src="${src}" alt="${alt}" />`;
  }

  function setStage(stage, animate = true) {
    activeStage = STAGES[stage] ? stage : 'govern';
    const meta = STAGES[activeStage];
    document.querySelectorAll('.lc-step').forEach((b) => b.classList.toggle('active', b.dataset.stage === activeStage));
    const ind = document.getElementById('lcIndicator');
    if (ind) ind.style.transform = `translateY(calc(${meta.idx} * (100% + 8px)))`;
    const copyEl = document.getElementById('lcCopy');
    const visEl = document.getElementById('lcVisual');
    const apply = () => {
      const d = meta[currentLang === 'zh' ? 'zh' : 'en'];
      const set = (id, v) => { const el = document.getElementById(id); if (el) el.textContent = v; };
      set('lcStageTitle', d.title); set('lcStageSummary', d.summary); set('lcStageDesc', d.desc);
      const a = document.getElementById('lcStageBtn');
      if (a) { a.textContent = d.cta; a.setAttribute('href', d.href); }
      renderStageVisual(activeStage);
    };
    if (!animate || !copyEl || !visEl) { apply(); return; }
    clearTimeout(stageTimer);
    copyEl.classList.add('switching'); visEl.classList.add('switching');
    stageTimer = setTimeout(() => {
      apply();
      requestAnimationFrame(() => { copyEl.classList.remove('switching'); visEl.classList.remove('switching'); });
    }, 150);
  }

  function initScrollReveal() {
    const els = Array.from(document.querySelectorAll('.reveal'));
    const activate = (el) => {
      if (el.classList.contains('is-in')) return;
      el.classList.add('is-in');
      el.querySelectorAll?.('[data-count]').forEach((numEl) => {
        if (numEl.dataset.counted) return;
        numEl.dataset.counted = '1';
        const target = Number(numEl.dataset.count) || 0, suffix = numEl.dataset.suffix || '';
        if (target <= 0) { numEl.textContent = '0' + suffix; return; }
        const start = performance.now();
        const tick = (now) => {
          const p = Math.min(1, (now - start) / 650);
          numEl.textContent = Math.round(target * (1 - Math.pow(1 - p, 3))) + suffix;
          if (p < 1) requestAnimationFrame(tick);
        };
        requestAnimationFrame(tick);
      });
    };
    if (window.innerWidth <= 760 || !('IntersectionObserver' in window)) {
      els.forEach(activate);
      return;
    }
    const vh = window.innerHeight || 900;
    const io = new IntersectionObserver((entries) => {
      entries.forEach((en) => { if (en.isIntersecting) { activate(en.target); io.unobserve(en.target); } });
    }, { threshold: 0.01, rootMargin: '180px 0px' });
    els.forEach((el) => {
      if (el.getBoundingClientRect().top < vh * 1.15) activate(el);
      else io.observe(el);
    });
  }

  let navRaf = 0, lastNavSurface = '';
  function syncNavTheme() {
    if (navRaf) return;
    navRaf = requestAnimationFrame(() => {
      navRaf = 0;
      const navWrap = document.getElementById('navWrap'), lightBand = document.getElementById('lightBand');
      if (!navWrap || !lightBand) return;
      const rect = lightBand.getBoundingClientRect();
      const next = (rect.top <= 76 && rect.bottom > 76) ? 'light' : 'dark';
      if (next !== lastNavSurface) { lastNavSurface = next; navWrap.dataset.surface = next; }
    });
  }

  function initLinkPrefetch() {
    const seen = new Set();
    const warm = (a) => {
      const href = a?.getAttribute('href');
      if (!href || !href.startsWith('/') || href.startsWith('/#') || seen.has(href)) return;
      seen.add(href);
      const link = document.createElement('link');
      link.rel = 'prefetch'; link.as = 'document'; link.href = href;
      document.head.appendChild(link);
    };
    document.querySelectorAll('a[href^="/"]').forEach((a) => {
      a.addEventListener('pointerenter', () => warm(a), { once: true, passive: true });
      a.addEventListener('touchstart', () => warm(a), { once: true, passive: true });
    });
  }

  const GITHUB_DL = 'https://github.com/fjl-gj/meshdesk/releases/latest/download/';
  const CUSTOM_DL = 'https://dl.meshdeskai.com/latest/';
  let routeMode = (navigator.language || '').toLowerCase().startsWith('zh') ? 'mirror' : 'github';

  function applyDownloadRoute(mode) {
    routeMode = mode;
    document.querySelectorAll('.route-btn').forEach((b) => b.classList.toggle('active', b.dataset.route === mode));
    const base = mode === 'mirror' ? CUSTOM_DL : GITHUB_DL;
    document.querySelectorAll('.dl-link[data-asset]').forEach((a) => { a.href = base + a.dataset.asset; });
  }

  function highlightCurrentPlatform() {
    const ua = navigator.userAgent.toLowerCase();
    const p = ua.includes('android') ? 'android' : (ua.includes('mac') ? 'macos' : (ua.includes('linux') ? 'linux' : 'windows'));
    const labels = { windows: 'Windows', android: 'Android', macos: 'macOS', linux: 'Linux' };
    document.querySelectorAll('.dl-card').forEach((card) => {
      const match = card.dataset.platform === p;
      card.classList.toggle('featured', match);
      if (match) {
        const heroBtn = document.getElementById('heroPrimaryBtn');
        if (heroBtn) heroBtn.textContent = currentLang === 'zh' ? `下载 ${labels[p]} 版 ↗` : `Download for ${labels[p]} ↗`;
      }
    });
  }

  function applyLang(lang) {
    currentLang = lang; localStorage.setItem('meshdesk_lang', lang);
    document.documentElement.lang = lang === 'zh' ? 'zh-CN' : 'en';
    document.querySelectorAll('[data-i18n]').forEach((el) => {
      const val = (lang === 'zh' ? ZH[el.dataset.i18n] : EN[el.dataset.i18n]) || ZH[el.dataset.i18n];
      if (!val) return;
      if (el.namespaceURI === 'http://www.w3.org/2000/svg') el.textContent = val;
      else el.innerHTML = val;
    });
    const tog = document.getElementById('langToggle');
    if (tog) tog.textContent = lang === 'zh' ? 'EN' : '中文';
    highlightCurrentPlatform(); setStage(activeStage, false);
  }

  document.getElementById('langToggle')?.addEventListener('click', () => applyLang(currentLang === 'zh' ? 'en' : 'zh'));
  document.querySelectorAll('.route-btn').forEach((b) => b.addEventListener('click', () => applyDownloadRoute(b.dataset.route)));
  document.querySelectorAll('.lc-step').forEach((b) => b.addEventListener('click', () => setStage(b.dataset.stage, true)));
  document.getElementById('copyRelayCmd')?.addEventListener('click', async (e) => {
    const btn = e.currentTarget;
    try {
      await navigator.clipboard.writeText(document.getElementById('relayCmd')?.textContent || '');
      btn.textContent = currentLang === 'zh' ? '已复制' : 'Copied';
      setTimeout(() => { btn.textContent = currentLang === 'zh' ? '复制' : 'Copy'; }, 1400);
    } catch (_) {}
  });
  document.querySelectorAll('.copy-code').forEach((btn) => {
    btn.addEventListener('click', async () => {
      const pre = btn.closest('.code-wrap')?.querySelector('.code-pre');
      if (!pre) return;
      try {
        await navigator.clipboard.writeText(pre.textContent || '');
        const old = btn.textContent;
        btn.textContent = currentLang === 'zh' ? '已复制' : 'Copied';
        setTimeout(() => { btn.textContent = old; }, 1400);
      } catch (_) {}
    });
  });
  window.addEventListener('scroll', syncNavTheme, { passive: true });

  function initMobileMenu() {
    const btn = document.getElementById('navMenuBtn');
    const wrap = document.getElementById('navWrap');
    const nav = wrap?.querySelector('.nav-links');
    if (!btn || !wrap || !nav) return;
    const drawer = document.createElement('div');
    drawer.id = 'mobileDrawer';
    drawer.className = 'mobile-drawer';
    drawer.setAttribute('aria-hidden', 'true');
    const links = Array.from(nav.querySelectorAll('a')).map((a) => {
      const cur = a.getAttribute('aria-current') === 'page' ? ' aria-current="page"' : '';
      const key = a.dataset.i18n ? ` data-i18n="${a.dataset.i18n}"` : '';
      return `<a href="${a.getAttribute('href')}"${cur}${key}>${a.textContent}</a>`;
    }).join('');
    const dlHref = wrap.querySelector('.nav-dl')?.getAttribute('href') || '/#download';
    drawer.innerHTML = `<nav class="m-nav-links">${links}</nav><div class="m-nav-actions"><a class="btn btn-secondary btn-sm btn-full" href="https://github.com/fjl-gj/meshdesk" target="_blank" rel="noopener">GitHub ↗</a><a class="btn btn-primary btn-sm btn-full" href="${dlHref}" data-i18n="navDownloadBtn">免费下载</a></div>`;
    wrap.appendChild(drawer);
    const setOpen = (open) => {
      wrap.classList.toggle('menu-open', open);
      btn.setAttribute('aria-expanded', open ? 'true' : 'false');
      drawer.setAttribute('aria-hidden', open ? 'false' : 'true');
    };
    btn.addEventListener('click', (e) => { e.stopPropagation(); setOpen(!wrap.classList.contains('menu-open')); });
    drawer.querySelectorAll('a').forEach((a) => a.addEventListener('click', () => setOpen(false)));
    document.addEventListener('click', (e) => { if (wrap.classList.contains('menu-open') && !wrap.contains(e.target)) setOpen(false); });
    document.addEventListener('keydown', (e) => { if (e.key === 'Escape') setOpen(false); });
  }

  initMobileMenu();
  initLinkPrefetch();
  initMeshGlobe('heroWave', false); initMeshGlobe('ctaWave', true); initMarquee();
  initScrollReveal(); applyLang(currentLang); applyDownloadRoute(routeMode); syncNavTheme();
  const verBadge = document.getElementById('versionBadge');
  if (verBadge) {
    window.addEventListener('load', () => {
      const ctrl = new AbortController();
      setTimeout(() => ctrl.abort(), 2500);
      fetch('https://dl.meshdeskai.com/latest/release-manifest.json', { signal: ctrl.signal })
        .then((r) => (r.ok ? r.json() : null))
        .then((d) => { if (d?.tag) verBadge.textContent = d.tag; })
        .catch(() => {});
    }, { once: true });
  }
})();
