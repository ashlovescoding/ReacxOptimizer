<#
.SYNOPSIS
    Reacx Optimizer v1.0.0 (Classic Modular Cyan Dark Edition, Win7 - Win11 / PS 2.0 - 5.1+)
#>
[CmdletBinding()]
param(
    [string]$Preset, [string]$Config, [switch]$Revert, [switch]$NoGui,
    [switch]$DryRun, [switch]$SkipElevation, [switch]$SkipRestorePoint
)
function Invoke-ReacxBundledMain {
    param([string]$Preset, [string]$Config, [switch]$Revert, [switch]$NoGui, [switch]$DryRun, [switch]$SkipElevation, [switch]$SkipRestorePoint, [string]$EntryFilePath)
    $ErrorActionPreference = "Stop"
# --- BEGIN MODULE: functions\Core.ps1 ---
# ==============================================================================
# SECTION 1: OS DETECTION & CORE HELPERS (PS 2.0 - 5.1+ / Win7 - Win11)
# ==============================================================================

if (-not $script:ReacxState) {
    $dataRoot   = Join-Path $env:LOCALAPPDATA "Reacx"
    $backupRoot = Join-Path $dataRoot "backups"
    $logRoot    = Join-Path $dataRoot "logs"
    $script:ReacxState = [hashtable]::Synchronized(@{
        Version       = "2.0.0"
        DryRun        = $false
        SkipElevation = $false
        SkipRestore   = $false
        IsAdmin       = $false
        DataDir       = $dataRoot
        BackupDir     = $backupRoot
        LogDir        = $logRoot
        LogFile       = (Join-Path $logRoot ("reacx-" + (Get-Date -Format "yyyyMMdd-HHmmss") + ".log"))
        BackupFile    = (Join-Path $backupRoot ("reg-backup-" + (Get-Date -Format "yyyyMMdd-HHmmss") + ".json"))
        LogQueue      = [System.Collections.Queue]::Synchronized((New-Object System.Collections.Queue))
        BackupEntries = (New-Object System.Collections.ArrayList)
        OsInfo        = $null
        ProgressPct   = 0
        ProgressText  = "Ready"
        IsBusy        = $false
    })
}

function Initialize-ReacxDirectories {
    foreach ($dir in @($script:ReacxState.DataDir, $script:ReacxState.BackupDir, $script:ReacxState.LogDir)) {
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
    }
}

function Read-ReacxTextFile {
    param([Parameter(Mandatory = $true)][string]$Path)
    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

function Write-ReacxTextFile {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Content,
        [bool]$Utf8Bom = $false
    )
    $enc = New-Object System.Text.UTF8Encoding($Utf8Bom)
    [System.IO.File]::WriteAllText($Path, $Content, $enc)
}

function Convert-ReacxDictToPSObject {
    param($InputObj)
    if ($null -eq $InputObj) { return $null }
    if ($InputObj -is [System.Collections.IDictionary]) {
        $psObj = New-Object PSObject
        foreach ($key in $InputObj.Keys) {
            $val = Convert-ReacxDictToPSObject $InputObj[$key]
            Add-Member -InputObject $psObj -MemberType NoteProperty -Name ([string]$key) -Value $val
        }
        return $psObj
    }
    if ($InputObj -is [System.Collections.IEnumerable] -and -not ($InputObj -is [string])) {
        $list = New-Object System.Collections.ArrayList
        foreach ($item in $InputObj) {
            [void]$list.Add((Convert-ReacxDictToPSObject $item))
        }
        return ,$list.ToArray()
    }
    return $InputObj
}

function ConvertFrom-ReacxJson {
    param([Parameter(Mandatory = $true)][string]$JsonText)
    if (Get-Command ConvertFrom-Json -ErrorAction SilentlyContinue) {
        return ($JsonText | ConvertFrom-Json)
    }
    Add-Type -AssemblyName System.Web.Extensions
    $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $ser.MaxJsonLength = [int]::MaxValue
    $raw = $ser.DeserializeObject($JsonText)
    return (Convert-ReacxDictToPSObject $raw)
}

function Convert-ReacxPSObjectToGraph {
    param($InputObj)
    if ($null -eq $InputObj) { return $null }
    if ($InputObj -is [System.Collections.IDictionary]) {
        $ht = @{}
        foreach ($k in $InputObj.Keys) { $ht[$k] = Convert-ReacxPSObjectToGraph $InputObj[$k] }
        return $ht
    }
    if ($InputObj -is [PSObject] -and -not ($InputObj -is [string]) -and -not ($InputObj -is [ValueType])) {
        $ht = @{}
        foreach ($p in $InputObj.PSObject.Properties) {
            $ht[$p.Name] = Convert-ReacxPSObjectToGraph $p.Value
        }
        return $ht
    }
    if ($InputObj -is [System.Collections.IEnumerable] -and -not ($InputObj -is [string])) {
        $arr = New-Object System.Collections.ArrayList
        foreach ($item in $InputObj) { [void]$arr.Add((Convert-ReacxPSObjectToGraph $item)) }
        return ,$arr.ToArray()
    }
    return $InputObj
}

function ConvertTo-ReacxJson {
    param($InputObject, [int]$Depth = 6)
    if (Get-Command ConvertTo-Json -ErrorAction SilentlyContinue) {
        return ($InputObject | ConvertTo-Json -Depth $Depth)
    }
    Add-Type -AssemblyName System.Web.Extensions
    $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $ser.MaxJsonLength = [int]::MaxValue
    $graph = Convert-ReacxPSObjectToGraph $InputObject
    return $ser.Serialize($graph)
}

function Get-ReacxWmiOrCim {
    param(
        [Parameter(Mandatory = $true)][string]$ClassName,
        [string]$Filter = ""
    )
    if (Get-Command Get-CimInstance -ErrorAction SilentlyContinue) {
        try {
            if ($Filter) {
                return Get-CimInstance -ClassName $ClassName -Filter $Filter -ErrorAction SilentlyContinue
            }
            return Get-CimInstance -ClassName $ClassName -ErrorAction SilentlyContinue
        } catch {}
    }
    if (Get-Command Get-WmiObject -ErrorAction SilentlyContinue) {
        try {
            if ($Filter) {
                return Get-WmiObject -Class $ClassName -Filter $Filter -ErrorAction SilentlyContinue
            }
            return Get-WmiObject -Class $ClassName -ErrorAction SilentlyContinue
        } catch {}
    }
    return $null
}

function Get-ReacxOsInfo {
    $ver = [Environment]::OSVersion.Version
    $major = [int]$ver.Major
    $minor = [int]$ver.Minor
    $build = [int]$ver.Build
    $productName = "Windows"
    $displayVer = ""

    $cvKey = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion"
    try {
        if (Test-Path -LiteralPath $cvKey) {
            $cv = Get-ItemProperty -LiteralPath $cvKey -ErrorAction SilentlyContinue
            if ($cv) {
                if ($cv.ProductName) { $productName = [string]$cv.ProductName }
                if ($cv.CurrentBuildNumber) {
                    $parsedBuild = 0
                    if ([int]::TryParse([string]$cv.CurrentBuildNumber, [ref]$parsedBuild)) {
                        $build = $parsedBuild
                    }
                }
                if ($cv.CurrentMajorVersionNumber) {
                    $major = [int]$cv.CurrentMajorVersionNumber
                    $minor = [int]$cv.CurrentMinorVersionNumber
                }
                if ($cv.DisplayVersion) { $displayVer = [string]$cv.DisplayVersion }
                elseif ($cv.ReleaseId) { $displayVer = [string]$cv.ReleaseId }
            }
        }
    } catch {}

    # Fallback WMI check if OSVersion reported Win8 shim (6.2) without manifest
    if ($major -eq 6 -and $minor -eq 2 -and $build -ge 10000) {
        $major = 10; $minor = 0
    }

    $osKey = "Win10"
    if ($major -eq 6 -and $minor -eq 1) {
        $osKey = "Win7"
    } elseif ($major -eq 6 -and ($minor -eq 2 -or $minor -eq 3)) {
        $osKey = "Win8"
    } elseif ($major -ge 10) {
        if ($build -ge 22000) {
            $osKey = "Win11"
            if ($productName -match 'Windows 10') {
                $productName = $productName -replace 'Windows 10', 'Windows 11'
            }
        } else {
            $osKey = "Win10"
        }
    }

    $arch = if ([IntPtr]::Size -eq 8) { "64-bit" } else { "32-bit" }
    $psVer = if ($PSVersionTable -and $PSVersionTable.PSVersion) { $PSVersionTable.PSVersion.ToString() } else { "2.0" }

    $info = New-Object PSObject -Property @{
        OsKey        = $osKey
        ProductName  = $productName.Trim()
        DisplayVer   = $displayVer
        Major        = $major
        Minor        = $minor
        Build        = $build
        Architecture = $arch
        PSVersion    = $psVer
        PSMajor      = if ($PSVersionTable -and $PSVersionTable.PSVersion) { [int]$PSVersionTable.PSVersion.Major } else { 2 }
    }
    if ($script:ReacxState) { $script:ReacxState.OsInfo = $info }
    return $info
}

function Test-ReacxAdmin {
    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

function Write-ReacxLog {
    param(
        [Parameter(Mandatory = $true)][string]$Message,
        [string]$Level = "INFO"
    )

    $validLevels = @("INFO", "OK", "WARN", "ERR", "DRYRUN")
    if ($validLevels -notcontains $Level) { $Level = "INFO" }

    $ts = Get-Date -Format "HH:mm:ss"
    $line = "[$ts] [$Level] $Message"

    if ($script:ReacxState -and $script:ReacxState.LogQueue) {
        $script:ReacxState.LogQueue.Enqueue($line)
    }

    try {
        if ($script:ReacxState -and $script:ReacxState.LogFile) {
            $parent = Split-Path -Path $script:ReacxState.LogFile -Parent
            if ($parent -and -not (Test-Path -LiteralPath $parent)) {
                New-Item -ItemType Directory -Path $parent -Force | Out-Null
            }
            [System.IO.File]::AppendAllText($script:ReacxState.LogFile, ($line + "`r`n"), [System.Text.Encoding]::UTF8)
        }
    } catch {}

    if (-not $script:ReacxState.SuppressConsole) {
        $color = switch ($Level) {
            "OK"     { "Green" }
            "WARN"   { "Yellow" }
            "ERR"    { "Red" }
            "DRYRUN" { "Cyan" }
            default  { "Gray" }
        }
        Write-Host $line -ForegroundColor $color
    }
}

function Invoke-ReacxSelfElevate {
    param(
        [string]$ScriptPath = "",
        [string]$BundledFunctionName = "",
        [hashtable]$ForwardParams = @{}
    )

    if (Test-ReacxAdmin) {
        $script:ReacxState.IsAdmin = $true
        return $true
    }

    if ($script:ReacxState.SkipElevation) {
        $script:ReacxState.IsAdmin = $false
        Write-ReacxLog "Running without Administrator privileges (-SkipElevation). System-wide tweaks will dry-run or fail." "WARN"
        return $true
    }

    Write-ReacxLog "Administrator privileges required. Requesting UAC elevation..." "INFO"

    $psExe = $null
    try { $psExe = (Get-Process -Id $PID -ErrorAction SilentlyContinue).Path } catch {}
    if (-not $psExe) { $psExe = "powershell.exe" }

    $argParts = New-Object System.Collections.ArrayList
    [void]$argParts.Add("-NoProfile")
    [void]$argParts.Add("-ExecutionPolicy")
    [void]$argParts.Add("Bypass")
    [void]$argParts.Add("-STA")

    $tempLauncher = $null
    if ($ScriptPath -and (Test-Path -LiteralPath $ScriptPath)) {
        [void]$argParts.Add("-File")
        [void]$argParts.Add('"' + $ScriptPath + '"')
        foreach ($key in $ForwardParams.Keys) {
            $val = $ForwardParams[$key]
            if ($val -is [switch] -or $val -is [bool]) {
                if ($val) { [void]$argParts.Add("-$key") }
            } elseif ($null -ne $val -and "$val" -ne "") {
                $escaped = "$val".Replace('"', '\"')
                [void]$argParts.Add("-$key")
                [void]$argParts.Add('"' + $escaped + '"')
            }
        }
    } elseif ($BundledFunctionName -and (Test-Path "function:$BundledFunctionName")) {
        $fnBody = (Get-Item "function:$BundledFunctionName").ScriptBlock.ToString()
        $tempLauncher = Join-Path $env:TEMP ("Reacx-Elevated-" + ([guid]::NewGuid().ToString("N").Substring(0, 8)) + ".ps1")
        $paramLiteralParts = New-Object System.Collections.ArrayList
        foreach ($key in $ForwardParams.Keys) {
            $val = $ForwardParams[$key]
            if ($val -is [switch] -or $val -is [bool]) {
                if ($val) { [void]$paramLiteralParts.Add("-$key") }
            } elseif ($null -ne $val -and "$val" -ne "") {
                $safeVal = "$val".Replace("'", "''")
                [void]$paramLiteralParts.Add("-$key '$safeVal'")
            }
        }
        $invokeArgs = $paramLiteralParts.ToArray() -join " "
        $launcherContent = @(
            "try {"
            "function $BundledFunctionName {"
            $fnBody
            "}"
            "$BundledFunctionName $invokeArgs"
            "} finally {"
            '  if ($PSCommandPath -and (Test-Path -LiteralPath $PSCommandPath)) {'
            '    Remove-Item -LiteralPath $PSCommandPath -Force -ErrorAction SilentlyContinue'
            '  }'
            "}"
        ) -join "`r`n"
        Write-ReacxTextFile -Path $tempLauncher -Content $launcherContent -Utf8Bom $true
        [void]$argParts.Add("-File")
        [void]$argParts.Add('"' + $tempLauncher + '"')
    } else {
        Write-ReacxLog "Cannot auto-elevate because script source path could not be resolved. Re-run PowerShell as Administrator." "ERR"
        return $false
    }

    try {
        Start-Process -FilePath $psExe -ArgumentList ($argParts.ToArray() -join " ") -Verb RunAs | Out-Null
        return $false
    } catch {
        if ($tempLauncher -and (Test-Path -LiteralPath $tempLauncher)) {
            Remove-Item -LiteralPath $tempLauncher -Force -ErrorAction SilentlyContinue
        }
        Write-ReacxLog "UAC elevation cancelled or failed: $($_.Exception.Message)" "ERR"
        return $false
    }
}

function New-ReacxRestorePoint {
    param([string]$Description = "Reacx PC Optimizer Backup")

    if ($script:ReacxState.DryRun) {
        Write-ReacxLog "Would create System Restore Point: '$Description'" "DRYRUN"
        return $true
    }
    if (-not (Test-ReacxAdmin)) {
        Write-ReacxLog "Skipping System Restore Point (requires Administrator)." "WARN"
        return $false
    }

    try {
        Write-ReacxLog "Creating System Restore Point '$Description' on $env:SystemDrive..." "INFO"
        try { Enable-ComputerRestore -Drive $env:SystemDrive -ErrorAction SilentlyContinue } catch {}
        $srKey = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore"
        if (Test-Path -LiteralPath $srKey) {
            $existingFreq = Get-ItemProperty -LiteralPath $srKey -Name "SystemRestorePointCreationFrequency" -ErrorAction SilentlyContinue
            if (-not $existingFreq) {
                New-ItemProperty -LiteralPath $srKey -Name "SystemRestorePointCreationFrequency" -Value 0 -PropertyType DWord -Force -ErrorAction SilentlyContinue | Out-Null
            }
        }
        Checkpoint-Computer -Description $Description -RestorePointType "MODIFY_SETTINGS" -ErrorAction Stop
        Write-ReacxLog "System Restore Point created: $Description" "OK"
        return $true
    } catch {
        Write-ReacxLog "Restore Point warning: $($_.Exception.Message)" "WARN"
        return $false
    }
}

function Save-ReacxRegistryBackup {
    param([string]$Path, [string]$Name)
    try {
        Initialize-ReacxDirectories
        $exists = $false
        $oldValue = $null
        $oldType = $null

        if (Test-Path -LiteralPath $Path) {
            $item = Get-Item -LiteralPath $Path -ErrorAction SilentlyContinue
            if ($item) {
                if ($Name -eq "(Default)") {
                    $defVal = $item.GetValue("")
                    if ($null -ne $defVal) {
                        $exists = $true
                        $oldValue = "$defVal"
                        $oldType = "String"
                    }
                } else {
                    $prop = Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction SilentlyContinue
                    if ($null -ne $prop) {
                        $exists = $true
                        $raw = $prop.$Name
                        if ($raw -is [byte[]]) {
                            $oldValue = [Convert]::ToBase64String($raw)
                        } else {
                            $oldValue = $raw
                        }
                        try { $oldType = $item.GetValueKind($Name).ToString() } catch { $oldType = "Unknown" }
                    }
                }
            }
        }

        $entry = New-Object PSObject -Property @{
            timestamp = (Get-Date).ToString("o")
            path      = $Path
            name      = $Name
            existed   = $exists
            value     = $oldValue
            type      = $oldType
        }
        [void]$script:ReacxState.BackupEntries.Add($entry)
        $json = ConvertTo-ReacxJson -InputObject $script:ReacxState.BackupEntries -Depth 6
        Write-ReacxTextFile -Path $script:ReacxState.BackupFile -Content $json -Utf8Bom $false
    } catch {}
}

function Set-ReacxRegistryValue {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Type,
        [Parameter(Mandatory = $true)]$Value
    )

    if ($script:ReacxState.DryRun) {
        Write-ReacxLog "Would set registry [$Path] $Name ($Type) = $Value" "DRYRUN"
        return $true
    }

    Save-ReacxRegistryBackup -Path $Path -Name $Name

    if (-not (Test-Path -LiteralPath $Path)) {
        New-Item -Path $Path -Force -ErrorAction Stop | Out-Null
    }

    if ($Name -eq "(Default)") {
        Set-Item -LiteralPath $Path -Value ([string]$Value) -ErrorAction Stop
        return $true
    }

    $typedVal = $Value
    if ($Type -eq "DWord") {
        $typedVal = [int32]([int64]$Value)
    } elseif ($Type -eq "QWord") {
        $typedVal = [int64]$Value
    } elseif ($Type -eq "String" -or $Type -eq "ExpandString") {
        $typedVal = [string]$Value
    }

    New-ItemProperty -LiteralPath $Path -Name $Name -Value $typedVal -PropertyType $Type -Force -ErrorAction Stop | Out-Null
    return $true
}

function Remove-ReacxRegistryValue {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Name
    )

    if ($script:ReacxState.DryRun) {
        Write-ReacxLog "Would remove registry [$Path] $Name" "DRYRUN"
        return $true
    }

    if (-not (Test-Path -LiteralPath $Path)) { return $true }

    Save-ReacxRegistryBackup -Path $Path -Name $Name

    if ($Name -eq "(Default)") {
        Remove-ItemProperty -LiteralPath $Path -Name "(Default)" -ErrorAction SilentlyContinue
        return $true
    }

    $prop = Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction SilentlyContinue
    if ($null -ne $prop) {
        Remove-ItemProperty -LiteralPath $Path -Name $Name -Force -ErrorAction Stop
    }
    return $true
}

function Test-ReacxRegistryValue {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)]$ExpectedValue,
        [string]$Type = "DWord"
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        return ($ExpectedValue -eq "__DELETE__")
    }

    $item = Get-Item -LiteralPath $Path -ErrorAction SilentlyContinue
    if (-not $item) { return $false }

    if ($Name -eq "(Default)") {
        $cur = $item.GetValue("")
        if ($ExpectedValue -eq "__DELETE__") { return ($null -eq $cur) }
        return ("$cur" -eq "$ExpectedValue")
    }

    $prop = Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction SilentlyContinue
    if ($null -eq $prop) {
        return ($ExpectedValue -eq "__DELETE__")
    }
    if ($ExpectedValue -eq "__DELETE__") { return $false }

    $actual = $prop.$Name
    if ($Type -eq "DWord") {
        return ([int32]([int64]$actual) -eq [int32]([int64]$ExpectedValue))
    } elseif ($Type -eq "QWord") {
        return ([int64]$actual -eq [int64]$ExpectedValue)
    }
    return ("$actual" -eq "$ExpectedValue")
}

function Set-ReacxServiceStartup {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$StartupType
    )

    $svc = Get-Service -Name $Name -ErrorAction SilentlyContinue
    if (-not $svc) {
        Write-ReacxLog "Service '$Name' not present on this Windows edition; skipped." "INFO"
        return $true
    }

    if ($script:ReacxState.DryRun) {
        Write-ReacxLog "Would set service '$Name' startup to $StartupType" "DRYRUN"
        return $true
    }

    try {
        Set-Service -Name $Name -StartupType $StartupType -ErrorAction Stop
    } catch {
        # Fallback to sc.exe / registry Start for protected/PS 2.0 services
        $code = switch ($StartupType) { "Automatic" { "auto" } "Manual" { "demand" } "Disabled" { "disabled" } default { "demand" } }
        & sc.exe config $Name start= $code | Out-Null
    }

    if ($StartupType -eq "Disabled" -and $svc.Status -eq "Running") {
        Stop-Service -Name $Name -Force -ErrorAction SilentlyContinue
    }
    return $true
}

function Test-ReacxServiceStartup {
    param([Parameter(Mandatory = $true)][string]$Name, [Parameter(Mandatory = $true)][string]$ExpectedStartupType)
    $regPath = "HKLM:\SYSTEM\CurrentControlSet\Services\$Name"
    if (-not (Test-Path -LiteralPath $regPath)) { return $true }

    $startProp = Get-ItemProperty -LiteralPath $regPath -Name "Start" -ErrorAction SilentlyContinue
    if ($null -eq $startProp) { return $false }

    $expectedCode = switch ($ExpectedStartupType) {
        "Automatic" { 2 }
        "Manual"    { 3 }
        "Disabled"  { 4 }
        default     { 3 }
    }
    return ([int]$startProp.Start -eq $expectedCode)
}

function Set-ReacxScheduledTaskState {
    param(
        [Parameter(Mandatory = $true)][string]$TaskPath,
        [Parameter(Mandatory = $true)][string]$TaskName,
        [Parameter(Mandatory = $true)][string]$Action
    )

    $fullTask = ($TaskPath.TrimEnd('\') + "\" + $TaskName).Trim()

    if (Get-Command Get-ScheduledTask -ErrorAction SilentlyContinue) {
        $task = Get-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -ErrorAction SilentlyContinue
        if (-not $task) { return $true }
        if ($script:ReacxState.DryRun) {
            Write-ReacxLog "Would $Action scheduled task '$fullTask'" "DRYRUN"
            return $true
        }
        if ($Action -eq "Disable") {
            Disable-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -ErrorAction SilentlyContinue | Out-Null
        } else {
            Enable-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -ErrorAction SilentlyContinue | Out-Null
        }
        return $true
    }

    # Windows 7 / PS 2.0 fallback via schtasks.exe (ProcessStartInfo avoids NativeCommandError under EAP=Stop)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = "schtasks.exe"
    $psi.Arguments = ('/Query /TN "' + $fullTask + '"')
    $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.CreateNoWindow = $true
    $p = [System.Diagnostics.Process]::Start($psi); $p.WaitForExit()
    if ($p.ExitCode -ne 0) { return $true }
    if ($script:ReacxState.DryRun) {
        Write-ReacxLog "Would $Action scheduled task '$fullTask' (schtasks)" "DRYRUN"
        return $true
    }
    $flag = if ($Action -eq "Disable") { "/DISABLE" } else { "/ENABLE" }
    $psi2 = New-Object System.Diagnostics.ProcessStartInfo
    $psi2.FileName = "schtasks.exe"; $psi2.Arguments = ('/Change /TN "' + $fullTask + '" ' + $flag)
    $psi2.UseShellExecute = $false; $psi2.RedirectStandardOutput = $true; $psi2.RedirectStandardError = $true; $psi2.CreateNoWindow = $true
    $p2 = [System.Diagnostics.Process]::Start($psi2); $p2.WaitForExit()
    return $true
}

function Test-ReacxScheduledTaskDisabled {
    param([string]$TaskPath, [string]$TaskName)
    $fullTask = ($TaskPath.TrimEnd('\') + "\" + $TaskName).Trim()

    if (Get-Command Get-ScheduledTask -ErrorAction SilentlyContinue) {
        $task = Get-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -ErrorAction SilentlyContinue
        if (-not $task) { return $true }
        return ($task.State -eq "Disabled")
    }

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = "schtasks.exe"
    $psi.Arguments = ('/Query /TN "' + $fullTask + '" /FO CSV /NH')
    $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.CreateNoWindow = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    $qOut = $p.StandardOutput.ReadToEnd()
    [void]$p.StandardError.ReadToEnd()
    $p.WaitForExit()
    if ($p.ExitCode -ne 0) { return $true }
    return ($qOut -match 'Disabled')
}
# --- END MODULE: functions\Core.ps1 ---

# --- BEGIN MODULE: functions\SystemInfo.ps1 ---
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
# --- END MODULE: functions\SystemInfo.ps1 ---

# --- BEGIN MODULE: functions\GamingEngine.ps1 ---
# ==============================================================================
# SECTION 2A: GAMING, NETWORK, INPUT & OS-SPECIFIC ENGINE HELPERS
# ==============================================================================

# --- Classic Context Menu (Win 11) ---
function Test-ReacxClassicContextMenu {
    return (Test-Path -LiteralPath "HKCU:\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32")
}

function Enable-ReacxClassicContextMenu {
    Set-ReacxRegistryValue -Path "HKCU:\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32" -Name "(Default)" -Type "String" -Value "" | Out-Null
    Write-ReacxLog "Classic Context Menu enabled (restart Explorer to apply immediately)." "OK"
}

function Disable-ReacxClassicContextMenu {
    $key = "HKCU:\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}"
    if ($script:ReacxState.DryRun) {
        Write-ReacxLog "Would remove registry key '$key'" "DRYRUN"
        return
    }
    if (Test-Path -LiteralPath $key) {
        Remove-Item -LiteralPath $key -Recurse -Force -ErrorAction Stop
    }
    Write-ReacxLog "Restored Windows 11 modern context menu." "OK"
}

# --- Hibernation & Fast Startup (Win7 - Win11) ---
function Test-ReacxHibernationDisabled {
    $hib = Get-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Control\Power" -Name "HibernateEnabled" -ErrorAction SilentlyContinue
    if ($hib -and $hib.HibernateEnabled -eq 0) { return $true }
    return $false
}

function Disable-ReacxHibernation {
    $osInfo = Get-ReacxOsInfo
    if ($script:ReacxState.DryRun) {
        Write-ReacxLog "Would run 'powercfg /hibernate off' and disable Fast Startup (Win8+)" "DRYRUN"
        return
    }
    & powercfg.exe /hibernate off | Out-Null
    if ($osInfo.OsKey -ne "Win7") {
        Set-ReacxRegistryValue -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power" -Name "HiberbootEnabled" -Type "DWord" -Value 0 | Out-Null
    }
    Write-ReacxLog "Hibernation disabled." "OK"
}

function Enable-ReacxHibernation {
    $osInfo = Get-ReacxOsInfo
    if ($script:ReacxState.DryRun) {
        Write-ReacxLog "Would run 'powercfg /hibernate on' and enable Fast Startup (Win8+)" "DRYRUN"
        return
    }
    & powercfg.exe /hibernate on | Out-Null
    if ($osInfo.OsKey -ne "Win7") {
        Set-ReacxRegistryValue -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power" -Name "HiberbootEnabled" -Type "DWord" -Value 1 | Out-Null
    }
    Write-ReacxLog "Hibernation restored." "OK"
}

# --- Performance Power Plan (Ultimate Performance on Win10/11, High Performance on Win7/8) ---
function Get-ReacxGamingPlanGuid {
    $list = & powercfg.exe /list 2>$null
    foreach ($line in $list) {
        if ($line -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}).*\(Reacx (Ultimate|High Performance) Gaming\)') {
            return $Matches[1]
        }
    }
    return $null
}

function Test-ReacxGamingPowerPlan {
    $active = & powercfg.exe /getactivescheme 2>$null
    return ($active -match 'Reacx (Ultimate|High Performance) Gaming' -or $active -match 'Ultimate Performance' -or $active -match 'High performance')
}

function Enable-ReacxGamingPowerPlan {
    $osInfo = Get-ReacxOsInfo
    $useUltimate = (@("Win10", "Win11") -contains $osInfo.OsKey)

    if ($script:ReacxState.DryRun) {
        $targetName = if ($useUltimate) { "Reacx Ultimate Gaming (or High Performance fallback)" } else { "Reacx High Performance Gaming" }
        Write-ReacxLog "Would activate '$targetName' power plan and tune CPU/USB/PCIe AC settings." "DRYRUN"
        return
    }

    $guid = Get-ReacxGamingPlanGuid
    if (-not $guid) {
        $dupOut = ""
        if ($useUltimate) {
            $dupOut = & powercfg.exe /duplicatescheme e9a42b02-d5df-448d-aa00-03f14749eb61 2>&1 | Out-String
        }
        if (-not $useUltimate -or $LASTEXITCODE -ne 0 -or $dupOut -notmatch '([0-9a-fA-F-]{36})') {
            $dupOut = & powercfg.exe /duplicatescheme 8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c 2>&1 | Out-String
        }
        if ($dupOut -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})') {
            $guid = $Matches[1]
            $planTitle = if ($useUltimate) { "Reacx Ultimate Gaming" } else { "Reacx High Performance Gaming" }
            & powercfg.exe /changename $guid $planTitle "Low-latency gaming power plan created by Reacx" | Out-Null
        }
    }

    if (-not $guid) {
        # Fallback: clone currently active scheme (e.g. Modern Standby systems)
        $activeOut = & powercfg.exe /getactivescheme 2>$null
        if ($activeOut -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})') {
            $dupOut = & powercfg.exe /duplicatescheme $Matches[1] 2>&1 | Out-String
            if ($dupOut -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})') {
                $guid = $Matches[1]
                & powercfg.exe /changename $guid "Reacx High Performance Gaming" "Low-latency gaming power plan created by Reacx" | Out-Null
            }
        }
    }

    if (-not $guid) {
        & powercfg.exe /setactive 8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c 2>$null
        Write-ReacxLog "Activated built-in High Performance power plan." "OK"
        return
    }

    & powercfg.exe /setactive $guid | Out-Null
    & powercfg.exe /setacvalueindex $guid 54533251-82be-4824-96c1-47b60b740d00 893dee8e-2bef-41e0-89c6-b55d0929964c 100 2>$null
    & powercfg.exe /setacvalueindex $guid 54533251-82be-4824-96c1-47b60b740d00 bc5038f7-23e0-4960-96da-33abaf5935ec 100 2>$null
    & powercfg.exe /setacvalueindex $guid 54533251-82be-4824-96c1-47b60b740d00 0cc5b647-c1df-4637-891a-dec35c318583 100 2>$null
    & powercfg.exe /setacvalueindex $guid 2a737441-1930-4402-8d77-b2bebba308a3 48e6b7a6-50f5-4782-a5d4-53bb8f07e226 0 2>$null
    & powercfg.exe /setacvalueindex $guid 501a4d13-42af-4429-9fd1-a8218c268e20 ee12f906-d277-404b-b6da-e5fa1a576df5 0 2>$null
    & powercfg.exe /setactive $guid | Out-Null
    Write-ReacxLog "Activated custom gaming power plan ($guid)." "OK"
}

function Disable-ReacxGamingPowerPlan {
    if ($script:ReacxState.DryRun) {
        Write-ReacxLog "Would switch back to Balanced power plan." "DRYRUN"
        return
    }
    & powercfg.exe /setactive 381b4222-f694-41f0-9685-ff5bb260df2e 2>$null
    Write-ReacxLog "Switched power plan back to Windows Balanced." "OK"
}

# --- Game Mode & Windowed Game Optimizations (Win10/11) ---
function Test-ReacxGameModeAndWindowed {
    $gm = Test-ReacxRegistryValue -Path "HKCU:\Software\Microsoft\GameBar" -Name "AutoGameModeEnabled" -ExpectedValue 1 -Type "DWord"
    $dx = Get-ItemProperty -LiteralPath "HKCU:\Software\Microsoft\DirectX\UserGpuPreferences" -Name "DirectXUserGlobalSettings" -ErrorAction SilentlyContinue
    $hasSwap = ($dx -and $dx.DirectXUserGlobalSettings -match 'SwapEffectUpgradeEnable=1')
    return ($gm -and $hasSwap)
}

function Enable-ReacxGameModeAndWindowed {
    Set-ReacxRegistryValue -Path "HKCU:\Software\Microsoft\GameBar" -Name "AllowAutoGameMode" -Type "DWord" -Value 1 | Out-Null
    Set-ReacxRegistryValue -Path "HKCU:\Software\Microsoft\GameBar" -Name "AutoGameModeEnabled" -Type "DWord" -Value 1 | Out-Null

    $dxPath = "HKCU:\Software\Microsoft\DirectX\UserGpuPreferences"
    $existing = ""
    if (Test-Path -LiteralPath $dxPath) {
        $prop = Get-ItemProperty -LiteralPath $dxPath -Name "DirectXUserGlobalSettings" -ErrorAction SilentlyContinue
        if ($prop) { $existing = [string]$prop.DirectXUserGlobalSettings }
    }
    $parts = @($existing -split ';' | Where-Object { $_ -and $_ -notmatch '^SwapEffectUpgradeEnable=' -and $_ -notmatch '^VRROptimizeEnable=' })
    $parts += "SwapEffectUpgradeEnable=1"
    $parts += "VRROptimizeEnable=1"
    $merged = ($parts -join ';') + ';'
    Set-ReacxRegistryValue -Path $dxPath -Name "DirectXUserGlobalSettings" -Type "String" -Value $merged | Out-Null
}

function Disable-ReacxGameModeAndWindowed {
    Set-ReacxRegistryValue -Path "HKCU:\Software\Microsoft\GameBar" -Name "AutoGameModeEnabled" -Type "DWord" -Value 0 | Out-Null
    $dxPath = "HKCU:\Software\Microsoft\DirectX\UserGpuPreferences"
    if (Test-Path -LiteralPath $dxPath) {
        $prop = Get-ItemProperty -LiteralPath $dxPath -Name "DirectXUserGlobalSettings" -ErrorAction SilentlyContinue
        if ($prop) {
            $parts = @([string]$prop.DirectXUserGlobalSettings -split ';' | Where-Object { $_ -and $_ -notmatch '^SwapEffectUpgradeEnable=' })
            if ($parts.Count -gt 0) {
                Set-ReacxRegistryValue -Path $dxPath -Name "DirectXUserGlobalSettings" -Type "String" -Value (($parts -join ';') + ';') | Out-Null
            } else {
                Remove-ReacxRegistryValue -Path $dxPath -Name "DirectXUserGlobalSettings" | Out-Null
            }
        }
    }
}

# --- GPU MSI Mode (Win7 - Win11) ---
function Get-ReacxPciGpuIds {
    $gpus = @(Get-ReacxWmiOrCim -ClassName "Win32_VideoController") | Where-Object { $_.PNPDeviceID -like 'PCI\*' }
    return $gpus
}

function Test-ReacxGpuMsiMode {
    $gpus = Get-ReacxPciGpuIds
    if (-not $gpus -or $gpus.Count -eq 0) { return $false }
    foreach ($gpu in $gpus) {
        $msiPath = "HKLM:\SYSTEM\CurrentControlSet\Enum\$($gpu.PNPDeviceID)\Device Parameters\Interrupt Management\MessageSignaledInterruptProperties"
        if (-not (Test-ReacxRegistryValue -Path $msiPath -Name "MSISupported" -ExpectedValue 1 -Type "DWord")) {
            return $false
        }
    }
    return $true
}

function Enable-ReacxGpuMsiMode {
    $gpus = Get-ReacxPciGpuIds
    if (-not $gpus -or $gpus.Count -eq 0) {
        Write-ReacxLog "No physical PCI GPU found; skipping GPU MSI Mode." "WARN"
        return
    }
    foreach ($gpu in $gpus) {
        $msiPath = "HKLM:\SYSTEM\CurrentControlSet\Enum\$($gpu.PNPDeviceID)\Device Parameters\Interrupt Management\MessageSignaledInterruptProperties"
        Set-ReacxRegistryValue -Path $msiPath -Name "MSISupported" -Type "DWord" -Value 1 | Out-Null
        Write-ReacxLog "GPU MSI Mode ensured for $($gpu.Name)" "OK"
    }
}

function Disable-ReacxGpuMsiMode {
    $gpus = Get-ReacxPciGpuIds
    foreach ($gpu in $gpus) {
        $msiPath = "HKLM:\SYSTEM\CurrentControlSet\Enum\$($gpu.PNPDeviceID)\Device Parameters\Interrupt Management\MessageSignaledInterruptProperties"
        if (Test-Path -LiteralPath $msiPath) {
            Set-ReacxRegistryValue -Path $msiPath -Name "MSISupported" -Type "DWord" -Value 0 | Out-Null
        }
    }
}

# --- NVIDIA Telemetry ---
function Test-ReacxNvidiaTelemetryDisabled {
    $svc = Get-Service -Name "NvTelemetryContainer" -ErrorAction SilentlyContinue
    if (-not $svc) { return $true }
    return (Test-ReacxServiceStartup -Name "NvTelemetryContainer" -ExpectedStartupType "Disabled")
}

function Disable-ReacxNvidiaTelemetry {
    $svc = Get-Service -Name "NvTelemetryContainer" -ErrorAction SilentlyContinue
    if ($svc) {
        Set-ReacxServiceStartup -Name "NvTelemetryContainer" -StartupType "Disabled" | Out-Null
        Write-ReacxLog "Disabled NvTelemetryContainer service." "OK"
    } else {
        Write-ReacxLog "NVIDIA telemetry service not installed; skipped." "INFO"
    }
    if (Get-Command Get-ScheduledTask -ErrorAction SilentlyContinue) {
        $tasks = Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -like "NvTmRep*" -or $_.TaskName -like "NvTmMon*" }
        foreach ($t in $tasks) {
            Set-ReacxScheduledTaskState -TaskPath $t.TaskPath -TaskName $t.TaskName -Action "Disable" | Out-Null
        }
    }
}

function Enable-ReacxNvidiaTelemetry {
    $svc = Get-Service -Name "NvTelemetryContainer" -ErrorAction SilentlyContinue
    if ($svc) {
        Set-ReacxServiceStartup -Name "NvTelemetryContainer" -StartupType "Automatic" | Out-Null
    }
    if (Get-Command Get-ScheduledTask -ErrorAction SilentlyContinue) {
        $tasks = Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -like "NvTmRep*" -or $_.TaskName -like "NvTmMon*" }
        foreach ($t in $tasks) {
            Set-ReacxScheduledTaskState -TaskPath $t.TaskPath -TaskName $t.TaskName -Action "Enable" | Out-Null
        }
    }
}

# --- Network: Nagle's Algorithm (Cross-OS: Win7 WMI fallback + Win8+ Get-NetAdapter) ---
function Get-ReacxActiveNicInterfaceKeys {
    $keys = New-Object System.Collections.ArrayList
    try {
        if (Get-Command Get-NetAdapter -ErrorAction SilentlyContinue) {
            $adapters = Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq "Up" }
            if (-not $adapters) {
                $adapters = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq "Up" -and $_.InterfaceGuid }
            }
            foreach ($nic in $adapters) {
                if ($nic.InterfaceGuid) {
                    $path = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$($nic.InterfaceGuid)"
                    if (Test-Path -LiteralPath $path) { [void]$keys.Add($path) }
                }
            }
        } else {
            # Win7 fallback via Win32_NetworkAdapterConfiguration
            $cfgs = Get-ReacxWmiOrCim -ClassName "Win32_NetworkAdapterConfiguration" -Filter "IPEnabled = TRUE"
            foreach ($c in $cfgs) {
                if ($c.SettingID) {
                    $path = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$($c.SettingID)"
                    if (Test-Path -LiteralPath $path) { [void]$keys.Add($path) }
                }
            }
        }
    } catch {}
    return ,$keys.ToArray()
}

function Test-ReacxLowLatencyTcp {
    $keys = Get-ReacxActiveNicInterfaceKeys
    if (-not $keys -or $keys.Count -eq 0) { return $false }
    foreach ($k in $keys) {
        $ack = Test-ReacxRegistryValue -Path $k -Name "TcpAckFrequency" -ExpectedValue 1 -Type "DWord"
        $nodelay = Test-ReacxRegistryValue -Path $k -Name "TCPNoDelay" -ExpectedValue 1 -Type "DWord"
        if (-not ($ack -and $nodelay)) { return $false }
    }
    return $true
}

function Enable-ReacxLowLatencyTcp {
    $keys = Get-ReacxActiveNicInterfaceKeys
    if (-not $keys -or $keys.Count -eq 0) {
        Write-ReacxLog "No active network adapters found for Nagle optimization." "WARN"
        return
    }
    foreach ($k in $keys) {
        Set-ReacxRegistryValue -Path $k -Name "TcpAckFrequency" -Type "DWord" -Value 1 | Out-Null
        Set-ReacxRegistryValue -Path $k -Name "TCPNoDelay" -Type "DWord" -Value 1 | Out-Null
    }
    Write-ReacxLog "Disabled Nagle's algorithm on $($keys.Count) active adapter(s)." "OK"
}

function Disable-ReacxLowLatencyTcp {
    $keys = Get-ReacxActiveNicInterfaceKeys
    foreach ($k in $keys) {
        Remove-ReacxRegistryValue -Path $k -Name "TcpAckFrequency" | Out-Null
        Remove-ReacxRegistryValue -Path $k -Name "TCPNoDelay" | Out-Null
    }
}

# --- Network Adapter Power Saving & EEE (Win8+ NetAdapter + Win7 PnPCapabilities fallback) ---
function Test-ReacxNicPowerSavingDisabled {
    try {
        if (Get-Command Get-NetAdapterPowerManagement -ErrorAction SilentlyContinue) {
            $adapters = Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq "Up" }
            if (-not $adapters) { return $false }
            foreach ($nic in $adapters) {
                $pm = Get-NetAdapterPowerManagement -Name $nic.Name -ErrorAction SilentlyContinue
                if ($pm -and $pm.DeviceSleepOnDisconnect -eq "Enabled") { return $false }
                $eee = Get-NetAdapterAdvancedProperty -Name $nic.Name -RegistryKeyword "*EEE" -ErrorAction SilentlyContinue
                if ($eee -and $eee.RegistryValue -contains "1") { return $false }
            }
            return $true
        }
        $nicClass = "HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4D36E972-E325-11CE-BFC1-08002BE10318}"
        $subKeys = Get-ChildItem -LiteralPath $nicClass -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^\d{4}$' }
        foreach ($sk in $subKeys) {
            $p = Get-ItemProperty -LiteralPath $sk.PSPath -ErrorAction SilentlyContinue
            if ($p -and $p.NetCfgInstanceId -and $p.PnPCapabilities -eq 24) { return $true }
        }
        return $false
    } catch {
        return $false
    }
}

function Disable-ReacxNicPowerSaving {
    if (Get-Command Disable-NetAdapterPowerManagement -ErrorAction SilentlyContinue) {
        $adapters = Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq "Up" }
        if (-not $adapters) {
            Write-ReacxLog "No active physical network adapters found." "WARN"
            return
        }
        foreach ($nic in $adapters) {
            if ($script:ReacxState.DryRun) {
                Write-ReacxLog "Would disable EEE & power saving on adapter '$($nic.Name)'" "DRYRUN"
                continue
            }
            try { Disable-NetAdapterPowerManagement -Name $nic.Name -NoRestart -ErrorAction SilentlyContinue | Out-Null } catch {}
            foreach ($kw in @("*EEE", "EEELinkAdvertisement", "GreenEthernet", "*PowerSavingMode", "PowerSavingMode")) {
                $prop = Get-NetAdapterAdvancedProperty -Name $nic.Name -RegistryKeyword $kw -ErrorAction SilentlyContinue
                if ($prop) {
                    Set-NetAdapterAdvancedProperty -Name $nic.Name -RegistryKeyword $kw -RegistryValue 0 -NoRestart -ErrorAction SilentlyContinue | Out-Null
                }
            }
            Write-ReacxLog "Optimized power saving settings on NIC '$($nic.Name)'." "OK"
        }
        return
    }

    # Win7 fallback
    $nicClass = "HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4D36E972-E325-11CE-BFC1-08002BE10318}"
    $subKeys = Get-ChildItem -LiteralPath $nicClass -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^\d{4}$' }
    foreach ($sk in $subKeys) {
        $p = Get-ItemProperty -LiteralPath $sk.PSPath -ErrorAction SilentlyContinue
        if ($p -and $p.NetCfgInstanceId) {
            Set-ReacxRegistryValue -Path $sk.PSPath -Name "PnPCapabilities" -Type "DWord" -Value 24 | Out-Null
        }
    }
    Write-ReacxLog "Disabled NIC power saving (PnPCapabilities=24)." "OK"
}

function Enable-ReacxNicPowerSaving {
    if (Get-Command Enable-NetAdapterPowerManagement -ErrorAction SilentlyContinue) {
        $adapters = Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq "Up" }
        foreach ($nic in $adapters) {
            if ($script:ReacxState.DryRun) {
                Write-ReacxLog "Would re-enable power saving on adapter '$($nic.Name)'" "DRYRUN"
                continue
            }
            try { Enable-NetAdapterPowerManagement -Name $nic.Name -NoRestart -ErrorAction SilentlyContinue | Out-Null } catch {}
            foreach ($kw in @("*EEE", "GreenEthernet")) {
                $prop = Get-NetAdapterAdvancedProperty -Name $nic.Name -RegistryKeyword $kw -ErrorAction SilentlyContinue
                if ($prop) {
                    Set-NetAdapterAdvancedProperty -Name $nic.Name -RegistryKeyword $kw -RegistryValue 1 -NoRestart -ErrorAction SilentlyContinue | Out-Null
                }
            }
        }
        return
    }

    $nicClass = "HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4D36E972-E325-11CE-BFC1-08002BE10318}"
    $subKeys = Get-ChildItem -LiteralPath $nicClass -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^\d{4}$' }
    foreach ($sk in $subKeys) {
        $p = Get-ItemProperty -LiteralPath $sk.PSPath -ErrorAction SilentlyContinue
        if ($p -and $p.NetCfgInstanceId) {
            Set-ReacxRegistryValue -Path $sk.PSPath -Name "PnPCapabilities" -Type "DWord" -Value 0 | Out-Null
        }
    }
}

# --- Cloudflare DNS (Win7 netsh/WMI + Win8+ NetTCPIP) ---
function Test-ReacxCloudflareDns {
    try {
        if (Get-Command Get-DnsClientServerAddress -ErrorAction SilentlyContinue) {
            $adapters = Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq "Up" }
            foreach ($nic in $adapters) {
                $dns = Get-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
                if ($dns -and ($dns.ServerAddresses -contains "1.1.1.1")) { return $true }
            }
        } else {
            $cfgs = Get-ReacxWmiOrCim -ClassName "Win32_NetworkAdapterConfiguration" -Filter "IPEnabled = TRUE"
            foreach ($c in $cfgs) {
                if ($c.DNSServerSearchOrder -and ($c.DNSServerSearchOrder -contains "1.1.1.1")) { return $true }
            }
        }
    } catch {}
    return $false
}

function Enable-ReacxCloudflareDns {
    Set-ReacxDnsProvider -Primary "1.1.1.1" -Secondary "1.0.0.1" -Label "Cloudflare"
}

function Reset-ReacxDnsToDhcp {
    Set-ReacxDnsProvider -Primary "" -Secondary "" -Label "DHCP"
}

# --- Raw 1:1 Mouse Input (Win7 - Win11) ---
function Test-ReacxRawMouse {
    $s0 = Test-ReacxRegistryValue -Path "HKCU:\Control Panel\Mouse" -Name "MouseSpeed" -ExpectedValue "0" -Type "String"
    $t1 = Test-ReacxRegistryValue -Path "HKCU:\Control Panel\Mouse" -Name "MouseThreshold1" -ExpectedValue "0" -Type "String"
    $t2 = Test-ReacxRegistryValue -Path "HKCU:\Control Panel\Mouse" -Name "MouseThreshold2" -ExpectedValue "0" -Type "String"
    return ($s0 -and $t1 -and $t2)
}

function Enable-ReacxRawMouse {
    Set-ReacxRegistryValue -Path "HKCU:\Control Panel\Mouse" -Name "MouseSpeed" -Type "String" -Value "0" | Out-Null
    Set-ReacxRegistryValue -Path "HKCU:\Control Panel\Mouse" -Name "MouseThreshold1" -Type "String" -Value "0" | Out-Null
    Set-ReacxRegistryValue -Path "HKCU:\Control Panel\Mouse" -Name "MouseThreshold2" -Type "String" -Value "0" | Out-Null
    Set-ReacxRegistryValue -Path "HKCU:\Control Panel\Mouse" -Name "MouseSensitivity" -Type "String" -Value "10" | Out-Null

    [byte[]]$flatX = 0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00, 0xC0,0xCC,0x0C,0x00,0x00,0x00,0x00,0x00, 0x80,0x99,0x19,0x00,0x00,0x00,0x00,0x00, 0x40,0x66,0x26,0x00,0x00,0x00,0x00,0x00, 0x00,0x33,0x33,0x00,0x00,0x00,0x00,0x00
    [byte[]]$flatY = 0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00, 0x00,0x00,0x38,0x00,0x00,0x00,0x00,0x00, 0x00,0x00,0x70,0x00,0x00,0x00,0x00,0x00, 0x00,0x00,0xA8,0x00,0x00,0x00,0x00,0x00, 0x00,0x00,0xE0,0x00,0x00,0x00,0x00,0x00

    if ($script:ReacxState.DryRun) {
        Write-ReacxLog "Would write flat 1:1 SmoothMouseXCurve & SmoothMouseYCurve" "DRYRUN"
    } else {
        Save-ReacxRegistryBackup -Path "HKCU:\Control Panel\Mouse" -Name "SmoothMouseXCurve"
        Save-ReacxRegistryBackup -Path "HKCU:\Control Panel\Mouse" -Name "SmoothMouseYCurve"
        Set-ItemProperty -LiteralPath "HKCU:\Control Panel\Mouse" -Name "SmoothMouseXCurve" -Value $flatX -Type Binary -ErrorAction Stop
        Set-ItemProperty -LiteralPath "HKCU:\Control Panel\Mouse" -Name "SmoothMouseYCurve" -Value $flatY -Type Binary -ErrorAction Stop
    }
    Write-ReacxLog "Applied raw 1:1 mouse curve & disabled acceleration." "OK"
}

function Disable-ReacxRawMouse {
    Set-ReacxRegistryValue -Path "HKCU:\Control Panel\Mouse" -Name "MouseSpeed" -Type "String" -Value "1" | Out-Null
    Set-ReacxRegistryValue -Path "HKCU:\Control Panel\Mouse" -Name "MouseThreshold1" -Type "String" -Value "6" | Out-Null
    Set-ReacxRegistryValue -Path "HKCU:\Control Panel\Mouse" -Name "MouseThreshold2" -Type "String" -Value "10" | Out-Null
    [byte[]]$defX = 0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00, 0x15,0x6E,0x00,0x00,0x00,0x00,0x00,0x00, 0x00,0x40,0x01,0x00,0x00,0x00,0x00,0x00, 0x29,0xDC,0x03,0x00,0x00,0x00,0x00,0x00, 0x00,0x00,0x28,0x00,0x00,0x00,0x00,0x00
    [byte[]]$defY = 0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00, 0xFD,0x11,0x01,0x00,0x00,0x00,0x00,0x00, 0x00,0x24,0x04,0x00,0x00,0x00,0x00,0x00, 0x00,0xFC,0x12,0x00,0x00,0x00,0x00,0x00, 0x00,0xC0,0xBB,0x01,0x00,0x00,0x00,0x00
    if (-not $script:ReacxState.DryRun) {
        Set-ItemProperty -LiteralPath "HKCU:\Control Panel\Mouse" -Name "SmoothMouseXCurve" -Value $defX -Type Binary -ErrorAction SilentlyContinue
        Set-ItemProperty -LiteralPath "HKCU:\Control Panel\Mouse" -Name "SmoothMouseYCurve" -Value $defY -Type Binary -ErrorAction SilentlyContinue
    }
}

# --- Safe Bloatware Checklist & Removal (Win10/11) ---
function Get-ReacxBloatwareCatalog {
    return @(
        (New-Object PSObject -Property @{ Id = "Clipchamp.Clipchamp"; Name = "Clipchamp Video Editor"; Note = "Preinstalled video editor" }),
        (New-Object PSObject -Property @{ Id = "Microsoft.549981C3F5F10"; Name = "Cortana App"; Note = "Legacy Cortana UWP app" }),
        (New-Object PSObject -Property @{ Id = "Microsoft.BingNews"; Name = "Microsoft News"; Note = "Bing News feed app" }),
        (New-Object PSObject -Property @{ Id = "Microsoft.BingSearch"; Name = "Bing Web Search"; Note = "Bing integration package" }),
        (New-Object PSObject -Property @{ Id = "Microsoft.BingWeather"; Name = "MSN Weather"; Note = "Bing Weather app" }),
        (New-Object PSObject -Property @{ Id = "Microsoft.Copilot"; Name = "Microsoft Copilot"; Note = "Copilot app package" }),
        (New-Object PSObject -Property @{ Id = "Microsoft.GetHelp"; Name = "Get Help"; Note = "Support troubleshooter app" }),
        (New-Object PSObject -Property @{ Id = "Microsoft.Getstarted"; Name = "Tips / Get Started"; Note = "Windows tips & onboarding" }),
        (New-Object PSObject -Property @{ Id = "Microsoft.MicrosoftSolitaireCollection"; Name = "Microsoft Solitaire Collection"; Note = "Ad-supported preinstalled games" }),
        (New-Object PSObject -Property @{ Id = "Microsoft.People"; Name = "Microsoft People"; Note = "Contacts integration app" }),
        (New-Object PSObject -Property @{ Id = "Microsoft.PowerAutomateDesktop"; Name = "Power Automate Desktop"; Note = "Automation flow client" }),
        (New-Object PSObject -Property @{ Id = "Microsoft.Todos"; Name = "Microsoft To Do"; Note = "Task list client" }),
        (New-Object PSObject -Property @{ Id = "Microsoft.WindowsFeedbackHub"; Name = "Feedback Hub"; Note = "Telemetry & feedback app" }),
        (New-Object PSObject -Property @{ Id = "Microsoft.ZuneMusic"; Name = "Media Player / Groove"; Note = "Preinstalled music app" }),
        (New-Object PSObject -Property @{ Id = "Microsoft.ZuneVideo"; Name = "Movies & TV"; Note = "Preinstalled video app" }),
        (New-Object PSObject -Property @{ Id = "MicrosoftTeams"; Name = "Microsoft Teams (Personal)"; Note = "Consumer Teams chat" }),
        (New-Object PSObject -Property @{ Id = "MSTeams"; Name = "Microsoft Teams (New)"; Note = "Teams client package" })
    )
}

function Get-ReacxBloatwareInventory {
    $catalog = Get-ReacxBloatwareCatalog
    $installedSet = @{}
    if (Get-Command Get-AppxPackage -ErrorAction SilentlyContinue) {
        try {
            $pkgs = Get-AppxPackage -ErrorAction SilentlyContinue
            foreach ($p in $pkgs) {
                $installedSet[$p.Name] = $true
            }
        } catch {}
    }
    $res = New-Object System.Collections.ArrayList
    foreach ($item in $catalog) {
        $isInstalled = $installedSet.ContainsKey($item.Id)
        [void]$res.Add((New-Object PSObject -Property @{
            Id          = $item.Id
            Name        = $item.Name
            Note        = $item.Note
            IsInstalled = $isInstalled
        }))
    }
    return ,$res.ToArray()
}

function Remove-ReacxSelectedBloatware {
    param([string[]]$PackageIds)
    if (-not (Get-Command Get-AppxPackage -ErrorAction SilentlyContinue)) {
        Write-ReacxLog "AppX bloatware removal only applies to Windows 10/11." "WARN"
        return
    }
    if (-not $PackageIds -or $PackageIds.Count -eq 0) {
        $PackageIds = @(Get-ReacxBloatwareCatalog | ForEach-Object { $_.Id })
    }

    $found = @(Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue | Where-Object { $PackageIds -contains $_.Name })
    if (-not $found -or $found.Count -eq 0) {
        $found = @(Get-AppxPackage -ErrorAction SilentlyContinue | Where-Object { $PackageIds -contains $_.Name })
    }
    foreach ($pkg in $found) {
        if ($script:ReacxState.DryRun) {
            Write-ReacxLog "Would remove AppX bloatware: $($pkg.Name)" "DRYRUN"
        } else {
            Write-ReacxLog "Removing bloatware package: $($pkg.Name)" "INFO"
            Remove-AppxPackage -Package $pkg.PackageFullName -ErrorAction SilentlyContinue
        }
    }
    if (Get-Command Get-AppxProvisionedPackage -ErrorAction SilentlyContinue) {
        $prov = @(Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue | Where-Object { $PackageIds -contains $_.DisplayName })
        foreach ($p in $prov) {
            if ($script:ReacxState.DryRun) {
                Write-ReacxLog "Would deprovision AppX package: $($p.DisplayName)" "DRYRUN"
            } else {
                Remove-AppxProvisionedPackage -Online -PackageName $p.PackageName -ErrorAction SilentlyContinue | Out-Null
            }
        }
    }
    Write-ReacxLog "Safe AppX bloatware cleanup finished." "OK"
}

function Test-ReacxSafeBloatwareRemoved {
    if (-not (Get-Command Get-AppxPackage -ErrorAction SilentlyContinue)) { return $true }
    $patterns = @(Get-ReacxBloatwareCatalog | ForEach-Object { $_.Id })
    $installed = @(Get-AppxPackage -ErrorAction SilentlyContinue | Where-Object { $patterns -contains $_.Name })
    return ($installed.Count -eq 0)
}

function Remove-ReacxSafeBloatware {
    Remove-ReacxSelectedBloatware -PackageIds @(Get-ReacxBloatwareCatalog | ForEach-Object { $_.Id })
}

function Restore-ReacxBloatwareNote {
    Write-ReacxLog "Removed Microsoft Store bloat apps can be reinstalled anytime directly from Microsoft Store." "INFO"
}

# --- Teredo ---
function Test-ReacxTeredoDisabled {
    $out = & netsh.exe interface teredo show state 2>$null | Out-String
    return ($out -match 'Type\s*:\s*disabled')
}

function Disable-ReacxTeredo {
    if ($script:ReacxState.DryRun) {
        Write-ReacxLog "Would run 'netsh interface teredo set state disabled'" "DRYRUN"
        return
    }
    & netsh.exe interface teredo set state disabled | Out-Null
    Write-ReacxLog "Teredo tunneling disabled." "OK"
}

function Enable-ReacxTeredo {
    if ($script:ReacxState.DryRun) {
        Write-ReacxLog "Would run 'netsh interface teredo set state default'" "DRYRUN"
        return
    }
    & netsh.exe interface teredo set state default | Out-Null
    Write-ReacxLog "Teredo tunneling restored to default." "OK"
}

# --- Windows 7 / 8 Specific Helpers ---
function Get-ReacxWin78CeipTasks {
    return @(
        @{ Path = "\Microsoft\Windows\Customer Experience Improvement Program\"; Name = "Consolidator" },
        @{ Path = "\Microsoft\Windows\Customer Experience Improvement Program\"; Name = "KernelCeipTask" },
        @{ Path = "\Microsoft\Windows\Customer Experience Improvement Program\"; Name = "UsbCeip" },
        @{ Path = "\Microsoft\Windows\Application Experience\"; Name = "AitAgent" },
        @{ Path = "\Microsoft\Windows\Application Experience\"; Name = "ProgramDataUpdater" }
    )
}

function Test-ReacxWin78CeipTasksDisabled {
    foreach ($t in (Get-ReacxWin78CeipTasks)) {
        if (-not (Test-ReacxScheduledTaskDisabled -TaskPath $t.Path -TaskName $t.Name)) {
            return $false
        }
    }
    return $true
}

function Disable-ReacxWin78CeipTasks {
    foreach ($t in (Get-ReacxWin78CeipTasks)) {
        Set-ReacxScheduledTaskState -TaskPath $t.Path -TaskName $t.Name -Action "Disable" | Out-Null
    }
    Set-ReacxRegistryValue -Path "HKLM:\SOFTWARE\Policies\Microsoft\SQMClient\Windows" -Name "CEIPEnable" -Type "DWord" -Value 0 | Out-Null
    Write-ReacxLog "Disabled Windows 7/8 CEIP & Application Experience tasks." "OK"
}

function Enable-ReacxWin78CeipTasks {
    foreach ($t in (Get-ReacxWin78CeipTasks)) {
        Set-ReacxScheduledTaskState -TaskPath $t.Path -TaskName $t.Name -Action "Enable" | Out-Null
    }
    Remove-ReacxRegistryValue -Path "HKLM:\SOFTWARE\Policies\Microsoft\SQMClient\Windows" -Name "CEIPEnable" | Out-Null
    Write-ReacxLog "Restored Windows 7/8 CEIP tasks." "OK"
}
# --- END MODULE: functions\GamingEngine.ps1 ---

# --- BEGIN MODULE: functions\TweakEngine.ps1 ---
# ==============================================================================
# SECTION 2D: DECLARATIVE TWEAK ENGINE (CHECK / APPLY / REVERT + OS GATING)
# ==============================================================================

function Test-ReacxTweakSupported {
    param(
        $Tweak,
        $OsInfo = $null
    )
    if (-not $OsInfo) { $OsInfo = Get-ReacxOsInfo }

    if ($Tweak.SupportedOS -and @($Tweak.SupportedOS).Count -gt 0) {
        if (-not (@($Tweak.SupportedOS) -contains $OsInfo.OsKey)) {
            return $false
        }
    }
    if ($Tweak.OsMinBuild -and ([int]$Tweak.OsMinBuild -gt 0)) {
        if ($OsInfo.Build -lt [int]$Tweak.OsMinBuild) {
            return $false
        }
    }
    return $true
}

function Get-ReacxTweakStatus {
    param(
        $Tweak,
        $OsInfo = $null
    )
    if (-not $OsInfo) { $OsInfo = Get-ReacxOsInfo }

    if (-not (Test-ReacxTweakSupported -Tweak $Tweak -OsInfo $OsInfo)) {
        return "Unsupported"
    }

    if ($Tweak.Check -and ($Tweak.Check -is [scriptblock])) {
        try {
            $res = & $Tweak.Check $Tweak
            if ($res -is [string]) { return $res }
            if ($res) { return "Applied" } else { return "Default" }
        } catch {
            Write-ReacxLog "Status check failed for '$($Tweak.Id)': $($_.Exception.Message)" "WARN"
            return "Unknown"
        }
    }

    return "Unknown"
}

function Invoke-ReacxTweak {
    param(
        [Parameter(Mandatory = $true)]$Tweak,
        [string]$Action = "Apply"
    )

    $osInfo = Get-ReacxOsInfo
    if (-not (Test-ReacxTweakSupported -Tweak $Tweak -OsInfo $osInfo)) {
        $sup = ($Tweak.SupportedOS -join "/")
        Write-ReacxLog "Skipped '$($Tweak.Name)': requires $sup (detected $($osInfo.OsKey) build $($osInfo.Build))." "WARN"
        return (New-Object PSObject -Property @{ Id = $Tweak.Id; Name = $Tweak.Name; Status = "Skipped"; RequiresRestart = $false })
    }

    try {
        if ($Action -eq "Apply") {
            Write-ReacxLog "Applying: $($Tweak.Name)" "INFO"
            if ($Tweak.Apply -and ($Tweak.Apply -is [scriptblock])) {
                & $Tweak.Apply $Tweak
            }
            Write-ReacxLog "Completed: $($Tweak.Name)" "OK"
        } else {
            Write-ReacxLog "Reverting: $($Tweak.Name)" "INFO"
            if ($Tweak.Revert -and ($Tweak.Revert -is [scriptblock])) {
                & $Tweak.Revert $Tweak
            }
            Write-ReacxLog "Reverted: $($Tweak.Name)" "OK"
        }

        return (New-Object PSObject -Property @{
            Id              = $Tweak.Id
            Name            = $Tweak.Name
            Status          = "Success"
            RequiresRestart = [bool]$Tweak.RequiresRestart
        })
    } catch {
        Write-ReacxLog "Failed '$($Tweak.Name)': $($_.Exception.Message)" "ERR"
        return (New-Object PSObject -Property @{
            Id              = $Tweak.Id
            Name            = $Tweak.Name
            Status          = "Failed"
            RequiresRestart = $false
            Error           = $_.Exception.Message
        })
    }
}

function Invoke-ReacxBatchTweaks {
    param(
        [Parameter(Mandatory = $true)][string[]]$TweakIds,
        [Parameter(Mandatory = $true)]$TweaksCatalog,
        [string]$Action = "Apply",
        [switch]$CreateRestorePoint
    )

    if ($CreateRestorePoint -and $Action -eq "Apply" -and -not $script:ReacxState.SkipRestore) {
        New-ReacxRestorePoint -Description "Reacx Pre-Tweak Backup" | Out-Null
    }

    $lookup = @{}
    foreach ($t in $TweaksCatalog) {
        $lookup[$t.Id] = $t
    }

    $results = New-Object System.Collections.ArrayList
    $needsReboot = $false
    $total = @($TweakIds).Count
    $idx = 0

    foreach ($id in $TweakIds) {
        $idx++
        if ($total -gt 0) {
            $script:ReacxState.ProgressPct = [int](($idx / $total) * 100)
            $script:ReacxState.ProgressText = "$Action ($idx/$total): $id"
        }
        if (-not $lookup.ContainsKey($id)) {
            Write-ReacxLog "Unknown tweak ID '$id'; skipped." "WARN"
            continue
        }
        $res = Invoke-ReacxTweak -Tweak $lookup[$id] -Action $Action
        [void]$results.Add($res)
        if ($res.RequiresRestart -and $res.Status -eq "Success") {
            $needsReboot = $true
        }
    }

    $script:ReacxState.ProgressPct = 100
    $script:ReacxState.ProgressText = "Ready"

    $okCount   = @($results | Where-Object { $_.Status -eq "Success" }).Count
    $failCount = @($results | Where-Object { $_.Status -eq "Failed" }).Count
    Write-ReacxLog "Batch $Action finished: $okCount succeeded, $failCount failed." $(if ($failCount -gt 0) { "WARN" } else { "OK" })
    if ($needsReboot) {
        Write-ReacxLog "Some applied tweaks require a system restart to take full effect." "WARN"
    }

    return (New-Object PSObject -Property @{
        Results         = ,$results.ToArray()
        SuccessCount    = $okCount
        FailedCount     = $failCount
        RequiresRestart = $needsReboot
    })
}
# --- END MODULE: functions\TweakEngine.ps1 ---

# --- BEGIN MODULE: functions\TweakCatalog.ps1 ---
# ==============================================================================
# SECTION 3: DECLARATIVE TWEAK CATALOG (Win7 / Win8 / Win10 / Win11)
# Every tweak has: Id, Name, Category, Description, RiskLevel, RequiresRestart,
# SupportedOS, OsMinBuild, Check, Apply, Revert
# ==============================================================================

function New-ReacxRuleTweak {
    param(
        [Parameter(Mandatory = $true)][string]$Id,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Category,
        [Parameter(Mandatory = $true)][string]$Description,
        [string]$RiskLevel = "Safe",
        [bool]$RequiresRestart = $false,
        [string[]]$SupportedOS = @("Win7", "Win8", "Win10", "Win11"),
        [int]$OsMinBuild = 0,
        [array]$Registry = @(),
        [array]$Services = @(),
        [array]$ScheduledTasks = @()
    )

    $checkSb = {
        param($Tweak)
        $checks = New-Object System.Collections.ArrayList
        foreach ($r in $Tweak.Registry) {
            [void]$checks.Add((Test-ReacxRegistryValue -Path $r.Path -Name $r.Name -ExpectedValue $r.Value -Type $r.Type))
        }
        foreach ($s in $Tweak.Services) {
            [void]$checks.Add((Test-ReacxServiceStartup -Name $s.Name -ExpectedStartupType $s.StartupType))
        }
        foreach ($t in $Tweak.ScheduledTasks) {
            [void]$checks.Add((Test-ReacxScheduledTaskDisabled -TaskPath $t.Path -TaskName $t.TaskName))
        }
        if ($checks.Count -eq 0) { return "Unknown" }
        $trueCount = @($checks | Where-Object { $_ }).Count
        if ($trueCount -eq $checks.Count) { return "Applied" }
        if ($trueCount -eq 0) { return "Default" }
        return "Partial"
    }

    $applySb = {
        param($Tweak)
        foreach ($r in $Tweak.Registry) {
            if ($r.Value -eq "__DELETE__") {
                Remove-ReacxRegistryValue -Path $r.Path -Name $r.Name | Out-Null
            } else {
                Set-ReacxRegistryValue -Path $r.Path -Name $r.Name -Type $r.Type -Value $r.Value | Out-Null
            }
        }
        foreach ($s in $Tweak.Services) {
            Set-ReacxServiceStartup -Name $s.Name -StartupType $s.StartupType | Out-Null
        }
        foreach ($t in $Tweak.ScheduledTasks) {
            Set-ReacxScheduledTaskState -TaskPath $t.Path -TaskName $t.TaskName -Action "Disable" | Out-Null
        }
    }

    $revertSb = {
        param($Tweak)
        foreach ($r in $Tweak.Registry) {
            if ($r.OriginalValue -eq "__DELETE__") {
                Remove-ReacxRegistryValue -Path $r.Path -Name $r.Name | Out-Null
            } else {
                Set-ReacxRegistryValue -Path $r.Path -Name $r.Name -Type $r.Type -Value $r.OriginalValue | Out-Null
            }
        }
        foreach ($s in $Tweak.Services) {
            $orig = if ($s.OriginalStartupType) { $s.OriginalStartupType } else { "Manual" }
            Set-ReacxServiceStartup -Name $s.Name -StartupType $orig | Out-Null
        }
        foreach ($t in $Tweak.ScheduledTasks) {
            Set-ReacxScheduledTaskState -TaskPath $t.Path -TaskName $t.TaskName -Action "Enable" | Out-Null
        }
    }

    return (New-Object PSObject -Property @{
        Id              = $Id
        Name            = $Name
        Category        = $Category
        Description     = $Description
        RiskLevel       = $RiskLevel
        RequiresRestart = $RequiresRestart
        SupportedOS     = $SupportedOS
        OsMinBuild      = $OsMinBuild
        Registry        = $Registry
        Services        = $Services
        ScheduledTasks  = $ScheduledTasks
        Check           = $checkSb
        Apply           = $applySb
        Revert          = $revertSb
    })
}

function New-ReacxCustomTweak {
    param(
        [Parameter(Mandatory = $true)][string]$Id,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Category,
        [Parameter(Mandatory = $true)][string]$Description,
        [string]$RiskLevel = "Safe",
        [bool]$RequiresRestart = $false,
        [string[]]$SupportedOS = @("Win7", "Win8", "Win10", "Win11"),
        [int]$OsMinBuild = 0,
        [Parameter(Mandatory = $true)][scriptblock]$Check,
        [Parameter(Mandatory = $true)][scriptblock]$Apply,
        [Parameter(Mandatory = $true)][scriptblock]$Revert
    )

    return (New-Object PSObject -Property @{
        Id              = $Id
        Name            = $Name
        Category        = $Category
        Description     = $Description
        RiskLevel       = $RiskLevel
        RequiresRestart = $RequiresRestart
        SupportedOS     = $SupportedOS
        OsMinBuild      = $OsMinBuild
        Check           = $Check
        Apply           = $Apply
        Revert          = $Revert
    })
}

function Get-ReacxTweakCatalog {
    $allOS = @("Win7", "Win8", "Win10", "Win11")
    $win10Plus = @("Win10", "Win11")
    $win8Plus = @("Win8", "Win10", "Win11")
    $win78 = @("Win7", "Win8")
    $win11Only = @("Win11")

    $list = New-Object System.Collections.ArrayList

    # ==========================================================================
    # PERFORMANCE & POWER
    # ==========================================================================
    [void]$list.Add((New-ReacxCustomTweak -Id "perf_power_plan" -Name "Activate Reacx Performance Power Plan" -Category "Performance" `
        -Description "Activates Ultimate Performance (Win10/11) or High Performance (Win7/8) and sets CPU min/max 100%, disables core parking, USB suspend, and PCIe ASPM on AC." `
        -RiskLevel "Safe" -SupportedOS $allOS `
        -Check { Test-ReacxGamingPowerPlan } -Apply { Enable-ReacxGamingPowerPlan } -Revert { Disable-ReacxGamingPowerPlan }))

    [void]$list.Add((New-ReacxRuleTweak -Id "perf_visual_fx" -Name "Optimize Visual Effects for Performance" -Category "Performance" `
        -Description "Sets Windows Visual Effects policy to Best Performance (VisualFXSetting=2) to eliminate unnecessary window fade/slide animations." `
        -RiskLevel "Safe" -SupportedOS $allOS `
        -Registry @(
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects"; Name = "VisualFXSetting"; Type = "DWord"; Value = 2; OriginalValue = 0 }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "perf_startup_delay" -Name "Disable Explorer Startup App Delay" -Category "Performance" `
        -Description "Removes Windows' artificial 10-second login serialization delay so desktop & startup apps initialize immediately." `
        -RiskLevel "Safe" -SupportedOS $win8Plus `
        -Registry @(
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Serialize"; Name = "StartupDelayInMSec"; Type = "DWord"; Value = 0; OriginalValue = "__DELETE__" }
        )))

    [void]$list.Add((New-ReacxCustomTweak -Id "perf_hibernation" -Name "Disable Hibernation & Fast Startup (Desktops)" -Category "Performance" `
        -Description "Deletes hiberfil.sys (frees GBs of SSD space) and disables Fast Startup on Win8+ so Shutdown boots cleanly. Skip on laptops if you rely on Hibernate." `
        -RiskLevel "Moderate" -SupportedOS $allOS `
        -Check { Test-ReacxHibernationDisabled } -Apply { Disable-ReacxHibernation } -Revert { Enable-ReacxHibernation }))

    [void]$list.Add((New-ReacxRuleTweak -Id "perf_sysmain" -Name "Disable SysMain / Superfetch (SSD / NVMe)" -Category "Performance" `
        -Description "Stops background RAM preloading and disk prefetch scanning. Recommended on fast SSD/NVMe rigs with 16GB+ RAM." `
        -RiskLevel "Safe" -SupportedOS $allOS `
        -Services @(
            @{ Name = "SysMain"; StartupType = "Disabled"; OriginalStartupType = "Automatic" }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "perf_power_throttling" -Name "Disable Windows Power Throttling" -Category "Performance" `
        -Description "Prevents Windows from throttling clock speeds of background/overlay helpers (like OBS or Discord) on desktop gaming systems." `
        -RiskLevel "Safe" -RequiresRestart $true -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling"; Name = "PowerThrottlingOff"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "perf_transparency_off" -Name "Disable Transparency Effects (Lower DWM Load)" -Category "Performance" `
        -Description "Turns off Acrylic/Mica blur in Start, Taskbar & Settings to slightly reduce Desktop Window Manager GPU overhead." `
        -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"; Name = "EnableTransparency"; Type = "DWord"; Value = 0; OriginalValue = 1 }
        )))

    # ==========================================================================
    # PRIVACY & TELEMETRY
    # ==========================================================================
    [void]$list.Add((New-ReacxRuleTweak -Id "priv_telemetry" -Name "Disable Windows Telemetry & DiagTrack" -Category "Privacy" `
        -Description "Sets diagnostic telemetry policy to Off/Security, disables DiagTrack & dmwappushservice, and disables CEIP/Compatibility Appraiser tasks." `
        -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection"; Name = "AllowTelemetry"; Type = "DWord"; Value = 0; OriginalValue = "__DELETE__" },
            @{ Path = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\DataCollection"; Name = "AllowTelemetry"; Type = "DWord"; Value = 0; OriginalValue = 3 },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection"; Name = "DoNotShowFeedbackNotifications"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" }
        ) `
        -Services @(
            @{ Name = "DiagTrack"; StartupType = "Disabled"; OriginalStartupType = "Automatic" },
            @{ Name = "dmwappushservice"; StartupType = "Disabled"; OriginalStartupType = "Manual" }
        ) `
        -ScheduledTasks @(
            @{ Path = "\Microsoft\Windows\Application Experience\"; TaskName = "Microsoft Compatibility Appraiser" },
            @{ Path = "\Microsoft\Windows\Application Experience\"; TaskName = "ProgramDataUpdater" },
            @{ Path = "\Microsoft\Windows\Customer Experience Improvement Program\"; TaskName = "Consolidator" },
            @{ Path = "\Microsoft\Windows\Customer Experience Improvement Program\"; TaskName = "UsbCeip" }
        )))

    [void]$list.Add((New-ReacxCustomTweak -Id "priv_win78_ceip" -Name "Disable Win7/8 CEIP & Telemetry Scheduled Tasks" -Category "Privacy" `
        -Description "Disables Customer Experience Improvement Program tasks (Consolidator, KernelCeipTask, UsbCeip) and Application Experience AitAgent via schtasks/policy." `
        -RiskLevel "Safe" -SupportedOS $win78 `
        -Check { Test-ReacxWin78CeipTasksDisabled } -Apply { Disable-ReacxWin78CeipTasks } -Revert { Enable-ReacxWin78CeipTasks }))

    [void]$list.Add((New-ReacxRuleTweak -Id "priv_win78_gwx" -Name "Disable Win7/8 Upgrade Nag & GWX Prompts" -Category "Privacy" `
        -Description "Blocks legacy Get Windows 10 (GWX) upgrade prompts and OS upgrade nags on Windows 7 and Windows 8/8.1." `
        -RiskLevel "Safe" -SupportedOS $win78 `
        -Registry @(
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\GWX"; Name = "DisableGWX"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate"; Name = "DisableOSUpgrade"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "priv_consumer_features" -Name "Disable Consumer Features & Suggested Apps" -Category "Privacy" `
        -Description "Prevents Windows from silently installing promoted Store apps, Start menu suggestions, and setup nag banners." `
        -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent"; Name = "DisableWindowsConsumerFeatures"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent"; Name = "DisableSoftLanding"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" },
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"; Name = "SilentInstalledAppsEnabled"; Type = "DWord"; Value = 0; OriginalValue = 1 },
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"; Name = "SystemPaneSuggestionsEnabled"; Type = "DWord"; Value = 0; OriginalValue = 1 },
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"; Name = "SubscribedContent-338388Enabled"; Type = "DWord"; Value = 0; OriginalValue = 1 },
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"; Name = "SubscribedContent-338389Enabled"; Type = "DWord"; Value = 0; OriginalValue = 1 }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "priv_advertising_id" -Name "Disable Advertising ID & Tailored Experiences" -Category "Privacy" `
        -Description "Stops apps from tracking your Windows Advertising ID and disables diagnostic-based personalization." `
        -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo"; Name = "Enabled"; Type = "DWord"; Value = 0; OriginalValue = 1 },
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Privacy"; Name = "TailoredExperiencesWithDiagnosticDataEnabled"; Type = "DWord"; Value = 0; OriginalValue = 1 }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "priv_activity_history" -Name "Disable Activity History & Cloud Sync" -Category "Privacy" `
        -Description "Stops Windows from collecting and uploading local app/file activity timeline history to Microsoft." `
        -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System"; Name = "EnableActivityFeed"; Type = "DWord"; Value = 0; OriginalValue = "__DELETE__" },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System"; Name = "PublishUserActivities"; Type = "DWord"; Value = 0; OriginalValue = "__DELETE__" },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System"; Name = "UploadUserActivities"; Type = "DWord"; Value = 0; OriginalValue = "__DELETE__" }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "priv_location" -Name "Disable System Location Tracking" -Category "Privacy" `
        -Description "Disables the Windows Geolocation policy across apps and services." `
        -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LocationAndSensors"; Name = "DisableLocation"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "priv_bing_search" -Name "Disable Bing Web Search in Start Menu" -Category "Privacy" `
        -Description "Keeps Start Menu search fast and strictly local without sending queries to Bing." `
        -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKCU:\Software\Policies\Microsoft\Windows\Explorer"; Name = "DisableSearchBoxSuggestions"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" },
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Search"; Name = "BingSearchEnabled"; Type = "DWord"; Value = 0; OriginalValue = 1 }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "priv_copilot_recall" -Name "Disable Windows Copilot & Recall AI Analysis" -Category "Privacy" `
        -Description "Turns off Windows Copilot policies and disables Recall AI data analysis snapshots." `
        -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKCU:\Software\Policies\Microsoft\Windows\WindowsCopilot"; Name = "TurnOffWindowsCopilot"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot"; Name = "TurnOffWindowsCopilot"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI"; Name = "DisableAIDataAnalysis"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" },
            @{ Path = "HKCU:\Software\Policies\Microsoft\Windows\WindowsAI"; Name = "DisableAIDataAnalysis"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "priv_delivery_opt" -Name "Disable Delivery Optimization P2P (DODownloadMode=0)" -Category "Privacy" `
        -Description "Prevents Windows Update from uploading update fragments over P2P to other PCs on the Internet or LAN (reduces background ping spikes)." `
        -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization"; Name = "DODownloadMode"; Type = "DWord"; Value = 0; OriginalValue = "__DELETE__" }
        )))

    # ==========================================================================
    # UI & EXPLORER
    # ==========================================================================
    [void]$list.Add((New-ReacxRuleTweak -Id "ui_file_ext" -Name "Show File Extensions in Explorer" -Category "UI" `
        -Description "Displays full file extensions (.exe, .ps1, .cfg) in File Explorer across all Windows versions." `
        -RiskLevel "Safe" -SupportedOS $allOS `
        -Registry @(
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; Name = "HideFileExt"; Type = "DWord"; Value = 0; OriginalValue = 1 }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "ui_hidden_files" -Name "Show Hidden Files & Folders" -Category "UI" `
        -Description "Makes hidden files and AppData folders visible in File Explorer." `
        -RiskLevel "Safe" -SupportedOS $allOS `
        -Registry @(
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; Name = "Hidden"; Type = "DWord"; Value = 1; OriginalValue = 2 }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "ui_sticky_keys" -Name "Disable Sticky Keys, Filter Keys & Toggle Keys Popups" -Category "UI" `
        -Description "Prevents Windows from minimizing fullscreen games when pressing Shift 5 times or holding modifier keys." `
        -RiskLevel "Safe" -SupportedOS $allOS `
        -Registry @(
            @{ Path = "HKCU:\Control Panel\Accessibility\StickyKeys"; Name = "Flags"; Type = "String"; Value = "506"; OriginalValue = "510" },
            @{ Path = "HKCU:\Control Panel\Accessibility\Keyboard Response"; Name = "Flags"; Type = "String"; Value = "122"; OriginalValue = "126" },
            @{ Path = "HKCU:\Control Panel\Accessibility\ToggleKeys"; Name = "Flags"; Type = "String"; Value = "58"; OriginalValue = "62" }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "ui_menu_delay" -Name "Speed Up Menu Show Delay (20ms)" -Category "UI" `
        -Description "Reduces desktop/context menu hover pop delay from 400ms to 20ms for snappier shell navigation." `
        -RiskLevel "Safe" -SupportedOS $allOS `
        -Registry @(
            @{ Path = "HKCU:\Control Panel\Desktop"; Name = "MenuShowDelay"; Type = "String"; Value = "20"; OriginalValue = "400" }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "ui_aero_shake" -Name "Disable Aero Shake (DisallowShaking)" -Category "UI" `
        -Description "Stops dragging a window quickly from accidentally minimizing all your other open windows." `
        -RiskLevel "Safe" -SupportedOS $allOS `
        -Registry @(
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; Name = "DisallowShaking"; Type = "DWord"; Value = 1; OriginalValue = 0 }
        )))

    [void]$list.Add((New-ReacxCustomTweak -Id "ui_classic_context" -Name "Restore Classic Right-Click Context Menu (Win 11)" -Category "UI" `
        -Description "Brings back the full right-click menu immediately without clicking 'Show more options'." `
        -RiskLevel "Safe" -SupportedOS $win11Only `
        -Check { Test-ReacxClassicContextMenu } -Apply { Enable-ReacxClassicContextMenu } -Revert { Disable-ReacxClassicContextMenu }))

    [void]$list.Add((New-ReacxRuleTweak -Id "ui_taskbar_left" -Name "Align Taskbar Icons Left (Win 11)" -Category "UI" `
        -Description "Moves the Windows 11 Start button and taskbar icons to the classic bottom-left position." `
        -RiskLevel "Safe" -SupportedOS $win11Only `
        -Registry @(
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; Name = "TaskbarAl"; Type = "DWord"; Value = 0; OriginalValue = 1 }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "ui_end_task" -Name "Enable 'End Task' in Taskbar Right-Click (Win 11)" -Category "UI" `
        -Description "Adds an instant 'End Task' option when right-clicking running app icons on the Windows 11 taskbar." `
        -RiskLevel "Safe" -SupportedOS $win11Only `
        -Registry @(
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced\TaskbarDeveloperSettings"; Name = "TaskbarEndTask"; Type = "DWord"; Value = 1; OriginalValue = 0 }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "ui_dark_mode" -Name "Enable Windows Dark Mode (System & Apps)" -Category "UI" `
        -Description "Sets both Windows shell and supported UWP/Win32 apps to Dark Mode." `
        -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"; Name = "AppsUseLightTheme"; Type = "DWord"; Value = 0; OriginalValue = 1 },
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"; Name = "SystemUsesLightTheme"; Type = "DWord"; Value = 0; OriginalValue = 1 }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "ui_lockscreen_tips" -Name "Disable Lock Screen Ads, Tips & Blur" -Category "UI" `
        -Description "Hides Spotlight/lock screen fun facts & ads and removes heavy acrylic blur on sign-in." `
        -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"; Name = "RotatingLockScreenOverlayEnabled"; Type = "DWord"; Value = 0; OriginalValue = 1 },
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"; Name = "SubscribedContent-338387Enabled"; Type = "DWord"; Value = 0; OriginalValue = 1 },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System"; Name = "DisableAcrylicBackgroundOnLogon"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "ui_win78_gadgets" -Name "Disable Windows 7/8 Desktop Gadgets / Sidebar" -Category "UI" `
        -Description "Turns off legacy Desktop Gadgets / Sidebar host process via Windows policy on Windows 7/8." `
        -RiskLevel "Safe" -SupportedOS $win78 `
        -Registry @(
            @{ Path = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Windows\Sidebar"; Name = "TurnOffSidebar"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "ui_win78_aeropeek" -Name "Instant Aero Peek Hover Delay (Win 7/8)" -Category "UI" `
        -Description "Sets taskbar thumbnail / Aero Peek live preview delay to 0ms on Windows 7 and 8." `
        -RiskLevel "Safe" -SupportedOS $win78 `
        -Registry @(
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; Name = "DesktopLivePreviewHoverTime"; Type = "DWord"; Value = 0; OriginalValue = 500 }
        )))

    # ==========================================================================
    # GAMING
    # ==========================================================================
    [void]$list.Add((New-ReacxCustomTweak -Id "game_mouse_raw" -Name "Disable Mouse Acceleration (Raw 1:1 Input)" -Category "Gaming" `
        -Description "Turns off Enhance Pointer Precision and applies a flat 1:1 MarkC mouse curve at 6/11 sensitivity across Win7-Win11." `
        -RiskLevel "Safe" -SupportedOS $allOS `
        -Check { Test-ReacxRawMouse } -Apply { Enable-ReacxRawMouse } -Revert { Disable-ReacxRawMouse }))

    [void]$list.Add((New-ReacxRuleTweak -Id "game_keyboard_fast" -Name "Fast Keyboard Repeat Delay & Rate" -Category "Gaming" `
        -Description "Sets shortest keyboard repeat delay (0) and fastest repeat rate (31) for rapid key responsiveness." `
        -RiskLevel "Safe" -SupportedOS $allOS `
        -Registry @(
            @{ Path = "HKCU:\Control Panel\Keyboard"; Name = "KeyboardDelay"; Type = "String"; Value = "0"; OriginalValue = "1" },
            @{ Path = "HKCU:\Control Panel\Keyboard"; Name = "KeyboardSpeed"; Type = "String"; Value = "31"; OriginalValue = "31" }
        )))

    [void]$list.Add((New-ReacxCustomTweak -Id "game_gamemode" -Name "Enable Game Mode & Windowed Optimizations" -Category "Gaming" `
        -Description "Turns on Windows Game Mode and DirectX Flip Model / VRR windowed game optimizations." `
        -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Check { Test-ReacxGameModeAndWindowed } -Apply { Enable-ReacxGameModeAndWindowed } -Revert { Disable-ReacxGameModeAndWindowed }))

    [void]$list.Add((New-ReacxRuleTweak -Id "game_hags" -Name "Enable Hardware-Accelerated GPU Scheduling (HAGS)" -Category "Gaming" `
        -Description "Lets the GPU schedule its own VRAM directly (Win10 2004+ / Win11), lowering render latency and enabling DLSS Frame Generation." `
        -RiskLevel "Safe" -RequiresRestart $true -SupportedOS $win10Plus -OsMinBuild 19041 `
        -Registry @(
            @{ Path = "HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers"; Name = "HwSchMode"; Type = "DWord"; Value = 2; OriginalValue = 1 }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "game_gamedvr_off" -Name "Disable Xbox Game Bar & Game DVR Capture" -Category "Gaming" `
        -Description "Stops background Game DVR recording hooks that hurt frame pacing while keeping Xbox Live sign-in working." `
        -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKCU:\System\GameConfigStore"; Name = "GameDVR_Enabled"; Type = "DWord"; Value = 0; OriginalValue = 1 },
            @{ Path = "HKCU:\System\GameConfigStore"; Name = "GameDVR_FSEBehaviorMode"; Type = "DWord"; Value = 2; OriginalValue = 0 },
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR"; Name = "AppCaptureEnabled"; Type = "DWord"; Value = 0; OriginalValue = 1 },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR"; Name = "AllowGameDVR"; Type = "DWord"; Value = 0; OriginalValue = "__DELETE__" }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "game_mmcss" -Name "MMCSS Gaming Priority & System Responsiveness" -Category "Gaming" `
        -Description "Tunes Multimedia Class Scheduler (Games task) for High GPU/CPU/IO priority and removes background multimedia throttling." `
        -RiskLevel "Moderate" -SupportedOS $allOS `
        -Registry @(
            @{ Path = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile"; Name = "SystemResponsiveness"; Type = "DWord"; Value = 0; OriginalValue = 20 },
            @{ Path = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile"; Name = "NetworkThrottlingIndex"; Type = "DWord"; Value = -1; OriginalValue = 10 },
            @{ Path = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games"; Name = "GPU Priority"; Type = "DWord"; Value = 8; OriginalValue = 8 },
            @{ Path = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games"; Name = "Priority"; Type = "DWord"; Value = 6; OriginalValue = 2 },
            @{ Path = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games"; Name = "Scheduling Category"; Type = "String"; Value = "High"; OriginalValue = "Medium" },
            @{ Path = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games"; Name = "SFIO Priority"; Type = "String"; Value = "High"; OriginalValue = "Normal" }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "game_win32_priority" -Name "Tune Win32PrioritySeparation (0x26 Foreground Boost)" -Category "Gaming" `
        -Description "Sets short, variable CPU thread quantums with max foreground priority boost (0x26 / 38) for snappier frame delivery." `
        -RiskLevel "Moderate" -SupportedOS $allOS `
        -Registry @(
            @{ Path = "HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl"; Name = "Win32PrioritySeparation"; Type = "DWord"; Value = 38; OriginalValue = 2 }
        )))

    [void]$list.Add((New-ReacxCustomTweak -Id "game_gpu_msi" -Name "Enable GPU MSI Mode (Message Signaled Interrupts)" -Category "Gaming" `
        -Description "Audits PCI Display Controllers and sets MSISupported=1 if not already active to lower DPC/ISR interrupt latency." `
        -RiskLevel "Moderate" -RequiresRestart $true -SupportedOS $allOS `
        -Check { Test-ReacxGpuMsiMode } -Apply { Enable-ReacxGpuMsiMode } -Revert { Disable-ReacxGpuMsiMode }))

    [void]$list.Add((New-ReacxRuleTweak -Id "game_disable_mpo" -Name "Disable MPO (Multi-Plane Overlay)" -Category "Gaming" `
        -Description "Sets OverlayTestMode=5 on DWM to fix windowed/VRR alt-tab flicker or micro-stutter on some GPU driver builds." `
        -RiskLevel "Moderate" -RequiresRestart $true -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKLM:\SOFTWARE\Microsoft\Windows\Dwm"; Name = "OverlayTestMode"; Type = "DWord"; Value = 5; OriginalValue = "__DELETE__" }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "game_disable_fso" -Name "Disable Fullscreen Optimizations Globally" -Category "Gaming" `
        -Description "Forces legacy Exclusive Fullscreen in older DX9/DX11 titles (modern DX12 Flip-Model games often run better with default)." `
        -RiskLevel "Moderate" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKCU:\System\GameConfigStore"; Name = "GameDVR_DXGIHonorFSEWindowsCompatible"; Type = "DWord"; Value = 1; OriginalValue = 0 },
            @{ Path = "HKCU:\System\GameConfigStore"; Name = "GameDVR_HonorUserFSEBehaviorMode"; Type = "DWord"; Value = 1; OriginalValue = 0 },
            @{ Path = "HKCU:\System\GameConfigStore"; Name = "GameDVR_FSEBehavior"; Type = "DWord"; Value = 2; OriginalValue = "__DELETE__" }
        )))

    [void]$list.Add((New-ReacxCustomTweak -Id "game_nvidia_telemetry" -Name "Disable NVIDIA Telemetry Service & Tasks (If Present)" -Category "Gaming" `
        -Description "Disables NvTelemetryContainer and NVIDIA telemetry scheduled tasks when NVIDIA drivers are installed; skips safely on AMD/Intel." `
        -RiskLevel "Safe" -SupportedOS $allOS `
        -Check { Test-ReacxNvidiaTelemetryDisabled } -Apply { Disable-ReacxNvidiaTelemetry } -Revert { Enable-ReacxNvidiaTelemetry }))

    [void]$list.Add((New-ReacxRuleTweak -Id "game_hvci_off" -Name "Disable Core Isolation / Memory Integrity (HVCI)" -Category "Gaming" `
        -Description "ADVANCED: Can recover ~2-5% CPU-bound gaming FPS on some rigs, but turns off hypervisor kernel memory protection. Dedicated gaming rigs only." `
        -RiskLevel "Advanced" -RequiresRestart $true -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity"; Name = "Enabled"; Type = "DWord"; Value = 0; OriginalValue = 1 }
        )))

    # ==========================================================================
    # NETWORK
    # ==========================================================================
    [void]$list.Add((New-ReacxCustomTweak -Id "net_nagle_off" -Name "Disable Nagle's Algorithm (TCPNoDelay / TcpAckFrequency)" -Category "Network" `
        -Description "ADVANCED: Disables TCP packet coalescing on active IPv4 adapters so small game packets flush immediately without 40-200ms bundling delay." `
        -RiskLevel "Advanced" -SupportedOS $allOS `
        -Check { Test-ReacxLowLatencyTcp } -Apply { Enable-ReacxLowLatencyTcp } -Revert { Disable-ReacxLowLatencyTcp }))

    [void]$list.Add((New-ReacxCustomTweak -Id "net_nic_power" -Name "Disable NIC Power Saving & Energy-Efficient Ethernet" -Category "Network" `
        -Description "Disables adapter sleep/EEE power saving on active NICs (Win8+ NetAdapter + Win7 PnPCapabilities) to prevent random latency spikes." `
        -RiskLevel "Safe" -SupportedOS $allOS `
        -Check { Test-ReacxNicPowerSavingDisabled } -Apply { Disable-ReacxNicPowerSaving } -Revert { Enable-ReacxNicPowerSaving }))

    [void]$list.Add((New-ReacxCustomTweak -Id "net_dns_cloudflare" -Name "Use Cloudflare Low-Latency DNS (1.1.1.1 / 1.0.0.1)" -Category "Network" `
        -Description "Configures Cloudflare 1.1.1.1 & 1.0.0.1 IPv4 DNS across active NICs (Win8+ NetTCPIP / Win7 netsh). Revert restores DHCP." `
        -RiskLevel "Safe" -SupportedOS $allOS `
        -Check { Test-ReacxCloudflareDns } -Apply { Enable-ReacxCloudflareDns } -Revert { Reset-ReacxDnsToDhcp }))

    [void]$list.Add((New-ReacxCustomTweak -Id "net_teredo_off" -Name "Disable Teredo IPv6 Tunneling" -Category "Network" `
        -Description "ADVANCED: Disables Teredo tunneling adapter. Skip if you play Xbox/Forza/Sea of Thieves multiplayer relying on Teredo NAT." `
        -RiskLevel "Advanced" -SupportedOS $allOS `
        -Check { Test-ReacxTeredoDisabled } -Apply { Disable-ReacxTeredo } -Revert { Enable-ReacxTeredo }))

    # ==========================================================================
    # DEBLOAT & SERVICES
    # ==========================================================================
    [void]$list.Add((New-ReacxRuleTweak -Id "debloat_services_manual" -Name "Set Non-Essential Background Services to Manual" -Category "Debloat" `
        -Description "Safely switches seldom-used services (MapsBroker, Fax, RetailDemo, WerSvc, RemoteRegistry, TrkWks, etc.) to Manual. Keeps Audio, Network, Bluetooth & Xbox intact." `
        -RiskLevel "Safe" -SupportedOS $allOS `
        -Services @(
            @{ Name = "MapsBroker"; StartupType = "Manual"; OriginalStartupType = "Automatic" },
            @{ Name = "RetailDemo"; StartupType = "Manual"; OriginalStartupType = "Manual" },
            @{ Name = "Fax"; StartupType = "Manual"; OriginalStartupType = "Manual" },
            @{ Name = "WerSvc"; StartupType = "Manual"; OriginalStartupType = "Manual" },
            @{ Name = "WMPNetworkSvc"; StartupType = "Manual"; OriginalStartupType = "Manual" },
            @{ Name = "RemoteRegistry"; StartupType = "Disabled"; OriginalStartupType = "Manual" },
            @{ Name = "TrkWks"; StartupType = "Manual"; OriginalStartupType = "Automatic" },
            @{ Name = "wisvc"; StartupType = "Manual"; OriginalStartupType = "Manual" },
            @{ Name = "WdiServiceHost"; StartupType = "Manual"; OriginalStartupType = "Manual" },
            @{ Name = "WdiSystemHost"; StartupType = "Manual"; OriginalStartupType = "Manual" },
            @{ Name = "PcaSvc"; StartupType = "Manual"; OriginalStartupType = "Automatic" }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "debloat_bg_apps" -Name "Disable UWP Background Apps" -Category "Debloat" `
        -Description "Stops Store/UWP apps from running background tasks after you close them." `
        -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications"; Name = "GlobalUserDisabled"; Type = "DWord"; Value = 1; OriginalValue = 0 },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy"; Name = "LetAppsRunInBackground"; Type = "DWord"; Value = 2; OriginalValue = "__DELETE__" }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "debloat_edge_bg" -Name "Disable Edge Startup Boost & Background Mode" -Category "Debloat" `
        -Description "Stops Microsoft Edge from pre-launching at boot and staying resident in RAM after closing." `
        -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Edge"; Name = "StartupBoostEnabled"; Type = "DWord"; Value = 0; OriginalValue = "__DELETE__" },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Edge"; Name = "BackgroundModeEnabled"; Type = "DWord"; Value = 0; OriginalValue = "__DELETE__" }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "debloat_widgets_off" -Name "Disable Windows Widgets & News Feed" -Category "Debloat" `
        -Description "Removes taskbar Widgets/News feed and stops WebView2 widget background processes." `
        -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Dsh"; Name = "AllowNewsAndInterests"; Type = "DWord"; Value = 0; OriginalValue = "__DELETE__" },
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; Name = "TaskbarDa"; Type = "DWord"; Value = 0; OriginalValue = 1 }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "debloat_cortana_off" -Name "Disable Cortana Policy" -Category "Debloat" `
        -Description "Disables legacy Cortana search/voice background integration via policy." `
        -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search"; Name = "AllowCortana"; Type = "DWord"; Value = 0; OriginalValue = "__DELETE__" }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "debloat_onedrive" -Name "Disable OneDrive Sync & Auto-Start (Keep Files)" -Category "Debloat" `
        -Description "Prevents OneDrive sync & startup via policy without deleting your local OneDrive folder." `
        -RiskLevel "Moderate" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\OneDrive"; Name = "DisableFileSyncNGSC"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" }
        )))

    [void]$list.Add((New-ReacxCustomTweak -Id "debloat_appx_safe" -Name "Remove Preinstalled Bloatware AppX List (Safe)" -Category "Debloat" `
        -Description "Removes Clipchamp, Bing News/Weather, Solitaire, Feedback Hub, Get Help, Cortana & Copilot. Preserves Store, Terminal, Calculator, Photos & Xbox." `
        -RiskLevel "Moderate" -SupportedOS $win10Plus `
        -Check { Test-ReacxSafeBloatwareRemoved } -Apply { Remove-ReacxSafeBloatware } -Revert { Restore-ReacxBloatwareNote }))

    [void]$list.Add((New-ReacxRuleTweak -Id "debloat_wu_drivers" -Name "Stop Windows Update From Overwriting GPU Drivers" -Category "Debloat" `
        -Description "Sets ExcludeWUDriversInQualityUpdate=1 so Windows Update stops downgrading your NVIDIA/AMD drivers." `
        -RiskLevel "Moderate" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate"; Name = "ExcludeWUDriversInQualityUpdate"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "debloat_spooler_off" -Name "Disable Print Spooler Service (No Printer)" -Category "Debloat" `
        -Description "ADVANCED: Stops & disables Print Spooler (also disables Microsoft Print to PDF). Only enable if you never print." `
        -RiskLevel "Advanced" -SupportedOS $allOS `
        -Services @(
            @{ Name = "Spooler"; StartupType = "Disabled"; OriginalStartupType = "Automatic" }
        )))

    return ,$list.ToArray()
}
# --- END MODULE: functions\TweakCatalog.ps1 ---

# --- BEGIN MODULE: functions\AppEngine.ps1 ---
# ==============================================================================
# SECTION 2B: WINGET APP INSTALLER ENGINE (Gated on Windows 10/11)
# ==============================================================================

function Test-ReacxWingetSupportedOS {
    $osInfo = Get-ReacxOsInfo
    return (@("Win10", "Win11") -contains $osInfo.OsKey)
}

function Test-ReacxWingetAvailable {
    if (-not (Test-ReacxWingetSupportedOS)) { return $false }
    $cmd = Get-Command winget.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $true }
    $localApp = Join-Path $env:LOCALAPPDATA "Microsoft\WindowsApps\winget.exe"
    return (Test-Path -LiteralPath $localApp)
}

function Get-ReacxInstalledWingetIds {
    $installed = @{}
    if (-not (Test-ReacxWingetAvailable)) { return $installed }

    try {
        $lines = & winget.exe list --accept-source-agreements 2>$null
        foreach ($line in $lines) {
            if ($line -match '\s([A-Za-z0-9][A-Za-z0-9._+-]+\.[A-Za-z0-9._+-]+)\s') {
                $installed[$Matches[1].ToLowerInvariant()] = $true
            }
        }
    } catch {}
    return $installed
}

function Invoke-ReacxWingetPackages {
    param(
        [Parameter(Mandatory = $true)]$Apps,
        [string]$Action = "Install"
    )

    if (-not (Test-ReacxWingetSupportedOS)) {
        Write-ReacxLog "Winget requires Windows 10 or Windows 11." "WARN"
        return
    }
    if (-not (Test-ReacxWingetAvailable)) {
        Write-ReacxLog "Winget is not installed on this machine. Install 'App Installer' from Microsoft Store." "ERR"
        return
    }

    $verb = if ($Action -eq "Install") { "install" } else { "uninstall" }
    $ok = 0
    $fail = 0
    $total = @($Apps).Count
    $idx = 0

    foreach ($app in $Apps) {
        $idx++
        if ($total -gt 0) {
            $script:ReacxState.ProgressPct = [int](($idx / $total) * 100)
            $script:ReacxState.ProgressText = "$Action ($idx/$total): $($app.name)"
        }

        $id = $app.wingetId
        if ($script:ReacxState.DryRun) {
            Write-ReacxLog "Would run: winget $verb --id $id --exact" "DRYRUN"
            $ok++
            continue
        }

        Write-ReacxLog "${Action}: $($app.name) [$id]..." "INFO"
        $argsList = @(
            $verb,
            "--id", $id,
            "--exact",
            "--silent",
            "--accept-source-agreements",
            "--disable-interactivity"
        )
        if ($Action -eq "Install") {
            $argsList += "--accept-package-agreements"
        }

        try {
            $out = & winget.exe @argsList 2>&1 | Out-String
            if ($LASTEXITCODE -eq 0) {
                Write-ReacxLog "$Action succeeded: $($app.name)" "OK"
                $ok++
            } elseif ($Action -eq "Install" -and ($out -match 'already installed|No available upgrade found')) {
                Write-ReacxLog "$($app.name) is already installed and up to date." "OK"
                $ok++
            } else {
                Write-ReacxLog "$Action failed for $($app.name) (exit $LASTEXITCODE)." "WARN"
                $fail++
            }
        } catch {
            Write-ReacxLog "$Action error for $($app.name): $($_.Exception.Message)" "ERR"
            $fail++
        }
    }

    $script:ReacxState.ProgressPct = 100
    $script:ReacxState.ProgressText = "Ready"
    Write-ReacxLog "App $Action batch finished: $ok succeeded, $fail failed." $(if ($fail -gt 0) { "WARN" } else { "OK" })
}

function Invoke-ReacxWingetUpgradeAll {
    if (-not (Test-ReacxWingetSupportedOS)) {
        Write-ReacxLog "Winget upgrade requires Windows 10 or Windows 11." "WARN"
        return
    }
    if (-not (Test-ReacxWingetAvailable)) {
        Write-ReacxLog "Winget is not available." "ERR"
        return
    }
    if ($script:ReacxState.DryRun) {
        Write-ReacxLog "Would run: winget upgrade --all --silent" "DRYRUN"
        return
    }
    $script:ReacxState.ProgressPct = 20
    $script:ReacxState.ProgressText = "Upgrading Winget packages..."
    Write-ReacxLog "Upgrading all Winget-managed packages (this may take a few minutes)..." "INFO"
    & winget.exe upgrade --all --silent --accept-package-agreements --accept-source-agreements --disable-interactivity 2>&1 | ForEach-Object {
        $line = "$_".Trim()
        if ($line -and $line.Length -gt 3 -and $line -notmatch '^[-\\|/]+$') {
            Write-ReacxLog $line "INFO"
        }
    }
    $script:ReacxState.ProgressPct = 100
    $script:ReacxState.ProgressText = "Ready"
    Write-ReacxLog "Winget upgrade pass complete." "OK"
}
# --- END MODULE: functions\AppEngine.ps1 ---

# --- BEGIN MODULE: functions\ConfigEngine.ps1 ---
# ==============================================================================
# SECTION 2C: MAINTENANCE, CLEANUP, DNS, SYSTEM REPAIR & PROFILE CONFIG ENGINE
# ==============================================================================

function Invoke-ReacxCleanup {
    param(
        [switch]$IncludePrefetch,
        [switch]$IncludeWuCache,
        [switch]$IncludeRecycleBin
    )

    $targets = New-Object System.Collections.ArrayList
    [void]$targets.Add(@{ Label = "User Temp"; Path = $env:TEMP })
    [void]$targets.Add(@{ Label = "Windows Temp"; Path = (Join-Path $env:SystemRoot "Temp") })
    [void]$targets.Add(@{ Label = "DirectX Shader Cache"; Path = (Join-Path $env:LOCALAPPDATA "D3DSCache") })
    [void]$targets.Add(@{ Label = "NVIDIA DXCache"; Path = (Join-Path $env:LOCALAPPDATA "NVIDIA\DXCache") })
    [void]$targets.Add(@{ Label = "NVIDIA GLCache"; Path = (Join-Path $env:LOCALAPPDATA "NVIDIA\GLCache") })
    [void]$targets.Add(@{ Label = "AMD DxCache"; Path = (Join-Path $env:LOCALAPPDATA "AMD\DxCache") })
    [void]$targets.Add(@{ Label = "Delivery Optimization Cache"; Path = (Join-Path $env:SystemRoot "SoftwareDistribution\DeliveryOptimization\Cache") })

    if ($IncludePrefetch) {
        [void]$targets.Add(@{ Label = "Windows Prefetch"; Path = (Join-Path $env:SystemRoot "Prefetch") })
    }
    if ($IncludeWuCache) {
        [void]$targets.Add(@{ Label = "Windows Update Download Cache"; Path = (Join-Path $env:SystemRoot "SoftwareDistribution\Download") })
    }

    [int64]$freedBytes = 0
    $total = $targets.Count
    $idx = 0

    foreach ($t in $targets) {
        $idx++
        $script:ReacxState.ProgressPct = [int](($idx / $total) * 100)
        $script:ReacxState.ProgressText = "Cleaning $($t.Label)..."

        if (-not (Test-Path -LiteralPath $t.Path)) { continue }
        if ($script:ReacxState.DryRun) {
            Write-ReacxLog "Would clean $($t.Label): $($t.Path)" "DRYRUN"
            continue
        }

        Write-ReacxLog "Cleaning $($t.Label)..." "INFO"
        $items = Get-ChildItem -LiteralPath $t.Path -Force -ErrorAction SilentlyContinue
        foreach ($item in $items) {
            try {
                if ($item.PSIsContainer) {
                    $sumObj = Get-ChildItem -LiteralPath $item.FullName -Recurse -Force -ErrorAction SilentlyContinue |
                        Where-Object { -not $_.PSIsContainer } | Measure-Object -Property Length -Sum
                    Remove-Item -LiteralPath $item.FullName -Recurse -Force -ErrorAction Stop
                    if ($sumObj -and $sumObj.Sum) { $freedBytes += [int64]$sumObj.Sum }
                } else {
                    $sz = [int64]$item.Length
                    Remove-Item -LiteralPath $item.FullName -Force -ErrorAction Stop
                    $freedBytes += $sz
                }
            } catch {}
        }
    }

    if ($IncludeRecycleBin -and -not $script:ReacxState.DryRun) {
        if (Get-Command Clear-RecycleBin -ErrorAction SilentlyContinue) {
            try { Clear-RecycleBin -Force -ErrorAction SilentlyContinue } catch {}
        }
    }

    $freedMB = [math]::Round($freedBytes / 1MB, 1)
    $script:ReacxState.ProgressPct = 100
    $script:ReacxState.ProgressText = "Ready"
    Write-ReacxLog "Cleanup finished. Freed ~$freedMB MB." "OK"
    return $freedMB
}

function Invoke-ReacxNetworkReset {
    if ($script:ReacxState.DryRun) {
        Write-ReacxLog "Would run ipconfig /flushdns, netsh winsock reset, netsh int ip reset" "DRYRUN"
        return
    }
    $script:ReacxState.ProgressPct = 30
    Write-ReacxLog "Flushing DNS resolver cache..." "INFO"
    & ipconfig.exe /flushdns | Out-Null
    $script:ReacxState.ProgressPct = 60
    Write-ReacxLog "Resetting Winsock catalog..." "INFO"
    & netsh.exe winsock reset | Out-Null
    $script:ReacxState.ProgressPct = 90
    Write-ReacxLog "Resetting IPv4/IPv6 stack..." "INFO"
    & netsh.exe int ip reset | Out-Null
    $script:ReacxState.ProgressPct = 100
    Write-ReacxLog "Network reset finished (reboot recommended if Winsock was reset)." "OK"
}

function Invoke-ReacxSfcScan {
    if ($script:ReacxState.DryRun) {
        Write-ReacxLog "Would run sfc /scannow" "DRYRUN"
        return
    }
    $script:ReacxState.ProgressPct = 25
    $script:ReacxState.ProgressText = "Running sfc /scannow..."
    Write-ReacxLog "Running System File Checker (sfc /scannow)..." "INFO"
    & sfc.exe /scannow 2>&1 | ForEach-Object {
        $clean = ("$_" -replace "`0", "").Trim()
        if ($clean) { Write-ReacxLog $clean "INFO" }
    }
    $script:ReacxState.ProgressPct = 100
    $script:ReacxState.ProgressText = "Ready"
    Write-ReacxLog "SFC scan completed." "OK"
}

function Invoke-ReacxDismRestoreHealth {
    $osInfo = Get-ReacxOsInfo
    if ($osInfo.OsKey -eq "Win7") {
        Write-ReacxLog "DISM /RestoreHealth requires Windows 8 or newer. On Windows 7, use 'sfc /scannow' or Microsoft's System Update Readiness Tool." "WARN"
        return
    }
    if ($script:ReacxState.DryRun) {
        Write-ReacxLog "Would run DISM /Online /Cleanup-Image /RestoreHealth" "DRYRUN"
        return
    }
    $script:ReacxState.ProgressPct = 25
    $script:ReacxState.ProgressText = "Running DISM RestoreHealth..."
    Write-ReacxLog "Running DISM /Online /Cleanup-Image /RestoreHealth (this may take several minutes)..." "INFO"
    & dism.exe /Online /Cleanup-Image /RestoreHealth 2>&1 | ForEach-Object {
        $line = "$_".Trim()
        if ($line) { Write-ReacxLog $line "INFO" }
    }
    $script:ReacxState.ProgressPct = 100
    $script:ReacxState.ProgressText = "Ready"
    Write-ReacxLog "DISM RestoreHealth completed." "OK"
}

function Invoke-ReacxSystemRepair {
    $osInfo = Get-ReacxOsInfo
    if ($osInfo.OsKey -ne "Win7") {
        Invoke-ReacxDismRestoreHealth
    } else {
        Write-ReacxLog "Windows 7 detected: skipping DISM /RestoreHealth and running SFC directly." "INFO"
    }
    Invoke-ReacxSfcScan
}

function Set-ReacxDnsProvider {
    param(
        [string]$Primary,
        [string]$Secondary,
        [string]$Label = "Custom"
    )

    if (Get-Command Set-DnsClientServerAddress -ErrorAction SilentlyContinue) {
        $adapters = Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq "Up" }
        if (-not $adapters) {
            $adapters = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq "Up" }
        }
        if (-not $adapters) {
            Write-ReacxLog "No active network adapters found." "WARN"
            return
        }
        foreach ($nic in $adapters) {
            if ($script:ReacxState.DryRun) {
                Write-ReacxLog "Would set DNS (${Label}) on '$($nic.Name)'" "DRYRUN"
                continue
            }
            if (-not $Primary) {
                Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ResetServerAddresses -ErrorAction Stop
                Write-ReacxLog "Reset DNS to DHCP on '$($nic.Name)'." "OK"
            } else {
                $addrs = @($Primary)
                if ($Secondary) { $addrs += $Secondary }
                Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ServerAddresses $addrs -ErrorAction Stop
                Write-ReacxLog "Set DNS (${Label}: $($addrs -join ', ')) on '$($nic.Name)'." "OK"
            }
        }
    } else {
        # Windows 7 / PS 2.0 netsh fallback
        $nics = @(Get-ReacxWmiOrCim -ClassName "Win32_NetworkAdapter" -Filter "NetEnabled = TRUE")
        if (-not $nics -or $nics.Count -eq 0) {
            Write-ReacxLog "No active network adapters found." "WARN"
            return
        }
        foreach ($nic in $nics) {
            $connName = $nic.NetConnectionID
            if (-not $connName) { continue }
            if ($script:ReacxState.DryRun) {
                Write-ReacxLog "Would set DNS (${Label}) on '$connName' via netsh" "DRYRUN"
                continue
            }
            if (-not $Primary) {
                & netsh.exe interface ipv4 set dns name="$connName" source=dhcp | Out-Null
                Write-ReacxLog "Reset DNS to DHCP on '$connName' (netsh)." "OK"
            } else {
                & netsh.exe interface ipv4 set dns name="$connName" source=static address=$Primary register=primary | Out-Null
                if ($Secondary) {
                    & netsh.exe interface ipv4 add dns name="$connName" address=$Secondary index=2 | Out-Null
                }
                Write-ReacxLog "Set DNS (${Label}: $Primary / $Secondary) on '$connName' (netsh)." "OK"
            }
        }
    }

    if (-not $script:ReacxState.DryRun) {
        & ipconfig.exe /flushdns | Out-Null
    }
}

function Set-ReacxWindowsUpdatePolicy {
    param([Parameter(Mandatory = $true)][string]$Mode)

    $wuPolicy = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate"
    $uxSettings = "HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings"

    switch ($Mode) {
        "Default" {
            Remove-ReacxRegistryValue -Path $wuPolicy -Name "DeferFeatureUpdates" | Out-Null
            Remove-ReacxRegistryValue -Path $wuPolicy -Name "DeferFeatureUpdatesPeriodInDays" | Out-Null
            Remove-ReacxRegistryValue -Path $wuPolicy -Name "DeferQualityUpdates" | Out-Null
            Remove-ReacxRegistryValue -Path $wuPolicy -Name "DeferQualityUpdatesPeriodInDays" | Out-Null
            Remove-ReacxRegistryValue -Path $wuPolicy -Name "ExcludeWUDriversInQualityUpdate" | Out-Null
            Write-ReacxLog "Windows Update policy reset to Default (Out-of-Box)." "OK"
        }
        "Security" {
            Set-ReacxRegistryValue -Path $wuPolicy -Name "DeferFeatureUpdates" -Type "DWord" -Value 1 | Out-Null
            Set-ReacxRegistryValue -Path $wuPolicy -Name "DeferFeatureUpdatesPeriodInDays" -Type "DWord" -Value 365 | Out-Null
            Set-ReacxRegistryValue -Path $wuPolicy -Name "DeferQualityUpdates" -Type "DWord" -Value 1 | Out-Null
            Set-ReacxRegistryValue -Path $wuPolicy -Name "DeferQualityUpdatesPeriodInDays" -Type "DWord" -Value 4 | Out-Null
            Set-ReacxRegistryValue -Path $wuPolicy -Name "ExcludeWUDriversInQualityUpdate" -Type "DWord" -Value 1 | Out-Null
            Write-ReacxLog "Windows Update set to Security Recommended (Feature +365d, Quality +4d, Driver updates excluded)." "OK"
        }
        "Pause7" {
            $start = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
            $end = (Get-Date).AddDays(7).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
            Set-ReacxRegistryValue -Path $uxSettings -Name "PauseUpdatesExpiryTime" -Type "String" -Value $end | Out-Null
            Set-ReacxRegistryValue -Path $uxSettings -Name "PauseFeatureUpdatesStartTime" -Type "String" -Value $start | Out-Null
            Set-ReacxRegistryValue -Path $uxSettings -Name "PauseFeatureUpdatesEndTime" -Type "String" -Value $end | Out-Null
            Set-ReacxRegistryValue -Path $uxSettings -Name "PauseQualityUpdatesStartTime" -Type "String" -Value $start | Out-Null
            Set-ReacxRegistryValue -Path $uxSettings -Name "PauseQualityUpdatesEndTime" -Type "String" -Value $end | Out-Null
            Write-ReacxLog "Paused Windows Updates for 7 days (until $end)." "OK"
        }
        "ClearCache" {
            if ($script:ReacxState.DryRun) {
                Write-ReacxLog "Would stop wuauserv/bits and clear SoftwareDistribution\Download" "DRYRUN"
                return
            }
            Stop-Service -Name wuauserv -Force -ErrorAction SilentlyContinue
            Stop-Service -Name bits -Force -ErrorAction SilentlyContinue
            $dl = Join-Path $env:SystemRoot "SoftwareDistribution\Download"
            if (Test-Path -LiteralPath $dl) {
                Get-ChildItem -LiteralPath $dl -Force -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
            }
            Start-Service -Name bits -ErrorAction SilentlyContinue
            Start-Service -Name wuauserv -ErrorAction SilentlyContinue
            Write-ReacxLog "Cleared Windows Update download cache." "OK"
        }
    }
}

function Enable-ReacxWindowsFeature {
    param([Parameter(Mandatory = $true)][string]$FeatureName)
    if ($script:ReacxState.DryRun) {
        Write-ReacxLog "Would enable Windows optional feature: $FeatureName" "DRYRUN"
        return
    }
    Write-ReacxLog "Enabling Windows feature '$FeatureName'..." "INFO"
    if (Get-Command Enable-WindowsOptionalFeature -ErrorAction SilentlyContinue) {
        $res = Enable-WindowsOptionalFeature -Online -FeatureName $FeatureName -NoRestart -ErrorAction Stop
        Write-ReacxLog "Feature '$FeatureName' enabled (RestartNeeded: $($res.RestartNeeded))." "OK"
    } else {
        & dism.exe /Online /Enable-Feature /FeatureName:$FeatureName /NoRestart | Out-Null
        Write-ReacxLog "Feature '$FeatureName' enabled via DISM." "OK"
    }
}

function Restart-ReacxExplorer {
    if ($script:ReacxState.DryRun) {
        Write-ReacxLog "Would restart Windows Explorer (explorer.exe)" "DRYRUN"
        return
    }
    Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 600
    Start-Process explorer.exe
    Write-ReacxLog "Restarted Windows Explorer." "OK"
}

function Export-ReacxProfile {
    param(
        [string]$Path,
        [string[]]$SelectedApps,
        [string[]]$SelectedTweaks
    )
    $profile = New-Object PSObject -Property @{
        schemaVersion = 2
        tool          = "Reacx"
        exportedAt    = (Get-Date).ToString("o")
        apps          = @($SelectedApps)
        tweaks        = @($SelectedTweaks)
    }
    $json = ConvertTo-ReacxJson -InputObject $profile -Depth 5
    Write-ReacxTextFile -Path $Path -Content $json -Utf8Bom $false
    Write-ReacxLog "Exported Reacx profile to: $Path" "OK"
}

function Import-ReacxProfile {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Profile file not found: $Path"
    }
    return (ConvertFrom-ReacxJson -JsonText (Read-ReacxTextFile -Path $Path))
}
# --- END MODULE: functions\ConfigEngine.ps1 ---

# --- BEGIN MODULE: ui\GuiController.ps1 ---
# ==============================================================================
# SECTION 5 & 6: WPF GUI CONTROLLER, RUNSPACE WORKER & EVENT BINDINGS
# ==============================================================================

function Get-ReacxWorkerPrelude {
    $defs = New-Object System.Collections.ArrayList
    $fns = Get-ChildItem -Path "function:*-Reacx*" -ErrorAction SilentlyContinue
    foreach ($fn in $fns) {
        [void]$defs.Add("function $($fn.Name) {`r`n$($fn.ScriptBlock.ToString())`r`n}")
    }
    return ($defs.ToArray() -join "`r`n")
}

function Enable-ReacxDarkTitleBar {
    param($Window, $OsInfo)
    if (-not $OsInfo -or [int]$OsInfo.Build -lt 17763) { return }
    try {
        if (-not ("ReacxDwmNative" -as [type])) {
            Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class ReacxDwmNative {
    [DllImport("dwmapi.dll", PreserveSig = true)]
    public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);
}
"@ -ErrorAction Stop
        }
        $helper = New-Object System.Windows.Interop.WindowInteropHelper($Window)
        $hwnd = $helper.Handle
        if ($hwnd -ne [IntPtr]::Zero) {
            $val = 1
            # 20 = DWMWA_USE_IMMERSIVE_DARK_MODE (Win10 20H1+/Win11), 19 = earlier Win10 1809/1903
            $hr = [ReacxDwmNative]::DwmSetWindowAttribute($hwnd, 20, [ref]$val, 4)
            if ($hr -ne 0) {
                [void][ReacxDwmNative]::DwmSetWindowAttribute($hwnd, 19, [ref]$val, 4)
            }
        }
    } catch {
        # Safe no-op on Win7 / Win8 / unsupported DWM hosts
    }
}

function Format-ReacxSupportedOsLabel {
    param([string[]]$SupportedOS)
    if (-not $SupportedOS -or $SupportedOS.Count -eq 0 -or $SupportedOS.Count -ge 4) { return "All Windows" }
    return ($SupportedOS -join " / ")
}

function Start-ReacxGui {
    param(
        [Parameter(Mandatory = $true)][string]$XamlString,
        [Parameter(Mandatory = $true)]$AppsCatalog,
        [Parameter(Mandatory = $true)]$TweaksCatalog,
        [Parameter(Mandatory = $true)]$PresetsCatalog,
        [Parameter(Mandatory = $true)]$FeaturesCatalog,
        [scriptblock]$OnWindowLoaded = $null
    )

    try {
        Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms -ErrorAction Stop
    } catch {
        Write-ReacxLog "WPF assemblies (.NET Framework 3.5/4.x) are missing on this system: $($_.Exception.Message)" "ERR"
        throw "WPF (.NET Framework 3.5/4.x) is required to launch the Reacx GUI. Install .NET Framework 4.8 or run CLI mode (-NoGui)."
    }

    $osInfo = Get-ReacxOsInfo
    $reader = New-Object System.Xml.XmlNodeReader ([xml]$XamlString)
    $window = [Windows.Markup.XamlReader]::Load($reader)

    $ctrl = @{}
    $names = @(
        "TxtVersion", "TxtHeaderOsMeta", "ChkDryRun", "BadgeAdmin", "TxtAdminBadge", "BtnRefreshHud",
        "NavDashboard", "NavPerformance", "NavPrivacy", "NavUI", "NavGaming", "NavNetwork", "NavDebloat", "NavMaintenance",
        "TxtSelectedTweakCount", "ChkRestorePoint", "BtnApplyTweaks", "BtnRevertTweaks",
        "TxtSearchTweaks", "ChkShowUnsupported", "BtnRestartExplorerQuick",
        "PanelDashboard", "PanelTweaksView", "PanelMaintenance",
        "HudOs", "HudCpu", "HudGpu", "HudRam", "HudPower", "HudGaming", "HudPing", "HudTweakCounts",
        "BtnPresetGaming", "BtnPresetRecommended", "BtnPresetMinimal", "BtnPresetClearTweaks",
        "BtnCreateRestoreNow", "BtnExportProfile", "BtnImportProfile", "TxtDataPaths", "BtnOpenBackups", "BtnOpenLogs",
        "TxtCategoryHeading", "PnlTweaksList", "PnlAppxChecklistContainer", "PnlAppxChecklist", "BtnRemoveSelectedBloat",
        "ChkCleanPrefetch", "ChkCleanWuCache", "BtnCleanCaches", "BtnSfcScan", "BtnDismRepair", "BtnNetworkReset", "BtnRestartExplorerCfg",
        "PnlDnsButtons", "BtnWuSecurity", "BtnWuPause7", "BtnWuDefault", "BtnWuClearCache",
        "PnlFeatureButtons", "PnlLegacyButtons",
        "TxtWingetGateNotice", "BtnAppPresetGaming", "BtnAppPresetTuner", "BtnAppPresetStreamer", "BtnAppPresetClear",
        "TxtSearchApps", "BtnScanInstalledApps", "PnlAppsGrid", "BtnInstallApps", "BtnUpgradeAllApps", "BtnUninstallApps", "TxtSelectedAppCount",
        "PrgWorker", "TxtBusyIndicator", "BtnClearLog", "TxtLogConsole"
    )
    foreach ($n in $names) {
        $ctrl[$n] = $window.FindName($n)
    }

    $ctrl.TxtVersion.Text = "v$($script:ReacxState.Version)"
    $verTag = if ($osInfo.DisplayVer) { " ($($osInfo.DisplayVer))" } else { "" }
    $ctrl.TxtHeaderOsMeta.Text = "OS: $($osInfo.ProductName)$verTag | Build: $($osInfo.Build) | Arch: $($osInfo.Architecture) | PowerShell: v$($osInfo.PSVersion)"
    $ctrl.ChkDryRun.IsChecked = [bool]$script:ReacxState.DryRun
    $ctrl.TxtDataPaths.Text = "Backups: $($script:ReacxState.BackupDir)`r`nLogs: $($script:ReacxState.LogDir)"

    if (Test-ReacxAdmin) {
        $ctrl.TxtAdminBadge.Text = "ADMIN"
        $ctrl.BadgeAdmin.Background = "#14532D"
        $ctrl.BadgeAdmin.BorderBrush = "#22C55E"
    } else {
        $ctrl.TxtAdminBadge.Text = "STANDARD USER"
        $ctrl.BadgeAdmin.Background = "#78350F"
        $ctrl.BadgeAdmin.BorderBrush = "#F59E0B"
    }

    # Gate DISM & Winget controls on OS capabilities
    if ($osInfo.OsKey -eq "Win7") {
        $ctrl.BtnDismRepair.IsEnabled = $false
        $ctrl.BtnDismRepair.ToolTip = "DISM /RestoreHealth requires Windows 8 or newer. Use SFC Scan on Windows 7."
    }
    $wingetSupported = Test-ReacxWingetSupportedOS
    $wingetInstalled = Test-ReacxWingetAvailable
    if (-not $wingetSupported) {
        $ctrl.TxtWingetGateNotice.Text = "Unavailable on $($osInfo.OsKey): Winget requires Windows 10 or Windows 11."
        $ctrl.TxtWingetGateNotice.Foreground = "#F59E0B"
        foreach ($wb in @($ctrl.BtnScanInstalledApps, $ctrl.BtnInstallApps, $ctrl.BtnUpgradeAllApps, $ctrl.BtnUninstallApps)) {
            $wb.IsEnabled = $false
            $wb.ToolTip = "Winget is supported on Windows 10 and Windows 11 only."
        }
    } elseif (-not $wingetInstalled) {
        $ctrl.TxtWingetGateNotice.Text = "winget.exe was not detected. Install 'App Installer' from Microsoft Store to use package management."
        $ctrl.TxtWingetGateNotice.Foreground = "#F59E0B"
    }

    $uiState = @{
        CurrentSection  = "Dashboard"
        TweakRows       = @{}
        AppRows         = @{}
        BloatRows       = @{}
        InstalledWinget = @{}
        ActiveWorker    = $null
        OsInfo          = $osInfo
    }

    $actionButtons = @(
        $ctrl.BtnApplyTweaks, $ctrl.BtnRevertTweaks, $ctrl.BtnCleanCaches,
        $ctrl.BtnSfcScan, $ctrl.BtnNetworkReset, $ctrl.BtnCreateRestoreNow,
        $ctrl.BtnWuSecurity, $ctrl.BtnWuPause7, $ctrl.BtnWuDefault, $ctrl.BtnWuClearCache,
        $ctrl.BtnRemoveSelectedBloat
    )

    $setBusy = {
        param([bool]$Busy, [string]$Label = "Ready")
        $ctrl.TxtBusyIndicator.Text = $Label
        $ctrl.TxtBusyIndicator.Foreground = if ($Busy) { "#FBBF24" } else { "#34D399" }
        if (-not $Busy) {
            $ctrl.PrgWorker.Value = 0
        }
        foreach ($b in $actionButtons) {
            if ($b) { $b.IsEnabled = (-not $Busy) }
        }
        if ($osInfo.OsKey -ne "Win7") {
            $ctrl.BtnDismRepair.IsEnabled = (-not $Busy)
        }
        if ($wingetSupported) {
            foreach ($wb in @($ctrl.BtnScanInstalledApps, $ctrl.BtnInstallApps, $ctrl.BtnUpgradeAllApps, $ctrl.BtnUninstallApps)) {
                $wb.IsEnabled = (-not $Busy)
            }
        }
    }

    $startBackgroundTask = {
        param(
            [string]$StatusLabel,
            [scriptblock]$WorkerBlock,
            [hashtable]$WorkerArgs = @{},
            [scriptblock]$OnComplete = $null
        )

        if ($uiState.ActiveWorker) {
            Write-ReacxLog "A task is already running. Please wait for it to finish." "WARN"
            return
        }

        $script:ReacxState.DryRun = [bool]$ctrl.ChkDryRun.IsChecked
        $script:ReacxState.ProgressPct = 5
        $script:ReacxState.ProgressText = $StatusLabel
        & $setBusy $true $StatusLabel

        $prelude = Get-ReacxWorkerPrelude
        $ps = [PowerShell]::Create()
        $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
        $rs = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace($iss)
        $rs.Open()
        $rs.SessionStateProxy.SetVariable("ReacxState", $script:ReacxState)
        $ps.Runspace = $rs

        [void]$ps.AddScript($prelude)
        [void]$ps.Invoke()
        $ps.Commands.Clear()
        [void]$ps.AddScript($WorkerBlock.ToString())
        foreach ($k in $WorkerArgs.Keys) {
            [void]$ps.AddParameter($k, $WorkerArgs[$k])
        }

        $uiState.ActiveWorker = New-Object PSObject -Property @{
            PowerShell = $ps
            Runspace   = $rs
            Handle     = $ps.BeginInvoke()
            OnComplete = $OnComplete
        }
    }

    $updateHud = {
        try {
            $sum = Get-ReacxSystemSummary
            $ctrl.HudOs.Text = "OS: $($sum.OsName) ($($sum.OsBuild), $($sum.Architecture))"
            $ctrl.HudCpu.Text = "CPU: $($sum.CpuName) ($($sum.CpuCores)C/$($sum.CpuThreads)T)"
            $ctrl.HudGpu.Text = "GPU: $($sum.GpuName)"
            $ctrl.HudRam.Text = "RAM: $($sum.RamTotalGB) GB ($($sum.RamUsedPct)% used)"
            $ctrl.HudPower.Text = "Power: $($sum.PowerPlan)"
            $ctrl.HudGaming.Text = "GameMode: $($sum.GameMode) | HAGS: $($sum.Hags) | HVCI: $($sum.VbsHvci)"
            $ping = Test-ReacxPingLatency -Target "1.1.1.1"
            $ctrl.HudPing.Text = if ($null -ne $ping) { "1.1.1.1 Ping: ${ping}ms" } else { "1.1.1.1 Ping: Timeout" }
        } catch {}
    }

    $updateSelectedCounts = {
        $tc = @($uiState.TweakRows.Values | Where-Object { $_.CheckBox.IsChecked }).Count
        $ctrl.TxtSelectedTweakCount.Text = "$tc tweak(s) selected"
        $ac = @($uiState.AppRows.Values | Where-Object { $_.CheckBox.IsChecked }).Count
        $ctrl.TxtSelectedAppCount.Text = "$ac app(s) selected"
    }

    $refreshTweakStatuses = {
        $appliedCount = 0
        $supportedCount = 0
        $unsupportedCount = 0

        foreach ($id in $uiState.TweakRows.Keys) {
            $row = $uiState.TweakRows[$id]
            $st = Get-ReacxTweakStatus -Tweak $row.Tweak -OsInfo $osInfo
            if ($st -eq "Unsupported") {
                $unsupportedCount++
                $row.StatusText.Text = "UNSUPPORTED ($($osInfo.OsKey.ToUpper()))"
                $row.StatusBadge.Background = "#1E293B"
                $row.StatusBadge.BorderBrush = "#475569"
                $row.StatusText.Foreground = "#94A3B8"
                $row.CheckBox.IsEnabled = $false
                $row.CheckBox.IsChecked = $false
                $row.Card.Opacity = 0.55
            } else {
                $supportedCount++
                $row.CheckBox.IsEnabled = $true
                $row.Card.Opacity = 1.0
                $row.StatusText.Text = $st.ToUpper()
                switch ($st) {
                    "Applied" {
                        $appliedCount++
                        $row.StatusBadge.Background = "#14532D"
                        $row.StatusBadge.BorderBrush = "#22C55E"
                        $row.StatusText.Foreground = "#BBF7D0"
                    }
                    "Partial" {
                        $row.StatusBadge.Background = "#78350F"
                        $row.StatusBadge.BorderBrush = "#F59E0B"
                        $row.StatusText.Foreground = "#FEF3C7"
                    }
                    default {
                        $row.StatusBadge.Background = "#1E293B"
                        $row.StatusBadge.BorderBrush = "#334155"
                        $row.StatusText.Foreground = "#CBD5E1"
                    }
                }
            }
        }
        $ctrl.HudTweakCounts.Text = "Tweaks: $appliedCount/$supportedCount Applied ($unsupportedCount OS-gated)"
    }

    $buildTweaksList = {
        $ctrl.PnlTweaksList.Children.Clear()
        $uiState.TweakRows.Clear()

        foreach ($tw in $TweaksCatalog) {
            $supported = Test-ReacxTweakSupported -Tweak $tw -OsInfo $osInfo
            $supLabel = Format-ReacxSupportedOsLabel -SupportedOS $tw.SupportedOS

            $card = New-Object System.Windows.Controls.Border
            $card.Background = "#171E2C"
            $card.BorderBrush = "#263147"
            $card.BorderThickness = "1"
            $card.CornerRadius = "6"
            $card.Padding = "12,9"
            $card.Margin = "3,0,3,6"
            if (-not $supported) {
                $card.ToolTip = "Unsupported on $($osInfo.ProductName) ($($osInfo.OsKey) Build $($osInfo.Build)). Requires: $supLabel"
            }

            $grid = New-Object System.Windows.Controls.Grid
            $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = "Auto"
            $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = "*"
            $c2 = New-Object System.Windows.Controls.ColumnDefinition; $c2.Width = "Auto"
            [void]$grid.ColumnDefinitions.Add($c0)
            [void]$grid.ColumnDefinitions.Add($c1)
            [void]$grid.ColumnDefinitions.Add($c2)

            $chk = New-Object System.Windows.Controls.CheckBox
            $chk.VerticalAlignment = "Top"
            $chk.Margin = "0,3,10,0"
            $chk.Add_Checked($updateSelectedCounts)
            $chk.Add_Unchecked($updateSelectedCounts)
            [System.Windows.Controls.Grid]::SetColumn($chk, 0)
            [void]$grid.Children.Add($chk)

            $info = New-Object System.Windows.Controls.StackPanel
            $titleTxt = New-Object System.Windows.Controls.TextBlock
            $titleTxt.Text = $tw.Name
            $titleTxt.FontSize = 13
            $titleTxt.FontWeight = "SemiBold"
            $titleTxt.Foreground = "#F8FAFC"

            $descTxt = New-Object System.Windows.Controls.TextBlock
            $descTxt.Text = $tw.Description
            $descTxt.FontSize = 11.5
            $descTxt.Foreground = "#94A3B8"
            $descTxt.TextWrapping = "Wrap"
            $descTxt.Margin = "0,2,10,0"

            [void]$info.Children.Add($titleTxt)
            [void]$info.Children.Add($descTxt)
            [System.Windows.Controls.Grid]::SetColumn($info, 1)
            [void]$grid.Children.Add($info)

            $badges = New-Object System.Windows.Controls.StackPanel
            $badges.Orientation = "Horizontal"
            $badges.VerticalAlignment = "Center"

            # OS Pill
            $osBorder = New-Object System.Windows.Controls.Border
            $osBorder.Background = "#0F172A"; $osBorder.BorderBrush = "#334155"; $osBorder.BorderThickness = "1"
            $osBorder.CornerRadius = "4"; $osBorder.Padding = "6,2"; $osBorder.Margin = "0,0,5,0"
            $osTxt = New-Object System.Windows.Controls.TextBlock
            $osTxt.Text = $supLabel; $osTxt.FontSize = 10; $osTxt.Foreground = "#94A3B8"
            $osBorder.Child = $osTxt
            [void]$badges.Children.Add($osBorder)

            # Restart Required Pill
            if ($tw.RequiresRestart) {
                $rbBorder = New-Object System.Windows.Controls.Border
                $rbBorder.Background = "#1E1B4B"; $rbBorder.BorderBrush = "#6366F1"; $rbBorder.BorderThickness = "1"
                $rbBorder.CornerRadius = "4"; $rbBorder.Padding = "6,2"; $rbBorder.Margin = "0,0,5,0"
                $rbTxt = New-Object System.Windows.Controls.TextBlock
                $rbTxt.Text = "RESTART"; $rbTxt.FontSize = 10; $rbTxt.FontWeight = "Bold"; $rbTxt.Foreground = "#C7D2FE"
                $rbBorder.Child = $rbTxt
                [void]$badges.Children.Add($rbBorder)
            }

            # Risk Level Badge
            $riskBorder = New-Object System.Windows.Controls.Border
            $riskBorder.CornerRadius = "4"; $riskBorder.BorderThickness = "1"; $riskBorder.Padding = "7,2"; $riskBorder.Margin = "0,0,5,0"
            $riskTxt = New-Object System.Windows.Controls.TextBlock
            $riskTxt.Text = $tw.RiskLevel.ToUpper(); $riskTxt.FontSize = 10; $riskTxt.FontWeight = "Bold"
            if ($tw.RiskLevel -eq "Advanced") {
                $riskBorder.Background = "#7F1D1D"; $riskBorder.BorderBrush = "#EF4444"; $riskTxt.Foreground = "#FECACA"
            } elseif ($tw.RiskLevel -eq "Moderate") {
                $riskBorder.Background = "#78350F"; $riskBorder.BorderBrush = "#F59E0B"; $riskTxt.Foreground = "#FDE68A"
            } else {
                $riskBorder.Background = "#064E3B"; $riskBorder.BorderBrush = "#10B981"; $riskTxt.Foreground = "#A7F3D0"
            }
            $riskBorder.Child = $riskTxt
            [void]$badges.Children.Add($riskBorder)

            # Live Status Badge
            $stBorder = New-Object System.Windows.Controls.Border
            $stBorder.CornerRadius = "4"; $stBorder.BorderThickness = "1"; $stBorder.Padding = "7,2"
            $stTxt = New-Object System.Windows.Controls.TextBlock
            $stTxt.FontSize = 10; $stTxt.FontWeight = "Bold"
            $stBorder.Child = $stTxt
            [void]$badges.Children.Add($stBorder)

            [System.Windows.Controls.Grid]::SetColumn($badges, 2)
            [void]$grid.Children.Add($badges)

            $card.Child = $grid
            [void]$ctrl.PnlTweaksList.Children.Add($card)

            $uiState.TweakRows[$tw.Id] = New-Object PSObject -Property @{
                Tweak       = $tw
                Supported   = $supported
                Card        = $card
                CheckBox    = $chk
                StatusBadge = $stBorder
                StatusText  = $stTxt
            }
        }
        & $refreshTweakStatuses
    }

    $applyTweakFilter = {
        $q = "$($ctrl.TxtSearchTweaks.Text)".Trim().ToLowerInvariant()
        $showUnsup = [bool]$ctrl.ChkShowUnsupported.IsChecked
        $sec = $uiState.CurrentSection

        foreach ($row in $uiState.TweakRows.Values) {
            $tw = $row.Tweak
            $matchSec = ($sec -eq "SearchAll") -or ($tw.Category -eq $sec)
            $matchQuery = (-not $q) -or ($tw.Name.ToLowerInvariant().Contains($q)) -or ($tw.Description.ToLowerInvariant().Contains($q)) -or ($tw.Category.ToLowerInvariant().Contains($q))
            $matchOs = $row.Supported -or $showUnsup
            $row.Card.Visibility = if ($matchSec -and $matchQuery -and $matchOs) { "Visible" } else { "Collapsed" }
        }
    }

    # --- Build Safe AppX Bloatware Checklist ---
    $buildBloatChecklist = {
        $ctrl.PnlAppxChecklist.Children.Clear()
        $uiState.BloatRows.Clear()
        $items = Get-ReacxBloatwareInventory
        foreach ($b in $items) {
            $cb = New-Object System.Windows.Controls.CheckBox
            $cb.Width = 270
            $cb.Margin = "4,3"
            $cb.Style = $window.FindResource("ReacxCheckBox")
            $cb.FontSize = 11.5
            $tag = if ($b.IsInstalled) { "[Installed]" } else { "[Not Found]" }
            $cb.Content = "$($b.Name) $tag"
            $cb.ToolTip = "$($b.Id) - $($b.Note)"
            $cb.IsChecked = [bool]$b.IsInstalled
            $cb.Foreground = if ($b.IsInstalled) { "#F8FAFC" } else { "#64748B" }
            [void]$ctrl.PnlAppxChecklist.Children.Add($cb)
            $uiState.BloatRows[$b.Id] = $cb
        }
    }

    # --- Build Winget Apps Grid ---
    $buildAppsGrid = {
        $ctrl.PnlAppsGrid.Children.Clear()
        $uiState.AppRows.Clear()
        $q = "$($ctrl.TxtSearchApps.Text)".Trim().ToLowerInvariant()

        foreach ($app in $AppsCatalog.apps) {
            if ($q -and -not ($app.name.ToLowerInvariant().Contains($q) -or $app.wingetId.ToLowerInvariant().Contains($q) -or $app.category.ToLowerInvariant().Contains($q))) {
                continue
            }
            $card = New-Object System.Windows.Controls.Border
            $card.Width = 310
            $card.Background = "#171E2C"; $card.BorderBrush = "#263147"; $card.BorderThickness = "1"
            $card.CornerRadius = "6"; $card.Padding = "10,8"; $card.Margin = "4"

            $sp = New-Object System.Windows.Controls.StackPanel
            $top = New-Object System.Windows.Controls.DockPanel
            $chk = New-Object System.Windows.Controls.CheckBox
            $chk.Content = $app.name; $chk.FontWeight = "SemiBold"; $chk.FontSize = 12.5; $chk.Foreground = "#F8FAFC"
            $chk.Add_Checked($updateSelectedCounts)
            $chk.Add_Unchecked($updateSelectedCounts)
            [void]$top.Children.Add($chk)

            $isInst = $uiState.InstalledWinget.ContainsKey($app.wingetId.ToLowerInvariant())
            $instBadge = New-Object System.Windows.Controls.Border
            $instBadge.CornerRadius = "4"; $instBadge.Padding = "6,1"; $instBadge.HorizontalAlignment = "Right"
            [System.Windows.Controls.DockPanel]::SetDock($instBadge, "Right")
            $instTxt = New-Object System.Windows.Controls.TextBlock
            $instTxt.FontSize = 9.5; $instTxt.FontWeight = "Bold"
            if ($isInst) {
                $instBadge.Background = "#14532D"; $instTxt.Foreground = "#86EFAC"; $instTxt.Text = "INSTALLED"
            } else {
                $instBadge.Background = "#1E293B"; $instTxt.Foreground = "#64748B"; $instTxt.Text = $app.category
            }
            $instBadge.Child = $instTxt
            [void]$top.Children.Add($instBadge)
            [void]$sp.Children.Add($top)

            $idTxt = New-Object System.Windows.Controls.TextBlock
            $idTxt.Text = "$($app.wingetId) - $($app.description)"
            $idTxt.FontSize = 10.5; $idTxt.Foreground = "#94A3B8"; $idTxt.TextWrapping = "Wrap"; $idTxt.Margin = "20,2,0,0"
            [void]$sp.Children.Add($idTxt)

            $card.Child = $sp
            [void]$ctrl.PnlAppsGrid.Children.Add($card)
            $uiState.AppRows[$app.id] = New-Object PSObject -Property @{ App = $app; CheckBox = $chk }
        }
        & $updateSelectedCounts
    }

    # --- Maintenance Tab Dynamic Controls ---
    foreach ($dns in $FeaturesCatalog.dnsProviders) {
        $btn = New-Object System.Windows.Controls.Button
        $btn.Content = $dns.name
        $btn.Style = $window.FindResource("ReacxButton")
        $btn.Margin = "0,0,0,6"
        $btn.Tag = $dns
        $btn.Add_Click({
            param($s, $e)
            $d = $s.Tag
            & $startBackgroundTask "Setting DNS..." {
                param($Primary, $Secondary, $Label)
                Set-ReacxDnsProvider -Primary $Primary -Secondary $Secondary -Label $Label
            } @{ Primary = $d.primary; Secondary = $d.secondary; Label = $d.name } $updateHud
        })
        [void]$ctrl.PnlDnsButtons.Children.Add($btn)
    }

    foreach ($feat in $FeaturesCatalog.windowsFeatures) {
        $btn = New-Object System.Windows.Controls.Button
        $btn.Content = "Enable: $($feat.name)"
        $btn.ToolTip = $feat.description
        $btn.Style = $window.FindResource("ReacxButton")
        $btn.Margin = "0,0,0,6"
        $btn.Tag = $feat
        $btn.Add_Click({
            param($s, $e)
            $f = $s.Tag
            & $startBackgroundTask "Enabling $($f.featureName)..." {
                param($FeatName)
                Enable-ReacxWindowsFeature -FeatureName $FeatName
            } @{ FeatName = $f.featureName } $null
        })
        [void]$ctrl.PnlFeatureButtons.Children.Add($btn)
    }

    foreach ($lp in $FeaturesCatalog.legacyPanels) {
        $btn = New-Object System.Windows.Controls.Button
        $btn.Content = $lp.name
        $btn.Style = $window.FindResource("ReacxButton")
        $btn.Margin = "0,0,0,6"
        $btn.Tag = $lp.command
        $btn.Add_Click({
            param($s, $e)
            try { Start-Process $s.Tag } catch { Write-ReacxLog "Could not launch $($s.Tag): $($_.Exception.Message)" "ERR" }
        })
        [void]$ctrl.PnlLegacyButtons.Children.Add($btn)
    }

    # --- Sidebar Navigation ---
    $navButtons = @(
        @{ Btn = $ctrl.NavDashboard;   Sec = "Dashboard";   Title = "Dashboard / Presets" },
        @{ Btn = $ctrl.NavPerformance; Sec = "Performance"; Title = "Performance & Power" },
        @{ Btn = $ctrl.NavPrivacy;     Sec = "Privacy";     Title = "Privacy & Telemetry" },
        @{ Btn = $ctrl.NavUI;          Sec = "UI";          Title = "UI & Explorer" },
        @{ Btn = $ctrl.NavGaming;      Sec = "Gaming";      Title = "Gaming & Low Latency" },
        @{ Btn = $ctrl.NavNetwork;     Sec = "Network";     Title = "Network Optimization" },
        @{ Btn = $ctrl.NavDebloat;     Sec = "Debloat";     Title = "Debloat & Services" },
        @{ Btn = $ctrl.NavMaintenance; Sec = "Maintenance"; Title = "Maintenance, Repair & Apps" }
    )

    $switchSection = {
        param([string]$Section, [string]$Heading)
        $uiState.CurrentSection = $Section
        foreach ($nb in $navButtons) {
            $active = ($nb.Sec -eq $Section)
            $nb.Btn.Foreground = if ($active) { "#22D3EE" } else { "#94A3B8" }
            $nb.Btn.BorderBrush = if ($active) { "#22D3EE" } else { "Transparent" }
            $nb.Btn.Background = if ($active) { "#171E2C" } else { "Transparent" }
        }
        if ($Section -eq "Dashboard") {
            $ctrl.PanelDashboard.Visibility = "Visible"
            $ctrl.PanelTweaksView.Visibility = "Collapsed"
            $ctrl.PanelMaintenance.Visibility = "Collapsed"
        } elseif ($Section -eq "Maintenance") {
            $ctrl.PanelDashboard.Visibility = "Collapsed"
            $ctrl.PanelTweaksView.Visibility = "Collapsed"
            $ctrl.PanelMaintenance.Visibility = "Visible"
        } else {
            $ctrl.PanelDashboard.Visibility = "Collapsed"
            $ctrl.PanelTweaksView.Visibility = "Visible"
            $ctrl.PanelMaintenance.Visibility = "Collapsed"
            $ctrl.TxtCategoryHeading.Text = $Heading
            $showBloat = ($Section -eq "Debloat" -and (@("Win10", "Win11") -contains $osInfo.OsKey))
            $ctrl.PnlAppxChecklistContainer.Visibility = if ($showBloat) { "Visible" } else { "Collapsed" }
            & $applyTweakFilter
        }
    }

    foreach ($nb in $navButtons) {
        $nb.Btn.Tag = $nb
        $nb.Btn.Add_Click({
            param($s, $e)
            $meta = $s.Tag
            & $switchSection $meta.Sec $meta.Title
        })
    }

    $ctrl.TxtSearchTweaks.Add_TextChanged({
        $q = "$($ctrl.TxtSearchTweaks.Text)".Trim()
        if ($q -and ($uiState.CurrentSection -eq "Dashboard" -or $uiState.CurrentSection -eq "Maintenance")) {
            & $switchSection "SearchAll" "Search Results Across All Tweaks"
        } elseif (-not $q -and $uiState.CurrentSection -eq "SearchAll") {
            & $switchSection "Dashboard" "Dashboard / Presets"
        } else {
            & $applyTweakFilter
        }
    })
    $ctrl.ChkShowUnsupported.Add_Checked({ & $applyTweakFilter })
    $ctrl.ChkShowUnsupported.Add_Unchecked({ & $applyTweakFilter })

    # --- Preset Helpers ---
    $selectTweakPreset = {
        param([string]$PresetId)
        $preset = $PresetsCatalog.tweakPresets | Where-Object { $_.id -eq $PresetId } | Select-Object -First 1
        $selectedCount = 0
        foreach ($row in $uiState.TweakRows.Values) {
            $match = ($preset -and ($preset.tweaks -contains $row.Tweak.Id) -and $row.Supported)
            $row.CheckBox.IsChecked = $match
            if ($match) { $selectedCount++ }
        }
        & $updateSelectedCounts
        if ($preset) {
            Write-ReacxLog "Selected preset '$($preset.name)' ($selectedCount supported tweaks for $($osInfo.OsKey))." "INFO"
        }
    }

    $ctrl.BtnPresetGaming.Add_Click({ & $selectTweakPreset "Gaming" })
    $ctrl.BtnPresetRecommended.Add_Click({ & $selectTweakPreset "Recommended" })
    $ctrl.BtnPresetMinimal.Add_Click({ & $selectTweakPreset "Minimal" })
    $ctrl.BtnPresetClearTweaks.Add_Click({
        foreach ($row in $uiState.TweakRows.Values) { $row.CheckBox.IsChecked = $false }
        & $updateSelectedCounts
    })

    # --- Apply / Revert Tweaks (Worker runs Get-ReacxTweakCatalog in its own Runspace) ---
    $runSelectedTweaks = {
        param([string]$Action)
        $ids = @($uiState.TweakRows.Values | Where-Object { $_.CheckBox.IsChecked -and $_.Supported } | ForEach-Object { $_.Tweak.Id })
        if ($ids.Count -eq 0) {
            Write-ReacxLog "No supported tweaks selected. Pick a preset or check tweaks in any category first." "WARN"
            return
        }
        $createRp = [bool]$ctrl.ChkRestorePoint.IsChecked
        & $startBackgroundTask "$Action $($ids.Count) tweaks..." {
            param($TweakIds, $Act, $RestorePt)
            $catalog = Get-ReacxTweakCatalog
            Invoke-ReacxBatchTweaks -TweakIds $TweakIds -TweaksCatalog $catalog -Action $Act -CreateRestorePoint:$RestorePt
        } @{ TweakIds = $ids; Act = $Action; RestorePt = $createRp } {
            & $refreshTweakStatuses
            & $updateHud
        }
    }

    $ctrl.BtnApplyTweaks.Add_Click({ & $runSelectedTweaks "Apply" })
    $ctrl.BtnRevertTweaks.Add_Click({ & $runSelectedTweaks "Revert" })
    $ctrl.BtnRestartExplorerQuick.Add_Click({ Restart-ReacxExplorer })
    $ctrl.BtnRestartExplorerCfg.Add_Click({ Restart-ReacxExplorer })

    $ctrl.BtnRemoveSelectedBloat.Add_Click({
        $pkgIds = @($uiState.BloatRows.Keys | Where-Object { $uiState.BloatRows[$_].IsChecked })
        if ($pkgIds.Count -eq 0) {
            Write-ReacxLog "No bloatware packages checked." "WARN"
            return
        }
        & $startBackgroundTask "Removing $($pkgIds.Count) bloatware package(s)..." {
            param($Packages)
            Remove-ReacxSelectedBloatware -PackageIds $Packages
        } @{ Packages = $pkgIds } {
            & $buildBloatChecklist
            & $refreshTweakStatuses
        }
    })

    # --- Maintenance & Repair Buttons ---
    $ctrl.BtnCleanCaches.Add_Click({
        $incPref = [bool]$ctrl.ChkCleanPrefetch.IsChecked
        $incWu   = [bool]$ctrl.ChkCleanWuCache.IsChecked
        & $startBackgroundTask "Cleaning caches..." {
            param($Prefetch, $WuCache)
            Invoke-ReacxCleanup -IncludePrefetch:$Prefetch -IncludeWuCache:$WuCache
        } @{ Prefetch = $incPref; WuCache = $incWu } $null
    })
    $ctrl.BtnSfcScan.Add_Click({ & $startBackgroundTask "Running sfc /scannow..." { Invoke-ReacxSfcScan } @{} $null })
    $ctrl.BtnDismRepair.Add_Click({ & $startBackgroundTask "Running DISM RestoreHealth..." { Invoke-ReacxDismRestoreHealth } @{} $null })
    $ctrl.BtnNetworkReset.Add_Click({ & $startBackgroundTask "Resetting network stack..." { Invoke-ReacxNetworkReset } @{} $updateHud })
    $ctrl.BtnCreateRestoreNow.Add_Click({ & $startBackgroundTask "Creating restore point..." { New-ReacxRestorePoint -Description "Reacx Manual Restore Point" } @{} $null })

    $ctrl.BtnWuSecurity.Add_Click({ & $startBackgroundTask "Applying Security WU..." { Set-ReacxWindowsUpdatePolicy -Mode "Security" } @{} $null })
    $ctrl.BtnWuPause7.Add_Click({ & $startBackgroundTask "Pausing Updates 7d..." { Set-ReacxWindowsUpdatePolicy -Mode "Pause7" } @{} $null })
    $ctrl.BtnWuDefault.Add_Click({ & $startBackgroundTask "Restoring Default WU..." { Set-ReacxWindowsUpdatePolicy -Mode "Default" } @{} $null })
    $ctrl.BtnWuClearCache.Add_Click({ & $startBackgroundTask "Clearing WU cache..." { Set-ReacxWindowsUpdatePolicy -Mode "ClearCache" } @{} $null })

    # --- Winget App Presets & Actions ---
    $selectAppPreset = {
        param([string]$PresetId)
        $preset = $PresetsCatalog.appPresets | Where-Object { $_.id -eq $PresetId } | Select-Object -First 1
        foreach ($row in $uiState.AppRows.Values) {
            $row.CheckBox.IsChecked = ($preset -and ($preset.apps -contains $row.App.id))
        }
        & $updateSelectedCounts
    }
    $ctrl.BtnAppPresetGaming.Add_Click({ & $selectAppPreset "FreshGamingPC" })
    $ctrl.BtnAppPresetTuner.Add_Click({ & $selectAppPreset "TunerBench" })
    $ctrl.BtnAppPresetStreamer.Add_Click({ & $selectAppPreset "StreamerCreator" })
    $ctrl.BtnAppPresetClear.Add_Click({
        foreach ($row in $uiState.AppRows.Values) { $row.CheckBox.IsChecked = $false }
        & $updateSelectedCounts
    })
    $ctrl.TxtSearchApps.Add_TextChanged({ & $buildAppsGrid })

    $ctrl.BtnScanInstalledApps.Add_Click({
        & $startBackgroundTask "Scanning Winget..." {
            $script:ReacxState.LastInstalledWinget = Get-ReacxInstalledWingetIds
        } @{} {
            if ($script:ReacxState.LastInstalledWinget) {
                $uiState.InstalledWinget = $script:ReacxState.LastInstalledWinget
            }
            & $buildAppsGrid
            Write-ReacxLog "Detected $($uiState.InstalledWinget.Count) installed Winget packages." "OK"
        }
    })

    $runAppAction = {
        param([string]$Action)
        $apps = @($uiState.AppRows.Values | Where-Object { $_.CheckBox.IsChecked } | ForEach-Object { $_.App })
        if ($apps.Count -eq 0) { Write-ReacxLog "No apps selected." "WARN"; return }
        & $startBackgroundTask "$Action $($apps.Count) apps..." {
            param($SelectedApps, $Act)
            Invoke-ReacxWingetPackages -Apps $SelectedApps -Action $Act
        } @{ SelectedApps = $apps; Act = $Action } $null
    }
    $ctrl.BtnInstallApps.Add_Click({ & $runAppAction "Install" })
    $ctrl.BtnUninstallApps.Add_Click({ & $runAppAction "Uninstall" })
    $ctrl.BtnUpgradeAllApps.Add_Click({ & $startBackgroundTask "Upgrading all apps..." { Invoke-ReacxWingetUpgradeAll } @{} $null })

    # --- Profile Export / Import & Utility Buttons ---
    $ctrl.BtnExportProfile.Add_Click({
        $dlg = New-Object Microsoft.Win32.SaveFileDialog
        $dlg.Filter = "Reacx Profile (*.json)|*.json"
        $dlg.FileName = "reacx-profile.json"
        if ($dlg.ShowDialog()) {
            $sApps = @($uiState.AppRows.Values | Where-Object { $_.CheckBox.IsChecked } | ForEach-Object { $_.App.id })
            $sTweaks = @($uiState.TweakRows.Values | Where-Object { $_.CheckBox.IsChecked } | ForEach-Object { $_.Tweak.Id })
            Export-ReacxProfile -Path $dlg.FileName -SelectedApps $sApps -SelectedTweaks $sTweaks
        }
    })
    $ctrl.BtnImportProfile.Add_Click({
        $dlg = New-Object Microsoft.Win32.OpenFileDialog
        $dlg.Filter = "Reacx Profile (*.json)|*.json"
        if ($dlg.ShowDialog()) {
            try {
                $prof = Import-ReacxProfile -Path $dlg.FileName
                foreach ($row in $uiState.TweakRows.Values) {
                    $row.CheckBox.IsChecked = ($row.Supported -and ($prof.tweaks -contains $row.Tweak.Id))
                }
                foreach ($row in $uiState.AppRows.Values) {
                    $row.CheckBox.IsChecked = ($prof.apps -contains $row.App.id)
                }
                & $updateSelectedCounts
                Write-ReacxLog "Imported profile from $($dlg.FileName)" "OK"
            } catch {
                Write-ReacxLog "Failed to import profile: $($_.Exception.Message)" "ERR"
            }
        }
    })

    $ctrl.BtnOpenBackups.Add_Click({ Initialize-ReacxDirectories; Start-Process explorer.exe $script:ReacxState.BackupDir })
    $ctrl.BtnOpenLogs.Add_Click({ Initialize-ReacxDirectories; Start-Process explorer.exe $script:ReacxState.LogDir })
    $ctrl.BtnRefreshHud.Add_Click({
        & $updateHud
        & $refreshTweakStatuses
        if (@("Win10", "Win11") -contains $osInfo.OsKey) { & $buildBloatChecklist }
        Write-ReacxLog "System HUD & live tweak state refreshed." "INFO"
    })
    $ctrl.BtnClearLog.Add_Click({ $ctrl.TxtLogConsole.Clear() })
    $ctrl.ChkDryRun.Add_Checked({ $script:ReacxState.DryRun = $true; Write-ReacxLog "Dry-Run mode enabled (no system changes will be written)." "DRYRUN" })
    $ctrl.ChkDryRun.Add_Unchecked({ $script:ReacxState.DryRun = $false; Write-ReacxLog "Dry-Run mode disabled (changes will apply live)." "INFO" })

    # --- DispatcherTimer: Streams Logs, ProgressBar & Completes Async Runspaces ---
    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(120)
    $timer.Add_Tick({
        $drained = New-Object System.Collections.ArrayList
        while ($script:ReacxState.LogQueue.Count -gt 0) {
            try {
                $item = $script:ReacxState.LogQueue.Dequeue()
                if ($item) { [void]$drained.Add([string]$item) }
            } catch { break }
        }
        if ($drained.Count -gt 0) {
            $text = ($drained.ToArray() -join "`r`n") + "`r`n"
            $window.Dispatcher.Invoke([Action]{
                $ctrl.TxtLogConsole.AppendText($text)
                $ctrl.TxtLogConsole.ScrollToEnd()
            })
        }

        if ($uiState.ActiveWorker) {
            $ctrl.PrgWorker.Value = [int]$script:ReacxState.ProgressPct
            $ctrl.TxtBusyIndicator.Text = [string]$script:ReacxState.ProgressText

            if ($uiState.ActiveWorker.Handle.IsCompleted) {
                $w = $uiState.ActiveWorker
                $uiState.ActiveWorker = $null
                try {
                    [void]$w.PowerShell.EndInvoke($w.Handle)
                    if ($w.PowerShell.Streams.Error.Count -gt 0) {
                        foreach ($err in $w.PowerShell.Streams.Error) {
                            Write-ReacxLog "Worker error: $err" "ERR"
                        }
                    }
                } catch {
                    Write-ReacxLog "Worker execution error: $($_.Exception.Message)" "ERR"
                } finally {
                    $w.PowerShell.Dispose()
                    $w.Runspace.Close()
                    $w.Runspace.Dispose()
                    & $setBusy $false "Ready"
                    if ($w.OnComplete) { & $w.OnComplete }
                }
            }
        }
    })
    $timer.Start()

    $window.Add_SourceInitialized({
        Enable-ReacxDarkTitleBar -Window $window -OsInfo $osInfo
    })

    $window.Add_Closed({
        $timer.Stop()
        if ($uiState.ActiveWorker) {
            try {
                $uiState.ActiveWorker.PowerShell.Stop()
                $uiState.ActiveWorker.PowerShell.Dispose()
                $uiState.ActiveWorker.Runspace.Dispose()
            } catch {}
        }
    })

    & $buildTweaksList
    & $buildAppsGrid
    if (@("Win10", "Win11") -contains $osInfo.OsKey) { & $buildBloatChecklist }
    & $updateHud
    Write-ReacxLog "Reacx v$($script:ReacxState.Version) initialized | $($osInfo.ProductName) ($($osInfo.OsKey) Build $($osInfo.Build)) | PS $($osInfo.PSVersion)" "OK"

    if ($OnWindowLoaded) {
        $window.Add_ContentRendered({
            & $OnWindowLoaded $window $ctrl
        })
    }

    [void]$window.ShowDialog()
}
# --- END MODULE: ui\GuiController.ps1 ---

    $script:ReacxState.DryRun = [bool]$DryRun
    $script:ReacxState.SkipElevation = [bool]$SkipElevation
    $script:ReacxState.SkipRestore = [bool]$SkipRestorePoint
    Initialize-ReacxDirectories
    $forward = @{}
    if ($Preset) { $forward["Preset"] = $Preset }; if ($Config) { $forward["Config"] = $Config }
    if ($Revert) { $forward["Revert"] = $true }; if ($NoGui) { $forward["NoGui"] = $true }
    if ($DryRun) { $forward["DryRun"] = $true }; if ($SkipElevation) { $forward["SkipElevation"] = $true }
    if ($SkipRestorePoint) { $forward["SkipRestorePoint"] = $true }
    if (-not (Invoke-ReacxSelfElevate -ScriptPath $EntryFilePath -BundledFunctionName "Invoke-ReacxBundledMain" -ForwardParams $forward)) { return }
    if (-not $NoGui -and [System.Threading.Thread]::CurrentThread.ApartmentState -ne [System.Threading.ApartmentState]::STA) {
        $psExe = "powershell.exe"; $fnBody = (Get-Item "function:Invoke-ReacxBundledMain").ScriptBlock.ToString()
        $tmpSta = Join-Path $env:TEMP ("Reacx-STA-" + ([guid]::NewGuid().ToString("N").Substring(0,8)) + ".ps1")
        $pp = New-Object System.Collections.ArrayList
        foreach ($k in $forward.Keys) { $v = $forward[$k]; if ($v -is [bool]) { if ($v) { [void]$pp.Add("-$k") } } elseif ("$v" -ne "") { [void]$pp.Add("-$k '$("$v".Replace("''","''''"))'") } }
        $sta = "try {`r`nfunction Invoke-ReacxBundledMain {`r`n$fnBody`r`n}`r`nInvoke-ReacxBundledMain $($pp.ToArray() -join ' ')`r`n} finally { if (`$PSCommandPath) { Remove-Item -LiteralPath `$PSCommandPath -Force -EA SilentlyContinue } }"
        Write-ReacxTextFile -Path $tmpSta -Content $sta -Utf8Bom $true
        Start-Process -FilePath $psExe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -STA -File `"$tmpSta`"" | Out-Null
        return
    }
    $appsJsonRaw = @'
{
  "categories": [
    { "id": "GamingLaunchers", "title": "Gaming Launchers & Clients" },
    { "id": "GamingTools", "title": "Gaming, Tuning & Hardware Tools" },
    { "id": "Runtimes", "title": "Runtimes & Essentials" },
    { "id": "CommsStreaming", "title": "Voice, Streaming & Media" },
    { "id": "Browsers", "title": "Web Browsers" },
    { "id": "Utilities", "title": "System Utilities" },
    { "id": "DevTools", "title": "Developer Tools" }
  ],
  "apps": [
    {
      "id": "steam",
      "name": "Steam",
      "wingetId": "Valve.Steam",
      "category": "GamingLaunchers",
      "description": "Valve PC gaming storefront and client"
    },
    {
      "id": "epic",
      "name": "Epic Games Launcher",
      "wingetId": "EpicGames.EpicGamesLauncher",
      "category": "GamingLaunchers",
      "description": "Epic Games storefront & Unreal launcher"
    },
    {
      "id": "ea_app",
      "name": "EA App",
      "wingetId": "ElectronicArts.EADesktop",
      "category": "GamingLaunchers",
      "description": "Electronic Arts desktop game client"
    },
    {
      "id": "ubisoft",
      "name": "Ubisoft Connect",
      "wingetId": "Ubisoft.Connect",
      "category": "GamingLaunchers",
      "description": "Ubisoft desktop game launcher"
    },
    {
      "id": "gog_galaxy",
      "name": "GOG GALAXY",
      "wingetId": "GOG.Galaxy",
      "category": "GamingLaunchers",
      "description": "DRM-free game library & cross-launcher client"
    },
    {
      "id": "playnite",
      "name": "Playnite",
      "wingetId": "Playnite.Playnite",
      "category": "GamingLaunchers",
      "description": "Lightweight open-source unified game launcher"
    },
    {
      "id": "prism_launcher",
      "name": "Prism Launcher",
      "wingetId": "PrismLauncher.PrismLauncher",
      "category": "GamingLaunchers",
      "description": "Clean open-source Minecraft launcher with mod support"
    },
    {
      "id": "modrinth",
      "name": "Modrinth App",
      "wingetId": "Modrinth.ModrinthApp",
      "category": "GamingLaunchers",
      "description": "Official Modrinth modded Minecraft launcher"
    },
    {
      "id": "afterburner",
      "name": "MSI Afterburner",
      "wingetId": "Guru3D.Afterburner",
      "category": "GamingTools",
      "description": "GPU overclocking, fan curves, and OSD tuning"
    },
    {
      "id": "rtss",
      "name": "RivaTuner Statistics Server (RTSS)",
      "wingetId": "Guru3D.RTSS",
      "category": "GamingTools",
      "description": "Ultra-low-latency framerate limiter & frametime OSD"
    },
    {
      "id": "capframex",
      "name": "CapFrameX",
      "wingetId": "CXWorld.CapFrameX",
      "category": "GamingTools",
      "description": "Frametime, 1% low & benchmark capture analyzer"
    },
    {
      "id": "hwinfo",
      "name": "HWiNFO",
      "wingetId": "REALiX.HWiNFO",
      "category": "GamingTools",
      "description": "Real-time CPU/GPU/VRM/RAM sensor & hardware monitor"
    },
    {
      "id": "cpuz",
      "name": "CPU-Z",
      "wingetId": "CPUID.CPU-Z",
      "category": "GamingTools",
      "description": "CPU, motherboard, and memory timings inspector"
    },
    {
      "id": "gpuz",
      "name": "GPU-Z",
      "wingetId": "TechPowerUp.GPU-Z",
      "category": "GamingTools",
      "description": "Graphics card specs, PCIe bus & VRAM sensor tool"
    },
    {
      "id": "ddu",
      "name": "Display Driver Uninstaller (DDU)",
      "wingetId": "Wagnardsoft.DisplayDriverUninstaller",
      "category": "GamingTools",
      "description": "Cleanly wipe NVIDIA/AMD/Intel GPU drivers in Safe Mode"
    },
    {
      "id": "fancontrol",
      "name": "FanControl",
      "wingetId": "Rem0o.FanControl",
      "category": "GamingTools",
      "description": "Lightweight customizable GPU/CPU/case fan curves"
    },
    {
      "id": "process_lasso",
      "name": "Process Lasso",
      "wingetId": "BitSum.ProcessLasso",
      "category": "GamingTools",
      "description": "CPU affinity, ProBalance & power profile automation"
    },
    {
      "id": "moonlight",
      "name": "Moonlight Game Streaming",
      "wingetId": "MoonlightGameStreamingProject.Moonlight",
      "category": "GamingTools",
      "description": "Low-latency Sunshine/GameStream client"
    },
    {
      "id": "vcredist_x64",
      "name": "Visual C++ 2015-2022 Redist (x64)",
      "wingetId": "Microsoft.VCRedist.2015+.x64",
      "category": "Runtimes",
      "description": "Required by nearly all modern PC games (64-bit)"
    },
    {
      "id": "vcredist_x86",
      "name": "Visual C++ 2015-2022 Redist (x86)",
      "wingetId": "Microsoft.VCRedist.2015+.x86",
      "category": "Runtimes",
      "description": "Required by 32-bit games, launchers & anti-cheats"
    },
    {
      "id": "directx",
      "name": "DirectX End-User Runtime",
      "wingetId": "Microsoft.DirectX",
      "category": "Runtimes",
      "description": "Legacy DX9/DX10/DX11 runtime libraries for older titles"
    },
    {
      "id": "dotnet_8",
      "name": ".NET Desktop Runtime 8.0",
      "wingetId": "Microsoft.DotNet.DesktopRuntime.8",
      "category": "Runtimes",
      "description": "Modern .NET runtime required by tools like FanControl"
    },
    {
      "id": "discord",
      "name": "Discord",
      "wingetId": "Discord.Discord",
      "category": "CommsStreaming",
      "description": "Voice, chat, and screen-sharing for gaming"
    },
    {
      "id": "obs",
      "name": "OBS Studio",
      "wingetId": "OBSProject.OBSStudio",
      "category": "CommsStreaming",
      "description": "Free open-source gameplay recording & streaming"
    },
    {
      "id": "spotify",
      "name": "Spotify",
      "wingetId": "Spotify.Spotify",
      "category": "CommsStreaming",
      "description": "Music streaming desktop client"
    },
    {
      "id": "vlc",
      "name": "VLC Media Player",
      "wingetId": "VideoLAN.VLC",
      "category": "CommsStreaming",
      "description": "Plays virtually any video or audio format"
    },
    {
      "id": "sharex",
      "name": "ShareX",
      "wingetId": "ShareX.ShareX",
      "category": "CommsStreaming",
      "description": "Fast screenshot, GIF capture & screen recording tool"
    },
    {
      "id": "brave",
      "name": "Brave Browser",
      "wingetId": "Brave.Brave",
      "category": "Browsers",
      "description": "Chromium browser with built-in ad & tracker blocking"
    },
    {
      "id": "firefox",
      "name": "Mozilla Firefox",
      "wingetId": "Mozilla.Firefox",
      "category": "Browsers",
      "description": "Privacy-focused open-source web browser"
    },
    {
      "id": "chrome",
      "name": "Google Chrome",
      "wingetId": "Google.Chrome",
      "category": "Browsers",
      "description": "Google web browser"
    },
    {
      "id": "7zip",
      "name": "7-Zip",
      "wingetId": "7zip.7zip",
      "category": "Utilities",
      "description": "Fast lightweight file archiver (.zip, .7z, .rar)"
    },
    {
      "id": "everything",
      "name": "Everything Search",
      "wingetId": "voidtools.Everything",
      "category": "Utilities",
      "description": "Instant NTFS file search across all drives"
    },
    {
      "id": "powertoys",
      "name": "Microsoft PowerToys",
      "wingetId": "Microsoft.PowerToys",
      "category": "Utilities",
      "description": "FancyZones, PowerToys Run, Color Picker & key remapping"
    },
    {
      "id": "crystaldiskinfo",
      "name": "CrystalDiskInfo",
      "wingetId": "CrystalDewWorld.CrystalDiskInfo",
      "category": "Utilities",
      "description": "NVMe/SSD/HDD SMART health & temperature monitor"
    },
    {
      "id": "autoruns",
      "name": "Sysinternals Autoruns",
      "wingetId": "Microsoft.Sysinternals.Autoruns",
      "category": "Utilities",
      "description": "Inspect and control every Windows startup entry"
    },
    {
      "id": "tailscale",
      "name": "Tailscale",
      "wingetId": "Tailscale.Tailscale",
      "category": "Utilities",
      "description": "Zero-config private WireGuard mesh VPN for LAN gaming"
    },
    {
      "id": "vscode",
      "name": "Visual Studio Code",
      "wingetId": "Microsoft.VisualStudioCode",
      "category": "DevTools",
      "description": "Lightweight extensible code editor"
    },
    {
      "id": "git",
      "name": "Git",
      "wingetId": "Git.Git",
      "category": "DevTools",
      "description": "Distributed version control CLI"
    },
    {
      "id": "windows_terminal",
      "name": "Windows Terminal",
      "wingetId": "Microsoft.WindowsTerminal",
      "category": "DevTools",
      "description": "Modern GPU-accelerated multi-tab Windows terminal"
    },
    {
      "id": "notepadpp",
      "name": "Notepad++",
      "wingetId": "Notepad++.Notepad++",
      "category": "DevTools",
      "description": "Fast native config & text editor"
    },
    {
      "id": "nodejs",
      "name": "Node.js (LTS)",
      "wingetId": "OpenJS.NodeJS.LTS",
      "category": "DevTools",
      "description": "JavaScript runtime for web/tooling development"
    }
  ]
}
'@
    $presetsJsonRaw = @'
{
  "tweakPresets": [
    {
      "id": "Gaming",
      "name": "Competitive Gaming",
      "description": "Low latency, max frame pacing, raw 1:1 mouse, MMCSS & zero background noise across your detected Windows version",
      "tweaks": [
        "perf_power_plan",
        "perf_visual_fx",
        "perf_startup_delay",
        "perf_sysmain",
        "perf_power_throttling",
        "perf_transparency_off",
        "priv_telemetry",
        "priv_win78_ceip",
        "priv_win78_gwx",
        "priv_consumer_features",
        "priv_advertising_id",
        "priv_activity_history",
        "priv_bing_search",
        "priv_copilot_recall",
        "priv_delivery_opt",
        "ui_file_ext",
        "ui_sticky_keys",
        "ui_menu_delay",
        "ui_end_task",
        "ui_dark_mode",
        "ui_lockscreen_tips",
        "game_mouse_raw",
        "game_keyboard_fast",
        "game_gamemode",
        "game_hags",
        "game_gamedvr_off",
        "game_mmcss",
        "game_win32_priority",
        "game_nvidia_telemetry",
        "net_nagle_off",
        "net_nic_power",
        "debloat_services_manual",
        "debloat_bg_apps",
        "debloat_edge_bg",
        "debloat_widgets_off",
        "debloat_cortana_off"
      ]
    },
    {
      "id": "Recommended",
      "name": "Standard Recommended",
      "description": "Balanced clean Windows setup: privacy, manual services, Game Mode & core QoL without touching mouse curve or Nagle",
      "tweaks": [
        "perf_startup_delay",
        "priv_telemetry",
        "priv_win78_ceip",
        "priv_win78_gwx",
        "priv_consumer_features",
        "priv_advertising_id",
        "priv_activity_history",
        "priv_bing_search",
        "priv_copilot_recall",
        "priv_delivery_opt",
        "ui_file_ext",
        "ui_sticky_keys",
        "ui_end_task",
        "ui_dark_mode",
        "game_gamemode",
        "game_hags",
        "game_gamedvr_off",
        "game_nvidia_telemetry",
        "debloat_services_manual",
        "debloat_bg_apps",
        "debloat_edge_bg",
        "debloat_widgets_off",
        "debloat_cortana_off"
      ]
    },
    {
      "id": "Minimal",
      "name": "Minimal / Safe",
      "description": "Strictly safe privacy, Explorer QoL, and accessibility popup fixes only",
      "tweaks": [
        "priv_telemetry",
        "priv_win78_ceip",
        "priv_consumer_features",
        "priv_advertising_id",
        "priv_bing_search",
        "ui_file_ext",
        "ui_sticky_keys",
        "debloat_edge_bg"
      ]
    }
  ],
  "appPresets": [
    {
      "id": "FreshGamingPC",
      "name": "Fresh Gaming PC",
      "apps": [
        "steam",
        "discord",
        "vcredist_x64",
        "vcredist_x86",
        "directx",
        "dotnet_8",
        "hwinfo",
        "rtss",
        "7zip",
        "brave"
      ]
    },
    {
      "id": "TunerBench",
      "name": "Overclock & Benchmark Kit",
      "apps": [
        "afterburner",
        "rtss",
        "capframex",
        "hwinfo",
        "cpuz",
        "gpuz",
        "ddu",
        "fancontrol",
        "crystaldiskinfo"
      ]
    },
    {
      "id": "StreamerCreator",
      "name": "Streamer Setup",
      "apps": [
        "steam",
        "discord",
        "obs",
        "sharex",
        "spotify",
        "vlc",
        "7zip",
        "vcredist_x64",
        "vcredist_x86"
      ]
    }
  ]
}
'@
    $featuresJsonRaw = @'
{
  "windowsFeatures": [
    {
      "id": "netfx3",
      "name": ".NET Framework 3.5 (includes 2.0 and 3.0)",
      "featureName": "NetFx3",
      "description": "Required by older PC games and legacy tools"
    },
    {
      "id": "wsl",
      "name": "Windows Subsystem for Linux (WSL)",
      "featureName": "Microsoft-Windows-Subsystem-Linux",
      "description": "Run Linux distributions natively on Windows"
    },
    {
      "id": "vm_platform",
      "name": "Virtual Machine Platform",
      "featureName": "VirtualMachinePlatform",
      "description": "Hypervisor platform required for WSL2 and Windows Sandbox"
    },
    {
      "id": "sandbox",
      "name": "Windows Sandbox",
      "featureName": "Containers-DisposableClientVM",
      "description": "Lightweight isolated desktop to safely test untrusted files"
    },
    {
      "id": "hyperv",
      "name": "Hyper-V Hypervisor",
      "featureName": "Microsoft-Hyper-V-All",
      "description": "Full Windows virtualization (note: may reduce gaming FPS if VBS is active)"
    },
    {
      "id": "telnet",
      "name": "Telnet Client",
      "featureName": "TelnetClient",
      "description": "Simple TCP port connectivity testing tool"
    }
  ],
  "dnsProviders": [
    {
      "id": "dhcp",
      "name": "Automatic (DHCP / ISP Default)",
      "primary": "",
      "secondary": ""
    },
    {
      "id": "cloudflare",
      "name": "Cloudflare (1.1.1.1 / 1.0.0.1)",
      "primary": "1.1.1.1",
      "secondary": "1.0.0.1"
    },
    {
      "id": "google",
      "name": "Google Public DNS (8.8.8.8 / 8.8.4.4)",
      "primary": "8.8.8.8",
      "secondary": "8.8.4.4"
    },
    {
      "id": "quad9",
      "name": "Quad9 Security (9.9.9.9 / 149.112.112.112)",
      "primary": "9.9.9.9",
      "secondary": "149.112.112.112"
    },
    {
      "id": "adguard",
      "name": "AdGuard Ad-Blocking DNS (94.140.14.14 / 94.140.15.15)",
      "primary": "94.140.14.14",
      "secondary": "94.140.15.15"
    }
  ],
  "legacyPanels": [
    { "id": "ncpa", "name": "Network Adapters (ncpa.cpl)", "command": "ncpa.cpl" },
    { "id": "mmsys", "name": "Sound Devices (mmsys.cpl)", "command": "mmsys.cpl" },
    { "id": "powercfg", "name": "Power Options (powercfg.cpl)", "command": "powercfg.cpl" },
    { "id": "sysdm", "name": "System Properties (sysdm.cpl)", "command": "sysdm.cpl" },
    { "id": "appwiz", "name": "Programs & Features (appwiz.cpl)", "command": "appwiz.cpl" },
    { "id": "devmgmt", "name": "Device Manager (devmgmt.msc)", "command": "devmgmt.msc" },
    { "id": "services", "name": "Windows Services (services.msc)", "command": "services.msc" },
    { "id": "resmon", "name": "Resource Monitor (resmon.exe)", "command": "resmon.exe" }
  ]
}
'@
    $xamlString = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Reacx Optimizer v2.0.0"
        Width="1260" Height="820"
        MinWidth="1000" MinHeight="660"
        WindowStartupLocation="CenterScreen"
        Background="#0B0E14"
        Foreground="#E5E7EB"
        FontFamily="Segoe UI">
    <Window.Resources>
        <Style TargetType="Button" x:Key="ReacxButton">
            <Setter Property="Background" Value="#1E293B"/>
            <Setter Property="Foreground" Value="#F3F4F6"/>
            <Setter Property="BorderBrush" Value="#334155"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="13,7"/>
            <Setter Property="FontSize" Value="12.5"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="border" Background="{TemplateBinding Background}"
                                BorderBrush="{TemplateBinding BorderBrush}"
                                BorderThickness="{TemplateBinding BorderThickness}"
                                CornerRadius="6" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="border" Property="Background" Value="#2A3750"/>
                                <Setter TargetName="border" Property="BorderBrush" Value="#22D3EE"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter TargetName="border" Property="Opacity" Value="0.45"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style TargetType="Button" x:Key="ReacxPrimaryButton" BasedOn="{StaticResource ReacxButton}">
            <Setter Property="Background" Value="#0891B2"/>
            <Setter Property="BorderBrush" Value="#22D3EE"/>
            <Setter Property="Foreground" Value="#FFFFFF"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="border" Background="{TemplateBinding Background}"
                                BorderBrush="{TemplateBinding BorderBrush}"
                                BorderThickness="{TemplateBinding BorderThickness}"
                                CornerRadius="6" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="border" Property="Background" Value="#06B6D4"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter TargetName="border" Property="Opacity" Value="0.45"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style TargetType="Button" x:Key="ReacxDangerButton" BasedOn="{StaticResource ReacxButton}">
            <Setter Property="Background" Value="#7F1D1D"/>
            <Setter Property="BorderBrush" Value="#EF4444"/>
            <Setter Property="Foreground" Value="#FEE2E2"/>
        </Style>

        <Style TargetType="Button" x:Key="SidebarNavButton">
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Foreground" Value="#94A3B8"/>
            <Setter Property="BorderThickness" Value="3,0,0,0"/>
            <Setter Property="BorderBrush" Value="Transparent"/>
            <Setter Property="Padding" Value="14,10"/>
            <Setter Property="Margin" Value="0,1"/>
            <Setter Property="FontSize" Value="13"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="HorizontalContentAlignment" Value="Left"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="border" Background="{TemplateBinding Background}"
                                BorderBrush="{TemplateBinding BorderBrush}"
                                BorderThickness="{TemplateBinding BorderThickness}"
                                CornerRadius="0,6,6,0" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Left" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter Property="Foreground" Value="#F3F4F6"/>
                                <Setter TargetName="border" Property="Background" Value="#171E2C"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style TargetType="TextBox" x:Key="ReacxSearchBox">
            <Setter Property="Background" Value="#121722"/>
            <Setter Property="Foreground" Value="#F3F4F6"/>
            <Setter Property="CaretBrush" Value="#22D3EE"/>
            <Setter Property="BorderBrush" Value="#263147"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="10,6"/>
            <Setter Property="FontSize" Value="12.5"/>
            <Setter Property="VerticalContentAlignment" Value="Center"/>
        </Style>

        <Style TargetType="CheckBox" x:Key="ReacxCheckBox">
            <Setter Property="Foreground" Value="#F3F4F6"/>
            <Setter Property="FontSize" Value="12.5"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="VerticalContentAlignment" Value="Center"/>
        </Style>
    </Window.Resources>

    <Grid>
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="165"/>
        </Grid.RowDefinitions>

        <!-- TOP HEADER -->
        <Border Grid.Row="0" Background="#121722" BorderBrush="#263147" BorderThickness="0,0,0,1" Padding="18,10">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>

                <StackPanel Grid.Column="0" Orientation="Horizontal" VerticalAlignment="Center">
                    <Border Background="#0891B2" CornerRadius="7" Width="34" Height="34" Margin="0,0,12,0">
                        <TextBlock Text="R" FontSize="19" FontWeight="Bold" Foreground="White"
                                   HorizontalAlignment="Center" VerticalAlignment="Center"/>
                    </Border>
                    <StackPanel VerticalAlignment="Center">
                        <StackPanel Orientation="Horizontal">
                            <TextBlock Text="REACX" FontSize="17.5" FontWeight="Bold" Foreground="#F8FAFC"/>
                            <TextBlock Text="OPTIMIZER" FontSize="17.5" FontWeight="Light" Foreground="#22D3EE" Margin="6,0,0,0"/>
                            <Border Background="#1E293B" BorderBrush="#334155" BorderThickness="1" CornerRadius="4" Padding="6,1" Margin="10,2,0,2" VerticalAlignment="Center">
                                <TextBlock x:Name="TxtVersion" Text="v2.0.0" FontSize="10.5" Foreground="#94A3B8" FontWeight="SemiBold"/>
                            </Border>
                        </StackPanel>
                        <TextBlock x:Name="TxtHeaderOsMeta" Text="OS: Detecting... | Build: ... | Arch: ... | PS: ..." FontSize="11.5" Foreground="#94A3B8"/>
                    </StackPanel>
                </StackPanel>

                <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Center">
                    <CheckBox x:Name="ChkDryRun" Content="Dry-Run Preview" Style="{StaticResource ReacxCheckBox}"
                              Margin="0,0,14,0" Foreground="#FBBF24" FontWeight="SemiBold"/>
                    <Border x:Name="BadgeAdmin" Background="#14532D" BorderBrush="#22C55E" BorderThickness="1" CornerRadius="5" Padding="9,4" Margin="0,0,10,0">
                        <TextBlock x:Name="TxtAdminBadge" Text="ADMIN" FontSize="11" FontWeight="Bold" Foreground="#DCFCE7"/>
                    </Border>
                    <Button x:Name="BtnRefreshHud" Content="Refresh State" Style="{StaticResource ReacxButton}" Padding="10,5"/>
                </StackPanel>
            </Grid>
        </Border>

        <!-- MAIN BODY: LEFT SIDEBAR + WORKSPACE -->
        <Grid Grid.Row="1">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="220"/>
                <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>

            <!-- LEFT SIDEBAR -->
            <Border Grid.Column="0" Background="#0F141F" BorderBrush="#263147" BorderThickness="0,0,1,0" Padding="8,12">
                <DockPanel LastChildFill="False">
                    <StackPanel DockPanel.Dock="Top">
                        <TextBlock Text="CATEGORIES" FontSize="10.5" FontWeight="Bold" Foreground="#64748B" Margin="14,0,0,8"/>
                        <Button x:Name="NavDashboard" Content="Dashboard / Presets" Style="{StaticResource SidebarNavButton}" Foreground="#22D3EE" BorderBrush="#22D3EE" Background="#171E2C"/>
                        <Button x:Name="NavPerformance" Content="Performance" Style="{StaticResource SidebarNavButton}"/>
                        <Button x:Name="NavPrivacy" Content="Privacy &amp; Telemetry" Style="{StaticResource SidebarNavButton}"/>
                        <Button x:Name="NavUI" Content="UI &amp; Explorer" Style="{StaticResource SidebarNavButton}"/>
                        <Button x:Name="NavGaming" Content="Gaming" Style="{StaticResource SidebarNavButton}"/>
                        <Button x:Name="NavNetwork" Content="Network" Style="{StaticResource SidebarNavButton}"/>
                        <Button x:Name="NavDebloat" Content="Debloat &amp; Services" Style="{StaticResource SidebarNavButton}"/>
                        <Button x:Name="NavMaintenance" Content="Maintenance &amp; Apps" Style="{StaticResource SidebarNavButton}"/>
                    </StackPanel>

                    <Border DockPanel.Dock="Bottom" Background="#121722" BorderBrush="#263147" BorderThickness="1" CornerRadius="7" Padding="11" Margin="6,0,6,2">
                        <StackPanel>
                            <TextBlock x:Name="TxtSelectedTweakCount" Text="0 tweaks selected" FontSize="12" FontWeight="Bold" Foreground="#22D3EE" Margin="0,0,0,6"/>
                            <CheckBox x:Name="ChkRestorePoint" Content="Restore point first" IsChecked="True" Style="{StaticResource ReacxCheckBox}" FontSize="11.5" Margin="0,0,0,8"/>
                            <Button x:Name="BtnApplyTweaks" Content="Apply Selected" Style="{StaticResource ReacxPrimaryButton}" Margin="0,0,0,6"/>
                            <Button x:Name="BtnRevertTweaks" Content="Revert Selected" Style="{StaticResource ReacxButton}"/>
                        </StackPanel>
                    </Border>
                </DockPanel>
            </Border>

            <!-- RIGHT WORKSPACE -->
            <Grid Grid.Column="1" Margin="16,12,16,8">
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="*"/>
                </Grid.RowDefinitions>

                <!-- TOP SEARCH & FILTER BAR -->
                <Border Grid.Row="0" Background="#121722" BorderBrush="#263147" BorderThickness="1" CornerRadius="8" Padding="10,8" Margin="0,0,0,10">
                    <Grid>
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <TextBox x:Name="TxtSearchTweaks" Grid.Column="0" Style="{StaticResource ReacxSearchBox}" ToolTip="Search tweaks by name, category, or description"/>
                        <CheckBox x:Name="ChkShowUnsupported" Grid.Column="1" Content="Show Unsupported OS Tweaks" Style="{StaticResource ReacxCheckBox}" Margin="12,0,12,0" VerticalAlignment="Center"/>
                        <Button x:Name="BtnRestartExplorerQuick" Grid.Column="2" Content="Restart Explorer" Style="{StaticResource ReacxButton}" Padding="11,5"/>
                    </Grid>
                </Border>

                <!-- VIEW 1: DASHBOARD / PRESETS -->
                <ScrollViewer x:Name="PanelDashboard" Grid.Row="1" VerticalScrollBarVisibility="Auto" Visibility="Visible">
                    <StackPanel>
                        <!-- Hardware & Gaming HUD -->
                        <Border Background="#121722" BorderBrush="#263147" BorderThickness="1" CornerRadius="8" Padding="14" Margin="0,0,0,12">
                            <StackPanel>
                                <TextBlock Text="System &amp; Gaming Telemetry" FontSize="14.5" FontWeight="Bold" Foreground="#22D3EE" Margin="0,0,0,10"/>
                                <WrapPanel Orientation="Horizontal">
                                    <Border Background="#171E2C" BorderBrush="#263147" BorderThickness="1" CornerRadius="5" Padding="10,6" Margin="0,0,8,8">
                                        <TextBlock x:Name="HudOs" Text="OS: Detecting..." FontSize="12" Foreground="#CBD5E1"/>
                                    </Border>
                                    <Border Background="#171E2C" BorderBrush="#263147" BorderThickness="1" CornerRadius="5" Padding="10,6" Margin="0,0,8,8">
                                        <TextBlock x:Name="HudCpu" Text="CPU: Detecting..." FontSize="12" Foreground="#CBD5E1"/>
                                    </Border>
                                    <Border Background="#171E2C" BorderBrush="#263147" BorderThickness="1" CornerRadius="5" Padding="10,6" Margin="0,0,8,8">
                                        <TextBlock x:Name="HudGpu" Text="GPU: Detecting..." FontSize="12" Foreground="#CBD5E1"/>
                                    </Border>
                                    <Border Background="#171E2C" BorderBrush="#263147" BorderThickness="1" CornerRadius="5" Padding="10,6" Margin="0,0,8,8">
                                        <TextBlock x:Name="HudRam" Text="RAM: ..." FontSize="12" Foreground="#CBD5E1"/>
                                    </Border>
                                    <Border Background="#171E2C" BorderBrush="#263147" BorderThickness="1" CornerRadius="5" Padding="10,6" Margin="0,0,8,8">
                                        <TextBlock x:Name="HudPower" Text="Power: ..." FontSize="12" Foreground="#22D3EE" FontWeight="SemiBold"/>
                                    </Border>
                                    <Border Background="#171E2C" BorderBrush="#263147" BorderThickness="1" CornerRadius="5" Padding="10,6" Margin="0,0,8,8">
                                        <TextBlock x:Name="HudGaming" Text="GameMode: ... | HAGS: ..." FontSize="12" Foreground="#A5B4FC"/>
                                    </Border>
                                    <Border Background="#171E2C" BorderBrush="#263147" BorderThickness="1" CornerRadius="5" Padding="10,6" Margin="0,0,8,8">
                                        <TextBlock x:Name="HudPing" Text="1.1.1.1 Ping: ..." FontSize="12" Foreground="#34D399"/>
                                    </Border>
                                    <Border Background="#171E2C" BorderBrush="#263147" BorderThickness="1" CornerRadius="5" Padding="10,6" Margin="0,0,0,8">
                                        <TextBlock x:Name="HudTweakCounts" Text="Catalog: ..." FontSize="12" Foreground="#FBBF24"/>
                                    </Border>
                                </WrapPanel>
                            </StackPanel>
                        </Border>

                        <!-- Presets Grid -->
                        <Border Background="#121722" BorderBrush="#263147" BorderThickness="1" CornerRadius="8" Padding="14" Margin="0,0,0,12">
                            <StackPanel>
                                <TextBlock Text="Quick Optimization Presets" FontSize="14.5" FontWeight="Bold" Foreground="#22D3EE" Margin="0,0,0,4"/>
                                <TextBlock Text="Selects supported tweaks for your OS automatically. Review any category before clicking Apply Selected." FontSize="12" Foreground="#94A3B8" Margin="0,0,0,12"/>
                                <UniformGrid Columns="3">
                                    <Border Background="#171E2C" BorderBrush="#22D3EE" BorderThickness="1" CornerRadius="7" Padding="12" Margin="0,0,8,0">
                                        <DockPanel>
                                            <Button x:Name="BtnPresetGaming" DockPanel.Dock="Bottom" Content="Select Gaming Preset" Style="{StaticResource ReacxPrimaryButton}" Margin="0,10,0,0"/>
                                            <StackPanel>
                                                <TextBlock Text="Gaming" FontSize="14" FontWeight="Bold" Foreground="#22D3EE"/>
                                                <TextBlock Text="Power plan, raw 1:1 mouse, MMCSS, Game Mode, HAGS, Nagle &amp; low-noise privacy across your OS." FontSize="11.5" Foreground="#CBD5E1" TextWrapping="Wrap" Margin="0,4,0,0"/>
                                            </StackPanel>
                                        </DockPanel>
                                    </Border>
                                    <Border Background="#171E2C" BorderBrush="#334155" BorderThickness="1" CornerRadius="7" Padding="12" Margin="4,0,4,0">
                                        <DockPanel>
                                            <Button x:Name="BtnPresetRecommended" DockPanel.Dock="Bottom" Content="Select Recommended" Style="{StaticResource ReacxButton}" Margin="0,10,0,0"/>
                                            <StackPanel>
                                                <TextBlock Text="Recommended" FontSize="14" FontWeight="Bold" Foreground="#F8FAFC"/>
                                                <TextBlock Text="Balanced privacy, manual background services, Explorer QoL &amp; Game Mode without altering mouse or TCP." FontSize="11.5" Foreground="#CBD5E1" TextWrapping="Wrap" Margin="0,4,0,0"/>
                                            </StackPanel>
                                        </DockPanel>
                                    </Border>
                                    <Border Background="#171E2C" BorderBrush="#334155" BorderThickness="1" CornerRadius="7" Padding="12" Margin="8,0,0,0">
                                        <DockPanel>
                                            <Button x:Name="BtnPresetMinimal" DockPanel.Dock="Bottom" Content="Select Minimal" Style="{StaticResource ReacxButton}" Margin="0,10,0,0"/>
                                            <StackPanel>
                                                <TextBlock Text="Minimal" FontSize="14" FontWeight="Bold" Foreground="#F8FAFC"/>
                                                <TextBlock Text="Strictly low-risk telemetry, file extensions, Sticky Keys fix &amp; Edge background mode only." FontSize="11.5" Foreground="#CBD5E1" TextWrapping="Wrap" Margin="0,4,0,0"/>
                                            </StackPanel>
                                        </DockPanel>
                                    </Border>
                                </UniformGrid>
                                <StackPanel Orientation="Horizontal" Margin="0,12,0,0">
                                    <Button x:Name="BtnPresetClearTweaks" Content="Clear Selection" Style="{StaticResource ReacxButton}" Margin="0,0,8,0"/>
                                    <Button x:Name="BtnCreateRestoreNow" Content="Create System Restore Point" Style="{StaticResource ReacxButton}" Margin="0,0,8,0"/>
                                    <Button x:Name="BtnExportProfile" Content="Export Config (.json)" Style="{StaticResource ReacxButton}" Margin="0,0,8,0"/>
                                    <Button x:Name="BtnImportProfile" Content="Import Config (.json)" Style="{StaticResource ReacxButton}"/>
                                </StackPanel>
                            </StackPanel>
                        </Border>

                        <!-- Host & Backups Card -->
                        <Border Background="#121722" BorderBrush="#263147" BorderThickness="1" CornerRadius="8" Padding="14">
                            <StackPanel>
                                <TextBlock Text="Web Launch &amp; Safety Backups" FontSize="14" FontWeight="Bold" Foreground="#F3F4F6" Margin="0,0,0,6"/>
                                <TextBlock x:Name="TxtDataPaths" Text="Backups &amp; Logs: %LOCALAPPDATA%\Reacx" FontSize="11.5" Foreground="#94A3B8" Margin="0,0,0,8"/>
                                <StackPanel Orientation="Horizontal">
                                    <Button x:Name="BtnOpenBackups" Content="Open Registry Backups" Style="{StaticResource ReacxButton}" Margin="0,0,8,0"/>
                                    <Button x:Name="BtnOpenLogs" Content="Open Logs" Style="{StaticResource ReacxButton}" Margin="0,0,12,0"/>
                                    <TextBox IsReadOnly="True" Background="#090C11" Foreground="#34D399" BorderBrush="#334155" BorderThickness="1"
                                             FontFamily="Consolas" FontSize="12" Padding="8,5" Text="irm https://yourdomain.com | iex" VerticalContentAlignment="Center"/>
                                </StackPanel>
                            </StackPanel>
                        </Border>
                    </StackPanel>
                </ScrollViewer>

                <!-- VIEW 2: DYNAMIC TWEAKS LIST (+ OPTIONAL DEBLOAT CHECKLIST) -->
                <Grid x:Name="PanelTweaksView" Grid.Row="1" Visibility="Collapsed">
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                        <RowDefinition Height="Auto"/>
                    </Grid.RowDefinitions>
                    <TextBlock x:Name="TxtCategoryHeading" Grid.Row="0" Text="Category" FontSize="15" FontWeight="Bold" Foreground="#22D3EE" Margin="2,0,0,8"/>
                    <Border Grid.Row="1" Background="#121722" BorderBrush="#263147" BorderThickness="1" CornerRadius="8" Padding="6">
                        <ScrollViewer VerticalScrollBarVisibility="Auto">
                            <StackPanel x:Name="PnlTweaksList" Margin="6"/>
                        </ScrollViewer>
                    </Border>

                    <!-- Safe AppX Bloatware Checklist (Shown in Debloat & Services on Win10/11) -->
                    <Border x:Name="PnlAppxChecklistContainer" Grid.Row="2" Background="#121722" BorderBrush="#263147" BorderThickness="1" CornerRadius="8" Padding="12" Margin="0,10,0,0" Visibility="Collapsed">
                        <StackPanel>
                            <DockPanel Margin="0,0,0,8">
                                <StackPanel DockPanel.Dock="Left">
                                    <TextBlock Text="Safe AppX Bloatware Removal Checklist (Win10 / Win11)" FontSize="13.5" FontWeight="Bold" Foreground="#22D3EE"/>
                                    <TextBlock Text="Excludes Microsoft Store, Terminal, Calculator, Photos &amp; Xbox core dependencies." FontSize="11.5" Foreground="#94A3B8"/>
                                </StackPanel>
                                <Button x:Name="BtnRemoveSelectedBloat" DockPanel.Dock="Right" Content="Remove Checked Bloatware" Style="{StaticResource ReacxDangerButton}" Padding="12,6"/>
                            </DockPanel>
                            <ScrollViewer MaxHeight="145" VerticalScrollBarVisibility="Auto">
                                <WrapPanel x:Name="PnlAppxChecklist"/>
                            </ScrollViewer>
                        </StackPanel>
                    </Border>
                </Grid>

                <!-- VIEW 3: MAINTENANCE, REPAIR, DNS, WINGET & UPDATES -->
                <ScrollViewer x:Name="PanelMaintenance" Grid.Row="1" VerticalScrollBarVisibility="Auto" Visibility="Collapsed">
                    <StackPanel>
                        <Grid Margin="0,0,0,12">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="*"/>
                            </Grid.ColumnDefinitions>

                            <!-- System Maintenance -->
                            <Border Grid.Column="0" Background="#121722" BorderBrush="#263147" BorderThickness="1" CornerRadius="8" Padding="14" Margin="0,0,6,0">
                                <StackPanel>
                                    <TextBlock Text="System Maintenance &amp; Repair" FontSize="14.5" FontWeight="Bold" Foreground="#22D3EE" Margin="0,0,0,8"/>
                                    <CheckBox x:Name="ChkCleanPrefetch" Content="Include Windows Prefetch" IsChecked="True" Style="{StaticResource ReacxCheckBox}" Margin="0,0,0,4"/>
                                    <CheckBox x:Name="ChkCleanWuCache" Content="Include WU Download Cache" IsChecked="False" Style="{StaticResource ReacxCheckBox}" Margin="0,0,0,8"/>
                                    <Button x:Name="BtnCleanCaches" Content="Clean Temp / Prefetch / Shader Caches" Style="{StaticResource ReacxPrimaryButton}" Margin="0,0,0,7"/>
                                    <Button x:Name="BtnSfcScan" Content="Run SFC Scan (sfc /scannow)" Style="{StaticResource ReacxButton}" Margin="0,0,0,7"/>
                                    <Button x:Name="BtnDismRepair" Content="Run DISM RestoreHealth (Win8+)" Style="{StaticResource ReacxButton}" Margin="0,0,0,7"/>
                                    <Button x:Name="BtnNetworkReset" Content="Flush DNS + Reset Winsock / TCP" Style="{StaticResource ReacxButton}" Margin="0,0,0,7"/>
                                    <Button x:Name="BtnRestartExplorerCfg" Content="Restart Windows Explorer" Style="{StaticResource ReacxButton}"/>
                                </StackPanel>
                            </Border>

                            <!-- DNS & Updates -->
                            <Border Grid.Column="1" Background="#121722" BorderBrush="#263147" BorderThickness="1" CornerRadius="8" Padding="14" Margin="3,0,3,0">
                                <StackPanel>
                                    <TextBlock Text="DNS Switcher (Win7-11)" FontSize="14.5" FontWeight="Bold" Foreground="#22D3EE" Margin="0,0,0,8"/>
                                    <StackPanel x:Name="PnlDnsButtons" Margin="0,0,0,12"/>
                                    <TextBlock Text="Windows Update Policies" FontSize="14.5" FontWeight="Bold" Foreground="#22D3EE" Margin="0,0,0,8"/>
                                    <Button x:Name="BtnWuSecurity" Content="Security Only (Defer Feature/Quality)" Style="{StaticResource ReacxButton}" Margin="0,0,0,6"/>
                                    <Button x:Name="BtnWuPause7" Content="Pause Updates 7 Days" Style="{StaticResource ReacxButton}" Margin="0,0,0,6"/>
                                    <Button x:Name="BtnWuDefault" Content="Restore Default WU Policy" Style="{StaticResource ReacxButton}" Margin="0,0,0,6"/>
                                    <Button x:Name="BtnWuClearCache" Content="Clear WU Download Cache" Style="{StaticResource ReacxButton}"/>
                                </StackPanel>
                            </Border>

                            <!-- Features & Legacy Panels -->
                            <Border Grid.Column="2" Background="#121722" BorderBrush="#263147" BorderThickness="1" CornerRadius="8" Padding="14" Margin="6,0,0,0">
                                <StackPanel>
                                    <TextBlock Text="Windows Optional Features" FontSize="14.5" FontWeight="Bold" Foreground="#22D3EE" Margin="0,0,0,8"/>
                                    <StackPanel x:Name="PnlFeatureButtons" Margin="0,0,0,12"/>
                                    <TextBlock Text="Legacy Control Panels" FontSize="14.5" FontWeight="Bold" Foreground="#22D3EE" Margin="0,0,0,8"/>
                                    <StackPanel x:Name="PnlLegacyButtons"/>
                                </StackPanel>
                            </Border>
                        </Grid>

                        <!-- Winget App Installer (Win10/11 Gated) -->
                        <Border Background="#121722" BorderBrush="#263147" BorderThickness="1" CornerRadius="8" Padding="14">
                            <StackPanel>
                                <DockPanel Margin="0,0,0,8">
                                    <StackPanel DockPanel.Dock="Left">
                                        <TextBlock Text="Winget App Installer &amp; Upgrades (Win10 / Win11)" FontSize="14.5" FontWeight="Bold" Foreground="#22D3EE"/>
                                        <TextBlock x:Name="TxtWingetGateNotice" Text="Select apps or bundles to install/upgrade silently via winget." FontSize="11.5" Foreground="#94A3B8"/>
                                    </StackPanel>
                                    <StackPanel Orientation="Horizontal" DockPanel.Dock="Right">
                                        <Button x:Name="BtnAppPresetGaming" Content="Fresh Gaming PC" Style="{StaticResource ReacxButton}" Margin="0,0,6,0" Padding="10,5"/>
                                        <Button x:Name="BtnAppPresetTuner" Content="Bench Kit" Style="{StaticResource ReacxButton}" Margin="0,0,6,0" Padding="10,5"/>
                                        <Button x:Name="BtnAppPresetStreamer" Content="Streamer" Style="{StaticResource ReacxButton}" Margin="0,0,6,0" Padding="10,5"/>
                                        <Button x:Name="BtnAppPresetClear" Content="Clear" Style="{StaticResource ReacxButton}" Padding="10,5"/>
                                    </StackPanel>
                                </DockPanel>

                                <Grid Margin="0,0,0,8">
                                    <Grid.ColumnDefinitions>
                                        <ColumnDefinition Width="*"/>
                                        <ColumnDefinition Width="Auto"/>
                                    </Grid.ColumnDefinitions>
                                    <TextBox x:Name="TxtSearchApps" Grid.Column="0" Style="{StaticResource ReacxSearchBox}"/>
                                    <Button x:Name="BtnScanInstalledApps" Grid.Column="1" Content="Scan Installed" Style="{StaticResource ReacxButton}" Margin="8,0,0,0"/>
                                </Grid>

                                <ScrollViewer MaxHeight="240" VerticalScrollBarVisibility="Auto" Margin="0,0,0,10">
                                    <WrapPanel x:Name="PnlAppsGrid"/>
                                </ScrollViewer>

                                <DockPanel LastChildFill="False">
                                    <StackPanel Orientation="Horizontal" DockPanel.Dock="Left">
                                        <Button x:Name="BtnInstallApps" Content="Install Selected" Style="{StaticResource ReacxPrimaryButton}" Margin="0,0,8,0"/>
                                        <Button x:Name="BtnUpgradeAllApps" Content="winget upgrade --all" Style="{StaticResource ReacxButton}" Margin="0,0,8,0"/>
                                        <Button x:Name="BtnUninstallApps" Content="Uninstall Selected" Style="{StaticResource ReacxDangerButton}"/>
                                    </StackPanel>
                                    <TextBlock x:Name="TxtSelectedAppCount" DockPanel.Dock="Right" Text="0 apps selected" Foreground="#94A3B8" VerticalAlignment="Center"/>
                                </DockPanel>
                            </StackPanel>
                        </Border>
                    </StackPanel>
                </ScrollViewer>
            </Grid>
        </Grid>

        <!-- BOTTOM LIVE CONSOLE & PROGRESS BAR -->
        <Border Grid.Row="2" Background="#0F141F" BorderBrush="#263147" BorderThickness="0,1,0,0" Padding="14,8">
            <Grid>
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="*"/>
                </Grid.RowDefinitions>
                <Grid Grid.Row="0" Margin="0,0,0,5">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="Auto"/>
                        <ColumnDefinition Width="220"/>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="Auto"/>
                    </Grid.ColumnDefinitions>
                    <TextBlock Grid.Column="0" Text="ACTIVITY LOG" FontSize="11" FontWeight="Bold" Foreground="#94A3B8" VerticalAlignment="Center" Margin="0,0,12,0"/>
                    <ProgressBar x:Name="PrgWorker" Grid.Column="1" Height="10" Minimum="0" Maximum="100" Value="0" Background="#171E2C" Foreground="#22D3EE" BorderBrush="#334155" VerticalAlignment="Center"/>
                    <TextBlock x:Name="TxtBusyIndicator" Grid.Column="2" Text="Ready" FontSize="11.5" FontWeight="SemiBold" Foreground="#34D399" VerticalAlignment="Center" Margin="12,0,0,0"/>
                    <Button x:Name="BtnClearLog" Grid.Column="3" Content="Clear Log" Style="{StaticResource ReacxButton}" Padding="9,2" FontSize="11"/>
                </Grid>
                <TextBox x:Name="TxtLogConsole" Grid.Row="1"
                         Background="#090C11" Foreground="#CBD5E1" BorderBrush="#1E293B" BorderThickness="1"
                         FontFamily="Consolas" FontSize="11.5" IsReadOnly="True"
                         TextWrapping="Wrap" VerticalScrollBarVisibility="Auto" AcceptsReturn="True"/>
            </Grid>
        </Border>
    </Grid>
</Window>
'@
    $appsCatalog = ConvertFrom-ReacxJson -JsonText $appsJsonRaw
    $presetsCatalog = ConvertFrom-ReacxJson -JsonText $presetsJsonRaw
    $featuresCatalog = ConvertFrom-ReacxJson -JsonText $featuresJsonRaw
    $tweaksCatalog = Get-ReacxTweakCatalog
    if ($NoGui -or $Preset -or $Config) {
        $action = if ($Revert) { "Revert" } else { "Apply" }
        if ($Preset) {
            $p = $presetsCatalog.tweakPresets | Where-Object { $_.id -eq $Preset -or $_.name -eq $Preset } | Select-Object -First 1
            if ($p) { Invoke-ReacxBatchTweaks -TweakIds @($p.tweaks) -TweaksCatalog $tweaksCatalog -Action $action -CreateRestorePoint:(-not $SkipRestorePoint) | Out-Null }
        }
        if ($NoGui) { return }
    }
    Start-ReacxGui -XamlString $xamlString -AppsCatalog $appsCatalog -TweaksCatalog $tweaksCatalog -PresetsCatalog $presetsCatalog -FeaturesCatalog $featuresCatalog
}
Invoke-ReacxBundledMain @PSBoundParameters -EntryFilePath $MyInvocation.MyCommand.Path