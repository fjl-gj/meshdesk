# MeshDesk

开源、零信任、端到端加密（E2EE）的**多智能体与远程开发工作台移动中控台**。  
通过手机端 App 统一管理多台电脑上的 **Antigravity (`agy`)**、**ChatGPT / Codex (`codex`)**、**Claude Code (`claude`)**，以及后续可扩展的远程 Shell / `dsh` 节点。

## 架构概览（三端解耦 Monorepo）

1. **`apps/mobile/` — MeshDesk Android 客户端（Flutter）**
   - 包名 `com.meshdesk.app`，Material 3 黑曜石暗色优先 + 陶瓷浅色双主题
   - 按官方项目目录分组浏览会话、模型展示与实时切换、Markdown 聊天与产物预览/下载
   - X25519 + HKDF-SHA256 + AES-256-GCM 端到端加密通信，内置 GitHub Releases 在线升级
2. **`services/bridge/` — MeshDesk Bridge（Go 单二进制）**
   - 跨平台运行于 Windows / macOS / Linux，零 CGO 依赖
   - 自动发现本机 Antigravity 与 Codex 真实历史会话及可用模型列表
   - 内置仅限本机 `127.0.0.1:7890/ui` 访问的 Web 控制台（智能体管理 / 连接管理维护 / 扫码配对 / 一键在线更新）
   - `--allow-dir` 目录白名单围栏与一次性 120 秒 `meshdesk-pair://` 配对码
3. **`services/relay/` — MeshDesk Zero-Knowledge Relay（Go 单二进制）**
   - 单端口零知识哑管道（`HTTP Upgrade: meshdesk-relay` + `yamux` 多路复用 + SSE 零缓冲透传）
   - 仅透传 E2EE 密文，服务器不保存任何会话密钥，4G/5G 外网直连不占用手机 VPN 槽位

## 快速开始

- **电脑端启动 Bridge（Windows）**：
  ```powershell
  .\scripts\start-bridge.ps1 -AllowDir "E:\apps\your-project"
  ```
- **云服务器一键部署 Relay（Ubuntu）**：
  ```bash
  sudo GH_PROXY="https://gh-proxy.org/" bash install-relay-ubuntu.sh 9443 <YOUR_SECRET>
  ```
- **一键本地全量构建**：
  ```powershell
  .\scripts\build-all.ps1
  ```

详细说明参见：
- [services/bridge/README.md](services/bridge/README.md)
- [services/relay/README.md](services/relay/README.md)
- [apps/mobile/README.md](apps/mobile/README.md)
- [ROADMAP.md](ROADMAP.md)
