@echo off
net session >nul 2>&1
if %errorlevel% neq 0 (
    powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)
chcp 65001 >nul
set "BAT_SELF=%~f0"
set "TMP_PS=%TEMP%\gost_bt_client_%RANDOM%.ps1"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$b=[IO.File]::ReadAllBytes($env:BAT_SELF); try{$s=(New-Object Text.UTF8Encoding $false,$true).GetString($b)}catch{$s=[Text.Encoding]::Default.GetString($b)}; $m='###PS_'+'BEGIN###'; $i=$s.IndexOf($m); if($i -ge 0){$p=$s.Substring($i+$m.Length).TrimStart(); [IO.File]::WriteAllText($env:TMP_PS,$p,(New-Object Text.UTF8Encoding $true))}"
if exist "%TMP_PS%" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%TMP_PS%"
    del /f /q "%TMP_PS%" >nul 2>&1
) else (
    echo [错误] 无法解析内嵌脚本，请检查文件是否完整。
    pause
)
exit /b

###PS_BEGIN###
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$ErrorActionPreference = "Stop"

$MetaDir  = Join-Path $env:ProgramData "GostBT"
$MetaFile = Join-Path $MetaDir "config.json"

function Write-Info($msg) { Write-Host "[信息] $msg" -ForegroundColor Green }
function Write-Warn($msg) { Write-Host "[警告] $msg" -ForegroundColor Yellow }
function Write-Err($msg)  { Write-Host "[错误] $msg" -ForegroundColor Red }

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

function Download-FileWithProgress($url, $outFile) {
    Write-Info "正在下载: $url"
    try {
        Invoke-WebRequest -Uri $url -OutFile $outFile -UseBasicParsing -TimeoutSec 60
    } catch {
        if (Get-Command curl.exe -ErrorAction SilentlyContinue) {
            & curl.exe -fL --connect-timeout 15 -o $outFile $url
            if ($LASTEXITCODE -ne 0) { throw "下载失败: $url" }
        } else {
            throw $_
        }
    }
}

function Install-Binaries($installDir, $mirrorPrefix) {
    $arch = Get-SysArch
    $tmpDir = Join-Path $env:TEMP ("gost_dl_" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null

    try {
        # 1. Gost
        $gostExe = Join-Path $installDir "gost.exe"
        if (-not (Test-Path $gostExe)) {
            $gostUrl = $null
            try {
                Write-Info "正在获取 Gost 最新版本..."
                $rel = Invoke-RestMethod "https://api.github.com/repos/go-gost/gost/releases/latest" -TimeoutSec 10
                $asset = $rel.assets | Where-Object { $_.name -match "^gost_[\d\.]+_windows_$($arch.gost)\.zip$" } | Select-Object -First 1
                if ($asset) { $gostUrl = $asset.browser_download_url }
            } catch {
                Write-Warn "GitHub API 访问受限，将使用预设稳定版本 v3.3.0"
            }
            if (-not $gostUrl) {
                $gostUrl = "https://github.com/go-gost/gost/releases/download/v3.3.0/gost_3.3.0_windows_$($arch.gost).zip"
            }
            $zipPath = Join-Path $tmpDir "gost.zip"
            Download-FileWithProgress ($mirrorPrefix + $gostUrl) $zipPath
            $extDir = Join-Path $tmpDir "gost_ext"
            Expand-Archive -Path $zipPath -DestinationPath $extDir -Force
            $found = Get-ChildItem -Path $extDir -Filter "gost.exe" -Recurse | Select-Object -First 1
            if (-not $found) { throw "解压 gost.zip 后未找到 gost.exe" }
            Copy-Item $found.FullName -Destination $gostExe -Force
        } else {
            Write-Info "检测到已存在 gost.exe，跳过下载。"
        }

        # 2. Wintun
        $wintunDll = Join-Path $installDir "wintun.dll"
        if (-not (Test-Path $wintunDll)) {
            $wintunZip = Join-Path $tmpDir "wintun.zip"
            Download-FileWithProgress "https://www.wintun.net/builds/wintun-0.14.1.zip" $wintunZip
            $wExt = Join-Path $tmpDir "wintun_ext"
            Expand-Archive -Path $wintunZip -DestinationPath $wExt -Force
            $dllFound = Join-Path $wExt "wintun\bin\$($arch.wintun)\wintun.dll"
            if (-not (Test-Path $dllFound)) { throw "未找到对应架构的 wintun.dll ($($arch.wintun))" }
            Copy-Item $dllFound -Destination $wintunDll -Force
        } else {
            Write-Info "检测到已存在 wintun.dll，跳过下载。"
        }

        # 3. WinSW
        $winswBase = Join-Path $installDir "WinSW.exe"
        if (-not (Test-Path $winswBase)) {
            $winswUrl = $null
            $targetName = "WinSW-$($arch.winsw).exe"
            try {
                Write-Info "正在获取 WinSW 最新版本..."
                $wRel = Invoke-RestMethod "https://api.github.com/repos/winsw/winsw/releases/latest" -TimeoutSec 10
                $wAsset = $wRel.assets | Where-Object { $_.name -eq $targetName } | Select-Object -First 1
                if ($wAsset) { $winswUrl = $wAsset.browser_download_url }
            } catch {
                Write-Warn "获取 WinSW 最新版本失败，将使用预设版本 v2.12.0"
            }
            if (-not $winswUrl) {
                $winswUrl = "https://github.com/winsw/winsw/releases/download/v2.12.0/$targetName"
            }
            Download-FileWithProgress ($mirrorPrefix + $winswUrl) $winswBase
        } else {
            Write-Info "检测到已存在 WinSW.exe，跳过下载。"
        }
    } finally {
        Remove-Item -Path $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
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

function Stop-GostServices($cfg) {
    Write-Info "正在停止 gosttun 与 gostsocks 服务..."
    Stop-Service -Name "gosttun" -Force -ErrorAction SilentlyContinue
    Stop-Service -Name "gostsocks" -Force -ErrorAction SilentlyContinue
    if ($cfg -and $cfg.ClientTunIp) {
        & route delete 0.0.0.0 mask 0.0.0.0 $cfg.ClientTunIp 2>&1 | Out-Null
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
    $defDir   = if ($old) { $old.InstallDir } else { "C:\GostBT" }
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
    $installDir = Read-Default "1. 安装目录（建议不含中文和空格）" $defDir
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

    $mirror = Read-Host "11. GitHub 加速前缀（国内慢可填如 https://ghfast.top/ ，直连请直接回车）"
    if (-not [string]::IsNullOrWhiteSpace($mirror)) {
        $mirror = $mirror.Trim().TrimEnd('/') + "/"
    } else {
        $mirror = ""
    }

    if (-not (Test-Path $installDir)) {
        New-Item -ItemType Directory -Path $installDir -Force | Out-Null
    }

    # 先清理旧服务
    Remove-SvcIfExists "gosttun" (Join-Path $installDir "gost-tun.exe")
    Remove-SvcIfExists "gostsocks" (Join-Path $installDir "gost-socks5.exe")

    Install-Binaries $installDir $mirror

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
    $dir = if ($cfg) { $cfg.InstallDir } else { Read-Default "请输入当初的安装目录" "C:\GostBT" }

    Write-Warn "即将停止并卸载 Gost 服务，清理防火墙规则与安装目录 ($dir)..."
    Remove-SvcIfExists "gosttun" (Join-Path $dir "gost-tun.exe")
    Remove-SvcIfExists "gostsocks" (Join-Path $dir "gost-socks5.exe")

    if ($cfg -and $cfg.ClientTunIp) {
        & route delete 0.0.0.0 mask 0.0.0.0 $cfg.ClientTunIp 2>&1 | Out-Null
    }
    Get-NetFirewallRule -DisplayName "GostBT_*" -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue

    if (Test-Path $dir) { Remove-Item -Path $dir -Recurse -Force -ErrorAction SilentlyContinue }
    if (Test-Path $MetaDir) { Remove-Item -Path $MetaDir -Recurse -Force -ErrorAction SilentlyContinue }

    Write-Info "Windows 客户端已彻底卸载清理！"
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
    Write-Host "  5. 卸载服务并清理所有文件"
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
