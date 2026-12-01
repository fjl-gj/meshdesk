# Antigravity Remote App

端到端加密（E2EE）的多智能体远程移动控制台：**一套纯原生 Flutter 客户端 + Go 单文件电脑端 Bridge + 零知识 Go 哑中继**，让你随时用手机 4G/5G 毫秒级安全操控电脑上的 **Antigravity (`agy`)、ChatGPT / Codex、Claude Code**。

```text
手机 Flutter 原生 App (apps/mobile)
        │  应用层 E2EE (X25519 + HKDF-SHA256 + AES-256-GCM + 防重放签名)
        ▼
零知识单端口哑中继 (services/relay, 可部署在任意 Ubuntu VPS 任意端口)
        ▲  单条出站 yamux 多路复用长连接（断线自动重连，电脑无需公网 IP）
        │
电脑端 Multi-Provider Bridge (services/bridge, 单文件 Go 守护进程)
        ├── Antigravity CLI  (agy -p --output-format stream-json --sandbox)
        ├── ChatGPT / Codex  (codex exec --json --sandbox workspace-write / resume)
        └── Claude Code      (claude -p --output-format stream-json / --resume)
```

## 核心特性

- **零知识端到端加密（E2EE）**：所有请求体、响应体及每一条 SSE 流式输出均由 X25519 + AES-256-GCM 端到端加密，中转节点仅转发密文，无法查看任何代码或对话。
- **一次性配对与设备吊销**：`agy-pair://` 配对链接 120 秒过期、用完即废；支持 `--list-devices` 与 `--revoke <deviceId>` 一键踢出丢失设备。
- **最小权限护栏**：强制 `--allow-dir` 工作区目录白名单防路径穿越，内置 IP 防爆破限流，默认开启 Agent 沙箱保护。
- **多智能体统一原生体验**：摆脱慢网页与登录墙，在手机端一套深空暗黑 / 陶瓷浅色原生界面统一管理多个 Provider 会话与实时流式输出（同时兼容 Antigravity 官方远程控制链接）。

## 目录结构

- `apps/mobile/`：Flutter Android 客户端（Material 3 双主题、扫码、E2EE 握手、多 Provider 会话与 SSE 流式聊天）
- `services/bridge/`：电脑端 Go Multi-Provider Bridge（纯标准库加密 + `yamux` 反向中继客户端）
- `services/relay/`：服务器端 Go 零知识哑中继（单端口自定义、不存密钥、不落盘）
- `scripts/`：一键构建、Ubuntu 一键部署、Windows 一键启动脚本

## 快速开始（一键脚本）

### 1. 一键编译三端成品（生成到 `dist/`）
```powershell
.\scripts\build-all.ps1
```

### 2. Ubuntu 服务器一行命令一键部署零知识中继（以端口 `19443` 为例）
在云服务器防火墙放行 TCP `19443` 后，直接执行：
```bash
curl -fsSL https://raw.githubusercontent.com/fjl-gj/antigravity-remote-app/main/scripts/install-relay-ubuntu.sh | sudo bash -s 19443
```
脚本会自动识别 `amd64/arm64` 架构、从 GitHub Releases 拉取二进制（本地执行也支持源码编译）、自动生成强随机口令、配置 `systemd` 开机自启，并打印电脑端一键连接命令。

### GitHub Actions CI & 自动发版
- 每次推送到 `main` 或发起 PR 会自动运行 Go 单元测试、Flutter 静态分析与测试，并构建产物预览。
- 推送 `v*` 标签（例如 `git tag v0.3.1 && git push --tags`）会自动编译发布：
  - **Bridge**：Linux (`amd64`/`arm64`)、macOS (`amd64`/`arm64`)、Windows (`amd64`)
  - **Relay**：Linux (`amd64`/`arm64`)
  - **Mobile**：Android (`arm64-v8a` Release APK)

### 3. Windows 电脑一键启动 Bridge（记住配置，下次直接运行）
```powershell
.\scripts\start-bridge.ps1 -Relay "http://<你的服务器IP>:19443" -Secret "<上一步生成的口令>" -AllowDir "E:\apps\your-project"
```

### 4. 手机安装并安全配对
安装 `dist/antigravity-remote-arm64.apk`，将电脑终端打印的 `agy-pair://...` 一次性安全链接粘贴进 App「添加远程主机」并点击 **「安全配对并保存」** 即可开始流式对话。
