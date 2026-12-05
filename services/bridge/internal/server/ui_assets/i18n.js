(function () {
  const LANG_KEY = 'meshdesk_lang';
  const DICT = {
    '会话': 'Sessions',
    '智能体': 'Agents',
    '添加 ACP': 'Add ACP',
    '本机 OpenRouter 兼容网关': 'Local OpenRouter Gateway',
    '复制地址': 'Copy URL',
    '复制 Key': 'Copy Key',
    '复制示例': 'Copy cURL',
    '设备连接': 'Devices',
    '云端中继': 'Cloud Relay',
    '刷新': 'Refresh',
    '全部': 'All',
    '运行中': 'Running',
    '发送': 'Send',
    '停止': 'Stop',
    '排队': 'Queue',
    '加载会话中...': 'Loading sessions...',
    '选择一个会话实时同屏': 'Select a session for live sync',
    '手机端与桌面端共享同一条 Bridge 实时事件流': 'Mobile and desktop share the same live Bridge event stream',
    '点击左侧任意会话，即可实时查看并与手机端同步对话': 'Pick any session on the left to inspect and chat in real time with mobile',
    '允许目录': 'Allowed Directories',
    '浏览': 'Browse',
    '添加': 'Add',
    '扫码配对': 'QR Pairing',
    '局域网': 'LAN',
    '刷新二维码': 'Refresh QR',
    '复制链接': 'Copy Link',
    '已绑定设备': 'Paired Devices',
    '本机 ADB 设备': 'Local ADB Devices',
    '吊销': 'Revoke',
    '刚刚活跃': 'Active now',
    '暂无已绑定设备，请使用手机端扫码配对': 'No paired devices yet. Scan the QR code on mobile to pair.',
    '批量测速': 'Probe All',
    '安装命令': 'Install Cmd',
    '新增中继': 'Add Relay',
    '名称': 'Name',
    '中继地址': 'Relay URL',
    '通道口令': 'Secret',
    '节点名称': 'Node ID',
    '测试连接': 'Test',
    '保存': 'Save',
    '取消': 'Cancel',
    '中继列表': 'Relay Pool',
    '加载中...': 'Loading...',
    '检查更新': 'Updates',
    '重新检查': 'Recheck',
    '客户端版本': 'Client Versions',
    'MeshDesk Bridge（本机）': 'MeshDesk Bridge (Local)',
    'MeshDesk Android（移动端）': 'MeshDesk Android (Mobile)',
    '更新 Desk': 'Update Desk',
    '下载 APK': 'Download APK',
    '加速/代理地址': 'Mirror / Proxy',
    '设置': 'Settings',
    '外观主题': 'Appearance',
    '显示语言': 'Language',
    '跟随系统': 'System',
    '深色': 'Dark',
    '浅色': 'Light',
    '下载加速 / 代理地址': 'Download Mirror / Proxy',
    '任务完成后自动结束提示': 'Auto-dismiss completed tasks',
    '执行成功 4 秒后自动收起并写入通知记录': 'Collapse after 4s and log to notifications',
    '桌面系统通知': 'Desktop Notifications',
    '任务完成或异常时发送系统通知': 'Show OS toast on task completion or error',
    '开机自动启动': 'Launch on Startup',
    '登录 Windows 时自动静默运行 MeshDesk': 'Start MeshDesk silently on Windows login',
    '彻底退出 MeshDesk': 'Quit MeshDesk',
    '通知信息': 'Notifications',
    '清空': 'Clear',
    '暂无通知记录': 'No notifications yet',
    '任务执行中': 'Running Task',
  };
  const PH_DICT = {
    '搜索项目或会话...': 'Search projects or sessions...',
    '输入指令（运行中自动排队），手机端同步可见...': 'Send a prompt (auto-queued while running), synced with mobile...',
    '输入目录路径，如 E:\\apps': 'Enter workspace path, e.g. E:\\apps',
    '如 腾讯云上海 / 香港节点': 'e.g. Shanghai / Hong Kong Node',
    'http://服务器IP:9443': 'http://server-ip:9443',
    '编辑时留空保持原口令': 'Leave empty to keep existing secret',
    '如 chrisfang': 'e.g. my-workstation',
    '留空则直连 GitHub': 'Leave blank for direct GitHub',
  };

  function getLangPref() {
    return localStorage.getItem(LANG_KEY) || 'system';
  }
  function isEn() {
    const pref = getLangPref();
    if (pref === 'en') return true;
    if (pref === 'zh') return false;
    return !(navigator.language || 'zh').toLowerCase().startsWith('zh');
  }
  function applyI18n() {
    const en = isEn();
    const pref = getLangPref();
    document.documentElement.lang = en ? 'en' : 'zh-CN';
    ['system', 'zh', 'en'].forEach((k) => {
      const el = document.getElementById('lang-' + k);
      if (el) el.classList.toggle('active', pref === k);
    });
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    let node;
    while ((node = walker.nextNode())) {
      const parent = node.parentElement;
      if (!parent || parent.tagName === 'SCRIPT' || parent.tagName === 'STYLE') continue;
      if (!parent.dataset.i18nZh) {
        const trimmed = node.nodeValue.trim();
        if (DICT[trimmed]) parent.dataset.i18nZh = trimmed;
      }
      const zh = parent.dataset.i18nZh;
      if (zh && DICT[zh]) node.nodeValue = en ? DICT[zh] : zh;
    }
    document.querySelectorAll('input[placeholder]').forEach((inp) => {
      if (!inp.dataset.phZh && PH_DICT[inp.placeholder]) {
        inp.dataset.phZh = inp.placeholder;
      }
      if (inp.dataset.phZh) {
        inp.placeholder = en ? PH_DICT[inp.dataset.phZh] : inp.dataset.phZh;
      }
    });
  }
  window.t = function (zh, en) { return isEn() ? en : zh; };
  window.setLanguage = function (lang) {
    localStorage.setItem(LANG_KEY, lang);
    applyI18n();
  };
  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', applyI18n);
  } else {
    applyI18n();
  }
})();
