# GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
# GoldCage 启动器本地后台服务与原生窗口应用安装器（Windows 原生 PowerShell 5.1+，零外部依赖、免管理员权限）
# 用法：
#   powershell -NoProfile -ExecutionPolicy Bypass -File launcher\server.ps1              # 启动服务并打开独立 App 窗口 + 安装本机应用快捷方式
#   powershell -NoProfile -ExecutionPolicy Bypass -File launcher\server.ps1 -InstallOnly # 仅安装开始菜单与桌面 GoldCage 应用
#   powershell -NoProfile -ExecutionPolicy Bypass -File launcher\server.ps1 -UninstallApp # 卸载本机 GoldCage 应用（只移除快捷方式与登记，不删环境和数据；加 -NoBrowser 不弹提示）
#   powershell -NoProfile -ExecutionPolicy Bypass -File launcher\server.ps1 -Daemon      # 后台常驻监听模式
param(
    [switch]$Daemon,
    [switch]$InstallOnly,
    [switch]$UninstallApp,
    [switch]$NoBrowser,
    [switch]$InstallWsl,
    [int]$ListenPort = 3399
)

$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root
$StateFile    = Join-Path $Root '.launcher-state'
$TaskDir      = Join-Path $Root '.launcher-tasks'
$RenderScript = Join-Path $Root 'proxy\render-singbox.ps1'
$GoldCagePs1  = Join-Path $Root 'windows\goldcage.ps1'
$UiHtmlPath   = Join-Path $Root 'launcher\ui\index.html'
# Claude 官方不支持的国家/地区，需与 windows\goldcage.ps1、mac/lib-instance.sh、region.sh 保持一致
$UnsupportedCountries = @('CN','HK','MO','RU','BY','IR','KP','CU','SY','VE','MM','AF','SD','SS','SO','LY','YE','ER','CF','CD','ML','NI')

if (-not (Test-Path -LiteralPath $TaskDir)) {
    New-Item -ItemType Directory -Force -Path $TaskDir | Out-Null
}

# Windows 自带的 PowerShell 5.1 给外部程序传参时会吃掉参数里的双引号，要先转义成 \"；7.3 起已修正，不能重复转义
function ConvertTo-NativeArg([string]$s) {
    if ($PSVersionTable.PSVersion -ge [version]'7.3') { return $s }
    return ($s -replace '(\\*)"', '$1$1\"')
}

function Test-LocalPort([int]$P) {
    $c = New-Object Net.Sockets.TcpClient
    try { return ($c.ConnectAsync('127.0.0.1', $P).Wait(350) -and $c.Connected) } catch { return $false } finally { $c.Close() }
}

function Open-AppWindow([string]$Url, [string]$Size = '1160,800') {
    $pf86 = ${env:ProgramFiles(x86)}
    $candidates = @(
        "$env:ProgramFiles\Google\Chrome\Application\chrome.exe",
        "$pf86\Google\Chrome\Application\chrome.exe",
        "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe",
        "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe",
        "$pf86\Microsoft\Edge\Application\msedge.exe"
    )
    foreach ($exe in $candidates) {
        if ($exe -and (Test-Path -LiteralPath $exe)) {
            Start-Process -FilePath $exe -ArgumentList @("--app=$Url", "--window-size=$Size") | Out-Null
            return
        }
    }
    Start-Process $Url | Out-Null
}

$WslMarker = Join-Path $Root '.launcher-wsl'

# Docker Desktop 靠 WSL 2 运行。Windows 自带的 System32\wsl.exe 只是安装入口，有它不等于装好了
function Test-WslInstalled {
    if ($script:WslOk) { return $true }
    $script:WslOk = (Test-Path -LiteralPath "$env:ProgramFiles\WSL\wsl.exe") -or
        [bool](Get-AppxPackage MicrosoftCorporationII.WindowsSubsystemForLinux -ErrorAction SilentlyContinue)
    return $script:WslOk
}

# Docker 也可以改用 Hyper-V 运行（专业版系统可选），这种情况不需要 WSL 2
function Test-DockerHyperV {
    foreach ($f in 'settings-store.json', 'settings.json') {
        $p = Join-Path $env:APPDATA "Docker\$f"
        if ((Test-Path -LiteralPath $p) -and (Get-Content -LiteralPath $p -Raw) -match '"wslEngineEnabled"\s*:\s*false') { return $true }
    }
    return $false
}

# BIOS 里关掉了虚拟化时，WSL 2 和 Docker 都跑不起来。虚拟机监控程序已在运行时第一项恒为 False，要两项一起看
function Test-VirtualizationOff {
    if ($null -eq $script:VirtOff) {
        $cpu = Get-CimInstance Win32_Processor -ErrorAction SilentlyContinue | Select-Object -First 1
        $sys = Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue
        $script:VirtOff = [bool]($cpu -and $sys -and $cpu.VirtualizationFirmwareEnabled -eq $false -and -not $sys.HypervisorPresent)
    }
    return $script:VirtOff
}

# ready / novirt（没开虚拟化）/ missing / reboot（刚装好，重启电脑后才生效）
function Get-WslStatus {
    if (Test-VirtualizationOff) { return 'novirt' }
    if (Test-Path -LiteralPath $WslMarker) {
        $boot = (Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue).LastBootUpTime
        if ($boot -and (Get-Item -LiteralPath $WslMarker -Force).LastWriteTime -gt $boot) { return 'reboot' }
        Remove-Item -LiteralPath $WslMarker -Force -ErrorAction SilentlyContinue
    }
    if ((Test-WslInstalled) -or (Test-DockerHyperV)) { return 'ready' }
    return 'missing'
}

# 在管理员窗口里安装 WSL 2（由启动器的「安装 WSL 2」按钮打开）
if ($InstallWsl) {
    $Host.UI.RawUI.WindowTitle = 'GoldCage · 安装 WSL 2'
    Write-Host "正在安装 WSL 2（Docker 运行需要的 Windows 组件），通常需要几分钟，请不要关闭这个窗口...`n" -ForegroundColor Cyan
    & wsl.exe --install --no-distribution
    if (-not (Test-WslInstalled)) {
        Write-Host "`n换一个下载来源再试一次...`n" -ForegroundColor Yellow
        & wsl.exe --install --no-distribution --web-download
    }
    if (Test-WslInstalled) {
        [IO.File]::WriteAllText($WslMarker, 'ok')
        Write-Host "`n✓ WSL 2 已装好。请保存手上的工作，重启电脑，然后打开桌面上的 GoldCage 继续。" -ForegroundColor Green
    } else {
        Write-Host "`n✗ WSL 2 没有装上，多半是网络问题。请打开代理软件的全局模式后，回到启动器再点一次「安装 WSL 2」。" -ForegroundColor Red
    }
    [void](Read-Host "`n按回车键关闭窗口")
    exit 0
}

function Ensure-GoldCageIcon {
    $icoPath = Join-Path $Root 'launcher\goldcage.ico'
    if (Test-Path -LiteralPath $icoPath) { return $icoPath }
    $pngPath = Join-Path $Root 'docs\assets\apple-touch-icon.png'
    if (-not (Test-Path -LiteralPath $pngPath)) { return '' }
    try {
        Add-Type -AssemblyName System.Drawing -ErrorAction Stop
        $pngBytes = [IO.File]::ReadAllBytes($pngPath)
        $bmp = [System.Drawing.Image]::FromFile($pngPath)
        $w = if ($bmp.Width -ge 256) { 0 } else { [byte]$bmp.Width }
        $h = if ($bmp.Height -ge 256) { 0 } else { [byte]$bmp.Height }
        $bmp.Dispose()
        $ms = New-Object IO.MemoryStream
        $bw = New-Object IO.BinaryWriter($ms)
        # ICONDIR (1 PNG-encoded Vista+ icon entry)
        $bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]1)
        $bw.Write([byte]$w); $bw.Write([byte]$h); $bw.Write([byte]0); $bw.Write([byte]0)
        $bw.Write([uint16]1); $bw.Write([uint16]32)
        $bw.Write([uint32]$pngBytes.Length)
        $bw.Write([uint32]22)
        $bw.Write($pngBytes)
        $bw.Flush()
        [IO.File]::WriteAllBytes($icoPath, $ms.ToArray())
        $bw.Close(); $ms.Close()
        return $icoPath
    } catch { return '' }
}

$UninstallKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\GoldCage'

function Get-AppShortcutPaths {
    $l = @()
    $desk = [Environment]::GetFolderPath('Desktop')
    $smenu = [Environment]::GetFolderPath('Programs')
    if ($desk)  { $l += (Join-Path $desk  'GoldCage.lnk') }
    if ($smenu) { $l += (Join-Path $smenu 'GoldCage.lnk') }
    return $l
}

# 安装本机应用：桌面与开始菜单快捷方式，并登记到「设置 → 应用 → 已安装的应用」（仅当前用户，免管理员权限）。成功返回 $true
function Install-WindowsGoldCageApp {
    $vbsPath = Join-Path $Root 'launcher\GoldCageApp.vbs'
    $psPath  = Join-Path $Root 'launcher\server.ps1'
    $vbs = @(
        'Set sh = CreateObject("WScript.Shell")',
        ('cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File ""' + $psPath + '"""'),
        'sh.Run cmd, 0, False'
    ) -join "`r`n"
    [IO.File]::WriteAllText($vbsPath, $vbs, [Text.Encoding]::Unicode)   # UTF-16：任何系统语言下都能正确处理中文路径

    $ico = Ensure-GoldCageIcon
    $wsh = New-Object -ComObject WScript.Shell
    $made = 0
    foreach ($lnkPath in (Get-AppShortcutPaths)) {
        try {
            $sc = $wsh.CreateShortcut($lnkPath)
            $sc.TargetPath = "$env:SystemRoot\System32\wscript.exe"
            $sc.Arguments  = ('"' + $vbsPath + '"')
            $sc.WorkingDirectory = $Root
            $sc.Description = 'GoldCage 多环境隔离启动器'
            if ($ico) { $sc.IconLocation = "$ico,0" }
            $sc.Save()
            $made++
        } catch { }
    }

    try {
        $run = "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$psPath`" -UninstallApp"
        New-Item -Path $UninstallKey -Force | Out-Null
        $vals = @{
            DisplayName = 'GoldCage'; Publisher = 'jidouqie（吉豆茄）'; InstallLocation = $Root
            URLInfoAbout = 'https://github.com/jidouqie/goldcage'
            UninstallString = $run; QuietUninstallString = "$run -NoBrowser"
        }
        if ($ico) { $vals.DisplayIcon = $ico }
        foreach ($k in $vals.Keys) { New-ItemProperty -Path $UninstallKey -Name $k -Value $vals[$k] -PropertyType String -Force | Out-Null }
        foreach ($k in @('NoModify', 'NoRepair')) { New-ItemProperty -Path $UninstallKey -Name $k -Value 1 -PropertyType DWord -Force | Out-Null }
    } catch { }
    return ($made -gt 0)
}

# 只移除本机应用入口；容器、数据卷（登录状态）和项目文件夹都不动
function Uninstall-WindowsGoldCageApp {
    foreach ($f in (Get-AppShortcutPaths)) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath (Join-Path $Root 'launcher\GoldCageApp.vbs') -Force -ErrorAction SilentlyContinue
    Remove-Item -Path $UninstallKey -Recurse -Force -ErrorAction SilentlyContinue
}

if ($InstallOnly) {
    if (Install-WindowsGoldCageApp) { exit 0 } else { exit 1 }
}

if ($UninstallApp) {
    Uninstall-WindowsGoldCageApp
    if (-not $NoBrowser) {
        Add-Type -AssemblyName System.Windows.Forms
        [void][System.Windows.Forms.MessageBox]::Show("GoldCage 应用入口已移除。`n`n环境、登录状态和项目文件夹都还在：$Root`n需要时双击 windows\launcher.bat 可重新安装。", 'GoldCage')
    }
    exit 0
}

if (-not $Daemon) {
    $appOk = Install-WindowsGoldCageApp
    if (Test-Path -LiteralPath $StateFile) {
        $st = (Get-Content -LiteralPath $StateFile -Raw -Encoding UTF8).Trim()
        if ($st -match '^(\d+):(\d+)$') {
            $oldPort = [int]$Matches[2]
            try {
                $ping = Invoke-RestMethod -UseBasicParsing -TimeoutSec 1 -Uri "http://127.0.0.1:$oldPort/api/ping"
                if ($ping.ok) {
                    if (-not $NoBrowser) { Open-AppWindow "http://127.0.0.1:$oldPort" }
                    Write-Host "✓ GoldCage 启动器已在运行：http://127.0.0.1:$oldPort" -ForegroundColor Green
                    exit 0
                }
            } catch { }
        }
        Remove-Item -LiteralPath $StateFile -Force -ErrorAction SilentlyContinue
    }

    Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $PSCommandPath + '"'), '-Daemon', '-ListenPort', "$ListenPort"
    ) | Out-Null

    for ($i = 0; $i -lt 35; $i++) {
        if (Test-Path -LiteralPath $StateFile) {
            $st = (Get-Content -LiteralPath $StateFile -Raw -Encoding UTF8).Trim()
            if ($st -match '^(\d+):(\d+)$') {
                $prt = [int]$Matches[2]
                try {
                    $ping = Invoke-RestMethod -UseBasicParsing -TimeoutSec 1 -Uri "http://127.0.0.1:$prt/api/ping"
                    if ($ping.ok) {
                        if (-not $NoBrowser) { Open-AppWindow "http://127.0.0.1:$prt" }
                        Write-Host "✓ GoldCage 启动器已启动：http://127.0.0.1:$prt" -ForegroundColor Green
                        if ($appOk) { Write-Host "✓ 已在桌面与开始菜单安装「GoldCage」应用，点击即可独立窗口操作 Claude" -ForegroundColor Green }
                        exit 0
                    }
                } catch { }
            }
        }
        Start-Sleep -Milliseconds 180
    }
    Write-Host "✗ 启动器本地服务未能就绪" -ForegroundColor Red
    exit 1
}

# ================= Daemon 模式：127.0.0.1 本地安全 HTTP/JSON 服务 =================
$TokenFile = Join-Path $Root '.launcher-token'
$BootToken = ''
if (Test-Path -LiteralPath $TokenFile) {
    $savedTok = (Get-Content -LiteralPath $TokenFile -Raw -Encoding UTF8).Trim()
    if ($savedTok -match '^[0-9a-f]{32}$') { $BootToken = $savedTok }
}
if (-not $BootToken) {
    $BootToken = ([guid]::NewGuid().ToString('N') + [guid]::NewGuid().ToString('N')).Substring(0, 32)
    [IO.File]::WriteAllText($TokenFile, "$BootToken`n", (New-Object Text.UTF8Encoding($false)))
}
$Listener = $null
$Port = $ListenPort
for ($try = 0; $try -lt 40; $try++) {
    try {
        $l = New-Object System.Net.Sockets.TcpListener([Net.IPAddress]::Loopback, $Port)
        $l.Start()
        $Listener = $l
        break
    } catch { $Port++ }
}
if (-not $Listener) { exit 1 }
[IO.File]::WriteAllText($StateFile, "${PID}:$Port`n", (New-Object Text.UTF8Encoding($false)))

function New-JsonArr([object[]]$Items) {
    $l = New-Object System.Collections.Generic.List[object]
    foreach ($it in $Items) { [void]$l.Add($it) }
    return ,$l
}

function Read-EnvMap([string]$Path) {
    $m = @{}
    if (-not (Test-Path -LiteralPath $Path)) { return $m }
    foreach ($ln in (Get-Content -LiteralPath $Path -Encoding UTF8)) {
        if ($ln -match '^\s*#' -or $ln -notmatch '^([A-Za-z0-9_]+)=(.*)$') { continue }
        $m[$Matches[1]] = $Matches[2]
    }
    return $m
}

# 默认环境是否真的配置过（与 windows/goldcage.ps1 同一套标准，容器由调用处判断）
function Test-DefaultConfigured {
    if (Test-Path -LiteralPath (Join-Path $Root 'proxy\sing-box.json')) { return $true }
    $e = Read-EnvMap (Join-Path $Root '.env'); $t = Read-EnvMap (Join-Path $Root '.env.example')
    return [bool]($e['PROXY_NODE_URL'] -or ($e['DATA_VOLUME'] -and $e['DATA_VOLUME'] -ne $t['DATA_VOLUME']))
}

# .env 不存在，或还是从模板原样复制的（自动写入的 LICENSE_KEY、BOX_SCALE 不算）
function Test-EnvUntouched {
    $e = Read-EnvMap (Join-Path $Root '.env'); $t = Read-EnvMap (Join-Path $Root '.env.example')
    foreach ($k in $e.Keys) { if ($k -notin @('LICENSE_KEY', 'BOX_SCALE') -and $e[$k] -ne $t[$k]) { return $false } }
    return $true
}

function Write-EnvKey([string]$Path, [string]$Key, [string]$Val) {
    $lines = New-Object System.Collections.Generic.List[string]
    if (Test-Path -LiteralPath $Path) {
        foreach ($l in (Get-Content -LiteralPath $Path -Encoding UTF8)) { $lines.Add($l) }
    }
    $done = $false
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if (-not $done -and $lines[$i] -match "^#?$Key=") { $lines[$i] = "$Key=$Val"; $done = $true }
    }
    if (-not $done) { $lines.Add("$Key=$Val") }
    [IO.File]::WriteAllText($Path, (($lines -join "`n") + "`n"), (New-Object Text.UTF8Encoding($false)))
}

function Mask-NodeUrl([string]$u) {
    if (-not $u) { return '' }
    if ($u -match '^([A-Za-z0-9+.\-]+://)([^@#\?]+)@(.+)$') { return "$($Matches[1])***@$($Matches[3])" }
    if ($u -match '^(?i)(vmess://)(.{10}).+$') { return "$($Matches[1])$($Matches[2])..." }
    if ($u -match '^(?i)(https?://[^/\?]+)(/.*)$') { return "$($Matches[1])/***" }
    return $u
}

# 从桌面容器内实测出口；三个来源依次尝试，拿到有效 IP 与国家才算成功，全部失败返回 $null
function Get-DesktopExit([string]$Project, [string]$EnvFile) {
    foreach ($u in @('https://ipinfo.io/json', 'https://ipwho.is/', 'https://get.geojs.io/v1/ip/geo.json')) {
        try {
            $raw = (& docker compose -p $Project --env-file $EnvFile -f compose.yaml exec -T desktop curl -fsSL -m 5 $u 2>$null) -join "`n"
            if (-not $raw) { continue }
            $go = $raw | ConvertFrom-Json -ErrorAction Stop
            $cc = if ($go.country_code) { [string]$go.country_code } else { [string]$go.country }
            $cc = $cc.ToUpperInvariant()
            $tz = if ($go.timezone.id) { [string]$go.timezone.id } else { [string]$go.timezone }
            if ([string]$go.ip -and $cc -match '^[A-Z]{2}$') {
                return @{ ip = [string]$go.ip; cc = $cc; tz = $tz; city = [string]$go.city }
            }
        } catch { }
    }
    return $null
}

# ---------- 多开防冲突 ----------
# 标识是否已被占用：本目录的配置、任何目录的同名 compose 项目、同名数据卷（卷同名会共用一份登录数据）
function Test-InstanceNameTaken([string]$Name) {
    if (Test-Path -LiteralPath (Join-Path (Join-Path $Root 'instances') $Name)) { return $true }
    docker volume inspect "desktop-${Name}_config" *> $null
    if ($LASTEXITCODE -eq 0) { return $true }
    return [bool](docker ps -aq --filter "label=com.docker.compose.project=$(Get-ProjectPrefix)-$Name" 2>$null)
}

# Docker Desktop 的安装位置：默认装给所有用户，也可以只装给当前用户
function Get-DockerDesktopExe {
    return @("$env:ProgramFiles\Docker\Docker\Docker Desktop.exe", "$env:LOCALAPPDATA\Programs\DockerDesktop\Docker Desktop.exe") |
        Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
}

# 启动器开着的时候才装 Docker：本进程的 PATH 还是旧的，找不到 docker 命令，这里补上（子进程会继承）
function Update-DockerPath {
    if (Get-Command docker -ErrorAction SilentlyContinue) { return }
    $exe = Get-DockerDesktopExe
    if (-not $exe) { return }
    $bin = Join-Path (Split-Path -Parent $exe) 'resources\bin'
    if (Test-Path -LiteralPath $bin) { $env:PATH = "$env:PATH;$bin" }
}

# 单线程服务访问 Docker 要限时。边读边等待，批量 inspect 时不能让输出管道写满。
function Invoke-DockerRead([string]$Arguments, [int]$TimeoutMs) {
    if ($TimeoutMs -le 0) { throw [TimeoutException]::new() }
    $cmd = Get-Command docker.exe -ErrorAction Stop | Select-Object -First 1
    $psi = New-Object Diagnostics.ProcessStartInfo $cmd.Source, $Arguments
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $p = [Diagnostics.Process]::Start($psi)
    try {
        $output = $p.StandardOutput.ReadToEndAsync()
        if (-not $p.WaitForExit($TimeoutMs)) {
            try { $p.Kill() } catch { }
            throw [TimeoutException]::new()
        }
        if ($p.ExitCode -ne 0) { throw 'Docker 查询失败' }
        return $output.Result.Trim()
    } finally { $p.Dispose() }
}

# 返回「核数|内存字节」；没启动返回空串；超时返回 starting
function Get-DockerInfo([int]$TimeoutMs = 5000) {
    try {
        $out = Invoke-DockerRead 'info --format "{{.NCPU}}|{{.MemTotal}}"' $TimeoutMs
        # Docker 没启动时也可能正常返回，内容是 0|0
        if ($out -match '^[1-9]\d*\|\d+$') { return $out }
    } catch [TimeoutException] { return 'starting' } catch { }
    return ''
}

# 装了没启动和根本没装要分开提示
function Test-DockerInstalled {
    return [bool]((Get-Command docker -ErrorAction SilentlyContinue) -or (Get-DockerDesktopExe))
}

function Get-NeedDockerMessage {
    if (-not (Test-DockerInstalled)) { return '还没有安装 Docker Desktop，请先下载安装并打开，再新建或认领环境' }
    return '请先启动 Docker Desktop，再新建或认领环境（需要检查是否和已有环境冲突）'
}

# work → work-2 → work-3；中文等不能当标识的用 env-2、env-3…；Docker 没运行时查不了，返回空串
function Get-UniqueInstanceName([string]$Wanted) {
    if ((Get-DockerInfo) -notmatch '\|') { return '' }
    if ($Wanted -cmatch '^[a-z0-9][a-z0-9\-]{0,15}$' -and $Wanted -notin @('default', 'all')) {
        $base = $Wanted; $nm = $Wanted; $idx = 2
    } else {
        $base = 'env'; $nm = 'env-2'; $idx = 3
    }
    while (Test-InstanceNameTaken $nm) { $nm = "$base-$idx"; $idx++ }
    return $nm
}

function Get-LocalEnvFiles {
    $files = @(Join-Path $Root '.env')
    $dir = Join-Path $Root 'instances'
    if (Test-Path -LiteralPath $dir) { $files += @(Get-ChildItem -LiteralPath $dir -Directory | ForEach-Object { Join-Path $_.FullName '.env' }) }
    return @($files | Where-Object { Test-Path -LiteralPath $_ })
}

# 当前环境已经持有的端口可以继续用，但别的环境即使停着也优先保留。
function Get-PortUsage([string]$OwnFile = '', [string[]]$Projects = @(), [string]$Volume = '') {
    $used = @{}; $own = @{}; $found = $false; $others = $false
    $defaultPort = if ((Get-ProjectPrefix) -eq 'goldcage-author') { 3317 } else { 3000 }
    foreach ($f in (Get-LocalEnvFiles)) {
        $isOwn = $f -eq $OwnFile
        if (-not $isOwn) { $others = $true }
        $ports = if ($isOwn) { $own } else { $used }
        foreach ($path in @($f, (Join-Path (Split-Path -Parent $f) '.settings-pending'))) {
            if ($isOwn -and $path -ne $f) { continue }
            $map = Read-EnvMap $path
            if ($map.DESKTOP_PORT -match '^[0-9]{1,5}$') { $ports[[int]$map.DESKTOP_PORT] = $true }
            elseif ($path -eq $f) { $ports[$defaultPort] = $true }
            foreach ($pair in (($map.BOX_EXTRA_PORTS -replace ' *: *', ':') -split '[,， ]+')) {
                if ($pair -match '^([0-9]{1,5})(?::[0-9]{1,5})?$') { $ports[[int]$Matches[1]] = $true }
            }
        }
    }

    # 批量检查容器（含已停止的）和数据卷。只拼接来自 Docker 且格式已核实的标识。
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $ids = Invoke-DockerRead 'ps -aq' 3000
    if ($ids) {
        if ($ids -notmatch '\A[0-9a-f]+(?:\r?\n[0-9a-f]+)*\z') { throw '容器标识无效' }
        $fmt = '{{with .Config.Labels}}{{index . \"com.docker.compose.project\"}}|{{index . \"com.docker.compose.service\"}}|' +
               '{{index . \"com.docker.compose.project.working_dir\"}}{{else}}||{{end}}|' +
               '{{range .Mounts}}{{if and (eq .Destination \"/config\") (eq .Type \"volume\")}}{{.Name}}{{end}}{{end}}|' +
               '{{range .HostConfig.PortBindings}}{{range .}}{{.HostPort}} {{end}}{{end}}{{range .NetworkSettings.Ports}}{{range .}}{{.HostPort}} {{end}}{{end}}'
        $lines = Invoke-DockerRead ('inspect -f "' + $fmt + '" ' + ($ids -replace '\r?\n', ' ')) (3000 - $timer.ElapsedMilliseconds)
        foreach ($line in ($lines -split '\r?\n')) {
            $pj, $service, $workDir, $data, $bindings = $line -split '\|', 5
            $isOwn = $pj -in $Projects
            if ($service -in @('desktop','net') -and $pj -match '^(goldcage|claudebox)(-|$)') {
                if ($isOwn) {
                    $found = $true
                    if ($service -eq 'desktop' -and $data -and -not $Volume) { $Volume = $data }
                } else { $others = $true }
            }
            $ports = if ($isOwn) { $own } else { $used }
            foreach ($m in [regex]::Matches($bindings, '[0-9]+')) { $ports[[int]$m.Value] = $true }
        }
    }
    if (-not $Volume -and $Projects.Count) {
        $Volume = if ($Projects -contains 'claudebox') { 'desktop_config' } else { "desktop-$(Split-Path -Leaf (Split-Path -Parent $OwnFile))_config" }
    }
    $vols = Invoke-DockerRead 'volume ls -q --filter label=goldcage.port' (3000 - $timer.ElapsedMilliseconds)
    if ($vols) {
        if ($vols -notmatch '\A[A-Za-z0-9][A-Za-z0-9_.-]*(?:\r?\n[A-Za-z0-9][A-Za-z0-9_.-]*)*\z') { throw '数据卷名称无效' }
        $lines = Invoke-DockerRead ('volume inspect -f "{{.Name}}|{{index .Labels \"goldcage.port\"}}" ' + ($vols -replace '\r?\n', ' ')) (3000 - $timer.ElapsedMilliseconds)
        foreach ($line in ($lines -split '\r?\n')) {
            if ($line -notmatch '^([^|]+)\|([0-9]{1,5})$') { continue }
            $p = [int]$Matches[2]
            if ($Matches[1] -ceq $Volume) { $own[$p] = $true } else { $used[$p] = $true }
        }
    }
    foreach ($ep in [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners()) {
        if (-not $own.ContainsKey($ep.Port)) { $used[$ep.Port] = $true }
    }
    return @{ used = $used; found = $found; others = $others }
}

function Get-FreeDesktopPort {
    $used = (Get-PortUsage).used
    $p = 3101
    while ($used.ContainsKey($p)) { $p++ }
    return $p
}

function Get-ProjectPrefix {
    $cy = Join-Path $Root 'compose.yaml'
    if (Test-Path -LiteralPath $cy) {
        $raw = Get-Content -LiteralPath $cy -Raw -Encoding UTF8
        if ($raw -match '(?m)^name:\s*([A-Za-z0-9_\-]+)') { return $Matches[1] }
    }
    return 'goldcage'
}

function Get-EnvSettings($Map, [int]$DefaultPort) {
    $mem = 8   # compose.yaml 的 MEM_LIMIT 缺省值
    if ($Map.MEM_LIMIT -match '^([0-9]+)([gm])$') {
        $mem = [int]$Matches[1]
        if ($Matches[2] -eq 'm') { $mem = [int]($mem / 1024) }
    }
    return [ordered]@{
        mem_gb        = $mem
        scale         = $(if ($Map.BOX_SCALE -eq '1') { '1' } else { '2' })
        quality       = $(if ($Map.BOX_FULLCOLOR -eq 'true') { 'full' } else { 'standard' })
        skills_dir    = [string]$Map.SKILLS_DIR
        desktop_dir   = [string]$Map.DESKTOP_DIR
        downloads_dir = [string]$Map.DOWNLOADS_DIR
        code_dir      = [string]$Map.CODE_DIR
        desktop_port  = $(if ($Map.DESKTOP_PORT) { [int]$Map.DESKTOP_PORT } else { $DefaultPort })
        extra_ports   = [string]$Map.BOX_EXTRA_PORTS
    }
}

function ConvertTo-SharedDir($Value) {
    if ($Value -isnot [string] -or $Value -match '[\p{Cc}$"''#\x60]') { throw '目录不能包含特殊符号或控制字符' }
    $dir = $Value.Trim().Replace('\', '/')
    if (-not $dir) { return '' }
    if ($dir -notmatch '^[A-Za-z]:/[^:]*$') { throw '请填写完整的目录路径，例如 D:/code' }
    try { $dir = [IO.Path]::GetFullPath($dir).Replace('\', '/').TrimEnd('/') }
    catch { throw '目录路径无效' }
    if ($dir.Length -le 2 -or $dir -eq $env:USERPROFILE.Replace('\', '/').TrimEnd('/')) {
        throw '不能共享整个磁盘或用户主目录'
    }
    if (-not [IO.Directory]::Exists($dir)) { throw '找不到这个目录，请检查路径' }
    return $dir
}

function ConvertTo-ExtraPorts($Value, $DesktopPort, $Used) {
    if ($Value -isnot [string]) { throw '请填写端口号，多个端口用逗号分隔' }
    $raw = $Value.Trim(' ') -replace ' *: *', ':' -replace ' *[,，] *', ',' -replace ' +', ','
    if (-not $raw) { return '' }
    $pairs = $raw -split ','
    if ($pairs.Count -gt 10) { throw '最多可以添加 10 个端口' }
    $extra = @(); $seen = @{}
    foreach ($pair in $pairs) {
        if ($pair -notmatch '\A([0-9]{1,5})(?::([0-9]{1,5}))?\z') { throw '请按 3777,8080:3000 的格式填写' }
        $hp = [int]$Matches[1]
        $target = $Matches[2]
        $cp = if ($target) { [int]$target } else { $hp }
        if ($hp -lt 1024 -or $hp -gt 65535 -or $cp -lt 1 -or $cp -gt 65535) { throw '本机端口范围为 1024 到 65535，容器端口范围为 1 到 65535' }
        if ($hp -eq $DesktopPort -or $seen[$hp]) { throw "本机端口 $hp 与桌面端口或其他端口重复" }
        if ($Used.ContainsKey($hp)) { throw "端口 $hp 已被占用" }
        $seen[$hp] = $true
        if ($target) { $extra += "${hp}:$cp" } else { $extra += "$hp" }
    }
    return ($extra -join ',')
}

function Save-Settings($Request) {
    $ErrorActionPreference = 'Stop'
    $name = $Request.instance
    if ($name -is [string] -and ($name -like 'ext:*' -or $Request.is_external)) {
        return @{ ok = $false; error = '请到创建这个环境的文件夹里修改设置'; errors = @{} }
    }
    if ($name -isnot [string] -or $name -cnotmatch '\A[a-zA-Z0-9][a-zA-Z0-9_-]*\z') {
        return @{ ok = $false; error = '找不到这个环境'; errors = @{} }
    }
    $dir = if ($name -eq 'default') { $Root } else { Join-Path $Root "instances\$name" }
    $ef = Join-Path $dir '.env'
    if (-not (Test-Path -LiteralPath $ef -PathType Leaf)) {
        return @{ ok = $false; error = '找不到这个环境'; errors = @{} }
    }
    Update-DockerPath
    if ((Get-DockerInfo 2000) -notmatch '^[0-9]+\|([0-9]+)$') {
        return @{ ok = $false; error = '请先启动 Docker，再修改设置'; errors = @{} }
    }
    $maxGb = [int]([math]::Round(([double]$Matches[1]) / 1GB))
    $em = Read-EnvMap $ef
    $prefix = Get-ProjectPrefix
    $projects = @("$prefix-$name")
    if ($name -eq 'default') { $projects = @($prefix, 'claudebox') }
    try { $usage = Get-PortUsage $ef $projects $em.DATA_VOLUME }
    catch { return @{ ok = $false; error = '无法检查端口占用，请确认 Docker 已启动后重试'; errors = @{} } }
    # 与 /api/state 一样，忽略启动器自动复制、从没配置过的默认模板。
    if ($name -eq 'default' -and -not $usage.found -and -not (Test-DefaultConfigured) -and ($usage.others -or (Test-EnvUntouched))) {
        return @{ ok = $false; error = '找不到这个环境'; errors = @{} }
    }

    $defaultPort = if ($prefix -eq 'goldcage-author') { 3317 } else { 3000 }
    $active = Get-EnvSettings $em $defaultPort
    $changes = [ordered]@{}; $errors = @{}
    $mem = $Request.mem_gb
    if (($mem -isnot [int] -and $mem -isnot [long]) -or $mem -lt 4 -or $mem -gt $maxGb) {
        $errors.mem_gb = if ($maxGb -lt 4) { '请先给 Docker 分配至少 4 GB 内存' } else { "请填写 4 到 $maxGb 之间的整数" }
    } elseif ($mem -ne $active.mem_gb) { $changes.MEM_LIMIT = "${mem}g" }
    if ($Request.scale -isnot [string] -or $Request.scale -cnotmatch '\A[12]\z') { $errors.scale = '请选择 1 倍或 2 倍' }
    elseif ($Request.scale -ne $active.scale) { $changes.BOX_SCALE = $Request.scale }
    if ($Request.quality -isnot [string] -or $Request.quality -cnotmatch '\A(standard|full)\z') { $errors.quality = '请选择标准或全彩画质' }
    elseif ($Request.quality -ne $active.quality) { $changes.BOX_FULLCOLOR = if ($Request.quality -eq 'full') { 'true' } else { 'false' } }

    $dp = $Request.desktop_port
    if (($dp -isnot [int] -and $dp -isnot [long]) -or $dp -lt 1024 -or $dp -gt 65535) {
        $errors.desktop_port = '桌面端口必须是 1024 到 65535 之间的整数'
        $dp = 0
    } elseif ($usage.used.ContainsKey([int]$dp)) { $errors.desktop_port = "端口 $dp 已被占用" }
    elseif ($dp -ne $active.desktop_port) { $changes.DESKTOP_PORT = "$dp" }

    try {
        $normalized = ConvertTo-ExtraPorts $Request.extra_ports $dp $usage.used
        if ($normalized -ne $active.extra_ports) { $changes.BOX_EXTRA_PORTS = $normalized }
    } catch { $errors.extra_ports = $_.Exception.Message }

    if ($em.HOSTRUN_ENABLED -ne '0') {
        $dirs = [ordered]@{}; $changed = $false
        foreach ($field in @('skills_dir','desktop_dir','downloads_dir','code_dir')) {
            try {
                $value = ConvertTo-SharedDir $Request.$field
                $dirs[$field.ToUpperInvariant()] = $value
                if ($value -ne $active[$field].Replace('\', '/').TrimEnd('/')) { $changed = $true }
            } catch { $errors[$field] = $_.Exception.Message }
        }
        if ($changed) {
            foreach ($key in $dirs.Keys) { $changes[$key] = $dirs[$key] }
            $changes.BOX_DIRS_SET = '1'
        }
    }
    if ($errors.Count) { return @{ ok = $false; error = '请检查标出的设置'; errors = $errors } }

    $pending = Join-Path $dir '.settings-pending'
    if ($changes.Count) {
        $lines = foreach ($key in $changes.Keys) { "$key=$($changes[$key])" }
        $tmp = "$pending.$([guid]::NewGuid().ToString('N')).tmp"
        try {
            [IO.File]::WriteAllText($tmp, (($lines -join "`n") + "`n"), (New-Object Text.UTF8Encoding($false)))
            if ([IO.File]::Exists($pending)) { [IO.File]::Replace($tmp, $pending, [NullString]::Value) }
            else { [IO.File]::Move($tmp, $pending) }
        } finally { [IO.File]::Delete($tmp) }
    } else { [IO.File]::Delete($pending) }
    return @{ ok = $true }
}

function Get-LauncherState {
    $prefix = Get-ProjectPrefix
    $defEnvPath = Join-Path $Root '.env'
    $exPath     = Join-Path $Root '.env.example'
    if (-not (Test-Path -LiteralPath $defEnvPath) -and (Test-Path -LiteralPath $exPath)) {
        Copy-Item -LiteralPath $exPath -Destination $defEnvPath
    }
    $defMap = Read-EnvMap $defEnvPath

    $author = $false
    if ($defMap['LICENSE_KEY']) {
        $sha = [Security.Cryptography.SHA256]::Create()
        $bytes = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes("goldcage:" + $defMap['LICENSE_KEY']))
        $hex = -join ($bytes | ForEach-Object { $_.ToString('x2') })
        if ($hex -eq '76e07f789a5074dc0fb094b45fc53f34887083f9656dc41f3f199ed703e89a4d') { $author = $true }
    }

    $dRun = $false; $dStarting = $false; $ncpu = 0; $memGb = 0; $imgReady = $false
    Update-DockerPath
    if (Get-Command docker -ErrorAction SilentlyContinue) {
        try {
            $di = Get-DockerInfo
            if ($di -eq 'starting') { $dStarting = $true }
            if ($di -match '^(\d+)\|(\d+)$') {
                $dRun = $true
                $ncpu = [int]$Matches[1]
                $memGb = [int]([math]::Round(([double]$Matches[2]) / 1GB))
                $imgName = if ($defMap['DESKTOP_IMAGE']) { $defMap['DESKTOP_IMAGE'] } elseif ($prefix -eq 'goldcage-author') { 'goldcage-author-desktop:local' } else { 'goldcage-desktop:latest' }
                docker image inspect $imgName *> $null
                if ($LASTEXITCODE -eq 0) { $imgReady = $true }
            }
        } catch { }
    }

    $names = @('default')
    $instDir = Join-Path $Root 'instances'
    if (Test-Path -LiteralPath $instDir -PathType Container) {
        foreach ($d in (Get-ChildItem -LiteralPath $instDir -Directory | Sort-Object Name)) {
            if (Test-Path -LiteralPath (Join-Path $d.FullName '.env')) { $names += $d.Name }
        }
    }

    $instList = New-Object System.Collections.Generic.List[object]
    $usedVols = @{}
    $seenProjs = @{}
    $discProjs = @{}

    if ($dRun) {
        try {
            $psLines = @(docker ps -a --format (ConvertTo-NativeArg '{{.ID}}|{{.State}}|{{.Label "com.docker.compose.project"}}|{{.Label "com.docker.compose.service"}}|{{.Label "com.docker.compose.project.working_dir"}}') 2>$null)
            foreach ($ln in $psLines) {
                $sp = $ln -split '\|', 5
                if ($sp.Count -lt 5) { continue }
                $cid = $sp[0]; $cst = $sp[1]; $pj = $sp[2]; $svc = $sp[3]; $wd = $sp[4]
                if ($pj -notmatch '^(goldcage|claudebox)(-[A-Za-z0-9_\-]+)?$') { continue }
                if ($svc -notin @('desktop', 'net')) { continue }
                if (-not $discProjs.ContainsKey($pj)) { $discProjs[$pj] = @{ project = $pj; workdir = $wd; running = $false } }
                if ($wd -and -not $discProjs[$pj].workdir) { $discProjs[$pj].workdir = $wd }
                if ($svc -eq 'desktop') {
                    $discProjs[$pj].desktop_cid = $cid
                    if ($cst -eq 'running') { $discProjs[$pj].running = $true }
                    try {
                        $ins = (docker inspect $cid 2>$null | ConvertFrom-Json)[0]
                        foreach ($m in $ins.Mounts) { if ($m.Destination -eq '/config') { $discProjs[$pj].data_volume = $(if ($m.Name) { [string]$m.Name } else { [string]$m.Source }) } }
                        if ($cst -eq 'running') {
                            $meta = (docker exec $cid sh -c (ConvertTo-NativeArg 'v=""; p=""; [ -r /config/.identity ] && { v=$(grep -E "^VENDOR=" /config/.identity | head -n1 | cut -d= -f2- | sed "s/\\\\ / /g"); p=$(grep -E "^PRODUCT=" /config/.identity | head -n1 | cut -d= -f2- | sed "s/\\\\ / /g"); }; [ -r /config/.region ] && . /config/.region 2>/dev/null; [ -z "$SAVED_TZ" ] && [ -r /etc/timezone ] && SAVED_TZ=$(cat /etc/timezone); printf "%s|%s|%s|%s|%s|%s\n" "${v}${p:+ $p}" "$SAVED_IP" "$SAVED_COUNTRY" "$SAVED_CITY" "$SAVED_TZ" "$SAVED_LANG"') 2>$null) -join ''
                            $mp = $meta -split '\|', 6
                            if ($mp.Count -ge 6) {
                                $discProjs[$pj].hw = ($mp[0] -replace '\\ ', ' '); $discProjs[$pj].ip = $mp[1]; $discProjs[$pj].cc = $mp[2]
                                $discProjs[$pj].city = $mp[3]; $discProjs[$pj].tz = $mp[4]; $discProjs[$pj].lang = $mp[5]
                            }
                        }
                    } catch { }
                } elseif ($svc -eq 'net') {
                    try {
                        $ins = (docker inspect $cid 2>$null | ConvertFrom-Json)[0]
                        $discProjs[$pj].hostname = [string]$ins.Config.Hostname
                        $p3000 = $ins.NetworkSettings.Ports.'3000/tcp'
                        if ($p3000 -and $p3000[0].HostPort) { $discProjs[$pj].host_port = [int]$p3000[0].HostPort }
                        foreach ($m in $ins.Mounts) { if ($m.Destination -eq '/etc/sing-box/config.json' -and $m.Source) { $discProjs[$pj].sb_path = [string]$m.Source } }
                    } catch { }
                }
            }
        } catch { }
    }

    $runCnt = 0; $stopCnt = 0
    $defPort = if ($prefix -eq 'goldcage-author') { 3317 } else { 3000 }

    foreach ($nm in $names) {
        $proj = if ($nm -eq 'default') { $prefix } else { "$prefix-$nm" }
        $dinfo = if ($discProjs.ContainsKey($proj)) { $discProjs[$proj] } elseif ($nm -eq 'default' -and $discProjs.ContainsKey('claudebox')) { $discProjs['claudebox'] } else { $null }
        $seenProjs[$proj] = $true
        if ($nm -eq 'default' -and $discProjs.ContainsKey('claudebox')) { $seenProjs['claudebox'] = $true }

        $ef = if ($nm -eq 'default') { $defEnvPath } else { Join-Path $instDir "$nm\.env" }
        # 默认环境没配置过（.env 还是模板原样，或者只有其他环境）：不显示它，让页面引导「新建环境」
        if ($nm -eq 'default' -and -not $dinfo -and -not (Test-DefaultConfigured) -and ($names.Count -gt 1 -or $discProjs.Count -gt 0 -or (Test-EnvUntouched))) { continue }
        $em = Read-EnvMap $ef
        $prt = if ($em['DESKTOP_PORT']) { [int]$em['DESKTOP_PORT'] } elseif ($dinfo -and $dinfo.host_port) { [int]$dinfo.host_port } else { $defPort }
        $isUp = [bool]($dinfo -and $dinfo.running)   # 只看自己的容器：端口有响应可能是别的程序占着
        if ($isUp) { $runCnt++ } else { $stopCnt++ }

        $sbRel = if ($em['SINGBOX_CONFIG']) { $em['SINGBOX_CONFIG'] } elseif ($nm -eq 'default') { './proxy/sing-box.json' } else { "./instances/$nm/sing-box.json" }
        $sbAbs = if ($dinfo -and $dinfo.sb_path -and (Test-Path -LiteralPath $dinfo.sb_path)) { $dinfo.sb_path } else { Join-Path $Root (($sbRel -replace '^\./', '') -replace '/', '\') }
        $obProto = ''; $obEp = ''
        if (Test-Path -LiteralPath $sbAbs) {
            try {
                $j = Get-Content -LiteralPath $sbAbs -Raw -Encoding UTF8 | ConvertFrom-Json
                $ob = $j.outbounds[0]
                $obProto = [string]$ob.type
                $srv = [string]$ob.server
                $sp = if ($ob.server_port) { "$($ob.server_port)" } elseif ($ob.server_ports) { ($ob.server_ports -join ',') } else { '' }
                $obEp = if ($srv -eq 'host.docker.internal') { "127.0.0.1:$sp" } elseif ($srv) { "${srv}:$sp" } else { '' }
            } catch { }
        }

        $pmode = if ($em['PROXY_MODE']) { $em['PROXY_MODE'] } elseif ($em['PROXY_NODE_URL']) { 'node' } elseif ($obProto -and $obProto -ne 'socks') { 'node' } else { 'port' }
        $pport = if ($em['PROXY_PORT']) { $em['PROXY_PORT'] } elseif ($obProto -eq 'socks' -and $obEp -match ':(\d+)$') { $Matches[1] } elseif ($prefix -eq 'goldcage-author') { '3066' } else { '7890' }
        $nurl  = [string]$em['PROXY_NODE_URL']
        $nlabel = ''
        if ($nurl -match '#(.+)$') {
            try { $nlabel = [Uri]::UnescapeDataString(($Matches[1] -replace '\+', ' ')) } catch { $nlabel = $Matches[1] }
        }
        $volName = if ($em['DATA_VOLUME']) { $em['DATA_VOLUME'] } elseif ($dinfo -and $dinfo.data_volume) { $dinfo.data_volume } elseif ($nm -eq 'default') { 'desktop_config' } else { "desktop-${nm}_config" }
        $usedVols[$volName] = $true

        $pending = Read-EnvMap (Join-Path (Split-Path -Parent $ef) '.settings-pending')
        $settingsMap = $em.Clone()
        foreach ($key in $pending.Keys) { $settingsMap[$key] = $pending[$key] }
        $instList.Add([ordered]@{
            id                    = $nm
            name                  = $nm
            display_name          = $(if ($em['BOX_DISPLAY_NAME']) { [string]$em['BOX_DISPLAY_NAME'] } else { $nm })
            note                  = [string]$em['BOX_NOTE']
            project               = $(if ($dinfo) { $dinfo.project } else { $proj })
            is_external           = $false
            discovered_label      = $(if ($dinfo) { '已匹配本机既有环境' } else { '' })
            status                = $(if ($isUp) { 'running' } else { 'stopped' })
            desktop_port          = $prt
            url                   = "http://127.0.0.1:$prt"
            proxy_mode            = $pmode
            proxy_port            = $pport
            proxy_node_url        = $nurl
            proxy_node_url_masked = (Mask-NodeUrl $nurl)
            proxy_sub_node        = [string]$em['PROXY_SUB_NODE']
            outlet_proto          = $(if ($obProto) { $obProto } elseif ($pmode -eq 'port') { 'socks5' } else { 'node' })
            outlet_endpoint       = $obEp
            outlet_label          = $nlabel
            locked_ip             = $(if ($em['BOX_LOCKED_IP']) { $em['BOX_LOCKED_IP'] } elseif ($dinfo) { [string]$dinfo.ip } else { '' })
            country               = $(if ($em['BOX_COUNTRY'] -and $em['BOX_COUNTRY'] -ne 'auto') { $em['BOX_COUNTRY'] } elseif ($dinfo -and $dinfo.cc) { [string]$dinfo.cc } else { 'auto' })
            city                  = $(if ($em['BOX_CITY']) { $em['BOX_CITY'] } elseif ($dinfo) { [string]$dinfo.city } else { '' })
            timezone              = $(if ($em['BOX_TZ'] -and $em['BOX_TZ'] -ne 'auto') { $em['BOX_TZ'] } elseif ($dinfo -and $dinfo.tz) { [string]$dinfo.tz } else { 'auto' })
            lang                  = $(if ($em['BOX_LANG'] -and $em['BOX_LANG'] -ne 'auto') { $em['BOX_LANG'] } elseif ($dinfo -and $dinfo.lang) { [string]$dinfo.lang } else { 'auto' })
            hostname              = $(if ($em['BOX_HOSTNAME']) { $em['BOX_HOSTNAME'] } elseif ($dinfo) { [string]$dinfo.hostname } else { '' })
            hardware_model        = $(if ($dinfo) { [string]$dinfo.hw } else { '' })
            data_volume           = $volName
            hostrun_enabled       = ($em['HOSTRUN_ENABLED'] -ne '0')
            scale                 = $(if ($em['BOX_SCALE']) { $em['BOX_SCALE'] } else { '2' })
            settings              = Get-EnvSettings $settingsMap $prt
            settings_pending      = ($pending.Count -gt 0)
        })
    }

    $orphans = New-Object System.Collections.Generic.List[object]
    if ($dRun) {
        try {
            foreach ($v in @(docker volume ls --format '{{.Name}}' 2>$null)) {
                $vt = "$v".Trim()
                if ($vt -match '^(claudebox-home|desktop_config|goldcage-author-home|desktop-[A-Za-z0-9_\-]+_config|goldcage-author-[A-Za-z0-9_\-]+_config)$' -and -not $usedVols.ContainsKey($vt)) {
                    $orphans.Add($vt)
                }
            }
        } catch { }
    }

    return [ordered]@{
        ok             = $true
        os             = 'windows'
        project_prefix = $prefix
        author_mode    = $author
        docker         = [ordered]@{ installed = ($dRun -or (Test-DockerInstalled)); running = $dRun; starting = $dStarting; wsl = $(if ($dRun) { 'ready' } else { Get-WslStatus }); arch = $(if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } else { 'amd64' }); ncpu = $ncpu; mem_gb = $memGb; image_ready = $imgReady }
        summary        = [ordered]@{ total = $instList.Count; running = $runCnt; stopped = $stopCnt }
        orphan_volumes = $orphans
        instances      = $instList
    }
}

# 某套环境的桌面容器是否在运行（默认环境含改名前的 claudebox 项目）
function Test-DesktopRunning([string]$Name) {
    $projects = if ($Name -eq 'default') { @((Get-ProjectPrefix), 'claudebox') } else { @("$(Get-ProjectPrefix)-$Name") }
    foreach ($pj in $projects) {
        if (docker ps -q --filter "label=com.docker.compose.project=$pj" --filter 'label=com.docker.compose.service=desktop' 2>$null) { return $true }
    }
    return $false
}

# 任务运行时日志正被写入，必须允许共享读写才能打开
function Read-SharedText([string]$Path) {
    $fs = New-Object IO.FileStream($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try { return (New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8, $true)).ReadToEnd() } finally { $fs.Dispose() }
}

function Start-LauncherTask([string[]]$PsArgs) {
    $tid = "t_" + [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + "_" + (Get-Random -Minimum 1000 -Maximum 9999)
    $logFile  = Join-Path $TaskDir "$tid.log"
    $exitFile = Join-Path $TaskDir "$tid.exit"
    $runner   = Join-Path $TaskDir "$tid.ps1"
    $quoted   = ($PsArgs | ForEach-Object { "'" + ($_ -replace "'", "''") + "'" }) -join ' '
    $body = @(
        "[Console]::OutputEncoding = [Text.Encoding]::UTF8",
        "Set-Location '$($Root -replace "'", "''")'",
        "& powershell.exe -NoProfile -ExecutionPolicy Bypass $quoted *>&1 | Tee-Object -FilePath '$($logFile -replace "'", "''")'",
        "`$ec = `$LASTEXITCODE; if (`$null -eq `$ec) { `$ec = 0 }",
        "[IO.File]::WriteAllText('$($exitFile -replace "'", "''")', ""`$ec`n"")"
    ) -join "`r`n"
    [IO.File]::WriteAllText($runner, $body, [Text.Encoding]::UTF8)
    [IO.File]::WriteAllText($logFile, '')   # 先占位：任务进程要一两秒才写日志，期间查询不能回「任务不存在」
    Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $runner + '"')) | Out-Null
    return $tid
}

function Send-HttpResponse($Stream, [string]$Status, [string]$ContentType, [byte[]]$BodyBytes) {
    $hdr = "HTTP/1.1 $Status`r`nContent-Type: $ContentType`r`nContent-Length: $($BodyBytes.Length)`r`nCache-Control: no-store`r`nX-Content-Type-Options: nosniff`r`nConnection: close`r`n`r`n"
    $hdrBytes = [Text.Encoding]::ASCII.GetBytes($hdr)
    $Stream.Write($hdrBytes, 0, $hdrBytes.Length)
    if ($BodyBytes.Length -gt 0) { $Stream.Write($BodyBytes, 0, $BodyBytes.Length) }
    $Stream.Flush()
}

function Send-JsonResponse($Stream, [string]$Status, $Obj) {
    $json = $Obj | ConvertTo-Json -Depth 12 -Compress
    Send-HttpResponse $Stream $Status 'application/json; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes($json))
}

$env:GC_PANEL = '1'   # 任务由面板发起：启动被拦下时输出 GC_BLOCKED 行，由页面弹窗询问

while ($true) {
    $client = $null
    try {
        $client = $Listener.AcceptTcpClient()
        $stream = $client.GetStream()
        $stream.ReadTimeout = 15000
        $ms = New-Object IO.MemoryStream
        $buf = New-Object byte[] 4096
        $headerEnd = -1
        while ($headerEnd -lt 0) {
            $n = $stream.Read($buf, 0, $buf.Length)
            if ($n -le 0) { break }
            $ms.Write($buf, 0, $n)
            $arr = $ms.ToArray()
            for ($i = 0; $i -le $arr.Length - 4; $i++) {
                if ($arr[$i] -eq 13 -and $arr[$i+1] -eq 10 -and $arr[$i+2] -eq 13 -and $arr[$i+3] -eq 10) {
                    $headerEnd = $i + 4; break
                }
            }
        }
        if ($headerEnd -lt 0) { $client.Close(); continue }
        $allBytes = $ms.ToArray()
        $hdrText = [Text.Encoding]::ASCII.GetString($allBytes, 0, $headerEnd)
        $hdrLines = $hdrText -split "`r`n"
        if ($hdrLines[0] -notmatch '^([A-Z]+)\s+(\S+)\s+HTTP/') { $client.Close(); continue }
        $method = $Matches[1]; $target = $Matches[2]
        $qIdx = $target.IndexOf('?')
        $path = if ($qIdx -ge 0) { $target.Substring(0, $qIdx) } else { $target }
        $qs   = if ($qIdx -ge 0) { $target.Substring($qIdx + 1) } else { '' }

        $headers = @{}
        for ($i = 1; $i -lt $hdrLines.Count; $i++) {
            $ci = $hdrLines[$i].IndexOf(':')
            if ($ci -gt 0) { $headers[$hdrLines[$i].Substring(0, $ci).Trim().ToLowerInvariant()] = $hdrLines[$i].Substring($ci + 1).Trim() }
        }
        $clen = if ($headers['content-length']) { [int]$headers['content-length'] } else { 0 }
        $alreadyBody = $allBytes.Length - $headerEnd
        while ($alreadyBody -lt $clen -and $clen -lt 1048576) {
            $n = $stream.Read($buf, 0, [Math]::Min($buf.Length, $clen - $alreadyBody))
            if ($n -le 0) { break }
            $ms.Write($buf, 0, $n)
            $alreadyBody += $n
        }
        $finalBytes = $ms.ToArray()
        $bodyText = if ($clen -gt 0) { [Text.Encoding]::UTF8.GetString($finalBytes, $headerEnd, [Math]::Min($clen, $finalBytes.Length - $headerEnd)) } else { '' }

        if ($method -eq 'GET' -and $path -eq '/api/ping') {
            Send-JsonResponse $stream '200 OK' @{ ok = $true; pid = $PID }
            $client.Close(); continue
        }
        if ($method -eq 'GET' -and ($path -eq '/' -or $path -eq '/index.html')) {
            $html = [IO.File]::ReadAllText($UiHtmlPath, [Text.Encoding]::UTF8)
            $html = $html.Replace('<head>', "<head><script>window.__GC_TOKEN__=""$BootToken"";</script>")
            Send-HttpResponse $stream '200 OK' 'text/html; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes($html))
            $client.Close(); continue
        }

        if ($headers['x-goldcage-token'] -ne $BootToken) {
            Send-JsonResponse $stream '403 Forbidden' @{ ok = $false; error = 'Invalid launcher token' }
            $client.Close(); continue
        }

        if ($method -eq 'GET' -and $path -eq '/api/state') {
            Send-JsonResponse $stream '200 OK' (Get-LauncherState)
            $client.Close(); continue
        }
        if ($method -eq 'GET' -and $path -eq '/api/task') {
            $tid = if ($qs -match '(?:^|&)id=([A-Za-z0-9_]+)') { $Matches[1] } else { '' }
            $lf = Join-Path $TaskDir "$tid.log"; $ef = Join-Path $TaskDir "$tid.exit"
            if (-not $tid -or -not (Test-Path -LiteralPath $lf)) {
                Send-JsonResponse $stream '200 OK' @{ ok = $false; error = '任务不存在' }
            } else {
                $lg = Read-SharedText $lf
                if (Test-Path -LiteralPath $ef) {
                    $ec = [int](([IO.File]::ReadAllText($ef)).Trim())
                    Send-JsonResponse $stream '200 OK' @{ ok = $true; running = $false; exit_code = $ec; log = $lg }
                } else {
                    Send-JsonResponse $stream '200 OK' @{ ok = $true; running = $true; exit_code = 0; log = $lg }
                }
            }
            $client.Close(); continue
        }

        if ($method -eq 'POST') {
            if ($path -eq '/api/settings') {
                try { $result = Save-Settings ($bodyText | ConvertFrom-Json -ErrorAction Stop) }
                catch { $result = @{ ok = $false; error = '无法保存设置，请检查环境文件和目录权限'; errors = @{} } }
                Send-JsonResponse $stream '200 OK' $result
                $client.Close(); continue
            }

            $jb = if ($bodyText) { $bodyText | ConvertFrom-Json } else { [pscustomobject]@{} }

            if ($path -eq '/api/parse-sub') {
                $subTmp = Join-Path ([IO.Path]::GetTempPath()) ("gc-sub-" + [guid]::NewGuid().ToString('N') + ".txt")
                $curl = Join-Path $env:SystemRoot 'System32\curl.exe'
                & $curl -fsSL -m 12 -A 'sing-box/1.14' ([string]$jb.url) -o $subTmp 2>$null
                $lines = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $RenderScript -Mode node -SubFile $subTmp -List 2>$null | Where-Object { $_ })
                Remove-Item -LiteralPath $subTmp -Force -ErrorAction SilentlyContinue
                if ($lines.Count -eq 0) {
                    Send-JsonResponse $stream '200 OK' @{ ok = $false; error = '无法拉取或解析该订阅链接' }
                } else {
                    $nodes = New-Object System.Collections.Generic.List[object]
                    foreach ($l in $lines) {
                        $p = $l -split "`t", 4
                        $nodes.Add(@{ index = $p[0]; proto = $p[1]; endpoint = $p[2]; name = $p[3] })
                    }
                    Send-JsonResponse $stream '200 OK' @{ ok = $true; nodes = $nodes }
                }
                $client.Close(); continue
            }

            if ($path -eq '/api/precheck') {
                $mode = [string]$jb.mode; $prt = [string]$jb.port; $nurl = [string]$jb.node_url; $subn = [string]$jb.sub_node
                $curl = Join-Path $env:SystemRoot 'System32\curl.exe'
                $testProxy = ''; $summary = ''; $bName = ''; $tmpMix = ''
                try {
                    if ($mode -eq 'node') {
                        $tmpMix = Join-Path ([IO.Path]::GetTempPath()) ("gc-pc-" + [guid]::NewGuid().ToString('N') + ".json")
                        $bp = 18940; while ($bp -lt 18995 -and (Test-LocalPort $bp)) { $bp++ }
                        if ($nurl -match '^(?i)https?://.+/.+') {
                            $stmp = "$tmpMix.sub"
                            & $curl -fsSL -m 12 -A 'sing-box/1.14' $nurl -o $stmp 2>$null
                            $sel = if ($subn) { $subn } else { '1' }
                            $sumRaw = (& powershell -NoProfile -ExecutionPolicy Bypass -File $RenderScript -Mode node -SubFile $stmp -Select $sel -MixedOnly 1080 -Out $tmpMix 2>$null) -join ''
                            Remove-Item -LiteralPath $stmp -Force -ErrorAction SilentlyContinue
                        } else {
                            $sumRaw = (& powershell -NoProfile -ExecutionPolicy Bypass -File $RenderScript -Mode node -Uri $nurl -MixedOnly 1080 -Out $tmpMix 2>$null) -join ''
                        }
                        if (-not $sumRaw) { throw '无法解析该节点或订阅链接' }
                        $sp = $sumRaw -split "`t", 3
                        $summary = "$($sp[2]) ($($sp[0]) · $($sp[1]))"
                        $bName = "goldcage-pc-$PID-" + (Get-Random -Minimum 1000 -Maximum 9999)
                        $mSrc = ($tmpMix -replace '\\', '/')
                        docker run -d --rm --name $bName --add-host "host.docker.internal:host-gateway" -p "127.0.0.1:${bp}:1080" -v "${mSrc}:/etc/sing-box/config.json:ro" ghcr.io/sagernet/sing-box:latest run -c /etc/sing-box/config.json *> $null
                        for ($w = 0; $w -lt 25; $w++) { if (Test-LocalPort $bp) { break }; Start-Sleep -Milliseconds 200 }
                        $testProxy = "127.0.0.1:$bp"
                    } else {
                        $cleanP = ($prt.Trim() -replace '^[A-Za-z0-9]+://', '').TrimEnd('/')
                        if ($cleanP -match '^(\d{1,5})$') { $testProxy = "127.0.0.1:$($Matches[1])"; $summary = "本机端口 $($Matches[1])" }
                        elseif ($cleanP -match '^([^:]+):(\d{1,5})$') { $h = $Matches[1]; if ($h -in @('localhost','host.docker.internal')) { $h = '127.0.0.1' }; $testProxy = "${h}:$($Matches[2])"; $summary = $testProxy }
                        else { throw '端口格式无效' }
                    }
                    $code = & $curl -s -o NUL -m 9 -w '%{http_code}' --socks5-hostname $testProxy 'https://www.gstatic.com/generate_204' 2>$null
                    if ($code -ne '204') { throw '隧道连接超时或端口未连通' }
                    $gRaw = (& $curl -fsSL -m 6 --socks5-hostname $testProxy 'https://ipinfo.io/json' 2>$null) -join "`n"
                    if (-not $gRaw) { $gRaw = (& $curl -fsSL -m 6 --socks5-hostname $testProxy 'https://get.geojs.io/v1/ip/geo.json' 2>$null) -join "`n" }
                    $go = $gRaw | ConvertFrom-Json
                    $ip = [string]$go.ip
                    $cc = (if ($go.country -and $go.country.Length -eq 2) { [string]$go.country } else { [string]$go.country_code }).ToUpperInvariant()
                    $tz = [string]$go.timezone
                    $ct = if ($go.city -and $go.region -and $go.city -ne $go.region) { "$($go.city), $($go.region)" } else { [string]$go.city }
                    $unsup = ($cc -in $UnsupportedCountries)
                    $lang = if ($cc -in @('US','GB','SG','AU','CA','HK','IE','NZ')) { "en_${cc}.UTF-8" } elseif ($tz -match '^Europe/') { 'en_GB.UTF-8' } else { 'en_US.UTF-8' }
                    Send-JsonResponse $stream '200 OK' @{
                        ok = $true; reachable = $true; summary = $summary; ip = $ip; country = $cc; country_cn = $cc;
                        city = $ct; timezone = $tz; lang = $lang; claude_supported = (-not $unsup)
                    }
                } catch {
                    Send-JsonResponse $stream '200 OK' @{ ok = $false; reachable = $false; error = $_.Exception.Message }
                } finally {
                    if ($bName) { try { docker rm -f $bName *> $null } catch { } }
                    if ($tmpMix) { Remove-Item -LiteralPath $tmpMix -Force -ErrorAction SilentlyContinue }
                }
                $client.Close(); continue
            }

            if ($path -eq '/api/adopt-volume') {
                $vol = [string]$jb.volume; $nm = ([string]$jb.name).Trim()
                $slug = if ($nm -and $nm -ne 'default') { Get-UniqueInstanceName $nm } else { $nm }
                $err = ''
                if ($vol -notmatch '^[A-Za-z0-9_.\-]+$') { $err = '数据卷名称无效' }
                elseif (-not $nm) { $err = '请输入环境名称' }
                elseif (-not $slug) { $err = (Get-NeedDockerMessage) }
                elseif ((docker ps -aq --filter "volume=$vol" 2>$null) -or @(Get-LocalEnvFiles | Where-Object { (Read-EnvMap $_)['DATA_VOLUME'] -eq $vol }).Count -gt 0) {
                    $err = "数据卷 $vol 已被另一套环境使用，不能重复认领"
                }
                if ($err) {
                    Send-JsonResponse $stream '200 OK' @{ ok = $false; error = $err }
                    $client.Close(); continue
                }
                if ($nm -eq 'default') {
                    Write-EnvKey (Join-Path $Root '.env') 'DATA_VOLUME' $vol
                    Write-EnvKey (Join-Path $Root '.env') 'BOX_NOTE' "认领自历史数据卷 $vol"
                } else {
                    try { $port = Get-FreeDesktopPort }
                    catch {
                        Send-JsonResponse $stream '200 OK' @{ ok = $false; error = '无法检查端口占用，请确认 Docker 已启动后重试' }
                        $client.Close(); continue
                    }
                    $dir = Join-Path $Root "instances\$slug"
                    New-Item -ItemType Directory -Force -Path $dir | Out-Null
                    $base = [IO.File]::ReadAllLines((Join-Path $Root '.env')) -notmatch '^(BOX_EXTRA_PORTS|BOX_DIRS_SET)='
                    [IO.File]::WriteAllText((Join-Path $dir '.env'), (($base -join "`n") + "`n"), (New-Object Text.UTF8Encoding($false)))
                    $baseSb = if (Test-Path -LiteralPath (Join-Path $Root 'proxy\sing-box.json')) { Join-Path $Root 'proxy\sing-box.json' } else { Join-Path $Root 'proxy\sing-box.json.example' }
                    Copy-Item -LiteralPath $baseSb -Destination (Join-Path $dir 'sing-box.json') -Force
                    Write-EnvKey (Join-Path $dir '.env') 'DATA_VOLUME' $vol
                    Write-EnvKey (Join-Path $dir '.env') 'SINGBOX_CONFIG' "./instances/$slug/sing-box.json"
                    Write-EnvKey (Join-Path $dir '.env') 'DESKTOP_PORT' "$port"
                    Write-EnvKey (Join-Path $dir '.env') 'BOX_DISPLAY_NAME' $nm
                    # 不沿用默认环境的身份与地区：主机名首次启动时生成，地区按出口重新锁定
                    foreach ($k in @('BOX_HOSTNAME', 'DATA_DIR', 'BOX_CITY', 'BOX_LOCKED_IP')) { Write-EnvKey (Join-Path $dir '.env') $k '' }
                    foreach ($k in @('BOX_COUNTRY', 'BOX_TZ', 'BOX_LANG')) { Write-EnvKey (Join-Path $dir '.env') $k 'auto' }
                    Write-EnvKey (Join-Path $dir '.env') 'BOX_NOTE' "认领自历史数据卷 $vol"
                }
                Send-JsonResponse $stream '200 OK' @{ ok = $true }
                $client.Close(); continue
            }

            if ($path -eq '/api/rename') {
                $inst = [string]$jb.instance
                $disp = ([string]$jb.display_name).Trim()
                if (-not $disp) {
                    Send-JsonResponse $stream '200 OK' @{ ok = $false; error = '环境名称不能为空' }
                } else {
                    $ef = if ($inst -eq 'default') { Join-Path $Root '.env' } else { Join-Path $Root "instances\$inst\.env" }
                    Write-EnvKey $ef 'BOX_DISPLAY_NAME' $disp
                    if ($null -ne $jb.note) { Write-EnvKey $ef 'BOX_NOTE' ([string]$jb.note) }
                    Send-JsonResponse $stream '200 OK' @{ ok = $true; display_name = $disp }
                }
                $client.Close(); continue
            }

            if ($path -eq '/api/start-docker') {
                $exe = Get-DockerDesktopExe
                try {
                    if (-not $exe) { throw '没有找到 Docker Desktop，请先下载安装，或从开始菜单手动打开' }
                    Start-Process -FilePath $exe | Out-Null
                    Send-JsonResponse $stream '200 OK' @{ ok = $true }
                } catch { Send-JsonResponse $stream '200 OK' @{ ok = $false; error = $_.Exception.Message } }
                $client.Close(); continue
            }

            if ($path -eq '/api/install-wsl') {
                try {
                    Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -InstallWsl" | Out-Null
                    Send-JsonResponse $stream '200 OK' @{ ok = $true }
                } catch { Send-JsonResponse $stream '200 OK' @{ ok = $false; error = '没有得到管理员许可，WSL 2 没有安装。请再点一次，并在系统弹窗里点「是」' } }
                $client.Close(); continue
            }

            if ($path -eq '/api/create') {
                $rawTitle = if ($jb.display_name) { ([string]$jb.display_name).Trim() } else { ([string]$jb.name).Trim() }
                $nm = Get-UniqueInstanceName $rawTitle
                if (-not $nm) {
                    Send-JsonResponse $stream '200 OK' @{ ok = $false; error = (Get-NeedDockerMessage) }
                    $client.Close(); continue
                }
                $tArgs = @('-File', $GoldCagePs1, '-Action', 'new-instance', '-Instance', $nm, '-Auto')
                if (-not $jb.hostrun) { $tArgs += '-PureIsolation' }
                if ($jb.mode -eq 'node') {
                    $tArgs += @('-Node', [string]$jb.node_url)
                    if ($jb.sub_node) { $tArgs += @('-SubNode', [string]$jb.sub_node) }
                } else {
                    $tArgs += @('-Proxy', [string]$jb.port)
                }
                # 名称和备注由新建脚本自己写入，避免两个进程同时改 .env
                $env:GC_NEW_DISPLAY_NAME = $rawTitle; $env:GC_NEW_NOTE = [string]$jb.note
                $tid = Start-LauncherTask $tArgs
                $env:GC_NEW_DISPLAY_NAME = $null; $env:GC_NEW_NOTE = $null
                # 等配置写好再返回，下一次新建才能看到这套占用的标识和端口
                $ef = Join-Path $Root "instances\$nm\.env"
                for ($i = 0; $i -lt 60; $i++) {
                    if ((Read-EnvMap $ef)['DATA_VOLUME'] -eq "desktop-${nm}_config") { break }
                    if (Test-Path -LiteralPath (Join-Path $TaskDir "$tid.exit")) { break }   # 任务已失败退出，不必再等
                    Start-Sleep -Milliseconds 250
                }
                Send-JsonResponse $stream '200 OK' @{ ok = $true; name = $nm; display_name = $rawTitle; task_id = $tid }
                $client.Close(); continue
            }

            if ($path -eq '/api/update-outlet') {
                $inst = [string]$jb.instance
                $ef = if ($inst -eq 'default') { Join-Path $Root '.env' } else { Join-Path $Root "instances\$inst\.env" }
                if ($jb.display_name) { Write-EnvKey $ef 'BOX_DISPLAY_NAME' ([string]$jb.display_name).Trim() }
                Write-EnvKey $ef 'BOX_NOTE' ([string]$jb.note)
                $outletOf = { $m = Read-EnvMap $ef; @('PROXY_MODE', 'PROXY_PORT', 'PROXY_NODE_URL', 'PROXY_SUB_NODE' | ForEach-Object { [string]$m[$_] }) -join '|' }
                $oldOutlet = & $outletOf
                if ($jb.mode -eq 'node') {
                    Write-EnvKey $ef 'PROXY_MODE' 'node'
                    Write-EnvKey $ef 'PROXY_NODE_URL' ([string]$jb.node_url)
                    Write-EnvKey $ef 'PROXY_SUB_NODE' ([string]$jb.sub_node)
                    Write-EnvKey $ef 'PROXY_URL' ''
                } else {
                    Write-EnvKey $ef 'PROXY_MODE' 'port'
                    Write-EnvKey $ef 'PROXY_PORT' ([string]$jb.port)
                    Write-EnvKey $ef 'PROXY_NODE_URL' ''
                    Write-EnvKey $ef 'PROXY_SUB_NODE' ''
                }
                $em = Read-EnvMap $ef
                $sbRel = if ($em['SINGBOX_CONFIG']) { $em['SINGBOX_CONFIG'] } elseif ($inst -eq 'default') { './proxy/sing-box.json' } else { "./instances/$inst/sing-box.json" }
                $apFile = Join-Path (Split-Path -Parent (Join-Path $Root (($sbRel -replace '^\./','') -replace '/','\'))) '.proxy-applied'
                Remove-Item -LiteralPath $apFile -Force -ErrorAction SilentlyContinue
                if (Test-DesktopRunning $inst) {
                    # 运行中：立即切换。用户主动换的出口，新 IP 直接作为锁定记录（不支持的地区仍会拦下）
                    $env:GC_ACCEPT_IP = 'any'
                    $tid = Start-LauncherTask @('-File', $GoldCagePs1, '-Action', 'start', '-Instance', $inst, '-Auto')
                    $env:GC_ACCEPT_IP = $null
                    Send-JsonResponse $stream '200 OK' @{ ok = $true; task_id = $tid }
                } else {
                    # 停着的只保存。换了出口就让旧 IP 作废，下次启动按新出口重新锁定
                    if ((& $outletOf) -ne $oldOutlet) { Write-EnvKey $ef 'BOX_LOCKED_IP' '' }
                    Send-JsonResponse $stream '200 OK' @{ ok = $true }
                }
                $client.Close(); continue
            }

            if ($path -eq '/api/action') {
                $inst = [string]$jb.instance; $act = [string]$jb.action; $same = [bool]$jb.same_window
                $prefix = Get-ProjectPrefix
                $proj = if ($inst -eq 'default') { $prefix } else { "$prefix-$inst" }
                $ef = if ($inst -eq 'default') { Join-Path $Root '.env' } else { Join-Path $Root "instances\$inst\.env" }
                $em = Read-EnvMap $ef
                $prt = if ($em['DESKTOP_PORT']) { $em['DESKTOP_PORT'] } elseif ($prefix -eq 'goldcage-author') { '3317' } else { '3000' }

                if ($act -eq 'start' -or $act -eq 'restart') {
                    # 重启 = 先停止再走一遍启动流程（会重新核验出口 IP）
                    if ($act -eq 'restart') { & docker compose -p $proj --env-file $ef -f compose.yaml stop *> $null }
                    if ($act -eq 'restart' -and (Test-DesktopRunning $inst)) {
                        Send-JsonResponse $stream '200 OK' @{ ok = $false; error = '桌面没有停止成功，请稍后再试，或先重启 Docker' }
                        $client.Close(); continue
                    }
                    # accept_ip：用户在弹窗里确认接受的新出口 IP
                    $env:GC_ACCEPT_IP = if ([string]$jb.accept_ip -match '^[0-9A-Fa-f.:]+$') { [string]$jb.accept_ip } else { $null }
                    $tid = Start-LauncherTask @('-File', $GoldCagePs1, '-Action', 'start', '-Instance', $inst, '-Auto')
                    $env:GC_ACCEPT_IP = $null
                    Send-JsonResponse $stream '200 OK' @{ ok = $true; task_id = $tid }
                } elseif ($act -eq 'stop') {
                    & docker compose -p $proj --env-file $ef -f compose.yaml stop *> $null
                    Send-JsonResponse $stream '200 OK' @{ ok = $true }
                } elseif ($act -eq 'open') {
                    $geo = Get-DesktopExit $proj $ef
                    $locked = [string]$em['BOX_LOCKED_IP']
                    if ($geo) {
                        $ip = $geo.ip; $cc = $geo.cc; $tz = $geo.tz; $ct = $geo.city
                        if ($cc -in $UnsupportedCountries) {
                            Send-JsonResponse $stream '200 OK' @{ ok = $true; blocked = $true; reason = 'unsupported_region'; url = "http://127.0.0.1:$prt"; locked_ip = $locked; current_ip = $ip; current_country = $cc; current_city = $ct; current_tz = $tz }
                        } elseif ($locked -and $ip -and $ip -ne $locked) {
                            Send-JsonResponse $stream '200 OK' @{ ok = $true; blocked = $true; reason = 'ip_changed'; url = "http://127.0.0.1:$prt"; locked_ip = $locked; current_ip = $ip; current_country = $cc; current_city = $ct; current_tz = $tz }
                        } else {
                            Send-JsonResponse $stream '200 OK' @{ ok = $true; opened = $true; url = "http://127.0.0.1:$prt" }
                        }
                    } else {
                        Send-JsonResponse $stream '200 OK' @{ ok = $true; blocked = $true; reason = 'probe_failed'; url = "http://127.0.0.1:$prt"; locked_ip = $locked; current_ip = ''; current_country = ''; current_city = ''; current_tz = '' }
                    }
                } elseif ($act -eq 'accept-ip-and-open') {
                    if ($jb.new_ip -and ([string]$jb.country) -notin $UnsupportedCountries) {
                        Write-EnvKey $ef 'BOX_LOCKED_IP' ([string]$jb.new_ip)
                    }
                    Send-JsonResponse $stream '200 OK' @{ ok = $true; opened = $true; url = "http://127.0.0.1:$prt" }
                } elseif ($act -eq 'open-window') {
                    # 独立应用窗口，无标签栏和地址栏；出口核验由前端先调 open 完成
                    try {
                        Open-AppWindow "http://127.0.0.1:$prt" '1440,900'
                        Send-JsonResponse $stream '200 OK' @{ ok = $true; launched = $true }
                    } catch {
                        Send-JsonResponse $stream '200 OK' @{ ok = $false; error = "打开桌面窗口失败：$($_.Exception.Message)" }
                    }
                } elseif ($act -eq 'claude-terminal') {
                    Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoExit', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $GoldCagePs1 + '"'), '-Action', 'claude', '-Instance', $inst) | Out-Null
                    Send-JsonResponse $stream '200 OK' @{ ok = $true }
                } elseif ($act -eq 'box-check') {
                    $out = (& docker compose -p $proj --env-file $ef -f compose.yaml exec -T -u root desktop /usr/local/bin/box-check 2>&1) -join "`n"
                    Send-JsonResponse $stream '200 OK' @{ ok = $true; output = $out }
                } elseif ($act -eq 'delete') {
                    if (([string]$jb.confirm_name) -ne $inst) {
                        Send-JsonResponse $stream '200 OK' @{ ok = $false; error = '环境名确认不一致' }
                    } elseif ((Get-DockerInfo) -notmatch '\|') {
                        Send-JsonResponse $stream '200 OK' @{ ok = $false; error = '请先启动 Docker，再删除环境' }
                    } else {
                        & docker compose -p $proj --env-file $ef -f compose.yaml down *> $null
                        if ($inst -eq 'default' -and (docker ps -aq --filter 'label=com.docker.compose.project=claudebox' 2>$null)) { & docker compose -p claudebox --env-file $ef -f compose.yaml down *> $null }
                        if ($em['DATA_VOLUME']) { docker volume rm $em['DATA_VOLUME'] *> $null }
                        # 容器或数据卷没删掉时不能删配置，否则剩下的东西就没有入口可管了
                        $left = [bool](docker ps -aq --filter "label=com.docker.compose.project=$proj" 2>$null)
                        if (-not $left -and $em['DATA_VOLUME']) { docker volume inspect $em['DATA_VOLUME'] *> $null; $left = ($LASTEXITCODE -eq 0) }
                        if ($left) {
                            Send-JsonResponse $stream '200 OK' @{ ok = $false; error = '容器或数据卷没有删除成功，配置已保留，请重试' }
                            $client.Close(); continue
                        }
                        if ($inst -eq 'default') {
                            # 默认环境的配置在项目根目录：恢复成没配置过的样子，只保留 LICENSE_KEY
                            foreach ($f in @('.env', '.settings-pending', '.settings-old', 'compose.ports.yaml', 'proxy\sing-box.json', 'proxy\.proxy-applied')) { Remove-Item -LiteralPath (Join-Path $Root $f) -Force -ErrorAction SilentlyContinue }
                            if ($em['LICENSE_KEY']) {
                                Copy-Item -LiteralPath (Join-Path $Root '.env.example') -Destination $ef -Force
                                Write-EnvKey $ef 'LICENSE_KEY' $em['LICENSE_KEY']
                            }
                        } else {
                            Remove-Item -LiteralPath (Join-Path $Root "instances\$inst") -Recurse -Force -ErrorAction SilentlyContinue
                        }
                        Send-JsonResponse $stream '200 OK' @{ ok = $true }
                    }
                }
                $client.Close(); continue
            }
        }

        Send-JsonResponse $stream '404 Not Found' @{ ok = $false; error = 'Not found' }
        $client.Close()
    } catch {
        if ($client) { try { $client.Close() } catch { } }
    }
}
