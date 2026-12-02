# MeshDesk Bridge (Go)

运行在开发机（Windows / macOS / Linux）上的轻量级端到端加密（E2EE）守护进程，负责：

- 统一封装本机 **Antigravity (`agy`)**、**ChatGPT / Codex (`codex`)**、**Claude Code (`claude`)** 及未来 `dsh` / 远程终端 Provider
- 自动发现本机历史会话与模型列表（异步刷新 + `~/.meshdesk/agy_models_cache.json` 缓存）
- 提供仅限 `127.0.0.1:7890/ui` 访问的本地 Web 控制台（二维码配对、设备吊销、目录白名单、在线更新）
- 通过 `--relay` 反向连接零知识中继，无公网 IP 也能在外网 4G/5G 毫秒级安全直连

## 快速运行

```powershell
# 编译
go build -ldflags="-s -w" -o ../../dist/meshdesk-bridge.exe .

# 局域网启动
..\..\dist\meshdesk-bridge.exe --allow-dir "E:\apps\your-project"

# 连接云端零知识 Relay 启动
..\..\dist\meshdesk-bridge.exe --allow-dir "E:\apps\your-project" --relay "http://<RELAY_IP>:9443" --relay-secret "<SECRET>" --node "my-pc"

# 命令行在线更新
..\..\dist\meshdesk-bridge.exe --update --gh-proxy "https://gh-proxy.org/"
```
