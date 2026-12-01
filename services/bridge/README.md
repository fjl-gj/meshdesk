# Antigravity Multi-Provider E2EE Bridge (Go v0.3.0)

零知识端到端加密（E2EE）多智能体远程控制守护进程，将本地 AI 编程智能体统一封装为加密 **HTTP + SSE 流式服务**。

## 安全底座特性

- **端到端加密（E2EE）**：X25519 密钥协商 + HKDF-SHA256 + AES-256-GCM（请求体、响应体及每条 SSE 帧全程密文，中转节点零明文可见）
- **一次性配对码**：`agy-pair://` 链接 120 秒过期、配对成功立即作废，彻底废除静态明文长期 Token
- **防重放与防爆破**：所有请求强制携带 `X-Agy-Ts` + `X-Agy-Nonce` + `X-Agy-Sig` 签名；单 IP 连续失败 5 次自动封禁 5 分钟
- **目录白名单 & 沙箱**：严格校验 `--allow-dir` 白名单（防路径穿越），Codex 默认 `--sandbox workspace-write`，Antigravity 默认 `--sandbox`

## 内置 Provider

- **Antigravity**：`agy -p --output-format stream-json --sandbox [--conversation <id>]`
- **ChatGPT / Codex**：`codex exec --json --skip-git-repo-check --sandbox workspace-write` / `resume`
- **Claude Code**：`claude -p --output-format stream-json --verbose [--resume <id>]`

## 常用命令

```powershell
# 启动（仅放行指定项目目录）
.\dist\agy-bridge.exe --port 7890 --allow-dir "E:\apps\project-a,E:\apps\project-b"

# 配合公网 HTTPS 隧道启动（手机 4G/5G 跨网直连，全程 E2EE 密文）
.\dist\agy-bridge.exe --port 7890 --allow-dir "E:\apps\project-a" --public-url https://your-tunnel.example.com

# 查看已绑定手机 / 一键吊销丢失手机授权
.\dist\agy-bridge.exe --list-devices
.\dist\agy-bridge.exe --revoke mob_xxxxxxxx
```
