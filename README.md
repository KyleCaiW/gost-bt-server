# gost-bt-server

用 [gost](https://github.com/go-gost/gost) 搭建 BT 内网穿透的一键部署脚本（Linux 服务端 + Windows 客户端）。

VPS 需要有公网 IP、root 权限、systemd 和 TUN/TAP 支持。

## 一键安装

在 VPS 上以 root 运行以下命令：

```bash
sudo bash -c "$(curl -fsSL https://raw.githubusercontent.com/KyleCaiW/gost-bt-server/main/gost-bt-server.sh)"
```

也可以先下载脚本再运行：

```bash
curl -fsSL -o gost-bt-server.sh https://raw.githubusercontent.com/KyleCaiW/gost-bt-server/main/gost-bt-server.sh
sudo bash gost-bt-server.sh
```

运行后按提示选择：

| 选项 | 说明 |
| --- | --- |
| `1` | 安装 / 重新配置服务端 |
| `2` | 查看服务状态与防火墙规则 |
| `3` | 卸载并清理 |

## 安装时填写的参数

直接回车即使用默认值：

| 参数 | 默认值 |
| --- | --- |
| BT 转发端口 (TCP+UDP) | 6666 |
| TUN 隧道 WSS 端口 | 8443 |
| SOCKS5 WSS 端口 | 7080 |
| TUN 内部 UDP 端口 | 8421 |
| 服务端虚拟 IP | 192.168.123.1 |
| 客户端虚拟 IP | 192.168.123.2 |
| 使用国内 GitHub 镜像下载 gost | N |

选择 `y` 时通过 `https://gh-proxy.org/` 下载 gost（仅影响 gost 二进制及版本查询），默认直连 GitHub。

重复运行安装时，若已安装最新版本则跳过下载，不会反复下载（版本记录在 `/usr/local/bin/gost/.version`）。

脚本会自动下载 gost、开启 IP 转发、配置 iptables/firewalld/ufw，并注册 `gost` systemd 服务。

安装完成后记得在 VPS 商家控制台的安全组中放行对应端口。

## 卸载

```bash
sudo bash gost-bt-server.sh --uninstall
```

## 常用命令

```bash
systemctl status gost        # 查看服务状态
journalctl -u gost -f        # 实时日志
systemctl restart gost       # 重启服务
```

## Windows 客户端

Windows 客户端不自动下载 gost，需要手动准备：

1. 从 [gost Releases](https://github.com/go-gost/gost/releases) 下载 Windows 版 zip（如 `gost_3.x_windows_amd64.zip`）并解压
2. 将 [gost-bt-client.bat](https://github.com/KyleCaiW/gost-bt-server/raw/main/gost-bt-client.bat) 放入解压后的文件夹（与 `gost.exe` 同级）
3. 双击运行 `gost-bt-client.bat`，脚本会自动请求管理员权限

菜单选项：

| 选项 | 说明 |
| --- | --- |
| `1` | 安装 / 重新配置客户端并注册服务 |
| `2` | 启动穿透服务 |
| `3` | 停止穿透服务 |
| `4` | 查看服务状态、路由表与连通性 |
| `5` | 卸载服务并清理文件 |

安装时按提示填写与服务端对应的 IP、端口和虚拟网卡 IP。安装目录默认是脚本所在目录（即 gost 解压目录）。第 11 项可填 GitHub 加速前缀（如 `https://gh-proxy.org/`，仅用于下载 WinSW），直连直接回车。

`wintun.dll` 与 `WinSW.exe` 仍由脚本自动下载；服务配置和调试脚本生成在安装目录，并注册 `gostsocks`、`gosttun` 两个 Windows 服务。

比特彗星 / qBittorrent 设置：

- 监听端口：与服务端 BT 转发端口一致（默认 6666）
- 代理类型：SOCKS5，地址 `127.0.0.1:5522`（以安装时填写为准）
- 勾选「使用代理端口转发检测」和「使用代理连接 tracker」
