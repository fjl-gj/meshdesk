#!/usr/bin/env bash
set -euo pipefail

# Antigravity Zero-Knowledge Relay - Ubuntu One-Click Installer
# Usage:
#   sudo bash install-relay-ubuntu.sh [PORT] [SECRET] [BINARY_OR_REPO_URL]
# Example:
#   sudo bash install-relay-ubuntu.sh 19443
#   sudo bash install-relay-ubuntu.sh 19443 my-strong-secret ./agy-relay-linux-amd64

PORT="${1:-19443}"
SECRET="${2:-$(openssl rand -hex 16 2>/dev/null || head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')}"
SOURCE="${3:-./dist/agy-relay-linux-amd64}"
INSTALL_BIN="/usr/local/bin/agy-relay"
SERVICE_FILE="/etc/systemd/system/agy-relay.service"

if [[ $EUID -ne 0 ]]; then
  echo "请使用 sudo 运行此脚本：sudo bash $0 $*"
  exit 1
fi

echo "==> [1/3] 准备 agy-relay 二进制文件..."
if [[ -f "$SOURCE" ]]; then
  install -m 0755 "$SOURCE" "$INSTALL_BIN"
elif [[ -f "./services/relay/main.go" ]]; then
  command -v go >/dev/null 2>&1 || { echo "未检测到 go，请先安装 golang 或直接传入预编译二进制路径"; exit 1; }
  (cd ./services/relay && CGO_ENABLED=0 go build -ldflags="-s -w" -o "$INSTALL_BIN" .)
  chmod 0755 "$INSTALL_BIN"
else
  echo "未找到二进制文件 ($SOURCE) 或源码目录 (./services/relay)"
  exit 1
fi

echo "==> [2/3] 写入 systemd 服务 ($SERVICE_FILE)..."
cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=Antigravity Zero-Knowledge Relay
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=${INSTALL_BIN} --port ${PORT} --secret ${SECRET}
Restart=always
RestartSec=3
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF

echo "==> [3/3] 启动并设置开机自启..."
systemctl daemon-reload
systemctl enable --now agy-relay

PUBLIC_IP="$(curl -4 -fsS --max-time 3 https://ifconfig.me 2>/dev/null || hostname -I | awk '{print $1}')"

echo ""
echo "========================================================"
echo "  Antigravity Zero-Knowledge Relay 安装完成！"
echo "========================================================"
echo "  监听端口 : ${PORT} (请确认云服务器防火墙已放行 TCP ${PORT})"
echo "  通道口令 : ${SECRET}"
echo "  查看状态 : sudo systemctl status agy-relay"
echo "  查看日志 : sudo journalctl -u agy-relay -f"
echo "--------------------------------------------------------"
echo "  电脑端 Windows 一键启动命令："
echo "  .\\scripts\\start-bridge.ps1 -Relay http://${PUBLIC_IP}:${PORT} -Secret ${SECRET} -AllowDir E:\\apps\\your-project"
echo "========================================================"
