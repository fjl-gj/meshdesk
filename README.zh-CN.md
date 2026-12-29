<div align="center">

<img src="services/bridge/assets/meshdesk-icon.png" alt="" width="64">

# MeshDesk AI

**离开电脑，用手机继续写代码。**

在 Android 手机上接着用电脑里的 **Codex、Claude Code、Antigravity、DeepSeek Harness、OpenCode 和 WorkBuddy**。智能体在原来的电脑上运行，你可以随时续聊、审批命令、查看改动。

**[下载桌面端和 Android 版](https://meshdeskai.com/#download)** · [打开网页版（测试版）](https://app.meshdeskai.com/) · [English](README.md)

[![最新版本](https://img.shields.io/github/v/release/fjl-gj/meshdesk?label=release&color=2563eb)](https://github.com/fjl-gj/meshdesk/releases/latest)
[![桌面系统](https://img.shields.io/badge/desktop-Windows%20%7C%20macOS%20%7C%20Linux-334155)](https://meshdeskai.com/#download)
[![开源协议](https://img.shields.io/badge/license-Apache%202.0-16845b)](LICENSE)

<img src="docs/screenshots/meshdesk-demo.gif" width="820" alt="在手机上用语音派发任务，电脑上的智能体执行后，通过加密连接把回复实时传回手机。">

</div>

## 离开电脑后，手机上能做什么？

- **处理等待审批的任务**。智能体请求权限时，先看清要执行的命令，再决定放行或拒绝。提交代码前，可以逐个文件查看 Git 差异。
- **查看多台电脑的状态**。看哪些项目还在跑、哪些需要你处理、哪台电脑已离线。断线重连后，Android 端还能补发错过的任务结果。
- **预览电脑上的本地网页**。智能体启动开发服务器，发来 `http://localhost:5173`。在 Android 对话里点开链接，就能查看电脑上运行的页面。
- **用语音派活，随时接手**。按住说话追加需求，实时查看工具执行过程，也可以直接打开已配对电脑的终端。

## 第一次使用，先在同一 Wi-Fi 下连接

准备一部 Android ARM64 手机和一台 Windows、macOS 或 Linux 电脑。两台设备需要能在局域网内互相访问。局域网直连免费，无需注册 MeshDesk 账号。

| 设备 | 从 GitHub 下载最新版 |
| --- | --- |
| Windows x64 | [安装版 .exe](https://github.com/fjl-gj/meshdesk/releases/latest/download/MeshDesk-Setup-x64.exe) · [便携版 .exe](https://github.com/fjl-gj/meshdesk/releases/latest/download/MeshDesk-windows-amd64.exe) |
| macOS | [Apple 芯片 .zip](https://github.com/fjl-gj/meshdesk/releases/latest/download/MeshDesk-macos-arm64.zip) · [Intel 芯片 .zip](https://github.com/fjl-gj/meshdesk/releases/latest/download/MeshDesk-macos-amd64.zip) |
| Linux | [桌面版 x64](https://github.com/fjl-gj/meshdesk/releases/latest/download/MeshDesk-linux-amd64) · [无界面版 x64](https://github.com/fjl-gj/meshdesk/releases/latest/download/meshdesk-bridge-linux-amd64) · [无界面版 ARM64](https://github.com/fjl-gj/meshdesk/releases/latest/download/meshdesk-bridge-linux-arm64) |
| Android | [ARM64 安装包 .apk](https://github.com/fjl-gj/meshdesk/releases/latest/download/meshdesk-android-arm64.apk) |

**Windows x64** — 便携版直接运行 `MeshDesk-windows-amd64.exe`。使用 `MeshDesk-Setup-x64.exe` 可安装到当前用户，从开始菜单启动、选择创建桌面快捷方式，并在「已安装的应用」里卸载。两种版本共用本机配置和配对数据，切换或覆盖安装前请先从系统托盘退出 Studio。

1. **电脑上选好项目**。打开 MeshDesk，在「智能体」中确认至少有一个工具可用，按需安装并登录。进入「设置 → 服务与目录 → 选择目录」，添加你想在手机上访问的项目。
2. **手机扫码配对**。电脑端点击「设备连接 → 扫码绑定新设备 → 局域网」，再用 Android 版 MeshDesk 扫码。二维码仅能使用一次，两分钟后失效。
3. **在手机上打开「会话」**。继续已有对话，或在刚才选好的项目里新建会话。可以先问一句「这个项目怎么跑测试？请告诉我命令，先别执行。」看到回复逐步出现，就说明连接成功了。

使用时请保持电脑唤醒，并让 MeshDesk 持续运行。想同时监听多台电脑，请将桌面端和手机端都更新到[最新版](https://github.com/fjl-gj/meshdesk/releases/latest)。在 Android 上将「后台任务监听」设为「常驻」，空闲时也能接收新任务和审批提醒。常驻模式会保留通知并增加耗电。

## 出门用 5G，或者用 iPhone 怎么连？

| 使用场景 | 连接方法 |
| --- | --- |
| Android 切换到移动网络或其他 Wi-Fi | 在电脑端「云端中继」中配置 MeshDesk Cloud 或自建中继。生成配对码时选择「云端中继」。 |
| iPhone、iPad 或电脑浏览器 | 打开[网页版](https://app.meshdeskai.com/)，扫描或粘贴使用 **HTTPS 中继**的配对链接。官网托管的网页版无法直连局域网 HTTP 地址。 |

<details>
<summary><strong>在 Ubuntu 上自建中继</strong></summary>

准备一台对外开放一个 TCP 端口的服务器。以下示例使用 `9443`。请先下载并查看[安装脚本](scripts/install-relay-ubuntu.sh)，确认后再执行。

```bash
curl -fSL https://github.com/fjl-gj/meshdesk/releases/latest/download/install-relay-ubuntu.sh -o install-relay-ubuntu.sh
sudo bash install-relay-ubuntu.sh 9443
```

脚本会生成通道口令，并显示中继地址。请妥善保管口令。在电脑端「云端中继」中添加地址和口令，测试通过后启用。若要使用官网托管的网页版，请为中继配置 HTTPS 并填写 HTTPS 地址。详见[中继部署说明](services/relay/README.md)。

</details>

<details>
<summary><strong>查看桌面端和 Android 界面截图</strong></summary>

以下截图来自早期版本，展示的是示例数据，图中二维码仅供演示。

<p align="center">
  <img src="docs/screenshots/desktop-console.png" width="780" alt="桌面端展示智能体和设备连接状态">
</p>
<p align="center">
  <img src="docs/screenshots/mobile-sessions.png" width="30%" alt="按项目分组的会话列表">
  <img src="docs/screenshots/mobile-chat.png" width="30%" alt="对话中的工具调用和代码改动">
  <img src="docs/screenshots/mobile-voice.png" width="30%" alt="Android 语音设置">
</p>

</details>

## 跨端升级与 Telegram 直连（develop 预览）

请在同一时间段更新 Studio 和 MeshDesk Go，并关闭后重新打开网页版。旧版缺少任务编号或控制能力时，请在电脑端停止任务、撤回或推进队列。覆盖安装请保留原配对，在对应会话确认找回旧草稿。[兼容与恢复说明](docs/reliability-plan.zh-CN.md#跨端升级与恢复)。

每台电脑绑定一个专用 Bot，可跟随 Studio 项目权限或手动选择目录，使用独立话题管理并发会话。[查看配置、权限和隐私说明](docs/telegram.md)。

## 连接与隐私

电脑上的 **Bridge** 负责启动智能体、读取支持的本机会话记录，并把任务进度实时发给已配对的设备。同一局域网内，Android 可以直连 Bridge。跨网使用时，Bridge 主动向中继建立 `yamux` 隧道，电脑无需公网 IP。

已配对的客户端与 Bridge 之间使用 X25519、HKDF-SHA256 和 AES-256-GCM 对会话内容进行端到端加密。中继转发密文。智能体仍会按自身配置与模型服务商通信。请只授权需要访问的目录，设备丢失时及时在「设备连接」中撤销授权。

<details>
<summary><strong>智能体接入方式和本机 API</strong></summary>

| 智能体 | 电脑端接入方式 | 历史会话与续聊 |
| --- | --- | --- |
| Codex | `codex app-server` | 通过 `thread/resume` 继续已有对话 |
| Claude Code | `claude` 的 `stream-json` 模式 | 使用 `--resume` 续聊 |
| Antigravity | `agy acp --stdio` | 读取桌面 IDE 和 CLI 会话 |
| DeepSeek Harness | `dsh --profile acp` | 读取本机 DSH 会话，通过 ACP 续聊 |
| OpenCode | `opencode acp --pure` | 恢复支持续聊的 ACP 会话 |
| WorkBuddy / CodeBuddy | `codebuddy` | 读取本机 WorkBuddy 会话 |
| 自定义 ACP 智能体 | 在 `~/.meshdesk/acp-agents.json` 注册启动命令 | 取决于智能体提供的能力 |

在「智能体」中可以管理智能体 CLI、便携版 Node.js 和 Git。使用 DeepSeek 账号时，可先在电脑上运行 `dsh --profile web` 登录，再从手机打开 DSH 会话。

Bridge 还提供兼容 OpenAI 的本机 API，默认地址为 `http://127.0.0.1:7890/local/v1`。本机密钥保存在 `~/.meshdesk/gateway_key.txt`，默认使用只读模式。用 `<provider>/<model>` 选择模型，用 `X-MeshDesk-Session-Key` 延续同一会话。

</details>

<details>
<summary><strong>从源码构建，或单独启动无界面的 Bridge</strong></summary>

在 Windows 上准备好 Go、Flutter 和 Android SDK，然后在仓库根目录用 PowerShell 执行以下命令。构建脚本将 Windows Bridge、Linux 中继和 Android ARM64 安装包输出到 `dist/`。

```powershell
.\scripts\build-all.ps1
.\scripts\start-bridge.ps1 -AllowDir "E:\apps\your-project"
```

请将示例路径换成自己的项目目录。只构建 Go 组件时，可给构建脚本加上 `-SkipApk`。启动后在电脑上打开 `http://127.0.0.1:7890/ui` 即可配对。带图形界面的桌面端打包步骤见[发布工作流](.github/workflows/ci.yml)。

[Android](apps/mobile/README.md) · [网页版](apps/web/README.md) · [桌面端与 Bridge](services/bridge/README.md) · [中继](services/relay/README.md) · [脚本目录](scripts/)

</details>

## 反馈与交流

欢迎[提交问题或功能建议](https://github.com/fjl-gj/meshdesk/issues)。请附上操作系统、应用版本、智能体名称和连接方式，提交前删去令牌、配对码和私有项目内容。也可以通过微信 `VDAITOP` 交流。

如果 MeshDesk 帮你在离开电脑后完成了任务，欢迎给仓库点一个 **Star**，让更多开发者发现它。

[官网](https://meshdeskai.com/) · [版本发布](https://github.com/fjl-gj/meshdesk/releases) · [路线图](ROADMAP.md) · [更新记录](CHANGELOG.md) · [贡献指南](CONTRIBUTING.md) · [Apache License 2.0](LICENSE)
