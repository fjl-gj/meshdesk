<div align="center">

<img src="services/bridge/assets/meshdesk-icon.png" alt="" width="64">

# MeshDesk AI

**Pick up a coding session on your phone, right where you left it on your computer.**

Control **Codex, Claude Code, Antigravity, DeepSeek Harness, OpenCode** and **WorkBuddy** from Android. Your agents keep running on your own computers.

**[Download for desktop & Android](https://meshdeskai.com/#download)** · [Web app (beta)](https://app.meshdeskai.com/) · [简体中文](README.zh-CN.md)

[![Latest release](https://img.shields.io/github/v/release/fjl-gj/meshdesk?label=release&color=2563eb)](https://github.com/fjl-gj/meshdesk/releases/latest)
[![Desktop support](https://img.shields.io/badge/desktop-Windows%20%7C%20macOS%20%7C%20Linux-334155)](https://meshdeskai.com/#download)
[![License](https://img.shields.io/badge/license-Apache%202.0-16845b)](LICENSE)

<img src="docs/screenshots/meshdesk-demo.gif" width="820" alt="A phone sends a voice request to an agent on a computer and receives its streaming reply over an encrypted connection.">

</div>

## What you can do from your phone

- **Keep work moving.** When an agent asks for permission, read the command and approve or reject it from your phone. Review the Git diff before you commit.
- **Check several computers at once.** See which projects are running, which need your input and which computer is offline. Android can notify you of results you missed while disconnected.
- **Preview a local build.** If your agent starts a dev server and posts `http://localhost:5173`, tap the link in the Android chat to preview the page through MeshDesk.
- **Follow up by voice or terminal.** Dictate the next task, watch tool output as it arrives or open a terminal on the paired computer.

## Get started on the same Wi-Fi

You'll need an Android ARM64 phone and a Windows, macOS or Linux computer. Both devices must be able to reach each other on the network. LAN pairing is free and needs no MeshDesk account.

| Install on | Latest GitHub download |
| --- | --- |
| Windows x64 | [Installer .exe](https://github.com/fjl-gj/meshdesk/releases/latest/download/MeshDesk-Setup-x64.exe) · [Portable .exe](https://github.com/fjl-gj/meshdesk/releases/latest/download/MeshDesk-windows-amd64.exe) |
| macOS | [Apple silicon .zip](https://github.com/fjl-gj/meshdesk/releases/latest/download/MeshDesk-macos-arm64.zip) · [Intel .zip](https://github.com/fjl-gj/meshdesk/releases/latest/download/MeshDesk-macos-amd64.zip) |
| Linux | [Desktop x64](https://github.com/fjl-gj/meshdesk/releases/latest/download/MeshDesk-linux-amd64) · [Headless x64](https://github.com/fjl-gj/meshdesk/releases/latest/download/meshdesk-bridge-linux-amd64) · [Headless ARM64](https://github.com/fjl-gj/meshdesk/releases/latest/download/meshdesk-bridge-linux-arm64) |
| Android | [ARM64 APK](https://github.com/fjl-gj/meshdesk/releases/latest/download/meshdesk-android-arm64.apk) |

**Windows x64** — Run `MeshDesk-windows-amd64.exe` directly for portable use. Use `MeshDesk-Setup-x64.exe` for a per-user installation with a Start menu entry, an optional desktop shortcut and an uninstaller in **Installed apps**. Both editions share local settings and pairings. Exit Studio from the tray before switching or reinstalling.

1. **Choose a project on your computer.** Open MeshDesk and check **Agents**. Install or sign in to an agent if needed. Under **Settings → Service & Workspaces → Add Folder**, select the project you want to access.
2. **Pair your phone.** On the computer, choose **Devices → Pair Device → LAN**. Open the scanner in MeshDesk on Android and scan the QR code. It works once and expires after two minutes.
3. **Open Sessions on Android.** Resume an existing conversation or start one in the folder you selected. Try asking *“How do I run this project's tests? Show me the command without running it.”* You should see the reply stream in on your phone.

Keep the computer awake and MeshDesk running. For multi-computer monitoring, update both apps to the [latest release](https://github.com/fjl-gj/meshdesk/releases/latest). On Android, choose **Task Watch → Always** to receive new tasks and approval requests even while projects are idle. It uses extra battery and shows a persistent notification.

## Away from home or using an iPhone?

| Connection | How to connect |
| --- | --- |
| Android on mobile data or another network | Configure **Cloud Relay** on the computer, using MeshDesk Cloud or your own relay. Choose **Cloud Relay** when generating the pairing code. |
| iPhone, iPad or a browser | Open the [web app](https://app.meshdeskai.com/) and scan or paste a pairing link for an **HTTPS** relay. The hosted web app cannot connect to a plain HTTP address on your LAN. |

<details>
<summary><strong>Run your own relay on Ubuntu</strong></summary>

Use a server with a reachable TCP port. The example uses port `9443`. Download and review the [installer](scripts/install-relay-ubuntu.sh) before running it.

```bash
curl -fSL https://github.com/fjl-gj/meshdesk/releases/latest/download/install-relay-ubuntu.sh -o install-relay-ubuntu.sh
sudo bash install-relay-ubuntu.sh 9443
```

The installer generates a secret and prints the relay address. Keep the secret private. Add both under **Cloud Relay** on your computer, test the connection and enable it. For the hosted web app, configure HTTPS in front of the relay and use its HTTPS URL. See the [relay guide](services/relay/README.md).

</details>

<details>
<summary><strong>See desktop and Android screenshots</strong></summary>

These examples use demo data from an earlier release. The QR code is illustrative.

<p align="center">
  <img src="docs/screenshots/desktop-console.png" width="780" alt="Desktop console showing agents and connection status">
</p>
<p align="center">
  <img src="docs/screenshots/mobile-sessions.png" width="30%" alt="Sessions grouped by project">
  <img src="docs/screenshots/mobile-chat.png" width="30%" alt="Chat with tool calls and code changes">
  <img src="docs/screenshots/mobile-voice.png" width="30%" alt="Voice settings on Android">
</p>

</details>

## Client upgrades and Telegram (develop preview)

Update Studio and MeshDesk Go together and reopen the web app. With mixed versions, use Studio to stop a task or change the queue if the client cannot identify the exact task. Keep the existing pairing during an in-place upgrade and confirm recovery of older drafts in their original chats.

Pair a dedicated bot per computer, follow Studio or select individual workspaces, and keep concurrent sessions in separate topics. [Setup, permissions and privacy](docs/telegram.md#english).

## How it works

The **Bridge** runs on your computer. It starts agents, reads supported session histories and streams events to paired devices. On the same network, Android talks directly to the Bridge. For remote access, the Bridge opens an outbound `yamux` tunnel to a relay. Your computer needs no public IP.

MeshDesk encrypts session content between the paired client and Bridge using X25519, HKDF-SHA256 and AES-256-GCM. The relay forwards encrypted content. Each agent still communicates with its configured model provider. Review the folders you authorize and revoke lost devices under **Devices**.

<details>
<summary><strong>Agent integrations and local API</strong></summary>

| Agent | Connection on the computer | Session support |
| --- | --- | --- |
| Codex | `codex app-server` | Resume a thread with `thread/resume` |
| Claude Code | `claude` with `stream-json` | Continue with `--resume` |
| Antigravity | `agy acp --stdio` | Discover desktop and CLI conversations |
| DeepSeek Harness | `dsh --profile acp` | Discover local DSH sessions and resume via ACP |
| OpenCode | `opencode acp --pure` | Resume supported ACP sessions |
| WorkBuddy / CodeBuddy | `codebuddy` | Discover local WorkBuddy conversations |
| Custom ACP agent | Register a command in `~/.meshdesk/acp-agents.json` | Depends on the agent's capabilities |

You can manage agent CLIs and portable Node.js and Git installations under **Agents**. If you use a DeepSeek account, sign in on the computer with `dsh --profile web` before opening a DSH session on your phone.

The Bridge also serves an OpenAI-compatible API at `http://127.0.0.1:7890/local/v1` by default. It uses a local key in `~/.meshdesk/gateway_key.txt` and defaults to read-only mode. Use `<provider>/<model>` to choose a model and `X-MeshDesk-Session-Key` to continue a session.

</details>

<details>
<summary><strong>Build from source or start the Bridge without a desktop window</strong></summary>

From the repository root on Windows, with Go, Flutter and the Android SDK installed, run these PowerShell commands. The build script produces a Windows Bridge, a Linux relay and an Android ARM64 APK in `dist/`.

```powershell
.\scripts\build-all.ps1
.\scripts\start-bridge.ps1 -AllowDir "E:\apps\your-project"
```

Replace the example folder with your own. Use `-SkipApk` on the build script for a Go-only build. Open `http://127.0.0.1:7890/ui` on the computer to pair devices. For packaged desktop builds, see the [release workflow](.github/workflows/ci.yml).

[Android](apps/mobile/README.md) · [Web client](apps/web/README.md) · [Desktop & Bridge](services/bridge/README.md) · [Relay](services/relay/README.md) · [Scripts](scripts/)

</details>

## Feedback

[Report a problem or suggest a feature](https://github.com/fjl-gj/meshdesk/issues). Include your OS, app versions, agent and connection mode. Remove tokens, pairing codes and private project details. You can also reach us on WeChat at `VDAITOP`.

If MeshDesk helped you finish a task away from your desk, **star this repository** so other developers can find it.

[Website](https://meshdeskai.com/) · [Release notes](https://github.com/fjl-gj/meshdesk/releases) · [Roadmap](ROADMAP.md) · [Changelog](CHANGELOG.md) · [Contributing](CONTRIBUTING.md) · [Apache License 2.0](LICENSE)
