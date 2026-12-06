(() => {
  /* 1. Optical Dotted Particle Mesh Wave (LangChain-inspired canvas geometry) */
  function initOpticalWave(canvasId, compact = false) {
    const canvas = document.getElementById(canvasId);
    if (!canvas) return;
    const ctx = canvas.getContext('2d');
    const reduced = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    let w = 0, h = 0, raf = 0;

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
      ctx.clearRect(0, 0, w, h);
      const strands = compact ? 14 : 22;
      const cols = compact ? 52 : 96;
      const cx = compact ? w * 0.5 : w * 0.62;
      const cy = h * 0.5;

      for (let s = 0; s < strands; s++) {
        const sn = (s / (strands - 1)) * 2 - 1; // -1 .. 1
        for (let i = 0; i < cols; i++) {
          const u = i / (cols - 1); // 0 .. 1
          const x = u * w;
          const pinch = Math.sin(u * Math.PI * 1.65 - 0.55);
          const env = compact
            ? Math.sin(u * Math.PI) * (h * 0.36)
            : (0.14 + 0.86 * Math.abs(pinch)) * (h * 0.34);
          const wave = Math.sin(u * 5.2 - t * 0.55 + sn * 1.8) * (compact ? 12 : 22);
          const y = cy + sn * env + wave * (1 - Math.abs(sn) * 0.45);

          const distRight = compact ? 1 : Math.min(1, Math.max(0.14, (x - w * 0.12) / (w * 0.7)));
          const alpha = (0.14 + 0.62 * (1 - Math.abs(sn) * 0.55)) * distRight * (0.65 + 0.35 * Math.sin(u * 9 + s + t));
          const r = (i % 7 === 0 && s % 3 === 0) ? 1.85 : 1.15;

          ctx.fillStyle = `rgba(127, 200, 255, ${alpha.toFixed(3)})`;
          ctx.beginPath();
          ctx.arc(x, y, r, 0, Math.PI * 2);
          ctx.fill();
        }
      }

      if (!compact) {
        ctx.fillStyle = 'rgba(127, 200, 255, 0.08)';
        ctx.beginPath();
        ctx.arc(cx + w * 0.14, cy, h * 0.24, 0, Math.PI * 2);
        ctx.fill();
      }
    }

    resize();
    window.addEventListener('resize', resize, { passive: true });
    if (reduced) {
      draw(1.2);
      return;
    }
    const loop = (now) => {
      draw(now * 0.001);
      raf = requestAnimationFrame(loop);
    };
    raf = requestAnimationFrame(loop);
    window.addEventListener('beforeunload', () => cancelAnimationFrame(raf));
  }

  /* 2. Bilingual Dictionary */
  const EN = {
    annText: 'MeshDesk v0.12.10: One-click Agent CLI install, version upgrades & Hong Kong managed relay are live.',
    annLink: 'Download now ↗',
    navWorkflow: 'Workflow',
    navArch: 'Architecture',
    navDownload: 'Download',
    navCloud: 'Cloud Relay',
    navDownloadBtn: 'Download Free',
    heroTitle: 'Own your local<br/>AI coding desk.',
    heroSub: 'Zero-knowledge E2EE control plane for every AI coding agent on your workstation.',
    heroCta: 'Download Free',
    heroSecondary: 'Explore Architecture ↗',
    routeMirror: 'China Mirror',
    routeGithub: 'GitHub',
    ecoLabel: 'NATIVE PROTOCOL SUPPORT · ZERO SCREEN-SCRAPING',
    lcTitle: 'Control every step from prompt to commit',
    stGovern: 'Govern',
    stDispatch: 'Voice',
    stSessions: 'Sessions',
    stPreview: 'Preview',
    archTitle: 'An open-source stack<br/>for native agent protocols',
    archDesc: 'No laggy remote desktops. MeshDesk combines a native local Bridge, a zero-knowledge yamux Relay, and an encrypted mobile console — 100% Apache-2.0 open source.',
    c1Title: 'Native daemons + one-click CLI manager',
    c1Desc: 'Reuses desktop logins and history, checks Node/Git prereqs, upgrades CLIs in-app, and exposes a loopback OpenRouter gateway.',
    c1Link: 'Download desktop ↗',
    c2Title: 'Zero-knowledge dumb pipe, zero stored keys',
    c2Desc: '120s one-time QR negotiates X25519 keys. Self-host on any Linux port or connect via relay.meshdeskai.com in Hong Kong.',
    c2Link: 'Explore relay ↗',
    c3Title: 'Offline voice, HITL approvals & 5G preview',
    c3Desc: 'On-device SenseVoiceSmall speech input, E2EE project shell, landscape Git diff commit, and encrypted localhost preview.',
    c3Link: 'See mobile workflow ↗',
    dlTitle: 'Installed in 30s.<br/>Scan once to pair.',
    dlSub: 'Single-binary portable installs with automatic China mirror (dl.meshdeskai.com) and GitHub switching.',
    recBadge: 'Detected',
    dlBtn: 'Download ↗',
    dlTip: '* Unsigned Windows open-source build: click "More info → Run anyway" on first run if SmartScreen appears.',
    cloudTitle: 'Free forever to self-host,<br/>or use managed HK relay',
    cloudSub: 'LAN direct access and Linux self-hosted relay are free forever. Want zero VPS ops? Use our managed Hong Kong node.',
    tFreeTitle: 'Self-Host Open Source',
    tFreeUnit: '/ forever free',
    tf1: '· Unlimited LAN direct access, zero accounts',
    tf2: '· One-line Ubuntu zero-knowledge relay script',
    tf3: '· Full Apache-2.0 source for auditing & custom builds',
    tFreeCta: 'Browse GitHub Source ↗',
    tCloudTitle: 'MeshDesk Cloud Managed',
    tCloudUnit: '/ mo · Early Bird ($4.9/mo)',
    tc1: '· Zero VPS or TLS setup — paste mdk1.* token for 30s 5G link',
    tc2: '· Low-latency Hong Kong node (relay.meshdeskai.com)',
    tc3: '· Identical E2EE guarantee: zero keys, zero plaintext',
    tCloudCta: 'Request Trial Token ↗',
    tIosCta: 'iOS / PWA Waitlist',
    copyBtn: 'Copy',
    kpi1: 'Keys stored on relay · strict end-to-end ciphertext',
    kpi2: 'Native local coding agents orchestrated from one app',
    kpi3: 'Single-file download to encrypted X25519 pairing',
    ctaFinal: 'Step away from your desk, <span>stay in full control</span> of your agents.',
    footDesc: 'Zero-knowledge E2EE mobile control plane for local AI coding agents. Apache-2.0.',
  };

  const ZH = {};
  document.querySelectorAll('[data-i18n]').forEach((el) => {
    ZH[el.dataset.i18n] = el.innerHTML;
  });

  let currentLang = localStorage.getItem('meshdesk_lang') ||
    ((navigator.language || '').toLowerCase().startsWith('zh') ? 'zh' : 'en');
  let activeStage = 'govern';
  let demoApproved = false;

  const STAGES = {
    govern: {
      zh: {
        title: '高危审批',
        summary: '离开电脑也能逐条把关敏感命令与代码改动，绝不放任黑盒执行。',
        bullets: [
          '<strong>人机共审（HITL）</strong>：高危终端命令与 Git 提交自动触发手机确认弹窗。',
          '<strong>端到端签名回传</strong>：批准指令经 AES-256-GCM 加密发回本机沙箱执行。',
          '<strong>只读与编码模式切换</strong>：随时切换只读审阅或授权改动，安全可控。',
        ],
        cta: '免费下载体验 ↗',
        href: '#download',
      },
      en: {
        title: 'Govern',
        summary: 'Review risky shell commands and code changes on your phone before anything runs.',
        bullets: [
          '<strong>Human-in-the-loop</strong>: Risky shell commands and commits pause for mobile approval.',
          '<strong>Signed E2EE delivery</strong>: Approval envelopes decrypt strictly on your workstation.',
          '<strong>Read-only & coding modes</strong>: Switch permission posture per turn.',
        ],
        cta: 'Download Free ↗',
        href: '#download',
      },
    },
    dispatch: {
      zh: {
        title: '离线语音派活',
        summary: '端侧内置 SenseVoiceSmall 语音模型，通勤路上按住说话直接派活。',
        bullets: [
          '<strong>纯本地离线识别</strong>：语音不上传任何第三方云端接口，中英代码混说准确。',
          '<strong>任务自动排队</strong>：前一个任务运行中可继续语音追加下一条指令。',
          '<strong>原生移动端交互</strong>：无需缩放远程桌面，单手完成全部派活流程。',
        ],
        cta: '下载 Android 版 ↗',
        href: '#download',
      },
      en: {
        title: 'Voice Dispatch',
        summary: 'On-device SenseVoiceSmall speech recognition — hold to talk and dispatch coding tasks.',
        bullets: [
          '<strong>100% offline ASR</strong>: Zero third-party voice APIs; handles mixed code & natural speech.',
          '<strong>Automatic prompt queue</strong>: Queue follow-up tasks while an agent is mid-turn.',
          '<strong>Thumb-friendly UI</strong>: Native dark mobile console instead of pinched VNC screens.',
        ],
        cta: 'Get Android APK ↗',
        href: '#download',
      },
    },
    sessions: {
      zh: {
        title: '多 Agent 同步续聊',
        summary: '自动同步桌面端历史会话，一个手机统管 Antigravity、Codex、Claude 与 dsh。',
        bullets: [
          '<strong>复用现有订阅与登录</strong>：直接驱动本机常驻 ACP / App-Server，无需二次付费。',
          '<strong>按工作区目录分组</strong>：增量 Seek 解析长会话，14MB+ 历史秒级打开。',
          '<strong>桌面端一键安装升级</strong>：内置 Node/npm 探测与 CLI 版本管理器，新机开箱即用。',
        ],
        cta: '查看协议架构 ↗',
        href: '#architecture',
      },
      en: {
        title: 'Unified Sessions',
        summary: 'Sync desktop history and orchestrate Antigravity, Codex, Claude Code, and dsh from one hub.',
        bullets: [
          '<strong>Reuse local subscriptions</strong>: Drives native ACP & App-Server daemons directly.',
          '<strong>Workspace grouping</strong>: Incremental seek loads huge multi-day threads instantly.',
          '<strong>Built-in CLI manager</strong>: One-click install & upgrade right inside MeshDesk Desktop.',
        ],
        cta: 'Explore Architecture ↗',
        href: '#architecture',
      },
    },
    preview: {
      zh: {
        title: '5G 安全预览本机端口',
        summary: '无需公网 IP 或内网穿透，手机 5G 直接打开电脑上的 localhost 开发页面。',
        bullets: [
          '<strong>对话内一键直达</strong>：自动识别 localhost:3000 / 5173，点击经加密隧道预览。',
          '<strong>严格端口护栏</strong>：自动拦截高危系统与数据库端口，仅放行 Web 开发服务。',
          '<strong>零公网暴露</strong>：所有 HTTP 流量走端到端密文隧道，中继服务器不可见内容。',
        ],
        cta: '了解云端中继 ↗',
        href: '#cloud',
      },
      en: {
        title: '5G Localhost Preview',
        summary: 'Open your workstation localhost dev server on 5G without exposing any public ports.',
        bullets: [
          '<strong>One-tap preview chips</strong>: Detects localhost:PORT links inside chat automatically.',
          '<strong>Strict port guardrails</strong>: Blocks database and privileged ports by default.',
          '<strong>Zero public exposure</strong>: Tunneled end-to-end encrypted through the dumb-pipe relay.',
        ],
        cta: 'Explore Cloud Relay ↗',
        href: '#cloud',
      },
    },
  };

  function renderStageVisual(stage) {
    const box = document.getElementById('lcVisual');
    if (!box) return;
    const zh = currentLang === 'zh';
    if (stage === 'govern') {
      const stLabel = demoApproved ? (zh ? '已安全提交 · E2EE' : 'Committed · E2EE') : (zh ? '等待手机审批' : 'Awaiting Approval');
      const btnText = demoApproved ? (zh ? '✓ 已批准并执行' : '✓ Approved') : (zh ? '点此批准执行' : 'Approve Command');
      box.innerHTML = `
        <div class="lc-visual-top">
          <span>HITL APPROVAL · WORKSTATION SANDBOX</span>
          <span class="lc-status-pill">${stLabel}</span>
        </div>
        <div class="lc-shot-wrap">
          <img class="lc-phone-img" src="assets/mobile-chat.png" alt="MeshDesk mobile chat and traces" />
          <div class="lc-side-panel">
            <div class="lc-approve-box ${demoApproved ? 'approved' : ''}">
              <div class="lc-kv-k" style="color:${demoApproved ? '#34d399' : '#fbbf24'}">${demoApproved ? (zh ? '已签名批准' : 'SIGNED & APPROVED') : (zh ? '高危命令等待确认' : 'COMMAND APPROVAL REQUIRED')}</div>
              <div class="lc-cmd">go test ./... &amp;&amp; git commit -m "fix: timeout"</div>
              <div style="display:flex;gap:8px">
                <button id="lcApproveBtn" class="btn-solid sm" style="flex:1;height:34px;font-size:12px" type="button">${btnText}</button>
                ${demoApproved ? `<button id="lcReplayBtn" class="btn-outline sm" style="height:34px;font-size:12px" type="button">${zh ? '重置' : 'Reset'}</button>` : ''}
              </div>
            </div>
            <div class="lc-kv">
              <div class="lc-kv-k">AES-256-GCM ENVELOPE</div>
              <div class="lc-kv-v" style="color:#7fc8ff">${demoApproved ? 'enc(0x9a4f..e21c) → verified · 18ms' : 'awaiting mobile signature...'}</div>
            </div>
            <div class="lc-kv lc-diff">
              <div class="d-ctx">services/auth/session.go</div>
              <div class="d-del">- timeout := 3 * time.Second</div>
              <div class="d-add">+ timeout := 10 * time.Second</div>
              <div class="${demoApproved ? 'd-add' : 'd-ctx'}">${demoApproved ? 'PASS · [9c41e2] committed locally' : '  waiting for approval...'}</div>
            </div>
          </div>
        </div>`;
      document.getElementById('lcApproveBtn')?.addEventListener('click', () => { demoApproved = true; renderStageVisual('govern'); });
      document.getElementById('lcReplayBtn')?.addEventListener('click', () => { demoApproved = false; renderStageVisual('govern'); });
      return;
    }
    if (stage === 'dispatch') {
      box.innerHTML = `
        <div class="lc-visual-top"><span>ON-DEVICE ASR · SENSEVOICESMALL</span><span class="lc-status-pill">OFFLINE</span></div>
        <div class="lc-shot-wrap">
          <img class="lc-phone-img" src="assets/mobile-voice.png" alt="MeshDesk offline voice dispatch" />
          <div class="lc-side-panel">
            <div class="lc-kv"><div class="lc-kv-k">MODEL</div><div class="lc-kv-v">SenseVoiceSmall (int8 ONNX · Local)</div></div>
            <div class="lc-kv"><div class="lc-kv-k">CLOUD VOICE API</div><div class="lc-kv-v" style="color:#34d399">0 bytes uploaded</div></div>
            <div class="lc-kv"><div class="lc-kv-k">QUEUE ENGINE</div><div class="lc-kv-v">${zh ? '支持任务运行中无缝追加多条语音指令' : 'Queue follow-up prompts mid-execution'}</div></div>
          </div>
        </div>`;
      return;
    }
    if (stage === 'sessions') {
      box.innerHTML = `
        <div class="lc-visual-top"><span>MULTI-AGENT WORKSPACE · ACP + APP-SERVER</span><span class="lc-status-pill">6+ AGENTS</span></div>
        <div class="lc-shot-wrap">
          <img class="lc-phone-img" src="assets/mobile-sessions.png" alt="MeshDesk multi-agent sessions" />
          <div class="lc-side-panel">
            <div class="lc-kv"><div class="lc-kv-k">NATIVE PROTOCOLS</div><div class="lc-kv-v">ACP · Codex App-Server · Stream-JSON</div></div>
            <div class="lc-kv"><div class="lc-kv-k">TRANSCRIPT SEEK</div><div class="lc-kv-v">O(Δ) byte-offset · 14MB+ instant load</div></div>
            <div class="lc-kv"><div class="lc-kv-k">CLI MANAGER (v0.12.10)</div><div class="lc-kv-v" style="color:#7fc8ff">${zh ? '桌面端内置一键安装与版本更新检查' : 'Built-in one-click CLI install & upgrades'}</div></div>
          </div>
        </div>`;
      return;
    }
    box.innerHTML = `
      <div class="lc-visual-top"><span>5G E2EE LOOPBACK PROXY · /api/v1/preview/http</span><span class="lc-status-pill">0 PUBLIC PORTS</span></div>
      <div class="lc-shot-wrap">
        <div class="lc-side-panel">
          <div class="lc-kv"><div class="lc-kv-k">WORKSTATION DEV SERVER</div><div class="lc-kv-v" style="color:#7fc8ff">http://127.0.0.1:3000  (LAN/Loopback only)</div></div>
          <div class="lc-kv"><div class="lc-kv-k">ENCRYPTED TUNNEL</div><div class="lc-kv-v">Workstation ── AES-256-GCM ──▸ relay.meshdeskai.com ──▸ Mobile Loopback</div></div>
          <div class="lc-kv"><div class="lc-kv-k">SECURITY GUARD</div><div class="lc-kv-v" style="color:#34d399">${zh ? '自动屏蔽 7890 / SSH / 数据库端口，仅转发开发 Web 端口' : 'Blocks 7890 / SSH / DB ports; web dev servers only'}</div></div>
        </div>
      </div>`;
  }

  function setStage(stage) {
    activeStage = STAGES[stage] ? stage : 'govern';
    const data = STAGES[activeStage][currentLang === 'zh' ? 'zh' : 'en'];
    document.querySelectorAll('.lc-step').forEach((b) => b.classList.toggle('active', b.dataset.stage === activeStage));
    const tEl = document.getElementById('lcStageTitle');
    const sEl = document.getElementById('lcStageSummary');
    const bEl = document.getElementById('lcStageBullets');
    const aEl = document.getElementById('lcStageBtn');
    if (tEl) tEl.textContent = data.title;
    if (sEl) sEl.textContent = data.summary;
    if (bEl) bEl.innerHTML = data.bullets.map((li) => `<li>${li}</li>`).join('');
    if (aEl) { aEl.textContent = data.cta; aEl.setAttribute('href', data.href); }
    renderStageVisual(activeStage);
  }

  /* 3. Adaptive Navbar Dark <-> Ice-Blue Flip on Scroll */
  function syncNavTheme() {
    const navWrap = document.getElementById('navWrap');
    const lightBand = document.querySelector('.band-light');
    if (!navWrap || !lightBand) return;
    const rect = lightBand.getBoundingClientRect();
    const isLight = rect.top <= 76 && rect.bottom > 76;
    navWrap.classList.toggle('is-light', isLight);
  }

  /* 4. Download Routes, OS Highlight, Version Refresh & i18n */
  const GITHUB_DL = 'https://github.com/fjl-gj/meshdesk/releases/latest/download/';
  const CUSTOM_DL = 'https://dl.meshdeskai.com/latest/';
  let mirrorDl = CUSTOM_DL;
  let routeMode = (navigator.language || '').toLowerCase().startsWith('zh') ? 'mirror' : 'github';

  function applyDownloadRoute(mode) {
    routeMode = mode;
    document.querySelectorAll('.route-btn').forEach((b) => b.classList.toggle('active', b.dataset.route === mode));
    const base = mode === 'mirror' ? mirrorDl : GITHUB_DL;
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
    currentLang = lang;
    localStorage.setItem('meshdesk_lang', lang);
    document.documentElement.lang = lang === 'zh' ? 'zh-CN' : 'en';
    document.querySelectorAll('[data-i18n]').forEach((el) => {
      const val = (lang === 'zh' ? ZH[el.dataset.i18n] : EN[el.dataset.i18n]) || ZH[el.dataset.i18n];
      if (val) el.innerHTML = val;
    });
    const tog = document.getElementById('langToggle');
    if (tog) tog.textContent = lang === 'zh' ? 'EN' : '中文';
    highlightCurrentPlatform();
    setStage(activeStage);
  }

  async function refreshLatestVersion() {
    try {
      const res = await fetch('https://dl.meshdeskai.com/latest/release-manifest.json');
      if (res.ok) {
        const data = await res.json();
        if (data?.tag) {
          const b = document.getElementById('versionBadge');
          if (b) b.textContent = data.tag;
          return;
        }
      }
    } catch (_) {}
  }

  document.getElementById('langToggle')?.addEventListener('click', () => applyLang(currentLang === 'zh' ? 'en' : 'zh'));
  document.querySelectorAll('.route-btn').forEach((b) => b.addEventListener('click', () => applyDownloadRoute(b.dataset.route)));
  document.querySelectorAll('.lc-step').forEach((b) => b.addEventListener('click', () => setStage(b.dataset.stage)));
  document.getElementById('copyRelayCmd')?.addEventListener('click', async (e) => {
    const btn = e.currentTarget;
    try {
      await navigator.clipboard.writeText(document.getElementById('relayCmd')?.textContent || '');
      btn.textContent = currentLang === 'zh' ? '已复制' : 'Copied';
      setTimeout(() => { btn.textContent = currentLang === 'zh' ? '复制' : 'Copy'; }, 1500);
    } catch (_) {}
  });
  window.addEventListener('scroll', syncNavTheme, { passive: true });

  initOpticalWave('heroWave', false);
  initOpticalWave('ctaWave', true);
  applyLang(currentLang);
  applyDownloadRoute(routeMode);
  syncNavTheme();
  refreshLatestVersion();
})();
