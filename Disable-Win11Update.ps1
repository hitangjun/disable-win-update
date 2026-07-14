<#
.SYNOPSIS
    Windows 11 永久关闭系统更新 - 组合方案脚本 (v4)
.DESCRIPTION
    通过注册表、服务、任务计划、防火墙规则等多种方式组合关闭 Windows 11 自动更新。
    同时提供一键恢复功能。
.NOTES
    必须以管理员身份运行！
    日期: 2026-07-09
#>

# ============================================================
#  检查管理员权限
# ============================================================
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "[错误] 请以管理员身份运行此脚本！" -ForegroundColor Red
    Write-Host "右键 PowerShell → 以管理员身份运行" -ForegroundColor Yellow
    pause
    exit 1
}

# ============================================================
#  检查执行策略
# ============================================================
$executionPolicy = Get-ExecutionPolicy
if ($executionPolicy -eq "Restricted" -or $executionPolicy -eq "AllSigned") {
    Write-Host "[警告] 当前执行策略为 '$executionPolicy'，脚本可能无法运行。" -ForegroundColor Yellow
    Write-Host "  建议执行: Set-ExecutionPolicy Bypass -Scope Process" -ForegroundColor Yellow
    $epConfirm = Read-Host "是否自动设置？(Y/N)"
    if ($epConfirm -eq 'Y') {
        Set-ExecutionPolicy Bypass -Scope Process -Force
        Write-Host "  [OK] 执行策略已临时设置为 Bypass" -ForegroundColor Green
    }
}

# ============================================================
#  检查 Windows 版本
# ============================================================
$osVersion = [System.Environment]::OSVersion.Version
if ($osVersion.Major -ne 10 -or $osVersion.Build -lt 22000) {
    Write-Host "[警告] 此脚本针对 Windows 11 设计，当前系统版本可能不兼容。" -ForegroundColor Yellow
    Write-Host "  当前版本: Build $($osVersion.Build)" -ForegroundColor DarkGray
    $continue = Read-Host "是否继续？(Y/N)"
    if ($continue -ne 'Y') { exit 0 }
}

# ============================================================
#  开启操作日志
# ============================================================
$logDir = if ($PSScriptRoot) { $PSScriptRoot } else { $env:TEMP }
$logFile = "$logDir\Win11UpdateManager_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
Start-Transcript -Path $logFile -Force -ErrorAction SilentlyContinue | Out-Null

# ============================================================
#  函数定义（必须在调用之前）
# ============================================================

function Disable-AllWindowsUpdates {
    Write-Host ""
    Write-Host ">>> 开始执行关闭更新组合方案..." -ForegroundColor Yellow
    Write-Host ""

    # 二次确认
    $confirm = Read-Host "确认要关闭 Windows 系统更新吗？(Y/N)"
    if ($confirm -ne 'Y') {
        Write-Host "操作已取消。" -ForegroundColor Gray
        return
    }

    $totalSteps = 8
    $completedSteps = 0
    $hasErrors = $false

    # --------------------------------------------------------
    #  步骤 1: 注册表 - 禁用自动更新
    # --------------------------------------------------------
    Write-Host ""
    Write-Host "[步骤 1/$totalSteps] 修改注册表 - 禁用自动更新..." -ForegroundColor Cyan

    $step1Ok = $true
    try {
        # 1a. 设置 NoAutoUpdate = 1（核心策略）
        $auPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU"
        if (-not (Test-Path $auPath)) {
            New-Item -Path $auPath -Force | Out-Null
        }
        Set-ItemProperty -Path $auPath -Name "NoAutoUpdate" -Value 1 -Type DWord -Force
        Write-Host "  [OK] NoAutoUpdate = 1" -ForegroundColor Green

        # 1b. 设置自动更新截止日期策略
        $wuPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate"
        if (-not (Test-Path $wuPath)) {
            New-Item -Path $wuPath -Force | Out-Null
        }
        Set-ItemProperty -Path $wuPath -Name "SetAutoUpdateDeadline" -Value 1 -Type DWord -Force
        Set-ItemProperty -Path $wuPath -Name "AutoUpdateDeadlineDays" -Value 0 -Type DWord -Force
        Write-Host "  [OK] AutoUpdateDeadline 策略已设置" -ForegroundColor Green

        # 1c. 禁用 Windows Update 服务（注册表层面）
        Set-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Services\wuauserv" -Name "Start" -Value 4 -Type DWord -Force
        Write-Host "  [OK] wuauserv 服务注册表 Start = 4 (禁用)" -ForegroundColor Green

        # 1d. 禁用 Update Orchestrator 服务
        $uoPath = "HKLM:\SYSTEM\CurrentControlSet\Services\UsoSvc"
        if (Test-Path $uoPath) {
            Set-ItemProperty -Path $uoPath -Name "Start" -Value 4 -Type DWord -Force
            Write-Host "  [OK] UsoSvc 服务注册表 Start = 4 (禁用)" -ForegroundColor Green
        }

        # 1e. 通过注册表直接禁用 WaaSMedicSvc（自愈服务，绕过服务管理器保护）
        $medicPath = "HKLM:\SYSTEM\CurrentControlSet\Services\WaaSMedicSvc"
        if (Test-Path $medicPath) {
            Set-ItemProperty -Path $medicPath -Name "Start" -Value 4 -Type DWord -Force
            Write-Host "  [OK] WaaSMedicSvc (自愈服务) 注册表 Start = 4 (禁用)" -ForegroundColor Green
        } else {
            Write-Host "  [跳过] WaaSMedicSvc 注册表项不存在" -ForegroundColor DarkGray
        }

        # 1f. 禁用 WaaSMedicSvc 的服务失败恢复（防止系统自动重启该服务）
        if (Test-Path $medicPath) {
            # 删除失败恢复动作：FailureActions 是属性而非子键，必须用 Get-ItemProperty 检查
            if (Get-ItemProperty -Path $medicPath -Name "FailureActions" -ErrorAction SilentlyContinue) {
                Remove-ItemProperty -Path $medicPath -Name "FailureActions" -Force -ErrorAction SilentlyContinue
            }
            # 同时通过 sc.exe 设置
            sc.exe failure WaaSMedicSvc reset= 0 actions= none 2>&1 | Out-Null
            Write-Host "  [OK] WaaSMedicSvc 恢复选项已清空" -ForegroundColor Green
        }

        # 1g. 设置"指定 Intranet 更新服务位置"指向本机（让更新检测失效）
        Set-ItemProperty -Path $wuPath -Name "UseWUServer" -Value 1 -Type DWord -Force
        Set-ItemProperty -Path $wuPath -Name "WUServer" -Value "http://127.0.0.1" -Type String -Force
        Set-ItemProperty -Path $wuPath -Name "WUStatusServer" -Value "http://127.0.0.1" -Type String -Force
        Write-Host "  [OK] 更新服务器指向 127.0.0.1（检测失效）" -ForegroundColor Green

        # 1h. 关闭 Windows Update 通知
        Set-ItemProperty -Path $auPath -Name "NoAUAsDefault" -Value 1 -Type DWord -Force
        Write-Host "  [OK] 关闭更新通知" -ForegroundColor Green

    } catch {
        Write-Host "  [失败] 注册表修改出错: $_" -ForegroundColor Red
        $step1Ok = $false
        $hasErrors = $true
    }
    if ($step1Ok) { $completedSteps++ }

    # --------------------------------------------------------
    #  步骤 2: 禁用 Windows Update 服务
    # --------------------------------------------------------
    Write-Host ""
    Write-Host "[步骤 2/$totalSteps] 禁用 Windows Update 相关服务..." -ForegroundColor Cyan

    $step2Ok = $true
    $services = @("wuauserv", "UsoSvc", "WaaSMedicSvc")
    foreach ($svc in $services) {
        try {
            $svcInfo = Get-Service -Name $svc -ErrorAction SilentlyContinue
            if ($svcInfo) {
                Stop-Service -Name $svc -Force -ErrorAction SilentlyContinue
                Set-Service -Name $svc -StartupType Disabled -ErrorAction SilentlyContinue
                # 设置服务恢复选项为"无操作"，检查返回值
                $scResult = sc.exe failure $svc reset= 0 actions= none 2>&1
                if ($scResult -match "FAILED") {
                    Write-Host "  [警告] 服务 $svc 恢复选项设置失败: $scResult" -ForegroundColor Yellow
                }
                Write-Host "  [OK] 服务 $svc 已禁用，恢复选项已清空" -ForegroundColor Green
            } else {
                Write-Host "  [跳过] 服务 $svc 不存在" -ForegroundColor DarkGray
            }
        } catch {
            Write-Host "  [失败] 服务 $svc 操作出错: $_" -ForegroundColor Red
            $step2Ok = $false
            $hasErrors = $true
        }
    }
    if ($step2Ok) { $completedSteps++ }

    # --------------------------------------------------------
    #  步骤 3: 禁用任务计划中的更新任务
    # --------------------------------------------------------
    Write-Host ""
    Write-Host "[步骤 3/$totalSteps] 禁用任务计划中的更新任务..." -ForegroundColor Cyan

    $step3Ok = $true
    $taskPaths = @(
        "\Microsoft\Windows\WindowsUpdate\",
        "\Microsoft\Windows\UpdateOrchestrator\"
    )

    foreach ($taskPath in $taskPaths) {
        try {
            $tasks = Get-ScheduledTask -TaskPath $taskPath -ErrorAction SilentlyContinue
            foreach ($task in $tasks) {
                try {
                    $task | Disable-ScheduledTask -ErrorAction SilentlyContinue | Out-Null
                    Write-Host "  [OK] 已禁用任务: $($task.TaskName)" -ForegroundColor Green
                } catch {
                    Write-Host "  [跳过] 无法禁用任务: $($task.TaskName)" -ForegroundColor DarkGray
                }
            }
        } catch {
            Write-Host "  [跳过] 路径 $taskPath 下无任务或无权限" -ForegroundColor DarkGray
        }
    }
    if ($step3Ok) { $completedSteps++ }

    # --------------------------------------------------------
    #  步骤 4: 防火墙出站规则 - 阻止更新相关程序联网
    # --------------------------------------------------------
    Write-Host ""
    Write-Host "[步骤 4/$totalSteps] 添加防火墙出站规则..." -ForegroundColor Cyan

    $step4Ok = $true
    # 先删除可能存在的旧规则（包在 try-catch 中）
    try {
        Get-NetFirewallRule -DisplayName "Block_WindowsUpdate_*" -ErrorAction Stop |
            Remove-NetFirewallRule -ErrorAction Stop
    } catch {
        # 旧规则不存在或删除失败，不影响后续创建
        Write-Host "  [信息] 无旧防火墙规则需要清理" -ForegroundColor DarkGray
    }

    $blockRules = @(
        @{ Name="Block_WindowsUpdate_MusDownload"; Path="$env:SystemRoot\System32\musdownload.exe" },
        @{ Name="Block_WindowsUpdate_UsoClient"; Path="$env:SystemRoot\System32\UsoClient.exe" },
        @{ Name="Block_WindowsUpdate_Wuauclt"; Path="$env:SystemRoot\System32\wuauclt.exe" },
        @{ Name="Block_WindowsUpdate_Wusa"; Path="$env:SystemRoot\System32\wusa.exe" }
    )

    foreach ($rule in $blockRules) {
        try {
            if (Test-Path $rule.Path) {
                New-NetFirewallRule -DisplayName $rule.Name -Direction Outbound -Action Block -Program $rule.Path -Enabled True -Profile Any -ErrorAction Stop | Out-Null
                Write-Host "  [OK] 已阻止: $($rule.Path)" -ForegroundColor Green
            } else {
                Write-Host "  [跳过] 文件不存在: $($rule.Path)" -ForegroundColor DarkGray
            }
        } catch {
            Write-Host "  [失败] 防火墙规则出错: $_" -ForegroundColor Red
            $step4Ok = $false
            $hasErrors = $true
        }
    }
    if ($step4Ok) { $completedSteps++ }

    # --------------------------------------------------------
    #  步骤 5: 阻止 wuauserv 服务的出站连接
    # --------------------------------------------------------
    Write-Host ""
    Write-Host "[步骤 5/$totalSteps] 阻止 Windows Update 服务出站连接..." -ForegroundColor Cyan

    $step5Ok = $true
    try {
        # 先清理旧规则
        try {
            Get-NetFirewallRule -DisplayName "Block_WindowsUpdate_Svchost" -ErrorAction Stop |
                Remove-NetFirewallRule -ErrorAction Stop
        } catch {
            # 旧规则不存在，忽略
        }

        # 只用 -Service 不用 -Program，避免误杀其他 svchost 服务
        New-NetFirewallRule -DisplayName "Block_WindowsUpdate_Svchost" `
            -Direction Outbound -Action Block `
            -Service "wuauserv" `
            -Enabled True -Profile Any `
            -ErrorAction Stop | Out-Null
        Write-Host "  [OK] wuauserv 服务出站已阻止" -ForegroundColor Green
    } catch {
        Write-Host "  [失败] svchost 防火墙规则出错: $_" -ForegroundColor Red
        $step5Ok = $false
        $hasErrors = $true
    }
    if ($step5Ok) { $completedSteps++ }

    # --------------------------------------------------------
    #  步骤 6: 清除已下载的更新缓存
    # --------------------------------------------------------
    Write-Host ""
    Write-Host "[步骤 6/$totalSteps] 清除已下载的更新缓存..." -ForegroundColor Cyan

    $step6Ok = $true
    try {
        # 停止服务再清理（先检查服务是否存在）
        $servicesToStop = @("wuauserv", "bits")
        foreach ($svcName in $servicesToStop) {
            if (Get-Service -Name $svcName -ErrorAction SilentlyContinue) {
                Stop-Service -Name $svcName -Force -ErrorAction SilentlyContinue
            }
        }
        # dosvc (Delivery Optimization) 可能不存在
        if (Get-Service -Name "dosvc" -ErrorAction SilentlyContinue) {
            Stop-Service -Name "dosvc" -Force -ErrorAction SilentlyContinue
        }

        $cachePaths = @(
            "$env:SystemRoot\SoftwareDistribution\Download",
            "$env:SystemRoot\SoftwareDistribution\DataStore"
        )

        foreach ($cachePath in $cachePaths) {
            if (Test-Path $cachePath) {
                Remove-Item -Path "$cachePath\*" -Recurse -Force -ErrorAction SilentlyContinue
                Write-Host "  [OK] 已清理: $cachePath" -ForegroundColor Green
            }
        }

        # 重新禁用服务
        Set-Service -Name wuauserv -StartupType Disabled -ErrorAction SilentlyContinue
    } catch {
        Write-Host "  [失败] 缓存清理出错: $_" -ForegroundColor Red
        $step6Ok = $false
        $hasErrors = $true
    }
    if ($step6Ok) { $completedSteps++ }

    # --------------------------------------------------------
    #  步骤 7: 夺取 WaaSMedicSvc 服务 DLL 的权限并阻止其启动
    # --------------------------------------------------------
    Write-Host ""
    Write-Host "[步骤 7/$totalSteps] 加固 WaaSMedicSvc 自愈服务..." -ForegroundColor Cyan

    $step7Ok = $true
    try {
        $medicSvcPath = "HKLM:\SYSTEM\CurrentControlSet\Services\WaaSMedicSvc"
        if (Test-Path $medicSvcPath) {
            # 方法1: 修改 ServiceDll 指向空路径，使服务无法加载
            $paramPath = "$medicSvcPath\Parameters"
            if (Test-Path $paramPath) {
                $originalDll = (Get-ItemProperty -Path $paramPath -Name "ServiceDll" -ErrorAction SilentlyContinue).ServiceDll
                if ($originalDll) {
                    # 只在备份不存在时才保存原始值（防止重复运行覆盖备份）
                    $existingDllBackup = (Get-ItemProperty -Path $paramPath -Name "ServiceDllBackup" -ErrorAction SilentlyContinue).ServiceDllBackup
                    if (-not $existingDllBackup) {
                        Set-ItemProperty -Path $paramPath -Name "ServiceDllBackup" -Value $originalDll -Type ExpandString -Force -ErrorAction SilentlyContinue
                    }
                    # 替换为不存在的路径
                    Set-ItemProperty -Path $paramPath -Name "ServiceDll" -Value "C:\Windows\System32\nonexistent.dll" -Type ExpandString -Force -ErrorAction SilentlyContinue
                    Write-Host "  [OK] WaaSMedicSvc ServiceDll 已替换（原始值已备份）" -ForegroundColor Green
                }
            }

            # 方法2: 修改 ImagePath 使服务无法启动
            $originalImage = (Get-ItemProperty -Path $medicSvcPath -Name "ImagePath" -ErrorAction SilentlyContinue).ImagePath
            if ($originalImage) {
                # 只在备份不存在时才保存原始值（防止重复运行覆盖备份）
                $existingImageBackup = (Get-ItemProperty -Path $medicSvcPath -Name "ImagePathBackup" -ErrorAction SilentlyContinue).ImagePathBackup
                if (-not $existingImageBackup) {
                    Set-ItemProperty -Path $medicSvcPath -Name "ImagePathBackup" -Value $originalImage -Type ExpandString -Force -ErrorAction SilentlyContinue
                }
                Set-ItemProperty -Path $medicSvcPath -Name "ImagePath" -Value "C:\Windows\System32\nonexistent.exe" -Type ExpandString -Force -ErrorAction SilentlyContinue
                Write-Host "  [OK] WaaSMedicSvc ImagePath 已替换（原始值已备份）" -ForegroundColor Green
            }
        } else {
            Write-Host "  [跳过] WaaSMedicSvc 注册表项不存在" -ForegroundColor DarkGray
        }
    } catch {
        Write-Host "  [失败] WaaSMedicSvc 加固出错: $_" -ForegroundColor Red
        $step7Ok = $false
        $hasErrors = $true
    }
    if ($step7Ok) { $completedSteps++ }

    # --------------------------------------------------------
    #  步骤 8: 创建守护任务计划，定期检查并重新禁用被复活的服务
    # --------------------------------------------------------
    Write-Host ""
    Write-Host "[步骤 8/$totalSteps] 创建守护任务计划..." -ForegroundColor Cyan

    $step8Ok = $true
    try {
        # 先删除可能存在的旧守护任务
        Unregister-ScheduledTask -TaskName "Win11UpdateGuard" -ErrorAction SilentlyContinue | Out-Null

        # 守护脚本内容：检查并重新禁用被复活的服务（同时强制注册表+服务管理器）
        $guardScript = @'
# Win11 Update Guard - Auto-restore disabled services
$services = @(
    @{ Name="wuauserv"; RegPath="HKLM:\SYSTEM\CurrentControlSet\Services\wuauserv" },
    @{ Name="UsoSvc"; RegPath="HKLM:\SYSTEM\CurrentControlSet\Services\UsoSvc" },
    @{ Name="WaaSMedicSvc"; RegPath="HKLM:\SYSTEM\CurrentControlSet\Services\WaaSMedicSvc" }
)
foreach ($svc in $services) {
    # 1. 停止服务
    $info = Get-Service -Name $svc.Name -ErrorAction SilentlyContinue
    if ($info -and $info.Status -eq "Running") {
        Stop-Service -Name $svc.Name -Force -ErrorAction SilentlyContinue
    }
    # 2. 强制写注册表 Start=4（禁用），绕过服务管理器保护
    if (Test-Path $svc.RegPath) {
        $currentStart = (Get-ItemProperty -Path $svc.RegPath -Name "Start" -ErrorAction SilentlyContinue).Start
        if ($currentStart -ne 4) {
            Set-ItemProperty -Path $svc.RegPath -Name "Start" -Value 4 -Type DWord -Force -ErrorAction SilentlyContinue
        }
    }
    # 3. 同步服务管理器启动类型
    if ($info -and $info.StartType -ne "Disabled") {
        Set-Service -Name $svc.Name -StartupType Disabled -ErrorAction SilentlyContinue
    }
    # 4. 清除服务恢复选项，防止系统自动重启服务
    sc.exe failure $svc.Name reset= 0 actions= none 2>&1 | Out-Null
}
'@

        # 将守护脚本写入系统目录（UTF8 with BOM，兼容 PS 5.1）
        $guardPath = "$env:SystemRoot\Win11UpdateGuard.ps1"
        $guardContent = [System.Text.Encoding]::UTF8.GetPreamble() + [System.Text.Encoding]::UTF8.GetBytes($guardScript)
        [System.IO.File]::WriteAllBytes($guardPath, $guardContent)

        # 创建任务计划：开机启动 + 每5分钟循环执行
        $action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$guardPath`"" -ErrorAction Stop
        # 触发器1: 系统启动时延迟30秒执行（等待 Schedule 服务就绪，但仍早于 WU 检测）
        $triggerBoot = New-ScheduledTaskTrigger -AtStartup -RandomDelay (New-TimeSpan -Seconds 30) -ErrorAction Stop
        # 触发器2: 每5分钟循环执行
        $triggerLoop = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 5) -ErrorAction Stop
        $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -RunOnlyIfNetworkAvailable -Hidden -ErrorAction Stop
        $principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest -ErrorAction Stop

        Register-ScheduledTask -TaskName "Win11UpdateGuard" -Action $action -Trigger @($triggerBoot, $triggerLoop) -Settings $settings -Principal $principal -Description "Guard: auto-restore disabled Windows Update services" -ErrorAction Stop | Out-Null
        Start-ScheduledTask -TaskName "Win11UpdateGuard" -ErrorAction SilentlyContinue
        Write-Host "  [OK] 守护任务已创建（开机启动 + 每5分钟检查，SYSTEM权限）" -ForegroundColor Green
    } catch {
        Write-Host "  [失败] 守护任务创建出错: $_" -ForegroundColor Red
        $step8Ok = $false
        $hasErrors = $true
    }
    if ($step8Ok) { $completedSteps++ }

    # --------------------------------------------------------
    #  完成
    # --------------------------------------------------------
    Write-Host ""
    Write-Host "============================================" -ForegroundColor $(if ($hasErrors) { "Yellow" } else { "Green" })
    if ($hasErrors) {
        Write-Host "  操作完成（部分步骤有错误）" -ForegroundColor Yellow
        Write-Host "  成功: $completedSteps/$totalSteps 步骤" -ForegroundColor Yellow
    } else {
        Write-Host "  操作完成！全部 $totalSteps 步骤成功" -ForegroundColor Green
    }
    Write-Host "============================================" -ForegroundColor $(if ($hasErrors) { "Yellow" } else { "Green" })
    Write-Host ""
    Write-Host "  建议重启电脑使所有设置生效。" -ForegroundColor Yellow
    Write-Host "  如需恢复更新，请再次运行脚本选择 [2]。" -ForegroundColor Yellow
    Write-Host "  操作日志: $logFile" -ForegroundColor DarkGray
    Write-Host ""

    pause
}

# ============================================================
#  恢复更新 - 还原所有设置
# ============================================================
function Enable-AllWindowsUpdates {
    Write-Host ""
    Write-Host ">>> 开始恢复 Windows 更新..." -ForegroundColor Yellow
    Write-Host ""

    $confirm = Read-Host "确认要恢复 Windows 系统更新吗？(Y/N)"
    if ($confirm -ne 'Y') {
        Write-Host "操作已取消。" -ForegroundColor Gray
        return
    }

    $totalSteps = 6
    $completedSteps = 0
    $hasErrors = $false

    # --------------------------------------------------------
    #  恢复注册表
    # --------------------------------------------------------
    Write-Host ""
    Write-Host "[步骤 1/$totalSteps] 恢复注册表设置..." -ForegroundColor Cyan

    $step1Ok = $true
    try {
        $auPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU"
        $wuPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate"

        # 删除 NoAutoUpdate（先检查属性是否存在再删除，日志更准确）
        if (Get-ItemProperty -Path $auPath -Name "NoAutoUpdate" -ErrorAction SilentlyContinue) {
            Remove-ItemProperty -Path $auPath -Name "NoAutoUpdate" -ErrorAction Stop
            Write-Host "  [OK] 已删除 NoAutoUpdate" -ForegroundColor Green
        } else {
            Write-Host "  [跳过] NoAutoUpdate 不存在（未设置过）" -ForegroundColor DarkGray
        }

        if (Get-ItemProperty -Path $auPath -Name "NoAUAsDefault" -ErrorAction SilentlyContinue) {
            Remove-ItemProperty -Path $auPath -Name "NoAUAsDefault" -ErrorAction Stop
            Write-Host "  [OK] 已删除 NoAUAsDefault" -ForegroundColor Green
        } else {
            Write-Host "  [跳过] NoAUAsDefault 不存在（未设置过）" -ForegroundColor DarkGray
        }

        # 删除截止日期策略
        $deadlineDeleted = $false
        if (Get-ItemProperty -Path $wuPath -Name "SetAutoUpdateDeadline" -ErrorAction SilentlyContinue) {
            Remove-ItemProperty -Path $wuPath -Name "SetAutoUpdateDeadline" -ErrorAction Stop
            $deadlineDeleted = $true
        }
        if (Get-ItemProperty -Path $wuPath -Name "AutoUpdateDeadlineDays" -ErrorAction SilentlyContinue) {
            Remove-ItemProperty -Path $wuPath -Name "AutoUpdateDeadlineDays" -ErrorAction Stop
            $deadlineDeleted = $true
        }
        if ($deadlineDeleted) {
            Write-Host "  [OK] 已删除截止日期策略" -ForegroundColor Green
        } else {
            Write-Host "  [跳过] 截止日期策略不存在（未设置过）" -ForegroundColor DarkGray
        }

        # 恢复 Intranet 更新服务器设置
        $wuServerDeleted = $false
        foreach ($propName in @("UseWUServer", "WUServer", "WUStatusServer")) {
            if (Get-ItemProperty -Path $wuPath -Name $propName -ErrorAction SilentlyContinue) {
                Remove-ItemProperty -Path $wuPath -Name $propName -ErrorAction Stop
                $wuServerDeleted = $true
            }
        }
        if ($wuServerDeleted) {
            Write-Host "  [OK] 已恢复更新服务器设置" -ForegroundColor Green
        } else {
            Write-Host "  [跳过] 更新服务器设置不存在（未设置过）" -ForegroundColor DarkGray
        }

        # 恢复服务启动类型为原始默认值（wuauserv 和 UsoSvc 默认是 Automatic = Start 2）
        Set-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Services\wuauserv" -Name "Start" -Value 2 -Type DWord -Force
        Write-Host "  [OK] wuauserv 服务 Start = 2 (自动)" -ForegroundColor Green

        $uoPath = "HKLM:\SYSTEM\CurrentControlSet\Services\UsoSvc"
        if (Test-Path $uoPath) {
            Set-ItemProperty -Path $uoPath -Name "Start" -Value 2 -Type DWord -Force
            Write-Host "  [OK] UsoSvc 服务 Start = 2 (自动)" -ForegroundColor Green
        }

        # 恢复 WaaSMedicSvc 注册表和可执行路径
        $medicPath = "HKLM:\SYSTEM\CurrentControlSet\Services\WaaSMedicSvc"
        if (Test-Path $medicPath) {
            # 恢复 ImagePath
            $imageBackup = (Get-ItemProperty -Path $medicPath -Name "ImagePathBackup" -ErrorAction SilentlyContinue).ImagePathBackup
            if ($imageBackup) {
                Set-ItemProperty -Path $medicPath -Name "ImagePath" -Value $imageBackup -Type ExpandString -Force
                Remove-ItemProperty -Path $medicPath -Name "ImagePathBackup" -Force -ErrorAction SilentlyContinue
                Write-Host "  [OK] WaaSMedicSvc ImagePath 已恢复" -ForegroundColor Green
            }

            # 恢复 ServiceDll
            $paramPath = "$medicPath\Parameters"
            if (Test-Path $paramPath) {
                $dllBackup = (Get-ItemProperty -Path $paramPath -Name "ServiceDllBackup" -ErrorAction SilentlyContinue).ServiceDllBackup
                if ($dllBackup) {
                    Set-ItemProperty -Path $paramPath -Name "ServiceDll" -Value $dllBackup -Type ExpandString -Force
                    Remove-ItemProperty -Path $paramPath -Name "ServiceDllBackup" -Force -ErrorAction SilentlyContinue
                    Write-Host "  [OK] WaaSMedicSvc ServiceDll 已恢复" -ForegroundColor Green
                }
            }

            # 恢复 Start 值为 Manual（WaaSMedicSvc 默认是 Manual）
            Set-ItemProperty -Path $medicPath -Name "Start" -Value 3 -Type DWord -Force
            Write-Host "  [OK] WaaSMedicSvc Start = 3 (手动)" -ForegroundColor Green
        }

    } catch {
        Write-Host "  [失败] 注册表恢复出错: $_" -ForegroundColor Red
        $step1Ok = $false
        $hasErrors = $true
    }
    if ($step1Ok) { $completedSteps++ }

    # --------------------------------------------------------
    #  恢复服务
    # --------------------------------------------------------
    Write-Host ""
    Write-Host "[步骤 2/$totalSteps] 恢复 Windows Update 相关服务..." -ForegroundColor Cyan

    $step2Ok = $true
    # wuauserv 和 UsoSvc 原始默认是 Automatic，WaaSMedicSvc 是 Manual
    $services = @(
        @{ Name="wuauserv"; Start="Automatic" },
        @{ Name="UsoSvc"; Start="Automatic" },
        @{ Name="WaaSMedicSvc"; Start="Manual" }
    )

    foreach ($svc in $services) {
        try {
            $svcInfo = Get-Service -Name $svc.Name -ErrorAction SilentlyContinue
            if ($svcInfo) {
                Set-Service -Name $svc.Name -StartupType $svc.Start -ErrorAction SilentlyContinue
                Start-Service -Name $svc.Name -ErrorAction SilentlyContinue
                # 恢复服务默认恢复选项
                $scResult = sc.exe failure $svc.Name reset= 86400 actions= restart/60000/restart/60000/restart/60000 2>&1
                if ($scResult -match "FAILED") {
                    Write-Host "  [警告] 服务 $($svc.Name) 恢复选项设置失败" -ForegroundColor Yellow
                }
                Write-Host "  [OK] 服务 $($svc.Name) 已恢复 (启动类型: $($svc.Start))" -ForegroundColor Green
            }
        } catch {
            Write-Host "  [失败] 服务 $($svc.Name) 恢复出错: $_" -ForegroundColor Red
            $step2Ok = $false
            $hasErrors = $true
        }
    }
    if ($step2Ok) { $completedSteps++ }

    # --------------------------------------------------------
    #  恢复任务计划
    # --------------------------------------------------------
    Write-Host ""
    Write-Host "[步骤 3/$totalSteps] 恢复任务计划中的更新任务..." -ForegroundColor Cyan

    $step3Ok = $true
    $taskPaths = @(
        "\Microsoft\Windows\WindowsUpdate\",
        "\Microsoft\Windows\UpdateOrchestrator\"
    )

    foreach ($taskPath in $taskPaths) {
        try {
            $tasks = Get-ScheduledTask -TaskPath $taskPath -ErrorAction SilentlyContinue
            foreach ($task in $tasks) {
                try {
                    $task | Enable-ScheduledTask -ErrorAction SilentlyContinue | Out-Null
                    Write-Host "  [OK] 已启用任务: $($task.TaskName)" -ForegroundColor Green
                } catch {
                    Write-Host "  [跳过] 无法启用: $($task.TaskName)" -ForegroundColor DarkGray
                }
            }
        } catch {
            Write-Host "  [跳过] 路径 $taskPath 无任务" -ForegroundColor DarkGray
        }
    }
    if ($step3Ok) { $completedSteps++ }

    # --------------------------------------------------------
    #  删除防火墙规则（统一用 Get + 管道删除，包在 try-catch 中）
    # --------------------------------------------------------
    Write-Host ""
    Write-Host "[步骤 4/$totalSteps] 删除防火墙出站阻止规则..." -ForegroundColor Cyan

    $step4Ok = $true
    try {
        $rulesToRemove = Get-NetFirewallRule -DisplayName "Block_WindowsUpdate_*" -ErrorAction SilentlyContinue
        if ($null -ne $rulesToRemove -and @($rulesToRemove).Count -gt 0) {
            $rulesToRemove | Remove-NetFirewallRule -ErrorAction Stop
            Write-Host "  [OK] 已删除 $(@($rulesToRemove).Count) 条防火墙阻止规则" -ForegroundColor Green
        } else {
            Write-Host "  [跳过] 无阻止规则需要删除" -ForegroundColor DarkGray
        }
    } catch {
        Write-Host "  [失败] 防火墙规则删除出错: $_" -ForegroundColor Red
        $step4Ok = $false
        $hasErrors = $true
    }
    if ($step4Ok) { $completedSteps++ }

    # --------------------------------------------------------
    #  删除守护任务和守护脚本
    # --------------------------------------------------------
    Write-Host ""
    Write-Host "[步骤 5/$totalSteps] 删除守护任务..." -ForegroundColor Cyan

    $step5Ok = $true
    try {
        Unregister-ScheduledTask -TaskName "Win11UpdateGuard" -ErrorAction SilentlyContinue | Out-Null
        Write-Host "  [OK] 守护任务 Win11UpdateGuard 已删除" -ForegroundColor Green

        $guardPath = "$env:SystemRoot\Win11UpdateGuard.ps1"
        if (Test-Path $guardPath) {
            Remove-Item -Path $guardPath -Force -ErrorAction SilentlyContinue
            Write-Host "  [OK] 守护脚本已删除" -ForegroundColor Green
        }
    } catch {
        Write-Host "  [失败] 守护任务删除出错: $_" -ForegroundColor Red
        $step5Ok = $false
        $hasErrors = $true
    }
    if ($step5Ok) { $completedSteps++ }

    # --------------------------------------------------------
    #  触发更新检测
    # --------------------------------------------------------
    Write-Host ""
    Write-Host "[步骤 6/$totalSteps] 触发更新检测..." -ForegroundColor Cyan

    $step6Ok = $true
    try {
        Start-Service -Name wuauserv -ErrorAction SilentlyContinue
        # UsoClient 在 Win11 24H2+ 已弃用但仍然可用，加 -NoNewWindow 避免窗口闪烁
        Start-Process -FilePath "$env:SystemRoot\System32\UsoClient.exe" -ArgumentList "StartScan" -NoNewWindow -ErrorAction SilentlyContinue
        Write-Host "  [OK] 已触发更新扫描" -ForegroundColor Green
    } catch {
        Write-Host "  [跳过] 触发扫描失败，可手动检查更新" -ForegroundColor DarkGray
        $step6Ok = $false
        $hasErrors = $true
    }
    if ($step6Ok) { $completedSteps++ }

    # --------------------------------------------------------
    #  完成
    # --------------------------------------------------------
    Write-Host ""
    Write-Host "============================================" -ForegroundColor $(if ($hasErrors) { "Yellow" } else { "Green" })
    if ($hasErrors) {
        Write-Host "  恢复完成（部分步骤有错误）" -ForegroundColor Yellow
        Write-Host "  成功: $completedSteps/$totalSteps 步骤" -ForegroundColor Yellow
    } else {
        Write-Host "  恢复完成！全部 $totalSteps 步骤成功" -ForegroundColor Green
    }
    Write-Host "============================================" -ForegroundColor $(if ($hasErrors) { "Yellow" } else { "Green" })
    Write-Host ""
    Write-Host "  建议重启电脑，然后手动检查一次更新。" -ForegroundColor Yellow
    Write-Host "  操作日志: $logFile" -ForegroundColor DarkGray
    Write-Host ""

    pause
}

# ============================================================
#  查看当前状态
# ============================================================
function Show-UpdateStatus {
    Write-Host ""
    Write-Host ">>> 当前 Windows 更新状态" -ForegroundColor Yellow
    Write-Host ""

    # 服务状态
    Write-Host "--- 服务状态 ---" -ForegroundColor Cyan
    $services = @("wuauserv", "UsoSvc", "WaaSMedicSvc", "bits")
    foreach ($svc in $services) {
        $info = Get-Service -Name $svc -ErrorAction SilentlyContinue
        if ($info) {
            $color = if ($info.Status -eq "Running") { "Green" } else { "Red" }
            Write-Host "  $svc : 状态=$($info.Status), 启动类型=$($info.StartType)" -ForegroundColor $color
        }
    }

    # 注册表关键值（兼容 PowerShell 5.1，不用 ?? 运算符）
    Write-Host ""
    Write-Host "--- 注册表策略 ---" -ForegroundColor Cyan
    $auPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU"
    $wuPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate"

    $noAuto = (Get-ItemProperty -Path $auPath -Name "NoAutoUpdate" -ErrorAction SilentlyContinue).NoAutoUpdate
    $useWU = (Get-ItemProperty -Path $wuPath -Name "UseWUServer" -ErrorAction SilentlyContinue).UseWUServer
    $wuServer = (Get-ItemProperty -Path $wuPath -Name "WUServer" -ErrorAction SilentlyContinue).WUServer

    # PowerShell 5.1 兼容的空值显示
    $noAutoDisplay = if ($null -ne $noAuto) { $noAuto } else { '未设置' }
    $useWUDisplay = if ($null -ne $useWU) { $useWU } else { '未设置' }
    $wuServerDisplay = if ($null -ne $wuServer) { $wuServer } else { '未设置' }

    $noAutoColor = if ($noAuto -eq 1) { "Yellow" } else { "Green" }
    $useWUColor = if ($useWU -eq 1) { "Yellow" } else { "Green" }
    $wuServerColor = if ($wuServer -match "127.0.0.1") { "Yellow" } else { "Green" }

    Write-Host "  NoAutoUpdate = $noAutoDisplay" -ForegroundColor $noAutoColor
    Write-Host "  UseWUServer  = $useWUDisplay" -ForegroundColor $useWUColor
    Write-Host "  WUServer     = $wuServerDisplay" -ForegroundColor $wuServerColor

    # 防火墙规则
    Write-Host ""
    Write-Host "--- 防火墙阻止规则 ---" -ForegroundColor Cyan
    $rules = Get-NetFirewallRule -DisplayName "Block_WindowsUpdate_*" -ErrorAction SilentlyContinue
    if ($null -ne $rules -and @($rules).Count -gt 0) {
        foreach ($r in $rules) {
            Write-Host "  [已启用] $($r.DisplayName)" -ForegroundColor Yellow
        }
    } else {
        Write-Host "  无阻止规则（更新未被防火墙拦截）" -ForegroundColor Green
    }

    # 任务计划
    Write-Host ""
    Write-Host "--- 更新相关任务计划 ---" -ForegroundColor Cyan
    $taskPaths = @("\Microsoft\Windows\WindowsUpdate\", "\Microsoft\Windows\UpdateOrchestrator\")
    foreach ($tp in $taskPaths) {
        $tasks = Get-ScheduledTask -TaskPath $tp -ErrorAction SilentlyContinue
        foreach ($t in $tasks) {
            $color = if ($t.State -eq "Disabled") { "Yellow" } else { "Green" }
            Write-Host "  [$($t.State)] $($t.TaskName)" -ForegroundColor $color
        }
    }

    # 守护任务
    Write-Host ""
    Write-Host "--- 守护任务 ---" -ForegroundColor Cyan
    $guardTask = Get-ScheduledTask -TaskName "Win11UpdateGuard" -ErrorAction SilentlyContinue
    if ($guardTask) {
        Write-Host "  [$($guardTask.State)] Win11UpdateGuard (开机启动 + 每5分钟检查)" -ForegroundColor Yellow
    } else {
        Write-Host "  未创建守护任务" -ForegroundColor Green
    }

    # WaaSMedicSvc 加固状态
    Write-Host ""
    Write-Host "--- WaaSMedicSvc (自愈服务) 加固状态 ---" -ForegroundColor Cyan
    $medicRegPath = "HKLM:\SYSTEM\CurrentControlSet\Services\WaaSMedicSvc"
    if (Test-Path $medicRegPath) {
        $medicStart = (Get-ItemProperty -Path $medicRegPath -Name "Start" -ErrorAction SilentlyContinue).Start
        $medicImage = (Get-ItemProperty -Path $medicRegPath -Name "ImagePath" -ErrorAction SilentlyContinue).ImagePath
        $medicBackup = (Get-ItemProperty -Path $medicRegPath -Name "ImagePathBackup" -ErrorAction SilentlyContinue).ImagePathBackup
        $medicStartDisplay = if ($null -ne $medicStart) { $medicStart } else { '未设置' }
        Write-Host "  Start     = $medicStartDisplay" -ForegroundColor $(if ($medicStart -eq 4) { "Yellow" } else { "Green" })
        Write-Host "  ImagePath = $medicImage" -ForegroundColor $(if ($medicImage -match "nonexistent") { "Yellow" } else { "Green" })
        if ($medicBackup) {
            Write-Host "  备份      = $medicBackup" -ForegroundColor DarkGray
        }
    }

    Write-Host ""
    Write-Host "  图例: 绿色=正常/启用, 黄色=已禁用/阻止, 红色=已停止" -ForegroundColor Gray
    Write-Host ""
    pause
}

# ============================================================
#  主菜单（在函数定义之后）
# ============================================================
Write-Host ""
Write-Host "============================================" -ForegroundColor Cyan
Write-Host "  Windows 11 系统更新管理工具 v4" -ForegroundColor Cyan
Write-Host "============================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  [1] 关闭系统更新（组合方案）" -ForegroundColor Yellow
Write-Host "  [2] 恢复系统更新（还原所有设置）" -ForegroundColor Green
Write-Host "  [3] 查看当前更新状态" -ForegroundColor White
Write-Host "  [0] 退出" -ForegroundColor Gray
Write-Host ""

$choice = Read-Host "请选择操作 (0-3)"

switch ($choice) {
    "1" { Disable-AllWindowsUpdates }
    "2" { Enable-AllWindowsUpdates }
    "3" { Show-UpdateStatus }
    "0" { Stop-Transcript -ErrorAction SilentlyContinue; exit 0 }
    default { Write-Host "无效选择" -ForegroundColor Red; Stop-Transcript -ErrorAction SilentlyContinue; exit 1 }
}

Stop-Transcript -ErrorAction SilentlyContinue
