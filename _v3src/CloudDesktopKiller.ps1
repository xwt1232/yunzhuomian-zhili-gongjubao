# ============================================================
#  锐捷云桌面 完全治理工具 v3.3（U盘便携版）
#  覆盖：RG-CloudManagerRemote + RG-APPL + RCC-Guest-Tool 三套件
#  用法：双击「双击运行.bat」，菜单选择操作
#  原则：全部改动可逆（菜单2恢复），破坏性操作前提示确认
# ============================================================
#Requires -Version 5.1
$ErrorActionPreference = 'SilentlyContinue'

# ---- 云桌面（教学管理）----
$cmSvcs    = 'CloudManagerDaemon','CloudManagerMaintenance','CMBtTracker','CMDriver'
$cmFw      = 'RG-CloudManagerRemote_Launcher','RG-CloudManagerRemote_Service','RG-CloudManagerRemote_Upgrader'
$cmDir     = 'C:\Program Files (x86)\RG-CloudManagerRemote'
# ---- RG-APPL（应用分层，云桌面的底层依赖）----
$apSvcs    = 'ApplService','LogonNotify','PrinterNotify'
$apSvcsExt = 'RegFilter','VDFileFilter'          # minifilter 驱动服务
$apDrvs    = 'applayer_control','applockerfltr'  # 内核驱动服务
$apDir     = 'C:\Program Files (x86)\RG-APPL'
# ---- RCC-Guest-Tool（VDI/VOI Guest 组件：rjservice 自保护、拉起 RJAgent/ESTRAToolUI）----
$rccSvcs   = 'rjservice','ESTRemoteService'
$rccDrvs   = 'RjUsbFilter','dfmirage'            # USB 过滤 + 屏幕镜像驱动
$rccFw     = 'ESTService_FireWall'
$rccDir    = 'C:\Program Files (x86)\RCC-Guest-Tool'
# ---- 汇总 ----
$allSvcs = $cmSvcs + $apSvcs + $apSvcsExt + $apDrvs + $rccSvcs + $rccDrvs
$runKeys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run',
           'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run',
           'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'
$daemonIni = Join-Path $cmDir 'data\daemon.ini'
$daemonBak = Join-Path $cmDir 'data\daemon.ini.disabled'
$baseFile  = Join-Path $PSScriptRoot 'baseline_state.json'
$wolKw     = '*WakeOnMagicPacket','*WakeOnPattern','S5WakeOnLan'
# 已确认的原厂 Start 值（没有 baseline_state.json 时兜底；4 个 RG-APPL 驱动原值未记录）
$knownFactory = @{
    CloudManagerDaemon=2; CloudManagerMaintenance=2; CMBtTracker=3; CMDriver=3
    ApplService=2; LogonNotify=2; PrinterNotify=2
    rjservice=2; ESTRemoteService=3; RjUsbFilter=3; dfmirage=1
}

function Test-Admin {
    $id=[Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
function Get-StartCode { param($n) (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\$n" -ErrorAction SilentlyContinue).Start }

function Save-Baseline {
    if(Test-Path $baseFile){ return }
    $now4 = @($allSvcs | Where-Object { (Get-StartCode $_) -eq 4 }).Count
    if($now4 -gt 0){
        Write-Host "   [提示] 已有 $now4 个服务/驱动是禁用状态，当前值不能当原厂基线 → 本次不写 baseline_state.json" -ForegroundColor Yellow
        return
    }
    $svc = @{}
    foreach($n in $allSvcs){ $v = Get-StartCode $n; if($null -ne $v){ $svc[$n] = [int]$v } }
    $fw = @{}
    foreach($r in ($cmFw + $rccFw)){
        $x = Get-NetFirewallRule -DisplayName $r -ErrorAction SilentlyContinue
        if($x){ $fw[$r] = @{ action="$($x.Action)"; enabled="$($x.Enabled)" } }
    }
    $k64 = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Windows'
    $k32 = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows NT\CurrentVersion\Windows'
    $ai = @{ native = (Get-ItemProperty $k64 -ErrorAction SilentlyContinue).LoadAppInit_DLLs;
             wow    = (Get-ItemProperty $k32 -ErrorAction SilentlyContinue).LoadAppInit_DLLs }
    $wol = @()
    $allp = Get-NetAdapterAdvancedProperty -ErrorAction SilentlyContinue | Where-Object { $wolKw -contains $_.RegistryKeyword }
    foreach($p in $allp){ $wol += @{ name="$($p.Name)"; keyword="$($p.RegistryKeyword)"; value=(@($p.RegistryValue) -join ',') } }
    $b = [ordered]@{ created=(Get-Date -Format 'yyyy-MM-dd HH:mm:ss'); services=$svc; fw=$fw; appinit=$ai; wol=$wol }
    try {
        $b | ConvertTo-Json -Depth 6 | Set-Content -Path $baseFile -Encoding UTF8 -ErrorAction Stop
        Write-Host "   [OK] 已保存原厂基线 -> baseline_state.json (服务 $($svc.Count) 项 / 防火墙 $($fw.Count) 条 / WOL $($wol.Count) 项)" -ForegroundColor Green
    } catch { Write-Host "   [提示] 基线保存失败: $($_.Exception.Message)" -ForegroundColor Yellow }
}
function Restore-Baseline {
    param($B)
    $map = @{0='boot';1='system';2='auto';3='demand';4='disabled'}
    foreach($n in $allSvcs){
        $v = $B.services.$n
        if($null -eq $v){ continue }
        $v = [int]$v
        & "$env:SystemRoot\System32\sc.exe" config $n start= $map[$v] | Out-Null
        $c = Get-StartCode $n
        if($c -eq $v){ Write-Host "   [OK] $n -> $($map[$v]) (原值 $v)" -ForegroundColor Green }
        else { Write-Host "   [失败] $n 应为 $v 现 $c" -ForegroundColor Red }
    }
    foreach($p in $B.fw.PSObject.Properties){
        $act = [string]$p.Value.action
        $en = ([string]$p.Value.enabled -eq 'True')
        try { Set-NetFirewallRule -DisplayName $p.Name -Action $act -Enabled $en -ErrorAction Stop } catch {}
    }
    Write-Host '   [OK] 防火墙规则已按基线还原' -ForegroundColor Green
    $k64 = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Windows'
    $k32 = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows NT\CurrentVersion\Windows'
    if($null -ne $B.appinit.native){ Set-ItemProperty -Path $k64 -Name 'LoadAppInit_DLLs' -Value ([int]$B.appinit.native) -Type DWord -ErrorAction SilentlyContinue }
    if($null -ne $B.appinit.wow){ Set-ItemProperty -Path $k32 -Name 'LoadAppInit_DLLs' -Value ([int]$B.appinit.wow) -Type DWord -ErrorAction SilentlyContinue }
    foreach($w in @($B.wol)){
        try { Set-NetAdapterAdvancedProperty -Name $w.name -RegistryKeyword $w.keyword -RegistryValue $w.value -ErrorAction Stop } catch {}
    }
    if(@($B.wol).Count -gt 0){ Write-Host "   [OK] WOL 已按基线还原 ($(@($B.wol).Count) 项)" -ForegroundColor Green }
}

function Stop-And-Disable {
    param([string[]]$Names)
    # 第一遍：先把本轮所有服务都发停止请求（不能边停边禁——活着的同伴守护会把禁用改回去）
    foreach($n in $Names){
        if($null -eq (Get-StartCode $n)){ Write-Host "   [$n 未安装，跳过]" -ForegroundColor DarkGray; continue }
        & "$env:SystemRoot\System32\sc.exe" failure $n reset= 0 actions= "" | Out-Null
        & "$env:SystemRoot\System32\sc.exe" stop $n | Out-Null
    }
    Start-Sleep -Milliseconds 800
    # 第二遍：逐个禁用，失败自动重试（sc config → 直接写注册表兜底）
    foreach($n in $Names){
        if($null -eq (Get-StartCode $n)){ continue }
        for($i=1; $i -le 3 -and (Get-StartCode $n) -ne 4; $i++){
            & "$env:SystemRoot\System32\sc.exe" config $n start= disabled | Out-Null
            Start-Sleep -Milliseconds 300
            if((Get-StartCode $n) -eq 4){ break }
            try { Set-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Services\$n" -Name Start -Value 4 -Type DWord -ErrorAction Stop } catch {}
            if((Get-StartCode $n) -eq 4){ break }
            Start-Sleep -Milliseconds 700
        }
        $c = Get-StartCode $n
        $s = (Get-Service $n -ErrorAction SilentlyContinue).Status
        if($c -eq 4){ Write-Host "   [OK] $n 已禁用 (状态:$s)" -ForegroundColor Green }
        else { Write-Host "   [失败] $n (Start=$c 状态:$s) —— 请回菜单再按 1 重跑一遍" -ForegroundColor Red }
    }
}
function Set-BlockRules {
    param([string[]]$RuleNames,[ValidateSet('Block','Allow')]$Action)
    foreach($r in $RuleNames){
        $rule = Get-NetFirewallRule -DisplayName $r -ErrorAction SilentlyContinue
        if(-not $rule){ Write-Host "   [$r 规则不存在，跳过]" -ForegroundColor DarkGray; continue }
        try{
            Set-NetFirewallRule -DisplayName $r -Action $Action -Enabled True -ErrorAction Stop
            Write-Host "   [OK] $r -> $Action" -ForegroundColor Green
        }catch{
            Write-Host "   [失败] $r : $($_.Exception.Message)" -ForegroundColor Red
        }
    }
}
function Disable-All {
    Write-Host ''
    Save-Baseline
    Write-Host '== 第1步：结束所有相关进程（先杀守护，避免互相拉起）==' -ForegroundColor Cyan
    $procs = Get-Process | Where-Object { $_.Path -like "$cmDir*" -or $_.Path -like "$apDir*" }
    foreach($p in $procs){
        Stop-Process -Id $p.Id -Force
        Write-Host "   [OK] 已结束 $($p.ProcessName) (pid=$($p.Id))" -ForegroundColor Green
    }
    if(-not $procs){ Write-Host '   无相关进程在运行' -ForegroundColor DarkGray }

    Write-Host ''
    Write-Host '== 第2步：禁用守护链（云桌面服务）==' -ForegroundColor Cyan
    Stop-And-Disable -Names $cmSvcs

    Write-Host ''
    Write-Host '== 第3步：禁用 RG-APPL（登录钩子 + 应用分层）==' -ForegroundColor Cyan
    Stop-And-Disable -Names ($apSvcs + $apSvcsExt + $apDrvs)

    Write-Host ''
    Write-Host '== 第3.5步：禁用 RCC-Guest-Tool（rjservice 自保护 + 远程协助通道）==' -ForegroundColor Cyan
    Stop-And-Disable -Names $rccSvcs
    Stop-And-Disable -Names $rccDrvs
    # rjservice 停掉后其子进程 RJAgent/ESTRAToolUI/RJvMsgDisp 一并结束
    Get-Process | Where-Object { $_.Path -like "$rccDir*" } | Stop-Process -Force

    Write-Host ''
    Write-Host '== 第3.6步：关闭 AppInit_DLLs 全局注入（RCD_AppInit.dll）==' -ForegroundColor Cyan
    foreach($k in 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Windows',
                   'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows NT\CurrentVersion\Windows'){
        if((Get-ItemProperty $k -ErrorAction SilentlyContinue).LoadAppInit_DLLs -eq 1){
            Set-ItemProperty -Path $k -Name 'LoadAppInit_DLLs' -Value 0 -Type DWord
            Write-Host "   [OK] $k LoadAppInit_DLLs -> 0" -ForegroundColor Green
        }
    }

    Write-Host ''
    Write-Host '== 第3.7步：关闭网卡 WOL（防 magic packet 网络唤醒）==' -ForegroundColor Cyan
    Get-NetAdapter -ErrorAction SilentlyContinue | ForEach-Object {
        foreach($kw in $wolKw){
            Set-NetAdapterAdvancedProperty -Name $_.Name -RegistryKeyword $kw -RegistryValue 0 -ErrorAction SilentlyContinue
        }
    }
    Write-Host '   [OK] 所有网卡的 魔术封包/样式比对/S5 唤醒 已尝试关闭' -ForegroundColor Green

    Write-Host ''
    Write-Host '== 第4步：封堵远程通道（防火墙入站全部 Block，防远程拉起/WOL）==' -ForegroundColor Cyan
    Set-BlockRules -RuleNames $cmFw -Action Block
    Set-BlockRules -RuleNames $rccFw -Action Block
    # 额外加一条显式 Block：程序范围 Any，专门挡 CMService 系列可能的网络唤醒
    $wolRule = Get-NetFirewallRule -DisplayName 'RG-CM_Block_All_Inbound' -ErrorAction SilentlyContinue
    if(-not $wolRule){
        New-NetFirewallRule -DisplayName 'RG-CM_Block_All_Inbound' -Direction Inbound -Action Block `
            -RemoteAddress 10.168.0.0/16 -Profile Any | Out-Null
        Write-Host '   [OK] 新增入站封锁规则: RG-CM_Block_All_Inbound (教学网段 10.168/16 全端口入站阻止)' -ForegroundColor Green
    }

    Write-Host ''
    Write-Host '== 第5步：拆守护配置（daemon.ini 禁用客户端拉起）==' -ForegroundColor Cyan
    if(Test-Path $daemonIni){
        if(-not (Test-Path $daemonBak)){
            Copy-Item $daemonIni $daemonBak -Force
            Write-Host '   [OK] 已备份 daemon.ini -> daemon.ini.disabled' -ForegroundColor Green
        }
        # 把 client 段拉起目标改成无效路径，即使服务被意外启动也拉不起来
        $ini = Get-Content $daemonIni -Raw
        $ini = $ini -replace [regex]::Escape('path=C:/Program Files (x86)/RG-CloudManagerRemote/CMLauncher.exe'),'path=C:/DISABLED_CMLauncher.exe'
        $ini = $ini -replace [regex]::Escape('args=C:/Program Files (x86)/RG-CloudManagerRemote/CMLauncher.exe'),'args=C:/DISABLED_CMLauncher.exe'
        $ini = $ini -replace [regex]::Escape('path=C:/Program Files (x86)/RG-CloudManagerRemote/CMUpgrader.exe'),'path=C:/DISABLED_CMUpgrader.exe'
        $ini = $ini -replace 'poweron=true','poweron=false'
        [IO.File]::WriteAllText($daemonIni,$ini,[Text.Encoding]::ASCII)
        Write-Host '   [OK] daemon.ini 已改写（拉起路径失效 + poweron=false）' -ForegroundColor Green
    } else { Write-Host '   daemon.ini 不存在，跳过' -ForegroundColor DarkGray }

    Write-Host ''
    Write-Host '== 第6步：清理 Run 自启与注册表卸载入口残留 ==' -ForegroundColor Cyan
    foreach($k in $runKeys){
        if(Test-Path $k){
            (Get-ItemProperty $k).PSObject.Properties | Where-Object { "$($_.Value)" -match 'RG-Cloud|RG-APPL' } | ForEach-Object {
                Remove-ItemProperty -Path $k -Name $_.Name
                Write-Host "   [OK] 已删除 Run 项: $($_.Name)" -ForegroundColor Green
            }
        }
    }

    Write-Host ''
    $bad = $allSvcs | Where-Object { (Get-StartCode $_) -ne 4 }
    if($bad){ Write-Host ("   [注意] 还有未禁用的: " + ($bad -join ', ') + " → 回菜单再按 1 重跑一遍") -ForegroundColor Red }
    else { Write-Host '   [复核] 全部服务/驱动已 Disabled' -ForegroundColor Green }
    Write-Host ''
    Write-Host '完全治理完成。' -ForegroundColor Yellow
    Write-Host '远程拉起、开机自启、登录钩子、守护互拉已全部断开。' -ForegroundColor Yellow
    Write-Host '如需上课被教师端控制，运行菜单 2 可完整恢复。' -ForegroundColor DarkGray
}
function Enable-All {
    Write-Host ''
    Write-Host '== 恢复：按基线还原服务 + 防火墙 + AppInit + WOL + daemon.ini ==' -ForegroundColor Cyan
    $b = $null
    if(Test-Path $baseFile){ try { $b = Get-Content $baseFile -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $b = $null } }
    if($b){
        Write-Host "   使用原厂基线: $baseFile (保存于 $($b.created))" -ForegroundColor Cyan
        Restore-Baseline $b
    } else {
        Write-Host '   [提示] 没有 baseline_state.json，只能按“已知原厂默认值”恢复（4 个 RG-APPL 驱动原值未记录）' -ForegroundColor Yellow
        $map = @{0='boot';1='system';2='auto';3='demand';4='disabled'}
        foreach($n in $allSvcs){
            if($null -eq (Get-StartCode $n)){ continue }
            $v = 3; if($knownFactory.ContainsKey($n)){ $v = $knownFactory[$n] }
            & "$env:SystemRoot\System32\sc.exe" config $n start= $map[$v] | Out-Null
            $c = Get-StartCode $n
            if($c -eq $v){ Write-Host "   [OK] $n -> $($map[$v])" -ForegroundColor Green }
            else { Write-Host "   [失败] $n (Start=$c)" -ForegroundColor Red }
        }
        Set-BlockRules -RuleNames $cmFw -Action Allow
        Set-BlockRules -RuleNames $rccFw -Action Allow
        foreach($k in 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Windows',
                       'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows NT\CurrentVersion\Windows'){
            Set-ItemProperty -Path $k -Name 'LoadAppInit_DLLs' -Value 1 -Type DWord -ErrorAction SilentlyContinue
        }
        Write-Host '   [OK] AppInit_DLLs 已恢复（原厂 LoadAppInit=1）' -ForegroundColor Green
    }
    Remove-NetFirewallRule -DisplayName 'RG-CM_Block_All_Inbound' -ErrorAction SilentlyContinue
    Write-Host '   [OK] 已删除附加封锁规则 RG-CM_Block_All_Inbound' -ForegroundColor Green
    if(Test-Path $daemonBak){
        Copy-Item $daemonBak $daemonIni -Force
        Write-Host '   [OK] daemon.ini 已还原' -ForegroundColor Green
    }
    Write-Host '恢复完成。' -ForegroundColor Yellow
}
function Show-Status {
    Write-Host ''
    Write-Host '========= 当前状态 =========' -ForegroundColor Cyan
    Write-Host '-- 服务（4=已禁用 3=手动 2=自动）--' -ForegroundColor White
    $disabledCount = 0
    foreach($n in $allSvcs){
        $c = Get-StartCode $n
        if($null -eq $c){ continue }
        if($c -eq 4){ $disabledCount++ }
        $s = (Get-Service $n -ErrorAction SilentlyContinue).Status
        $tag = @{ '4'='已禁用'; '3'='手动'; '2'='自动'; '0'='引导'; '1'='系统' }["$c"]
        $st  = if($s){"$s"}else{'-'}
        "   {0,-22} {1,-6} {2}" -f $n,$tag,$st
    }
    Write-Host ("   已禁用 {0}/{1}" -f $disabledCount,$allSvcs.Count) -ForegroundColor $(if($disabledCount -eq $allSvcs.Count){'Green'}else{'Yellow'})
    Write-Host '-- 防火墙 --' -ForegroundColor White
    foreach($r in ($cmFw + $rccFw + 'RG-CM_Block_All_Inbound')){
        $rule = Get-NetFirewallRule -DisplayName $r -ErrorAction SilentlyContinue
        if($rule){ "   {0,-38} {1}" -f $r,$rule.Action }
    }
    Write-Host '-- 全局注入 --' -ForegroundColor White
    $ai = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Windows' -ErrorAction SilentlyContinue).LoadAppInit_DLLs
    "   LoadAppInit_DLLs = $ai   (0=已关闭，1=原厂)"
    Write-Host '-- daemon.ini --' -ForegroundColor White
    if(Test-Path $daemonIni){
        $raw = Get-Content $daemonIni -Raw
        $broken = $raw -match 'DISABLED_CMLauncher' -and $raw -match 'poweron=false'
        if($broken){ Write-Host '   已拆守护（拉起路径失效）' -ForegroundColor Green }
        else { Write-Host '   原始状态（守护可用）' -ForegroundColor Yellow }
    }
    Write-Host '-- 原厂基线 --' -ForegroundColor White
    if(Test-Path $baseFile){ $bf=Get-Item $baseFile; Write-Host "   baseline_state.json 已保存 ($($bf.LastWriteTime))" -ForegroundColor Green }
    else { Write-Host '   无（首次按 1 治理前会自动保存 baseline_state.json）' -ForegroundColor Yellow }
    Write-Host '-- 进程 --' -ForegroundColor White
    $procs = Get-Process | Where-Object { $_.Path -like "$cmDir*" -or $_.Path -like "$apDir*" -or $_.Path -like "$rccDir*" }
    if($procs){ $procs | ForEach-Object { "   运行中: $($_.ProcessName) (pid=$($_.Id))" } }
    else { Write-Host '   无相关进程' -ForegroundColor Green }
}
function Repair-Services {
    Write-Host ''
    Write-Host '== 只补漏：把 Start 还不是 4 的服务再禁一遍 ==' -ForegroundColor Cyan
    $bad = @($allSvcs | Where-Object { (Get-StartCode $_) -ne 4 })
    if($bad.Count -eq 0){ Write-Host '   全部已禁用，无需补漏。' -ForegroundColor Green; return }
    Write-Host ("   待补: " + ($bad -join ', ')) -ForegroundColor Yellow
    Stop-And-Disable -Names $bad
    $bad2 = @($allSvcs | Where-Object { (Get-StartCode $_) -ne 4 })
    if($bad2.Count -eq 0){ Write-Host '   [复核] 全部已禁用' -ForegroundColor Green }
    else { Write-Host ("   [仍失败] " + ($bad2 -join ', ') + ' — 先重启再按 1') -ForegroundColor Red }
}
function Uninstall-Files {
    Write-Host ''
    Write-Host '!! 即将彻底删除程序文件与服务注册。此操作不可逆（恢复只能重装）。' -ForegroundColor Red
    $c = Read-Host '确认请输入 YES'
    if($c -ne 'YES'){ Write-Host '已取消。' -ForegroundColor Yellow; return }
    Write-Host '>> 停止全部服务与进程...' -ForegroundColor Cyan
    Stop-And-Disable -Names $allSvcs
    Get-Process | Where-Object { $_.Path -like "$cmDir*" -or $_.Path -like "$apDir*" -or $_.Path -like "$rccDir*" } | Stop-Process -Force
    Write-Host '>> 删除服务注册...' -ForegroundColor Cyan
    foreach($n in $allSvcs){ & "$env:SystemRoot\System32\sc.exe" delete $n | Out-Null }
    Write-Host '>> 删除防火墙规则...' -ForegroundColor Cyan
    Set-BlockRules -RuleNames $cmFw -Action Block
    Remove-NetFirewallRule -DisplayName ($cmFw + $rccFw + 'RG-CM_Block_All_Inbound') -ErrorAction SilentlyContinue
    Write-Host '>> 删除程序目录...' -ForegroundColor Cyan
    foreach($d in $cmDir,$apDir,$rccDir){
        if(Test-Path $d){
            Remove-Item $d -Recurse -Force
            if(Test-Path $d){ Write-Host "   [失败] $d 有文件被占用，重启后再运行一次" -ForegroundColor Red }
            else{ Write-Host "   [OK] 已删除 $d" -ForegroundColor Green }
        }
    }
    Write-Host '彻底删除完成，重启后全部生效。' -ForegroundColor Yellow
}

if(-not (Test-Admin)){
    Write-Host '需要管理员权限，正在请求提权...' -ForegroundColor Yellow
    Start-Process PowerShell -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    exit
}

try {
    $logDir = Join-Path $PSScriptRoot 'logs'
    if(-not (Test-Path $logDir)){ New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
    Start-Transcript -Path (Join-Path $logDir ("run-{0}.log" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))) -Append | Out-Null
} catch {}

while($true){
    Clear-Host
    Write-Host '==================================================' -ForegroundColor Cyan
    Write-Host '   锐捷云桌面 完全治理工具 v3.3' -ForegroundColor Cyan
    Write-Host '==================================================' -ForegroundColor Cyan
    Show-Status
    Write-Host ''
    Write-Host '  [1] 完全治理（推荐）: 断守护+断钩子+封远程通道+拆自启'
    Write-Host '  [2] 恢复原厂        : 服务/防火墙/daemon.ini 全部还原'
    Write-Host '  [3] 刷新状态'
    Write-Host '  [4] 彻底删除程序文件和服务（不可逆！）'
    Write-Host '  [5] 只补漏：重试未禁用的服务（不改别的东西）'
    Write-Host '  [0] 退出'
    $choice = "$(Read-Host '请选择')".Trim()
    switch($choice){
        '1'{ Disable-All; Read-Host '按回车返回' }
        '2'{ Enable-All;  Read-Host '按回车返回' }
        '3'{ }
        '4'{ Uninstall-Files; Read-Host '按回车返回' }
        '5'{ Repair-Services; Read-Host '按回车返回' }
        '0'{ exit }
    }
}
