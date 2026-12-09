# MeshDesk AI 全局质量保障与测试手册（QA Test Plan）

本文档定义 **MeshDesk AI** 跨端体系（桌面端 Bridge、Android APK、Web Mobile / PWA Beta、官方多节点云中继、Admin 管理台）的分层测试策略、用例清单与发布签收基线。

---

## 一、测试分层与成本控制策略

为兼顾回归效率与云资源零闲置计费，将测试分为三层：

| 层级 | 名称 | 覆盖范围 | 触发时机 | 费用 / 资源 |
| :--- | :--- | :--- | :--- | :--- |
| **L1** | 本地零费用自动化回归 | Relay 单测、Bridge 单测（含 Go↔JS E2EE 互操作）、Admin 安全单测 | 每次代码提交 / PR 前 | 本地 Go 运行，零云费用 |
| **L2** | 跨端与实机联动测试 | 无影云电脑桌面端（6 智能体安装/对话）、DuoPlus 云手机 Android APK 实机、APK × Web 双向同步 | 大版本发布前集中开机一次验完即关机 | 仅按需短时开启云资源，测完即关 |
| **L3** | 安全与生产只读冒烟 | 线上 HTTPS / CSP / 健康探活、`SEC-01`~`SEC-07` 基线审计、临时 UID 吊销复核 | 每次上线部署后 | 只读探活 + 临时节点测后即毁 |

---

## 二、一键运行 L1 + L3 自动化冒烟脚本

项目内置零破坏性冒烟脚本 `scripts/qa-smoke.ps1`，可在 Windows PowerShell 中直接运行：

```powershell
# 仅运行 L1 本地 Go 单元测试（Relay + Bridge + Admin）
powershell -ExecutionPolicy Bypass -File .\scripts\qa-smoke.ps1

# 运行 L1 本地单测 + L3 生产环境只读探活（HTTPS / 健康检查 / CSP）
powershell -ExecutionPolicy Bypass -File .\scripts\qa-smoke.ps1 -Online
```

### 脚本检查项说明
1. **Relay Go Unit Tests (`services/relay`)**：CORS 隔离、Auth 限流（`SEC-04`）、反伪造客户端 IP（`SEC-01`）、吊销列表热加载、Token 签发与校验。
2. **Bridge Go Unit Tests (`services/bridge`)**：包含 `TestWebPWAInterop`（Go 服务端与 Web 端 `X25519 + HKDF + AES-256-GCM` 密文/MAC 互操作验收）。
3. **Admin Go Unit Tests (`meshdesk-site/admin`，若存在)**：登录认证、TOTP 2FA、吊销与安全响应头/CSRF 校验。
4. **线上只读探活（`-Online`）**：
   - `https://meshdeskai.com/` → `HTTP 200`
   - `https://app.meshdeskai.com/` → `HTTP 200` + `Content-Security-Policy`
   - `https://relay.meshdeskai.com/_relay/health` → `HTTP 200` + `"status":"ok"` + `"version"`
   - `https://admin.meshdeskai.com/api/overview` → `HTTP 401` + `Content-Security-Policy`

---

## 三、核心模块测试用例矩阵

### 模块 1：桌面端 Bridge 与 6 智能体管理（Windows `v0.12.23+`）

| 编号 | 场景 | 前置条件 | 操作步骤 | 预期结果 | 最近基线 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **M1-01** | CLI / 桌面端一键安装 | 本机缺失目标智能体或运行依赖 | 在「智能体」页点击一键安装按钮 | 自动检测环境并完成安装，实时刷新 PATH，状态变为「已就绪」 | 已验 (v0.12.23) |
| **M1-02** | 一键执行登录终端 | 已安装 `dsh` / `workbuddy` / `claude` | 点击对应卡片绿色 `● CLI版` 登录按钮 | 自动弹出终端并注入对应登录命令，免手动拼接 `--profile` | 已验 (v0.12.23) |
| **M1-03** | DeepSeek Web 免 Key 继承 | `dsh` 已完成网页登录 | 在 Bridge 发起 DeepSeek 多轮对话 | 自动继承 Web 登录态与 ACP 配置（`cordis.patch.yml`），无需 API Key | 已验 (v0.12.23) |
| **M1-04** | 工作区白名单与 120s 配对码 | Bridge 启动并绑定项目目录 | 刷新配对二维码并等待超时 | 仅授权目录可访问；二维码 120 秒一次性有效，过期自动拒绝重用 | 已验 |
| **M1-05** | 中继连通与断线重连 | 填入 `relay.meshdeskai.com` 与有效 `mdk1.*` | 断网再恢复或切换节点后观察日志 | 主动发起 Yamux 出站隧道，自动重连注册，Admin 在线节点实时恢复 | 已验 (v0.10.9) |

### 模块 2：Android APK 原生体验（`com.meshdesk.app` `v0.12.10+`）

| 编号 | 场景 | 前置条件 | 操作步骤 | 预期结果 | 最近基线 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **M2-01** | 扫码与 URI 配对 | Bridge 已生成 120s 有效配对码 | 在「主机」页扫码或输入配对链接 | 1 秒内完成 X25519 密钥交换，状态显示 `在线` 与 RTT 延迟 | 已验 (wGO29) |
| **M2-02** | 会话列表与跨智能体派活 | 已配对在线主机 | 创建会话并分别调用 OpenCode / WorkBuddy / DeepSeek 发送指令 | 流式输出完整，`<synthetic>` 内部标记已过滤 | 已验 (wGO29) |
| **M2-03** | 离线语音与 5G 预览 | 手机在 5G 网络下，PC 起本地服务 | 语音转文字派活并打开 localhost 预览 | 经中继全密文透传，无需 PC 暴露公网端口 | 已验 |

### 模块 3：Web Mobile / PWA Beta（`https://app.meshdeskai.com/`）

| 编号 | 场景 | 前置条件 | 操作步骤 | 预期结果 | 最近基线 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **M3-01** | 1:1 视觉与交互对齐 | `390×844` 移动视口 / Safari PWA | 检查 `主机` 空态卡片、底部 2-piece Dock、深浅主题、`项目/最近` 切换 | 无横向溢出，按钮不折行，控制台 0 报错、0 CSP 拦截 | 已验 (v4) |
| **M3-02** | 多主机隔离（防串线/串台） | 同时配对 Host-A 与 Host-B | 快速切换主机并在终端分别执行隔离命令，观察会话与 `termLogs[hostId]` | `hostEpoch` 与 `AbortController` 拦截陈旧响应，会话/终端缓存完全隔离 | 已验 |
| **M3-03** | 节点离线与错误 CORS | Host-B 断开 Relay，Host-A 保持在线 | 在 Web 点击「测速」或访问 Host-B 接口 | 返回单个 `Access-Control-Allow-Origin: *`，UI 显示 `离线 · Relay`，0 控制台跨域报错 | 已验 |
| **M3-04** | iOS Safari 后台恢复同步 | iPhone 已添加到主屏幕（Pending 真机众测） | 切到后台 1 分钟后再切回前台 | `visibilitychange` 触发状态重同步，会话与在线态自动恢复 | 阶段 2 真机重点 |

### 模块 4：APK × Web 跨端并发与双向实时同步

| 编号 | 场景 | 前置条件 | 操作步骤 | 预期结果 | 最近基线 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **M4-01** | 异端独立密钥并发 | 同一 Bridge 同时配对 APK 与 Web | 使用独立配对码分别配对，并行发送请求并检验 `/api/v1/events` SSE | 两端拥有独立密钥对；跨密钥请求返回 `401`；并发请求 0 Nonce 冲突 | 已验 |
| **M4-02** | 双向实时会话同步 | APK 与 Web 同时在线连接同一主机 | Web 创建会话 A 后观察 APK；APK 创建会话 B 后观察 Web | 双方无需手动重启，通过加密 SSE 实时看到对方新建会话 | 已验 (wGO29) |

### 模块 5：官方双节点云中继与 Admin 管理台

| 编号 | 场景 | 前置条件 | 操作步骤 | 预期结果 | 最近基线 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **M5-01** | 双节点版本与健康对齐 | HK 与 CN 节点运行 `meshdesk-relay` | 检查 `/_relay/health` 与 `managedAuthEnabled` | 双节点均为 `v0.10.9`，`ExecStart` 无明文 `--secret`（`SEC-02`） | 已验 |
| **M5-02** | Admin 后台凭证签发与吊销 | 登录 `admin.meshdeskai.com`（支持 TOTP 2FA） | 签发测试 `mdk1.*` 凭证并加入吊销列表 | `/r/` 请求即时返回 `403`（单 CORS），HK/CN 双节点吊销同步生效 | 已验 |

### 模块 6：安全基线回归清单（`SEC-01` ~ `SEC-07`）

参考 [SECURITY_AUDIT_REPORT.md](./SECURITY_AUDIT_REPORT.md)：

1. **`SEC-01` IP 反伪造**：Relay 与 Admin 仅采信来自 loopback 反代的 `X-Real-IP` / 最右 `X-Forwarded-For`；Bridge 仅当 `Host == bridge.local` 时采信隧道头。
2. **`SEC-02` 密钥与环境变量权限**：`MESHDESK_RELAY_SECRET` 等敏感变量存放于 `0600` 环境文件，`ps -eo args` 不可见。
3. **`SEC-03` 严格 CSP 与协议白名单**：`app.meshdeskai.com` 与 `admin.meshdeskai.com` 下发 `Content-Security-Policy`；`markdown.js` 通过 `safeHttpUrl()` 拦截 `javascript:`/`data:` 等非 HTTP(S) 链接。
4. **`SEC-04` 登录与认证防爆破**：Relay `/_relay/*` 与 Admin 登录入口具备 IP 限流。
5. **`SEC-05` CSRF 与 SSRF 防护**：Admin 非 GET `/api/*` 强制校验 `Sec-Fetch-Site` 与 `Origin`，中继 URL 强制校验 `http`/`https`。
6. **`SEC-06` 请求头上限**：Relay 与 Admin 配置 `MaxHeaderBytes: 64 << 10`。
7. **`SEC-07` 浏览器私钥持久化演进（长期优化项）**：当前 PWA Beta 遵循 `0` 服务端存储；后续可评估将本地密钥升级为 IndexedDB 非导出 `CryptoKey`。

---

## 四、发布前签收与测试后清理检查表

- [ ] 运行 `scripts/qa-smoke.ps1 -Online` 全部通过（exit code `0`）。
- [ ] 官网下载、文档、Beta 入口访问返回 `HTTP 200` 且移动端无横向溢出。
- [ ] 所有临时测试 UID 已追加至中继吊销列表（`/etc/meshdesk-relay.revoked`），`onlineNodes` 回归预期。
- [ ] 无影云电脑与 DuoPlus 云手机已确认完全关机（`status: 2, stopped`），无临时脚本或明文凭证残留。
