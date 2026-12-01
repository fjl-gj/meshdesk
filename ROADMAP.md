# Roadmap (v0.4.0+)

本文件记录已完成底座之后的下一阶段核心演进规划，便于跨会话直接承接实施。

## v0.4.0 — 随身会话同步终端 + 可视化配置 + 三端在线更新

### 1. 电脑已有历史会话自动发现与同步（最高优先级）
- **Antigravity 历史会话**：扫描本机 `~/.gemini/antigravity/brain/<conversation-id>/`，解析 `.system_generated/logs/transcript.jsonl` 展示历史对话与状态；已装 `agy` CLI 时支持直接续聊。
- **Codex 历史会话**：扫描本机 `~/.codex/sessions/**/*.jsonl`，解析完整对话记录与 `thread_id`，手机端打开即可回看历史并通过 `codex exec resume <thread_id>` 无缝续聊。
- **移动端交互升级**：进入主机后默认直接展示电脑上所有已有历史/活跃会话列表（按最近活跃排序，附 Provider 徽章与产物数）；「新建会话」改为次要快捷入口。

### 2. 电脑端 Bridge 内置配置 Web UI（`http://127.0.0.1:7890/ui`）
- 通过 Go `embed` 直接打包进单文件 `agy-bridge`（零外部前端部署）：
  - 大号 **E2EE 一次性配对二维码**（支持一键刷新，手机直接扫码配对）
  - 可视化配置各 Provider（Antigravity / Codex / Claude / OpenAI & Gemini API）的可执行路径、扫描目录、默认模型与沙箱级别
  - 可视化管理 `--allow-dir` 目录白名单与已授权手机设备（一键吊销）

### 3. 会话产物中心（Artifacts & Media）
- 每个会话页支持「对话 / 产物」双视图：
  - **文字产物（`.md` / 代码 / 日志）**：移动端原生 Markdown 排版与代码块高亮阅读
  - **图片产物（`.png` / `.jpg` / `.webp`）**：缩略图浏览、缩放查看、一键保存至手机相册
  - **视频与大文件（`.mp4` / `.mov` 等）**：通过 E2EE 分片流式下载与本地播放

### 4. 三端在线更新（支持国内加速镜像 `GH_PROXY`）
- **Android App**：检测 GitHub Releases 新版本、弹窗展示更新日志、带进度条下载 APK 并调起系统安装器覆盖升级（配置固定 Release 签名 Keystore 保护本地 E2EE 密钥不丢失）。
- **电脑端 `agy-bridge`**：`--update` 命令及本地 Web UI 一键原地更新重启。
- **服务器端 `agy-relay`**：`--update` 一键原地更新并重启 `systemd` 服务。
