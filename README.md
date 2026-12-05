<div align="center">

<img src="services/bridge/assets/meshdesk-icon.png" alt="MeshDesk Logo" width="76" />

# MeshDesk

**Open-Source, Zero-Trust, End-to-End Encrypted Mobile Control Plane for Local AI Coding Agents**

[![Website](https://img.shields.io/badge/Website-meshdeskai.com-22c55e?style=flat-square)](https://meshdeskai.com)
[![Release](https://img.shields.io/github/v/release/fjl-gj/meshdesk?style=flat-square&color=18181b)](https://github.com/fjl-gj/meshdesk/releases)
[![License](https://img.shields.io/badge/License-Apache--2.0-2563eb?style=flat-square)](LICENSE)
[![Platform](https://img.shields.io/badge/Desktop-Windows%20%7C%20macOS%20%7C%20Linux-27272a?style=flat-square)](https://meshdeskai.com/#download)
[![Mobile](https://img.shields.io/badge/Mobile-Android%20arm64-27272a?style=flat-square)](https://meshdeskai.com/#download)
[![Security](https://img.shields.io/badge/Crypto-X25519%20%2B%20AES--256--GCM-16a34a?style=flat-square)](#security-architecture)

**English** · [简体中文](README.zh-CN.md) · [meshdeskai.com](https://meshdeskai.com)

<br/>

<img src="docs/screenshots/meshdesk-demo.gif" alt="MeshDesk End-to-End Demo" width="820" />

</div>

---

MeshDesk lets you monitor, steer, and continue local **Antigravity (`agy`)**, **ChatGPT / Codex (`codex`)**, **Claude Code (`claude`)**, **DeepSeek (`dsh`)**, **WorkBuddy (`codebuddy`)**, **OpenCode (`opencode`)**, and **Gemini CLI (`gemini`)** coding sessions from your Android phone — by text or **hold-to-talk voice** — over LAN or 4G/5G via a self-hosted or managed zero-knowledge relay, without ever exposing plaintext prompts, code, or keys.

## Highlights

- **Unified Lazy-Spawn ACP Process Pool & Local OpenRouter Gateway (`/local/v1`)**
  - **On-Demand Process Control**: Persistent ACP / App-Server daemons spawn lazily (0 idle RAM, 15m auto-reap) with 1-click **Start / Stop** controls in the Desktop console.
  - **Local OpenAI/OpenRouter-Compatible Gateway**: Loopback-only `/local/v1/models` and `/local/v1/chat/completions` secured with an auto-generated local API key (`~/.meshdesk/gateway_key.txt`), supporting `model: "<provider>/<model>"` routing, persistent `X-MeshDesk-Session-Key` context reuse, live `reasoning_content` streaming, and a strict default **`readonly` anti-write sandbox** so external writing/review apps never modify disk files.
  - **Zero-Code Custom ACP Plugins**: Register any standard ACP CLI (`opencode acp`, `claude-code-acp`, etc.) in Desktop (`~/.meshdesk/acp-agents.json`) with zero code changes.
- **Native Persistent Agent Protocols (No Fragile Scraping)**
  - **Antigravity (`agy`)**: Speaks native `agy acp --stdio` JSON-RPC to resume desktop IDE conversations directly with zero context loss.
  - **Codex (`codex`)**: Connects over persistent `codex app-server` JSON-RPC v2 (`thread/resume`, `turn/start`, real-time token streaming, `read-only` / `workspace-write` sandboxing).
  - **DeepSeek Harness (`dsh`)**: Auto-detects DeepSeek Harness Desktop's bundled CLI, runs native `dsh --profile acp`, and parses `~/.dsh/sessions/**/session.v4.jsonl.zstd` histories natively.
  - **WorkBuddy / CodeBuddy (`codebuddy --acp`) & Claude Code (`claude`)**: Native ACP / `stream-json` execution plus local session discovery (`~/.workbuddy/projects` & `~/.claude/projects`).
- **Zero-Trust End-to-End Encryption (E2EE)**
  - `X25519` key exchange + `HKDF-SHA256` + `AES-256-GCM` payload & SSE encryption + anti-replay signatures (`X-MeshDesk-*`).
  - One-time 120-second `meshdesk-pair://` QR pairing; optional single-port Linux Relay forwards opaque ciphertext only and holds **zero keys**.
- **Fast, Clean Mobile Experience (Android · 4-Tab Layout: Sessions · Hosts · Terminal · Me)**
  - **App-Separated Workspaces + Top Filter Bar**: Instant horizontal filtering (`All / Antigravity / Codex / Gemini / DeepSeek / Claude`); `All + Projects` partitions projects by agent app so same-named repos never mix.
  - **Unified Remote Terminal (Bridge E2EE Shell + Standard SSH)**: Built-in E2EE streaming shell (with full cross-platform process-tree `Ctrl+C` cleanup) alongside an AES-256-GCM encrypted SSH vault, plus a 1-tap project terminal shortcut inside chat.
  - **Cross-Device HITL Approvals & Git Diff Review**: Intercepts high-risk commands with interactive approval cards on mobile & desktop, and lets you inspect Git diffs, discard changes, or prompt Review/Commit from your phone.
  - **Global SSE Event Bus & Voice Workflow**: Real-time SSE updates replace heavy polling, paired with hold-to-talk ASR, Android TTS voice playback, custom prompt templates, and live Bridge diagnostics.
  - **Tail-First Pagination & Separate Model/Effort Pickers**: Opens massive histories instantly and switches base models and reasoning effort (`low / medium / high / xhigh`) independently.
  - **Hosts Dual-Tab Hub**: Manage self-hosted E2EE Bridge machines alongside **Codex Official QR Remote** and **Antigravity Official Account Remote** in one place.
- **Native Windows Desktop App & Cross-Platform Bridge**
  - Silent Windows desktop app (`MeshDesk.exe`, Wails v2 + system tray + auto-start + zero flashing console windows) plus headless CLI (`meshdesk-bridge`) for macOS/Linux.

## Supported Agents

| Agent | Local Session Sync | Execution Protocol | Native Resume | Model & Effort | Token Streaming |
|---|---|---|---|---|---|
| **Antigravity (`agy`)** | `conversation_summaries.db` + `transcript.jsonl` + Artifacts | Persistent ACP JSON-RPC (`agy acp`) | Yes (Desktop IDE & CLI) | Base Model + `thought_level` | Real-time SSE |
| **ChatGPT / Codex (`codex`)** | `~/.codex/sessions/*.jsonl` (tail reader + subagent filter) | Persistent `codex app-server` JSON-RPC v2 | Yes (`thread/resume`) | Native `models_cache.json` + `effort` | Real-time SSE |
| **Claude Code (`claude`)** | `~/.claude/projects/*/*.jsonl` | `stream-json` (`--include-partial-messages`) | Yes (`--resume`) | Model + `--effort` | Real-time SSE |
| **DeepSeek Harness (`dsh`)** | `~/.dsh/sessions/**/session.v4.jsonl.zstd` | Persistent ACP JSON-RPC (`dsh --profile acp`) | Yes (`session/resume`) | `DeepSeek-V4.1-Flash` / `V4-Pro` + `off/low/high/max` | Real-time SSE + Thought |
| **WorkBuddy (`codebuddy`)** | `~/.workbuddy/projects/*/*.jsonl` | Persistent ACP JSON-RPC (`codebuddy --acp`) | Yes (`session/resume`) | Native ACP `configOptions` | Real-time SSE + Thought |
| **OpenCode (`opencode`)** | Desktop & Bridge ACP sessions | Persistent ACP JSON-RPC (`opencode acp`) | Yes (`session/resume`) | Native ACP `configOptions` | Real-time SSE + Thought |
| **Custom ACP Agents** | Bridge / ACP sessions | Any standard ACP CLI (`~/.meshdesk/acp-agents.json`) | Yes (`session/resume`) | Native ACP `configOptions` | Real-time SSE + Thought |

## Security Architecture

```mermaid
flowchart LR
    M["MeshDesk Mobile<br/>(Flutter Android)"]
    R["MeshDesk Relay (Optional)<br/>Single-Port Zero-Knowledge Proxy"]
    B["MeshDesk Bridge / Desktop<br/>(Go + Wails v2)"]
    A["Local AI Agents<br/>Antigravity ACP · Codex App-Server · Claude"]

    M <== "E2EE Ciphertext (X25519 + AES-256-GCM)" ==> R
    B -- "Outbound yamux Tunnel (No Public IP)" --> R
    M -. "Direct LAN E2EE (Same Wi-Fi)" .-> B
    B <--> A
```

- **Loopback-Only Local Control**: Management endpoints (`/local/*`, `/ui`) accept `127.0.0.1` only.
- **Zero-Knowledge Relay**: Your VPS only sees encrypted envelopes and never holds E2EE keys or device credentials.

## Quick Start

### 1. Run Desktop App or Bridge on Your Computer
Download the latest binary from **[meshdeskai.com](https://meshdeskai.com/#download)** (supports accelerated mirror) or [GitHub Releases](https://github.com/fjl-gj/meshdesk/releases):
- **Windows Desktop**: Launch `MeshDesk-windows-amd64.exe` directly — native UI, system tray, auto-start, and instant QR pairing. *(First launch on unsigned open-source builds: click **More info → Run anyway** if SmartScreen prompts.)*
- **macOS Desktop**: Unzip `MeshDesk-macos-arm64.zip` (Apple Silicon) or `MeshDesk-macos-amd64.zip` (Intel) and move `MeshDesk.app` to `/Applications` (first launch on unsigned builds: run `xattr -cr /Applications/MeshDesk.app` or right-click → **Open**).
- **Linux Desktop**: Run `MeshDesk-linux-amd64` (requires GTK3 / WebKit2GTK 4.1) for the native GUI, or use `meshdesk-bridge-linux-amd64` / `arm64` for headless servers.
- **CLI / Headless (All OS)**:
  ```powershell
  .\scripts\start-bridge.ps1 -AllowDir "E:\apps\your-project"
  ```
  Then open **http://127.0.0.1:7890/ui** locally to manage agents, paired devices, and relays.

### 2. Install Android Mobile Client
Download and install `meshdesk-android-arm64.apk` (`com.meshdesk.app`) from [GitHub Releases](https://github.com/fjl-gj/meshdesk/releases):
1. Tap the bottom-left **Scan** button and scan the one-time E2EE QR code on your desktop.
2. Open the **Sessions** tab to browse all Antigravity / Codex / Claude conversations grouped by recent activity or project.
3. Need official tunnels too? Switch to **Hosts → Official Remote** to scan **Codex Official Remote** QR codes or sign in to the **Antigravity Official Dashboard**.

### 3. Deploy Optional Zero-Knowledge Cloud Relay (4G/5G Access)
On any Ubuntu/Linux VPS (only **1 TCP port** needs to be open, e.g. `9443`):
```bash
curl -fSL "https://github.com/fjl-gj/meshdesk/releases/latest/download/install-relay-ubuntu.sh" -o /tmp/install-relay-ubuntu.sh
sudo bash /tmp/install-relay-ubuntu.sh 9443 <YOUR_STRONG_SECRET>
```
> **Mainland China mirror (optional):** set `GH_PROXY="https://gh-proxy.org/"` when fetching from behind slow GitHub routes.

Add the relay URL and secret in **Desktop → Cloud Relay**, click **Test** and **Enable**, then sync the relay list to your phone from the top cloud button or **Me → System → Cloud Relay**.

## Screenshots

### Desktop Console (Windows / macOS / Linux)

<p align="center">
  <img src="docs/screenshots/desktop-console.png" alt="MeshDesk Desktop Console" width="780" />
</p>

### Android Mobile App (Sessions · Streaming Chat & Hold-to-Talk · Voice Assistant & Settings)

<p align="center">
  <img src="docs/screenshots/mobile-sessions.png" alt="Mobile Sessions" width="240" />
  &nbsp;&nbsp;
  <img src="docs/screenshots/mobile-chat.png" alt="Mobile Chat & Voice Input" width="240" />
  &nbsp;&nbsp;
  <img src="docs/screenshots/mobile-voice.png" alt="Mobile Settings & Voice Assistant" width="240" />
</p>

## OTA Updates & Local Development

- **One-Click OTA Across All 3 Tiers**:
  - **Desktop / Bridge**: `Devices` → **Update Local Bridge** (auto-restarts cleanly).
  - **Cloud Relay**: Desktop **Cloud Relay** or Mobile **Me → System → Cloud Relay** → **Upgrade** (SHA-256 verified).
  - **Android App**: `Me` → **Updates & Mirror** (mirror-accelerated & resumable).

<details>
<summary><b>Build from Source (Windows)</b></summary>

```powershell
# Build Windows Desktop (MeshDesk.exe), CLI Bridge, Linux Relay & Android APK
.\scripts\build-all.ps1
```

</details>

## Repository Layout

| Path | Description | Docs |
|---|---|---|
| `apps/mobile/` | Flutter Android client (`com.meshdesk.app`, `shadcn_ui` Zinc UI) | [apps/mobile/README.md](apps/mobile/README.md) |
| `services/bridge/` | Cross-platform Go E2EE Bridge & Wails v2 Windows Desktop App | [services/bridge/README.md](services/bridge/README.md) |
| `services/relay/` | Linux Go single-port zero-knowledge `yamux` reverse proxy | [services/relay/README.md](services/relay/README.md) |
| `scripts/` | Build scripts, Windows launcher & Ubuntu relay installer | — |
| `docs/screenshots/` | Screenshot assets & contribution checklist | [docs/screenshots/README.md](docs/screenshots/README.md) |
| `ROADMAP.md` | Release milestones and MeshDesk 2.0 automation roadmap | [ROADMAP.md](ROADMAP.md) |
| `CHANGELOG.md` | Detailed per-release changelog | [CHANGELOG.md](CHANGELOG.md) |

## License & Community

- **License**: [Apache License 2.0](LICENSE) — open-source, self-hostable, and commercial-friendly.
- **GitHub Issues & Feature Requests**: [fjl-gj/meshdesk/issues](https://github.com/fjl-gj/meshdesk/issues)
- **WeChat (CN Community)**: `VDAITOP`

