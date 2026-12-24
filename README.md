<div align="center">

<img src="services/bridge/assets/meshdesk-icon.png" alt="MeshDesk AI Logo" width="76" />

# MeshDesk AI

**Open-Source, Zero-Trust, End-to-End Encrypted Control Plane for Local AI Coding Agents**

[![Website](https://img.shields.io/badge/Website-meshdeskai.com-22c55e?style=flat-square)](https://meshdeskai.com)
[![Release](https://img.shields.io/github/v/release/fjl-gj/meshdesk?style=flat-square&color=18181b)](https://github.com/fjl-gj/meshdesk/releases)
[![License](https://img.shields.io/badge/License-Apache--2.0-2563eb?style=flat-square)](LICENSE)
[![Desktop](https://img.shields.io/badge/Desktop-Windows%20%7C%20macOS%20%7C%20Linux-27272a?style=flat-square)](https://meshdeskai.com/#download)
[![Mobile](https://img.shields.io/badge/Mobile-Android%20arm64-27272a?style=flat-square)](https://meshdeskai.com/#download)
[![Crypto](https://img.shields.io/badge/E2EE-X25519%20%2B%20AES--256--GCM-16a34a?style=flat-square)](#security-architecture)

**English** · [简体中文](README.zh-CN.md) · [Official Website](https://meshdeskai.com)

<br/>

<img src="docs/screenshots/meshdesk-demo.gif" alt="MeshDesk AI End-to-End Demo" width="820" />

</div>

---

**MeshDesk AI** turns your computer's local AI coding agents — **OpenCode**, **WorkBuddy (CodeBuddy)**, **DeepSeek Harness (`dsh`)**, **Claude Code**, **ChatGPT / Codex**, and **Antigravity (`agy`)** — into a unified, end-to-end encrypted workspace you can control from your desktop or Android phone over LAN or 4G/5G.

Your prompts, source code, diffs, and keys stay strictly between your own devices. Even when traversing an optional cloud relay, the relay forwards **opaque ciphertext only** and holds zero keys.

## Key Capabilities

- **One-Click Agent & Portable Runtime Manager**
  - **Zero-Admin Portable Dependencies**: Automatically provisions isolated Node.js LTS & Git beside the app (with `SHASUMS256` verification and mirror fallback) — zero global pollution.
  - **One-Click CLI & Desktop Installs**: Install, upgrade, reinstall, or uninstall built-in agent CLIs via live streaming logs; on Windows, click `↓ 桌面版` to install official desktop apps via `winget` (with automatic official-download fallback).
  - **Auto-Run Login Terminal & Zero-Key `dsh`**: Click any green `● CLI版` chip to launch an interactive terminal pre-loaded with portable `PATH` that runs the agent's login command immediately (`claude`, `codebuddy`, `codex login`, `dsh --profile web`, `opencode`). DeepSeek Harness web sign-ins (`deepseek-account`) are automatically inherited by `dsh --profile acp` with no API key required.
- **Native Persistent Protocols & Bidirectional Sync**
  - Speaks native persistent protocols (`ACP JSON-RPC`, `codex app-server`, `stream-json`) instead of fragile screen scraping, with lazy-spawn process pooling (0 idle RAM, 15m auto-reap) and manual **Start / Stop** controls.
  - Real-time bidirectional **Desktop ↔ Mobile** session sync over SSE; uninstalling and reinstalling the Android app restores full conversation history directly from your Bridge.
  - **Zero-Code Custom ACP**: Register any standard ACP CLI in `~/.meshdesk/acp-agents.json`.
- **Mobile Workspace Built for Real Engineering (Android)**
  - **App-Isolated Workspaces**: Filter sessions by agent app or project without mixing same-named repositories; separate base-model and reasoning-effort pickers.
  - **Encrypted Remote Terminal + SSH Vault + 5G Localhost Preview**: Run E2EE streaming shells (with cross-platform process-tree `Ctrl+C`), manage AES-256-GCM encrypted SSH hosts, and tap `localhost:<port>` links inside chat to preview local dev servers over 5G.
  - **Cross-Device HITL Approvals, Git Diff & Voice**: Approve/reject high-risk tool commands remotely, review/commit Git diffs, and use hold-to-talk ASR + TTS voice replies.
- **Local OpenAI/OpenRouter-Compatible Gateway (`/local/v1`)**
  - Loopback-only (`127.0.0.1`) API secured by an auto-generated local token (`~/.meshdesk/gateway_key.txt`), supporting `model: "<provider>/<model>"`, persistent `X-MeshDesk-Session-Key` sessions, `reasoning_content` streaming, and a default **`readonly` anti-write sandbox**.

## Supported Agents

| Agent | Install Support | Execution Protocol | Local History Sync | Native Resume |
|---|---|---|---|---|
| **OpenCode (`opencode`)** | CLI (`npm`) + Desktop (`winget`) | Persistent ACP (`opencode acp --pure`) | Bridge & ACP sessions | Yes (`session/resume`) |
| **WorkBuddy (`codebuddy`)** | CLI (`npm`) + Desktop (`winget`) | `stream-json` + `--resume` | `~/.workbuddy/projects/*/*.jsonl` | Yes (`--resume`) |
| **DeepSeek Harness (`dsh`)** | CLI (`npm`) + Desktop (Official CDN) | Persistent ACP (`dsh --profile acp`) | `~/.dsh/sessions/**/session.v4.jsonl.zstd` | Yes (`session/resume`) |
| **Claude Code (`claude`)** | CLI (`npm`) + Desktop (`winget`) | `stream-json` (`--include-partial-messages`) | `~/.claude/projects/*/*.jsonl` | Yes (`--resume`) |
| **ChatGPT / Codex (`codex`)** | CLI (`npm`) + Desktop (`winget`) | Persistent `codex app-server` JSON-RPC v2 | `~/.codex/sessions/*.jsonl` | Yes (`thread/resume`) |
| **Antigravity (`agy`)** | Official script + Desktop (`winget`) | Persistent ACP (`agy acp --stdio`) | `conversation_summaries.db` + `transcript.jsonl` | Yes (IDE & CLI) |
| **Custom ACP Agents** | Any standard ACP CLI | Persistent ACP JSON-RPC | `~/.meshdesk/acp-agents.json` | Yes (`session/resume`) |

## Security Architecture

```mermaid
flowchart LR
    M["MeshDesk AI Mobile<br/>(Flutter Android)"]
    R["Cloud Relay (Optional)<br/>Single-Port Zero-Knowledge Proxy"]
    B["MeshDesk AI Desktop / Bridge<br/>(Go + Wails v2)"]
    A["Local AI Agents<br/>OpenCode · WorkBuddy · dsh · Claude · Codex · Agy"]

    M <== "E2EE Ciphertext (X25519 + AES-256-GCM)" ==> R
    B -- "Outbound yamux Tunnel (No Public IP)" --> R
    M -. "Direct LAN E2EE (Same Wi-Fi)" .-> B
    B <--> A
```

- **End-to-End Encryption**: `X25519` key exchange + `HKDF-SHA256` + `AES-256-GCM` for all JSON payloads, attachments, terminals, port previews, and SSE streams, with anti-replay request signing (`X-MeshDesk-*`).
- **Loopback-Only Control Plane**: `/local/*` and `/ui` strictly enforce `127.0.0.1` loopback, per-process local auth tokens (`X-MeshDesk-Local-Token`), and anti-DNS-rebinding `Host`/`Origin` checks.
- **Zero-Knowledge Relay**: Supports both self-hosted single-port VPS relays and managed cloud tokens (`mdk1.*`). The relay never holds encryption keys or device credentials.

## Quick Start

### 1. Run MeshDesk AI on Your Computer
Download the latest release from **[meshdeskai.com](https://meshdeskai.com/#download)** or [GitHub Releases](https://github.com/fjl-gj/meshdesk/releases):
- **Windows x64** — Run `MeshDesk-Setup-x64.exe` for a per-user installation with a Start menu entry, an optional desktop shortcut and an uninstaller in **Installed apps**. For portable use, run `MeshDesk-windows-amd64.exe` directly. Both editions share your local settings and pairings. Exit Studio from the tray before switching or reinstalling.
- **macOS**: Unzip `MeshDesk-macos-arm64.zip` (Apple Silicon) or `MeshDesk-macos-amd64.zip` (Intel) and move `MeshDesk.app` to `/Applications` (`xattr -cr /Applications/MeshDesk.app` on first run if needed).
- **Linux**: Run `MeshDesk-linux-amd64` (GTK3 / WebKit2GTK 4.1) or headless `meshdesk-bridge-linux-amd64` / `arm64`.
- **Headless CLI**:
  ```powershell
  .\scripts\start-bridge.ps1 -AllowDir "E:\apps\your-project"
  ```
  Open `http://127.0.0.1:7890/ui` locally to install agents, manage paired devices, and configure relays.

### 2. Pair Your Android Phone
Install `meshdesk-android-arm64.apk` (`com.meshdesk.app`) from [GitHub Releases](https://github.com/fjl-gj/meshdesk/releases):
1. Tap **Scan** and scan the one-time 120-second `meshdesk-pair://` QR code in Desktop → **Devices**.
2. Open **Sessions** to browse, start, and continue conversations across all installed agents.

### 3. Optional: Self-Host a Zero-Knowledge Relay (4G/5G Access)
On any Ubuntu/Linux VPS (only **1 TCP port** required, e.g. `9443`):
```bash
curl -fSL "https://github.com/fjl-gj/meshdesk/releases/latest/download/install-relay-ubuntu.sh" -o /tmp/install-relay-ubuntu.sh
sudo bash /tmp/install-relay-ubuntu.sh 9443 <YOUR_STRONG_SECRET>
```
Add the relay URL and secret in **Desktop → Cloud Relay**, click **Test** → **Enable**, then sync the relay config to your phone with one tap.

## Screenshots

<p align="center">
  <img src="docs/screenshots/desktop-console.png" alt="MeshDesk AI Desktop Console" width="780" />
</p>

<p align="center">
  <img src="docs/screenshots/mobile-sessions.png" alt="Mobile Sessions" width="240" />
  &nbsp;&nbsp;
  <img src="docs/screenshots/mobile-chat.png" alt="Mobile Streaming Chat" width="240" />
  &nbsp;&nbsp;
  <img src="docs/screenshots/mobile-voice.png" alt="Mobile Voice & Settings" width="240" />
</p>

## OTA Updates & Local Build

- **Three-Tier OTA**: Update Desktop/Bridge, Cloud Relay (SHA-256 verified), and Android APK directly inside the app.
- **Build from Source (Windows)**:
  ```powershell
  .\scripts\build-all.ps1
  ```

## Repository Structure

| Path | Description | Docs |
|---|---|---|
| `apps/mobile/` | Flutter Android client (`com.meshdesk.app`) | [apps/mobile/README.md](apps/mobile/README.md) |
| `services/bridge/` | Go E2EE Bridge & Wails v2 Desktop App | [services/bridge/README.md](services/bridge/README.md) |
| `services/relay/` | Linux Go single-port zero-knowledge `yamux` relay | [services/relay/README.md](services/relay/README.md) |
| `scripts/` | Build scripts, Windows launcher & Ubuntu relay installer | — |
| `ROADMAP.md` | Milestones & roadmap | [ROADMAP.md](ROADMAP.md) |
| `CHANGELOG.md` | Release changelog | [CHANGELOG.md](CHANGELOG.md) |

## License & Community

- **License**: [Apache License 2.0](LICENSE) — open-source, self-hostable, and commercial-friendly.
- **Issues & Feature Requests**: [fjl-gj/meshdesk/issues](https://github.com/fjl-gj/meshdesk/issues)
- **WeChat (CN Community)**: `VDAITOP`
