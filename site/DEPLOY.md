# `meshdeskai.com` 5 分钟部署指南

`site/` 是零构建、零外部字体/CDN 依赖的纯静态站点，可直接部署到 **Cloudflare Pages**（全球免费 + 自动 HTTPS）或任意 Nginx/Caddy 服务器。

---

## 第一步：把域名 DNS 托管到 Cloudflare（推荐，免备案）

1. 登录 [Cloudflare Dashboard](https://dash.cloudflare.com) → **Add a site** → 输入 `meshdeskai.com` → 选择 **Free 计划**。
2. Cloudflare 会给出 2 条 NS 记录（形如 `xxx.ns.cloudflare.com`）。
3. 打开 **阿里云域名控制台** → 找到 `meshdeskai.com` → **DNS 修改** → 替换为 Cloudflare 给的 2 条 NS 记录（约 5~15 分钟生效）。

> 如果你计划后续给 `meshdeskai.com` 做中国大陆 ICP 备案，DNS 可先留在阿里云解析，把 `site/` 上传到你的服务器用 Caddy/Nginx 托管即可。

---

## 第二步：免费部署官网到 `https://meshdeskai.com`（Cloudflare Pages）

1. Cloudflare Dashboard → **Workers & Pages** → **Create** → **Pages** → **Connect to Git**。
2. 选择仓库 `fjl-gj/meshdesk`：
   - **Production branch**：`main`（或测试期先选 `develop`）
   - **Build command**：留空（无需编译）
   - **Build output directory**：`site`
3. 部署成功后，进入该项目 **Custom domains** → 添加 `meshdeskai.com` 和 `www.meshdeskai.com`（自动签发 HTTPS 证书）。
4. 之后每次推送更新 `site/` 目录，官网都会自动零停机更新。

---

## 第三步：部署专属下载加速 `https://dl.meshdeskai.com`（防滥用白名单 Worker）

1. Cloudflare Dashboard → **Workers & Pages** → **Create** → **Create Worker**（命名如 `meshdesk-dl`）。
2. 将本目录下的 [`dl-worker.js`](./dl-worker.js) 完整粘贴替换默认代码 → **Deploy**。
3. 进入该 Worker 的 **Settings → Domains & Routes** → **Add Custom Domain** → 填入 `dl.meshdeskai.com`。
4. 浏览器访问 `https://dl.meshdeskai.com/health`，看到 `{"ok":true,"service":"meshdesk-dl",...}` 即成功！
   - 官网 `app.js` 会自动探测到 `dl.meshdeskai.com/health` 在线，**自动将所有「国内加速直下」链接切换到你自己的域名**；
   - 仅放行 `fjl-gj/meshdesk` 仓库的 Release 与 Raw 资源，外部请求一律返回 `403`，不会被白嫖刷额度。

---

## 第四步：给云端中继绑定 `https://relay.meshdeskai.com`（告别裸 IP）

1. 在 Cloudflare DNS 添加一条 `A` 记录：`relay` → 指向你的中继 VPS IP（**重要：Proxy status 选「仅 DNS / 灰色云朵」**，避免 Cloudflare 代理拦截长时间 SSE/WebSocket 隧道）。
2. 在你的 Ubuntu VPS 上用 Caddy 一键自动签发 Let's Encrypt HTTPS 证书反代本机 `meshdesk-relay`（假设本机运行在 `127.0.0.1:9443`）：

```caddyfile
relay.meshdeskai.com {
    reverse_proxy 127.0.0.1:9443 {
        flush_interval -1
    }
}
```

3. 生效后即可在 MeshDesk 桌面端与 APK 中直接填写 `https://relay.meshdeskai.com`。
