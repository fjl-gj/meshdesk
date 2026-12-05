<div align="center">

<img src="services/bridge/assets/meshdesk-icon.png" alt="MeshDesk Logo" width="76" />

# MeshDesk

**开源、零信任、端到端加密（E2EE）的本地 AI 编程智能体移动总控台**

[![Website](https://img.shields.io/badge/官网-meshdeskai.com-22c55e?style=flat-square)](https://meshdeskai.com)
[![Release](https://img.shields.io/github/v/release/fjl-gj/meshdesk?style=flat-square&color=18181b)](https://github.com/fjl-gj/meshdesk/releases)
[![License](https://img.shields.io/badge/协议-Apache--2.0-2563eb?style=flat-square)](LICENSE)
[![Platform](https://img.shields.io/badge/桌面端-Windows%20%7C%20macOS%20%7C%20Linux-27272a?style=flat-square)](https://meshdeskai.com/#download)
[![Mobile](https://img.shields.io/badge/移动端-Android%20arm64-27272a?style=flat-square)](https://meshdeskai.com/#download)
[![Security](https://img.shields.io/badge/加密协议-X25519%20%2B%20AES--256--GCM-16a34a?style=flat-square)](#安全与三端架构)

[English](README.md) · **简体中文** · [官网与国内加速下载](https://meshdeskai.com)

<br/>

<img src="docs/screenshots/meshdesk-demo.gif" alt="MeshDesk End-to-End Demo" width="820" />

</div>

---

MeshDesk 让你通过 Android 手机，在局域网或 4G/5G 外网下随时通过文字或**语音**查看、接管并续聊电脑本地运行的 **Antigravity (`agy`)**、**ChatGPT / Codex (`codex`)**、**Claude Code (`claude`)**、**DeepSeek (`dsh`)**、**WorkBuddy (`codebuddy`)**、**OpenCode (`opencode`)** 与 **Gemini CLI (`gemini`)** 编程任务——全程端到端加密，中继服务器零密钥、零明文。

## 核心亮点

- **统一懒启动 ACP 进程池 + 本机 OpenRouter 兼容网关（`/local/v1`）**
  - **桌面端按需启停**：所有常驻 ACP / App-Server 默认懒启动（开机零额外内存、15 分钟空闲自动回收），可在桌面端「智能体」页一键手动 **启动 / 停止** 常驻进程。
  - **本机 OpenAI / OpenRouter 兼容网关**：严格限定 `127.0.0.1` 回环并带自动生成的本地 API Key（`~/.meshdesk/gateway_key.txt`）与本机 CORS 防护；支持 `model: "<provider>/<model>"` 统一路由、持久化 `X-MeshDesk-Session-Key` 上下文复用、实时 `reasoning_content` 思考流，以及默认 **`readonly` 硬只读防改盘沙箱**，让你的写作/审校软件安全调用本机全部 Agent。
  - **零代码扩展自定义 ACP**：在桌面端「添加 ACP」填入一行启动命令（如 `opencode acp`、`claude-code-acp`）即可写入 `~/.meshdesk/acp-agents.json` 热接入。
- **原生常驻协议对接（不搞脆弱抓屏与假摘要）**
  - **Antigravity (`agy`)**：原生 `agy acp --stdio` 续接桌面 IDE 原会话，不丢上下文。
  - **Codex (`codex`)**：官方常驻 `codex app-server` JSON-RPC v2，支持 `read-only` / `workspace-write` 底层沙箱与逐字流式推送。
  - **DeepSeek Harness (`dsh`)**：自动发现桌面版内置 `dsh.cmd`，原生常驻 `dsh --profile acp` 并直接解析 `~/.dsh/sessions` 多帧 `zstd` 历史会话。
  - **WorkBuddy (`codebuddy --acp`) & Claude Code (`claude`)**：原生 ACP / `stream-json` 协议 + 本地历史会话自动同步。
- **零信任端到端加密（E2EE）**
  - `X25519` 密钥协商 + `HKDF-SHA256` + `AES-256-GCM` 全载荷及 SSE 流式加密 + 防重放签名（`X-MeshDesk-*`）。
  - 120 秒一次性 `meshdesk-pair://` 二维码配对，用完即焚；自建单端口 Linux 云中继只透传密文，**不保存任何密钥**。
- **极速流畅的 Android 移动端体验（四栏精简布局：会话 · 主机 · 终端 · 我的）**
  - **按应用隔离工作区 + 顶部横向切换栏**：顶部一排 `全部 / Antigravity / Codex / Gemini / DeepSeek / Claude` 实时筛选；「全部 + 项目」视图按应用独立分区，同名仓库互不混杂。
  - **统一远程终端（Bridge E2EE Shell + 标准 SSH）**：内置加密流式项目 Shell（支持跨平台整棵进程树 `Ctrl+C` 清理）与本地 AES-256-GCM 加密 SSH 主机库，聊天页顶栏可一键直达当前项目目录终端。
  - **跨端高危审批（HITL）与 Git Diff 审阅**：高危命令自动拦截并跨端推送审批卡片，手机端可直接查看仓库改动 Diff、一键回退或发起 Review / Commit。
  - **实时 SSE 事件总线 + 语音交互**：全局 SSE 推送替代高频轮询，支持按住说话（ASR）、自动语音朗读（Android TTS）与可自定义快捷指令模板；内置主机诊断与实时日志查看器。
  - **尾部优先 5 条秒开 + 模型与推理档位分离选择**：同步电脑本机真实模型清单，支持独立切换基础模型与推理强度（`低 / 中 / 高 / 极高`）。
  - **主机双 Tab 聚合管理**：「自建主机」与「官方远控」分栏呈现，既可连自建 E2EE Bridge，也可直接扫 **Codex 官方 Remote** 二维码或登录 **Antigravity 官方账号总控台**。
- **原生 Windows 桌面端 + 跨平台 Bridge**
  - 原生 Windows 桌面应用（`MeshDesk.exe`，Wails v2 无边框界面、系统托盘常驻、开机自启、子进程完全静默无黑框闪烁），同时保留 macOS / Linux 命令行无头模式（`meshdesk-bridge`）。

## 智能体支持矩阵

| 智能体 | 本地会话发现 | 执行协议 | 原生续聊 | 模型与推理档位 | 流式输出 |
|---|---|---|---|---|---|
| **Antigravity (`agy`)** | `conversation_summaries.db` + `transcript.jsonl` + 产物预览 | 常驻 ACP JSON-RPC (`agy acp`) | 支持（桌面 IDE & CLI） | 基础模型 + `thought_level` | 实时 SSE |
| **ChatGPT / Codex (`codex`)** | `~/.codex/sessions/*.jsonl`（尾部读取 + 自动过滤内部子线程） | 常驻 `codex app-server` JSON-RPC v2 | 支持（`thread/resume`） | 读取本机 `models_cache.json` + `effort` | 实时 SSE |
| **Claude Code (`claude`)** | `~/.claude/projects/*/*.jsonl` | `stream-json`（`--include-partial-messages`） | 支持（`--resume`） | 模型 + `--effort` | 实时 SSE |
| **DeepSeek Harness (`dsh`)** | `~/.dsh/sessions/**/session.v4.jsonl.zstd` | 常驻 ACP JSON-RPC (`dsh --profile acp`) | 支持（`session/resume`） | `DeepSeek-V4.1-Flash` / `V4-Pro` + `off/low/high/max` | 实时 SSE + 思考流 |
| **WorkBuddy (`codebuddy`)** | `~/.workbuddy/projects/*/*.jsonl` | 常驻 ACP JSON-RPC (`codebuddy --acp`) | 支持（`session/resume`） | 原生 ACP `configOptions` | 实时 SSE + 思考流 |
| **OpenCode (`opencode`)** | 桌面端 & Bridge ACP 会话 | 常驻 ACP JSON-RPC (`opencode acp`) | 支持（`session/resume`） | 原生 ACP `configOptions` | 实时 SSE + 思考流 |
| **自定义 ACP Agent** | Bridge / ACP 会话 | 任意标准 ACP CLI（`~/.meshdesk/acp-agents.json`） | 支持（`session/resume`） | 原生 ACP `configOptions` | 实时 SSE + 思考流 |

## 安全与三端架构

```mermaid
flowchart LR
    M["MeshDesk 移动端<br/>(Flutter Android)"]
    R["MeshDesk 云端中继（可选）<br/>单端口零知识密文代理"]
    B["MeshDesk 桌面端 / Bridge<br/>(Go + Wails v2)"]
    A["本地 AI 智能体<br/>Antigravity ACP · Codex App-Server · Claude"]

    M <== "E2EE 端到端密文 (X25519 + AES-256-GCM)" ==> R
    B -- "出站反向 yamux 隧道 (无需公网 IP)" --> R
    M -. "局域网直连 E2EE (同 Wi-Fi)" .-> B
    B <--> A
```

- **本地控制面仅限回环访问**：`/local/*` 与 `/ui` 严格限定 `127.0.0.1` 本机访问，不对外暴露管理口。
- **零知识云中继**：VPS 中继仅转发加密信封，不存储任何 E2EE 会话密钥或设备凭据，且不占用手机 VPN 槽位。

## 三步快速开始

### 1. 在电脑端启动 MeshDesk 桌面端或 Bridge
推荐从 **[meshdeskai.com](https://meshdeskai.com/#download)**（内置国内加速下载通道）或 [GitHub Releases](https://github.com/fjl-gj/meshdesk/releases) 下载对应平台版本：
- **Windows 桌面端**：直接双击运行 `MeshDesk-windows-amd64.exe`，内置极简控制台、系统托盘、开机自启与扫码配对二维码。（开源版本暂未购 EV 签名证书，首次运行如遇 SmartScreen 提示，点击「更多信息 → 仍要运行」即可。）
- **macOS 桌面端**：下载 `MeshDesk-macos-arm64.zip`（Apple Silicon）或 `MeshDesk-macos-amd64.zip`（Intel），解压拖入「应用程序」即可（未签名版本首次打开可执行 `xattr -cr /Applications/MeshDesk.app` 或右键点击「打开」）。
- **Linux 桌面端**：直接运行 `MeshDesk-linux-amd64`（需系统已装 GTK3 / WebKit2GTK 4.1），无桌面服务器可继续使用零依赖无头版 `meshdesk-bridge-linux-amd64` / `arm64`。
- **命令行无头模式（全平台）**：
  ```powershell
  .\scripts\start-bridge.ps1 -AllowDir "E:\apps\your-project"
  ```
  启动后在本机浏览器访问 **http://127.0.0.1:7890/ui** 即可管理智能体、已配对设备与云端中继。

### 2. 安装 Android 手机客户端
从 [GitHub Releases](https://github.com/fjl-gj/meshdesk/releases) 下载安装 `meshdesk-android-arm64.apk`（包名 `com.meshdesk.app`）：
1. 点击底部左侧 **「扫码」** 按钮，扫描电脑端一次性 E2EE 二维码完成配对。
2. 进入 **「会话」** Tab，按「最近」或「项目」分组查看并续聊全部 Antigravity / Codex / Claude 对话。
3. 如需接入官方通道，切到 **「主机 → 官方远控」** 即可一键扫 **Codex 官方 Remote** 二维码或登录 **Antigravity 官方账号总控台**。

### 3. 部署自建零知识云端中继（可选，4G/5G 外网穿透）
在任意 Ubuntu / Linux 云服务器执行一键安装（仅需放行 **1 个 TCP 端口**，如 `9443`）：
```bash
curl -fSL "https://gh-proxy.org/https://github.com/fjl-gj/meshdesk/releases/latest/download/install-relay-ubuntu.sh" -o /tmp/install-relay-ubuntu.sh
sudo GH_PROXY="https://gh-proxy.org/" FORCE_UPDATE=1 bash /tmp/install-relay-ubuntu.sh 9443 <YOUR_STRONG_SECRET>
```
在电脑端 **「云端中继」** 新增该服务器地址与口令，点「测速」通过后点击「启用」即热切换上线；手机端在顶部云端图标或 **「我的 → 系统设置 → 云端中继」** 即可通过 E2EE 一键同步中继配置。

## 界面截图

### 桌面端控制台（Windows / macOS / Linux）

<p align="center">
  <img src="docs/screenshots/desktop-console.png" alt="MeshDesk 桌面端控制台" width="780" />
</p>

### Android 移动端（会话中心 · 流式对话与语音输入 · 语音助手与多语言设置）

<p align="center">
  <img src="docs/screenshots/mobile-sessions.png" alt="移动端会话中心" width="240" />
  &nbsp;&nbsp;
  <img src="docs/screenshots/mobile-chat.png" alt="移动端对话与按住说话" width="240" />
  &nbsp;&nbsp;
  <img src="docs/screenshots/mobile-voice.png" alt="移动端设置与语音助手" width="240" />
</p>

## 三端一键 OTA 更新与本地构建

- **电脑端 / Bridge**：桌面控制台「设备连接」→ **「更新本机 Bridge」**（自动校验并平滑重启）。
- **云端中继 Relay**：电脑端「云端中继」或手机端「我的 → 系统 → 云端中继」→ 点击对应服务器的 **「升级」**（SHA-256 校验）。
- **Android 手机端**：「我的」→ **「应用更新与镜像」**（支持国内镜像加速与断点续传）。

<details>
<summary><b>从源码全量构建（Windows）</b></summary>

```powershell
# 一键构建 Windows 桌面端 (MeshDesk.exe)、无头 Bridge、Linux Relay 与 Android APK
.\scripts\build-all.ps1
```

</details>

## 仓库目录结构

| 目录 | 说明 | 文档 |
|---|---|---|
| `apps/mobile/` | Flutter Android 客户端（`com.meshdesk.app`，`shadcn_ui` Zinc 风格） | [apps/mobile/README.md](apps/mobile/README.md) |
| `services/bridge/` | 跨平台 Go E2EE Bridge 与 Wails v2 Windows 桌面端 | [services/bridge/README.md](services/bridge/README.md) |
| `services/relay/` | Linux Go 单端口零知识 `yamux` 反向代理中继 | [services/relay/README.md](services/relay/README.md) |
| `scripts/` | 全量构建脚本、Windows 启动脚本与 Ubuntu 中继安装脚本 | — |
| `docs/screenshots/` | 界面截图存放目录与命名/脱敏说明 | [docs/screenshots/README.md](docs/screenshots/README.md) |
| `ROADMAP.md` | 版本演进记录与 MeshDesk 2.0 自动化规划 | [ROADMAP.md](ROADMAP.md) |
| `CHANGELOG.md` | 各版本详细变更日志 | [CHANGELOG.md](CHANGELOG.md) |

## 交流与联系方式

- **GitHub Issues**：[fjl-gj/meshdesk/issues](https://github.com/fjl-gj/meshdesk/issues)
- **微信**：`VDAITOP`

