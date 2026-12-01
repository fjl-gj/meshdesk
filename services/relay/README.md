# Antigravity Zero-Knowledge Relay (Go)

单文件零知识哑中继：不存任何会话数据、不存任何 E2EE 密钥，仅通过单端口 `yamux` 反向多路复用透明转发端到端密文（支持 HTTP + 实时 SSE）。

## Ubuntu 24 服务器部署步骤（任意自定义端口，如 `19443`）

1. **腾讯云防火墙放行 TCP 端口**（例如 `19443`）。
2. **上传 `dist/agy-relay-linux-amd64` 到服务器 `/usr/local/bin/agy-relay`**：
   ```bash
   chmod +x /usr/local/bin/agy-relay
   ```
3. **配置 systemd 后台自启（把 `YOUR_STRONG_SECRET` 换成你自己设的随机长口令）**：
   ```bash
   sudo tee /etc/systemd/system/agy-relay.service <<'EOF'
   [Unit]
   Description=Antigravity Zero-Knowledge Relay
   After=network.target

   [Service]
   ExecStart=/usr/local/bin/agy-relay --port 19443 --secret YOUR_STRONG_SECRET
   Restart=always
   RestartSec=3

   [Install]
   WantedBy=multi-user.target
   EOF

   sudo systemctl daemon-reload
   sudo systemctl enable --now agy-relay
   sudo systemctl status agy-relay
   ```
4. **电脑端启动 Bridge 主动反连**：
   ```powershell
   .\dist\agy-bridge.exe --allow-dir "E:\apps\your-project" --relay "http://<你的服务器IP>:19443" --relay-secret "YOUR_STRONG_SECRET" --node "my-pc"
   ```
5. 把电脑终端打印出的 `agy-pair://...` 链接粘贴到手机 App「添加远程主机」，点击「安全配对并保存」，即可在 4G/5G 下全链路 E2EE 毫秒级直连操控！
