(() => {
  /* 1. Silky 60fps Optical Wave with Smooth Mouse Parallax */
  function initOpticalWave(canvasId, compact = false) {
    const canvas = document.getElementById(canvasId);
    if (!canvas) return;
    const ctx = canvas.getContext('2d');
    const reduced = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    let w = 0, h = 0, raf = 0;
    let targetY = 0, curY = 0;

    if (!compact && !reduced) {
      window.addEventListener('pointermove', (e) => {
        targetY = ((e.clientY / Math.max(1, window.innerHeight)) - 0.5) * 32;
      }, { passive: true });
    }

    function resize() {
      const rect = canvas.getBoundingClientRect();
      const dpr = Math.min(window.devicePixelRatio || 1, 2);
      w = Math.max(1, rect.width);
      h = Math.max(1, rect.height);
      canvas.width = Math.round(w * dpr);
      canvas.height = Math.round(h * dpr);
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    }

    function draw(t) {
      curY += (targetY - curY) * 0.045;
      ctx.clearRect(0, 0, w, h);
      const strands = compact ? 13 : 20;
      const cols = compact ? 48 : 88;
      const cy = h * 0.5 + curY;

      for (let s = 0; s < strands; s++) {
        const sn = (s / (strands - 1)) * 2 - 1;
        for (let i = 0; i < cols; i++) {
          const u = i / (cols - 1);
          const x = u * w;
          const pinch = Math.sin(u * Math.PI * 1.55 - 0.45);
          const env = compact
            ? Math.sin(u * Math.PI) * (h * 0.34)
            : (0.12 + 0.88 * Math.abs(pinch)) * (h * 0.33);
          const wave = Math.sin(u * 4.4 - t * 0.42 + sn * 1.6) * (compact ? 10 : 18)
                     + Math.cos(u * 2.1 + t * 0.25 - sn) * (compact ? 4 : 8);
          const y = cy + sn * env + wave * (1 - Math.abs(sn) * 0.4);
          const fadeL = compact ? 1 : Math.min(1, Math.max(0.06, (x - w * 0.14) / (w * 0.62)));
          const alpha = (0.14 + 0.68 * (1 - Math.abs(sn) * 0.52)) * fadeL * (0.72 + 0.28 * Math.sin(u * 7 + s + t * 0.8));
          const r = (i % 7 === 0 && s % 2 === 0) ? 1.75 : 1.1;

          ctx.fillStyle = `rgba(127, 200, 255, ${alpha.toFixed(3)})`;
          ctx.beginPath();
          ctx.arc(x, y, r, 0, Math.PI * 2);
          ctx.fill();
        }
      }
    }

    resize();
    window.addEventListener('resize', resize, { passive: true });
    if (reduced) { draw(1.2); return; }
    const loop = (now) => { draw(now * 0.001); raf = requestAnimationFrame(loop); };
    raf = requestAnimationFrame(loop);
    window.addEventListener('beforeunload', () => cancelAnimationFrame(raf));
  }

  /* 2. Minimal Human Copy (ZH / EN) */
  const EN = {
    navWorkflow: 'Experience', navArch: 'How it works', navDownload: 'Download', navCloud: 'Cloud Relay',
    navDownloadBtn: 'Download', heroTitle: 'Step away,<br/>stay in control.',
    heroSub: 'Command your local coding workstation from your phone, end-to-end encrypted.',
    heroCta: 'Download Free ↗', heroSecondary: 'See how it feels',
    lcTitle: 'Not remote desktop. Built for your thumb.',
    stGovern: 'Approve', stDispatch: 'Voice', stSessions: 'Resume', stPreview: 'Preview',
    archTitle: 'Three essentials,<br/>done right.',
    archDesc: 'Code stays on your computer. Keys stay on your devices. Relays only move ciphertext.',
    c1Title: 'Direct to your local tools', c1Desc: 'Reuse existing desktop accounts and sessions, or install missing CLIs in one click.',
    c2Title: 'Zero-knowledge relay', c2Desc: 'Scan once to pair. The relay server stores zero keys and reads zero plaintext.',
    c3Title: 'Speak, review, ship', c3Desc: 'Offline voice input, clean code diffs, and encrypted 5G localhost previews.',
    dlTitle: 'Ready in 30 seconds.<br/>Scan once to connect.',
    routeMirror: 'China Mirror', routeGithub: 'GitHub', recBadge: 'This device', dlBtn: 'Download ↗',
    cloudTitle: 'Free to self-host,<br/>or use our HK relay.',
    cloudSub: 'LAN and self-hosted relays are free forever. Want zero setup? Connect via Hong Kong.',
    tFreeTitle: 'Self-Host', tFreeUnit: '/ forever free',
    tf1: 'Direct LAN connection, zero login', tf2: 'One-line Ubuntu relay setup', tf3: '100% Apache-2.0 open source',
    tFreeCta: 'GitHub Source ↗',
    tCloudTitle: 'Hong Kong Relay', tCloudUnit: '/ mo · Early Bird',
    tc1: 'Paste token, connect over 5G in 30s', tc2: 'Low-latency Hong Kong routing', tc3: 'Same zero-knowledge encryption',
    tCloudCta: 'Request Trial ↗', tIosCta: 'iOS Waitlist', copyBtn: 'Copy',
    kpi1: 'Keys on server', kpi2: 'Native local tools', kpi3: 'Install to paired',
    ctaFinal: 'Away from your desk,<br/><span>code keeps shipping.</span>',
    e2eeTry: 'Try real E2EE in browser ↗', e2eeRoll: 'Rotate key & re-encrypt',
    e2eeCol1: '1. Phone (Plaintext)', e2eeCol2: '2. HK Relay (Real AES-256-GCM)', e2eeCol3: '3. Desktop (Decrypted)',
    cmdTabSecret: 'Self-Host Secret', cmdTabManaged: 'Managed mdk1.*',
  };

  const ZH = {};
  document.querySelectorAll('[data-i18n]').forEach((el) => { ZH[el.dataset.i18n] = el.innerHTML; });
  let currentLang = localStorage.getItem('meshdesk_lang') || ((navigator.language || '').toLowerCase().startsWith('zh') ? 'zh' : 'en');
  let activeStage = 'govern';
  let demoApproved = false;
  let stageSwitchTimer = null;

  const STAGES = {
    govern: {
      zh: { title: '审批', summary: '高危命令，手机点一下才执行。', desc: '改完代码先看差异，确认没问题再放行运行与提交。', cta: '立即下载 ↗', href: '#download' },
      en: { title: 'Approve', summary: 'Nothing risky runs until you tap yes.', desc: 'Inspect diffs and shell commands cleanly from your phone before execution.', cta: 'Download ↗', href: '#download' },
    },
    dispatch: {
      zh: { title: '语音', summary: '按住说话，路上直接派活。', desc: '本地离线识别，不传云端，中英文代码混说都准确。', cta: '下载 Android ↗', href: '#download' },
      en: { title: 'Voice', summary: 'Hold to speak. Tasks start immediately.', desc: 'On-device offline speech recognition that handles mixed code and natural language.', cta: 'Get Android ↗', href: '#download' },
    },
    sessions: {
      zh: { title: '续聊', summary: '电脑上写到一半，手机接着聊。', desc: '自动同步本机所有工作区会话，一个入口管全部工具。', cta: '查看原理 ↗', href: '#architecture' },
      en: { title: 'Resume', summary: 'Pick up any desktop session anywhere.', desc: 'Every local workspace thread stays synced and ready to continue on mobile.', cta: 'How it works ↗', href: '#architecture' },
    },
    preview: {
      zh: { title: '预览', summary: '5G 下直接打开电脑的 localhost。', desc: '不用配内网穿透、不暴露端口，点链接就能预览页面效果。', cta: '了解中继 ↗', href: '#cloud' },
      en: { title: 'Preview', summary: 'Open desktop localhost over 5G safely.', desc: 'Tap any dev server link in chat to preview through your encrypted tunnel.', cta: 'Cloud Relay ↗', href: '#cloud' },
    },
  };

  function renderStageVisual(stage) {
    const box = document.getElementById('lcVisual');
    if (!box) return;
    const zh = currentLang === 'zh';
    if (stage === 'govern') {
      const btnText = demoApproved ? (zh ? '✓ 已放行并提交' : '✓ Approved') : (zh ? '批准执行' : 'Approve');
      box.innerHTML = `
        <div class="lc-shot-wrap">
          <img class="lc-phone-hero" src="assets/mobile-chat.png" alt="MeshDesk approval chat" />
          <div class="lc-mini-action">
            <div class="lc-approve-box ${demoApproved ? 'approved' : ''}">
              <div class="lc-approve-label">${demoApproved ? (zh ? '已安全提交' : 'Committed') : (zh ? '等待确认命令' : 'Pending approval')}</div>
              <div class="lc-cmd">go test ./... &amp;&amp; git commit</div>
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
      dispatch: ['assets/mobile-voice.png', 'MeshDesk voice dispatch'],
      sessions: ['assets/mobile-sessions.png', 'MeshDesk multi-agent sessions'],
      preview: ['assets/mobile-chat.png', 'MeshDesk 5G localhost preview'],
    };
    const [src, alt] = imgMap[stage] || imgMap.sessions;
    box.innerHTML = `<img class="lc-phone-hero solo" src="${src}" alt="${alt}" />`;
  }

  function setStage(stage, animate = true) {
    activeStage = STAGES[stage] ? stage : 'govern';
    document.querySelectorAll('.lc-step').forEach((b) => b.classList.toggle('active', b.dataset.stage === activeStage));
    const copyEl = document.getElementById('lcCopy');
    const visEl = document.getElementById('lcVisual');
    const apply = () => {
      const d = STAGES[activeStage][currentLang === 'zh' ? 'zh' : 'en'];
      const set = (id, v) => { const el = document.getElementById(id); if (el) el.textContent = v; };
      set('lcStageTitle', d.title); set('lcStageSummary', d.summary); set('lcStageDesc', d.desc);
      const a = document.getElementById('lcStageBtn');
      if (a) { a.textContent = d.cta; a.setAttribute('href', d.href); }
      renderStageVisual(activeStage);
    };
    if (!animate || !copyEl || !visEl) { apply(); return; }
    clearTimeout(stageSwitchTimer);
    copyEl.classList.add('switching'); visEl.classList.add('switching');
    stageSwitchTimer = setTimeout(() => {
      apply();
      requestAnimationFrame(() => { copyEl.classList.remove('switching'); visEl.classList.remove('switching'); });
    }, 150);
  }

  /* 3. Scroll Reveal, KPI Counter & Adaptive Navbar */
  function initScrollReveal() {
    const els = document.querySelectorAll('.reveal');
    if (!('IntersectionObserver' in window)) { els.forEach((e) => e.classList.add('is-in')); return; }
    const io = new IntersectionObserver((entries) => {
      entries.forEach((en) => {
        if (!en.isIntersecting) return;
        en.target.classList.add('is-in');
        en.target.querySelectorAll?.('[data-count]').forEach((numEl) => {
          if (numEl.dataset.counted) return;
          numEl.dataset.counted = '1';
          const target = Number(numEl.dataset.count) || 0;
          const suffix = numEl.dataset.suffix || '';
          if (target <= 0) { numEl.textContent = '0' + suffix; return; }
          const start = performance.now();
          const tick = (now) => {
            const p = Math.min(1, (now - start) / 720);
            const eased = 1 - Math.pow(1 - p, 3);
            numEl.textContent = Math.round(target * eased) + suffix;
            if (p < 1) requestAnimationFrame(tick);
          };
          requestAnimationFrame(tick);
        });
        io.unobserve(en.target);
      });
    }, { threshold: 0.14 });
    els.forEach((e) => io.observe(e));
  }

  function syncNavTheme() {
    const navWrap = document.getElementById('navWrap');
    const lightBand = document.getElementById('lightBand');
    if (!navWrap || !lightBand) return;
    const rect = lightBand.getBoundingClientRect();
    navWrap.dataset.surface = (rect.top <= 76 && rect.bottom > 76) ? 'light' : 'dark';
  }

  const GITHUB_DL = 'https://github.com/fjl-gj/meshdesk/releases/latest/download/';
  const CUSTOM_DL = 'https://dl.meshdeskai.com/latest/';
  let routeMode = (navigator.language || '').toLowerCase().startsWith('zh') ? 'mirror' : 'github';

  function applyDownloadRoute(mode) {
    routeMode = mode;
    document.querySelectorAll('.route-btn').forEach((b) => b.classList.toggle('active', b.dataset.route === mode));
    const base = mode === 'mirror' ? CUSTOM_DL : GITHUB_DL;
    document.querySelectorAll('.dl-link[data-asset]').forEach((a) => { a.href = base + a.dataset.asset; });
    const cmd = document.getElementById('relayCmd');
    if (cmd) cmd.textContent = `curl -fSL ${base}install-relay-ubuntu.sh -o /tmp/r.sh && sudo bash /tmp/r.sh 9443 <SECRET>`;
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
      if (val) el.innerHTML = val;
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
  window.addEventListener('scroll', syncNavTheme, { passive: true });

  initOpticalWave('heroWave', false); initOpticalWave('ctaWave', true);
  initScrollReveal(); applyLang(currentLang); applyDownloadRoute(routeMode); syncNavTheme();
  fetch('https://dl.meshdeskai.com/latest/release-manifest.json').then(r => r.ok ? r.json() : null).then(d => {
    if (d?.tag) { const b = document.getElementById('versionBadge'); if (b) b.textContent = d.tag; }
  }).catch(() => {});
})();
