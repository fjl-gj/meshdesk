# MeshDesk Roadmap

## Shipped Milestones (`v0.3` → `v0.10.x`)

- **v0.3.x – v0.6.x**：端到端加密（`X25519 + HKDF-SHA256 + AES-256-GCM`）、单端口零知识 Relay、基础多智能体 Bridge、品牌重构为 **MeshDesk**（`com.meshdesk.app`、`meshdesk-pair://`）、项目目录分组与实时模型切换。
- **v0.7.x – v0.8.x**：多中继池、LAN/Relay 双模配对、组件级独立版本清单（`versions.json` → `release-manifest.json` SHA-256 校验）、DeepSeek (`dsh`) 接入、E2EE 图片上传与断点续传 OTA。
- **v0.9.x**：手机端「最近 / 项目」双视图、对话侧滑抽屉秒切会话、多会话并发流保活、工具调用折叠时间线、镜像直查更新。
- **v0.10.x（当前 · 控制面成熟版）**：
  - **原生常驻协议升级**：Antigravity (`agy acp`) + Codex (`codex app-server` JSON-RPC v2) + Claude Code (`stream-json`) + Gemini CLI + DeepSeek；修复 Windows 目录联接（Junction）会话扫描。
  - **原生跨平台桌面端**：Wails v2 原生桌面应用（Windows / macOS / Linux），系统托盘、开机自启与静默子进程。
  - **工程级协作与安全**：E2EE Git Diff 审阅与回退、全局 SSE 事件总线、跨端高危操作审批卡（HITL）、自定义 Prompt 模板、主机诊断日志查看器、原子化运行/队列调度加固。
  - **统一远程终端 & SSH**：新增独立「终端」Tab，支持 Bridge E2EE 流式 Shell（含跨平台整棵进程树 `Ctrl+C` 清理）与本地 AES-256-GCM 加密标准 SSH 客户端。
  - **移动端体验与语音打磨**：四栏精简布局（会话 · 主机 · 终端 · 我的）、按应用彻底隔离工作区（应用 → 项目 → 会话）+ 顶部横向筛选栏、按住说话（ASR）与 Android TTS 语音朗读修复、双语国际化。

- **v0.11.x – v0.12.6（当前 · 生产级体验与安全加固）**：
  - **移动端极致交互与防白屏**：微信级 0ms 按住说话与滑手取消、横屏代码/Diff 审阅与逐文件本地安全 Commit、会话内搜索与 Markdown 导出、独立 `SelectionArea` 跨段划选复制、Android Skia 抗白屏与轻量丝滑动效（呼吸灯、波浪点、冷启动骨架屏、空会话快捷引导、底栏滑动胶囊）。
  - **桌面端 & 多智能体生态**：新增 `OpenCode` 与 `WorkBuddyAI` 探测、WindowsApps Codex Desktop CLI 自动优先识别、桌面端品牌分类筛选与三栏设备列表重构、Desktop ↔ APK 双向工作区同步与原子缓存落盘。
  - **全栈安全与稳定性**：E2EE GCM Nonce 校验、常量时间配对码比对、`RateLimiter` 暴力破解防护、上传白名单与 16MB 载荷上限、ACP 回合后防误重载冷却与手机端 4 秒重连宽限。
  - **官方门面上线**：启用官方域名 **[meshdeskai.com](https://meshdeskai.com)**，提供独立静态下载着陆页与白名单下载加速 Worker（`dl.meshdeskai.com`）。

## Next: MeshDesk Cloud & 2.0 演进（`v0.12.x` → `v0.13.x`）

- **Open-Core 官方托管中继（MeshDesk Cloud）**
  - 为 `services/relay` 增加轻量无状态 Token 鉴权（`uid` / `exp` / `max_nodes`），桌面端与 APK 拆分「官方云中继（30 秒零配置）」与「Self-Host 自建（永久开源免登录）」双模式，坚持全链路零知识端到端加密。
- **跨平台移动 Web / PWA（支持 iPhone / iPad）**
  - 基于浏览器原生 WebCrypto（`X25519` / `AES-GCM`）构建零知识移动端 PWA，解决 iOS 用户零安装秒开需求。
- **声明式本地工作流与定时调度**
  - Bridge 端轻量 Workflow 执行器（`shell` / `agent` / `approval` / `notify`）与持久化 Cron 定时日报，配合手机端跨端审批卡实现无人值守自动化。
