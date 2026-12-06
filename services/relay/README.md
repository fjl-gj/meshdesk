# MeshDesk Zero-Knowledge Relay (Go)

极简、无状态、单端口的零知识（Zero-Knowledge）密文转发中继。服务器只校验通道口令 `X-Relay-Secret` 并透传 E2EE 密文流，不保存任何用户私钥或会话内容。

## 接口概览

- `GET /_relay/health`：返回在线状态、版本 `version`、运行时长 `uptimeSec` 与在线节点数
- `GET /_relay/nodes`（需 `X-Relay-Secret`）：返回所有当前在线挂载的电脑节点 ID 与上线时间
- `POST /_relay/update`（需 `X-Relay-Secret`）：从 GitHub Releases 下载最新版本，校验 `release-manifest.json` 的 SHA-256 并备份 `.bak` 后覆盖重启；高安全环境可通过环境变量 `RELAY_DISABLE_UPDATE=1` 或启动参数 `-disable-update` 彻底关闭该接口
- `POST /_bridge/connect`：接受 Bridge 的 `Upgrade: meshdesk-relay` 反向 `yamux` 隧道连接
- `/r/{nodeId}/*`：零缓冲透明转发手机端 E2EE 请求与 SSE 流

## Ubuntu 一键安装 / 升级

```bash
curl -fSL "https://gh-proxy.org/https://github.com/fjl-gj/meshdesk/releases/latest/download/install-relay-ubuntu.sh" -o /tmp/install-relay-ubuntu.sh
sudo GH_PROXY="https://gh-proxy.org/" FORCE_UPDATE=1 bash /tmp/install-relay-ubuntu.sh 9443 <YOUR_STRONG_SECRET>
```

> 若服务器上曾运行过旧版 `agy-relay`，安装脚本会自动停止并禁用旧服务释放端口，注册并启动 `meshdesk-relay.service`。
> 查看状态：`sudo systemctl status meshdesk-relay` ｜ 查看日志：`sudo journalctl -u meshdesk-relay -f`


## 官方托管模式（无状态多租户 `mdk1.*` 凭证）

启动 Relay 时额外设置 `-token-key <MASTER_SIGNING_KEY>`（或环境变量 `MESHDESK_TOKEN_KEY`），即可在兼容原自建超级管理员 `-secret` 的同时，启用多租户托管凭证鉴权：

```bash
# 1. 启动支持官方托管的中继服务
./meshdesk-relay -port 9443 -secret "<ADMIN_SECRET>" -token-key "<MASTER_SIGNING_KEY>"

# 2. 为用户签发一张 30 天有效期、最多 3 台主机同时在线的官方凭证（mdk1.*）
./meshdesk-relay -issue-token -token-key "<MASTER_SIGNING_KEY>" -uid alice -plan pro -days 30 -max-nodes 3
```

- `GET /_relay/token/verify`（Header `X-Relay-Secret: mdk1.*`）：返回套餐、到期时间与当前在线主机数；
- 托管凭证仅可连接 `/_bridge/connect` 并查看自己账号下的 `/_relay/nodes`，禁止越权调用 `/_relay/update`，到期自动断开并提示续费或切回局域网/自建。
