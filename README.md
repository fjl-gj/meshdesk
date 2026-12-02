# MeshDesk

> 开源、零信任、端到端加密（E2EE）的**多 AI 智能体与远程开发工作台移动中控台**。

通过 Android 客户端随时随地管理多台开发机上的 **Antigravity (`agy`)**、**ChatGPT / Codex (`codex`)**、**Claude Code (`claude`)**，并预留可扩展的远程交互式终端 / `dsh` Provider 架构。

## 核心特性

- **全链路端到端加密（E2EE）**：X25519 密钥协商 + HKDF-SHA256 (`meshdesk-e2ee-v1`) + AES-256-GCM 载荷加密 + 防重放签名（`X-MeshDesk-*`）；一次性 120 秒 `meshdesk-pair://` 配对码，用完即焚。
- **官方级会话体验与模型对称**：
  - 自动解析本机 Antigravity (`conversation_summaries.db`) 与 Codex (`session_index.jsonl`) 历史会话，按真实项目目录分组并过滤内部子线程；
  - 实时同步本机可用模型列表（支持聊天页即时切换模型），内置原生 Markdown 渲染与产物在线预览/下载。
- **双模连接与多中继管理池**：
  - 同时支持**局域网直连**与**云端零知识中继穿透**（单端口、不占手机 VPN 槽位、中继服务器不存任何密钥）；
  - 电脑端与手机端均支持管理多台 Relay 服务器、批量测速、保存前精准故障诊断（区分端口/防火墙、非 Relay 服务、口令 403、旧版 Relay）、E2EE 一键同步中继池以及**远程一键在线更新**。
- **原生极简控制台与悬浮胶囊 App**：
  - Bridge 内置仅限本机 `127.0.0.1:7890/ui` 访问的 Web 控制台（智能体 / 设备连接 / 云端中继）；
  - Android 端采用底部悬浮胶囊菜单（左侧独立「扫码」圆钮 + 右侧「主机 / 会话 / 云端 / 我的」四 Tab）。

## 三端架构

```text
+-------------------+       E2EE 密文流 (HTTPS/HTTP)       +----------------------+
|  MeshDesk Mobile  | <==================================> | MeshDesk Relay (可选) |
|  Android / Flutter|   (X25519 + AES-256-GCM + 防重放)     |  Linux 单端口零知识中继 |
+-------------------+                                      +----------+-----------+
                                                                      ^
                                                        出站反向 yamux 隧道 (无需公网IP)
                                                                      |
                                                           +----------+-----------+
                                                           |   MeshDesk Bridge    |
                                                           | Win / macOS / Linux  |
                                                           | Antigravity/Codex/...|
                                                           +----------------------+
```

## 快速开始

### 1. 启动开发机 Bridge（Windows / macOS / Linux）
从 [GitHub Releases](https://github.com/fjl-gj/meshdesk/releases) 下载对应平台的 `meshdesk-bridge` 或在源码根目录运行：
```powershell
.\scripts\start-bridge.ps1 -AllowDir "E:\apps\your-project"
```
启动后在电脑浏览器打开 **http://127.0.0.1:7890/ui** 即可管理智能体、切换局域网/云端配对二维码以及配置多台云端中继。

### 2. 部署云端零知识中继（可选，4G/5G 外网穿透）
在任意 Linux (Ubuntu) 云服务器上执行一键安装脚本（仅需放行 1 个自定义 TCP 端口，如 `9443`）：
```bash
curl -fSL "https://gh-proxy.org/https://github.com/fjl-gj/meshdesk/releases/latest/download/install-relay-ubuntu.sh" -o /tmp/install-relay-ubuntu.sh
sudo GH_PROXY="https://gh-proxy.org/" FORCE_UPDATE=1 bash /tmp/install-relay-ubuntu.sh 9443 <YOUR_STRONG_SECRET>
```
随后在电脑端 `http://127.0.0.1:7890/ui` → **「云端中继」** 点击「新增中继」，测试连接通过后点击「启用」即可热切换上线。

### 3. 安装手机端 App（Android arm64）
从 [GitHub Releases](https://github.com/fjl-gj/meshdesk/releases) 下载安装 `meshdesk-android-arm64.apk`（包名 `com.meshdesk.app`）：
- 点击底部左侧 **「扫码」** 圆钮扫描电脑控制台二维码完成安全配对；
- 切到 **「云端」** Tab 点右上角同步图标，可通过 E2EE 通道一键拉取电脑维护的所有中继配置。

## 在线更新与本地构建

- **三端在线更新**：
  - 电脑 Bridge：`http://127.0.0.1:7890/ui` →「设备连接」→「更新本机 Bridge」；
  - 云端 Relay：电脑端「云端中继」或手机端「云端」Tab → 点击对应服务器的「升级」（要求服务端已升级至 `v0.6.0+`）；
  - 手机 App：「我的」→「检查更新」。
- **本地全量构建（Windows）**：
  ```powershell
  .\scripts\build-all.ps1
  ```

## 目录结构与子模块文档

| 目录 | 说明 | 文档 |
|---|---|---|
| `apps/mobile/` | Flutter Android 客户端（`com.meshdesk.app`） | [apps/mobile/README.md](apps/mobile/README.md) |
| `services/bridge/` | 跨平台 Go E2EE Bridge 与内置 Web 控制台 | [services/bridge/README.md](services/bridge/README.md) |
| `services/relay/` | Linux Go 单端口零知识密文中继 | [services/relay/README.md](services/relay/README.md) |
| `scripts/` | 一键构建、Windows 启动与 Ubuntu 安装脚本 | — |
| `ROADMAP.md` | 版本演进记录与后续规划（`dsh` / Claude Code 等） | [ROADMAP.md](ROADMAP.md) |
