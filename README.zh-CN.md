<div align="center">

<img src="services/bridge/assets/meshdesk-icon.png" alt="MeshDesk AI Logo" width="76" />

# MeshDesk AI

**开源、零信任、端到端加密（E2EE）的本地 AI 编程智能体统一控制平台**

[![Website](https://img.shields.io/badge/官网-meshdeskai.com-22c55e?style=flat-square)](https://meshdeskai.com)
[![Release](https://img.shields.io/github/v/release/fjl-gj/meshdesk?style=flat-square&color=18181b)](https://github.com/fjl-gj/meshdesk/releases)
[![License](https://img.shields.io/badge/协议-Apache--2.0-2563eb?style=flat-square)](LICENSE)
[![Desktop](https://img.shields.io/badge/桌面端-Windows%20%7C%20macOS%20%7C%20Linux-27272a?style=flat-square)](https://meshdeskai.com/#download)
[![Mobile](https://img.shields.io/badge/移动端-Android%20arm64-27272a?style=flat-square)](https://meshdeskai.com/#download)
[![Crypto](https://img.shields.io/badge/端到端加密-X25519%20%2B%20AES--256--GCM-16a34a?style=flat-square)](#安全与三端架构)

[English](README.md) · **简体中文** · [官方网站与加速下载](https://meshdeskai.com)

<br/>

<img src="docs/screenshots/meshdesk-demo.gif" alt="MeshDesk AI 端到端演示" width="820" />

</div>

---

**MeshDesk AI** 将你电脑本地的六大主流 AI 编程智能体——**OpenCode**、**WorkBuddy (CodeBuddy)**、**DeepSeek Harness (`dsh`)**、**Claude Code**、**ChatGPT / Codex** 与 **Antigravity (`agy`)**——整合为一套端到端加密的统一工作台，支持在桌面端或 Android 手机端随时通过局域网或 4G/5G 远程发起对话、实时流式续聊与代码审阅。

你的提示词、源代码、Diff 与凭据仅在自己的设备之间直达；即便启用云端中继，服务器也**仅转发密文，零密钥、零明文**。

## 核心能力

- **智能体与运行依赖一键部署**
  - **免管理员便携运行时**：自动在程序同级目录隔离部署官方 Node.js LTS 与 Git（带 `SHASUMS256` 校验与国内镜像回退），不污染系统环境。
  - **CLI 与桌面版一键安装**：支持实时流式日志一键安装、升级、覆盖重装与卸载各智能体 CLI；Windows 支持点击 `↓ 桌面版` 通过微软官方 `winget` 一键安装 5 大桌面客户端（缺少 `winget` 时自动提供官网下载通道）。
  - **自动执行登录终端 + DeepSeek 免 API Key**：点击绿色 `● CLI版` 自动弹出已注入便携 `PATH` 的终端并直接运行登录命令（`claude` / `codebuddy` / `codex login` / `dsh --profile web` / `opencode`）。完成 `dsh --profile web` 账号登录后，ACP 通道自动继承 `deepseek-account`，无需额外 API Key 即可在手机端多轮续聊。
- **原生常驻协议与 PC ↔ 手机双向实时同步**
  - 原生对接 `ACP JSON-RPC`、`codex app-server`、`stream-json` 协议（拒绝脆弱抓屏），默认懒启动（空闲零内存、15 分钟自动回收）并支持桌面端手动 **启动 / 停止**。
  - 基于全局 SSE 事件总线实现 **桌面端 ↔ 手机端双向实时同步**；手机端卸载重装 APK 后可自动从电脑 Bridge 完整恢复历史会话与记录。
  - **零代码自定义 ACP**：在桌面端填入任意标准 ACP CLI 启动命令即可写入 `~/.meshdesk/acp-agents.json` 热接入。
- **面向真实工程的 Android 移动工作台**
  - **按应用隔离的工作区**：支持按智能体与项目分组隔离，同名仓库不混杂；基础模型与推理强度独立切换。
  - **加密远程终端 + SSH 密钥库 + 5G 本地端口预览**：内置端到端加密流式 Shell（支持跨平台整棵进程树 `Ctrl+C` 清理）与 AES-256-GCM 加密 SSH 托管；在对话中直接点击 `localhost:<端口>` 即可通过 5G 端到端加密预览电脑本地开发页面。
  - **跨端高危审批（HITL）、Git Diff 与语音派活**：高危操作跨端弹窗审批，支持手机查看/提交/回退 Git Diff，内置按住说话（ASR）与语音播报（TTS）。
- **本机 OpenAI / OpenRouter 兼容网关（`/local/v1`）**
  - 严格限定 `127.0.0.1` 回环并由自动生成的本机 API Key（`~/.meshdesk/gateway_key.txt`）保护，支持 `model: "<provider>/<model>"` 路由、`X-MeshDesk-Session-Key` 持久上下文、`reasoning_content` 思考流及默认 **`readonly` 只读防改盘沙箱**。

## 智能体支持矩阵

| 智能体 | 一键安装支持 | 执行协议 | 本地历史同步 | 原生续聊 |
|---|---|---|---|---|
| **OpenCode (`opencode`)** | CLI (`npm`) + 桌面版 (`winget`) | 常驻 ACP (`opencode acp --pure`) | Bridge 与 ACP 会话 | 支持 (`session/resume`) |
| **WorkBuddy (`codebuddy`)** | CLI (`npm`) + 桌面版 (`winget`) | `stream-json` + `--resume` | `~/.workbuddy/projects/*/*.jsonl` | 支持 (`--resume`) |
| **DeepSeek Harness (`dsh`)** | CLI (`npm`) + 桌面版 (官方直装) | 常驻 ACP (`dsh --profile acp`) | `~/.dsh/sessions/**/session.v4.jsonl.zstd` | 支持 (`session/resume`) |
| **Claude Code (`claude`)** | CLI (`npm`) + 桌面版 (`winget`) | `stream-json` (`--include-partial-messages`) | `~/.claude/projects/*/*.jsonl` | 支持 (`--resume`) |
| **ChatGPT / Codex (`codex`)** | CLI (`npm`) + 桌面版 (`winget`) | 常驻 `codex app-server` JSON-RPC v2 | `~/.codex/sessions/*.jsonl` | 支持 (`thread/resume`) |
| **Antigravity (`agy`)** | 官方脚本 + 桌面版 (`winget`) | 常驻 ACP (`agy acp --stdio`) | `conversation_summaries.db` + `transcript.jsonl` | 支持（桌面 IDE & CLI） |
| **自定义 ACP Agent** | 任意标准 ACP CLI | 常驻 ACP JSON-RPC | `~/.meshdesk/acp-agents.json` | 支持 (`session/resume`) |

## 安全与三端架构

```mermaid
flowchart LR
    M["MeshDesk AI 移动端<br/>(Flutter Android)"]
    R["云端中继（可选）<br/>单端口零知识密文代理"]
    B["MeshDesk AI 桌面端 / Bridge<br/>(Go + Wails v2)"]
    A["本地 AI 智能体<br/>OpenCode · WorkBuddy · dsh · Claude · Codex · Agy"]

    M <== "E2EE 端到端密文 (X25519 + AES-256-GCM)" ==> R
    B -- "出站反向 yamux 隧道 (无需公网 IP)" --> R
    M -. "局域网直连 E2EE (同 Wi-Fi)" .-> B
    B <--> A
```

- **端到端加密（E2EE）**：基于 `X25519` 密钥协商 + `HKDF-SHA256` + `AES-256-GCM` 保护所有 JSON 载荷、附件上传、远程终端、本地端口预览与 SSE 流式输出，并附带防重放请求签名（`X-MeshDesk-*`）。
- **本地控制面严格回环隔离**：`/local/*` 与 `/ui` 仅接受 `127.0.0.1` 访问，启用单进程本地令牌（`X-MeshDesk-Local-Token`）及防 DNS Rebinding 的 `Host` / `Origin` 校验。
- **零知识云中继**：同时支持自建单端口 Linux 中继与官方托管凭证（`mdk1.*`），中继服务器不持有任何加密密钥或设备凭据。

## 三步快速开始

### 1. 在电脑端启动 MeshDesk AI
从 **[meshdeskai.com](https://meshdeskai.com/#download)**（内置加速通道）或 [GitHub Releases](https://github.com/fjl-gj/meshdesk/releases) 下载对应平台版本：
- **Windows x64** — 运行 `MeshDesk-Setup-x64.exe` 安装到当前用户，可从开始菜单启动、选择创建桌面快捷方式，在「已安装的应用」里卸载。便携版直接运行 `MeshDesk-windows-amd64.exe`。两种版本共用本机配置和配对数据，切换或覆盖安装前请先从系统托盘退出 Studio。
- **macOS**：解压 `MeshDesk-macos-arm64.zip`（Apple Silicon）或 `MeshDesk-macos-amd64.zip`（Intel）并拖入「应用程序」（未签名版本首次打开可运行 `xattr -cr /Applications/MeshDesk.app`）。
- **Linux**：运行 `MeshDesk-linux-amd64`（需 GTK3 / WebKit2GTK 4.1），或使用零依赖无头版 `meshdesk-bridge-linux-amd64` / `arm64`。
- **命令行无头模式**：
  ```powershell
  .\scripts\start-bridge.ps1 -AllowDir "E:\apps\your-project"
  ```
  启动后在本机访问 `http://127.0.0.1:7890/ui` 即可一键安装智能体、绑定设备与配置中继。

### 2. 配对 Android 手机客户端
从 [GitHub Releases](https://github.com/fjl-gj/meshdesk/releases) 安装 `meshdesk-android-arm64.apk`（包名 `com.meshdesk.app`）：
1. 点击 **「扫码」** 扫描桌面端「设备连接」中 120 秒有效的一次性 `meshdesk-pair://` 二维码。
2. 进入 **「会话」** 即可查看、新建并跨端续聊所有已安装智能体的对话。

### 3. 可选：自建单端口零知识云中继（4G/5G 外网访问）
在任意 Ubuntu / Linux 服务器执行一键安装（仅需放行 **1 个 TCP 端口**，如 `9443`）：
```bash
curl -fSL "https://gh-proxy.org/https://github.com/fjl-gj/meshdesk/releases/latest/download/install-relay-ubuntu.sh" -o /tmp/install-relay-ubuntu.sh
sudo GH_PROXY="https://gh-proxy.org/" FORCE_UPDATE=1 bash /tmp/install-relay-ubuntu.sh 9443 <YOUR_STRONG_SECRET>
```
在桌面端 **「云端中继」** 填入服务器地址与口令，点「测速」→「启用」即热切换上线，并可一键同步至手机端。

## 界面截图

<p align="center">
  <img src="docs/screenshots/desktop-console.png" alt="MeshDesk AI 桌面端控制台" width="780" />
</p>

<p align="center">
  <img src="docs/screenshots/mobile-sessions.png" alt="移动端会话中心" width="240" />
  &nbsp;&nbsp;
  <img src="docs/screenshots/mobile-chat.png" alt="移动端流式对话" width="240" />
  &nbsp;&nbsp;
  <img src="docs/screenshots/mobile-voice.png" alt="移动端语音与设置" width="240" />
</p>

## 三端一键 OTA 与源码构建

- **三端内置 OTA 更新**：桌面端 / Bridge、云端中继（SHA-256 校验）与 Android APK 均支持应用内一键升级。
- **Windows 从源码全量构建**：
  ```powershell
  .\scripts\build-all.ps1
  ```

## 仓库目录结构

| 目录 | 说明 | 文档 |
|---|---|---|
| `apps/mobile/` | Flutter Android 客户端（`com.meshdesk.app`） | [apps/mobile/README.md](apps/mobile/README.md) |
| `services/bridge/` | Go 跨平台 E2EE Bridge 与 Wails v2 桌面端 | [services/bridge/README.md](services/bridge/README.md) |
| `services/relay/` | Linux Go 单端口零知识 `yamux` 中继服务 | [services/relay/README.md](services/relay/README.md) |
| `scripts/` | 全量构建脚本、Windows 启动脚本与 Ubuntu 中继安装脚本 | — |
| `ROADMAP.md` | 版本演进与产品路线图 | [ROADMAP.md](ROADMAP.md) |
| `CHANGELOG.md` | 完整版本变更日志 | [CHANGELOG.md](CHANGELOG.md) |

## 开源协议与交流

- **开源协议**：[Apache License 2.0](LICENSE) — 开源、支持自建、商业友好。
- **问题反馈与需求建议**：[fjl-gj/meshdesk/issues](https://github.com/fjl-gj/meshdesk/issues)
- **微信交流**：`VDAITOP`
