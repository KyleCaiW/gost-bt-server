#!/bin/bash

#================================================================
# Gost BT 内网穿透 - Linux 服务端一键部署脚本
# 对应教程: gost-bt-NAT-Penetration.md
#================================================================

GOST_DIR="/usr/local/bin/gost"
GOST_BIN="${GOST_DIR}/gost"
VERSION_FILE="${GOST_DIR}/.version"
FW_SCRIPT="${GOST_DIR}/gost-firewall.sh"
SERVICE_FILE="/etc/systemd/system/gost.service"
SYSCTL_FILE="/etc/sysctl.d/99-gost-bt.conf"
FALLBACK_VERSION="3.3.3"
# 国内 GitHub 镜像（仅用于下载 gost 二进制）
GH_PROXY="https://gh-proxy.org/"
USE_MIRROR="N"
# 是否启用电驴 (eMule) 支持（独立端口，需要 DNAT + 出站 MASQUERADE）
USE_EDONKEY="N"
EDONKEY_PORT="22224"

# 颜色输出
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

info()  { echo -e "${GREEN}[信息]${NC} $1"; }
warn()  { echo -e "${YELLOW}[警告]${NC} $1"; }
error() { echo -e "${RED}[错误]${NC} $1"; exit 1; }

check_root() {
    if [ "$EUID" -ne 0 ]; then
        error "请使用 root 权限运行此脚本"
    fi
}

check_env() {
    if ! command -v systemctl >/dev/null 2>&1; then
        error "当前系统不支持 systemd，无法自动注册系统服务。"
    fi

    if [ ! -c /dev/net/tun ]; then
        warn "未检测到 /dev/net/tun 设备，尝试加载 tun 内核模块..."
        modprobe tun 2>/dev/null || true
        if [ ! -c /dev/net/tun ]; then
            error "您的 VPS 未开启 TUN/TAP 功能（常见于 OpenVZ/LXC 虚拟化），请先到 VPS 商家后台开启 TUN 后再运行！"
        fi
    fi
}

install_deps() {
    info "检查并安装必要依赖 (curl, wget, tar, iptables)..."
    local pkgs=""
    command -v curl >/dev/null 2>&1 || pkgs="$pkgs curl"
    command -v wget >/dev/null 2>&1 || pkgs="$pkgs wget"
    command -v tar  >/dev/null 2>&1 || pkgs="$pkgs tar"
    command -v iptables >/dev/null 2>&1 || pkgs="$pkgs iptables"

    if [ -n "$pkgs" ]; then
        if command -v apt-get >/dev/null 2>&1; then
            apt-get update -y && apt-get install -y $pkgs
        elif command -v dnf >/dev/null 2>&1; then
            dnf install -y $pkgs
        elif command -v yum >/dev/null 2>&1; then
            yum install -y $pkgs
        else
            error "无法识别包管理器，请手动安装以下工具后重试:$pkgs"
        fi
    fi
}

get_arch() {
    local arch
    arch=$(uname -m)
    case "$arch" in
        x86_64|amd64) echo "amd64" ;;
        aarch64|arm64) echo "arm64" ;;
        armv7l) echo "armv7" ;;
        i386|i686) echo "386" ;;
        *) error "暂不支持的 CPU 架构: $arch" ;;
    esac
}

enable_ip_forward() {
    info "开启 Linux 内核 IPv4 转发..."
    cat > "$SYSCTL_FILE" <<EOF
net.ipv4.ip_forward = 1
EOF
    # 如果存在传统 sysctl.conf 且里面禁用了转发，则修正
    if [ -f /etc/sysctl.conf ]; then
        sed -i 's/^#*net.ipv4.ip_forward\s*=.*/net.ipv4.ip_forward = 1/' /etc/sysctl.conf
    fi

    sysctl -w net.ipv4.ip_forward=1 >/dev/null
    sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || true

    local val
    val=$(sysctl -n net.ipv4.ip_forward)
    if [ "$val" != "1" ]; then
        error "开启内核转发失败，当前 net.ipv4.ip_forward = $val"
    fi
    info "内核转发已开启 (net.ipv4.ip_forward = 1)"
}

download_gost() {
    local arch version api_url url raw_url tmp_tar version_json installed_version
    arch=$(get_arch)
    info "检测到系统架构: $arch，正在获取 Gost 最新版本信息..."

    if [ "$USE_MIRROR" = "Y" ]; then
        info "使用国内 GitHub 镜像下载 Gost: $GH_PROXY"
        api_url="${GH_PROXY}https://api.github.com/repos/go-gost/gost/releases/latest"
    else
        api_url="https://api.github.com/repos/go-gost/gost/releases/latest"
    fi

    version_json=$(curl -fsSL --connect-timeout 8 "$api_url" 2>/dev/null || true)
    version=$(echo "$version_json" | grep '"tag_name":' | sed -E 's/.*"v([^"]+)".*/\1/' | head -n1)

    # 镜像获取版本失败时尝试直连
    if [ -z "$version" ] && [ "$USE_MIRROR" = "Y" ]; then
        warn "镜像获取版本信息失败，尝试直连 GitHub..."
        version=$(curl -fsSL --connect-timeout 8 "https://api.github.com/repos/go-gost/gost/releases/latest" 2>/dev/null \
            | grep '"tag_name":' | sed -E 's/.*"v([^"]+)".*/\1/' | head -n1)
    fi

    installed_version=$(cat "$VERSION_FILE" 2>/dev/null || true)

    # 旧版安装可能没有 .version 文件，直接读取已安装二进制的版本
    if [ -z "$installed_version" ] && [ -x "$GOST_BIN" ]; then
        installed_version=$("$GOST_BIN" -V 2>/dev/null | sed -nE 's/^gost v?([0-9]+\.[0-9]+\.[0-9]+).*/\1/p' | head -n1)
    fi

    if [ -n "$version" ]; then
        info "获取到最新版本: v${version}"
        # 已是最新版本则跳过下载
        if [ -n "$installed_version" ] && [ "$installed_version" = "$version" ] && [ -x "$GOST_BIN" ]; then
            info "已安装最新版本 v${version}，跳过下载。"
            return 0
        fi
    else
        # 无法联网查询版本时，保留已安装版本，避免反复下载
        if [ -n "$installed_version" ] && [ -x "$GOST_BIN" ]; then
            warn "无法获取最新版本信息，保留已安装的 v${installed_version}，跳过下载。"
            return 0
        fi
        warn "获取 GitHub 最新版本失败，将使用预设版本 v${FALLBACK_VERSION}"
        version="$FALLBACK_VERSION"
    fi

    raw_url="https://github.com/go-gost/gost/releases/download/v${version}/gost_${version}_linux_${arch}.tar.gz"
    if [ "$USE_MIRROR" = "Y" ]; then
        url="${GH_PROXY}${raw_url}"
    else
        url="$raw_url"
    fi
    tmp_tar="/tmp/gost_${version}.tar.gz"

    info "正在下载: $url"
    if ! wget -O "$tmp_tar" "$url"; then
        rm -f "$tmp_tar"
        if [ "$USE_MIRROR" = "Y" ]; then
            warn "镜像下载失败，尝试直连 GitHub..."
            if ! wget -O "$tmp_tar" "$raw_url"; then
                rm -f "$tmp_tar"
                error "下载 Gost 失败，请检查 VPS 网络连接（是否能访问 GitHub 或镜像）。"
            fi
        else
            error "下载 Gost 失败，请检查 VPS 网络连接（是否能访问 GitHub）。"
        fi
    fi

    if ! tar -tzf "$tmp_tar" >/dev/null 2>&1; then
        rm -f "$tmp_tar"
        error "下载的压缩包无效（可能被镜像返回了错误页面），请重试。"
    fi

    # 兼容 /usr/local/bin/gost 已作为普通文件存在的情况（旧版 gost 二进制）
    if [ -e "$GOST_DIR" ] && [ ! -d "$GOST_DIR" ]; then
        local backup="${GOST_DIR}.bak.$(date +%Y%m%d%H%M%S)"
        warn "检测到 ${GOST_DIR} 是普通文件（可能是旧版 gost 二进制），已备份为 ${backup}"
        mv "$GOST_DIR" "$backup" || error "备份 ${GOST_DIR} 失败，请手动处理后重试。"
    fi

    mkdir -p "$GOST_DIR" || error "创建目录 ${GOST_DIR} 失败"
    # 如果正在运行则先停止，避免文本文件忙报错
    systemctl stop gost 2>/dev/null || true

    if ! tar -xzf "$tmp_tar" -C "$GOST_DIR" >/dev/null; then
        rm -f "$tmp_tar"
        error "解压 Gost 失败，请检查压缩包是否完整。"
    fi
    rm -f "$tmp_tar"

    if [ ! -f "$GOST_BIN" ]; then
        error "解压后未找到 $GOST_BIN"
    fi
    chmod +x "$GOST_BIN"
    echo "$version" > "$VERSION_FILE"
    info "Gost v${version} 已安装至 $GOST_BIN"
}

create_firewall_script() {
    local bt_port="$1"
    local tun_wss_port="$2"
    local socks_wss_port="$3"
    local client_ip="$4"
    local edonkey_port="$5"

    info "生成防火墙管理脚本: $FW_SCRIPT"
    # 重新配置前先移除旧规则，避免端口/电驴规则残留
    if [ -f "$FW_SCRIPT" ]; then
        "$FW_SCRIPT" stop >/dev/null 2>&1 || true
    fi
    cat > "$FW_SCRIPT" <<EOF
#!/bin/bash
ACTION="\$1"
BT_PORT="${bt_port}"
TUN_WSS_PORT="${tun_wss_port}"
SOCKS_WSS_PORT="${socks_wss_port}"
CLIENT_IP="${client_ip}"
EDONKEY_ENABLED="${USE_EDONKEY}"
EDONKEY_PORT="${edonkey_port}"

add_rule() {
    local table="\$1"
    shift
    if [ -n "\$table" ]; then
        iptables -t "\$table" -C "\$@" 2>/dev/null || iptables -t "\$table" -I "\$@"
    else
        iptables -C "\$@" 2>/dev/null || iptables -I "\$@"
    fi
}

del_rule() {
    local table="\$1"
    shift
    if [ -n "\$table" ]; then
        iptables -t "\$table" -D "\$@" 2>/dev/null || true
    else
        iptables -D "\$@" 2>/dev/null || true
    fi
}

case "\$ACTION" in
    start)
        add_rule nat PREROUTING -p tcp --dport "\$BT_PORT" -j DNAT --to-destination "\${CLIENT_IP}:\${BT_PORT}"
        add_rule nat PREROUTING -p udp --dport "\$BT_PORT" -j DNAT --to-destination "\${CLIENT_IP}:\${BT_PORT}"
        add_rule "" FORWARD -d "\$CLIENT_IP" -j ACCEPT
        add_rule "" FORWARD -s "\$CLIENT_IP" -j ACCEPT
        add_rule "" INPUT -p tcp --dport "\$TUN_WSS_PORT" -j ACCEPT
        add_rule "" INPUT -p tcp --dport "\$SOCKS_WSS_PORT" -j ACCEPT
        if [ "\$EDONKEY_ENABLED" = "Y" ]; then
            add_rule nat PREROUTING -p tcp --dport "\$EDONKEY_PORT" -j DNAT --to-destination "\${CLIENT_IP}:\${EDONKEY_PORT}"
            add_rule nat PREROUTING -p udp --dport "\$EDONKEY_PORT" -j DNAT --to-destination "\${CLIENT_IP}:\${EDONKEY_PORT}"
            add_rule nat POSTROUTING -s "\$CLIENT_IP" ! -o tun+ -j MASQUERADE
        fi
        ;;
    stop)
        del_rule nat PREROUTING -p tcp --dport "\$BT_PORT" -j DNAT --to-destination "\${CLIENT_IP}:\${BT_PORT}"
        del_rule nat PREROUTING -p udp --dport "\$BT_PORT" -j DNAT --to-destination "\${CLIENT_IP}:\${BT_PORT}"
        del_rule "" FORWARD -d "\$CLIENT_IP" -j ACCEPT
        del_rule "" FORWARD -s "\$CLIENT_IP" -j ACCEPT
        del_rule "" INPUT -p tcp --dport "\$TUN_WSS_PORT" -j ACCEPT
        del_rule "" INPUT -p tcp --dport "\$SOCKS_WSS_PORT" -j ACCEPT
        if [ "\$EDONKEY_ENABLED" = "Y" ]; then
            del_rule nat PREROUTING -p tcp --dport "\$EDONKEY_PORT" -j DNAT --to-destination "\${CLIENT_IP}:\${EDONKEY_PORT}"
            del_rule nat PREROUTING -p udp --dport "\$EDONKEY_PORT" -j DNAT --to-destination "\${CLIENT_IP}:\${EDONKEY_PORT}"
            del_rule nat POSTROUTING -s "\$CLIENT_IP" ! -o tun+ -j MASQUERADE
        fi
        ;;
    *)
        echo "Usage: \$0 {start|stop}"
        exit 1
        ;;
esac
EOF
    chmod +x "$FW_SCRIPT"

    # 兼容处理 firewalld (CentOS/RHEL/Rocky 等默认防火墙)
    if systemctl is-active --quiet firewalld 2>/dev/null; then
        warn "检测到系统正在运行 firewalld，正在自动放行对应端口并配置转发..."
        firewall-cmd --permanent --add-port="${tun_wss_port}/tcp" >/dev/null 2>&1 || true
        firewall-cmd --permanent --add-port="${socks_wss_port}/tcp" >/dev/null 2>&1 || true
        firewall-cmd --permanent --add-port="${bt_port}/tcp" >/dev/null 2>&1 || true
        firewall-cmd --permanent --add-port="${bt_port}/udp" >/dev/null 2>&1 || true
        if [ "$USE_EDONKEY" = "Y" ]; then
            firewall-cmd --permanent --add-port="${edonkey_port}/tcp" >/dev/null 2>&1 || true
            firewall-cmd --permanent --add-port="${edonkey_port}/udp" >/dev/null 2>&1 || true
        fi
        firewall-cmd --permanent --zone=trusted --add-source="${client_ip}" >/dev/null 2>&1 || true
        firewall-cmd --reload >/dev/null 2>&1 || true
    fi

    # 兼容处理 ufw (Ubuntu 常见防火墙)
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
        warn "检测到系统正在运行 UFW，正在自动放行端口..."
        ufw allow "${tun_wss_port}/tcp" >/dev/null 2>&1 || true
        ufw allow "${socks_wss_port}/tcp" >/dev/null 2>&1 || true
        ufw allow "${bt_port}/tcp" >/dev/null 2>&1 || true
        ufw allow "${bt_port}/udp" >/dev/null 2>&1 || true
        if [ "$USE_EDONKEY" = "Y" ]; then
            ufw allow "${edonkey_port}/tcp" >/dev/null 2>&1 || true
            ufw allow "${edonkey_port}/udp" >/dev/null 2>&1 || true
        fi
        ufw route allow from "$client_ip" >/dev/null 2>&1 || true
        ufw route allow to "$client_ip" >/dev/null 2>&1 || true
    fi
}

create_systemd_service() {
    local tun_udp_port="$1"
    local server_ip="$2"
    local tun_wss_port="$3"
    local socks_wss_port="$4"

    info "配置 Systemd 服务: $SERVICE_FILE"
    cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=GOST_BT_SERVER
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStartPre=${FW_SCRIPT} start
ExecStart=${GOST_BIN} -L=tun://:${tun_udp_port}?net=${server_ip}/24 -L relay+wss://:${tun_wss_port}?bind=true -L socks5+wss://:${socks_wss_port}?udp=true&notls=true
ExecStopPost=-${FW_SCRIPT} stop
Restart=on-failure
RestartSec=10s

[Install]
WantedBy=multi-user.target
EOF

    systemctl daemon-reload
    systemctl enable gost >/dev/null
    systemctl restart gost

    sleep 2
    if systemctl is-active --quiet gost; then
        info "Gost 服务启动成功并已设置开机自启！"
    else
        error "Gost 服务启动失败，请执行 journalctl -u gost -n 30 --no-pager 查看日志。"
    fi
}

install_server() {
    check_env
    echo ""
    echo -e "${CYAN}=== 配置服务参数（直接回车使用教程默认值）===${NC}"
    read -rp "1. BT 监听转发端口 (TCP+UDP) [默认 6666]: " BT_PORT
    BT_PORT=${BT_PORT:-6666}

    read -rp "2. Gost TUN 隧道外部端口 (WSS) [默认 8443]: " TUN_WSS_PORT
    TUN_WSS_PORT=${TUN_WSS_PORT:-8443}

    read -rp "3. Gost SOCKS5 代理端口 (WSS) [默认 7080]: " SOCKS_WSS_PORT
    SOCKS_WSS_PORT=${SOCKS_WSS_PORT:-7080}

    read -rp "4. TUN 隧道内部 UDP 端口 [默认 8421]: " TUN_UDP_PORT
    TUN_UDP_PORT=${TUN_UDP_PORT:-8421}

    read -rp "5. 服务端虚拟网卡 IP [默认 192.168.123.1]: " SERVER_TUN_IP
    SERVER_TUN_IP=${SERVER_TUN_IP:-192.168.123.1}

    read -rp "6. 客户端虚拟网卡 IP [默认 192.168.123.2]: " CLIENT_TUN_IP
    CLIENT_TUN_IP=${CLIENT_TUN_IP:-192.168.123.2}

    read -rp "7. 是否使用国内 GitHub 镜像下载 Gost (y/N) [默认 N]: " USE_MIRROR
    case "$USE_MIRROR" in
        y|Y|yes|YES) USE_MIRROR="Y" ;;
        *) USE_MIRROR="N" ;;
    esac

    read -rp "8. 是否启用电驴 (eMule) 支持 (y/N) [默认 N]: " USE_EDONKEY
    case "$USE_EDONKEY" in
        y|Y|yes|YES) USE_EDONKEY="Y" ;;
        *) USE_EDONKEY="N" ;;
    esac

    read -rp "9. 电驴 TCP/UDP 监听端口 [默认 22224]: " EDONKEY_PORT
    EDONKEY_PORT=${EDONKEY_PORT:-22224}

    echo ""
    install_deps
    enable_ip_forward
    download_gost
    create_firewall_script "$BT_PORT" "$TUN_WSS_PORT" "$SOCKS_WSS_PORT" "$CLIENT_TUN_IP" "$EDONKEY_PORT"
    create_systemd_service "$TUN_UDP_PORT" "$SERVER_TUN_IP" "$TUN_WSS_PORT" "$SOCKS_WSS_PORT"

    local pub_ip
    pub_ip=$(curl -fsSL --connect-timeout 5 https://api.ipify.org 2>/dev/null || echo "你的VPS公网IP")

    echo ""
    echo -e "${GREEN}========================================================${NC}"
    echo -e "${GREEN}           Linux 服务端部署完成！                       ${NC}"
    echo -e "${GREEN}========================================================${NC}"
    echo -e "服务端公网 IP : ${CYAN}${pub_ip}${NC}"
    echo -e "BT 穿透端口   : ${CYAN}${BT_PORT}${NC} (TCP/UDP -> ${CLIENT_TUN_IP}:${BT_PORT})"
    echo -e "隧道 WSS 端口 : ${CYAN}${TUN_WSS_PORT}${NC} (TCP)"
    echo -e "SOCKS5 端口   : ${CYAN}${SOCKS_WSS_PORT}${NC} (TCP)"
    if [ "$USE_MIRROR" = "Y" ]; then
        echo -e "下载镜像      : ${CYAN}${GH_PROXY}${NC}"
    else
        echo -e "下载镜像      : 未启用（直连 GitHub）"
    fi
    if [ "$USE_EDONKEY" = "Y" ]; then
        echo -e "电驴 (eMule)  : ${CYAN}已启用${NC}（TCP/UDP ${EDONKEY_PORT} -> ${CLIENT_TUN_IP}:${EDONKEY_PORT}）"
    else
        echo -e "电驴 (eMule)  : 未启用"
    fi
    echo -e "虚拟网段      : 服务端 ${SERVER_TUN_IP}/24 <-> 客户端 ${CLIENT_TUN_IP}/24"
    echo ""
    echo -e "${YELLOW}[重要提醒]${NC} 如果你的 VPS 服务商（如阿里云/腾讯云/Oracle/AWS 等）有"
    echo -e "「安全组 / 云防火墙」，请在网页控制台放行以下端口："
    if [ "$USE_EDONKEY" = "Y" ]; then
        echo -e "  - TCP: ${TUN_WSS_PORT}, ${SOCKS_WSS_PORT}, ${BT_PORT}, ${EDONKEY_PORT}"
        echo -e "  - UDP: ${BT_PORT}, ${EDONKEY_PORT}"
    else
        echo -e "  - TCP: ${TUN_WSS_PORT}, ${SOCKS_WSS_PORT}, ${BT_PORT}"
        echo -e "  - UDP: ${BT_PORT}"
    fi
    echo ""
    if [ "$USE_EDONKEY" = "Y" ]; then
        echo -e "${YELLOW}[电驴提醒]${NC} 客户端 eMule 的 TCP/UDP 端口请设为 ${EDONKEY_PORT}；"
        echo -e "BT 使用 ${BT_PORT}，两者端口不同，可同时使用。"
        echo ""
    fi
    echo -e "${CYAN}后续配置 Windows 客户端时，对应参考命令如下：${NC}"
    echo -e "  SOCKS5: gost.exe -L socks5://:5522?udp=true -F \"socks5+wss://${pub_ip}:${SOCKS_WSS_PORT}?notls=true&bypass=~0.0.0.0/0\""
    echo -e "  TUN   : gost.exe -L=\"tun://:0/:${TUN_UDP_PORT}?net=${CLIENT_TUN_IP}/24&name=gost_tun\" -F relay+wss://${pub_ip}:${TUN_WSS_PORT}"
    echo -e "  路由  : route add 0.0.0.0 mask 0.0.0.0 ${CLIENT_TUN_IP} metric 1000"
    echo -e "${GREEN}========================================================${NC}"
}

uninstall_server() {
    warn "即将停止 Gost 服务并清理服务与防火墙配置（保留 gost 二进制）..."
    if [ -f "$FW_SCRIPT" ]; then
        "$FW_SCRIPT" stop || true
    fi
    systemctl stop gost 2>/dev/null || true
    systemctl disable gost 2>/dev/null || true
    rm -f "$SERVICE_FILE"
    systemctl daemon-reload
    # 保留 gost 二进制和版本记录，仅删除生成的防火墙脚本与系统配置
    rm -f "$FW_SCRIPT"
    rm -f "$SYSCTL_FILE"
    if [ -x "$GOST_BIN" ]; then
        info "Gost 服务端已卸载，gost 二进制保留在 $GOST_BIN"
    else
        warn "Gost 服务端已卸载（未找到 $GOST_BIN）"
    fi
}

show_status() {
    echo -e "${CYAN}--- Systemd 服务状态 ---${NC}"
    systemctl status gost --no-pager || true
    echo ""
    echo -e "${CYAN}--- NAT 转发规则 (PREROUTING) ---${NC}"
    iptables -t nat -L PREROUTING -v -n --line-numbers
    echo ""
    echo -e "${CYAN}--- Filter 表规则 (INPUT / FORWARD) ---${NC}"
    iptables -L INPUT -v -n --line-numbers | head -n 15
    iptables -L FORWARD -v -n --line-numbers | head -n 15
}

# 主入口
check_root

if [ "$1" = "--uninstall" ]; then
    uninstall_server
    exit 0
fi

clear
echo -e "${CYAN}============================================${NC}"
echo -e "${CYAN}   Gost BT 内网穿透 - Linux 服务端部署工具  ${NC}"
echo -e "${CYAN}============================================${NC}"
echo "  1. 安装 / 重新配置 Gost 服务端"
echo "  2. 查看运行状态与防火墙规则"
echo "  3. 卸载服务（保留 gost 二进制）"
echo "  0. 退出"
echo -e "${CYAN}============================================${NC}"
read -rp "请输入选项 [0-3]: " choice

case "$choice" in
    1) install_server ;;
    2) show_status ;;
    3) uninstall_server ;;
    0) exit 0 ;;
    *) error "无效选项" ;;
esac