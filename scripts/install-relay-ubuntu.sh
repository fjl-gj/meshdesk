#!/usr/bin/env bash
set -euo pipefail

# MeshDesk Zero-Knowledge Relay - Ubuntu One-Click Installer
# Usage:
#   sudo bash install-relay-ubuntu.sh [PORT] [SECRET] [LOCAL_BINARY]
# Optional env:
#   FORCE_UPDATE=1              强制覆盖已存在的 /usr/local/bin/meshdesk-relay
#   GH_PROXY=https://gh-proxy.org/  国内 GitHub 下载加速前缀
#   MESHDESK_TOKEN_KEY=<key>    开启官方/托管 mdk1.* 签名密钥校验（自动写入 /etc/meshdesk-relay.env）
#   RELAY_DISABLE_UPDATE=1      禁用远程 /_relay/update 接口

PORT="${1:-19443}"
SECRET="${2:-$(openssl rand -hex 16 2>/dev/null || head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')}"
SOURCE="${3:-}"
REPO="fjl-gj/meshdesk"
INSTALL_BIN="/usr/local/bin/meshdesk-relay"
ENV_FILE="/etc/meshdesk-relay.env"
SERVICE_FILE="/etc/systemd/system/meshdesk-relay.service"
FORCE_UPDATE="${FORCE_UPDATE:-0}"
GH_PROXY="${GH_PROXY:-}"
TOKEN_KEY="${MESHDESK_TOKEN_KEY:-}"
DISABLE_UPDATE="${RELAY_DISABLE_UPDATE:-0}"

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

# 若旧版 agy-relay 仍在运行，无条件停止并禁用以释放端口
systemctl disable --now agy-relay 2>/dev/null || true
pkill -f '/agy-relay' 2>/dev/null || true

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
    if [[ -z "$GH_PROXY" ]] && curl -fsS --max-time 3 "https://dl.meshdeskai.com/health" >/dev/null 2>&1; then
      URL="https://dl.meshdeskai.com/latest/meshdesk-relay-linux-${ARCH}"
    else
      URL="${GH_PROXY}https://github.com/${REPO}/releases/latest/download/meshdesk-relay-linux-${ARCH}"
    fi
    echo "下载 meshdesk-relay: ${URL}"
    curl -fSL --retry 3 -o "$INSTALL_BIN" "$URL"
    chmod 0755 "$INSTALL_BIN"
  fi
fi

echo "==> [2/3] 写入环境配置 ($ENV_FILE) 与 systemd 服务 ($SERVICE_FILE)..."
umask 077
cat > "$ENV_FILE" <<EOF
MESHDESK_RELAY_SECRET=${SECRET}
MESHDESK_TOKEN_KEY=${TOKEN_KEY}
RELAY_DISABLE_UPDATE=${DISABLE_UPDATE}
EOF
chmod 600 "$ENV_FILE"

cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=MeshDesk Zero-Knowledge Relay
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
EnvironmentFile=${ENV_FILE}
ExecStart=${INSTALL_BIN} --port ${PORT}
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
echo "  托管模式 : $([[ -n "$TOKEN_KEY" ]] && echo '已开启 (mdk1.* 令牌校验)' || echo '关闭 (仅自建口令模式)')"
echo "  查看状态 : sudo systemctl status meshdesk-relay"
echo "  查看日志 : sudo journalctl -u meshdesk-relay -f"
echo "--------------------------------------------------------"
echo "  在 MeshDesk 桌面端 →「云端中继」→「自建中继」填写："
echo "    中继地址 : http://${PUBLIC_IP}:${PORT}（若已配 Caddy HTTPS 则填 https://relay.your-domain.com）"
echo "    通道口令 : ${SECRET}"
if [[ -n "$TOKEN_KEY" ]]; then
  echo "  签发 mdk1.* 体验码示例："
  echo "    sudo bash -c 'source ${ENV_FILE}; ${INSTALL_BIN} --issue-token --uid user01 --plan trial --days 7 --max-nodes 2'"
fi
echo "========================================================"
