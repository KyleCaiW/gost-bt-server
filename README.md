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
| 启用电驴 (eMule) 支持 | N |
| 电驴 TCP/UDP 端口 | 22224 |

选择 `y` 时通过 `https://gh-proxy.org/` 下载 gost（仅影响 gost 二进制及版本查询），默认直连 GitHub。

重复运行安装时，若已安装最新版本则跳过下载，不会反复下载（优先读取 `/usr/local/bin/gost/.version`，没有该文件时直接执行 `gost -V` 识别版本）。

启用电驴后，防火墙脚本会额外添加：

```bash
# 入站：电驴端口转发到客户端
iptables -t nat -A PREROUTING -p tcp --dport 22224 -j DNAT --to-destination <客户端虚拟 IP>:22224
iptables -t nat -A PREROUTING -p udp --dport 22224 -j DNAT --to-destination <客户端虚拟 IP>:22224
# 出站：源地址伪装，让电驴主动连接外网节点
iptables -t nat -A POSTROUTING -s <客户端虚拟 IP> ! -o tun+ -j MASQUERADE
```

客户端 eMule 的 TCP/UDP 端口都设为 22224。BT 仍使用 6666，两者端口不同，可同时使用。

脚本会自动下载 gost、开启 IP 转发、配置 iptables/firewalld/ufw，并注册 `gost` systemd 服务。

安装完成后记得在 VPS 商家控制台的安全组中放行对应端口。

## 卸载

```bash
sudo bash gost-bt-server.sh --uninstall
```

会停止并移除 systemd 服务、清理防火墙规则，但保留 `/usr/local/bin/gost/gost` 二进制和版本记录，方便以后快速重装。如需彻底删除：

```bash
sudo rm -rf /usr/local/bin/gost
```

## 常用命令

```bash
systemctl status gost        # 查看服务状态
journalctl -u gost -f        # 实时日志
systemctl restart gost       # 重启服务
```

## Windows 客户端

客户端完全离线：不下载任何文件，需要手动准备以下文件，全部放在同一目录：

| 文件 | 来源 |
| --- | --- |
| `gost.exe` | [gost Releases](https://github.com/go-gost/gost/releases) 的 Windows zip |
| `wintun.dll` | [wintun.net](https://www.wintun.net/) 的 wintun-0.14.1.zip（按架构选 `bin/amd64`、`bin/x86` 或 `bin/arm64`） |
| `WinSW-x64.exe` | [winsw Releases](https://github.com/winsw/winsw/releases)（32 位系统用 `WinSW-x86.exe`） |
| `gost-bt-client.bat` | 本仓库 |
| `gost-bt-client.ps1` | 本仓库 |

放置好后双击 `gost-bt-client.bat`，脚本会自动请求管理员权限。`gost-bt-client.ps1` 必须与 BAT 在同一目录。

菜单选项：

| 选项 | 说明 |
| --- | --- |
| `1` | 安装 / 重新配置客户端并注册服务 |
| `2` | 启动穿透服务 |
| `3` | 停止穿透服务 |
| `4` | 查看服务状态、路由表与连通性 |
| `5` | 卸载服务（保留 gost 等文件） |

安装时按提示填写与服务端对应的 IP、端口和虚拟网卡 IP。安装目录默认是 BAT 所在目录，脚本会自动识别同目录下的 `gost.exe`、`wintun.dll`、`WinSW-x64.exe`（或 `WinSW-x86.exe`），全程不联网。

卸载只会停止并移除服务、清理防火墙规则和脚本生成的文件，保留 `gost.exe`、`wintun.dll`、`WinSW.exe` 等用户文件；如需彻底删除，手动删除安装目录即可。

该版本去除了自动下载和「内嵌脚本释放到临时目录执行」的写法，以降低杀毒软件误报；若仍被拦截，请向火绒提交误报或将文件加入信任区。

比特彗星 / qBittorrent 设置：

- 监听端口：与服务端 BT 转发端口一致（默认 6666）
- 代理类型：SOCKS5，地址 `127.0.0.1:5522`（以安装时填写为准）
- 勾选「使用代理端口转发检测」和「使用代理连接 tracker」

电驴 (eMule)：TCP/UDP 端口都设为 `22224`，并在 Windows 防火墙中放行该端口（或允许 eMule 通过防火墙）。服务端安装时需启用第 8 项。
