$ErrorActionPreference = "Stop"
$ScriptRoot = $PSScriptRoot

$MetaDir  = Join-Path $env:ProgramData "GostBT"
$MetaFile = Join-Path $MetaDir "config.json"

function Write-Info($msg) { Write-Host "[信息] $msg" -ForegroundColor Green }
function Write-Warn($msg) { Write-Host "[警告] $msg" -ForegroundColor Yellow }
function Write-Err($msg)  { Write-Host "[错误] $msg" -ForegroundColor Red }

$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Err "请通过 gost-bt-client.bat 运行（会自动请求管理员权限）。"
    exit 1
}

function Get-SavedConfig {
    if (Test-Path $MetaFile) {
        try { return (Get-Content $MetaFile -Raw -Encoding UTF8 | ConvertFrom-Json) } catch {}
    }
    return $null
}

function Save-Config($cfg) {
    if (-not (Test-Path $MetaDir)) { New-Item -ItemType Directory -Path $MetaDir -Force | Out-Null }
    $cfg | ConvertTo-Json -Depth 4 | Set-Content -Path $MetaFile -Encoding UTF8
}

function Get-SysArch {
    $raw = $env:PROCESSOR_ARCHITECTURE
    if ($env:PROCESSOR_ARCHITEW6432) { $raw = $env:PROCESSOR_ARCHITEW6432 }
    switch ($raw.ToUpper()) {
        "AMD64" { return @{ gost="amd64"; wintun="amd64"; winsw="x64" } }
        "ARM64" { return @{ gost="arm64"; wintun="arm64"; winsw="x64" } }
        "X86"   { return @{ gost="386";   wintun="x86";   winsw="x86" } }
        default { throw "暂不支持的系统架构: $raw" }
    }
}

function Read-Default($prompt, $defaultVal) {
    $inputVal = Read-Host "$prompt [默认 $defaultVal]"
    if ([string]::IsNullOrWhiteSpace($inputVal)) { return $defaultVal }
    return $inputVal.Trim()
}

function Remove-SvcIfExists($svcName, $winswExePath) {
    $svc = Get-Service -Name $svcName -ErrorAction SilentlyContinue
    if ($svc) {
        if ($svc.Status -ne "Stopped") {
            Write-Info "正在停止服务 $svcName ..."
            Stop-Service -Name $svcName -Force -ErrorAction SilentlyContinue
            Start-Sleep -Seconds 2
        }
        if ($winswExePath -and (Test-Path $winswExePath)) {
            & $winswExePath uninstall | Out-Null
        } else {
            & sc.exe delete $svcName | Out-Null
        }
        Start-Sleep -Seconds 1
    }
}

function Install-Binaries($installDir) {
    $arch = Get-SysArch

    # 1. Gost（使用用户自行下载并解压的 gost.exe，不由脚本下载）
    $gostExe = Join-Path $installDir "gost.exe"
    if (-not (Test-Path $gostExe)) {
        $scriptGost = Join-Path $ScriptRoot "gost.exe"
        if (Test-Path $scriptGost) {
            Copy-Item $scriptGost -Destination $gostExe -Force
            Write-Info "已使用脚本所在目录中的 gost.exe。"
        } else {
            throw "未找到 gost.exe。请先下载 gost Windows 版并解压，将本脚本放入解压目录后再运行。"
        }
    } else {
        Write-Info "检测到已存在 gost.exe，跳过。"
    }

    # 2. Wintun（从 wintun.net 下载后手动放入）
    $wintunDll = Join-Path $installDir "wintun.dll"
    if (-not (Test-Path $wintunDll)) {
        $scriptWintun = Join-Path $ScriptRoot "wintun.dll"
        if (Test-Path $scriptWintun) {
            Copy-Item $scriptWintun -Destination $wintunDll -Force
            Write-Info "已使用脚本所在目录中的 wintun.dll。"
        } else {
            throw "未找到 wintun.dll。请从 https://www.wintun.net/ 下载 wintun-0.14.1.zip，解压后将对应架构的 wintun.dll 放到本目录。"
        }
    } else {
        Write-Info "检测到已存在 wintun.dll，跳过。"
    }

    # 3. WinSW（从 winsw/winsw Releases 下载后手动放入）
    $winswBase = Join-Path $installDir "WinSW.exe"
    if (-not (Test-Path $winswBase)) {
        $src = $null
        foreach ($name in @("WinSW.exe", "WinSW-$($arch.winsw).exe")) {
            $p = Join-Path $installDir $name
            if (Test-Path $p) { $src = $p; break }
            $p = Join-Path $ScriptRoot $name
            if (Test-Path $p) { $src = $p; break }
        }
        if (-not $src) {
            throw "未找到 WinSW.exe。请从 https://github.com/winsw/winsw/releases 下载 WinSW-$($arch.winsw).exe，放到本目录（可重命名为 WinSW.exe）。"
        }
        Copy-Item $src -Destination $winswBase -Force
        Write-Info "已使用本地 WinSW：$(Split-Path -Leaf $src)"
    } else {
        Write-Info "检测到已存在 WinSW.exe，跳过。"
    }
}

function Write-ClientFiles($cfg) {
    $dir = $cfg.InstallDir

    # 1. 生成 run-tun.ps1 (动态等待虚拟网卡并绑定接口路由)
    $runTunPath = Join-Path $dir "run-tun.ps1"
    $runTunContent = @"
`$ErrorActionPreference = "SilentlyContinue"
`$WorkDir = Split-Path -Parent `$MyInvocation.MyCommand.Path
`$GostExe = Join-Path `$WorkDir "gost.exe"
`$PidFile = Join-Path `$WorkDir "tun.pid"
`$ClientIp = "$($cfg.ClientTunIp)"

`$ArgsList = @(
    "-L=tun://:0/:$($cfg.TunUdpPort)?net=$($cfg.ClientTunIp)/24&name=gost_tun",
    "-F",
    "relay+wss://$($cfg.ServerIp):$($cfg.TunWssPort)"
)

`$proc = Start-Process -FilePath `$GostExe -ArgumentList `$ArgsList -WorkingDirectory `$WorkDir -NoNewWindow -PassThru
`$proc.Id | Out-File -FilePath `$PidFile -Encoding ascii -Force

`$ifIndex = `$null
for (`$i = 0; `$i -lt 60; `$i++) {
    if (`$proc.HasExited) { break }
    `$nic = [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | Where-Object {
        `$_.OperationalStatus -eq 'Up' -and (`$_.GetIPProperties().UnicastAddresses.Address.IPAddressToString -contains `$ClientIp)
    } | Select-Object -First 1
    if (`$nic) {
        `$ifIndex = `$nic.GetIPProperties().GetIPv4Properties().Index
        if (`$ifIndex) { break }
    }
    Start-Sleep -Milliseconds 500
}

if (`$ifIndex) {
    & route delete 0.0.0.0 mask 0.0.0.0 `$ClientIp 2>&1 | Out-Null
    & route add 0.0.0.0 mask 0.0.0.0 `$ClientIp metric 1000 if `$ifIndex 2>&1 | Out-Null
} elseif (-not `$proc.HasExited) {
    & route delete 0.0.0.0 mask 0.0.0.0 `$ClientIp 2>&1 | Out-Null
    & route add 0.0.0.0 mask 0.0.0.0 `$ClientIp metric 1000 2>&1 | Out-Null
}

`$proc.WaitForExit()
& route delete 0.0.0.0 mask 0.0.0.0 `$ClientIp 2>&1 | Out-Null
Remove-Item -Path `$PidFile -Force -ErrorAction SilentlyContinue
exit `$proc.ExitCode
"@
    [IO.File]::WriteAllText($runTunPath, $runTunContent, (New-Object Text.UTF8Encoding $false))

    # 2. 生成 WinSW 配置文件及对应独立副本
    $gostExeEsc = [Security.SecurityElement]::Escape((Join-Path $dir "gost.exe"))
    $runTunEsc  = [Security.SecurityElement]::Escape($runTunPath)
    $pidFileEsc = [Security.SecurityElement]::Escape((Join-Path $dir "tun.pid"))

    $socksXml = @"
<service>
  <id>gostsocks</id>
  <name>Gost-socks5</name>
  <description>Gost_For_Bittorrent_SOCKS5</description>
  <executable>$gostExeEsc</executable>
  <arguments>-L socks5://:$($cfg.SocksLocalPort)?udp=true -F "socks5+wss://$($cfg.ServerIp):$($cfg.SocksWssPort)?notls=true&amp;bypass=~0.0.0.0/0"</arguments>
  <startmode>$($cfg.StartMode)</startmode>
  <stoptimeout>5sec</stoptimeout>
  <onfailure action="restart" delay="10 sec"/>
  <log mode="none"/>
</service>
"@
    [IO.File]::WriteAllText((Join-Path $dir "gost-socks5.xml"), $socksXml, (New-Object Text.UTF8Encoding $false))

    $tunXml = @"
<service>
  <id>gosttun</id>
  <name>Gost-TUN</name>
  <description>Gost_For_Bittorrent_TUN</description>
  <executable>powershell.exe</executable>
  <startarguments>-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "$runTunEsc"</startarguments>
  <stopexecutable>powershell.exe</stopexecutable>
  <stoparguments>-NoProfile -ExecutionPolicy Bypass -Command "if (Test-Path '$pidFileEsc') { Stop-Process -Id (Get-Content '$pidFileEsc') -Force -ErrorAction SilentlyContinue }"</stoparguments>
  <startmode>$($cfg.StartMode)</startmode>
  <stoptimeout>10sec</stoptimeout>
  <onfailure action="restart" delay="10 sec"/>
  <log mode="none"/>
</service>
"@
    [IO.File]::WriteAllText((Join-Path $dir "gost-tun.xml"), $tunXml, (New-Object Text.UTF8Encoding $false))

    Copy-Item (Join-Path $dir "WinSW.exe") (Join-Path $dir "gost-socks5.exe") -Force
    Copy-Item (Join-Path $dir "WinSW.exe") (Join-Path $dir "gost-tun.exe") -Force

    # 3. 生成手动调试脚本（供排障使用）
    $dbgSocks = "@echo off`r`n`"%~dp0gost.exe`" -L socks5://:$($cfg.SocksLocalPort)?udp=true -F `"socks5+wss://$($cfg.ServerIp):$($cfg.SocksWssPort)?notls=true&bypass=~0.0.0.0/0`"`r`npause`r`n"
    [IO.File]::WriteAllText((Join-Path $dir "debug-socks5.cmd"), $dbgSocks, [Text.Encoding]::ASCII)

    $dbgTun = "@echo off`r`npowershell -NoProfile -ExecutionPolicy Bypass -File `"%~dp0run-tun.ps1`"`r`npause`r`n"
    [IO.File]::WriteAllText((Join-Path $dir "debug-tun.cmd"), $dbgTun, [Text.Encoding]::ASCII)
}

function Set-FirewallRules($btPort) {
    Write-Info "配置 Windows 防火墙放行 BT 端口 $btPort (TCP + UDP)..."
    try {
        Get-NetFirewallRule -DisplayName "GostBT_*" -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue
        New-NetFirewallRule -DisplayName "GostBT_Allow_TCP_$btPort" -Direction Inbound -Protocol TCP -LocalPort $btPort -Action Allow -Profile Any | Out-Null
        New-NetFirewallRule -DisplayName "GostBT_Allow_UDP_$btPort" -Direction Inbound -Protocol UDP -LocalPort $btPort -Action Allow -Profile Any | Out-Null
    } catch {
        & netsh advfirewall firewall add rule name="GostBT_Allow_TCP_$btPort" dir=in action=allow protocol=TCP localport=$btPort | Out-Null
        & netsh advfirewall firewall add rule name="GostBT_Allow_UDP_$btPort" dir=in action=allow protocol=UDP localport=$btPort | Out-Null
    }
}

function Start-GostServices($cfg) {
    Write-Info "正在启动 gostsocks 与 gosttun 服务..."
    Start-Service -Name "gostsocks"
    Start-Service -Name "gosttun"
    Write-Info "等待虚拟网卡和路由初始化（约 5 秒）..."
    Start-Sleep -Seconds 5
    Show-Status $cfg
}

function Remove-TunnelRoute($clientIp) {
    if ([string]::IsNullOrWhiteSpace($clientIp)) { return }
    $prev = $ErrorActionPreference
    $ErrorActionPreference = "SilentlyContinue"
    try {
        & route delete 0.0.0.0 mask 0.0.0.0 $clientIp 2>&1 | Out-Null
    } finally {
        $ErrorActionPreference = $prev
    }
}

function Stop-GostServices($cfg) {
    Write-Info "正在停止 gosttun 与 gostsocks 服务..."
    Stop-Service -Name "gosttun" -Force -ErrorAction SilentlyContinue
    Stop-Service -Name "gostsocks" -Force -ErrorAction SilentlyContinue
    if ($cfg -and $cfg.ClientTunIp) {
        Remove-TunnelRoute $cfg.ClientTunIp
    }
    Write-Info "服务已停止。"
}

function Show-Status($cfg) {
    Write-Host ""
    Write-Host "=== 1. Windows 服务状态 ===" -ForegroundColor Cyan
    Get-Service -Name "gostsocks", "gosttun" -ErrorAction SilentlyContinue | Format-Table Name, DisplayName, Status, StartType -AutoSize

    Write-Host "=== 2. 穿透路由表检查 (接口列应为 '在链路上' / 'On-link') ===" -ForegroundColor Cyan
    & route print -4 0.0.0.0 | Select-String -Pattern "0\.0\.0\.0|网关|Gateway|接口|Interface"

    if ($cfg) {
        Write-Host ""
        Write-Host "=== 3. 隧道网关连通性测试 (Ping $($cfg.ServerTunIp)) ===" -ForegroundColor Cyan
        $pingOk = Test-Connection -ComputerName $cfg.ServerTunIp -Count 2 -Quiet -ErrorAction SilentlyContinue
        if ($pingOk) {
            Write-Info "Ping $($cfg.ServerTunIp) 成功！隧道通信正常。"
        } else {
            Write-Warn "Ping $($cfg.ServerTunIp) 超时！请检查服务端是否运行，或运行 $($cfg.InstallDir)\debug-tun.cmd 排查日志。"
        }
    }
    Write-Host ""
}

function Invoke-Install {
    $old = Get-SavedConfig
    $defDir   = if ($old) { $old.InstallDir } else { $ScriptRoot }
    $defIp    = if ($old) { $old.ServerIp } else { "" }
    $defTunW  = if ($old) { $old.TunWssPort } else { "8443" }
    $defSocksW= if ($old) { $old.SocksWssPort } else { "7080" }
    $defTunU  = if ($old) { $old.TunUdpPort } else { "8421" }
    $defSrvT  = if ($old) { $old.ServerTunIp } else { "192.168.123.1" }
    $defCliT  = if ($old) { $old.ClientTunIp } else { "192.168.123.2" }
    $defSocksL= if ($old) { $old.SocksLocalPort } else { "5522" }
    $defBt    = if ($old) { $old.BtPort } else { "6666" }

    Write-Host ""
    Write-Host "=== 配置 Gost Windows 客户端（直接回车使用默认值）===" -ForegroundColor Cyan
    Write-Host "提示: 本目录需包含 gost.exe、wintun.dll、WinSW-x64.exe（或 WinSW-x86.exe）。" -ForegroundColor DarkGray
    $installDir = Read-Default "1. 安装目录（默认脚本所在目录，需包含 gost.exe）" $defDir
    do {
        $serverIp = Read-Host "2. Linux 服务端公网 IP 或域名$(if($defIp){" [默认 $defIp]"})"
        if ([string]::IsNullOrWhiteSpace($serverIp)) { $serverIp = $defIp }
    } while ([string]::IsNullOrWhiteSpace($serverIp))
    $serverIp = $serverIp.Trim()

    $tunWssPort   = Read-Default "3. 服务端 TUN WSS 端口" $defTunW
    $socksWssPort = Read-Default "4. 服务端 SOCKS5 WSS 端口" $defSocksW
    $tunUdpPort   = Read-Default "5. 隧道内部 UDP 端口" $defTunU
    $serverTunIp  = Read-Default "6. 服务端虚拟网卡 IP" $defSrvT
    $clientTunIp  = Read-Default "7. 本机虚拟网卡 IP" $defCliT
    $socksLocal   = Read-Default "8. 本机 SOCKS5 监听端口（供比特彗星填写）" $defSocksL
    $btPort       = Read-Default "9. BT 监听端口（放行本地防火墙用）" $defBt

    $modeChoice = Read-Default "10. 服务启动模式 (1=手动按需启动, 2=开机自动启动)" "1"
    $startMode = if ($modeChoice -eq "2") { "Automatic" } else { "Manual" }

    if (-not (Test-Path $installDir)) {
        New-Item -ItemType Directory -Path $installDir -Force | Out-Null
    }

    # 先清理旧服务
    Remove-SvcIfExists "gosttun" (Join-Path $installDir "gost-tun.exe")
    Remove-SvcIfExists "gostsocks" (Join-Path $installDir "gost-socks5.exe")

    Install-Binaries $installDir

    $cfg = [PSCustomObject]@{
        InstallDir     = $installDir
        ServerIp       = $serverIp
        TunWssPort     = $tunWssPort
        SocksWssPort   = $socksWssPort
        TunUdpPort     = $tunUdpPort
        ServerTunIp    = $serverTunIp
        ClientTunIp    = $clientTunIp
        SocksLocalPort = $socksLocal
        BtPort         = $btPort
        StartMode      = $startMode
    }

    Write-ClientFiles $cfg
    Set-FirewallRules $btPort

    Write-Info "正在注册 Windows 系统服务..."
    Push-Location $installDir
    try {
        & .\gost-socks5.exe install | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "注册 gostsocks 服务失败" }
        & .\gost-tun.exe install | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "注册 gosttun 服务失败" }
    } finally {
        Pop-Location
    }

    Save-Config $cfg

    Write-Host ""
    Write-Host "========================================================" -ForegroundColor Green
    Write-Host "           Windows 客户端安装与注册完成！               " -ForegroundColor Green
    Write-Host "========================================================" -ForegroundColor Green
    Write-Host "安装目录      : $installDir"
    Write-Host "系统服务 ID   : gostsocks (代理), gosttun (隧道+路由)"
    Write-Host ""
    Write-Host "【比特彗星 / qBittorrent 等客户端设置】" -ForegroundColor Cyan
    Write-Host "  1. 监听端口    : $btPort"
    Write-Host "  2. 代理类型    : SOCKS5"
    Write-Host "  3. 代理地址    : 127.0.0.1  端口: $socksLocal"
    Write-Host "  4. 必勾选项    : [使用代理端口转发检测] + [使用代理连接tracker]"
    Write-Host "========================================================" -ForegroundColor Green

    $startNow = Read-Default "是否立即启动穿透服务？(Y/N)" "Y"
    if ($startNow.ToUpper() -eq "Y") {
        Start-GostServices $cfg
    }
}

function Invoke-Uninstall {
    $cfg = Get-SavedConfig
    $dir = if ($cfg) { $cfg.InstallDir } else { Read-Default "请输入当初的安装目录" $ScriptRoot }

    Write-Warn "即将停止并卸载 Gost 服务，清理服务、防火墙规则与脚本生成的文件（保留 gost.exe 等用户文件）..."
    Remove-SvcIfExists "gosttun" (Join-Path $dir "gost-tun.exe")
    Remove-SvcIfExists "gostsocks" (Join-Path $dir "gost-socks5.exe")

    if ($cfg -and $cfg.ClientTunIp) {
        Remove-TunnelRoute $cfg.ClientTunIp
    }
    Get-NetFirewallRule -DisplayName "GostBT_*" -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue

    # 只删除脚本生成的文件，保留 gost.exe、wintun.dll、WinSW.exe 等用户文件
    $generatedFiles = @(
        "gost-socks5.exe", "gost-tun.exe",
        "gost-socks5.xml", "gost-tun.xml",
        "run-tun.ps1",
        "debug-socks5.cmd", "debug-tun.cmd",
        "tun.pid"
    )
    foreach ($name in $generatedFiles) {
        $p = Join-Path $dir $name
        if (Test-Path $p) { Remove-Item -Path $p -Force -ErrorAction SilentlyContinue }
    }
    if (Test-Path $MetaDir) { Remove-Item -Path $MetaDir -Recurse -Force -ErrorAction SilentlyContinue }

    Write-Info "Windows 客户端服务已卸载，用户文件已保留。"
}

# 主菜单循环
while ($true) {
    Clear-Host
    $curCfg = Get-SavedConfig
    Write-Host "============================================" -ForegroundColor Cyan
    Write-Host "    Gost BT 内网穿透 - Windows 客户端工具   " -ForegroundColor Cyan
    Write-Host "============================================" -ForegroundColor Cyan
    if ($curCfg) {
        Write-Host " 当前配置: $($curCfg.ServerIp) | 目录: $($curCfg.InstallDir)" -ForegroundColor DarkGray
    }
    Write-Host "  1. 安装 / 重新配置 Gost 客户端并注册服务"
    Write-Host "  2. 启动穿透服务 (net start gostsocks & gosttun)"
    Write-Host "  3. 停止穿透服务 (net stop gosttun & gostsocks)"
    Write-Host "  4. 查看服务状态、路由表与 Ping 连通性"
    Write-Host "  5. 卸载服务（保留 gost 等用户文件）"
    Write-Host "  0. 退出"
    Write-Host "============================================" -ForegroundColor Cyan

    $choice = Read-Host "请输入选项 [0-5]"
    try {
        switch ($choice.Trim()) {
            "1" { Invoke-Install }
            "2" { Start-GostServices $curCfg }
            "3" { Stop-GostServices $curCfg }
            "4" { Show-Status $curCfg }
            "5" { Invoke-Uninstall }
            "0" { exit 0 }
            default { Write-Warn "无效选项，请重新输入。" }
        }
    } catch {
        Write-Err "执行出错: $($_.Exception.Message)"
    }
    Read-Host "`n按回车键返回主菜单..."
}
