(() => {
  const EN = {
    navFeatures: 'Features',
    navSteps: '3-Step Setup',
    navDownload: 'Download',
    navCloud: 'Self-Host & Cloud',
    heroTitle: 'Control Your Local AI Coding Agents From Anywhere, End-to-End Encrypted',
    heroSub: 'Take over local Antigravity, Codex, Claude Code, DeepSeek, WorkBuddy, and OpenCode sessions from your phone over LAN or 5G — voice prompts, HITL approvals, fullscreen code diffs, and safe local commits.',
    heroPrimaryCta: 'Download Free',
    heroSecondaryCta: 'Managed Cloud Relay',
    routeMirror: 'China Mirror (Fast)',
    routeGithub: 'GitHub Direct',
    featEyebrow: 'WHY MESHDESK',
    featTitle: 'Native Agent Protocols, Not Laggy Remote Desktop Screenshots',
    featSub: 'Speaks native ACP & App-Server protocols directly with your local coding tools — zero extra cloud token markup, plus a loopback read-only OpenRouter gateway.',
    f1Title: 'Zero-Trust End-to-End Encryption',
    f1Desc: 'X25519 + HKDF-SHA256 + AES-256-GCM across all payloads and SSE streams with anti-replay signing. Relays hold zero keys and zero plaintext.',
    f2Title: 'Instant Voice Dispatch & TTS',
    f2Desc: '0ms hold-to-talk recording with slide-to-cancel and edit-before-send, plus automatic spoken summaries when long runs complete.',
    f3Title: 'HITL Approvals & Safe Git Commit',
    f3Desc: 'Approve or reject high-risk shell commands from your phone, inspect syntax-highlighted diffs in landscape, and commit selected files safely.',
    f4Title: 'Seamless LAN / 5G Roaming',
    f4Desc: 'Uses direct LAN at home and automatically switches to encrypted Cloud Relay on 4G/5G with multi-relay failover.',
    f5Title: 'Encrypted Project Shell & SSH',
    f5Desc: 'Jump straight into an E2EE streaming shell in the active project directory with process-tree Ctrl+C, alongside an AES-GCM encrypted SSH vault.',
    f6Title: 'Local OpenRouter-Compatible Gateway',
    f6Desc: 'Loopback-only 127.0.0.1 gateway with default read-only sandbox so writing and review apps can safely reuse your local agents.',
    stepEyebrow: '3-STEP SETUP',
    stepTitle: 'Paired in 30 Seconds, Zero Boilerplate',
    stepSub: 'No account required for LAN or self-hosting. Keys are generated purely on your own devices.',
    s1Title: 'Launch MeshDesk Desktop',
    s1Desc: 'Run the native Windows, macOS, or Linux desktop app. It auto-discovers installed coding agents and local sessions.',
    s2Title: 'Scan the One-Time QR Code',
    s2Desc: 'Scan the 120s burn-after-use QR code in the Android app to negotiate X25519 keys locally.',
    s3Title: 'Ship Code Away From Desk',
    s3Desc: 'Send voice tasks, watch live thinking & tool traces, approve commands, and review diffs from anywhere.',
    dlEyebrow: 'DOWNLOAD',
    dlTitle: 'Download Desktop & Mobile Apps',
    dlSub: 'Switch between accelerated mirror and direct GitHub Releases. Every binary is built transparently via GitHub Actions.',
    dlWinDesc: 'Native Wails v2 desktop app · tray resident',
    dlAndDesc: 'Native Flutter client · voice / diff / SSH / OTA',
    dlMacDesc: 'Apple Silicon & Intel desktop / CLI bridge',
    dlLinDesc: 'Desktop app & headless server CLI bridge',
    dlBtn: 'Download',
    dlMacBtn: 'View macOS Builds',
    winSmartScreen: 'Note: Open-source Windows builds are unsigned. On first launch, if SmartScreen appears, click "More info" -> "Run anyway". All binaries are built transparently via GitHub Actions.',
    cloudEyebrow: 'OPEN CORE',
    cloudTitle: 'Free Forever to Self-Host, Optional Managed Cloud Relay',
    cloudSub: 'Whether self-hosted or managed, encryption keys never leave your devices. Relays only forward ciphertext.',
    pFreeTitle: 'Self-Host Open Source',
    pFreeUnit: '/ forever free · Apache-2.0',
    pf1: 'Unlimited LAN direct access with zero login required',
    pf2: 'One-command Linux single-port zero-knowledge Relay setup',
    pf3: '100% open source for auditing and private deployment',
    pFreeCta: 'Read Self-Host Guide',
    pCloudTitle: 'MeshDesk Cloud Managed Relay (Early Bird)',
    pCloudUnit: '/ mo ($4.9/mo global) · zero VPS setup',
    pc1: 'No VPS, no domain, no TLS setup — 30-second 5G access',
    pc2: 'Low-latency Hong Kong / Singapore multi-line failover nodes',
    pc3: 'Same X25519 + AES-256-GCM zero-knowledge guarantee',
    pCloudCta: 'Request Early Access',
    pIosCta: 'iOS / PWA Waitlist',
    copyBtn: 'Copy',
    faqTitle: 'Frequently Asked Questions',
    q1: 'Can the relay server read my code or chat messages?',
    a1: 'No. Every message, tool trace, diff, and attachment is encrypted on your device with X25519 + AES-256-GCM before touching the network. Relays have zero keys.',
    q2: 'Do I need to buy separate AI API keys for MeshDesk?',
    a2: 'No. MeshDesk speaks native local protocols to reuse the Antigravity, Codex, Claude Code, DeepSeek, WorkBuddy, or OpenCode subscriptions already running on your computer.',
    q3: 'Is iPhone (iOS) supported?',
    a3: 'Android arm64 is production-ready today. An end-to-end encrypted Web PWA for iPhone is on the roadmap — join the waitlist above to prioritize it.'
  };

  const ZH = {};
  document.querySelectorAll('[data-i18n]').forEach((el) => {
    ZH[el.dataset.i18n] = el.textContent;
  });

  const GITHUB_DL = 'https://github.com/fjl-gj/meshdesk/releases/latest/download/';
  const FALLBACK_MIRROR = 'https://gh-proxy.org/' + GITHUB_DL;
  const OWN_DL = 'https://dl.meshdeskai.com/latest/';
  let mirrorBase = FALLBACK_MIRROR;
  let routeMode = (navigator.language || '').toLowerCase().startsWith('zh') ? 'mirror' : 'github';
  let currentLang = localStorage.getItem('meshdesk_lang') ||
    ((navigator.language || '').toLowerCase().startsWith('zh') ? 'zh' : 'en');

  function applyLang(lang) {
    currentLang = lang;
    localStorage.setItem('meshdesk_lang', lang);
    document.documentElement.lang = lang === 'zh' ? 'zh-CN' : 'en';
    const dict = lang === 'zh' ? ZH : EN;
    document.querySelectorAll('[data-i18n]').forEach((el) => {
      const k = el.dataset.i18n;
      if (dict[k]) el.textContent = dict[k];
    });
    const toggle = document.getElementById('langToggle');
    if (toggle) toggle.textContent = lang === 'zh' ? 'EN' : '中文';
  }

  function applyDownloadRoute(mode) {
    routeMode = mode;
    document.querySelectorAll('.mirror-opt').forEach((btn) => {
      btn.classList.toggle('active', btn.dataset.route === mode);
    });
    const base = mode === 'mirror' ? mirrorBase : GITHUB_DL;
    document.querySelectorAll('.dl-link[data-asset]').forEach((a) => {
      const asset = a.dataset.asset;
      if (asset.endsWith('.zip')) {
        a.href = 'https://github.com/fjl-gj/meshdesk/releases/latest';
      } else {
        a.href = base + asset;
      }
    });
    const cmd = document.getElementById('relayCmd');
    if (cmd) {
      const shUrl = base + 'install-relay-ubuntu.sh';
      cmd.textContent = `curl -fSL ${shUrl} -o /tmp/r.sh && sudo bash /tmp/r.sh 9443 <SECRET>`;
    }
  }

  function highlightCurrentPlatform() {
    const ua = navigator.userAgent.toLowerCase();
    let p = 'windows';
    if (ua.includes('android')) p = 'android';
    else if (ua.includes('mac os') || ua.includes('macintosh')) p = 'macos';
    else if (ua.includes('linux')) p = 'linux';
    document.querySelectorAll('.dl-card').forEach((c) => {
      c.classList.toggle('featured', c.dataset.platform === p);
    });
  }

  async function probeOwnMirror() {
    try {
      const ctrl = new AbortController();
      setTimeout(() => ctrl.abort(), 1600);
      const res = await fetch('https://dl.meshdeskai.com/health', { signal: ctrl.signal });
      if (res.ok) {
        mirrorBase = OWN_DL;
        applyDownloadRoute(routeMode);
      }
    } catch (_) { /* keep fallback mirror until dl.meshdeskai.com is live */ }
  }

  async function refreshLatestVersion() {
    try {
      const res = await fetch('https://api.github.com/repos/fjl-gj/meshdesk/releases/latest');
      if (!res.ok) return;
      const data = await res.json();
      if (data && data.tag_name) {
        const badge = document.getElementById('versionBadge');
        if (badge) badge.textContent = `${data.tag_name} · Apache-2.0 Open Source · E2EE`;
      }
    } catch (_) { /* keep embedded fallback version */ }
  }

  document.getElementById('langToggle')?.addEventListener('click', () => {
    applyLang(currentLang === 'zh' ? 'en' : 'zh');
  });
  document.querySelectorAll('.mirror-opt').forEach((btn) => {
    btn.addEventListener('click', () => applyDownloadRoute(btn.dataset.route));
  });
  document.getElementById('copyRelayCmd')?.addEventListener('click', async (e) => {
    const btn = e.currentTarget;
    const text = document.getElementById('relayCmd')?.textContent || '';
    try {
      await navigator.clipboard.writeText(text);
      btn.textContent = currentLang === 'zh' ? '已复制' : 'Copied';
      setTimeout(() => { btn.textContent = currentLang === 'zh' ? '复制' : 'Copy'; }, 1600);
    } catch (_) {}
  });

  applyLang(currentLang);
  applyDownloadRoute(routeMode);
  highlightCurrentPlatform();
  probeOwnMirror();
  refreshLatestVersion();
})();
