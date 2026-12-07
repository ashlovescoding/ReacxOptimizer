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
