# Changelog

All notable changes to **MeshDesk AI** are documented in this file.

## [v0.12.38](https://github.com/fjl-gj/meshdesk/releases/tag/v0.12.38) — 2026-12-29

Studio / Bridge `0.12.38` · Android `0.12.22+102` · Relay `0.10.9`

### 中文

- **更容易区分项目和会话** — 按最近、项目或运行中浏览会话。展开同名项目可查看完整路径。底栏为内容留出空间，扫码移至中间。设置中的主题和语言与其他选项左对齐。
- **在原会话找回待发送内容** — 选图时遇到权限复核，确认仍可聊天后可继续编辑。若已改写说明或离开页面，可在原会话点「找回图片和草稿」。撤权、解绑或结束进程后需重新选图。
- **重连后核对原任务进度** — 切换主机或恢复网络后，任务状态、停止操作和排队回执跟随原会话。网页端和手机端会重新检查当前项目的操作权限。
- **重建工作树后重新核对文件** — 同一路径的工作树重建后，旧列表不能继续提交或撤销。刷新并确认差异后再操作。Studio 会按直接所属项目核对嵌套工作树，保护未完成的 Git 操作。
- **用 Telegram 话题分别跟进任务** — 可在 Telegram 私聊中用不同话题跟进不同会话。会话暂时不可用时，完成通知会保留并重试。微信切换会话时会解除旧目标，减少误发。
- **先更新电脑端，再覆盖安装手机端** — 建议同时使用 Studio 0.12.38 和 MeshDesk Go 0.12.22，保留原配对，勿卸载或清除应用数据。使用网页版时请先保存未发送内容，再关闭并重新打开页面。

### English

- **Find a project or an active session** — Browse recent sessions, projects or running tasks. Expand a project to check its full path. Navigation now has its own space, with Scan in the middle. Theme and language controls align with other settings.
- **Recover a photo in the original chat** — If access is checked while the picker is open, you can continue editing once chat access is confirmed. Return to the original chat to recover the photo and caption after editing or navigating away. Pick the photo again after access is revoked, the host is unpaired or the app process exits.
- **Check the original task after reconnecting** — Progress, stop requests and queue receipts stay with the original session when you switch hosts or reconnect. Web and mobile clients recheck project access before acting.
- **Review changes again after recreating a worktree** — A stale file list cannot commit or discard changes in a replacement worktree. Refresh the diff first. Studio checks the immediate parent project when cleaning up nested worktrees and preserves unfinished Git operations.
- **Follow sessions in separate Telegram topics** — Use topics in a private Telegram chat to follow different sessions. Completion notices retry if a session is temporarily unavailable. Switching Weixin sessions clears the previous target.
- **Update Studio and install over the existing Android app** — Use Studio 0.12.38 with MeshDesk Go 0.12.22. Keep the original pairing and app data. Save unsent text before closing and reopening the web client.

[Full comparison](https://github.com/fjl-gj/meshdesk/compare/v0.12.37...v0.12.38)

## [v0.12.37](https://github.com/fjl-gj/meshdesk/releases/tag/v0.12.37) — 2026-12-24

Studio / Bridge `0.12.37` · Android `0.12.21+85` · Relay `0.10.9`

### 中文

- **安装版和便携版任选** — 使用 MeshDesk-Setup-x64.exe 安装到当前用户，可从开始菜单启动、选择创建桌面快捷方式，并在「已安装的应用」中卸载。便携版仍为 MeshDesk-windows-amd64.exe。两个版本共用配置和配对记录，切换前请先从托盘退出 Studio。
- **在电脑上管理各端可访问的项目** — 桌面端、Android 和微信按同一套项目权限筛选会话、历史记录和可执行操作。遇到目录未授权提示时，请在电脑上核对项目访问权限。建议同时更新 Studio 和 Android。
- **同时处理多个项目时，回复回到原会话** — 修复并发新建会话时的编号冲突。切换会话或同时运行多个任务时，进度、审批和回复按原任务归属显示。Windows 终端取消命令时也会停止子进程。
- **按项目查找会话和查看进度** — 发送「搜索 项目名」筛选会话，用「进度」或「全部进度」查看任务，也可订阅当前项目。修复确认解绑后无反应的问题，操作结果会显示在 Studio 中。
- **切换网络后找回待审批任务** — 网络恢复后重新连接已配对电脑，补查断线期间的审批请求。点击项目仓库链接可打开仓库，必要时改用浏览器。
- **支持云端转写和录音续传** — 可在语音设置中选择使用账号额度的云端转写并查看余量。录音上传中断后支持续传，延迟重试成功后的转写结果会留在草稿中，供你确认后发送。
- **改善 iPhone Safari 扫码和输入体验** — 修复取景框与预览画面错位、顶部和底部控件被遮挡的问题。关闭扫码后，迟到的摄像头授权不会重新打开预览。自托管用户请同步更新 apps/web 目录。

### English

- **Choose an installer or a portable app** — MeshDesk-Setup-x64.exe installs Studio for your account with a Start menu entry, an optional desktop shortcut and an uninstaller in Installed apps. MeshDesk-windows-amd64.exe stays portable. Both share settings and pairings. Quit Studio from the tray before switching.
- **Manage project access from your computer** — Studio, Android and Weixin apply the same project permissions to sessions, history and actions. If a directory is unavailable, check its access settings in Studio. Update Studio and Android together.
- **Keep concurrent tasks in their own conversations** — Fixed an ID collision when starting multiple sessions at once. Progress, approvals and replies stay with the originating task when you switch conversations. Cancelling a Windows terminal command also stops its child processes.
- **Find a project and check progress** — Send 搜索 followed by a project name to find sessions. Use 进度 for the current task or 全部进度 for an overview. You can also subscribe to a project. Studio now confirms whether disconnecting Weixin succeeded.
- **Recover pending approvals after a network change** — Android reconnects to paired computers and checks for approvals missed while offline. Tap a project repository link to open it, with a browser fallback.
- **Resume uploads and edit transcripts** — Choose cloud transcription in voice settings and check your remaining account allowance. Interrupted audio uploads can resume. Transcripts from delayed retries open as drafts for review before sending.
- **Scan and type more easily in iPhone Safari** — Aligned the scan guide with the camera preview and kept controls clear of the status bar, home indicator and keyboard. Late camera permission no longer reopens a dismissed preview. Self-hosted users should update the apps/web directory.

[Windows installer](https://github.com/fjl-gj/meshdesk/releases/download/v0.12.37/MeshDesk-Setup-x64.exe) · [Windows portable](https://github.com/fjl-gj/meshdesk/releases/download/v0.12.37/MeshDesk-windows-amd64.exe) · [Full comparison](https://github.com/fjl-gj/meshdesk/compare/v0.12.36...v0.12.37)

## [v0.12.25] - 2026-12-11
- **Desktop HeroUI Tactile Refresh (`ui_assets/style.css`, `app.js`, `i18n.js`, `sessions_ui.js`, `index.html`)**: Unified default `soft / light` theme with refined comfort sidebar contrast, subtle tactile shadows/radii, `吊销` renamed to `移除`, and fixed the `+ 新建` desktop session modal open trigger (`'open'` → `'show'`).
- **Web PWA A2HS Prompt & PC/Mobile Smart Routing (`apps/web/`)**: Added proactive iOS Safari & Android `beforeinstallprompt` Add-to-Home-Screen guidance, auto-routing desktop browsers from `app.meshdeskai.com` to `account.meshdeskai.com` while keeping mobile/PWA/narrow viewports and `?mode=mobile` previews seamless, and constrained desktop-preview `.overlay-screen` drawer leak.

## [v0.12.24] - 2026-12-10
- **Real-Time Pairing Feedback (`server.go`, `event_bus.go`, `ui_assets/app.js`, `ui_assets/sessions_ui.js`)**: Bridge now emits `device_paired` over `/local/events` when a new mobile/Web client pairs, immediately refreshing the Desktop Bound Devices list and auto-closing the QR pairing modal.
- **iOS / Browser Beta PWA Upgrade (`apps/web/` `v6`)**: Added experimental iOS/browser PWA (`app.meshdeskai.com`) with X25519 + AES-256-GCM E2EE, APK-parity provider-to-project grouping, dark agent filter modal, offline `jsQR` camera + album QR decode fallback, and HTTPS LAN `tls=0` guard.
- **Relay `v0.10.9` & Security Hardening (`services/relay/`, `apps/web/`)**: Hardened anti-spoof `clientIP` parsing, `MaxHeaderBytes` caps, safe `/r/` error CORS headers, strict Web CSP, and Markdown link sanitization.

## [v0.12.23] - 2026-12-09
- **DeepSeek Harness (`dsh`) Official Desktop One-Click Installer (`desktop_feed.go`, `catalog.go`, `providers_manage_handler.go`, `agents_ui.js`)**: Added direct official feed installer (`https://download.deepseek.com/dsh-desk/feeds/win-x64/stable.yml`) with live download progress, strict SHA-512 verification, and silent NSIS setup, bringing all 6 built-in agents to unified `↓ 桌面版` one-click install parity.

## [v0.12.22] - 2026-12-08
- **DeepSeek Harness (`dsh`) Web-Account Zero-Key ACP Inheritance (`dsh_account.go`, `dsh.go`, `catalog.go`)**: Automatically mirrors `dsh --profile web` (`deepseek-account`) sign-in into `~/.dsh/profiles/acp/cordis.patch.yml` when `DEEPSEEK_API_KEY` is unset (preserving user-customized ACP configs), updates `LoginHint` to `dsh --profile web`, and surfaces clear bilingual auth guidance.
- **Auto-Executing CLI Login Terminal (`terminal_launch_*.go`)**: Clicking a green `● CLI版` chip or `Open Terminal` now launches the provider's CLI login/interactive command (`claude`, `codebuddy`, `codex login`, `dsh --profile web`, `opencode`, `agy`) immediately while keeping the console open on exit.
- **One-Click Desktop App Installer & Refreshed Form Chips (`catalog.go`, `provider_forms.go`, `providers_manage_handler.go`, `agents_ui.js`, `style.css`)**: Added Windows `winget`-backed one-click desktop app installs (`Anthropic.Claude`, `OpenAI.ChatGPT`, `Anomaly.OpenCode.Desktop`, `Tencent.WorkBuddy`, `Google.Antigravity`) with live SSE logs, automatic official-website fallback button, expanded desktop path detection, and clear clickable `↓ 桌面版` / `↓ CLI版` / `↗ Web端` chips.
- **Filtered Internal `<synthetic>` Model Placeholder (`discovery/claude.go`)**: Prevents unauthenticated Claude Code error runs from displaying `<synthetic>` in session lists.

## [v0.12.21] - 2026-12-08
- **Desktop Live Stream SSE Auth Fix & New Session Modal (`local_ui.go`, `local_sessions.go`, `sessions_ui.js`)**: Enabled query-token auth on `/local/sessions/*/stream` to eliminate EventSource `403` errors and added desktop `+ New Session` (`POST /local/sessions`) with live cross-device sync.

## [v0.12.20] - 2026-12-08
- **Mobile E2EE Remote Terminal Stability (`direct_bridge_client.dart`)**: Added automatic TLS handshake retry (up to 3 attempts with fresh E2EE nonces) for streaming terminal and prompt endpoints, eliminating transient `HandshakeException` failures over relays.
- **Pairing, Session Persistence & Two-Layer CLI Uninstall (`add_device_sheet.dart`, `link_parser.dart`, `session_store.go`, `providers_manage_handler.go`)**: Disabled Gboard autocorrect on pairing URI input with automatic HTTPS default, persisted derived `ProjectName` and first-prompt auto-title, added fallback global `npm uninstall -g` for pre-installed CLIs, and refined mobile AppBar/i18n/floating-dock spacing.

## [v0.12.18] - [v0.12.19] - 2026-12-08
- **OpenCode & WorkBuddy Reliability**: Passed `--pure` to `opencode acp`, improved Windows CLI terminal launch stability, and refined post-install terminal launch UX.

## [v0.12.17] - 2026-12-07
- **Fixed All 6 Desktop Download Links & Browser Redirect (`catalog.go`, `agents_ui.js`)**: Replaced broken/403/404 links (`developers.openai.com/codex/cli`, `www.codebuddy.ai`, CLI doc pages) with verified `200 OK` official desktop download URLs (`chatgpt.com/download`, `claude.ai/download`, `opencode.ai/download`, `antigravity.google/download`, `copilot.tencent.com`, `www.deepseek.com`), and fixed `openAgentUrl` browser fallback.
- **Agent Daemon Reliability & Open CLI Terminal (`codex_appserver.go`, `agy_acp.go`, `terminal_launch_*.go`, `agents_ui.js`)**: Eliminated 25s startup deadlock on early subprocess exit, surfaced real `stderr` output in UI error toasts, switched Codex teardown to `KillProcessTree`, and added one-click interactive CLI Terminal launch (`/local/providers/terminal`, clickable `● CLI版` & `⋯ → 打开终端`) with portable `Node.js` / `npm-global` pre-injected into `PATH`.
- **Full Security Hardening (`SEC-01` ~ `SEC-08`, Bridge `v0.12.17` & Relay `v0.10.7`)**: Removed wildcard `*` CORS from `/local/*` and added per-process `X-MeshDesk-Local-Token` + loopback `Host`/`Origin` anti-DNS-rebinding checks; enforced fail-closed SHA-256 and public HTTPS `ghProxy` validation in both Bridge & Relay updaters; added `MaxBytesReader` caps, Relay IP rate limits & per-node concurrency caps, SSH TOFU host-key verification (`~/.meshdesk/ssh_known_hosts.json`), backward-compatible V2 signed `RawQuery` support, ancestor symlink canonicalization in `guard.go`, and expanded local preview port blocklist.

## [v0.12.16] - 2026-12-07
- **Fix Agent Start/Stop Button (`app.js`)**: Fixed `ReferenceError: showToast is not defined` in `startProviderDaemon`, `stopProviderDaemon`, `saveCustomAcp`, and `deleteCustomAcp` by wiring `toast()` consistently and adding live `启动中...` / `停止中...` disabled button feedback.
- **One-Click CLI Reinstall & Uninstall (`providers_manage_handler.go`, `agents_ui.js`)**: Added `action: "reinstall"` (`npm install -g <pkg>@latest --force`) and `action: "uninstall"` (`npm uninstall -g <pkg>`) with automatic daemon shutdown prior to cleanup, exposed via a clean per-row `⋯` action menu (`检查更新` · `覆盖重装` · `前往官网 ↗` · `卸载 CLI` with confirmation).

## [v0.12.15] - 2026-12-07
- **Comfort Charcoal + Linear Inset Canvas Desktop Shell**: Redesigned the desktop chrome with a deep charcoal frame/sidebar (`#1c202b`) wrapping a `12px` rounded inset workspace canvas, obsidian-ink monochrome primary actions, neutral graphite `• 桌面版` / `• CLI版` chips (dashed clickable outline when uninstalled), and semantic emerald/amber status pills across all pages.
- **Dedicated Settings Rail & Full Appearance Customization**: Clicking `设置` switches the left rail to a dedicated `< 返回工作台` settings navigation (`通用` · `外观` · `服务与目录`) with Apple/Comfort grouped preference rows (`界面风格`: 经典深炭 / 极简浅灰 / 柔和护眼, `明暗主题`, 5 accent color swatches, `界面字体` with 6 presets + custom local font input, `界面缩放` 95%/100%/108%, `动效强度`, and one-click reset).
- **APK-Aligned 3-Level Sessions Tree & Provider Dropdown**: Replaced the 2-row session filter pills with a single brand-icon provider dropdown + collapse/expand all toggle, restructured the Sessions tree into `应用 → 项目 → 会话` (`App → Project → Session`) with clean single-line leaves, hairline vertical indent guides, and fixed Chinese/English mixed font-weight disparity (`MiSans` weight 400).
- **Global Real-Time Bilingual i18n (`i18n.js`)**: Rebuilt desktop i18n with per-`Text`-node `WeakMap` tracking, a `MutationObserver` for dynamic lists/modals, complete Chinese ↔ English coverage across all 5 views, and dynamic pattern rules (`models`/`chats`/`m ago`/`h ago`).

## [v0.12.14] - 2026-12-07
- **Collision-Free Public Relay Node ID (`node_id.go`)**: Default Bridge `nodeId` now combines a sanitized ASCII hostname prefix with a deterministic 64-bit SHA-256 fingerprint derived from the host's persistent X25519 public key (`<host>-<16hex>`, falling back to `node-<16hex>` for non-ASCII hostnames), preventing public relay collisions across hosts with identical names while staying stable across restarts.
- **Desktop Information Architecture & Multi-Device Management**: Consolidated `项目目录` and `本地 API` (with plain-Chinese OpenAI/OpenRouter gateway explanation) alongside general preferences into a dedicated full-page `设置` view (`常规 | 项目目录 | 本地 API`), keeping the sidebar focused on 4 core views + bottom Settings. Upgraded `设备连接` to a full-width, real-time searchable, active-sorted multi-device list with an on-demand `+ 扫码绑定新设备` modal.
- **Agents & Linear-Inspired Visual Unification**: Aligned `桌面版` / `CLI版` into a dedicated interactive vertical column, converted `运行依赖` into a clean 3-row aligned list, unified `编程软件 | 运行依赖` into a single-row context-aware toolbar, unified `↻` update checks and primary action states across all 6 apps, and applied consistent 12px cards, subtle elevation shadows, backdrop-blurred modals, semantic status pills, and edge-to-edge row hovers across all 5 desktop pages.

## [v0.12.13] - 2026-12-07
- **3-Sub-Tab Desktop Agents Layout**: Split the Agents page into `编程软件`, `运行依赖`, and `目录与网关` sub-tabs with live indicator dots so all 6 AI coding apps fit in a single scroll-free viewport; removed the redundant right-hand `↗` link column (app names now link directly to official websites).
- **CLI / Desktop Form Detection (`命令行版` / `桌面版`)**: Added `detectProviderForms` (`provider_forms.go`) to display concise `命令行版` and `桌面版` chips per app directly alongside each app name.
- **Clean Version Probing**: Separated `stdout`/`stderr` in `detectBinary` (`cli_helper.go`) and filtered `WARNING:` lines to prevent Windows `codex` `arg0` temp cleanup warnings (`os error 145`) from polluting displayed versions.

## [v0.12.12] - 2026-12-07
- **All 6 Built-in AI Coding Apps Support One-Click Official Install**: Added official npm one-click install & independent update check for `DeepSeek Harness (dsh)` (`@deepseek-ai/dsh`) and `WorkBuddy (CodeBuddy)` (`@tencent-ai/codebuddy-code`), plus official Windows PowerShell script one-click install for `Antigravity CLI` (`https://antigravity.google/cli/install.ps1`).
- **Live Streaming Install Modal**: Enabled `npm --loglevel=http` streaming output, animated progress bar, live elapsed timer, generous terminal log viewport, and one-click `AbortController` cancel button.
- **Cleaner Desktop Information Architecture**: Split `运行依赖` (`Node.js / npm / Git` with portable executable-sibling default `runtime/` dir) from `AI 编程软件` (`CLI 编程智能体` vs `独立官方客户端`), moved `授权项目目录` above the developer gateway, and placed per-app update checks directly on each installed CLI row.

## [v0.12.11] - 2026-12-07
- **Cross-Platform Managed Node.js & Git Runtime Installer + Custom Install Path**: Added zero-dependency Go standard library runtime installer (`runtime_dir.go`, `runtime_extract.go`, `runtime_install.go`, `runtime_git.go`) downloading official Node.js LTS (`.zip` on Windows, `.tar.gz` on macOS/Linux) with `npmmirror` → `nodejs.org` auto-fallback, `SHASUMS256.txt` verification, atomic staging/activation, isolated `NPM_CONFIG_PREFIX`, and customizable install directory (`POST /local/providers/runtime-dir`). Clicking one-click install for `codex`/`claude`/`opencode` automatically bootstraps Node.js + npm when missing.
- **Desktop UI Overhaul**: Redesigned the Agents list into a strict 4-column CSS Grid (`agents_ui.js`, `style.css`), bundled all 6 official brand SVG logos (`/local/ui/brands/*.svg`), fixed bottom-left host pill truncation, added 6px translucent scrollbars, unified branding to `MeshDesk AI`, and added Cloud Relay guidance + auto-fill `https://relay.meshdeskai.com` when pasting `mdk1.*` tokens.
- **Codex Stale-Disk Hot Reload & Relay Token Revocation (`Relay v0.10.6`)**: Added `.jsonl` mtime/size stale detection (`codex_disk.go`, `codex_appserver.go`) so mobile Codex turns hot-reload new desktop messages cleanly; added hot-reloaded UID revocation list (`services/relay/revocation.go`, `hub.go`) and zero-secret relay ops helper (`scripts/meshdesk-relay-ops.ps1`).
- **Official Website (`meshdeskai.com`)**: Multi-page architecture (`/`, `/product`, `/docs`, `/developers`, `/pricing`), 6 official brand SVGs, mobile drawer & vertical architecture flow, 96% smaller `icon.png`, WebP screenshots, font preloads, zero hardcoded versions, SEO/OG cover, and Canvas/scroll smoothness optimizations.

## [v0.12.10] - 2026-12-06
- **Desktop Agent Quick-Install & Version Manager**: Added built-in provider install/upgrade catalog (`catalog.go`, `catalog_ops.go`), loopback-only `/local/providers/env`, `/refresh`, `/updates`, and SSE-streaming `/install` endpoints (`providers_manage_handler.go`) with strict target whitelisting (`codex`, `claude`, `opencode`, and Windows `winget` Node.js LTS), `npmmirror` acceleration toggle, real-time terminal log modal (`agents_ui.js`), version badges + one-click upgrade, and first-run `Downloads`-only workspace guidance.
- **Instant CLI Detection & Live Windows PATH Refresh**: Shortened negative binary probe cache from 5 minutes to 10s, added `ClearBinaryCache()` + `RefreshProcessPath()` (`path_refresh_windows.go`, `path_refresh_other.go`, `cli_helper.go`) merging Windows registry `PATH` and npm/local bin directories, and added `.cmd` resolution for `claude`, `codex`, and `opencode`.
- **Relay Script & Official Site Fixes**: Upgraded `scripts/install-relay-ubuntu.sh` to support `MESHDESK_TOKEN_KEY` / `RELAY_DISABLE_UPDATE` via mode-600 `/etc/meshdesk-relay.env` and `dl.meshdeskai.com` mirror preference; updated `site/` to auto-probe `dl.meshdeskai.com` and fixed the macOS release asset link (`MeshDesk-macos-arm64.zip`).

## [v0.12.9] - 2026-12-06
- **Managed Cloud Relay Token Auth & Multi-Tenant Quotas (`Relay v0.10.5`)**: Added stateless HMAC-SHA256 `mdk1.*` token issuance and verification (`services/relay/token.go`, `hub.go`, `main.go`, `token_test.go`) alongside full backward compatibility with self-hosted `-secret`. Enforces token expiration (`token_expired` with automatic tunnel cutoff), per-tenant concurrent host caps (`max_nodes` / `node_limit_exceeded`), per-tenant `/_relay/nodes` isolation, strict admin-only `/_relay/update` protection, `GET /_relay/token/verify`, and built-in `-issue-token` CLI minting.
- **Desktop & Mobile Dual-Mode Cloud / Self-Host Relay UI**: Added a one-click **MeshDesk Cloud** activation card (`https://relay.meshdeskai.com` + `mdk1.*` verification displaying plan tier, host limit, and expiry date) on the Desktop Cloud Relay page (`index.html`, `app.js`, `local_relay.go`) while preserving all Self-Host controls; upgraded Mobile `RelayEditDialog` and `RelayRepository.probe` with a `Self-Host / Managed Cloud` switcher and friendly expiration diagnostics.

## [v0.12.8] - 2026-12-06
- **5G E2EE Localhost Port Preview (`POST /api/v1/preview/http` + Mobile Loopback Proxy)**: Added an end-to-end encrypted localhost port forwarding endpoint on Bridge (`preview_handler.go`, blocking privileged/7890/database ports and rewriting relative redirects) paired with an on-device `dart:io` loopback proxy (`local_preview_proxy.dart`) and automatic `Preview :PORT` action chips + clickable `http://127.0.0.1:<port>` / `http://localhost:<port>` interception in `ChatBubble` (`chat_bubble.dart`, `chat_screen.dart`). Users on 5G can now tap local dev server URLs directly inside chat and open them via Chrome Custom Tabs with zero Relay changes and zero plaintext exposure.
- **WorkBuddy (`wb`) Stream-JSON Execution & Config Reuse**: Switched `WorkBuddyProvider` (`workbuddy.go`, `workbuddy_stream.go`, `cli_helper.go`) from broken desktop `--acp` (`serve 0` exit) to native `-p --output-format stream-json --verbose --include-partial-messages --resume`, injecting `CODEBUDDY_CONFIG_DIR` / `WORKBUDDY_CONFIG_DIR=~/.workbuddy` and surfacing actionable login hints when CLI auth is missing.
- **Long-Session Incremental Transcript Seek & Windows GUI Logging Fix**: Upgraded `parseAntigravityTranscriptCached` (`antigravity.go`, `antigravity_incremental_test.go`) to O(Δ) byte-offset `Seek` incremental parsing with per-file locking and unbounded `bufio.Reader` line reads so 14MB+ multi-day sessions stay sub-millisecond without forcing a new chat; fixed `logging.go` with `safeMultiWriter` so `-H windowsgui` builds reliably write `~/.meshdesk/bridge.log`.
- **Mobile Updater Polish & Official Site (`meshdeskai.com`)**: Replaced dead mirrors with `https://dl.meshdeskai.com/` + `gh-proxy.org` racing, added cache-busting on forced manifest checks, and clarified three-tier version status in `UpdateCheckCard` when Desktop updates ahead of Mobile; added the redesigned `meshdeskai.com` landing page, `dl.meshdeskai.com` whitelist Worker, and refreshed `README`/`ROADMAP`. Verified Go 10/10 packages & Flutter 62/62 tests (0 analyzer issues).

## [v0.12.7] - 2026-12-06
- **Bridge Hotfix (Safe Image Upload Fallback)**: Updated `handleUploadAttachment` (`upload_handler.go`, `hotfix_test.go`) so when a multi-workspace or external desktop session reports a `workdir` outside `allowedDirs`, Bridge never writes into the untrusted path and instead safely falls back to the first allowed directory's `.meshdesk_uploads/` (or system temp sandbox), eliminating false-positive `403 上传目录不在允许白名单内` image upload failures from mobile.

## [v0.12.6] - 2026-12-05
- **Bridge Codex Reliability & Thread Fidelity**: Raised `detectBinary` `--version` timeout (`3s` → `10s`) with short error TTL (`cli_helper.go`) and WindowsApps MSIX priority (`codex_detect_windows.go`) so desktop `codex-cli 0.174+` is selected cleanly over stale CLI copies; added multi-fallback retry in `codex.go`, emitted Codex reasoning summaries as `thought` events, and stopped overwriting existing desktop thread `sandbox`/`model`/`effort` unless explicitly chosen by the user (`codex_appserver.go`, `sessions_handler.go`, `chat_screen.dart`).
- **Bridge & Mobile Post-Turn Stability**: Added a 6s post-turn cooldown to `isSessionDiskStale` and prevented passive `WarmSession` from calling `resetLocked()` (`agy_acp.go`, `acp_reload_test.go`) so Antigravity sessions stay online right after finishing a turn; added a 4s disconnect grace timer in `BridgeEventBus` and 2-consecutive-failure gating + cached `providers`/`defaultWorkdir` preservation in `SessionWatchService`.
- **Mobile Chat Stream & Layout Fixes**: Eliminated duplicate streaming user bubbles with trailing cursor on reconnect (`session_stream_manager.dart`, `chat_screen.dart`), hid empty white assistant bubbles under `ToolTraceCard`, deduplicated ACP `tool_call`/`tool_call_update` steps in both Bridge and Mobile, and compacted the chat AppBar artifacts chip & icon spacing so session titles stay legible.
- **Mobile UI Motion & Experience Polish**: Added `PulsingDot`, `ThinkingWaveDots`, `WorkspaceSkeletonList`, and `buildSlidePageRoute` with `MediaQuery.maybeDisableAnimationsOf` accessibility support (`motion_widgets.dart`); added `ChatEmptyStarter` agent welcome card with quick-start prompt pills (`chat_empty_starter.dart`), inline morphing `_CopyActionChip` (`✓ 已复制`) in `ChatBubble`, smooth `AnimatedSize`/`AnimatedRotation` accordions in `ProjectSessionGroup` and `ToolTraceCard`, sliding `AnimatedAlign` pill indicator + `sigma: 12` blur in `FloatingDockBar`, and full `OpenCode` brand logo/color/filter parity. Verified 59/59 Flutter tests & 0 analyzer issues.

## [v0.12.5] - 2026-12-05
- **Mobile Chat Text Copy & Selection Fix**: Removed outer `GestureDetector(onLongPress)` hijack in `ChatBubble`, switched to per-bubble `SelectionArea` + `MarkdownBody(selectable: false)` + cached `buildAppMarkdownStyle` (`chat_bubble.dart`, `code_block_builder.dart`, `artifact_viewer_screen.dart`), wrapped action chips/code headers in `SelectionContainer.disabled`, and added copy chip to user bubbles so cross-paragraph & code selection works smoothly on Android.
- **Mobile Anti-White-Screen Hardening**: Set `io.flutter.embedding.android.EnableImpeller=false` in `AndroidManifest.xml` to avoid Impeller Vulkan blank-screen glitches; added global `ErrorWidget.builder`, `FlutterError.onError`, `PlatformDispatcher.instance.onError`, and `themeModeNotifier` + stable `navigatorKey` (`main.dart`, `device_repository.dart`); added safe Markdown `imageBuilder`, horizontally scrollable `IntrinsicColumnWidth` tables, oversized message plain-text fallback, rune-safe title/preview slicing, and removed duplicate `RepaintBoundary` (`chat_screen.dart`). Added widget tests (`chat_bubble_selection_test.dart`, 55/55 passing, 0 analyzer issues).
- **Desktop UI Polish (Sessions & Paired Devices)**: Added provider filter tabs with brand SVG logos (including fixed `dsh` DeepSeek match), collapsible folder project groups, structured chat header pills, persisted trace replay, sidebar nav icons, and fixed CSS `--line`/`--font-mono` variables (`sessions_ui.js`, `app.js`, `index.html`, `style.css`, `i18n.js`); redesigned Paired Devices & ADB lists into non-wrapping 3-column rows with deduplicated metadata and revoke confirmation.
- **Desktop ↔ APK Sync, Cache Flush & Agent Detection**: Added atomic `~/.meshdesk/workspace_sync.json` & `sessions_cache.json` persistence with E2EE `/api/v1/sync`, `/api/v1/cache/flush` and loopback `/local/sync`, `/local/cache/flush` (`sync_store.go`, `sync_handler.go`, `sync_flush_test.go`); added Antigravity ACP disk-mtime stale reload guard (`agy_acp.go`, `acp_reload_test.go`); persisted offline-resilient `providers` cache and background snapshot flush in APK (`direct_workspace_screen.dart`, `session_snapshot_cache.dart`); added `OpenCodeProvider` (`opencode.go`), Windows `WorkBuddyAI` embedded CLI detection (`workbuddy.go`), and persistent Bridge runtime/crash logs (`logging.go`).

## [v0.12.4] - 2026-12-05
- **Bridge Security Hardening (`e2ee`)**: Added explicit `len(nonce) != gcm.NonceSize()` guard in `e2ee.Decrypt` (`e2ee.go`, `e2ee_test.go`) so malformed envelopes return an error cleanly instead of triggering a Go `crypto/cipher` GCM panic.

## [v0.12.3] - 2026-12-05
- **Bridge Security Hotfix (`RateLimiter` & Pairing)**: Fixed `RateLimiter.IsBlocked` prematurely clearing failure buckets on attempts 1–4 (before `blockedTo` was set), added 15-minute idle bucket expiry (`guard.go`, `guard_test.go`), and switched pairing code validation in `AuthManager.CompletePairing` to `subtle.ConstantTimeCompare` (`auth_manager.go`).
- **Bridge Concurrency Hotfix (ACP & Codex)**: Moved `pending[id]` deletion and non-blocking channel delivery inside `pendingMu` in both `agyACPClient.readLoop` (`agy_acp.go`) and `codexAppServerClient.readLoop` (`codex_appserver.go`) to eliminate send-on-closed-channel races and read-loop stalls.
- **Bridge Local Gateway Hardening**: Capped `/local/v1/chat/completions` body at 8MB and non-streaming `thoughtBuf` at 64KB (`openai_gateway.go`); pruned evicted `gwLocks` entries and switched `gateway_sessions.json` persistence to atomic temp-file rename (`openai_gateway_auth.go`).

## [v0.12.2] - 2026-12-05
- **Bridge Security & Reliability Hotfixes**: Enforced `security.ValidateWorkdir` on `handleUploadAttachment` with 24h stale upload pruning (`upload_handler.go`); capped `readEncryptedJSON` decoding to 16MB via `io.LimitReader` (`e2ee_io.go`); added 15s handshake deadline + `bufferedConn` wrapper in `relayclient.connectAndServe` (`client.go`) to prevent hung half-open TCP handshakes and dropped yamux initial bytes.
- **Bridge Encoding & Terminal Keepalive**: Fixed UTF-8 multi-byte rune truncation in `requestApproval` (`approval_broker.go`); added 15s SSE `: keepalive` heartbeat to `handleTerminalExec` (`terminal_handler.go`) to prevent NAT/proxy disconnects during approval waits or silent long commands.
- **Mobile Roaming Hotfix**: Updated `EndpointRouter.activeBaseFor` and `setNetworkTransport` (`endpoint_router.dart`) to avoid in-place map mutation and bypass LAN immediately on cellular even before initial route probing.

## [v0.12.1] - 2026-12-04
- **Bridge Hotfix & Perf**: Coalesced consecutive `thought` chunks in `detachedRun` replay buffer (16KB cap) and preserved tail `tool`/`delta`/`session` events so reconnecting mid-reasoning never loses answers (`run_manager.go`); added singleflight scan guard in `listMergedSessions` (`discovery_handler.go`), reused cached sessions in `handleLocalState` (`local_ui.go`, ~90% less disk I/O), and switched `SessionStore.persistLocked` to atomic temp-file + `os.Rename` (`session_store.go`).
- **Relay (`v0.10.4`)**: Added `ReadHeaderTimeout: 15s` and `IdleTimeout: 120s` to `http.Server` (`services/relay/main.go`) plus structured JSON 502 `ErrorHandler` in `ReverseProxy` (`services/relay/hub.go`).
- **Android & Mobile Hotfix & Perf**: Moved `startRecording`/`stopRecording`/`cancelRecording` onto a single serial `audioExecutor` in `MainActivity.kt`, interrupted blocked `AudioRecord.read()` immediately on cancel, and pruned stale `.wav` cache files (`VoiceController.kt`); fixed `SessionStreamManager.mergeTailHistory` to diff `thought` and `toolSteps`, tuned stream throttle to `65ms`, and wrapped chat items in `RepaintBoundary` (`chat_screen.dart`).

## [v0.12.0] - 2026-12-04
- **Bridge (Codex & Claude Native Trace Parsing)**: Upgraded `discovery/claude.go` and `discovery/codex.go` to extract `thinking`/`reasoning` summaries and `tool_use`/`function_call`/`custom_tool_call` steps into `store.Message.Thought` and `store.Message.ToolSteps` (with unit tests in `trace_parse_test.go`), enabling full collapsible trace replay for desktop-originated sessions.
- **Bridge & Mobile (Safe Local Git Commit Workflow)**: Added encrypted `POST /api/v1/sessions/{id}/git/commit` (`git_handler.go`, path-traversal checked, local-only without push) and `showGitCommitSheet` (`git_commit_sheet.dart`) wired into `GitDiffScreen` with per-file checkboxes, auto-suggested commit message drafts, and optional AI delegation.
- **Mobile (CI Lint Fix)**: Fixed `use_build_context_synchronously` in `chat_screen.dart` so full `flutter analyze` passes with 0 issues alongside all 49 Flutter tests.

## [v0.11.10] - 2026-12-04
- **Mobile (Zero-Jitter Page Loading)**: Added `BridgeEventBus.disconnectedBannerNotifier` (only shows disconnect banner after a real failure rather than flashing on initial handshake); switched initial snapshot/history settle in `ChatScreen` to instant `jumpTo` + tail-signature dedup (`SessionStreamManager.seedHistory` skips redundant notifications); added session/health diff checks, stable AppBar action slots, and `PageStorageKey` in `DirectWorkspaceScreen`.
- **Mobile (WeChat-Style Smooth Voice Cancel)**: Refined `resolveVoiceDragAction` with generous cancel zone (`44px` upward enter, `dx >= 68` required for editText) and hysteresis to stop boundary flickering; added smooth `130ms` overlay fade-in, distinct red cancel icon bubble, zero-latency cancel even while `AudioRecord` warms up, and drag gesture capture so outer scroll views never hijack cancel drags.
- **Mobile (Taller Composer & Controls)**: Raised `ChatScreen` pill composer buttons (voice/keyboard, attach image, send/stop/queue), `VoiceHoldToTalkBar`, and `TextField` minimum height from `36dp` to `44dp` (total pill height `56dp`) with `21.5dp` icons and `15.5sp` input text.

## [v0.11.9] - 2026-12-04
- **Mobile & Android (WeChat-Style Ultra-Smooth Voice Input)**: Replaced 500ms `GestureDetector.onLongPress` with 0ms raw-pointer `Listener` hold-to-talk in `VoiceHoldToTalkBar` with cached mic permission and race-safe sequence guard (`_sessionSeq`); added fullscreen translucent `VoiceRecordingOverlay` (`voice_recording_overlay.dart`) featuring 15-bar EMA-smoothed symmetric waveform bubble, left-up Cancel (`×`) and right-up Edit-Text (`文`) enlarged haptic targets, bottom WeChat arc release zone, dedicated hands-free button, and off-main-thread Android `stopRecording`/`cancelRecording` in `MainActivity.kt`.

## [v0.11.8] - 2026-12-04
- **Mobile (Cloud Relay Card Redesign)**: Extracted and redesigned `RelayServerCard` (`relay_server_card.dart`) wired into `RelayManageScreen`: strips redundant `(host:port)` suffixes from display titles (`cleanRelayDisplayName`), splits `HTTP`/`HTTPS` into a crisp protocol badge + tap-to-copy endpoint, replaces scattered status text with a dedicated icon metric strip (latency, version, auth check / error callout), displays online hosts with monitor-icon badges, adds delete confirmation dialog, and removes redundant `(host)` suffix from default Bridge `RelayStore` naming (`relay_store.go`). Verified zero overflow at 360px width.

## [v0.11.7] - 2026-12-04
- **Mobile (In-Chat Search & Markdown Transcript Export)**: Added `ChatSearchBar` (`chat_search_bar.dart`) and ChatScreen overflow menu actions to search across loaded message content and thoughts with match counter (`x/y`), prev/next smooth scrolling, amber focus ring highlight, and 1-tap full Markdown transcript copy (`formatTranscriptMarkdown`).
- **Bridge Desktop (Live & Persisted Trace Parity)**: Updated `sessions_ui.js` and `style.css` so the desktop Sessions view streams `thought` events live and renders persisted `thought` + `toolSteps` in collapsible `<details class="dmsg-trace">` panels.
- **CI (Gradle Cache & Maven 429 Retry)**: Added `~/.gradle/caches` & `~/.gradle/wrapper` caching plus 3-attempt backoff retry in `.github/workflows/ci.yml` for resilient Android Release builds.

## [v0.11.6] - 2026-12-04
- **Bridge (Windows IPv4 Port Conflict Auto-Detection & Configurable Port)**: Added explicit `127.0.0.1` IPv4 conflict probing before wildcard bind (`listen.go`) so local proxies like Clash/super-agent on port `7890` never cause silent IPv6-only shadow binds; automatically shifts to a clean port (`7891..7910`) with Desktop UI banner (`portNotice`), fixes Wails local gateway URL display to use `127.0.0.1:<listenPort>`, and supports persisting custom listen port via `POST /local/port` into `launch.json`.
- **Mobile & Android (Scoped Storage Safe Artifact Saving)**: Added native `saveToDownloads` in `MainActivity.kt` using `MediaStore.Downloads` (API 29+) with filename sanitization and MIME inference, wired into `NativeBridge` and `ArtifactViewerScreen._saveToDownloads` to eliminate Android 13–15 `Permission denied` errors.
- **Bridge & Mobile (Persisted Thought & Tool Trace History)**: Extended `store.Message` (`thought`, `toolSteps`), `launchDetachedTurn`, `ChatMessage`, `SessionSnapshotCache`, and `ChatScreen` so reasoning thoughts and tool invocation trajectories survive session reopen, snapshot cache hydration, and cross-device review inside collapsible `ToolTraceCard`.

## [v0.11.5] - 2026-12-04
- **Mobile (Fullscreen Code & Diff Review)**: Added `FullscreenCodeScreen` with line numbers, font scaling, one-tap landscape/portrait toggle (auto-restored on exit), copy-all, and quote-back-to-chat; wired into both Markdown code blocks (`CodeBlockBuilder`) and `GitDiffScreen` per-file diffs (plus direct per-file "Ask about this file" draft quoting).
- **Mobile (Continuous Hands-Free Voice Loop)**: Added persistent `continuousLoop` ("连说模式") toggle in `ChatScreen` voice chip bar and `VoiceSettingsCard` — automatically sends transcribed voice, speaks cleaned summary replies, and seamlessly arms the next hands-free listening turn after TTS finishes.
- **Bridge & Mobile (Multi-Relay Automatic Failover)**: Bridge `/health` now advertises all configured `relayEndpoints`; `EndpointRouter` and `DirectBridgeClient` race up to 3 Relay endpoints and rotate to backup Relays automatically on 502/timeout.

## [v0.11.4] - 2026-12-04
- **Mobile (Composer Redesign & Reasoning Effort)**: Redesigned the ChatScreen bottom composer into a unified pill capsule with borderless input, pixel-aligned `36×36` circular action buttons (bottom-aligned across multiline input), uniform `30dp` top chip bar, and matching `36dp` voice bar; added inline Reasoning Effort segmented picker to `CreateSessionSheet`.
- **Mobile & Android (Zero-Wait Roaming & Watch Foreground Service)**: Added Android `ConnectivityManager.NetworkCallback` transport watcher + `EndpointRouter` LAN↔Relay automatic discovery & racing — Wi-Fi prefers `<15ms` LAN direct while switching to 5G skips LAN instantly for zero-wait Relay; added on-demand `TaskWatchService` foreground service (active only while important watched sessions run in background) and notification deep-links straight into the target `ChatScreen`.
- **Mobile (Instant Snapshot Cache, ACP Thinking & Voice Polish)**: Added bounded LRU `SessionSnapshotCache` (12 sessions × 25 tail messages) for 0ms chat reopen before silent background sync; preserved full ACP `thought` reasoning in collapsible `ToolTraceCard` with categorized tool icons; upgraded HITL approval alerts to high-priority deep-linked notifications; added post-transcription voice draft review bar and smart TTS code-block/path speech cleaning.
- **Bridge Desktop**: Auto-advertises filtered `lanEndpoints` and `relayEndpoint` in encrypted `/health`; added unified vector SVG agent brand logos in Desktop Bridge UI.

## [v0.11.3] - 2026-12-04
- **Mobile (UI & Settings)**: Renamed "Me" tab to "Settings" (`LucideIcons.settings`) and compacted `SettingsScreen` & `SystemConfigScreen` to fit standard phone viewports with `maxScrollExtent == 0.0`; fixed stray bottom padding in `RelayManageScreen`; introduced unified `AgentBrandLogo` vector marks with aligned dropdown columns; redesigned `CreateSessionSheet` with even agent cards, model dropdown picker (wired to `POST /api/v1/sessions`), and recent project chips; cardified "Recent" view defaulting to top 5 items with expand toggle.
- **Mobile & Android (Important Alerts & Voice)**: Added per-session important alert toggle (Chat AppBar bell & long-press menu) with Android `IMPORTANCE_HIGH` channel (`meshdesk_important`) and background watch while important runs are active; upgraded voice input with tap-for-hands-free & hold-to-talk dual modes, real-time RMS 7-bar waveform, silence detection, 120s cap, TTS speed selector (`0.9x–1.5x`), and live one-tap stop bar.
- **Mobile & Bridge (Network & ACP)**: Added 15s SSE keepalive heartbeats in `pipeRunToEncryptedSSE`, seamless `transport_lost` live-stream recovery + GET retry on mobile, chat disconnect banner, parallel multi-mirror first-win update racing with 5m cache, ACP `session/resume` → `session/load` fallback, universal ACP session warm-up, and subprocess crash auto-recovery.
- **Bridge Desktop (Relay SSH Ops)**: Added pure-Go `golang.org/x/crypto/ssh` Relay management panel in Desktop UI (`/local/relays/ssh/*`) with local Ed25519 keygen, 1-click passwordless `authorized_keys` setup & verification, and whitelisted remote actions (`test`, `status`, `logs`, `restart`, `deploy`, `stop`).

## [v0.11.2] - 2026-12-04
- **Mobile (Agent Filter Dropdown)**: Replaced cramped horizontal agent chips in `DirectWorkspaceScreen` and `SessionSwitcherDrawer` with a spacious `ProviderFilterDropdown` (44px trigger + clean bottom-sheet picker showing online badge, session count, and active checkmark).
- **Mobile (Eye-Friendly Project Cards)**: Redesigned `ProviderWorkspaceSection` and `ProjectSessionGroup` with soft rounded grouped cards, tinted 34×34 rounded icon badges (replacing cramped `> 📁` double icons), softer `w600` typography, right-aligned `+` / chevron actions, and inset tinted session containers.
- **Mobile (Ungrouped Sorting)**: Automatically sorts ungrouped / standalone sessions (`未分组`) to the bottom of every agent group with a dedicated inbox icon.

## [v0.11.1] - 2026-12-04
- **Security (Local OpenRouter Gateway)**: Replaced wildcard CORS with strict localhost-only origin allowlist; added auto-generated persistent Bearer API key (`~/.meshdesk/gateway_key.txt`) with constant-time validation, persisted `gateway_sessions.json`, and per-`sessionKey` mutex locking.
- **Security (Readonly Sandbox)**: Fixed readonly bypasses across all engines — Antigravity readonly uses an isolated ACP instance without `--dangerously-skip-permissions`, Codex passes `sandbox: "read-only"`, and Claude uses `--permission-mode plan` + real `thought` streaming.
- **Fixes & Desktop**: Fixed Linux `filepath.Base` on Windows `cwd` in WorkBuddy/DSH discovery; changed `bridgeVersion` from `const` to `var` and wired `-X main.bridgeVersion` across `.github/workflows/ci.yml`; added full per-provider session counts and Copy Key button in Desktop UI; updated bilingual README.

## [v0.11.0] - 2026-12-04
- **Bridge (Local ACP Router & OpenRouter Gateway)**: Upgraded ACP process pool to lazy-spawn with 15m idle reaping, manual Start/Stop controls in Desktop UI (`/local/providers/start|stop`), per-session `readonly`/`coding` permission isolation, real `thought` streaming (`agent_thought_chunk`), and loopback-only OpenAI-compatible gateway (`/local/v1/models`, `/local/v1/chat/completions` with `X-MeshDesk-Session-Key` reuse and `reasoning_content`).
- **Bridge & Discovery (WorkBuddy & Custom ACP)**: Added WorkBuddy/CodeBuddy (`codebuddy --acp`) provider, `~/.workbuddy/projects/*.jsonl` session discovery, and `~/.meshdesk/acp-agents.json` declarative custom ACP agent registration.
- **Mobile**: Added WorkBuddy branding, dynamic top filter tabs for any custom ACP agents, and live `thought` stream status display.

## [v0.10.41] - 2026-12-04
- **Bridge & Discovery (DeepSeek Harness ACP)**: Upgraded `dsh` to native persistent ACP (`dsh --profile acp`) with auto-detection of DeepSeek Harness Desktop installs (Windows Registry + common paths), dynamic model/effort switching (`DeepSeek-V4.1-Flash` / `DeepSeek-V4-Pro`, `off/low/high/max`), HITL permission routing, and zero-CGO multi-frame `zstd` session discovery & history loading (`~/.dsh/sessions/**/session.v4.jsonl.zstd`).
- **Bridge & Mobile**: Removed redundant `Gemini` CLI provider (unified under Antigravity).
- **Mobile (UI)**: Fixed `ReleaseUpdateDialog` forcing a 260dp scrollbox when release notes fit naturally on screen.

## [v0.10.40] - 2026-12-04
- **License & Docs**: Added `LICENSE` (Apache-2.0) and switched English `README.md` relay install instructions to direct official GitHub URLs.
- **Mobile & Desktop i18n**: Completed end-to-end English localization across onboarding, QR scanner, host pairing, new session sheet, model/effort picker, artifact viewer, E2EE error messages, and desktop console `i18n.js`.
- **Mobile (Sync & Updater)**: English locales default to direct official GitHub updates (bypassing CN mirrors); `ChatScreen` immediately reconnects SSE, refreshes pending approvals, and syncs messages on `AppLifecycleState.resumed`.

## [v0.10.39] - 2026-12-04
- **Bridge (Terminal)**: Added cross-platform process-tree cancellation (`taskkill /T /F` on Windows, `Setpgid` + `Kill(-pid, SIGKILL)` on Unix) and `WaitDelay` pipe protection so `Ctrl+C` cleanly stops nested child processes and reports exit code `130`.
- **Docs**: Refreshed `README.md`, `README.zh-CN.md`, and `ROADMAP.md` to reflect all `v0.10.x` capabilities and the MeshDesk 2.0 local automation roadmap.

## [v0.10.38] - 2026-12-04
- **Mobile**: Separated projects by agent application (`App → Project → Session`) in `All + Projects` view so same-named repositories under Antigravity / Codex / DeepSeek / Gemini / Claude never mix.
- **Mobile**: Auto-preselect agent provider when creating a session inside an app section; default chat switcher drawer to the current session's provider.
- **CI/Release**: Added strict version matching for `release-notes.json` in `.github/workflows/ci.yml` so releases never reuse stale release notes.

## [v0.10.37] - 2026-12-04
- **Mobile**: Restored top horizontal provider filter bar (`All · Antigravity · Codex · Gemini · DeepSeek · Claude`) with online indicators and session counts in workspace and chat switcher drawer.

## [v0.10.36] - 2026-12-03
- **Bridge**: Fixed Codex & Claude session discovery across Windows Directory Junctions via recursive `os.ReadDir`.
- **CI**: Made `macos-desktop-build` non-blocking so macOS runner queue outages do not block Android/Windows/Linux releases.

## [v0.10.35] - 2026-12-03
- **Bridge & Mobile**: Added unified **Terminal** tab supporting Bridge E2EE streaming shell (`POST /api/v1/terminal/exec` & `/cancel`) and AES-256-GCM encrypted standard SSH (`dartssh2`), plus 1-tap project terminal shortcut in chat.

## [v0.10.33 - v0.10.34] - 2026-12-03
- **Mobile**: Streamlined `Me` / Settings screen into 3 clean groups (`AI & Workflow`, `Appearance`, `System`) and moved Cloud Relay management out of the bottom dock.

## [v0.10.32] - 2026-12-03
- **Mobile (Android)**: Fixed TTS preview & voice playback (`TTS_SERVICE` manifest query visibility, init deadlock fix, `AudioAttributes`, media volume warning, and 1-tap system TTS settings shortcut).

## [v0.10.26 - v0.10.31] - 2026-12-03
- **Mobile & Bridge**: Shipped E2EE Git Diff review & discard, global SSE event bus, cross-device HITL high-risk approval cards, custom prompt templates, E2EE Bridge diagnostics viewer, and atomic run/queue hardening.
