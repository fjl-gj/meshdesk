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

## Next: MeshDesk 2.0 — 本地工作流与自动化中枢（`v0.11.x`）

- **M1 (`v0.11.0`) 声明式本地工作流引擎**
  - Bridge 端轻量 Workflow Store & 顺序编排执行器，支持 `shell`、`agent`（调用本地 AGY / Codex / Claude）、`approval`（复用跨端 HITL 审批卡）、`notify` 节点与 `{{prev.output}}` 上下文传参。
  - 手机端 & 桌面端提供工作流列表、一键触发与实时 SSE 步骤日志查看。
- **M2 (`v0.11.1`) 定时调度（Cron）与执行日报**
  - 内置持久化 Cron 调度器、运行历史与结构化结果报告，任务完成后自动推送摘要到手机。
- **M3 (`v0.11.2`) 事件触发器与开箱模板库**
  - 目录文件监听 / Git Hook / Webhook 触发器 + 预置高频工作流模板（夜间测试自愈、提交前自动 Code Review、VPS 健康巡检等）。
- **Open-Core 商业化与生态演进**
  - 保持客户端、Bridge 与单机 Relay 开源透明；面向无自建服务器用户规划托管 Cloud Relay、iOS 客户端与多机 Pro 同步服务。
