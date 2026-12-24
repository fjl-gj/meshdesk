(function () {
  const LANG_KEY = 'meshdesk_lang';
  const DICT = {
    '第三方直连': 'Direct integrations',
    '本机直连 Telegram，消息经 Telegram 云端传输。敏感内容请使用 MeshDesk Go。': 'Connects directly to Telegram. Messages travel through the Telegram cloud. Use MeshDesk Go for sensitive content.',
    // Main & Settings Sidebar
    '会话': 'Sessions',
    '智能体': 'Agents',
    '设备连接': 'Devices',
    '云端中继': 'Cloud Relay',
    '设置': 'Settings',
    '返回工作台': 'Back to Workspace',
    '偏好设置': 'Preferences',
    '通用': 'General',
    '外观': 'Appearance',
    '服务与目录': 'Service & Workspaces',
    '管理授权代码目录、本地监听端口、下载加速代理与本地 API 网关': 'Manage whitelisted workspaces, bridge port, download mirror, and local API.',
    '授权项目目录': 'Authorized Workspaces',
    '会话缺少项目目录，请在原项目中打开会话': 'No project directory. Open this session in the original project.',
    '根目录或网络目录不能自动授权': 'Automatic access excludes root and network directories.',
    '主目录不能自动授权，请使用具体项目目录': 'Automatic access excludes the home folder. Use a project directory.',
    '项目目录不可用，请检查目录是否已移动': 'Project directory unavailable. Check whether it moved.',
    '已发现的会话项目': 'Discovered session projects',
    '仅手动授权的目录': 'Manual workspaces only',
    '自动允许续聊（只读执行）': 'Allow chat (read-only execution)',
    '自动允许操作（可修改代码）': 'Allow control (can edit code)',
    '已配对手机、网页、微信和跟随 Studio 的 Telegram 使用相同项目范围。可对话时能停止本人任务、撤回本人排队消息。仅信任的项目开启控制。手动限制优先，终端和外部 API 仍需单独授权。': 'Paired phones, web, WeChat and Telegram following Studio share the same project scope. Chat access lets you stop your own tasks and withdraw your queued messages. Enable control only for trusted projects. Manual restrictions take priority. Terminals and external APIs still need explicit access.',
    '项目目录': 'Workspaces',
    '网络与端口': 'Network & Port',
    '本地 API': 'Local API',
    '本机工作区': 'Local Host',

    // Agents & Runtime Dependencies
    '统一管理本机 AI 编程助手与便携运行时，手机端随时加密调度': 'Manage local AI coding agents and portable runtimes for encrypted mobile control.',
    '+ 添加 ACP': '+ Add ACP',
    '添加 ACP': 'Add ACP',
    '刷新': 'Refresh',
    '国内加速': 'CN Mirror',
    '重新检测': 'Re-detect',
    '编程软件': 'Coding Apps',
    '运行依赖': 'Runtime',
    '点击灰色标签可直接下载或安装': 'Click any muted badge to download or install.',
    '软件与版本': 'Application',
    '形态': 'Forms',
    '状态': 'Status',
    '操作': 'Action',
    '桌面版': 'Desktop',
    'CLI版': 'CLI',
    '已就绪': 'Ready',
    '运行中': 'Running',
    '未安装': 'Not Installed',
    '可升级': 'Update',
    '启动': 'Start',
    '停止': 'Stop',
    '一键安装': 'Install',
    '一键升级': 'Upgrade',
    '覆盖重装': 'Reinstall',
    '打开终端': 'Open Terminal',
    '卸载 CLI': 'Uninstall CLI',
    '前往官网 ↗': 'Website ↗',
    '官网下载': 'Download',
    '随需调用': 'On-demand',
    '支持一键安装 CLI 或接入桌面端': 'Supports one-click CLI install or desktop integration',
    '依赖与路径（默认绿色随程序目录存放）': 'Runtime & Path (portable next to app by default)',
    '依赖存放目录': 'Runtime Directory',
    '更改目录': 'Change Dir',
    '更新内置': 'Update',
    '一键配置': 'Install',
    '配置 Node': 'Setup Node',
    '随 Node 就绪': 'Bundled',
    '包管理': 'Pkg Mgr',
    '版本控制': 'VCS',
    '运行 CLI 智能体必备基础环境（免管理员便携安装）': 'Required runtime for CLI agents (portable, no admin needed)',
    '随 Node.js 自动安装，用于一键安装与升级 CLI 工具': 'Installed with Node.js to manage CLI agent packages',
    '用于手机端审阅代码 Diff 与安全提交': 'Used for mobile Git diff review and safe commits',

    // Devices & QR Pairing
    '已绑定设备': 'Paired Devices',
    '+ 扫码绑定新设备': '+ Pair Device',
    '扫码绑定新设备': 'Pair New Device',
    '扫码配对': 'QR Pairing',
    '局域网': 'LAN',
    '刷新二维码': 'Refresh QR',
    '复制链接': 'Copy Link',
    '已过期': 'Expired',
    '使用手机端扫码，或复制配对链接手动导入（支持多台手机 / 平板同时绑定）': 'Scan with mobile or copy the pairing link (supports multiple phones & tablets).',
    '本机 ADB 设备': 'Local ADB Devices',
    '刚刚活跃': 'Active now',
    '在线': 'Online',
    '型号': 'Model',
    '代号': 'Code',
    '活跃': 'Seen',
    '暂无已绑定设备，点击扫码绑定你的手机或平板': 'No paired devices yet. Scan the QR code to pair your phone or tablet.',
    '立即扫码绑定': 'Pair Now',
  };

  Object.assign(DICT, {
    // Cloud Relay
    '官方托管与自建零知识节点管理': 'Managed cloud and self-hosted zero-knowledge relay nodes.',
    '批量测速': 'Probe All',
    '自建命令': 'Self-Host Cmd',
    '+ 新增中继': '+ Add Relay',
    '新增中继': 'Add Relay',
    'MeshDesk Cloud 官方托管中继（免买服务器 · 零知识 E2EE）': 'MeshDesk Cloud Managed Relay (Zero-Server · E2EE)',
    '支持 mdk1.* 凭证 30 秒直连': 'Connect in 30s with mdk1.* token',
    '一键校验并启用': 'Verify & Activate',
    '同 Wi-Fi 局域网免费直连，无需填写凭证；外出 5G 远程控制需填入官方凭证或自建中继。': 'Same-Wi-Fi LAN works free without a token; 5G remote access uses Cloud Relay or Self-Host.',
    '获取体验码 ↗': 'Get Trial Token ↗',
    '名称': 'Name',
    '中继地址': 'Relay URL',
    '通道口令': 'Secret',
    '节点名称': 'Node ID',
    '测试连接': 'Test',
    '保存': 'Save',
    '取消': 'Cancel',
    '中继列表': 'Relay Pool',
    '当前使用': 'Active',
    '启用': 'Use',
    '测速': 'Probe',
    '编辑': 'Edit',
    '删除': 'Delete',
    '线上 SSH': 'SSH Ops',
    'SSH 运维': 'SSH Ops',
    '当前隧道已连接': 'Tunnel connected',
    '断开': 'Disconnect',
    '禁升级': 'Update Locked',
    '收起': 'Close',
    '加载中...': 'Loading...',

    // Settings (General / Appearance / Dirs / Network / Local API)
    '语言显示、系统通知与桌面启动行为': 'Language, desktop notifications, and startup behavior.',
    '语言': 'Language',
    '显示语言': 'Display Language',
    '仅调整界面文案，不改变会话与项目内容': 'Changes UI labels only; chats and workspace files stay untouched.',
    '跟随系统': 'System',
    '通知与启动': 'Notifications & Startup',
    '任务完成后自动结束提示': 'Auto-dismiss completed tasks',
    '执行成功 4 秒后自动收起并写入通知记录': 'Collapse after 4s and log to notification history.',
    '桌面系统通知': 'Desktop Notifications',
    '任务完成、审批到达或异常时推送系统通知': 'Notify on task completion, approvals, or errors.',
    '开机自动启动': 'Launch on Startup',
    '登录系统时自动静默运行 MeshDesk AI 后台桥接': 'Start MeshDesk AI silently when you sign in.',
    '应用进程': 'Application',
    '退出桌面端': 'Quit Desktop App',
    '关闭后将中断手机端远程连接与本地 API 服务': 'Stopping disconnects mobile access and the local API.',
    '彻底退出 MeshDesk': 'Quit MeshDesk',
    '自定义侧边栏风格、明暗主题、强调色与界面缩放，即时生效': 'Customize sidebar skin, theme, accent color, and UI scale instantly.',
    '恢复默认': 'Reset Defaults',
    '风格与主题': 'Skin & Theme',
    '界面风格': 'Interface Skin',
    '柔和护眼（默认）、极简浅灰或经典深炭侧边栏': 'Soft eye-care (default), minimal light, or soft charcoal sidebar.',
    '经典深炭': 'Charcoal',
    '极简浅灰': 'Minimal',
    '柔和护眼': 'Soft',
    '明暗主题': 'Color Theme',
    '跟随系统外观或固定为浅色 / 深色模式': 'Follow OS preference or lock light / dark mode.',
    '浅色': 'Light',
    '深色': 'Dark',
    '强调色': 'Accent Color',
    '用于主操作按钮与聚焦高光，保持整体克制': 'Applied to primary actions and focus rings.',
    '排版与动效': 'Typography & Motion',
    '界面字体': 'Interface Font',
    '选择预设字体或填写本机已安装字体名称，即时生效': 'Pick a preset or enter any locally installed font name.',
    '精配无衬线（Inter + MiSans）': 'Clean Sans (Inter + MiSans)',
    '系统默认（雅黑 / 苹方）': 'System Default',
    '思源黑体（Source Han）': 'Source Han Sans',
    '微软雅黑': 'Microsoft YaHei',
    '衬线阅读（宋体 / 思源宋体）': 'Serif (Source Han Serif)',
    '等宽编程（JetBrains Mono）': 'Monospace (JetBrains Mono)',
    '自定义本机字体...': 'Custom Local Font...',
    '界面缩放': 'UI Scale',
    '根据屏幕分辨率微调文字与控件尺寸': 'Adjust text and control density for your display.',
    '95% 紧凑': '95% Compact',
    '100% 标准': '100% Default',
    '108% 舒适': '108% Comfort',
    '动效强度': 'Motion',
    '系统开启「减少动态效果」时自动遵循系统': 'Respects OS reduced-motion preferences automatically.',
    '标准': 'Standard',
    '轻柔': 'Subtle',
    '关闭': 'Off',
    '手机端仅允许访问以下授权文件夹，其余磁盘目录完全隔离': 'Mobile can only access these whitelisted folders; all other paths stay isolated.',
    '+ 选择目录': '+ Add Folder',
    '选择项目目录': 'Select Folder',
    '当前仅授权了下载目录（Downloads），建议添加你的真实代码项目文件夹以便手机远程开发。': 'Only Downloads is authorized. Add your real code workspace folder for remote development.',
    '浏览': 'Browse',
    '添加': 'Add',
    '移除': 'Remove',
    '调整本地监听端口与更新/依赖下载加速镜像': 'Configure local bridge port and download mirrors.',
    '本地服务与镜像': 'Local Service & Mirrors',
    '本机监听端口': 'Local Listen Port',
    '避免与 Clash 等代理工具冲突，保存后重启生效': 'Avoid port conflicts with proxy tools (restarts to apply).',
    'GitHub 下载加速 / 代理地址': 'GitHub Download Mirror / Proxy',
    '留空则直连 GitHub Releases，国内推荐保持默认': 'Leave blank for direct GitHub Releases.',
    '把本机编程助手开放为标准 OpenAI / OpenRouter 接口，供 Cherry Studio、翻译插件或脚本复用': 'Expose local coding agents as a standard OpenAI / OpenRouter API for Cherry Studio or scripts.',
    '复制地址': 'Copy URL',
    '复制 Key': 'Copy Key',
    '复制示例': 'Copy cURL',
  });

  Object.assign(DICT, {
    // Sessions, Updates & Modals
    '全部': 'All',
    '全部智能体': 'All Agents',
    '全部折叠': 'Collapse',
    '全部展开': 'Expand',
    '刚刚': 'now',
    '未分组': 'Ungrouped',
    '默认工作区': 'Default Workspace',
    '暂无匹配会话': 'No matching sessions',
    '发送': 'Send',
    '排队': 'Queue',
    '加载会话中...': 'Loading sessions...',
    '选择一个会话实时同屏': 'Select a session for live sync',
    '手机端与桌面端共享同一条 Bridge 实时事件流': 'Mobile and desktop share the same live Bridge event stream',
    '点击左侧任意会话，即可实时查看并与手机端同步对话': 'Pick any session on the left to inspect and chat in real time with mobile',
    '检查更新': 'Updates',
    '重新检查': 'Recheck',
    '客户端版本': 'Client Versions',
    'MeshDesk Bridge（本机）': 'MeshDesk Bridge (Local)',
    'MeshDesk Android（移动端）': 'MeshDesk Android (Mobile)',
    '更新 Desk': 'Update Desk',
    '下载 APK': 'Download APK',
    '加速/代理地址': 'Mirror / Proxy',
    '检查中...': 'Checking...',
    '通知信息': 'Notifications',
    '清空': 'Clear',
    '暂无通知记录': 'No notifications yet',
    '任务执行中': 'Running Task',
    '安装智能体': 'Install Agent',
    '准备中...': 'Preparing...',
    '取消安装': 'Cancel',
    '完成': 'Done',
    '仅监听': 'Loopback only on',
    '本机回环且默认只读（不修改文件、不执行高危命令）。兼容': 'and read-only by default (no file edits or risky commands). Supports',
    '与': 'and',
    '，模型名按': ', route models via',
    '指定（如': '(e.g.',
    '工具/模型': 'provider/model',
  });

  const PH_DICT = {
    '搜索项目或会话...': 'Search projects or sessions...',
    '输入指令（运行中自动排队），手机端同步可见...': 'Send a prompt (auto-queued while running), synced with mobile...',
    '搜索设备名、系统或 ID...': 'Search device name, OS, or ID...',
    '输入项目路径，如 E:\\apps': 'Enter workspace path, e.g. E:\\apps',
    '输入目录路径，如 E:\\apps': 'Enter workspace path, e.g. E:\\apps',
    '显示名称': 'Display name',
    '启动命令，如 opencode acp': 'Start command, e.g. opencode acp',
    '官方中继地址': 'Official relay URL',
    '粘贴 mdk1. 开头体验/订阅凭证（同 Wi-Fi 局域网无需填写）': 'Paste mdk1.* cloud token (optional on same Wi-Fi LAN)',
    '如 腾讯云上海 / 香港节点': 'e.g. Shanghai / Hong Kong Node',
    'http://服务器IP:9443': 'http://server-ip:9443',
    '编辑时留空保持原口令': 'Leave empty to keep existing secret',
    '如 chrisfang': 'e.g. my-workstation',
    '如 HarmonyOS Sans SC, LXGW WenKai': 'e.g. Inter, SF Pro Text, LXGW WenKai',
    '留空则直连 GitHub': 'Leave blank for direct GitHub',
  };

  const origText = new WeakMap();
  let observer = null;
  let rafId = null;
  let lastLanguage;

  function getLangPref() { return localStorage.getItem(LANG_KEY) || 'system'; }
  function isEn() {
    const pref = getLangPref();
    if (pref === 'en') return true;
    if (pref === 'zh') return false;
    return !(navigator.language || 'zh').toLowerCase().startsWith('zh');
  }

  function translateText(zh) {
    if (DICT[zh]) return DICT[zh];
    let s = zh;
    let changed = false;
    if (/(\d+)\s*模型/.test(s)) { s = s.replace(/(\d+)\s*模型/g, (_, n) => `${n} ${n === '1' ? 'model' : 'models'}`); changed = true; }
    if (/(\d+)\s*会话/.test(s)) { s = s.replace(/(\d+)\s*会话/g, (_, n) => `${n} ${n === '1' ? 'chat' : 'chats'}`); changed = true; }
    if (/(\d+)\s*分钟前/.test(s)) { s = s.replace(/(\d+)\s*分钟前/g, '$1m ago'); changed = true; }
    if (/(\d+)\s*小时前/.test(s)) { s = s.replace(/(\d+)\s*小时前/g, '$1h ago'); changed = true; }
    if (/^安装\s+(.+)$/.test(s)) { s = s.replace(/^安装\s+(.+)$/, 'Install $1'); changed = true; }
    if (/^升级\s+(.+)$/.test(s)) { s = s.replace(/^升级\s+(.+)$/, 'Upgrade $1'); changed = true; }
    return changed ? s : null;
  }

  function applyI18n() {
    const en = isEn();
    const pref = getLangPref();
    document.documentElement.lang = en ? 'en' : 'zh-CN';
    const language = en ? 'en' : 'zh';
    if (lastLanguage !== language) {
      lastLanguage = language;
      window.dispatchEvent(new CustomEvent('meshdesk-language', {detail:language}));
    }
    ['system', 'zh', 'en'].forEach((k) => {
      document.getElementById('lang-' + k)?.classList.toggle('active', pref === k);
    });
    if (observer) observer.disconnect();
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    let node;
    while ((node = walker.nextNode())) {
      const parent = node.parentElement;
      if (!parent || parent.tagName === 'SCRIPT' || parent.tagName === 'STYLE' || parent.tagName === 'PRE') continue;
      const cur = node.nodeValue || '';
      const trimmed = cur.trim();
      if (!trimmed) continue;
      if (!origText.has(node)) {
        const tr = translateText(trimmed);
        if (tr) origText.set(node, cur);
      }
      const rawZh = origText.get(node);
      if (rawZh) {
        if (en) {
          const lead = rawZh.match(/^\s*/)[0];
          const tail = rawZh.match(/\s*$/)[0];
          const tr = translateText(rawZh.trim());
          if (tr) node.nodeValue = lead + tr + tail;
        } else {
          node.nodeValue = rawZh;
        }
      }
    }
    document.querySelectorAll('input[placeholder]').forEach((inp) => {
      if (!inp.dataset.phZh && PH_DICT[inp.placeholder]) inp.dataset.phZh = inp.placeholder;
      if (inp.dataset.phZh) inp.placeholder = en ? PH_DICT[inp.dataset.phZh] : inp.dataset.phZh;
    });
    if (observer) observer.observe(document.body, { childList: true, subtree: true, characterData: true });
  }

  function scheduleI18n() {
    if (rafId) return;
    rafId = requestAnimationFrame(() => { rafId = null; applyI18n(); });
  }

  window.t = function (zh, en) { return isEn() ? en : zh; };
  window.applyI18n = applyI18n;
  window.setLanguage = function (lang) {
    localStorage.setItem(LANG_KEY, lang);
    applyI18n();
  };

  window.addEventListener('languagechange', applyI18n);
  window.addEventListener('storage', e => { if (e.key === LANG_KEY) applyI18n(); });

  function bootI18n() {
    observer = new MutationObserver(scheduleI18n);
    applyI18n();
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', bootI18n);
  else bootI18n();
})();
