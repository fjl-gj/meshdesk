# MeshDesk Zero-Knowledge Relay (Go)

极简无状态、单端口、零知识（Zero-Knowledge）密文转发中继，只认 `X-Relay-Secret` 并透传 E2EE 密文流，不保存任何端到端密钥。

## Ubuntu 一键安装 / 升级

```bash
sudo GH_PROXY="https://gh-proxy.org/" FORCE_UPDATE=1 bash install-relay-ubuntu.sh 9443 <YOUR_STRONG_SECRET>
```

安装脚本会自动：
1. 若检测到旧版 `agy-relay.service`，自动停止并禁用释放端口；
2. 下载或编译最新 `meshdesk-relay` 至 `/usr/local/bin/meshdesk-relay`；
3. 注册并启动 `meshdesk-relay.service`（`sudo systemctl status meshdesk-relay`）。

## 电脑端接入

```powershell
.\scripts\start-bridge.ps1 -Relay "http://<SERVER_IP>:9443" -Secret "<YOUR_STRONG_SECRET>" -AllowDir "E:\apps\your-project"
```
