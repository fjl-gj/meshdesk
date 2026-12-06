(() => {
  const EN = {
    navPreview: 'Interface',
    navWhy: 'Capabilities',
    navDownload: 'Download',
    navCloud: 'Cloud Relay',
    kicker: 'Apache-2.0 Open Source · X25519 + AES-256-GCM Zero-Knowledge E2EE',
    heroTitle: 'Control Local AI Coding<br/>From Your Phone',
    heroLead: 'Skip laggy remote desktops. Connect natively to local AI agents to dispatch voice tasks, approve risky commands, inspect diffs, and commit safely.',
    heroCta: 'Download Free',
    heroCloud: 'Managed HK Cloud Relay',
    heroPlatforms: 'Windows · macOS · Linux · Android',
    routeMirror: 'China Mirror',
    routeGithub: 'GitHub',
    prevEyebrow: 'REAL INTERFACE',
    prevTitle: 'Built for Mobile Coding, Not a Shrunk Remote Desktop.',
    prevDesc: 'An OLED dark command center crafted for commutes and on-call fixes — track tool calls, inspect diffs, and code by voice.',
    shot1Title: 'Unified Multi-Agent Hub',
    shot1Desc: 'Auto-syncs desktop sessions grouped by workspace directory so you can resume anywhere.',
    shot2Title: 'Live Tool Traces & HITL Approval',
    shot2Desc: 'Stream reasoning, shell execution, and diffs in real time with one-tap command approvals.',
    shot3Title: 'Offline Voice Coding · SenseVoiceSmall',
    shot3Desc: 'On-device speech recognition with zero cloud voice APIs — hold to speak and dispatch.',
    b5Title: '5G Encrypted Localhost Preview',
    b5Desc: 'Tap localhost:3000 in chat to preview dev servers over the encrypted tunnel with zero public ports.',
    recBadge: 'Recommended',
    stageWait: 'Awaiting Approval',
    stageDone: 'Committed · E2EE',
    mockPhone: 'Mobile · 5G',
    mockPrompt: '“Fix login timeout, run tests, then commit.”',
    mockHitl: 'Approve Shell Command',
    mockHitlDone: 'Approved & Signed',
    mockApprove: 'Tap to Approve',
    mockApproved: '✓ Approved',
    deskPending: 'Local sandbox ready',
    deskRunning: 'Decrypting & running tests...',
    deskDone: 'Committed [9c41e2] · 0 keys on relay',
    replay: 'Replay',
    whyEyebrow: 'CAPABILITIES',
    whyTitle: 'Native Agent Protocols, Never Laggy Remote Desktops.',
    b1Title: 'One Phone for Every Local Coding Agent',
    b1Desc: 'Connects directly via ACP & App-Server to reuse your existing desktop sessions and subscriptions.',
    b2Title: 'Zero-Knowledge Relay, Pure E2EE',
    b2Desc: '120s one-time QR key exchange. Prompts, diffs, and code decrypt strictly on your own devices.',
    flowPhone: 'Phone',
    flowDesk: 'Desktop',
    b3Title: 'Voice Dispatch · Landscape Diff · Local Commit',
    b3Desc: 'Hold to talk, approve high-risk commands with one tap, review diffs cleanly, and commit locally.',
    b4Title: 'Encrypted Project Shell + Read-Only Gateway',
    b4Desc: 'Built-in E2EE terminal & SSH vault, plus a 127.0.0.1 read-only OpenRouter-compatible gateway.',
    dlEyebrow: 'DOWNLOAD',
    dlTitle: 'Installed in 30 Seconds. Scan to Connect.',
    dlBtn: 'Download',
    dlReleases: 'Releases',
    dlTip: 'Unsigned Windows open-source build: click "More info -> Run anyway" on first launch if SmartScreen appears.',
    cloudEyebrow: 'SELF-HOST OR MANAGED',
    cloudTitle: 'Free Forever to Self-Host. Optional High-Speed Cloud Relay.',
    tFreeTitle: 'Self-Host Open Source',
    tFreeUnit: '/ forever free',
    tf1: '· Unlimited LAN direct access, zero login',
    tf2: '· Single-port Linux zero-knowledge relay script',
    tf3: '· Apache-2.0 source for auditing & custom builds',
    tFreeCta: 'Browse GitHub Source',
    tCloudTitle: 'MeshDesk Cloud Managed Relay',
    tCloudUnit: '/ mo ($4.9/mo · Early Bird)',
    tc1: '· Zero VPS or TLS setup — 30s 5G connection',
    tc2: '· Low-latency Hong Kong / Singapore failover nodes',
    tc3: '· Same E2EE guarantee: zero keys, zero plaintext',
    tCloudCta: 'Request Early Access',
    tIosCta: 'iOS / PWA Waitlist',
    copyBtn: 'Copy',
  };

  const ZH = {
    stageDone: '已安全提交 · E2EE',
    mockHitlDone: '已签名批准',
    mockApproved: '✓ 已批准执行',
    deskRunning: '本机解密并运行测试...',
    deskDone: '已提交 [9c41e2] · 中继零密钥',
  };
  document.querySelectorAll('[data-i18n]').forEach((el) => {
    ZH[el.dataset.i18n] = el.innerHTML;
  });

  const GITHUB_DL = 'https://github.com/fjl-gj/meshdesk/releases/latest/download/';
  const CUSTOM_DL = 'https://dl.meshdeskai.com/latest/';
  let mirrorDl = CUSTOM_DL;
  let routeMode = (navigator.language || '').toLowerCase().startsWith('zh') ? 'mirror' : 'github';
  let currentLang = localStorage.getItem('meshdesk_lang') ||
    ((navigator.language || '').toLowerCase().startsWith('zh') ? 'zh' : 'en');
  let demoApproved = false;
  let demoTimer = null;

  const t = (key) => (currentLang === 'zh' ? ZH[key] : EN[key]) || ZH[key] || '';

  function applyLang(lang) {
    currentLang = lang;
    localStorage.setItem('meshdesk_lang', lang);
    document.documentElement.lang = lang === 'zh' ? 'zh-CN' : 'en';
    document.querySelectorAll('[data-i18n]').forEach((el) => {
      const val = t(el.dataset.i18n);
      if (val) el.innerHTML = val;
    });
    const toggle = document.getElementById('langToggle');
    if (toggle) toggle.textContent = lang === 'zh' ? 'EN' : '中文';
    if (demoApproved) renderApprovedState();
  }

  function applyDownloadRoute(mode) {
    routeMode = mode;
    document.querySelectorAll('.route-btn').forEach((b) => b.classList.toggle('active', b.dataset.route === mode));
    const base = mode === 'mirror' ? mirrorDl : GITHUB_DL;
    document.querySelectorAll('.dl-link[data-asset]').forEach((a) => {
      const asset = a.dataset.asset;
      a.href = base + asset;
    });
    const cmd = document.getElementById('relayCmd');
    if (cmd) cmd.textContent = `curl -fSL ${base}install-relay-ubuntu.sh -o /tmp/r.sh && sudo bash /tmp/r.sh 9443 <SECRET>`;
  }

  async function probeCustomMirror() {
    try {
      const ctrl = new AbortController();
      const timer = setTimeout(() => ctrl.abort(), 3500);
      const res = await fetch('https://dl.meshdeskai.com/health', { signal: ctrl.signal });
      clearTimeout(timer);
      if (res.ok) {
        const data = await res.json();
        if (data?.ok) {
          mirrorDl = CUSTOM_DL;
          applyDownloadRoute(routeMode);
          return true;
        }
      }
    } catch (_) {}
    return false;
  }

  function renderApprovedState() {
    document.getElementById('approvalBox')?.classList.add('approved');
    const btn = document.getElementById('approveBtn');
    if (btn) { btn.classList.add('done'); btn.textContent = t('mockApproved'); }
    const at = document.getElementById('approvalTitle');
    if (at) at.textContent = t('mockHitlDone');
    const st = document.getElementById('stageState');
    if (st) st.textContent = t('stageDone');
    const ds = document.getElementById('deskStatus');
    if (ds) ds.textContent = t('deskDone');
  }

  function runApprovalDemo() {
    if (demoApproved) return;
    demoApproved = true;
    const cipher = document.getElementById('cipherBar');
    const diffRes = document.getElementById('diffResult');
    const ds = document.getElementById('deskStatus');
    if (cipher) cipher.textContent = 'AES-GCM ▸ 9f4a21c8e0b77d1a4c8e2f9031b7... (28ms)';
    if (ds) ds.textContent = t('deskRunning');
    if (diffRes) { diffRes.className = 'diff-ctx'; diffRes.textContent = '  running go test ./...'; }
    demoTimer = setTimeout(() => {
      if (diffRes) { diffRes.className = 'diff-add'; diffRes.textContent = '✓ ok  services/auth (0.4s) · [main 9c41e2]'; }
      renderApprovedState();
    }, 420);
  }

  function resetDemo() {
    clearTimeout(demoTimer);
    demoApproved = false;
    document.getElementById('approvalBox')?.classList.remove('approved');
    const btn = document.getElementById('approveBtn');
    if (btn) { btn.classList.remove('done'); btn.textContent = t('mockApprove'); }
    const at = document.getElementById('approvalTitle');
    if (at) at.textContent = t('mockHitl');
    const st = document.getElementById('stageState');
    if (st) st.textContent = t('stageWait');
    const ds = document.getElementById('deskStatus');
    if (ds) ds.textContent = t('deskPending');
    const cipher = document.getElementById('cipherBar');
    if (cipher) cipher.textContent = 'AES-GCM ▸ awaiting signed approval...';
    const diffRes = document.getElementById('diffResult');
    if (diffRes) { diffRes.className = 'diff-ctx'; diffRes.textContent = '  waiting for mobile approval...'; }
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
        const link = card.querySelector('.dl-link');
        if (heroBtn && link) {
          heroBtn.textContent = currentLang === 'zh' ? `下载 ${labels[p]} 版` : `Download for ${labels[p]}`;
        }
      }
    });
  }

  async function refreshLatestVersion() {
    try {
      const res = await fetch('https://dl.meshdeskai.com/latest/release-manifest.json');
      if (res.ok) {
        const data = await res.json();
        if (data?.tag) {
          document.getElementById('versionBadge').textContent = data.tag;
          return;
        }
      }
    } catch (_) {}
    try {
      const res = await fetch('https://api.github.com/repos/fjl-gj/meshdesk/releases/latest');
      if (!res.ok) return;
      const data = await res.json();
      if (data?.tag_name) document.getElementById('versionBadge').textContent = data.tag_name;
    } catch (_) {}
  }

  document.getElementById('langToggle')?.addEventListener('click', () => applyLang(currentLang === 'zh' ? 'en' : 'zh'));
  document.querySelectorAll('.route-btn').forEach((b) => b.addEventListener('click', () => applyDownloadRoute(b.dataset.route)));
  document.getElementById('approveBtn')?.addEventListener('click', runApprovalDemo);
  document.getElementById('replayBtn')?.addEventListener('click', resetDemo);
  document.getElementById('copyRelayCmd')?.addEventListener('click', async (e) => {
    const btn = e.currentTarget;
    try {
      await navigator.clipboard.writeText(document.getElementById('relayCmd')?.textContent || '');
      btn.textContent = currentLang === 'zh' ? '已复制' : 'Copied';
      setTimeout(() => { btn.textContent = t('copyBtn'); }, 1500);
    } catch (_) {}
  });

  applyLang(currentLang);
  applyDownloadRoute(routeMode);
  highlightCurrentPlatform();
  probeCustomMirror().then(() => refreshLatestVersion());
})();
