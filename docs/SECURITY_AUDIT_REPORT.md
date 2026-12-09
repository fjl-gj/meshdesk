# MeshDesk AI 安全审计与加固报告

- **审计日期**：2026-12-09
- **审计范围**：`services/relay`、`services/bridge`、`apps/web`（`app.meshdeskai.com`）、`meshdesk-site/admin`（`admin.meshdeskai.com`）及线上 Nginx / systemd 部署配置
- **总体结论**：核心 X25519 + HKDF-SHA256 + AES-256-GCM 端到端加密架构与本地控制面隔离设计严谨，**未发现 Critical 级漏洞**；审计共定位并现场修复 **6 项**可落地安全隐患（`SEC-01` ~ `SEC-06`），另有 **1 项**低危架构演进建议（`SEC-07`）。

---

## 一、发现与修复明细

### `SEC-01` [High] 限流与防爆破客户端 IP 可通过伪造代理头绕过（已修复）
- **影响**：攻击者可在每次请求伪造不同的 `X-Forwarded-For` 或 `CF-Connecting-IP` 请求头，从而绕过中继限流、管理台登录爆破锁定以及 Bridge 鉴权失败 IP 封禁。
- **涉及位置**：
  - `services/relay/ratelimit.go`（`relayClientIP`）
  - `services/relay/hub.go`（`newNodeConn` `Rewrite`）
  - `services/bridge/internal/server/server.go`（`clientIP`）
  - `meshdesk-site/admin/handlers.go`（`clientIP`）
- **修复措施**：
  1. 中继与管理台在直连回环 Nginx 反代下，不再信任客户端可任意注入的 `CF-Connecting-IP` 与 `X-Forwarded-For` 最左段；改为优先信任 Nginx 覆写的 `X-Real-IP`，其次取 `X-Forwarded-For` **最右端（最后一跳）** 合法 IP。
  2. 中继向 Bridge 转发时由 `Rewrite` 强制用 `relayClientIP` 覆写 `X-Real-IP` / `X-Forwarded-For`；Bridge 仅在经由 Yamux 中继入站（`Host == bridge.local`）时读取可信代理头，局域网直连一律使用 `r.RemoteAddr`。
- **验证**：新增 `TestRelayClientIPAntiSpoof`（`services/relay/ratelimit_test.go`）与 `TestAdminSecurityHardening`（`admin/admin_test.go`）全部通过。

### `SEC-02` [High] 广东中继节点命令行参数暴露管理密钥（已修复）
- **影响**：同机低权限进程可通过 `ps` / `/proc/<pid>/cmdline` 读取 `--secret` 明文参数。
- **涉及位置**：广东节点 `/etc/systemd/system/meshdesk-relay.service`。
- **修复措施**：已移除 `ExecStart` 中的 `--secret` 参数，将新生成的随机密钥写入权限为 `0600` 的 `/etc/meshdesk-relay.env` 并通过 `EnvironmentFile` 加载，重启后通过 `ps -eo args` 验证进程命令行已无密钥出现。

### `SEC-03` [Medium] `app.meshdeskai.com` 与 `admin.meshdeskai.com` 缺少 CSP 响应头（已修复）
- **影响**：Web PWA 将 E2EE 会话密钥保存于浏览器存储，管理台承接公网管理会话；缺少 CSP 会扩大潜在 XSS 利用面。
- **涉及位置**：`/etc/nginx/conf.d/app.meshdeskai.com.conf`、`meshdesk-site/admin/handlers.go`（`withSecurityHeaders`）。
- **修复措施**：
  - 为 `https://app.meshdeskai.com/` 与 `https://admin.meshdeskai.com/` 部署严格 `Content-Security-Policy`（`script-src 'self'`、`frame-ancestors 'none'`、`object-src 'none'`、`base-uri 'self'`，禁止内联脚本与 `unsafe-eval`）。
- **验证**：`curl -sSI` 验证响应头已生效，实机 `390×844` 浏览器加载 `app.meshdeskai.com` 验证 `0` CSP 拦截与 `0` 控制台报错。

### `SEC-04` [Medium] Web PWA Markdown 外链协议与特殊字符校验加固（已修复）
- **影响**：纵深防御 AI 输出中可能携带的异常构造 Markdown 链接。
- **涉及位置**：`apps/web/js/markdown.js`（`safeHttpUrl`、`renderInline`）。
- **修复措施**：引入 `safeHttpUrl()` 对 Markdown 链接还原实体后进行 `new URL()` 严格解析，仅放行 `http:` 与 `https:` 协议并拒绝引号、空白与控制字符；前端静态资源版本号与 Service Worker 缓存同步升级至 `v4`。

### `SEC-05` [Medium] 管理台显式 CSRF 同源校验与中继 URL 协议校验（已修复）
- **影响**：防止恶意跨站表单/请求尝试及非 `http/https` 协议（如 `file://`）录入节点探测地址。
- **涉及位置**：`meshdesk-site/admin/handlers.go`（`checkSameOriginCSRF`）、`meshdesk-site/admin/handlers_relays.go`（`validHTTPURL`）。
- **修复措施**：
  1. 在既有 `HttpOnly` + `Secure` + `SameSite=Strict` Cookie 基础上，对所有变更态 `/api/*` 请求强制校验 `Sec-Fetch-Site` 与 `Origin` 同源性，跨站请求直接返回 `403`。
  2. 对节点 `publicUrl` 与 `probeUrl` 强制校验证明为合法 `http://` 或 `https://` URL，非法协议返回 `400`。
- **验证**：`TestAdminSecurityHardening` 验证跨站 `POST /api/tokens` 返回 `403`、非法 `file://` 地址返回 `400`。

### `SEC-06` [Low] Go `http.Server` 请求头大小上限（已修复）
- **涉及位置**：`services/relay/main.go`、`meshdesk-site/admin/main.go`。
- **修复措施**：显式配置 `MaxHeaderBytes: 64 << 10`（64 KB），防止超大 HTTP Header 占用过多内存。

### `SEC-07` [Low / 架构建议] 浏览器端密钥存储演进（备忘，暂不阻塞 Beta）
- **涉及位置**：`apps/web/js/store.js`。
- **说明**：当前 PWA 将派生后的 Base64 `sharedKey` 存入浏览器 `localStorage`，符合标准纯静态 PWA 方案；后续若需进一步提升终端本地抗 XSS 萃取能力，可将 AES-GCM 密钥升级为 WebCrypto 不可导出 `CryptoKey`（`extractable: false`）并持久化到 IndexedDB。
- **个人环境提醒**：如 `https://admin.meshdeskai.com/` 已完成初始化并绑定 2FA，请手动删除桌面临时文件 `C:\Users\ChrisFang\Desktop\meshdesk-admin-setup.txt`。

---

## 二、已核验通过的核心安全基线
1. **端到端加密**：X25519 + HKDF-SHA256 + AES-256-GCM + AAD 绑定 + V2 HMAC 请求签名。
2. **重放与爆破防护**：一次性配对码用后即焚、60 秒时间窗 + 90 秒 Nonce 去重、Bridge 5 次/5 分钟锁定、中继 IP 限流。
3. **控制面与零知识隔离**：Bridge `/ui` 与 `/local/*` 强制回环 + 进程随机 `X-MeshDesk-Local-Token` + 0 CORS；中继 `/_relay/*` 0 CORS；`admin` 强制 `bcrypt(12)` + TOTP 2FA。
4. **本地操作安全面**：Preview 代理封禁 17 个高危端口、图片上传白名单 + 8 MB 上限、安装包强制 SHA-512 校验。
