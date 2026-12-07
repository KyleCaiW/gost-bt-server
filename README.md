# gost-bt-server

用 [gost](https://github.com/go-gost/gost) 搭建 BT 内网穿透服务端的一键部署脚本。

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
