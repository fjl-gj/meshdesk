#!/usr/bin/env bash
set -euo pipefail

# MeshDesk Zero-Knowledge Relay - Ubuntu One-Click Installer
# Usage:
#   sudo bash install-relay-ubuntu.sh [PORT] [SECRET] [LOCAL_BINARY]
# Optional env:
#   FORCE_UPDATE=1  强制覆盖已存在的 /usr/local/bin/meshdesk-relay
#   GH_PROXY=https://gh-proxy.org/  国内 GitHub 下载加速前缀

PORT="${1:-19443}"
SECRET="${2:-$(openssl rand -hex 16 2>/dev/null || head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')}"
SOURCE="${3:-}"
REPO="fjl-gj/meshdesk"
INSTALL_BIN="/usr/local/bin/meshdesk-relay"
SERVICE_FILE="/etc/systemd/system/meshdesk-relay.service"
FORCE_UPDATE="${FORCE_UPDATE:-0}"
GH_PROXY="${GH_PROXY:-}"

if [[ $EUID -ne 0 ]]; then
  echo "请使用 sudo 运行：sudo bash $0 $*"
  exit 1
fi

ARCH="$(uname -m)"
case "$ARCH" in
  x86_64|amd64) ARCH="amd64" ;;
  aarch64|arm64) ARCH="arm64" ;;
  *) echo "暂不支持的架构: $ARCH"; exit 1 ;;
esac

# 若旧版 agy-relay.service 仍在运行，平滑停止并禁用以释放端口
if systemctl list-unit-files | grep -q '^agy-relay\.service'; then
  echo "==> 检测到旧版 agy-relay.service，正在停止并迁移至 meshdesk-relay.service..."
  systemctl disable --now agy-relay 2>/dev/null || true
fi

echo "==> [1/3] 准备 meshdesk-relay (linux/${ARCH})..."
if [[ -s "$INSTALL_BIN" && "$FORCE_UPDATE" != "1" && -z "$SOURCE" ]]; then
  echo "检测到已存在 ${INSTALL_BIN}，跳过下载（如需覆盖请设置 FORCE_UPDATE=1）"
  chmod 0755 "$INSTALL_BIN"
else
  systemctl stop meshdesk-relay 2>/dev/null || true
  if [[ -n "$SOURCE" && -f "$SOURCE" ]]; then
    install -m 0755 "$SOURCE" "$INSTALL_BIN"
  elif [[ -f "/tmp/meshdesk-relay-linux-${ARCH}" ]]; then
    install -m 0755 "/tmp/meshdesk-relay-linux-${ARCH}" "$INSTALL_BIN"
  elif [[ -f "./dist/meshdesk-relay-linux-${ARCH}" ]]; then
    install -m 0755 "./dist/meshdesk-relay-linux-${ARCH}" "$INSTALL_BIN"
  elif [[ -f "./services/relay/main.go" ]] && command -v go >/dev/null 2>&1; then
    (cd ./services/relay && CGO_ENABLED=0 go build -ldflags="-s -w" -o "$INSTALL_BIN" .)
    chmod 0755 "$INSTALL_BIN"
  else
    URL="${GH_PROXY}https://github.com/${REPO}/releases/latest/download/meshdesk-relay-linux-${ARCH}"
    echo "从 GitHub Releases 下载: ${URL}"
    curl -fSL --retry 3 -o "$INSTALL_BIN" "$URL"
    chmod 0755 "$INSTALL_BIN"
  fi
fi

echo "==> [2/3] 写入 systemd 服务 ($SERVICE_FILE)..."
cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=MeshDesk Zero-Knowledge Relay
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
systemctl enable --now meshdesk-relay

PUBLIC_IP="$(curl -4 -fsS --max-time 3 https://ifconfig.me 2>/dev/null || hostname -I | awk '{print $1}')"

echo ""
echo "========================================================"
echo "  MeshDesk Zero-Knowledge Relay 安装完成！"
echo "========================================================"
echo "  监听端口 : ${PORT} (请确认云服务器防火墙已放行 TCP ${PORT})"
echo "  通道口令 : ${SECRET}"
echo "  查看状态 : sudo systemctl status meshdesk-relay"
echo "  查看日志 : sudo journalctl -u meshdesk-relay -f"
echo "--------------------------------------------------------"
echo "  电脑端 Windows 一键启动命令："
echo "  .\\scripts\\start-bridge.ps1 -Relay http://${PUBLIC_IP}:${PORT} -Secret ${SECRET} -AllowDir E:\\apps\\your-project"
echo "========================================================"
