# MeshDesk Bridge (Go)

运行在开发机（Windows / macOS / Linux）上的单二进制 E2EE 守护进程（零 CGO 依赖）。

## 核心能力

- **多智能体统一接入**：自动探测并纳管本机 Antigravity (`agy`)、ChatGPT / Codex (`codex`)、Claude Code (`claude`)，异步缓存可用模型列表（`~/.meshdesk/agy_models_cache.json`）
- **本地极简 Web 控制台（`http://127.0.0.1:7890/ui`，仅限回环访问）**：
  - **智能体**：查看各智能体在线状态、版本、本地会话数、模型数，以及管理 `--allow-dir` 允许目录白名单
  - **设备连接**：一键切换「云端中继」/「局域网」双模配对二维码（自动跳过 Clash/代理 `198.18.x.x` 虚拟网卡）、管理与吊销已绑定手机、在线更新本机 Bridge
  - **云端中继**：多中继持久化池（`~/.meshdesk/relays.json`）、批量测速、保存前精准故障诊断、热切换中继与逐台远程升级 Relay
- **E2EE 中继同步**：向已配对手机提供加密接口 `GET /api/v1/relays`

## 会话来源与旧客户端兼容

- 新建可携带 `originForm`，取值为 `cli` 或 `desktop`。留空时按智能体设置选择。已绑定的会话保持原有来源。
- 以接口返回的完整 `id` 访问会话、工件与队列。Codex 共享原生历史的入口共用执行锁。Antigravity 的独立历史按数据根区分。旧 `agy_` 入口有多个候选时返回 409，用户需重新选择。不要拼接原生 ID 来猜测目标。
- `projectOrder` 和 `threadOrder` 仅用于显示。字段缺失时按活动时间排序，0 是有效排名。Bridge 只读本机侧栏，读取失败时保留上一次成功的顺序。
- 停止任务要携带当前 `runId`。撤回排队消息和立即发送队首分别使用 `DELETE …/queue?qid=…` 与 `POST …/queue/flush?qid=…`。缺少目标或任务已变时，先刷新再操作。批量撤回仅遍历点击时可移除的项。旧客户端若收到 409，应更新客户端或改用 Studio 逐项处理。

## 常用命令

```powershell
# 编译 Windows 可执行文件
go build -ldflags="-s -w" -o ../../dist/meshdesk-bridge.exe .

# 一键启动（自动读取/记住 ~/.meshdesk/launch.json 与 relays.json）
..\..\scripts\start-bridge.ps1 -AllowDir "E:\apps\your-project"

# 命令行查看或吊销已配对手机
..\..\dist\meshdesk-bridge.exe --list-devices
..\..\dist\meshdesk-bridge.exe --revoke <DEVICE_ID>

# 命令行在线更新
..\..\dist\meshdesk-bridge.exe --update --gh-proxy "https://gh-proxy.org/"
```
