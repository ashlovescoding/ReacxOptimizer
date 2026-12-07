# ==============================================================================
# SECTION 1B: CROSS-OS SYSTEM INFO & HARDWARE HUD (Win7 - Win11 / PS 2.0 - 5.1+)
# ==============================================================================

function Get-ReacxSystemSummary {
    $osInfo = Get-ReacxOsInfo

    $summary = @{
        ComputerName   = $env:COMPUTERNAME
        OsKey          = $osInfo.OsKey
        OsName         = $osInfo.ProductName
        OsBuild        = $osInfo.Build
        DisplayVer     = $osInfo.DisplayVer
        Architecture   = $osInfo.Architecture
        PSVersion      = $osInfo.PSVersion
        CpuName        = "Unknown CPU"
        CpuCores       = 0
        CpuThreads     = 0
        GpuName        = "Unknown GPU"
        RamTotalGB     = 0
        RamUsedPct     = 0
        PowerPlan      = "Unknown"
        GameMode       = "N/A"
        Hags           = "N/A"
        VbsHvci        = "Off"
        Defender       = "N/A"
        Uptime         = "0h 0m"
        IsAdmin        = (Test-ReacxAdmin)
    }

    try {
        $osWmi = Get-ReacxWmiOrCim -ClassName "Win32_OperatingSystem" | Select-Object -First 1
        if ($osWmi) {
            if ($osWmi.Caption) {
                $cap = ($osWmi.Caption -replace 'Microsoft ', '').Trim()
                if ($osInfo.OsKey -eq "Win11" -and $cap -match 'Windows 10') {
                    $cap = $cap -replace 'Windows 10', 'Windows 11'
                }
                $summary.OsName = $cap
            }
            $totalMem = [math]::Round(([double]$osWmi.TotalVisibleMemorySize) / 1048576.0, 1)
            $freeMem  = [math]::Round(([double]$osWmi.FreePhysicalMemory) / 1048576.0, 1)
            $summary.RamTotalGB = $totalMem
            if ($totalMem -gt 0) {
                $summary.RamUsedPct = [math]::Round((($totalMem - $freeMem) / $totalMem) * 100, 0)
            }
            if ($osWmi.LastBootUpTime) {
                $bootDt = $osWmi.LastBootUpTime
                if ($bootDt -is [string]) {
                    $bootDt = [System.Management.ManagementDateTimeConverter]::ToDateTime($bootDt)
                }
                $up = (Get-Date) - $bootDt
                $summary.Uptime = "{0}d {1}h {2}m" -f $up.Days, $up.Hours, $up.Minutes
            }
        }
    } catch {}

    try {
        $cpu = Get-ReacxWmiOrCim -ClassName "Win32_Processor" | Select-Object -First 1
        if ($cpu) {
            $summary.CpuName = ($cpu.Name -replace '\s+', ' ').Trim()
            $summary.CpuCores = [int]$cpu.NumberOfCores
            $summary.CpuThreads = [int]$cpu.NumberOfLogicalProcessors
        }
    } catch {}

    try {
        $gpus = @(Get-ReacxWmiOrCim -ClassName "Win32_VideoController") |
            Where-Object { $_.Name -and $_.Name -notmatch 'Microsoft Basic Display|Remote|Virtual' }
        if (-not $gpus -or $gpus.Count -eq 0) {
            $gpus = @(Get-ReacxWmiOrCim -ClassName "Win32_VideoController")
        }
        if ($gpus -and $gpus.Count -gt 0) {
            $summary.GpuName = (($gpus | ForEach-Object { $_.Name }) -join " + ")
        }
    } catch {}

    try {
        $activePlan = & powercfg.exe /getactivescheme 2>$null
        if ($activePlan -match '\((.+)\)') {
            $summary.PowerPlan = $Matches[1].Trim()
        }
    } catch {}

    if (@("Win10", "Win11") -contains $osInfo.OsKey) {
        try {
            $gm = Get-ItemProperty -LiteralPath "HKCU:\Software\Microsoft\GameBar" -ErrorAction SilentlyContinue
            if ($gm -and ($gm.AutoGameModeEnabled -eq 1 -or $gm.AllowAutoGameMode -eq 1)) {
                $summary.GameMode = "Enabled"
            } elseif ($gm) {
                $summary.GameMode = "Disabled"
            } else {
                $summary.GameMode = "Default"
            }
        } catch {}

        try {
            $gd = Get-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers" -Name "HwSchMode" -ErrorAction SilentlyContinue
            if ($gd -and $gd.HwSchMode -eq 2) {
                $summary.Hags = "Enabled"
            } elseif ($osInfo.Build -ge 19041) {
                $summary.Hags = "Disabled"
            }
        } catch {}
    }

    try {
        $hvci = Get-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity" -Name "Enabled" -ErrorAction SilentlyContinue
        if ($hvci -and $hvci.Enabled -eq 1) {
            $summary.VbsHvci = "On"
        }
    } catch {}

    if (Get-Command Get-MpComputerStatus -ErrorAction SilentlyContinue) {
        try {
            $def = Get-MpComputerStatus -ErrorAction SilentlyContinue
            if ($def) {
                $summary.Defender = if ($def.RealTimeProtectionEnabled) { "Protected" } else { "Off" }
            }
        } catch {}
    }

    return (New-Object PSObject -Property $summary)
}

function Test-ReacxPingLatency {
    param([string]$Target = "1.1.1.1")
    try {
        $ping = New-Object System.Net.NetworkInformation.Ping
        $reply = $ping.Send($Target, 1200)
        if ($reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) {
            return [int]$reply.RoundtripTime
        }
    } catch {}
    return $null
}
