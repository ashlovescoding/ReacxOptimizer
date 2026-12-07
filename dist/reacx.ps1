# Reacx - Windows PC Optimizer, Gaming Tweaker & App Installer (Win7 - Win11 / PS 2.0 - 5.1+)
# Standalone, single-file PowerShell WPF GUI tweaker & EXE payload featuring:
#   - Embedded custom Reacx brand logo & rounded R mark (New-ReacxLogoImage)
#   - Borderless dark sidebar UI with NVIDIA & AMD GPU tweaks, Winget + Chocolatey App Installs,
#     Debloat & Startup manager, Config & Repairs, and Windows Update controls
#   - Windows 7, 8, 8.1, 10, and 11 compatibility with automatic OS gating & command fallbacks
#   - Declarative, reversible tweaks with Check / Apply / Revert scriptblocks and background Runspaces
# Usage (Win10/11): irm https://ashlovescoding.github.io/ReacxOptimizer/reacx.ps1 | iex
# Usage (Win7):   irm https://ashlovescoding.github.io/ReacxOptimizer/reacx-win7.ps1 | iex
[CmdletBinding()]
param(
    [string]$Preset,
    [string]$Config,
    [switch]$Revert,
    [switch]$NoGui,
    [switch]$DryRun,
    [switch]$SkipElevation,
    [switch]$SkipRestorePoint,
    [switch]$Win7Edition
)

$ErrorActionPreference = "Stop"

# ==============================================================================
# SECTION 1: STATE, OS DETECTION & PS 2.0 - 5.1+ COMPATIBILITY HELPERS
# ==============================================================================

$rawEditionToken = "Standard"
$resolvedEdition = if ($Win7Edition) { "Win7" } elseif ($rawEditionToken -eq "Standard" -or $rawEditionToken -eq "Win7") { $rawEditionToken } else { "Win7" }

if (-not $script:ReacxState) {
    $dataRoot   = Join-Path $env:LOCALAPPDATA "Reacx"
    $backupRoot = Join-Path $dataRoot "backups"
    $logRoot    = Join-Path $dataRoot "logs"
    $script:ReacxState = [hashtable]::Synchronized(@{
        Version       = "2.0.0"
        Edition       = $resolvedEdition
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
        ProgressPct   = 0
        ProgressText  = "Ready"
        OsInfo        = $null
        SuppressHost  = $false
    })
}
$script:ReacxState.Edition = $resolvedEdition

function Initialize-ReacxDirs {
    foreach ($d in @($script:ReacxState.DataDir, $script:ReacxState.BackupDir, $script:ReacxState.LogDir)) {
        if ($d -and -not (Test-Path -LiteralPath $d)) {
            New-Item -ItemType Directory -Path $d -Force | Out-Null
        }
    }
}

function Read-ReacxTextFile {
    param([Parameter(Mandatory = $true)][string]$Path)
    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

function Write-ReacxTextFile {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$Content, [bool]$Utf8Bom = $false)
    $enc = New-Object System.Text.UTF8Encoding($Utf8Bom)
    [System.IO.File]::WriteAllText($Path, $Content, $enc)
}

function Convert-ReacxDictToPSObject {
    param($InputObj)
    if ($null -eq $InputObj) { return $null }
    if ($InputObj -is [System.Collections.IDictionary]) {
        $psObj = New-Object PSObject
        foreach ($key in $InputObj.Keys) {
            Add-Member -InputObject $psObj -MemberType NoteProperty -Name ([string]$key) -Value (Convert-ReacxDictToPSObject $InputObj[$key])
        }
        return $psObj
    }
    if ($InputObj -is [System.Collections.IEnumerable] -and -not ($InputObj -is [string])) {
        $list = New-Object System.Collections.ArrayList
        foreach ($item in $InputObj) { [void]$list.Add((Convert-ReacxDictToPSObject $item)) }
        return ,$list.ToArray()
    }
    return $InputObj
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
        foreach ($p in $InputObj.PSObject.Properties) { $ht[$p.Name] = Convert-ReacxPSObjectToGraph $p.Value }
        return $ht
    }
    if ($InputObj -is [System.Collections.IEnumerable] -and -not ($InputObj -is [string])) {
        $arr = New-Object System.Collections.ArrayList
        foreach ($item in $InputObj) { [void]$arr.Add((Convert-ReacxPSObjectToGraph $item)) }
        return ,$arr.ToArray()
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
    return (Convert-ReacxDictToPSObject ($ser.DeserializeObject($JsonText)))
}

function ConvertTo-ReacxJson {
    param($InputObject, [int]$Depth = 6)
    if (Get-Command ConvertTo-Json -ErrorAction SilentlyContinue) {
        return ($InputObject | ConvertTo-Json -Depth $Depth)
    }
    Add-Type -AssemblyName System.Web.Extensions
    $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $ser.MaxJsonLength = [int]::MaxValue
    return $ser.Serialize((Convert-ReacxPSObjectToGraph $InputObject))
}

function Get-ReacxWmiObject {
    param([Parameter(Mandatory = $true)][string]$ClassName, [string]$Filter = "", [string]$Namespace = "")
    if (Get-Command Get-WmiObject -ErrorAction SilentlyContinue) {
        try {
            $p = @{ Class = $ClassName; ErrorAction = "SilentlyContinue" }
            if ($Filter) { $p["Filter"] = $Filter }
            if ($Namespace) { $p["Namespace"] = $Namespace }
            return Get-WmiObject @p
        } catch {}
    }
    if (Get-Command Get-CimInstance -ErrorAction SilentlyContinue) {
        try {
            $p = @{ ClassName = $ClassName; ErrorAction = "SilentlyContinue" }
            if ($Filter) { $p["Filter"] = $Filter }
            if ($Namespace) { $p["Namespace"] = $Namespace }
            return Get-CimInstance @p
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
                    $b = 0
                    if ([int]::TryParse([string]$cv.CurrentBuildNumber, [ref]$b)) { $build = $b }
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

    $wmiOs = Get-ReacxWmiObject -ClassName "Win32_OperatingSystem" | Select-Object -First 1
    if ($wmiOs) {
        if ($wmiOs.Caption) {
            $productName = ($wmiOs.Caption -replace 'Microsoft ', '').Trim()
        }
        if ($wmiOs.Version -and $wmiOs.Version -match '^(\d+)\.(\d+)\.(\d+)') {
            $major = [int]$Matches[1]; $minor = [int]$Matches[2]; $build = [int]$Matches[3]
        }
    }

    $osKey = "Win10"
    if ($major -eq 6 -and $minor -eq 1) {
        $osKey = "Win7"
    } elseif ($major -eq 6 -and $minor -eq 2) {
        $osKey = "Win8"
    } elseif ($major -eq 6 -and $minor -eq 3) {
        $osKey = "Win81"
    } elseif ($major -ge 10) {
        if ($build -ge 22000) {
            $osKey = "Win11"
            if ($productName -match 'Windows 10') { $productName = $productName -replace 'Windows 10', 'Windows 11' }
        } else {
            $osKey = "Win10"
        }
    }

    $arch = if ([IntPtr]::Size -eq 8) { "x64 (64-bit)" } else { "x86 (32-bit)" }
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
    }
    if ($script:ReacxState) { $script:ReacxState.OsInfo = $info }
    return $info
}

function Test-ReacxAdmin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $pr = New-Object Security.Principal.WindowsPrincipal($id)
        return $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function Write-ReacxLog {
    param([Parameter(Mandatory = $true)][string]$Message, [string]$Level = "INFO")
    if (@("INFO", "OK", "WARN", "ERR", "DRYRUN") -notcontains $Level) { $Level = "INFO" }
    $line = "[$(Get-Date -Format 'HH:mm:ss')] [$Level] $Message"

    if ($script:ReacxState -and $script:ReacxState.LogQueue) {
        $script:ReacxState.LogQueue.Enqueue($line)
    }
    try {
        if ($script:ReacxState -and $script:ReacxState.LogFile) {
            $p = Split-Path -Parent $script:ReacxState.LogFile
            if ($p -and -not (Test-Path -LiteralPath $p)) { New-Item -ItemType Directory -Path $p -Force | Out-Null }
            [System.IO.File]::AppendAllText($script:ReacxState.LogFile, ($line + "`r`n"), [System.Text.Encoding]::UTF8)
        }
    } catch {}
    if (-not $script:ReacxState.SuppressHost) {
        $c = switch ($Level) { "OK" { "Green" } "WARN" { "Yellow" } "ERR" { "Red" } "DRYRUN" { "Magenta" } default { "Gray" } }
        Write-Host $line -ForegroundColor $c
    }
}

function New-ReacxTempEntryFile {
    $tmpPath = Join-Path $env:TEMP ("Reacx-Entry-" + [guid]::NewGuid().ToString("N").Substring(0, 8) + ".ps1")
    $prelude = Get-ReacxWorkerPrelude
    $xamlB64 = [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($script:ReacxXaml))
    $drFlag = if ($script:ReacxState.DryRun) { "`$true" } else { "`$false" }
    $srFlag = if ($script:ReacxState.SkipRestore) { "`$true" } else { "`$false" }
    $seFlag = if ($script:ReacxState.SkipElevation) { "`$true" } else { "`$false" }
    $edVal  = if ($script:ReacxState.Edition -eq "Standard") { "Standard" } else { "Win7" }
    $runner = @"
try {
    `$ErrorActionPreference = "Stop"
    `$dataRoot = Join-Path `$env:LOCALAPPDATA "Reacx"
    `$backupRoot = Join-Path `$dataRoot "backups"
    `$logRoot = Join-Path `$dataRoot "logs"
    `$script:ReacxState = [hashtable]::Synchronized(@{
        Version = "2.0.0"; Edition = "$edVal"; DryRun = $drFlag; SkipElevation = $seFlag; SkipRestore = $srFlag; IsAdmin = `$false
        DataDir = `$dataRoot; BackupDir = `$backupRoot; LogDir = `$logRoot
        LogFile = (Join-Path `$logRoot ("reacx-" + (Get-Date -Format "yyyyMMdd-HHmmss") + ".log"))
        BackupFile = (Join-Path `$backupRoot ("reg-backup-" + (Get-Date -Format "yyyyMMdd-HHmmss") + ".json"))
        LogQueue = [System.Collections.Queue]::Synchronized((New-Object System.Collections.Queue))
        BackupEntries = (New-Object System.Collections.ArrayList)
        ProgressPct = 0; ProgressText = "Ready"; OsInfo = `$null; SuppressHost = `$false
    })
$prelude
    `$script:ReacxXaml = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String("$xamlB64"))
    Initialize-ReacxDirs
    `$script:ReacxState.IsAdmin = Test-ReacxAdmin
    Start-ReacxGui
} finally {
    $selfScript = $MyInvocation.MyCommand.Path
    if ($selfScript -and (Test-Path -LiteralPath $selfScript)) {
        Remove-Item -LiteralPath $selfScript -Force -ErrorAction SilentlyContinue
    }
}
"@
    [System.IO.File]::WriteAllText($tmpPath, $runner, (New-Object System.Text.UTF8Encoding($false)))
    return $tmpPath
}

function Invoke-ReacxSelfElevate {
    param([string]$ScriptPath = "", [hashtable]$ForwardParams = @{})

    if (Test-ReacxAdmin) {
        $script:ReacxState.IsAdmin = $true
        return $true
    }
    if ($script:ReacxState.SkipElevation) {
        $script:ReacxState.IsAdmin = $false
        Write-ReacxLog "Running without Admin privileges (-SkipElevation). System-wide tweaks will fail or dry-run." "WARN"
        return $true
    }

    Write-ReacxLog "Requesting Administrator UAC elevation..." "INFO"
    $psExe = $null
    try { $psExe = (Get-Process -Id $PID -ErrorAction SilentlyContinue).Path } catch {}
    if (-not $psExe) { $psExe = "powershell.exe" }

    $argParts = New-Object System.Collections.ArrayList
    [void]$argParts.Add("-NoProfile"); [void]$argParts.Add("-ExecutionPolicy"); [void]$argParts.Add("Bypass"); [void]$argParts.Add("-STA")

    $launchPath = if ($ScriptPath -and (Test-Path -LiteralPath $ScriptPath)) { $ScriptPath } else { New-ReacxTempEntryFile }
    [void]$argParts.Add("-File"); [void]$argParts.Add('"' + $launchPath + '"')
    if ($ScriptPath -and (Test-Path -LiteralPath $ScriptPath)) {
        foreach ($k in $ForwardParams.Keys) {
            $v = $ForwardParams[$k]
            if ($v -is [switch] -or $v -is [bool]) { if ($v) { [void]$argParts.Add("-$k") } }
            elseif ($null -ne $v -and "$v" -ne "") { [void]$argParts.Add("-$k"); [void]$argParts.Add('"' + "$v".Replace('"', '\"') + '"') }
        }
    }
    try {
        Start-Process -FilePath $psExe -ArgumentList ($argParts.ToArray() -join " ") -Verb RunAs | Out-Null
        return $false
    } catch {
        if ((-not $ScriptPath) -and $launchPath -and (Test-Path -LiteralPath $launchPath)) {
            Remove-Item -LiteralPath $launchPath -Force -ErrorAction SilentlyContinue
        }
        Write-ReacxLog "Elevation cancelled or failed: $($_.Exception.Message)" "ERR"
        return $false
    }
}

# ==============================================================================
# SECTION 2: EMBEDDED REACX BRAND LOGO LOADER (WPF Icon, UI Image & PNG Export)
# ==============================================================================

function New-ReacxLogoImage {
    param(
        [ValidateSet("AppLogo", "Mark")][string]$Variant = "AppLogo",
        [int]$Size = 0,
        [string]$SavePath = ""
    )

    Add-Type -AssemblyName PresentationCore -ErrorAction Stop

    $appB64  = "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"
    $markB64 = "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"
    $b64 = if ($Variant -eq "Mark") { $markB64 } else { $appB64 }
    [byte[]]$rawBytes = $null

    if ($b64 -notmatch '^__REACX_') {
        $rawBytes = [System.Convert]::FromBase64String($b64)
    } else {
        $selfDir = $null
        try { if ($MyInvocation.ScriptName) { $selfDir = Split-Path -Parent $MyInvocation.ScriptName } } catch {}
        if ($selfDir) {
            $repoDir = Split-Path -Parent $selfDir
            $fname = if ($Variant -eq "Mark") { "reacx-mark-96.png" } else { "reacx-logo-256.png" }
            $p = Join-Path (Join-Path $repoDir "assets") $fname
            if (Test-Path -LiteralPath $p) { $rawBytes = [System.IO.File]::ReadAllBytes($p) }
        }
    }

    if (-not $rawBytes -or $rawBytes.Length -lt 64) { return $null }

    if ($SavePath) {
        $dir = Split-Path -Parent $SavePath
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        [System.IO.File]::WriteAllBytes($SavePath, $rawBytes)
    }

    $ms = New-Object System.IO.MemoryStream($rawBytes, 0, $rawBytes.Length, $false)
    $wpfImg = New-Object System.Windows.Media.Imaging.BitmapImage
    $wpfImg.BeginInit()
    $wpfImg.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
    if ($Size -gt 0) { $wpfImg.DecodePixelWidth = $Size }
    $wpfImg.StreamSource = $ms
    $wpfImg.EndInit()
    $wpfImg.Freeze()
    $ms.Dispose()

    return $wpfImg
}

# ==============================================================================
# SECTION 3: REGISTRY, SERVICE, SCHTASKS & SYSTEM HELPER FUNCTIONS
# ==============================================================================

function Save-ReacxRegistryBackup {
    param([string]$Path, [string]$Name)
    try {
        Initialize-ReacxDirs
        $exists = $false; $oldVal = $null; $oldType = $null
        if (Test-Path -LiteralPath $Path) {
            $item = Get-Item -LiteralPath $Path -ErrorAction SilentlyContinue
            if ($item) {
                if ($Name -eq "(Default)") {
                    $dv = $item.GetValue("")
                    if ($null -ne $dv) { $exists = $true; $oldVal = "$dv"; $oldType = "String" }
                } else {
                    $prop = Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction SilentlyContinue
                    if ($null -ne $prop) {
                        $exists = $true
                        $raw = $prop.$Name
                        $oldVal = if ($raw -is [byte[]]) { [Convert]::ToBase64String($raw) } else { $raw }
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
            value     = $oldVal
            type      = $oldType
        }
        [void]$script:ReacxState.BackupEntries.Add($entry)
        Write-ReacxTextFile -Path $script:ReacxState.BackupFile -Content (ConvertTo-ReacxJson -InputObject $script:ReacxState.BackupEntries -Depth 5)
    } catch {}
}

function Convert-ReacxToInt32Bits {
    param($RawValue)
    if ($null -eq $RawValue) { return $null }
    if ($RawValue -is [int32]) { return $RawValue }
    if ($RawValue -is [uint32]) { return [System.BitConverter]::ToInt32([System.BitConverter]::GetBytes([uint32]$RawValue), 0) }
    [int64]$n = [int64]$RawValue
    if ($n -gt [int32]::MaxValue -and $n -le 4294967295) {
        return [System.BitConverter]::ToInt32([System.BitConverter]::GetBytes([uint32]$n), 0)
    }
    return [int32]$n
}

function Set-ReacxRegValue {
    param([string]$Path, [string]$Name, [string]$Type, $Value)
    if ($script:ReacxState.DryRun) {
        Write-ReacxLog "Would set [$Path] $Name ($Type) = $Value" "DRYRUN"
        return $true
    }
    Save-ReacxRegistryBackup -Path $Path -Name $Name
    if (-not (Test-Path -LiteralPath $Path)) { New-Item -Path $Path -Force -ErrorAction Stop | Out-Null }
    if ($Name -eq "(Default)") {
        Set-Item -LiteralPath $Path -Value ([string]$Value) -ErrorAction Stop
        return $true
    }
    $val = $Value
    if ($Type -eq "DWord") { $val = Convert-ReacxToInt32Bits $Value }
    elseif ($Type -eq "QWord") { $val = [int64]$Value }
    elseif ($Type -eq "String" -or $Type -eq "ExpandString") { $val = [string]$Value }
    New-ItemProperty -LiteralPath $Path -Name $Name -Value $val -PropertyType $Type -Force -ErrorAction Stop | Out-Null
    return $true
}

function Remove-ReacxRegValue {
    param([string]$Path, [string]$Name)
    if ($script:ReacxState.DryRun) {
        Write-ReacxLog "Would remove [$Path] $Name" "DRYRUN"
        return $true
    }
    if (-not (Test-Path -LiteralPath $Path)) { return $true }
    Save-ReacxRegistryBackup -Path $Path -Name $Name
    if ($Name -eq "(Default)") {
        Remove-ItemProperty -LiteralPath $Path -Name "(Default)" -ErrorAction SilentlyContinue
        return $true
    }
    $prop = Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction SilentlyContinue
    if ($null -ne $prop) { Remove-ItemProperty -LiteralPath $Path -Name $Name -Force -ErrorAction Stop }
    return $true
}

function Test-ReacxRegValue {
    param([string]$Path, [string]$Name, $ExpectedValue, [string]$Type = "DWord")
    if (-not (Test-Path -LiteralPath $Path)) { return ($ExpectedValue -eq "__DELETE__") }
    $item = Get-Item -LiteralPath $Path -ErrorAction SilentlyContinue
    if (-not $item) { return $false }
    if ($Name -eq "(Default)") {
        $cur = $item.GetValue("")
        if ($ExpectedValue -eq "__DELETE__") { return ($null -eq $cur) }
        return ("$cur" -eq "$ExpectedValue")
    }
    $prop = Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction SilentlyContinue
    if ($null -eq $prop) { return ($ExpectedValue -eq "__DELETE__") }
    if ($ExpectedValue -eq "__DELETE__") { return $false }
    $actual = $prop.$Name
    if ($Type -eq "DWord") {
        if ($null -eq $actual) { return $false }
        return ((Convert-ReacxToInt32Bits $actual) -eq (Convert-ReacxToInt32Bits $ExpectedValue))
    }
    if ($Type -eq "QWord") { return ([int64]$actual -eq [int64]$ExpectedValue) }
    return ("$actual" -eq "$ExpectedValue")
}

function Set-ReacxServiceStartup {
    param([string]$Name, [string]$StartupType)
    $svc = Get-Service -Name $Name -ErrorAction SilentlyContinue
    if (-not $svc) { return $true }
    if ($script:ReacxState.DryRun) {
        Write-ReacxLog "Would set service '$Name' -> $StartupType" "DRYRUN"
        return $true
    }
    try { Set-Service -Name $Name -StartupType $StartupType -ErrorAction Stop }
    catch {
        $scMode = switch ($StartupType) { "Automatic" { "auto" } "Manual" { "demand" } "Disabled" { "disabled" } default { "demand" } }
        & sc.exe config $Name start= $scMode | Out-Null
    }
    if ($StartupType -eq "Disabled" -and $svc.Status -eq "Running") {
        Stop-Service -Name $Name -Force -ErrorAction SilentlyContinue
    }
    return $true
}

function Test-ReacxServiceStartup {
    param([string]$Name, [string]$ExpectedStartupType)
    $regPath = "HKLM:\SYSTEM\CurrentControlSet\Services\$Name"
    if (-not (Test-Path -LiteralPath $regPath)) { return $true }
    $sp = Get-ItemProperty -LiteralPath $regPath -Name "Start" -ErrorAction SilentlyContinue
    if ($null -eq $sp) { return $false }
    $code = switch ($ExpectedStartupType) { "Automatic" { 2 } "Manual" { 3 } "Disabled" { 4 } default { 3 } }
    return ([int]$sp.Start -eq $code)
}

# Universal schtasks.exe scheduled task control (Win7 - Win11, immune to NativeCommandError under EAP=Stop)
function Invoke-ReacxSchtasks {
    param([string]$Arguments)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = "schtasks.exe"
    $psi.Arguments = $Arguments
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $proc = [System.Diagnostics.Process]::Start($psi)
    $stdout = $proc.StandardOutput.ReadToEnd()
    [void]$proc.StandardError.ReadToEnd()
    $proc.WaitForExit()
    return (New-Object PSObject -Property @{ ExitCode = $proc.ExitCode; Output = $stdout })
}

function Set-ReacxScheduledTask {
    param([string]$FullTaskName, [string]$Action)
    $q = Invoke-ReacxSchtasks -Arguments ('/Query /TN "' + $FullTaskName + '"')
    if ($q.ExitCode -ne 0) { return $true }
    if ($script:ReacxState.DryRun) {
        Write-ReacxLog "Would $Action scheduled task '$FullTaskName'" "DRYRUN"
        return $true
    }
    $flag = if ($Action -eq "Disable") { "/DISABLE" } else { "/ENABLE" }
    [void](Invoke-ReacxSchtasks -Arguments ('/Change /TN "' + $FullTaskName + '" ' + $flag))
    return $true
}

function Test-ReacxScheduledTaskDisabled {
    param([string]$FullTaskName)
    $q = Invoke-ReacxSchtasks -Arguments ('/Query /TN "' + $FullTaskName + '" /FO CSV /NH')
    if ($q.ExitCode -ne 0) { return $true }
    return ($q.Output -match 'Disabled')
}

# Cross-OS DNS Switcher (Win8+ NetTCPIP / Win7 netsh + WMI)
function Set-ReacxDns {
    param([string]$Primary, [string]$Secondary, [string]$Label = "Custom")
    $os = Get-ReacxOsInfo
    if ($os.OsKey -ne "Win7" -and (Get-Command Set-DnsClientServerAddress -ErrorAction SilentlyContinue)) {
        $nics = Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq "Up" }
        if (-not $nics) { $nics = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq "Up" } }
        foreach ($nic in $nics) {
            if ($script:ReacxState.DryRun) {
                Write-ReacxLog "Would set DNS ($Label) on '$($nic.Name)'" "DRYRUN"
                continue
            }
            if (-not $Primary) {
                Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ResetServerAddresses -ErrorAction Stop
                Write-ReacxLog "Reset DNS to DHCP on '$($nic.Name)'." "OK"
            } else {
                $addrs = @($Primary); if ($Secondary) { $addrs += $Secondary }
                Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ServerAddresses $addrs -ErrorAction Stop
                Write-ReacxLog "Set DNS (${Label}: $($addrs -join ', ')) on '$($nic.Name)'." "OK"
            }
        }
    } else {
        $nics = @(Get-ReacxWmiObject -ClassName "Win32_NetworkAdapter" -Filter "NetEnabled = TRUE")
        foreach ($nic in $nics) {
            $cn = $nic.NetConnectionID
            if (-not $cn) { continue }
            if ($script:ReacxState.DryRun) {
                Write-ReacxLog "Would set DNS ($Label) on '$cn' (netsh)" "DRYRUN"
                continue
            }
            if (-not $Primary) {
                & netsh.exe interface ip set dns name="$cn" source=dhcp | Out-Null
                Write-ReacxLog "Reset DNS to DHCP on '$cn' (netsh)." "OK"
            } else {
                & netsh.exe interface ip set dns name="$cn" source=static address=$Primary register=primary | Out-Null
                if ($Secondary) { & netsh.exe interface ip add dns name="$cn" address=$Secondary index=2 | Out-Null }
                Write-ReacxLog "Set DNS (${Label}: $Primary) on '$cn' (netsh)." "OK"
            }
        }
    }
    if (-not $script:ReacxState.DryRun) { & ipconfig.exe /flushdns | Out-Null }
}

# Cross-OS Active NIC GUIDs (for Nagle)
function Get-ReacxActiveNicPaths {
    $paths = New-Object System.Collections.ArrayList
    $cfgs = Get-ReacxWmiObject -ClassName "Win32_NetworkAdapterConfiguration" -Filter "IPEnabled = TRUE"
    foreach ($c in $cfgs) {
        if ($c.SettingID) {
            $p = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$($c.SettingID)"
            if (Test-Path -LiteralPath $p) { [void]$paths.Add($p) }
        }
    }
    return ,$paths.ToArray()
}

# Cross-OS Power Plan (Ultimate Win10/11, High Performance Win7/8/8.1)
function Enable-ReacxPerformancePowerPlan {
    $os = Get-ReacxOsInfo
    $useUlt = (@("Win10", "Win11") -contains $os.OsKey)
    if ($script:ReacxState.DryRun) {
        Write-ReacxLog ("Would activate " + $(if ($useUlt) { "Ultimate Performance" } else { "High Performance" }) + " power plan.") "DRYRUN"
        return
    }
    $list = & powercfg.exe /list 2>$null
    $guid = $null
    foreach ($line in $list) {
        if ($line -match '([0-9a-fA-F-]{36}).*\(Reacx (Ultimate|High Performance)\)') { $guid = $Matches[1]; break }
    }
    if (-not $guid) {
        $dup = ""
        if ($useUlt) { $dup = & powercfg.exe /duplicatescheme e9a42b02-d5df-448d-aa00-03f14749eb61 2>&1 | Out-String }
        if (-not $useUlt -or $LASTEXITCODE -ne 0 -or $dup -notmatch '([0-9a-fA-F-]{36})') {
            $dup = & powercfg.exe /duplicatescheme 8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c 2>&1 | Out-String
        }
        if ($dup -match '([0-9a-fA-F-]{36})') {
            $guid = $Matches[1]
            $label = if ($useUlt) { "Reacx Ultimate" } else { "Reacx High Performance" }
            & powercfg.exe /changename $guid $label "Performance plan created by Reacx" | Out-Null
        }
    }
    if ($guid) {
        & powercfg.exe /setactive $guid | Out-Null
        & powercfg.exe /setacvalueindex $guid 54533251-82be-4824-96c1-47b60b740d00 893dee8e-2bef-41e0-89c6-b55d0929964c 100 2>$null
        & powercfg.exe /setacvalueindex $guid 54533251-82be-4824-96c1-47b60b740d00 bc5038f7-23e0-4960-96da-33abaf5935ec 100 2>$null
        & powercfg.exe /setacvalueindex $guid 54533251-82be-4824-96c1-47b60b740d00 0cc5b647-c1df-4637-891a-dec35c318583 100 2>$null
        & powercfg.exe /setactive $guid | Out-Null
        Write-ReacxLog "Activated custom performance power plan ($guid)." "OK"
    } else {
        & powercfg.exe /setactive 8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c 2>$null
        Write-ReacxLog "Activated High Performance power plan." "OK"
    }
}

function Disable-ReacxPerformancePowerPlan {
    if ($script:ReacxState.DryRun) { Write-ReacxLog "Would switch back to Balanced power plan." "DRYRUN"; return }
    & powercfg.exe /setactive 381b4222-f694-41f0-9685-ff5bb260df2e 2>$null
    Write-ReacxLog "Restored Windows Balanced power plan." "OK"
}

function Test-ReacxPerformancePowerPlan {
    $act = & powercfg.exe /getactivescheme 2>$null
    return ($act -match 'Reacx (Ultimate|High Performance)|Ultimate Performance|High performance')
}

# Raw Mouse Curve (Win7 - Win11)
function Enable-ReacxRawMouse {
    Set-ReacxRegValue -Path "HKCU:\Control Panel\Mouse" -Name "MouseSpeed" -Type "String" -Value "0" | Out-Null
    Set-ReacxRegValue -Path "HKCU:\Control Panel\Mouse" -Name "MouseThreshold1" -Type "String" -Value "0" | Out-Null
    Set-ReacxRegValue -Path "HKCU:\Control Panel\Mouse" -Name "MouseThreshold2" -Type "String" -Value "0" | Out-Null
    Set-ReacxRegValue -Path "HKCU:\Control Panel\Mouse" -Name "MouseSensitivity" -Type "String" -Value "10" | Out-Null
    [byte[]]$flatX = 0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00, 0xC0,0xCC,0x0C,0x00,0x00,0x00,0x00,0x00, 0x80,0x99,0x19,0x00,0x00,0x00,0x00,0x00, 0x40,0x66,0x26,0x00,0x00,0x00,0x00,0x00, 0x00,0x33,0x33,0x00,0x00,0x00,0x00,0x00
    [byte[]]$flatY = 0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00, 0x00,0x00,0x38,0x00,0x00,0x00,0x00,0x00, 0x00,0x00,0x70,0x00,0x00,0x00,0x00,0x00, 0x00,0x00,0xA8,0x00,0x00,0x00,0x00,0x00, 0x00,0x00,0xE0,0x00,0x00,0x00,0x00,0x00
    if (-not $script:ReacxState.DryRun) {
        Save-ReacxRegistryBackup -Path "HKCU:\Control Panel\Mouse" -Name "SmoothMouseXCurve"
        Save-ReacxRegistryBackup -Path "HKCU:\Control Panel\Mouse" -Name "SmoothMouseYCurve"
        Set-ItemProperty -LiteralPath "HKCU:\Control Panel\Mouse" -Name "SmoothMouseXCurve" -Value $flatX -Type Binary -ErrorAction Stop
        Set-ItemProperty -LiteralPath "HKCU:\Control Panel\Mouse" -Name "SmoothMouseYCurve" -Value $flatY -Type Binary -ErrorAction Stop
    }
}

function Disable-ReacxRawMouse {
    Set-ReacxRegValue -Path "HKCU:\Control Panel\Mouse" -Name "MouseSpeed" -Type "String" -Value "1" | Out-Null
    Set-ReacxRegValue -Path "HKCU:\Control Panel\Mouse" -Name "MouseThreshold1" -Type "String" -Value "6" | Out-Null
    Set-ReacxRegValue -Path "HKCU:\Control Panel\Mouse" -Name "MouseThreshold2" -Type "String" -Value "10" | Out-Null
}

# Maintenance & Updates Actions
function New-ReacxRestorePoint {
    param([string]$Description = "Reacx Pre-Tweak Backup")
    if ($script:ReacxState.DryRun) { Write-ReacxLog "Would create System Restore Point: '$Description'" "DRYRUN"; return $true }
    if (-not (Test-ReacxAdmin)) { Write-ReacxLog "Restore Point requires Administrator privileges." "WARN"; return $false }
    try {
        Write-ReacxLog "Creating System Restore Point '$Description'..." "INFO"
        try { Enable-ComputerRestore -Drive $env:SystemDrive -ErrorAction SilentlyContinue } catch {}
        $sr = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore"
        if (Test-Path -LiteralPath $sr) {
            if (-not (Get-ItemProperty -LiteralPath $sr -Name "SystemRestorePointCreationFrequency" -ErrorAction SilentlyContinue)) {
                New-ItemProperty -LiteralPath $sr -Name "SystemRestorePointCreationFrequency" -Value 0 -PropertyType DWord -Force -ErrorAction SilentlyContinue | Out-Null
            }
        }
        Checkpoint-Computer -Description $Description -RestorePointType "MODIFY_SETTINGS" -ErrorAction Stop
        Write-ReacxLog "System Restore Point created." "OK"
        return $true
    } catch {
        Write-ReacxLog "Restore Point warning: $($_.Exception.Message)" "WARN"
        return $false
    }
}

function Invoke-ReacxCleanup {
    $targets = @(
        @{ Label = "User Temp"; Path = $env:TEMP },
        @{ Label = "Windows Temp"; Path = (Join-Path $env:SystemRoot "Temp") },
        @{ Label = "Windows Prefetch"; Path = (Join-Path $env:SystemRoot "Prefetch") },
        @{ Label = "DirectX Shader Cache"; Path = (Join-Path $env:LOCALAPPDATA "D3DSCache") },
        @{ Label = "Windows Update Download Cache"; Path = (Join-Path $env:SystemRoot "SoftwareDistribution\Download") }
    )
    [int64]$freed = 0
    $i = 0
    foreach ($t in $targets) {
        $i++
        $script:ReacxState.ProgressPct = [int](($i / $targets.Count) * 100)
        $script:ReacxState.ProgressText = "Cleaning $($t.Label)..."
        if (-not (Test-Path -LiteralPath $t.Path)) { continue }
        if ($script:ReacxState.DryRun) { Write-ReacxLog "Would clean $($t.Label): $($t.Path)" "DRYRUN"; continue }
        Write-ReacxLog "Cleaning $($t.Label)..." "INFO"
        foreach ($item in (Get-ChildItem -LiteralPath $t.Path -Force -ErrorAction SilentlyContinue)) {
            try {
                if ($item.PSIsContainer) {
                    $s = (Get-ChildItem -LiteralPath $item.FullName -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { -not $_.PSIsContainer } | Measure-Object -Property Length -Sum).Sum
                    Remove-Item -LiteralPath $item.FullName -Recurse -Force -ErrorAction Stop
                    if ($s) { $freed += [int64]$s }
                } else {
                    $sz = [int64]$item.Length
                    Remove-Item -LiteralPath $item.FullName -Force -ErrorAction Stop
                    $freed += $sz
                }
            } catch {}
        }
    }
    $mb = [math]::Round($freed / 1MB, 1)
    $script:ReacxState.ProgressPct = 100; $script:ReacxState.ProgressText = "Ready"
    Write-ReacxLog "Cleanup finished (~$mb MB freed)." "OK"
}

function Invoke-ReacxSfc {
    if ($script:ReacxState.DryRun) { Write-ReacxLog "Would run sfc /scannow" "DRYRUN"; return }
    $script:ReacxState.ProgressPct = 35; $script:ReacxState.ProgressText = "Running sfc /scannow..."
    Write-ReacxLog "Running sfc /scannow..." "INFO"
    & sfc.exe /scannow 2>&1 | ForEach-Object { $c = ("$_" -replace "`0", "").Trim(); if ($c) { Write-ReacxLog $c "INFO" } }
    $script:ReacxState.ProgressPct = 100; $script:ReacxState.ProgressText = "Ready"
    Write-ReacxLog "SFC scan finished." "OK"
}

function Invoke-ReacxDism {
    $os = Get-ReacxOsInfo
    if ($os.OsKey -eq "Win7") { Write-ReacxLog "DISM /RestoreHealth requires Windows 8 or newer." "WARN"; return }
    if ($script:ReacxState.DryRun) { Write-ReacxLog "Would run DISM /Online /Cleanup-Image /RestoreHealth" "DRYRUN"; return }
    $script:ReacxState.ProgressPct = 35; $script:ReacxState.ProgressText = "Running DISM..."
    Write-ReacxLog "Running DISM /Online /Cleanup-Image /RestoreHealth..." "INFO"
    & dism.exe /Online /Cleanup-Image /RestoreHealth 2>&1 | ForEach-Object { $l = "$_".Trim(); if ($l) { Write-ReacxLog $l "INFO" } }
    $script:ReacxState.ProgressPct = 100; $script:ReacxState.ProgressText = "Ready"
    Write-ReacxLog "DISM RestoreHealth finished." "OK"
}

function Invoke-ReacxNetworkReset {
    if ($script:ReacxState.DryRun) { Write-ReacxLog "Would run ipconfig /flushdns, netsh winsock reset, netsh int ip reset" "DRYRUN"; return }
    & ipconfig.exe /flushdns | Out-Null
    & netsh.exe winsock reset | Out-Null
    & netsh.exe int ip reset | Out-Null
    Write-ReacxLog "Flushed DNS & reset Winsock/TCP-IP stack." "OK"
}

function Restart-ReacxExplorer {
    if ($script:ReacxState.DryRun) { Write-ReacxLog "Would restart explorer.exe" "DRYRUN"; return }
    Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 500
    Start-Process explorer.exe
    Write-ReacxLog "Restarted Windows Explorer." "OK"
}

function Set-ReacxUpdatePolicy {
    param([string]$Mode)
    $wu = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate"
    $au = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU"
    switch ($Mode) {
        "Default" {
            Remove-ReacxRegValue -Path $au -Name "AUOptions" | Out-Null
            Remove-ReacxRegValue -Path $au -Name "NoAutoRebootWithLoggedOnUsers" | Out-Null
            Remove-ReacxRegValue -Path $wu -Name "DeferFeatureUpdates" | Out-Null
            Remove-ReacxRegValue -Path $wu -Name "DeferFeatureUpdatesPeriodInDays" | Out-Null
            Remove-ReacxRegValue -Path $wu -Name "DeferQualityUpdates" | Out-Null
            Remove-ReacxRegValue -Path $wu -Name "DeferQualityUpdatesPeriodInDays" | Out-Null
            Remove-ReacxRegValue -Path $wu -Name "ExcludeWUDriversInQualityUpdate" | Out-Null
            Write-ReacxLog "Windows Update policy restored to Default." "OK"
        }
        "Security" {
            Set-ReacxRegValue -Path $au -Name "AUOptions" -Type "DWord" -Value 2 | Out-Null
            Set-ReacxRegValue -Path $au -Name "NoAutoRebootWithLoggedOnUsers" -Type "DWord" -Value 1 | Out-Null
            Set-ReacxRegValue -Path $wu -Name "DeferFeatureUpdates" -Type "DWord" -Value 1 | Out-Null
            Set-ReacxRegValue -Path $wu -Name "DeferFeatureUpdatesPeriodInDays" -Type "DWord" -Value 365 | Out-Null
            Set-ReacxRegValue -Path $wu -Name "DeferQualityUpdates" -Type "DWord" -Value 1 | Out-Null
            Set-ReacxRegValue -Path $wu -Name "DeferQualityUpdatesPeriodInDays" -Type "DWord" -Value 4 | Out-Null
            Set-ReacxRegValue -Path $wu -Name "ExcludeWUDriversInQualityUpdate" -Type "DWord" -Value 1 | Out-Null
            Write-ReacxLog "Applied Security WU policy: Notify before download, no auto-reboot, feature +365d, quality +4d, exclude drivers." "OK"
        }
        "NoAutoReboot" {
            Set-ReacxRegValue -Path $au -Name "NoAutoRebootWithLoggedOnUsers" -Type "DWord" -Value 1 | Out-Null
            Write-ReacxLog "Disabled automatic Windows Update restarts while a user is signed in." "OK"
        }
    }
}

function Test-ReacxWingetExists {
    $os = Get-ReacxOsInfo
    if (@("Win10", "Win11") -notcontains $os.OsKey) { return $false }
    if (Get-Command winget.exe -ErrorAction SilentlyContinue) { return $true }
    return (Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA "Microsoft\WindowsApps\winget.exe"))
}

function Invoke-ReacxWingetUpgradeAll {
    if (-not (Test-ReacxWingetExists)) { Write-ReacxLog "winget.exe is not available on this OS." "WARN"; return }
    if ($script:ReacxState.DryRun) { Write-ReacxLog "Would run: winget upgrade --all --silent" "DRYRUN"; return }
    $script:ReacxState.ProgressPct = 30; $script:ReacxState.ProgressText = "Running winget upgrade --all..."
    Write-ReacxLog "Upgrading all packages via Winget..." "INFO"
    & winget.exe upgrade --all --silent --accept-package-agreements --accept-source-agreements --disable-interactivity 2>&1 | ForEach-Object {
        $s = "$_".Trim()
        if ($s -and $s.Length -gt 3 -and $s -notmatch '^[-\\|/]+$') { Write-ReacxLog $s "INFO" }
    }
    $script:ReacxState.ProgressPct = 100; $script:ReacxState.ProgressText = "Ready"
    Write-ReacxLog "Winget upgrade completed." "OK"
}

function Invoke-ReacxWingetInstall {
    param([Parameter(Mandatory = $true)][string]$PackageId, [string]$DisplayName = "")
    if (-not $DisplayName) { $DisplayName = $PackageId }
    if (-not (Test-ReacxWingetExists)) {
        Write-ReacxLog "Cannot install ${DisplayName}: winget.exe requires Windows 10 or 11." "WARN"
        return
    }
    if ($script:ReacxState.DryRun) {
        Write-ReacxLog "Would run: winget install --id $PackageId --exact --silent" "DRYRUN"
        return
    }
    $script:ReacxState.ProgressPct = 35; $script:ReacxState.ProgressText = "Installing $DisplayName..."
    Write-ReacxLog "Installing $DisplayName [$PackageId] via Winget..." "INFO"
    $out = & winget.exe install --id $PackageId --exact --silent --accept-package-agreements --accept-source-agreements --disable-interactivity 2>&1 | Out-String
    if ($LASTEXITCODE -eq 0 -or ($out -match 'already installed|No available upgrade found')) {
        $script:ReacxState.ProgressPct = 100; $script:ReacxState.ProgressText = "$DisplayName ready"
        Write-ReacxLog "Installed / verified: $DisplayName" "OK"
    } else {
        $script:ReacxState.ProgressPct = 100; $script:ReacxState.ProgressText = "Failed: $DisplayName"
        Write-ReacxLog "Winget install failed for $DisplayName (exit $LASTEXITCODE)." "WARN"
    }
}

# --- Chocolatey & Multi-Manager Batch App Installer Helpers ---
function Test-ReacxChocoExists {
    if (Get-Command choco.exe -ErrorAction SilentlyContinue) { return $true }
    $pd = if ($env:ProgramData) { $env:ProgramData } else { "C:\ProgramData" }
    $chocoBin = Join-Path $pd "chocolatey\bin"
    $chocoExe = Join-Path $chocoBin "choco.exe"
    if (Test-Path -LiteralPath $chocoExe) {
        if ($env:PATH -notlike "*$chocoBin*") { $env:PATH = "$chocoBin;$env:PATH" }
        return $true
    }
    return $false
}

function Install-ReacxChocolatey {
    if (Test-ReacxChocoExists) { Write-ReacxLog "Chocolatey is already installed." "OK"; return $true }
    if ($script:ReacxState.DryRun) {
        $script:ReacxState.ProgressPct = 100; $script:ReacxState.ProgressText = "DryRun: Chocolatey"
        Write-ReacxLog "Would install Chocolatey via community.chocolatey.org/install.ps1" "DRYRUN"
        return $true
    }
    if (-not (Test-ReacxAdmin)) {
        Write-ReacxLog "Installing Chocolatey requires running Reacx as Administrator." "WARN"
        return $false
    }
    $script:ReacxState.ProgressPct = 25; $script:ReacxState.ProgressText = "Installing Chocolatey package manager..."
    Write-ReacxLog "Bootstrapping Chocolatey (Win7-Win11 compatible)..." "INFO"
    try {
        try { [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor 3072 } catch {}
        $wc = New-Object System.Net.WebClient
        $installScript = $wc.DownloadString("https://community.chocolatey.org/install.ps1")
        $wc.Dispose()
        Set-ExecutionPolicy Bypass -Scope Process -Force -ErrorAction SilentlyContinue
        Invoke-Expression $installScript
        [void](Test-ReacxChocoExists)
        if (Test-ReacxChocoExists) {
            $script:ReacxState.ProgressPct = 100; $script:ReacxState.ProgressText = "Chocolatey ready"
            Write-ReacxLog "Chocolatey installed successfully." "OK"
            return $true
        }
    } catch {
        Write-ReacxLog "Chocolatey web install error: $($_.Exception.Message)" "WARN"
    }
    if (Test-ReacxWingetExists) {
        Write-ReacxLog "Trying Chocolatey fallback install via Winget..." "INFO"
        Invoke-ReacxWingetInstall -PackageId "Chocolatey.Chocolatey" -DisplayName "Chocolatey"
        if (Test-ReacxChocoExists) { return $true }
    }
    return $false
}

function Invoke-ReacxChocoUpgradeAll {
    if (-not (Test-ReacxChocoExists)) { Write-ReacxLog "choco.exe is not installed." "WARN"; return }
    if ($script:ReacxState.DryRun) { Write-ReacxLog "Would run: choco upgrade all -y --no-progress" "DRYRUN"; return }
    $script:ReacxState.ProgressPct = 35; $script:ReacxState.ProgressText = "Running choco upgrade all..."
    Write-ReacxLog "Upgrading all packages via Chocolatey..." "INFO"
    & choco.exe upgrade all -y --no-progress 2>&1 | ForEach-Object {
        $s = "$_".Trim()
        if ($s -and $s.Length -gt 3) { Write-ReacxLog $s "INFO" }
    }
    $script:ReacxState.ProgressPct = 100; $script:ReacxState.ProgressText = "Ready"
    Write-ReacxLog "Chocolatey upgrade completed." "OK"
}

function Get-ReacxWin7DriversCatalog {
    $defs = @(
        @{ Id = "drv_nv_win7"; Name = "NVIDIA GeForce Display Driver"; Category = "Win7 Drivers"; Description = "GeForce display driver installer via Chocolatey (verify Kepler/Maxwell R470/R475 for Win7)"; WingetId = $null; ChocoId = "nvidia-display-driver"; Essential = $false; Win7Driver = $true },
        @{ Id = "drv_realtek_audio"; Name = "Realtek High Definition Audio"; Category = "Win7 Drivers"; Description = "Universal Realtek HDA onboard motherboard audio driver (3.5mm jacks / speakers)"; WingetId = $null; ChocoId = "realtek-hd-audio-driver"; Essential = $true; Win7Driver = $true },
        @{ Id = "drv_intel_chipset"; Name = "Intel Chipset Device Software"; Category = "Win7 Drivers"; Description = "Intel INF chipset, SATA AHCI, SMBus and USB controller identification"; WingetId = $null; ChocoId = "intel-chipset-device-software"; Essential = $true; Win7Driver = $true },
        @{ Id = "drv_sdio"; Name = "Snappy Driver Installer Origin (SDIO)"; Category = "Win7 Drivers"; Description = "Driver pack installer for missing Win7 GPU, Audio, USB 3.0, Wi-Fi and LAN drivers"; WingetId = "GlennDelahoy.SnappyDriverInstallerOrigin"; ChocoId = "sdio"; Essential = $true; Win7Driver = $true },
        @{ Id = "drv_ddu"; Name = "Display Driver Uninstaller (DDU)"; Category = "Win7 Drivers"; Description = "Cleanly wipe broken or conflicting NVIDIA / AMD / Intel GPU and Realtek audio drivers"; WingetId = "Wagnardsoft.DisplayDriverUninstaller"; ChocoId = "ddu"; Essential = $false; Win7Driver = $true },
        @{ Id = "drv_openal"; Name = "OpenAL 3D Game Audio Runtime"; Category = "Win7 Drivers"; Description = "Positional 3D OpenAL audio runtime needed by classic Win7 PC games and emulators"; WingetId = $null; ChocoId = "openal"; Essential = $true; Win7Driver = $true },
        @{ Id = "drv_klite_full"; Name = "K-Lite Codec Pack Full"; Category = "Win7 Drivers"; Description = "Full audio/video DirectShow codecs and playback filters for Windows 7-11"; WingetId = "CodecGuide.K-LiteCodecPack.Full"; ChocoId = "k-litecodecpackfull"; Essential = $true; Win7Driver = $true },
        @{ Id = "drv_equalizerapo"; Name = "Equalizer APO (Audio EQ)"; Category = "Win7 Drivers"; Description = "Low-latency parametric audio equalizer and mic filter for Win7-11 sound outputs"; WingetId = $null; ChocoId = "equalizerapo"; Essential = $false; Win7Driver = $true },
        @{ Id = "drv_vbcable"; Name = "VB-Audio Virtual Cable"; Category = "Win7 Drivers"; Description = "Virtual audio device for routing game, voice and recording audio channels"; WingetId = $null; ChocoId = "vb-cable"; Essential = $false; Win7Driver = $true }
    )
    $list = New-Object System.Collections.ArrayList
    foreach ($d in $defs) {
        [void]$list.Add((New-Object PSObject -Property $d))
    }
    return ,$list.ToArray()
}

function Get-ReacxAppsCatalog {
    param([switch]$IncludeWin7Drivers)
    $defs = @(
        @{ Id = "app_chrome"; Name = "Google Chrome"; Category = "Browsers"; Description = "Popular Chromium web browser"; WingetId = "Google.Chrome"; ChocoId = "googlechrome"; Essential = $false },
        @{ Id = "app_firefox"; Name = "Mozilla Firefox"; Category = "Browsers"; Description = "Open-source privacy-friendly browser"; WingetId = "Mozilla.Firefox"; ChocoId = "firefox"; Essential = $true },
        @{ Id = "app_brave"; Name = "Brave Browser"; Category = "Browsers"; Description = "Chromium browser with built-in ad & tracker blocking"; WingetId = "Brave.Brave"; ChocoId = "brave"; Essential = $false },

        @{ Id = "app_steam"; Name = "Steam"; Category = "Gaming & Voice"; Description = "Valve PC gaming platform (note: Win7 requires legacy/archived client build)"; WingetId = "Valve.Steam"; ChocoId = "steam"; Essential = $true; Win7Pack = $true },
        @{ Id = "app_discord"; Name = "Discord"; Category = "Gaming & Voice"; Description = "Voice, video, and community chat for gamers"; WingetId = "Discord.Discord"; ChocoId = "discord"; Essential = $true },
        @{ Id = "app_epic"; Name = "Epic Games Launcher"; Category = "Gaming & Voice"; Description = "Epic Games Store client and Unreal launcher"; WingetId = "EpicGames.EpicGamesLauncher"; ChocoId = "epicgameslauncher"; Essential = $false },
        @{ Id = "app_playnite"; Name = "Playnite"; Category = "Gaming & Voice"; Description = "Open-source unified game library manager"; WingetId = "Playnite.Playnite"; ChocoId = "playnite"; Essential = $false; Win7Pack = $true },
        @{ Id = "app_heroic"; Name = "Heroic Games Launcher"; Category = "Gaming & Voice"; Description = "Lightweight open-source Epic / GOG / Amazon launcher"; WingetId = "HeroicGamesLauncher.HeroicGamesLauncher"; ChocoId = $null; Essential = $false },
        @{ Id = "app_obs"; Name = "OBS Studio"; Category = "Gaming & Voice"; Description = "Free screen recording and live streaming suite"; WingetId = "OBSProject.OBSStudio"; ChocoId = "obs-studio"; Essential = $false },

        @{ Id = "app_ddu"; Name = "Display Driver Uninstaller (DDU)"; Category = "GPU & Monitoring"; Description = "Cleanly wipes NVIDIA / AMD / Intel GPU drivers"; WingetId = "Wagnardsoft.DisplayDriverUninstaller"; ChocoId = "ddu"; Essential = $true },
        @{ Id = "app_afterburner"; Name = "MSI Afterburner"; Category = "GPU & Monitoring"; Description = "GPU overclocking, fan curves, and OSD tuning"; WingetId = "Guru3D.Afterburner"; ChocoId = "msiafterburner"; Essential = $false },
        @{ Id = "app_rtss"; Name = "RivaTuner Statistics Server"; Category = "GPU & Monitoring"; Description = "Framerate cap and in-game hardware overlay"; WingetId = "Guru3D.RTSS"; ChocoId = "rtss"; Essential = $false },
        @{ Id = "app_gpuz"; Name = "TechPowerUp GPU-Z"; Category = "GPU & Monitoring"; Description = "Detailed GPU sensors, clocks, BIOS & PCIe info"; WingetId = "TechPowerUp.GPU-Z"; ChocoId = "gpu-z"; Essential = $true },
        @{ Id = "app_cpuz"; Name = "CPUID CPU-Z"; Category = "GPU & Monitoring"; Description = "CPU, cache, motherboard, and RAM timings inspector"; WingetId = "CPUID.CPU-Z"; ChocoId = "cpu-z"; Essential = $false },
        @{ Id = "app_hwinfo"; Name = "HWiNFO"; Category = "GPU & Monitoring"; Description = "Comprehensive hardware sensors and diagnostics"; WingetId = "REALiX.HWiNFO"; ChocoId = "hwinfo"; Essential = $false },
        @{ Id = "app_nvcleanstall"; Name = "NVCleanstall"; Category = "GPU & Monitoring"; Description = "Install stripped, debloated NVIDIA GeForce drivers"; WingetId = "TechPowerUp.NVCleanstall"; ChocoId = $null; Essential = $false },
        @{ Id = "app_nvinspector"; Name = "NVIDIA Profile Inspector"; Category = "GPU & Monitoring"; Description = "Deep NVIDIA driver profile & frame-pacing editor"; WingetId = "Orbmu2k.nvidiaProfileInspector"; ChocoId = $null; Essential = $false },

        @{ Id = "app_7zip"; Name = "7-Zip"; Category = "Utilities & Dev"; Description = "Fast, lightweight file archiver (7z / zip / rar)"; WingetId = "7zip.7zip"; ChocoId = "7zip"; Essential = $true; Win7Pack = $true },
        @{ Id = "app_winrar"; Name = "WinRAR"; Category = "Utilities & Dev"; Description = "Classic archive manager for RAR and ZIP files"; WingetId = "RARLab.WinRAR"; ChocoId = "winrar"; Essential = $false },
        @{ Id = "app_everything"; Name = "Everything Search"; Category = "Utilities & Dev"; Description = "Instant filename search across NTFS drives"; WingetId = "voidtools.Everything"; ChocoId = "everything"; Essential = $true },
        @{ Id = "app_sharex"; Name = "ShareX"; Category = "Utilities & Dev"; Description = "Open-source screenshot, GIF & screen capture tool"; WingetId = "ShareX.ShareX"; ChocoId = "sharex"; Essential = $false },
        @{ Id = "app_powertoys"; Name = "Microsoft PowerToys"; Category = "Utilities & Dev"; Description = "Windows power utilities (FancyZones, Run, Peek)"; WingetId = "Microsoft.PowerToys"; ChocoId = "powertoys"; Essential = $false },
        @{ Id = "app_vscode"; Name = "Visual Studio Code"; Category = "Utilities & Dev"; Description = "Modern extensible code editor"; WingetId = "Microsoft.VisualStudioCode"; ChocoId = "vscode"; Essential = $false },
        @{ Id = "app_git"; Name = "Git"; Category = "Utilities & Dev"; Description = "Distributed version control system"; WingetId = "Git.Git"; ChocoId = "git"; Essential = $false },
        @{ Id = "app_notepadpp"; Name = "Notepad++"; Category = "Utilities & Dev"; Description = "Fast tabbed source code and text editor"; WingetId = "Notepad++.Notepad++"; ChocoId = "notepadplusplus"; Essential = $true },

        @{ Id = "app_vlc"; Name = "VLC media player"; Category = "Media & Security"; Description = "Plays nearly any video or audio format"; WingetId = "VideoLAN.VLC"; ChocoId = "vlc"; Essential = $true },
        @{ Id = "app_spotify"; Name = "Spotify"; Category = "Media & Security"; Description = "Desktop music and podcast streaming client"; WingetId = "Spotify.Spotify"; ChocoId = "spotify"; Essential = $false },
        @{ Id = "app_bitwarden"; Name = "Bitwarden"; Category = "Media & Security"; Description = "Open-source encrypted password manager"; WingetId = "Bitwarden.Bitwarden"; ChocoId = "bitwarden"; Essential = $false },

        @{ Id = "app_dotnet48"; Name = ".NET Framework 4.8 Runtime"; Category = ".NET & Runtimes"; Description = "Full .NET 4.8 Framework required by modern desktop apps and Reacx.exe on Win7"; WingetId = "Microsoft.DotNet.Framework.Runtime"; ChocoId = "dotnetfx"; Essential = $true; Win7Pack = $true },
        @{ Id = "app_dotnet6"; Name = ".NET 6.0 Desktop Runtime (Win7 LTS)"; Category = ".NET & Runtimes"; Description = "Final .NET Desktop LTS release supporting Windows 7 SP1"; WingetId = "Microsoft.DotNet.DesktopRuntime.6"; ChocoId = "dotnet-6.0-desktopruntime"; Essential = $false; Win7Pack = $true },
        @{ Id = "app_dotnet8"; Name = ".NET 8.0 Desktop Runtime"; Category = ".NET & Runtimes"; Description = "Modern .NET 8 Desktop Runtime (Windows 10 / 11)"; WingetId = "Microsoft.DotNet.DesktopRuntime.8"; ChocoId = "dotnet-8.0-desktopruntime"; Essential = $false; Win7Pack = $true },
        @{ Id = "app_vcredist"; Name = "Visual C++ AIO Redistributable"; Category = ".NET & Runtimes"; Description = "Microsoft VC++ 2005-2022 runtimes required by Steam & games"; WingetId = "Microsoft.VCRedist.2015+.x64"; ChocoId = "vcredist-all"; Essential = $true; Win7Pack = $true },
        @{ Id = "app_directx"; Name = "DirectX End-User Runtime (June 2010)"; Category = ".NET & Runtimes"; Description = "Legacy DirectX 9/10/11 DLLs for Windows 7 games & emulators"; WingetId = "Microsoft.DirectX"; ChocoId = "directx"; Essential = $true; Win7Pack = $true },

        @{ Id = "app_supermium"; Name = "Supermium Browser (Win7 Chromium)"; Category = "Win7 Browsers"; Description = "Modern Chromium browser actively backported for Windows 7"; WingetId = "win32ss.Supermium"; ChocoId = "supermium"; Essential = $true; Win7Pack = $true },
        @{ Id = "app_firefox_esr"; Name = "Mozilla Firefox ESR (Win7 Legacy)"; Category = "Win7 Browsers"; Description = "Firefox Extended Support Release (115 ESR final branch for Win7)"; WingetId = "Mozilla.Firefox.ESR"; ChocoId = "firefoxesr"; Essential = $false; Win7Pack = $true },
        @{ Id = "app_palemoon"; Name = "Pale Moon (Win7 Lightweight)"; Category = "Win7 Browsers"; Description = "Lightweight Goanna browser with native Windows 7 compatibility"; WingetId = $null; ChocoId = "palemoon"; Essential = $false; Win7Pack = $true },

        @{ Id = "app_retroarch"; Name = "RetroArch (Multi-System)"; Category = "Emulators"; Description = "All-in-one libretro emulator frontend (PS1/N64/GBA/SNES/Arcade)"; WingetId = "Libretro.RetroArch"; ChocoId = "retroarch"; Essential = $false; Win7Pack = $true },
        @{ Id = "app_ppsspp"; Name = "PPSSPP (PSP Emulator)"; Category = "Emulators"; Description = "Fast high-definition PlayStation Portable emulator (DX9/OpenGL/Vulkan)"; WingetId = "PPSSPPTeam.PPSSPP"; ChocoId = "ppsspp"; Essential = $false; Win7Pack = $true },
        @{ Id = "app_dolphin"; Name = "Dolphin (GameCube & Wii)"; Category = "Emulators"; Description = "Nintendo GameCube and Wii emulator"; WingetId = "DolphinEmulator.Dolphin"; ChocoId = "dolphin"; Essential = $false; Win7Pack = $true },
        @{ Id = "app_pcsx2"; Name = "PCSX2 (PlayStation 2)"; Category = "Emulators"; Description = "Open-source PlayStation 2 emulator"; WingetId = "PCSX2Team.PCSX2"; ChocoId = "pcsx2"; Essential = $false; Win7Pack = $true },
        @{ Id = "app_mgba"; Name = "mGBA (Game Boy Advance)"; Category = "Emulators"; Description = "Accurate, fast Game Boy / GBC / GBA emulator"; WingetId = "JeffreyPfau.mGBA"; ChocoId = "mgba"; Essential = $false; Win7Pack = $true },
        @{ Id = "app_snes9x"; Name = "Snes9x (Super Nintendo)"; Category = "Emulators"; Description = "Lightweight, classic Super Nintendo / Super Famicom emulator"; WingetId = $null; ChocoId = "snes9x"; Essential = $false; Win7Pack = $true }
    )
    $list = New-Object System.Collections.ArrayList
    $curEd = if ($script:ReacxState -and $script:ReacxState.Edition) { $script:ReacxState.Edition } elseif ($ReacxState -and $ReacxState.Edition) { $ReacxState.Edition } else { "Win7" }
    $win7OnlyAppIds = @("app_dotnet48", "app_supermium", "app_firefox_esr", "app_palemoon")
    foreach ($d in $defs) {
        if ($curEd -ne "Win7" -and (-not $IncludeWin7Drivers) -and ($win7OnlyAppIds -contains $d.Id)) { continue }
        [void]$list.Add((New-Object PSObject -Property $d))
    }
    if ($IncludeWin7Drivers) {
        foreach ($drv in (Get-ReacxWin7DriversCatalog)) {
            [void]$list.Add($drv)
        }
    }
    return ,$list.ToArray()
}

function Invoke-ReacxBatchAppInstall {
    param(
        [Parameter(Mandatory = $true)][string[]]$AppIds,
        [ValidateSet("Winget", "Chocolatey")][string]$Manager = "Winget",
        [object[]]$Catalog = $null
    )
    if (-not $Catalog) { $Catalog = Get-ReacxAppsCatalog -IncludeWin7Drivers }
    $map = @{}
    foreach ($a in $Catalog) { $map[$a.Id] = $a }

    if ($Manager -eq "Winget" -and (-not (Test-ReacxWingetExists)) -and (-not $script:ReacxState.DryRun)) {
        Write-ReacxLog "Cannot batch install via Winget: winget.exe requires Windows 10/11." "WARN"
        return
    }
    if ($Manager -eq "Chocolatey" -and (-not (Test-ReacxChocoExists))) {
        if ($script:ReacxState.DryRun) {
            Write-ReacxLog "DryRun: Chocolatey would be bootstrapped before batch install if missing." "DRYRUN"
        } else {
            $okChoco = Install-ReacxChocolatey
            if (-not $okChoco) {
                Write-ReacxLog "Aborted Chocolatey batch install: choco.exe could not be installed." "WARN"
                return
            }
        }
    }

    $total = @($AppIds).Count
    $idx = 0
    foreach ($id in $AppIds) {
        $idx++
        if (-not $map.ContainsKey($id)) { continue }
        $app = $map[$id]
        $pkgId = if ($Manager -eq "Winget") { $app.WingetId } else { $app.ChocoId }
        if (-not $pkgId) {
            Write-ReacxLog "Skipping $($app.Name): not available in $Manager catalog." "WARN"
            continue
        }
        $pct = [math]::Min(99, [int](($idx * 100) / [math]::Max(1, $total)))
        $script:ReacxState.ProgressPct = $pct
        $script:ReacxState.ProgressText = "[$idx/$total] Installing $($app.Name) ($Manager)..."

        if ($script:ReacxState.DryRun) {
            Write-ReacxLog "Would install $($app.Name) [$pkgId] via $Manager" "DRYRUN"
            continue
        }

        if ($Manager -eq "Winget") {
            Write-ReacxLog "Installing $($app.Name) [$pkgId] via Winget..." "INFO"
            $out = & winget.exe install --id $pkgId --exact --silent --accept-package-agreements --accept-source-agreements --disable-interactivity 2>&1 | Out-String
            if ($LASTEXITCODE -eq 0 -or ($out -match 'already installed|No available upgrade found')) {
                Write-ReacxLog "Installed / verified via Winget: $($app.Name)" "OK"
            } else {
                Write-ReacxLog "Winget install failed for $($app.Name) [$pkgId] (exit $LASTEXITCODE)." "WARN"
            }
        } else {
            Write-ReacxLog "Installing $($app.Name) [$pkgId] via Chocolatey..." "INFO"
            $out = & choco.exe install $pkgId -y --no-progress 2>&1 | Out-String
            if ($LASTEXITCODE -eq 0 -or ($out -match 'already installed')) {
                Write-ReacxLog "Installed / verified via Chocolatey: $($app.Name)" "OK"
            } else {
                Write-ReacxLog "Chocolatey install failed for $($app.Name) [$pkgId] (exit $LASTEXITCODE)." "WARN"
            }
        }
    }
    $script:ReacxState.ProgressPct = 100
    $script:ReacxState.ProgressText = "Batch install finished ($total selected)"
    Write-ReacxLog "Batch app install finished ($total requested via $Manager)." "OK"
}

# --- NVIDIA & AMD GPU Detection & Tweaks Helpers ---
function Get-ReacxGpuSummary {
    $gpus = @(Get-ReacxWmiObject -ClassName "Win32_VideoController") | Where-Object { $_.Name -and $_.Name -notmatch 'Microsoft Basic Display|Remote|Virtual' }
    if (-not $gpus -or $gpus.Count -eq 0) { $gpus = @(Get-ReacxWmiObject -ClassName "Win32_VideoController") }
    $names = @($gpus | ForEach-Object { $_.Name })
    $hasNvidia = (($names -join " ") -match 'NVIDIA|GeForce|RTX|GTX|Quadro')
    $hasAmd    = (($names -join " ") -match 'AMD|Radeon|ATI')
    return (New-Object PSObject -Property @{
        NamesText = if ($names.Count -gt 0) { $names -join " + " } else { "No dedicated GPU detected" }
        HasNvidia = [bool]$hasNvidia
        HasAmd    = [bool]$hasAmd
        PciGpus   = @($gpus | Where-Object { $_.PNPDeviceID -like 'PCI\*' })
    })
}

function Get-ReacxWin7HardwareSummary {
    $gpuText = "Unknown Display Adapter"
    try {
        $gpus = @(Get-ReacxWmiObject -ClassName "Win32_VideoController") | Where-Object { $_.Name -and $_.Name -notmatch 'Microsoft Basic Display|Parsec|Remote|Virtual' }
        if (-not $gpus -or $gpus.Count -eq 0) { $gpus = @(Get-ReacxWmiObject -ClassName "Win32_VideoController") }
        $gItems = @()
        foreach ($g in $gpus) {
            if ($g.Name) {
                $drv = if ($g.DriverVersion) { " (drv $($g.DriverVersion))" } else { "" }
                $gItems += "$($g.Name)$drv"
            }
        }
        if ($gItems.Count -gt 0) { $gpuText = $gItems -join " | " }
    } catch {}

    $audioText = "No audio controller detected"
    try {
        $sounds = @(Get-ReacxWmiObject -ClassName "Win32_SoundDevice") | Where-Object { $_.Name -and $_.Name -notmatch 'Virtual|Steam Streaming|Oculus|Sonic' }
        if (-not $sounds -or $sounds.Count -eq 0) { $sounds = @(Get-ReacxWmiObject -ClassName "Win32_SoundDevice") }
        $aNames = @($sounds | Where-Object { $_.Name } | ForEach-Object { "$($_.Name)".Trim() } | Select-Object -Unique)
        if ($aNames.Count -gt 0) { $audioText = $aNames -join " | " }
    } catch {}

    $netText = "No physical LAN/Wi-Fi detected"
    try {
        $nics = @(Get-ReacxWmiObject -ClassName "Win32_NetworkAdapter") | Where-Object {
            $_.Name -and
            $_.Name -notmatch 'WAN Miniport|Loopback|Virtual|Hyper-V|TAP|WireGuard|NordLynx|OpenVPN|Kernel Debug|Teredo|ISATAP|Bluetooth Device' -and
            ($_.PhysicalAdapter -eq $true -or ($_.PNPDeviceID -and $_.PNPDeviceID -match '^(PCI|USB)\\'))
        }
        $nNames = @($nics | ForEach-Object { "$($_.Name)".Trim() } | Select-Object -Unique)
        if ($nNames.Count -gt 0) { $netText = $nNames -join " | " }
    } catch {}

    return (New-Object PSObject -Property @{
        GpuText   = $gpuText
        AudioText = $audioText
        NetText   = $netText
    })
}

# --- Hardware Specifications & Drive Health / Life Telemetry Helpers ---
function Get-ReacxHardwareSpecs {
    $osInfo = Get-ReacxOsInfo

    $cpuText = "Unknown Processor"
    try {
        $cpus = @(Get-ReacxWmiObject -ClassName "Win32_Processor")
        if ($cpus.Count -gt 0 -and $cpus[0]) {
            $c = $cpus[0]
            $cName = ("$($c.Name)".Trim() -replace '\s+', ' ')
            $ghz = if ($c.MaxClockSpeed) { [math]::Round(($c.MaxClockSpeed / 1000.0), 2) } else { 0 }
            $cores = 0; $threads = 0
            foreach ($ci in $cpus) {
                if ($ci.NumberOfCores) { $cores += [int]$ci.NumberOfCores }
                if ($ci.NumberOfLogicalProcessors) { $threads += [int]$ci.NumberOfLogicalProcessors }
            }
            $cpuText = if ($cpus.Count -gt 1) { "$($cpus.Count)x $cName ($cores C / $threads T @ $ghz GHz)" } else { "$cName ($cores C / $threads T @ $ghz GHz)" }
        }
    } catch {}

    # Exact GPU VRAM via display class registry qwMemorySize (avoids 32-bit 4GB Win32_VideoController cap)
    $vramByDesc = @{}
    try {
        $classRoot = "HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}"
        if (Test-Path -LiteralPath $classRoot) {
            foreach ($sk in (Get-ChildItem -LiteralPath $classRoot -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^\d{4}$' })) {
                $p = Get-ItemProperty -LiteralPath $sk.PSPath -ErrorAction SilentlyContinue
                if ($p -and $p.DriverDesc) {
                    $rawMem = $p.'HardwareInformation.qwMemorySize'
                    [int64]$bytes = 0
                    if ($rawMem -is [byte[]] -and $rawMem.Length -ge 8) { $bytes = [System.BitConverter]::ToInt64($rawMem, 0) }
                    elseif ($rawMem) { try { $bytes = [int64]$rawMem } catch {} }
                    if ($bytes -gt 0) { $vramByDesc["$($p.DriverDesc)"] = $bytes }
                }
            }
        }
    } catch {}

    $gpuText = "No GPU detected"
    $dispText = "Unknown Display"
    try {
        $gpus = @(Get-ReacxWmiObject -ClassName "Win32_VideoController") | Where-Object { $_.Name -and $_.Name -notmatch 'Microsoft Basic Display|Parsec|Remote|Virtual' }
        if (-not $gpus -or $gpus.Count -eq 0) { $gpus = @(Get-ReacxWmiObject -ClassName "Win32_VideoController") }
        $gParts = New-Object System.Collections.ArrayList
        foreach ($g in $gpus) {
            [int64]$vBytes = 0
            if ($vramByDesc.ContainsKey("$($g.Name)")) { $vBytes = $vramByDesc["$($g.Name)"] }
            elseif ($g.AdapterRAM) { $vBytes = [int64]$g.AdapterRAM }
            $vStr = if ($vBytes -ge 1GB) { "$([math]::Round($vBytes / 1GB, 1)) GB VRAM" } elseif ($vBytes -gt 0) { "$([math]::Round($vBytes / 1MB, 0)) MB VRAM" } else { "" }
            $drv = if ($g.DriverVersion) { "Driver $($g.DriverVersion)" } else { "" }
            $meta = (@($vStr, $drv) | Where-Object { $_ }) -join ", "
            [void]$gParts.Add($(if ($meta) { "$($g.Name) ($meta)" } else { "$($g.Name)" }))
            if ($g.CurrentHorizontalResolution -and $g.CurrentVerticalResolution) {
                $hz = if ($g.CurrentRefreshRate) { " @ $($g.CurrentRefreshRate) Hz" } else { "" }
                $dispText = "$($g.CurrentHorizontalResolution)x$($g.CurrentVerticalResolution)$hz"
            }
        }
        if ($gParts.Count -gt 0) { $gpuText = $gParts.ToArray() -join " | " }
    } catch {}

    $ramText = "Unknown Memory"
    try {
        $cs = Get-ReacxWmiObject -ClassName "Win32_ComputerSystem" | Select-Object -First 1
        $osWmi = Get-ReacxWmiObject -ClassName "Win32_OperatingSystem" | Select-Object -First 1
        $sticks = @(Get-ReacxWmiObject -ClassName "Win32_PhysicalMemory")
        $totGb = if ($cs -and $cs.TotalPhysicalMemory) { [math]::Round($cs.TotalPhysicalMemory / 1GB, 1) } else { 0 }
        $freeGb = if ($osWmi -and $osWmi.FreePhysicalMemory) { [math]::Round($osWmi.FreePhysicalMemory / 1MB, 1) } else { $null }
        $ddrMap = @{ 20 = "DDR"; 21 = "DDR2"; 24 = "DDR3"; 26 = "DDR4"; 34 = "DDR5" }
        $ddrType = ""
        $spd = 0
        if ($sticks.Count -gt 0) {
            $tCode = [int]($sticks[0].SMBIOSMemoryType)
            if ($ddrMap.ContainsKey($tCode)) { $ddrType = $ddrMap[$tCode] }
            if ($sticks[0].ConfiguredClockSpeed) { $spd = [int]$sticks[0].ConfiguredClockSpeed }
            elseif ($sticks[0].Speed) { $spd = [int]$sticks[0].Speed }
        }
        $detail = New-Object System.Collections.ArrayList
        if ($ddrType) { [void]$detail.Add($ddrType) }
        if ($spd -gt 0) { [void]$detail.Add("$spd MHz") }
        if ($sticks.Count -gt 0) { [void]$detail.Add("$($sticks.Count) DIMMs") }
        if ($null -ne $freeGb) { [void]$detail.Add("$freeGb GB free") }
        $ramText = "$totGb GB" + $(if ($detail.Count -gt 0) { " ($($detail.ToArray() -join ', '))" } else { "" })
    } catch {}

    $boardText = "Unknown Motherboard"
    try {
        $bb = Get-ReacxWmiObject -ClassName "Win32_BaseBoard" | Select-Object -First 1
        $bios = Get-ReacxWmiObject -ClassName "Win32_BIOS" | Select-Object -First 1
        $m = ("$($bb.Manufacturer) $($bb.Product)".Trim() -replace '\s+', ' ')
        $bVer = if ($bios -and $bios.SMBIOSBIOSVersion) { " | BIOS $($bios.SMBIOSBIOSVersion)" } else { "" }
        if ($m) { $boardText = "$m$bVer" }
    } catch {}

    $pwrPlan = "Balanced / Windows Default"
    try {
        $actLine = (& powercfg.exe /getactivescheme 2>$null | Out-String).Trim()
        if ($actLine -match '\(([^)]+)\)\s*$') { $pwrPlan = $Matches[1] }
    } catch {}

    $verTag = if ($osInfo.DisplayVer) { " $($osInfo.DisplayVer)" } else { "" }
    return (New-Object PSObject -Property @{
        CpuText          = $cpuText
        GpuText          = $gpuText
        RamText          = $ramText
        BoardText        = $boardText
        DisplayPowerText = "$dispText | Power Plan: $pwrPlan"
        OsText           = "$($osInfo.ProductName)$verTag (Build $($osInfo.Build)) | $($osInfo.Architecture) | PS $($osInfo.PSVersion)"
    })
}

function Get-ReacxDiskHealth {
    $isAdmin = Test-ReacxAdmin
    $disks = @(Get-ReacxWmiObject -ClassName "Win32_DiskDrive") | Sort-Object Index
    $partLinks = @(Get-ReacxWmiObject -ClassName "Win32_DiskDriveToDiskPartition")
    $logLinks  = @(Get-ReacxWmiObject -ClassName "Win32_LogicalDiskToPartition")
    $logMap = @{}
    foreach ($ld in @(Get-ReacxWmiObject -ClassName "Win32_LogicalDisk")) {
        if ($ld.DriveType -eq 3 -or $ld.DriveType -eq 2) { $logMap["$($ld.DeviceID)"] = $ld }
    }

    # Optional Win8+ Storage Reliability (wear %, temp, hours, media type)
    $storageByDevId = @{}
    try {
        $physDisks = @(Get-ReacxWmiObject -Namespace "ROOT\Microsoft\Windows\Storage" -ClassName "MSFT_PhysicalDisk")
        foreach ($pd in $physDisks) {
            $rel = $null
            if ($isAdmin -and $pd.ObjectId) {
                try {
                    $escObj = "$($pd.ObjectId)".Replace("'", "''").Replace('"', '\"')
                    $rel = Get-WmiObject -Namespace "ROOT\Microsoft\Windows\Storage" -Query "ASSOCIATORS OF {MSFT_PhysicalDisk.ObjectId='$escObj'} WHERE ResultClass=MSFT_StorageReliabilityCounter" -ErrorAction SilentlyContinue | Select-Object -First 1
                } catch {}
            }
            $storageByDevId["$($pd.DeviceId)"] = New-Object PSObject -Property @{
                MediaType    = [int]$pd.MediaType
                BusType      = [int]$pd.BusType
                HealthStatus = [int]$pd.HealthStatus
                Wear         = if ($rel -and $null -ne $rel.Wear) { [int]$rel.Wear } else { -1 }
                Temp         = if ($rel -and $rel.Temperature) { [int]$rel.Temperature } else { 0 }
                Hours        = if ($rel -and $rel.PowerOnHours) { [int64]$rel.PowerOnHours } else { 0 }
                ReadErr      = if ($rel -and $null -ne $rel.ReadErrorsTotal) { [int64]$rel.ReadErrorsTotal } else { 0 }
            }
        }
    } catch {}

    # Optional ROOT\WMI SMART attributes fallback (Win7+ when Admin)
    $smartByPnp = @{}
    if ($isAdmin) {
        try {
            $stRows = @(Get-WmiObject -Namespace "ROOT\WMI" -Class "MSStorageDriver_FailurePredictStatus" -ErrorAction Stop)
            $dtRows = @(Get-WmiObject -Namespace "ROOT\WMI" -Class "MSStorageDriver_FailurePredictData" -ErrorAction Stop)
            $dtMap = @{}
            foreach ($dr in $dtRows) { $dtMap["$($dr.InstanceName)".ToUpperInvariant()] = $dr.VendorSpecific }
            foreach ($sr in $stRows) {
                $instKey = "$($sr.InstanceName)".ToUpperInvariant()
                $pnpPrefix = ($instKey -replace '_\d+$', '')
                $vs = if ($dtMap.ContainsKey($instKey)) { $dtMap[$instKey] } else { $null }
                [int]$life = -1; [int]$tempC = 0; [int64]$hrs = 0
                if ($vs -and $vs.Length -ge 362) {
                    for ($off = 2; ($off + 11) -lt $vs.Length; $off += 12) {
                        $attrId = [int]$vs[$off]
                        if ($attrId -eq 0) { continue }
                        $curVal = [int]$vs[$off + 3]
                        if ($attrId -eq 231 -or $attrId -eq 233) {
                            if ($curVal -ge 0 -and $curVal -le 100 -and $life -lt 0) { $life = $curVal }
                        } elseif ($attrId -eq 194 -or $attrId -eq 190) {
                            if ($vs[$off + 5] -gt 0 -and $vs[$off + 5] -lt 100 -and $tempC -eq 0) { $tempC = [int]$vs[$off + 5] }
                        } elseif ($attrId -eq 9 -and $hrs -eq 0) {
                            $hrs = [int64]([System.BitConverter]::ToUInt16($vs, $off + 5))
                        }
                    }
                }
                $smartByPnp[$pnpPrefix] = New-Object PSObject -Property @{
                    PredictFailure = [bool]$sr.PredictFailure
                    LifePct        = $life
                    TempC          = $tempC
                    Hours          = $hrs
                }
            }
        } catch {}
    }

    $results = New-Object System.Collections.ArrayList
    foreach ($d in $disks) {
        $devIdStr = "$($d.DeviceID)"
        $idxStr = "$($d.Index)"
        $model = ("$($d.Model)".Trim() -replace '\s+', ' ')
        $sizeGb = if ($d.Size) { [math]::Round($d.Size / 1GB, 0) } else { 0 }

        # Map physical disk partitions -> mounted logical drives
        $partIds = New-Object System.Collections.ArrayList
        foreach ($pl in $partLinks) {
            if ($pl.Antecedent -match 'DeviceID="([^"]+)"' -and ($Matches[1].Replace('\\', '\') -eq $devIdStr)) {
                if ($pl.Dependent -match 'DeviceID="([^"]+)"') { [void]$partIds.Add($Matches[1]) }
            }
        }
        $volTexts = New-Object System.Collections.ArrayList
        $volShort = New-Object System.Collections.ArrayList
        $primaryUsedPct = -1
        foreach ($pn in $partIds) {
            foreach ($ll in $logLinks) {
                if ($ll.Antecedent -match 'DeviceID="([^"]+)"' -and $Matches[1] -eq $pn) {
                    if ($ll.Dependent -match 'DeviceID="([^"]+)"' -and $logMap.ContainsKey($Matches[1])) {
                        $ld = $logMap[$Matches[1]]
                        $vName = "$($ld.VolumeName)".Trim()
                        $lbl = if ($vName) { "$($ld.DeviceID) $vName" } else { "$($ld.DeviceID)" }
                        $freeGb = [math]::Round($ld.FreeSpace / 1GB, 0)
                        $totVolGb = [math]::Round($ld.Size / 1GB, 0)
                        [void]$volShort.Add($lbl)
                        [void]$volTexts.Add("$lbl ($freeGb/$totVolGb GB free)")
                        if ($primaryUsedPct -lt 0 -and $ld.Size -gt 0) {
                            $primaryUsedPct = [int][math]::Round((($ld.Size - $ld.FreeSpace) * 100.0) / $ld.Size, 0)
                        }
                    }
                }
            }
        }

        $sto = if ($storageByDevId.ContainsKey($idxStr)) { $storageByDevId[$idxStr] } else { $null }
        $pnpUpper = "$($d.PNPDeviceID)".ToUpperInvariant()
        $smt = if ($smartByPnp.ContainsKey($pnpUpper)) { $smartByPnp[$pnpUpper] } else { $null }

        $mediaTag = "Disk"
        if ($sto -and $sto.BusType -eq 17) { $mediaTag = "NVMe" }
        elseif ($sto -and $sto.MediaType -eq 4) { $mediaTag = "SSD" }
        elseif ($sto -and $sto.MediaType -eq 3) { $mediaTag = "HDD" }
        elseif ($sto -and $sto.BusType -eq 7) { $mediaTag = "USB" }
        elseif ($model -match 'NVMe') { $mediaTag = "NVMe" }
        elseif ($model -match 'SSD|SDSS|SD9T|CT\d+|SA400|EVO|PRO|MX500|BX500|A400|SN\d+|970|980|990') { $mediaTag = "SSD" }
        elseif ($d.InterfaceType -eq "USB") { $mediaTag = "USB" }
        else { $mediaTag = "HDD" }

        [int]$lifePct = -1
        if ($sto -and $sto.Wear -ge 0 -and $sto.Wear -le 100) { $lifePct = [math]::Max(0, 100 - $sto.Wear) }
        elseif ($smt -and $smt.LifePct -ge 0 -and $smt.LifePct -le 100) { $lifePct = $smt.LifePct }

        $tempC = if ($sto -and $sto.Temp -gt 0) { $sto.Temp } elseif ($smt -and $smt.TempC -gt 0) { $smt.TempC } else { 0 }
        $hours = if ($sto -and $sto.Hours -gt 0) { $sto.Hours } elseif ($smt -and $smt.Hours -gt 0) { $smt.Hours } else { 0 }

        $w32Ok = ("$($d.Status)" -eq "OK")
        $healthState = "Good"
        if (($sto -and $sto.HealthStatus -ge 2) -or ($smt -and $smt.PredictFailure) -or ($d.Status -match 'Fail|Error')) {
            $healthState = "Bad"
        } elseif (($sto -and $sto.HealthStatus -eq 1) -or (-not $w32Ok) -or ($lifePct -ge 0 -and $lifePct -lt 70)) {
            $healthState = if ($lifePct -ge 0 -and $lifePct -lt 40) { "Bad" } else { "Warn" }
        }

        $badgeTxt = if ($lifePct -ge 0) {
            "$lifePct% Life Remaining"
        } elseif ($healthState -eq "Good") {
            if ($isAdmin) { "Healthy (OK)" } else { "Healthy (OK)" }
        } else {
            "Warning ($($d.Status))"
        }

        $extraParts = New-Object System.Collections.ArrayList
        if ($tempC -gt 0) { [void]$extraParts.Add("${tempC}$([char]176)C") }
        if ($hours -gt 0) { [void]$extraParts.Add("$hours hrs") }
        if ($lifePct -lt 0 -and -not $isAdmin) { [void]$extraParts.Add("Run Admin for SMART wear %") }
        elseif ($lifePct -lt 0 -and $mediaTag -eq "HDD") { [void]$extraParts.Add("SMART OK (HDD)") }

        $barVal = if ($lifePct -ge 0) { $lifePct } elseif ($healthState -eq "Good") { 100 } elseif ($healthState -eq "Warn") { 55 } else { 20 }

        [void]$results.Add((New-Object PSObject -Property @{
            Index          = [int]$d.Index
            Model          = $model
            SizeGB         = $sizeGb
            MediaTag       = $mediaTag
            VolumesShort   = if ($volShort.Count -gt 0) { $volShort.ToArray() -join ", " } else { "System / Unmounted" }
            VolumesDetail  = if ($volTexts.Count -gt 0) { $volTexts.ToArray() -join " | " } else { "No mounted drive letter ($sizeGb GB raw)" }
            LifePct        = $lifePct
            BarValue       = $barVal
            HealthTone     = $healthState
            HealthBadge    = $badgeTxt
            TelemetryMeta  = ($extraParts.ToArray() -join "  |  ")
            UsedPct        = $primaryUsedPct
        }))
    }
    return $results.ToArray()
}

function Get-ReacxDisplayAdapterRegPaths {
    param([Parameter(Mandatory = $true)][string]$VendorRegex)
    $classRoot = "HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}"
    $paths = New-Object System.Collections.ArrayList
    if (-not (Test-Path -LiteralPath $classRoot)) { return ,$paths.ToArray() }
    $subKeys = Get-ChildItem -LiteralPath $classRoot -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^\d{4}$' }
    foreach ($sk in $subKeys) {
        $p = Get-ItemProperty -LiteralPath $sk.PSPath -ErrorAction SilentlyContinue
        if ($p -and $p.DriverDesc -and ($p.DriverDesc -match $VendorRegex)) {
            [void]$paths.Add($sk.PSPath)
        }
    }
    return ,$paths.ToArray()
}

function Invoke-ReacxShaderCacheClean {
    param([ValidateSet("All", "NVIDIA", "AMD")][string]$Vendor = "All")
    $paths = New-Object System.Collections.ArrayList
    if ($Vendor -eq "All" -or $Vendor -eq "NVIDIA") {
        [void]$paths.Add(@{ Label = "NVIDIA DXCache"; Path = (Join-Path $env:LOCALAPPDATA "NVIDIA\DXCache") })
        [void]$paths.Add(@{ Label = "NVIDIA GLCache"; Path = (Join-Path $env:LOCALAPPDATA "NVIDIA\GLCache") })
    }
    if ($Vendor -eq "All" -or $Vendor -eq "AMD") {
        [void]$paths.Add(@{ Label = "AMD DxCache"; Path = (Join-Path $env:LOCALAPPDATA "AMD\DxCache") })
        [void]$paths.Add(@{ Label = "AMD GLcache"; Path = (Join-Path $env:LOCALAPPDATA "AMD\GLCache") })
    }
    if ($Vendor -eq "All") {
        [void]$paths.Add(@{ Label = "DirectX D3DSCache"; Path = (Join-Path $env:LOCALAPPDATA "D3DSCache") })
    }
    [int64]$freed = 0
    foreach ($t in $paths) {
        if (-not (Test-Path -LiteralPath $t.Path)) { continue }
        if ($script:ReacxState.DryRun) { Write-ReacxLog "Would clean $($t.Label)" "DRYRUN"; continue }
        foreach ($item in (Get-ChildItem -LiteralPath $t.Path -Force -ErrorAction SilentlyContinue)) {
            try {
                if ($item.PSIsContainer) {
                    $s = (Get-ChildItem -LiteralPath $item.FullName -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { -not $_.PSIsContainer } | Measure-Object -Property Length -Sum).Sum
                    Remove-Item -LiteralPath $item.FullName -Recurse -Force -ErrorAction Stop
                    if ($s) { $freed += [int64]$s }
                } else {
                    $sz = [int64]$item.Length
                    Remove-Item -LiteralPath $item.FullName -Force -ErrorAction Stop
                    $freed += $sz
                }
            } catch {}
        }
    }
    $mb = [math]::Round($freed / 1MB, 1)
    Write-ReacxLog "Cleaned $Vendor GPU shader cache (~$mb MB freed)." "OK"
}

function Get-ReacxBloatwareList {
    $defs = @(
        @{ Id = "Clipchamp.Clipchamp"; Name = "Clipchamp"; Note = "Video editor" },
        @{ Id = "Microsoft.549981C3F5F10"; Name = "Cortana"; Note = "Legacy Cortana app" },
        @{ Id = "Microsoft.BingNews"; Name = "Microsoft News"; Note = "News feed" },
        @{ Id = "Microsoft.BingWeather"; Name = "MSN Weather"; Note = "Weather app" },
        @{ Id = "Microsoft.BingSearch"; Name = "Bing Web Search"; Note = "Search integration" },
        @{ Id = "Microsoft.Copilot"; Name = "Microsoft Copilot"; Note = "Copilot app" },
        @{ Id = "Microsoft.GetHelp"; Name = "Get Help"; Note = "Support troubleshooter" },
        @{ Id = "Microsoft.Getstarted"; Name = "Tips / Get Started"; Note = "Onboarding tips" },
        @{ Id = "Microsoft.MicrosoftSolitaireCollection"; Name = "Solitaire Collection"; Note = "Preinstalled games" },
        @{ Id = "Microsoft.People"; Name = "Microsoft People"; Note = "Contacts app" },
        @{ Id = "Microsoft.PowerAutomateDesktop"; Name = "Power Automate Desktop"; Note = "Automation client" },
        @{ Id = "Microsoft.Todos"; Name = "Microsoft To Do"; Note = "Tasks app" },
        @{ Id = "Microsoft.WindowsFeedbackHub"; Name = "Feedback Hub"; Note = "Feedback & diagnostics" },
        @{ Id = "Microsoft.ZuneMusic"; Name = "Media Player / Groove"; Note = "Music app" },
        @{ Id = "Microsoft.ZuneVideo"; Name = "Movies & TV"; Note = "Video app" },
        @{ Id = "MicrosoftTeams"; Name = "Microsoft Teams (Personal)"; Note = "Teams chat" },
        @{ Id = "MSTeams"; Name = "Microsoft Teams (New)"; Note = "Teams client" }
    )
    $installed = @{}
    if (Get-Command Get-AppxPackage -ErrorAction SilentlyContinue) {
        try {
            foreach ($p in (Get-AppxPackage -ErrorAction SilentlyContinue)) { $installed[$p.Name] = $true }
        } catch {}
    }
    $res = New-Object System.Collections.ArrayList
    foreach ($d in $defs) {
        [void]$res.Add((New-Object PSObject -Property @{
            Id = $d.Id; Name = $d.Name; Note = $d.Note; IsInstalled = $installed.ContainsKey($d.Id)
        }))
    }
    return ,$res.ToArray()
}

function Remove-ReacxAppxBloat {
    param([string[]]$PackageIds)
    if (-not (Get-Command Get-AppxPackage -ErrorAction SilentlyContinue)) {
        Write-ReacxLog "Appx removal only applies to Windows 10/11." "WARN"
        return
    }
    foreach ($id in $PackageIds) {
        $pkgs = @(Get-AppxPackage -Name $id -AllUsers -ErrorAction SilentlyContinue)
        if (-not $pkgs -or $pkgs.Count -eq 0) { $pkgs = @(Get-AppxPackage -Name $id -ErrorAction SilentlyContinue) }
        foreach ($p in $pkgs) {
            if ($script:ReacxState.DryRun) { Write-ReacxLog "Would remove Appx: $($p.Name)" "DRYRUN" }
            else {
                Remove-AppxPackage -Package $p.PackageFullName -ErrorAction SilentlyContinue
                Write-ReacxLog "Removed Appx: $($p.Name)" "OK"
            }
        }
    }
}

function Get-ReacxStartupEntries {
    $runRoots = @(
        @{ Scope = "HKCU"; Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run" },
        @{ Scope = "HKLM"; Path = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Run" },
        @{ Scope = "HKLM (32-bit)"; Path = "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run" }
    )
    $items = New-Object System.Collections.ArrayList
    foreach ($rr in $runRoots) {
        if (-not (Test-Path -LiteralPath $rr.Path)) { continue }
        $props = Get-ItemProperty -LiteralPath $rr.Path -ErrorAction SilentlyContinue
        if (-not $props) { continue }
        foreach ($prop in $props.PSObject.Properties) {
            if (@("PSPath", "PSParentPath", "PSChildName", "PSDrive", "PSProvider") -contains $prop.Name) { continue }
            [void]$items.Add((New-Object PSObject -Property @{
                Scope   = $rr.Scope
                RegPath = $rr.Path
                Name    = $prop.Name
                Command = "$($prop.Value)"
            }))
        }
    }
    return ,$items.ToArray()
}

function Remove-ReacxStartupEntry {
    param([string]$RegPath, [string]$Name)
    Remove-ReacxRegValue -Path $RegPath -Name $Name | Out-Null
    Write-ReacxLog "Removed startup entry '$Name' from $RegPath (backup saved)." "OK"
}

# ==============================================================================
# SECTION 4: DECLARATIVE TWEAK CATALOG (Win7 / Win8 / Win8.1 / Win10 / Win11)
# ==============================================================================

function New-ReacxRuleTweak {
    param(
        [string]$Id, [string]$Name, [string]$Category, [string]$Description,
        [string]$RiskLevel = "Safe", [bool]$RequiresRestart = $false,
        [string[]]$SupportedOS = @("Win7", "Win8", "Win81", "Win10", "Win11"),
        [int]$OsMinBuild = 0, [array]$Registry = @(), [array]$Services = @(), [array]$Tasks = @()
    )
    $checkSb = {
        param($T)
        $c = New-Object System.Collections.ArrayList
        foreach ($r in $T.Registry) { [void]$c.Add((Test-ReacxRegValue -Path $r.Path -Name $r.Name -ExpectedValue $r.Value -Type $r.Type)) }
        foreach ($s in $T.Services) { [void]$c.Add((Test-ReacxServiceStartup -Name $s.Name -ExpectedStartupType $s.StartupType)) }
        foreach ($tk in $T.Tasks) { [void]$c.Add((Test-ReacxScheduledTaskDisabled -FullTaskName $tk)) }
        if ($c.Count -eq 0) { return "Unknown" }
        $ok = @($c | Where-Object { $_ }).Count
        if ($ok -eq $c.Count) { return "Applied" }
        if ($ok -eq 0) { return "Default" }
        return "Partial"
    }
    $applySb = {
        param($T)
        foreach ($r in $T.Registry) {
            if ($r.Value -eq "__DELETE__") { Remove-ReacxRegValue -Path $r.Path -Name $r.Name | Out-Null }
            else { Set-ReacxRegValue -Path $r.Path -Name $r.Name -Type $r.Type -Value $r.Value | Out-Null }
        }
        foreach ($s in $T.Services) { Set-ReacxServiceStartup -Name $s.Name -StartupType $s.StartupType | Out-Null }
        foreach ($tk in $T.Tasks) { Set-ReacxScheduledTask -FullTaskName $tk -Action "Disable" | Out-Null }
    }
    $revertSb = {
        param($T)
        foreach ($r in $T.Registry) {
            if ($r.OriginalValue -eq "__DELETE__") { Remove-ReacxRegValue -Path $r.Path -Name $r.Name | Out-Null }
            else { Set-ReacxRegValue -Path $r.Path -Name $r.Name -Type $r.Type -Value $r.OriginalValue | Out-Null }
        }
        foreach ($s in $T.Services) {
            $o = if ($s.OriginalStartupType) { $s.OriginalStartupType } else { "Manual" }
            Set-ReacxServiceStartup -Name $s.Name -StartupType $o | Out-Null
        }
        foreach ($tk in $T.Tasks) { Set-ReacxScheduledTask -FullTaskName $tk -Action "Enable" | Out-Null }
    }
    return (New-Object PSObject -Property @{
        Id = $Id; Name = $Name; Category = $Category; Description = $Description; RiskLevel = $RiskLevel
        RequiresRestart = $RequiresRestart; SupportedOS = $SupportedOS; OsMinBuild = $OsMinBuild
        Registry = $Registry; Services = $Services; Tasks = $Tasks
        Check = $checkSb; Apply = $applySb; Revert = $revertSb
    })
}

function New-ReacxCustomTweak {
    param(
        [string]$Id, [string]$Name, [string]$Category, [string]$Description,
        [string]$RiskLevel = "Safe", [bool]$RequiresRestart = $false,
        [string[]]$SupportedOS = @("Win7", "Win8", "Win81", "Win10", "Win11"), [int]$OsMinBuild = 0,
        [scriptblock]$Check, [scriptblock]$Apply, [scriptblock]$Revert
    )
    return (New-Object PSObject -Property @{
        Id = $Id; Name = $Name; Category = $Category; Description = $Description; RiskLevel = $RiskLevel
        RequiresRestart = $RequiresRestart; SupportedOS = $SupportedOS; OsMinBuild = $OsMinBuild
        Check = $Check; Apply = $Apply; Revert = $Revert
    })
}

function Get-ReacxTweaksCatalog {
    $allOS     = @("Win7", "Win8", "Win81", "Win10", "Win11")
    $win8Plus  = @("Win8", "Win81", "Win10", "Win11")
    $win10Plus = @("Win10", "Win11")
    $win78     = @("Win7", "Win8", "Win81")
    $win11Only = @("Win11")

    $list = New-Object System.Collections.ArrayList

    # --- Column 1: Essential & UI Tweaks ---
    [void]$list.Add((New-ReacxRuleTweak -Id "e_file_ext" -Name "Show File Extensions" -Category "EssentialUI" `
        -Description "Shows .exe, .ps1, .cfg extensions in File Explorer." -RiskLevel "Safe" -SupportedOS $allOS `
        -Registry @(@{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; Name = "HideFileExt"; Type = "DWord"; Value = 0; OriginalValue = 1 })))

    [void]$list.Add((New-ReacxRuleTweak -Id "e_hidden_files" -Name "Show Hidden Files" -Category "EssentialUI" `
        -Description "Reveals hidden files and AppData directories in Explorer." -RiskLevel "Safe" -SupportedOS $allOS `
        -Registry @(@{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; Name = "Hidden"; Type = "DWord"; Value = 1; OriginalValue = 2 })))

    [void]$list.Add((New-ReacxRuleTweak -Id "e_sticky_keys" -Name "Disable Sticky Keys Prompt" -Category "EssentialUI" `
        -Description "Prevents Shift 5x popups during games." -RiskLevel "Safe" -SupportedOS $allOS `
        -Registry @(
            @{ Path = "HKCU:\Control Panel\Accessibility\StickyKeys"; Name = "Flags"; Type = "String"; Value = "506"; OriginalValue = "510" },
            @{ Path = "HKCU:\Control Panel\Accessibility\Keyboard Response"; Name = "Flags"; Type = "String"; Value = "122"; OriginalValue = "126" },
            @{ Path = "HKCU:\Control Panel\Accessibility\ToggleKeys"; Name = "Flags"; Type = "String"; Value = "58"; OriginalValue = "62" }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "e_menu_delay" -Name "Fast Menu Show Delay (20ms)" -Category "EssentialUI" `
        -Description "Cuts menu hover delay from 400ms to 20ms." -RiskLevel "Safe" -SupportedOS $allOS `
        -Registry @(@{ Path = "HKCU:\Control Panel\Desktop"; Name = "MenuShowDelay"; Type = "String"; Value = "20"; OriginalValue = "400" })))

    [void]$list.Add((New-ReacxRuleTweak -Id "e_visual_fx" -Name "Optimize Visual Effects (Performance)" -Category "EssentialUI" `
        -Description "Sets VisualFXSetting=2 to disable heavy shell animations." -RiskLevel "Safe" -SupportedOS $allOS `
        -Registry @(@{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects"; Name = "VisualFXSetting"; Type = "DWord"; Value = 2; OriginalValue = 0 })))

    [void]$list.Add((New-Object PSObject -Property @{
        Id = "e_power_plan"; Name = "High / Ultimate Performance Power Plan"; Category = "EssentialUI"
        Description = "Ultimate Performance (Win10/11) or High Performance (Win7/8/8.1)."
        RiskLevel = "Safe"; RequiresRestart = $false; SupportedOS = $allOS; OsMinBuild = 0
        Check = { Test-ReacxPerformancePowerPlan }; Apply = { Enable-ReacxPerformancePowerPlan }; Revert = { Disable-ReacxPerformancePowerPlan }
    }))

    [void]$list.Add((New-Object PSObject -Property @{
        Id = "e_hibernation"; Name = "Disable Hibernation (powercfg /h off)"; Category = "EssentialUI"
        Description = "Removes hiberfil.sys to reclaim GBs on SSDs (skip if laptop hibernates)."
        RiskLevel = "Moderate"; RequiresRestart = $false; SupportedOS = $allOS; OsMinBuild = 0
        Check = { $h = Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Power" -Name "HibernateEnabled" -ErrorAction SilentlyContinue; ($h -and $h.HibernateEnabled -eq 0) }
        Apply = { if ($script:ReacxState.DryRun) { Write-ReacxLog "Would run powercfg /hibernate off" "DRYRUN" } else { & powercfg.exe /hibernate off | Out-Null } }
        Revert = { if ($script:ReacxState.DryRun) { Write-ReacxLog "Would run powercfg /hibernate on" "DRYRUN" } else { & powercfg.exe /hibernate on | Out-Null } }
    }))

    [void]$list.Add((New-ReacxRuleTweak -Id "e_aero_shake" -Name "Disable Aero Shake" -Category "EssentialUI" `
        -Description "Stops dragging a window from minimizing background windows." -RiskLevel "Safe" -SupportedOS $allOS `
        -Registry @(@{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; Name = "DisallowShaking"; Type = "DWord"; Value = 1; OriginalValue = 0 })))

    [void]$list.Add((New-Object PSObject -Property @{
        Id = "e_classic_ctx"; Name = "Restore Win11 Classic Context Menu"; Category = "EssentialUI"
        Description = "Restores full classic right-click menu on Windows 11."
        RiskLevel = "Safe"; RequiresRestart = $false; SupportedOS = $win11Only; OsMinBuild = 22000
        Check = { Test-Path -LiteralPath "HKCU:\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32" }
        Apply = { Set-ReacxRegValue -Path "HKCU:\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32" -Name "(Default)" -Type "String" -Value "" | Out-Null }
        Revert = { if ($script:ReacxState.DryRun) { Write-ReacxLog "Would delete Win11 context menu override" "DRYRUN" } elseif (Test-Path "HKCU:\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}") { Remove-Item "HKCU:\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}" -Recurse -Force } }
    }))

    [void]$list.Add((New-ReacxRuleTweak -Id "e_taskbar_left" -Name "Align Win11 Taskbar Left" -Category "EssentialUI" `
        -Description "Moves Start & taskbar icons to bottom-left on Windows 11." -RiskLevel "Safe" -SupportedOS $win11Only -OsMinBuild 22000 `
        -Registry @(@{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; Name = "TaskbarAl"; Type = "DWord"; Value = 0; OriginalValue = 1 })))

    [void]$list.Add((New-ReacxRuleTweak -Id "e_end_task" -Name "Enable Taskbar End Task (Win11)" -Category "EssentialUI" `
        -Description "Adds End Task to taskbar icon right-click menu." -RiskLevel "Safe" -SupportedOS $win11Only -OsMinBuild 22000 `
        -Registry @(@{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced\TaskbarDeveloperSettings"; Name = "TaskbarEndTask"; Type = "DWord"; Value = 1; OriginalValue = 0 })))

    [void]$list.Add((New-ReacxRuleTweak -Id "e_dark_mode" -Name "Enable Dark Mode (System & Apps)" -Category "EssentialUI" `
        -Description "Turns on Windows 10/11 system and application Dark Mode." -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"; Name = "AppsUseLightTheme"; Type = "DWord"; Value = 0; OriginalValue = 1 },
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"; Name = "SystemUsesLightTheme"; Type = "DWord"; Value = 0; OriginalValue = 1 }
        )))

    # --- Column 2: Privacy & Telemetry ---
    [void]$list.Add((New-ReacxRuleTweak -Id "p_telemetry" -Name "Disable Windows Telemetry & DiagTrack" -Category "PrivacyTelemetry" `
        -Description "Sets AllowTelemetry=0 and disables DiagTrack / dmwappushservice." -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection"; Name = "AllowTelemetry"; Type = "DWord"; Value = 0; OriginalValue = "__DELETE__" },
            @{ Path = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\DataCollection"; Name = "AllowTelemetry"; Type = "DWord"; Value = 0; OriginalValue = 3 }
        ) `
        -Services @(
            @{ Name = "DiagTrack"; StartupType = "Disabled"; OriginalStartupType = "Automatic" },
            @{ Name = "dmwappushservice"; StartupType = "Disabled"; OriginalStartupType = "Manual" }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "p_ceip_tasks" -Name "Disable CEIP & Telemetry Scheduled Tasks" -Category "PrivacyTelemetry" `
        -Description "Disables Consolidator, KernelCeipTask, UsbCeip, Compatibility Appraiser & ProgramDataUpdater via schtasks (Win7-11)." -RiskLevel "Safe" -SupportedOS $allOS `
        -Registry @(@{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\SQMClient\Windows"; Name = "CEIPEnable"; Type = "DWord"; Value = 0; OriginalValue = "__DELETE__" }) `
        -Tasks @(
            "\Microsoft\Windows\Customer Experience Improvement Program\Consolidator",
            "\Microsoft\Windows\Customer Experience Improvement Program\KernelCeipTask",
            "\Microsoft\Windows\Customer Experience Improvement Program\UsbCeip",
            "\Microsoft\Windows\Application Experience\Microsoft Compatibility Appraiser",
            "\Microsoft\Windows\Application Experience\ProgramDataUpdater"
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "p_consumer" -Name "Disable Consumer Features & Suggested Apps" -Category "PrivacyTelemetry" `
        -Description "Blocks silent Store app installs and Start suggestions." -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent"; Name = "DisableWindowsConsumerFeatures"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" },
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"; Name = "SilentInstalledAppsEnabled"; Type = "DWord"; Value = 0; OriginalValue = 1 },
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"; Name = "SystemPaneSuggestionsEnabled"; Type = "DWord"; Value = 0; OriginalValue = 1 }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "p_adv_id" -Name "Disable Advertising ID" -Category "PrivacyTelemetry" `
        -Description "Stops apps from using your Windows advertising identifier." -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(@{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo"; Name = "Enabled"; Type = "DWord"; Value = 0; OriginalValue = 1 })))

    [void]$list.Add((New-ReacxRuleTweak -Id "p_tailored" -Name "Disable Tailored Experiences" -Category "PrivacyTelemetry" `
        -Description "Stops diagnostic-based personalized tips and ads." -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(@{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Privacy"; Name = "TailoredExperiencesWithDiagnosticDataEnabled"; Type = "DWord"; Value = 0; OriginalValue = 1 })))

    [void]$list.Add((New-ReacxRuleTweak -Id "p_activity" -Name "Disable Activity History & Cloud Sync" -Category "PrivacyTelemetry" `
        -Description "Stops Timeline activity logging and cloud uploads." -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System"; Name = "EnableActivityFeed"; Type = "DWord"; Value = 0; OriginalValue = "__DELETE__" },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System"; Name = "PublishUserActivities"; Type = "DWord"; Value = 0; OriginalValue = "__DELETE__" },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System"; Name = "UploadUserActivities"; Type = "DWord"; Value = 0; OriginalValue = "__DELETE__" }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "p_bing" -Name "Disable Bing Web Search in Start" -Category "PrivacyTelemetry" `
        -Description "Keeps Start menu search local and instant." -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKCU:\Software\Policies\Microsoft\Windows\Explorer"; Name = "DisableSearchBoxSuggestions"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" },
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Search"; Name = "BingSearchEnabled"; Type = "DWord"; Value = 0; OriginalValue = 1 }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "p_copilot" -Name "Disable Copilot & Recall AI" -Category "PrivacyTelemetry" `
        -Description "Disables Windows Copilot and Recall AI analysis policies." -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKCU:\Software\Policies\Microsoft\Windows\WindowsCopilot"; Name = "TurnOffWindowsCopilot"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot"; Name = "TurnOffWindowsCopilot"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI"; Name = "DisableAIDataAnalysis"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "p_widgets" -Name "Disable Widgets & News Feed" -Category "PrivacyTelemetry" `
        -Description "Turns off taskbar Widgets / News & Interests background WebView2." -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Dsh"; Name = "AllowNewsAndInterests"; Type = "DWord"; Value = 0; OriginalValue = "__DELETE__" },
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; Name = "TaskbarDa"; Type = "DWord"; Value = 0; OriginalValue = 1 }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "p_lockscreen" -Name "Disable Lock Screen Tips & Ads" -Category "PrivacyTelemetry" `
        -Description "Removes lock screen fun facts, ads, and Spotlight overlays." -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"; Name = "RotatingLockScreenOverlayEnabled"; Type = "DWord"; Value = 0; OriginalValue = 1 },
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"; Name = "SubscribedContent-338387Enabled"; Type = "DWord"; Value = 0; OriginalValue = 1 }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "p_win78_nags" -Name "Disable Win7/8 Upgrade Nags & Gadgets" -Category "PrivacyTelemetry" `
        -Description "Blocks legacy GWX upgrade popups and Sidebar gadgets on Windows 7/8/8.1." -RiskLevel "Safe" -SupportedOS $win78 `
        -Registry @(
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\GWX"; Name = "DisableGWX"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate"; Name = "DisableOSUpgrade"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" },
            @{ Path = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Windows\Sidebar"; Name = "TurnOffSidebar"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" }
        )))

    # --- Column 3: Gaming, Network & Services ---
    [void]$list.Add((New-Object PSObject -Property @{
        Id = "g_mouse_raw"; Name = "Disable Mouse Acceleration (Raw 1:1)"; Category = "GamingNetworkServices"
        Description = "Disables Enhance Pointer Precision & sets flat 1:1 mouse curve."
        RiskLevel = "Safe"; RequiresRestart = $false; SupportedOS = $allOS; OsMinBuild = 0
        Check = { (Test-ReacxRegValue "HKCU:\Control Panel\Mouse" "MouseSpeed" "0" "String") -and (Test-ReacxRegValue "HKCU:\Control Panel\Mouse" "MouseThreshold1" "0" "String") }
        Apply = { Enable-ReacxRawMouse }; Revert = { Disable-ReacxRawMouse }
    }))

    [void]$list.Add((New-ReacxRuleTweak -Id "g_gamemode" -Name "Enable Windows Game Mode" -Category "GamingNetworkServices" `
        -Description "Prioritizes active game threads and prevents background update interrupts." -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKCU:\Software\Microsoft\GameBar"; Name = "AllowAutoGameMode"; Type = "DWord"; Value = 1; OriginalValue = 1 },
            @{ Path = "HKCU:\Software\Microsoft\GameBar"; Name = "AutoGameModeEnabled"; Type = "DWord"; Value = 1; OriginalValue = 0 }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "g_gamedvr" -Name "Disable Xbox Game Bar & Game DVR" -Category "GamingNetworkServices" `
        -Description "Stops background Game DVR capture hooks that cause micro-stutter." -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(
            @{ Path = "HKCU:\System\GameConfigStore"; Name = "GameDVR_Enabled"; Type = "DWord"; Value = 0; OriginalValue = 1 },
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR"; Name = "AppCaptureEnabled"; Type = "DWord"; Value = 0; OriginalValue = 1 },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR"; Name = "AllowGameDVR"; Type = "DWord"; Value = 0; OriginalValue = "__DELETE__" }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "g_hags" -Name "Enable GPU Scheduling (HAGS)" -Category "GamingNetworkServices" `
        -Description "Hardware-Accelerated GPU Scheduling (Win10 2004+ / Win11)." -RiskLevel "Safe" -RequiresRestart $true -SupportedOS $win10Plus -OsMinBuild 19041 `
        -Registry @(@{ Path = "HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers"; Name = "HwSchMode"; Type = "DWord"; Value = 2; OriginalValue = 1 })))

    [void]$list.Add((New-ReacxRuleTweak -Id "g_mmcss" -Name "MMCSS Gaming Priority & Responsiveness" -Category "GamingNetworkServices" `
        -Description "Sets Multimedia Class Scheduler Games task to High GPU/CPU/IO priority." -RiskLevel "Moderate" -SupportedOS $allOS `
        -Registry @(
            @{ Path = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile"; Name = "SystemResponsiveness"; Type = "DWord"; Value = 0; OriginalValue = 20 },
            @{ Path = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile"; Name = "NetworkThrottlingIndex"; Type = "DWord"; Value = -1; OriginalValue = 10 },
            @{ Path = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games"; Name = "Priority"; Type = "DWord"; Value = 6; OriginalValue = 2 },
            @{ Path = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games"; Name = "Scheduling Category"; Type = "String"; Value = "High"; OriginalValue = "Medium" }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "g_win32prio" -Name "Win32PrioritySeparation (0x26 Boost)" -Category "GamingNetworkServices" `
        -Description "Short variable CPU quantums with high foreground game boost." -RiskLevel "Moderate" -SupportedOS $allOS `
        -Registry @(@{ Path = "HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl"; Name = "Win32PrioritySeparation"; Type = "DWord"; Value = 38; OriginalValue = 2 })))

    [void]$list.Add((New-Object PSObject -Property @{
        Id = "g_nagle"; Name = "Disable Nagle's Algorithm (TCPNoDelay)"; Category = "GamingNetworkServices"
        Description = "ADVANCED: Disables TCP coalescing on active IPv4 NICs for lower packet delay."
        RiskLevel = "Advanced"; RequiresRestart = $false; SupportedOS = $allOS; OsMinBuild = 0
        Check = {
            $ps = Get-ReacxActiveNicPaths
            if (-not $ps -or $ps.Count -eq 0) { return $false }
            foreach ($p in $ps) { if (-not ((Test-ReacxRegValue $p "TcpAckFrequency" 1 "DWord") -and (Test-ReacxRegValue $p "TCPNoDelay" 1 "DWord"))) { return $false } }
            return $true
        }
        Apply = {
            foreach ($p in (Get-ReacxActiveNicPaths)) {
                Set-ReacxRegValue -Path $p -Name "TcpAckFrequency" -Type "DWord" -Value 1 | Out-Null
                Set-ReacxRegValue -Path $p -Name "TCPNoDelay" -Type "DWord" -Value 1 | Out-Null
            }
        }
        Revert = {
            foreach ($p in (Get-ReacxActiveNicPaths)) {
                Remove-ReacxRegValue -Path $p -Name "TcpAckFrequency" | Out-Null
                Remove-ReacxRegValue -Path $p -Name "TCPNoDelay" | Out-Null
            }
        }
    }))

    [void]$list.Add((New-ReacxRuleTweak -Id "g_do_p2p" -Name "Disable Delivery Optimization P2P" -Category "GamingNetworkServices" `
        -Description "Stops Windows Update P2P uploads (DODownloadMode=0) that spike ping." -RiskLevel "Safe" -SupportedOS $win10Plus `
        -Registry @(@{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization"; Name = "DODownloadMode"; Type = "DWord"; Value = 0; OriginalValue = "__DELETE__" })))

    [void]$list.Add((New-ReacxRuleTweak -Id "g_startup_delay" -Name "Remove App Startup Delay" -Category "GamingNetworkServices" `
        -Description "Sets StartupDelayInMSec=0 so desktop startup apps launch faster." -RiskLevel "Safe" -SupportedOS $win8Plus `
        -Registry @(@{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Serialize"; Name = "StartupDelayInMSec"; Type = "DWord"; Value = 0; OriginalValue = "__DELETE__" })))

    [void]$list.Add((New-ReacxRuleTweak -Id "g_services_manual" -Name "Set Safe Optional Services to Manual" -Category "GamingNetworkServices" `
        -Description "Switches DiagTrack, dmwappushservice, MapsBroker, RetailDemo, WerSvc & Fax to Manual." -RiskLevel "Safe" -SupportedOS $allOS `
        -Services @(
            @{ Name = "DiagTrack"; StartupType = "Manual"; OriginalStartupType = "Automatic" },
            @{ Name = "dmwappushservice"; StartupType = "Manual"; OriginalStartupType = "Manual" },
            @{ Name = "MapsBroker"; StartupType = "Manual"; OriginalStartupType = "Automatic" },
            @{ Name = "RetailDemo"; StartupType = "Manual"; OriginalStartupType = "Manual" },
            @{ Name = "WerSvc"; StartupType = "Manual"; OriginalStartupType = "Manual" },
            @{ Name = "Fax"; StartupType = "Manual"; OriginalStartupType = "Manual" }
        )))

    [void]$list.Add((New-ReacxRuleTweak -Id "g_sysmain" -Name "Disable SysMain / Superfetch (SSD)" -Category "GamingNetworkServices" `
        -Description "Reduces background disk/RAM preloading on NVMe/SSD systems." -RiskLevel "Safe" -SupportedOS $allOS `
        -Services @(@{ Name = "SysMain"; StartupType = "Disabled"; OriginalStartupType = "Automatic" })))

    # --- NVIDIA & AMD GPU Tweaks (GpuTweaks) ---
    [void]$list.Add((New-Object PSObject -Property @{
        Id = "gpu_nv_telemetry"; Name = "[NVIDIA] Disable NVIDIA Telemetry & Tasks"; Category = "GpuTweaks"
        Description = "Disables NvTelemetryContainer service and NvTmRep/NvTmMon scheduled tasks (safe no-op if no NVIDIA driver)."
        RiskLevel = "Safe"; RequiresRestart = $false; SupportedOS = $allOS; OsMinBuild = 0
        Check = {
            $svc = Get-Service -Name "NvTelemetryContainer" -ErrorAction SilentlyContinue
            if (-not $svc) { return $true }
            return (Test-ReacxServiceStartup -Name "NvTelemetryContainer" -ExpectedStartupType "Disabled")
        }
        Apply = {
            Set-ReacxServiceStartup -Name "NvTelemetryContainer" -StartupType "Disabled" | Out-Null
            foreach ($tn in @("\NvTmRep_CrashReport1_{B2FE1952-0186-46C3-BAEC-A80AA35AC5B8}", "\NvTmRep_CrashReport2_{B2FE1952-0186-46C3-BAEC-A80AA35AC5B8}", "\NvTmMon_{B2FE1952-0186-46C3-BAEC-A80AA35AC5B8}")) {
                Set-ReacxScheduledTask -FullTaskName $tn -Action "Disable" | Out-Null
            }
        }
        Revert = {
            Set-ReacxServiceStartup -Name "NvTelemetryContainer" -StartupType "Automatic" | Out-Null
            foreach ($tn in @("\NvTmRep_CrashReport1_{B2FE1952-0186-46C3-BAEC-A80AA35AC5B8}", "\NvTmRep_CrashReport2_{B2FE1952-0186-46C3-BAEC-A80AA35AC5B8}", "\NvTmMon_{B2FE1952-0186-46C3-BAEC-A80AA35AC5B8}")) {
                Set-ReacxScheduledTask -FullTaskName $tn -Action "Enable" | Out-Null
            }
        }
    }))

    [void]$list.Add((New-Object PSObject -Property @{
        Id = "gpu_nv_powermizer"; Name = "[NVIDIA] PowerMizer Prefer Maximum Performance"; Category = "GpuTweaks"
        Description = "Sets PowerMizerEnable=1, PowerMizerLevel=1, PerfLevelSrc=0x2222 on NVIDIA adapter registry keys to reduce clock-ramp stutter."
        RiskLevel = "Moderate"; RequiresRestart = $true; SupportedOS = $allOS; OsMinBuild = 0
        Check = {
            $ps = Get-ReacxDisplayAdapterRegPaths -VendorRegex 'NVIDIA'
            if (-not $ps -or $ps.Count -eq 0) { return $false }
            foreach ($p in $ps) { if (-not ((Test-ReacxRegValue $p "PowerMizerEnable" 1 "DWord") -and (Test-ReacxRegValue $p "PowerMizerLevel" 1 "DWord"))) { return $false } }
            return $true
        }
        Apply = {
            $ps = Get-ReacxDisplayAdapterRegPaths -VendorRegex 'NVIDIA'
            if (-not $ps -or $ps.Count -eq 0) { Write-ReacxLog "No NVIDIA display adapter registry key found; skipped." "WARN"; return }
            foreach ($p in $ps) {
                Set-ReacxRegValue -Path $p -Name "PerfLevelSrc" -Type "DWord" -Value 8738 | Out-Null
                Set-ReacxRegValue -Path $p -Name "PowerMizerEnable" -Type "DWord" -Value 1 | Out-Null
                Set-ReacxRegValue -Path $p -Name "PowerMizerLevel" -Type "DWord" -Value 1 | Out-Null
                Set-ReacxRegValue -Path $p -Name "PowerMizerLevelAC" -Type "DWord" -Value 1 | Out-Null
            }
        }
        Revert = {
            foreach ($p in (Get-ReacxDisplayAdapterRegPaths -VendorRegex 'NVIDIA')) {
                Remove-ReacxRegValue -Path $p -Name "PerfLevelSrc" | Out-Null
                Remove-ReacxRegValue -Path $p -Name "PowerMizerEnable" | Out-Null
                Remove-ReacxRegValue -Path $p -Name "PowerMizerLevel" | Out-Null
                Remove-ReacxRegValue -Path $p -Name "PowerMizerLevelAC" | Out-Null
            }
        }
    }))

    [void]$list.Add((New-Object PSObject -Property @{
        Id = "gpu_nv_pstate"; Name = "[NVIDIA] Disable Dynamic P-State (Force P0 Boost)"; Category = "GpuTweaks"
        Description = "ADVANCED: Sets DisableDynamicPstate=1 on NVIDIA driver key to prevent idle P-state drops mid-game (higher idle wattage)."
        RiskLevel = "Advanced"; RequiresRestart = $true; SupportedOS = $allOS; OsMinBuild = 0
        Check = {
            $ps = Get-ReacxDisplayAdapterRegPaths -VendorRegex 'NVIDIA'
            if (-not $ps -or $ps.Count -eq 0) { return $false }
            foreach ($p in $ps) { if (-not (Test-ReacxRegValue $p "DisableDynamicPstate" 1 "DWord")) { return $false } }
            return $true
        }
        Apply = {
            $ps = Get-ReacxDisplayAdapterRegPaths -VendorRegex 'NVIDIA'
            if (-not $ps -or $ps.Count -eq 0) { Write-ReacxLog "No NVIDIA adapter found; skipped." "WARN"; return }
            foreach ($p in $ps) { Set-ReacxRegValue -Path $p -Name "DisableDynamicPstate" -Type "DWord" -Value 1 | Out-Null }
        }
        Revert = {
            foreach ($p in (Get-ReacxDisplayAdapterRegPaths -VendorRegex 'NVIDIA')) { Remove-ReacxRegValue -Path $p -Name "DisableDynamicPstate" | Out-Null }
        }
    }))

    [void]$list.Add((New-ReacxRuleTweak -Id "gpu_nv_ansel" -Name "[NVIDIA] Disable NVIDIA Ansel Overlay" -Category "GpuTweaks" `
        -Description "Disables Ansel photo overlay hooks (Ansel\Enable=0) if unused." -RiskLevel "Safe" -SupportedOS $allOS `
        -Registry @(@{ Path = "HKLM:\SOFTWARE\NVIDIA Corporation\Global\Ansel"; Name = "Enable"; Type = "DWord"; Value = 0; OriginalValue = 1 })))

    [void]$list.Add((New-Object PSObject -Property @{
        Id = "gpu_amd_ulps"; Name = "[AMD] Disable AMD ULPS (Ultra Low Power State)"; Category = "GpuTweaks"
        Description = "Sets EnableUlps=0 on AMD Radeon adapter registry keys to eliminate sleep/idle wake stutters and clock drops."
        RiskLevel = "Moderate"; RequiresRestart = $true; SupportedOS = $allOS; OsMinBuild = 0
        Check = {
            $ps = Get-ReacxDisplayAdapterRegPaths -VendorRegex 'AMD|Radeon|ATI'
            if (-not $ps -or $ps.Count -eq 0) { return $false }
            foreach ($p in $ps) { if (-not (Test-ReacxRegValue $p "EnableUlps" 0 "DWord")) { return $false } }
            return $true
        }
        Apply = {
            $ps = Get-ReacxDisplayAdapterRegPaths -VendorRegex 'AMD|Radeon|ATI'
            if (-not $ps -or $ps.Count -eq 0) { Write-ReacxLog "No AMD Radeon adapter registry key found; skipped." "WARN"; return }
            foreach ($p in $ps) {
                Set-ReacxRegValue -Path $p -Name "EnableUlps" -Type "DWord" -Value 0 | Out-Null
                Set-ReacxRegValue -Path $p -Name "EnableUlps_NA" -Type "String" -Value "0" | Out-Null
            }
        }
        Revert = {
            foreach ($p in (Get-ReacxDisplayAdapterRegPaths -VendorRegex 'AMD|Radeon|ATI')) {
                Set-ReacxRegValue -Path $p -Name "EnableUlps" -Type "DWord" -Value 1 | Out-Null
            }
        }
    }))

    [void]$list.Add((New-ReacxRuleTweak -Id "gpu_amd_telemetry" -Name "[AMD] Disable AMD Crash Defender & UEP Telemetry" -Category "GpuTweaks" `
        -Description "Sets AMD Crash Defender Service to Manual and disables AMD User Experience telemetry policy (safe no-op if no AMD GPU)." `
        -RiskLevel "Safe" -SupportedOS $allOS `
        -Registry @(@{ Path = "HKLM:\SOFTWARE\AMD\CN"; Name = "CollectUsageData"; Type = "DWord"; Value = 0; OriginalValue = "__DELETE__" }) `
        -Services @(@{ Name = "AMD Crash Defender Service"; StartupType = "Manual"; OriginalStartupType = "Automatic" })))

    [void]$list.Add((New-Object PSObject -Property @{
        Id = "gpu_msi_mode"; Name = "[All GPUs] Enable GPU PCIe MSI Mode"; Category = "GpuTweaks"
        Description = "Enables Message Signaled Interrupts (MSISupported=1) on physical PCI GPUs to reduce DPC/ISR interrupt latency."
        RiskLevel = "Moderate"; RequiresRestart = $true; SupportedOS = $allOS; OsMinBuild = 0
        Check = {
            $gpuInfo = Get-ReacxGpuSummary
            if (-not $gpuInfo.PciGpus -or $gpuInfo.PciGpus.Count -eq 0) { return $false }
            foreach ($g in $gpuInfo.PciGpus) {
                $mp = "HKLM:\SYSTEM\CurrentControlSet\Enum\$($g.PNPDeviceID)\Device Parameters\Interrupt Management\MessageSignaledInterruptProperties"
                if (-not (Test-ReacxRegValue $mp "MSISupported" 1 "DWord")) { return $false }
            }
            return $true
        }
        Apply = {
            $gpuInfo = Get-ReacxGpuSummary
            foreach ($g in $gpuInfo.PciGpus) {
                $mp = "HKLM:\SYSTEM\CurrentControlSet\Enum\$($g.PNPDeviceID)\Device Parameters\Interrupt Management\MessageSignaledInterruptProperties"
                Set-ReacxRegValue -Path $mp -Name "MSISupported" -Type "DWord" -Value 1 | Out-Null
            }
        }
        Revert = {
            $gpuInfo = Get-ReacxGpuSummary
            foreach ($g in $gpuInfo.PciGpus) {
                $mp = "HKLM:\SYSTEM\CurrentControlSet\Enum\$($g.PNPDeviceID)\Device Parameters\Interrupt Management\MessageSignaledInterruptProperties"
                if (Test-Path -LiteralPath $mp) { Set-ReacxRegValue -Path $mp -Name "MSISupported" -Type "DWord" -Value 0 | Out-Null }
            }
        }
    }))

    [void]$list.Add((New-ReacxRuleTweak -Id "gpu_mpo_off" -Name "[All GPUs] Disable Multi-Plane Overlay (MPO)" -Category "GpuTweaks" `
        -Description "Sets OverlayTestMode=5 on DWM; fixes NVIDIA & AMD black screens, flicker, and dual-monitor/VRR stutter." `
        -RiskLevel "Moderate" -RequiresRestart $true -SupportedOS $win10Plus `
        -Registry @(@{ Path = "HKLM:\SOFTWARE\Microsoft\Windows\Dwm"; Name = "OverlayTestMode"; Type = "DWord"; Value = 5; OriginalValue = "__DELETE__" })))

    # --- Windows 7-Only Tweaks (Win7Tweaks: included strictly in Windows 7 Edition) ---
    $curEd = if ($script:ReacxState -and $script:ReacxState.Edition) { $script:ReacxState.Edition } elseif ($ReacxState -and $ReacxState.Edition) { $ReacxState.Edition } else { "Win7" }
    if ($curEd -eq "Win7") {
        $win7Only = @("Win7")

        [void]$list.Add((New-ReacxRuleTweak -Id "w7_aero_off" -Name "[Win7 Only] Disable Aero Glass & Peek Transparency" -Category "Win7Tweaks" `
            -Description "Disables Aero glass transparency, Aero Peek, and thumbnail hibernation on Windows 7 to reduce DWM GPU overhead." `
            -RiskLevel "Safe" -SupportedOS $win7Only `
            -Registry @(
                @{ Path = "HKCU:\Software\Microsoft\Windows\DWM"; Name = "ColorizationOpaqueBlend"; Type = "DWord"; Value = 1; OriginalValue = 0 },
                @{ Path = "HKCU:\Software\Microsoft\Windows\DWM"; Name = "EnableAeroPeek"; Type = "DWord"; Value = 0; OriginalValue = 1 },
                @{ Path = "HKCU:\Software\Microsoft\Windows\DWM"; Name = "AlwaysHibernateThumbnails"; Type = "DWord"; Value = 0; OriginalValue = 1 }
            )))

        [void]$list.Add((New-ReacxRuleTweak -Id "w7_tls12_crypto" -Name "[Win7 Only] Enable TLS 1.2 Strong Crypto (.NET & WinHTTP)" -Category "Win7Tweaks" `
            -Description "Enables SchUseStrongCrypto=1 for .NET 2/4 and DefaultSecureProtocols=0xA80 so Win7 HTTPS tools (Chocolatey/GitHub) work reliably." `
            -RiskLevel "Safe" -RequiresRestart $true -SupportedOS $win7Only `
            -Registry @(
                @{ Path = "HKLM:\SOFTWARE\Microsoft\.NETFramework\v4.0.30319"; Name = "SchUseStrongCrypto"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" },
                @{ Path = "HKLM:\SOFTWARE\Wow6432Node\Microsoft\.NETFramework\v4.0.30319"; Name = "SchUseStrongCrypto"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" },
                @{ Path = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Internet Settings\WinHttp"; Name = "DefaultSecureProtocols"; Type = "DWord"; Value = 2688; OriginalValue = "__DELETE__" },
                @{ Path = "HKLM:\SOFTWARE\Wow6432Node\Microsoft\Windows\CurrentVersion\Internet Settings\WinHttp"; Name = "DefaultSecureProtocols"; Type = "DWord"; Value = 2688; OriginalValue = "__DELETE__" }
            )))

        [void]$list.Add((New-ReacxRuleTweak -Id "w7_eos_nags_off" -Name "[Win7 Only] Disable Windows 7 End-of-Support & GWX Popups" -Category "Win7Tweaks" `
            -Description "Stops Windows 7 full-screen End-of-Support banner (DiscontinueEOS=1) and legacy Get Windows 10 upgrade nags." `
            -RiskLevel "Safe" -SupportedOS $win7Only `
            -Registry @(
                @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\EOSNotify"; Name = "DiscontinueEOS"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" },
                @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate"; Name = "DisableOSUpgrade"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" },
                @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\GWX"; Name = "DisableGWX"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" }
            )))

        [void]$list.Add((New-ReacxRuleTweak -Id "w7_gadgets_off" -Name "[Win7 Only] Disable Desktop Gadgets & Sidebar" -Category "Win7Tweaks" `
            -Description "Applies TurnOffSidebar=1 policy to disable Windows 7 Desktop Gadgets engine and free idle RAM." `
            -RiskLevel "Safe" -SupportedOS $win7Only `
            -Registry @(@{ Path = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Windows\Sidebar"; Name = "TurnOffSidebar"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" })))

        [void]$list.Add((New-ReacxRuleTweak -Id "w7_homegroup_wmc_off" -Name "[Win7 Only] Disable HomeGroup & Windows Media Center Services" -Category "Win7Tweaks" `
            -Description "Disables HomeGroupListener, HomeGroupProvider, ehSched & ehRecvr services legacy to Windows 7." `
            -RiskLevel "Safe" -SupportedOS $win7Only `
            -Services @(
                @{ Name = "HomeGroupListener"; StartupType = "Disabled"; OriginalStartupType = "Manual" },
                @{ Name = "HomeGroupProvider"; StartupType = "Disabled"; OriginalStartupType = "Manual" },
                @{ Name = "ehSched"; StartupType = "Disabled"; OriginalStartupType = "Manual" },
                @{ Name = "ehRecvr"; StartupType = "Disabled"; OriginalStartupType = "Manual" }
            )))

        [void]$list.Add((New-ReacxRuleTweak -Id "w7_readyboost_off" -Name "[Win7 Only] Disable Windows 7 ReadyBoost (EMDMgmt)" -Category "Win7Tweaks" `
            -Description "Disables legacy Windows 7 ReadyBoost USB/flash caching service (EMDMgmt) when running on SATA/NVMe SSDs." `
            -RiskLevel "Safe" -SupportedOS $win7Only `
            -Services @(@{ Name = "EMDMgmt"; StartupType = "Disabled"; OriginalStartupType = "Automatic" })))

        [void]$list.Add((New-ReacxRuleTweak -Id "w7_desktop_comp_menu" -Name "[Win7 Only] Classic Zero-Animation Windows & Menu Tweaks" -Category "Win7Tweaks" `
            -Description "Disables window minimize/maximize animations (MinAnimate=0) and network Thumbs.db caching on Windows 7." `
            -RiskLevel "Safe" -SupportedOS $win7Only `
            -Registry @(
                @{ Path = "HKCU:\Control Panel\Desktop\WindowMetrics"; Name = "MinAnimate"; Type = "String"; Value = "0"; OriginalValue = "1" },
                @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; Name = "DisableThumbnailCache"; Type = "DWord"; Value = 1; OriginalValue = 0 }
            )))

        [void]$list.Add((New-ReacxRuleTweak -Id "w7_usb_suspend_off" -Name "[Win7 Only] Disable Win7 USB Selective Suspend Driver Idle" -Category "Win7Tweaks" `
            -Description "Sets DisableSelectiveSuspend=1 under Win7 USB service parameters to prevent mouse/DAC USB power drops." `
            -RiskLevel "Moderate" -RequiresRestart $true -SupportedOS $win7Only `
            -Registry @(@{ Path = "HKLM:\SYSTEM\CurrentControlSet\Services\USB"; Name = "DisableSelectiveSuspend"; Type = "DWord"; Value = 1; OriginalValue = "__DELETE__" })))
    }

    # ==========================================================================
    # USER EXTRA TWEAKS HOOK - Paste or append custom tweaks below!
    # ==========================================================================
    # Example:
    # [void]$list.Add((New-ReacxRuleTweak -Id "custom_1" -Name "My Custom Tweak" `
    #     -Category "GamingNetworkServices" -Description "Custom description" `
    #     -RiskLevel "Safe" -SupportedOS @("Win10","Win11") `
    #     -Registry @(@{ Path="HKCU:\Software\..."; Name="Key"; Type="DWord"; Value=1; OriginalValue=0 })))

    return ,$list.ToArray()
}

function Get-ReacxPresetIds {
    param([string]$PresetName)
    switch ($PresetName) {
        "Gaming" {
            return @(
                "e_file_ext", "e_sticky_keys", "e_menu_delay", "e_visual_fx", "e_power_plan", "e_dark_mode", "e_end_task",
                "p_telemetry", "p_ceip_tasks", "p_consumer", "p_adv_id", "p_tailored", "p_activity", "p_bing", "p_copilot", "p_widgets", "p_lockscreen", "p_win78_nags",
                "g_mouse_raw", "g_gamemode", "g_gamedvr", "g_hags", "g_mmcss", "g_win32prio", "g_nagle", "g_do_p2p", "g_startup_delay", "g_services_manual", "g_sysmain",
                "gpu_nv_telemetry", "gpu_amd_telemetry", "gpu_msi_mode"
            )
        }
        "Standard" {
            return @(
                "e_file_ext", "e_sticky_keys", "e_dark_mode", "e_end_task",
                "p_telemetry", "p_ceip_tasks", "p_consumer", "p_adv_id", "p_tailored", "p_activity", "p_bing", "p_copilot", "p_widgets", "p_win78_nags",
                "g_gamemode", "g_gamedvr", "g_hags", "g_do_p2p", "g_startup_delay", "g_services_manual"
            )
        }
        "Minimal" {
            return @("e_file_ext", "e_sticky_keys", "p_telemetry", "p_ceip_tasks", "p_consumer", "p_adv_id", "p_bing")
        }
        default { return @() }
    }
}

function Test-ReacxTweakSupported {
    param($Tweak, $OsInfo)
    if (-not $OsInfo) { $OsInfo = Get-ReacxOsInfo }
    if ($Tweak.SupportedOS -and @($Tweak.SupportedOS).Count -gt 0) {
        if (@($Tweak.SupportedOS) -notcontains $OsInfo.OsKey) { return $false }
    }
    if ($Tweak.OsMinBuild -and ([int]$Tweak.OsMinBuild -gt 0)) {
        if ($OsInfo.Build -lt [int]$Tweak.OsMinBuild) { return $false }
    }
    return $true
}

function Get-ReacxTweakStatus {
    param($Tweak, $OsInfo)
    if (-not (Test-ReacxTweakSupported -Tweak $Tweak -OsInfo $OsInfo)) { return "OS-Restricted" }
    try {
        $res = & $Tweak.Check $Tweak
        if ($res -is [string]) { return $res }
        if ($res) { return "Applied" } else { return "Default" }
    } catch {
        Write-ReacxLog "Status check failed for '$($Tweak.Id)': $($_.Exception.Message)" "WARN"
        return "Unknown"
    }
}

function Invoke-ReacxBatchTweaks {
    param([string[]]$TweakIds, $Catalog, [string]$Action = "Apply", [switch]$CreateRestorePoint)
    if ($CreateRestorePoint -and $Action -eq "Apply" -and -not $script:ReacxState.SkipRestore) {
        New-ReacxRestorePoint -Description "Reacx Pre-Tweak Backup" | Out-Null
    }
    $os = Get-ReacxOsInfo
    $map = @{}
    foreach ($t in $Catalog) { $map[$t.Id] = $t }
    $ok = 0; $fail = 0; $needsReboot = $false; $i = 0; $tot = @($TweakIds).Count
    foreach ($id in $TweakIds) {
        $i++
        if ($tot -gt 0) {
            $script:ReacxState.ProgressPct = [int](($i / $tot) * 100)
            $script:ReacxState.ProgressText = "$Action ($i/$tot): $id"
        }
        if (-not $map.ContainsKey($id)) { continue }
        $t = $map[$id]
        if (-not (Test-ReacxTweakSupported -Tweak $t -OsInfo $os)) { continue }
        try {
            if ($Action -eq "Apply") {
                Write-ReacxLog "Applying: $($t.Name)" "INFO"
                & $t.Apply $t
                Write-ReacxLog "Applied: $($t.Name)" "OK"
            } else {
                Write-ReacxLog "Undoing: $($t.Name)" "INFO"
                & $t.Revert $t
                Write-ReacxLog "Reverted: $($t.Name)" "OK"
            }
            $ok++
            if ($t.RequiresRestart) { $needsReboot = $true }
        } catch {
            Write-ReacxLog "Error on '$($t.Name)': $($_.Exception.Message)" "ERR"
            $fail++
        }
    }
    $script:ReacxState.ProgressPct = 100; $script:ReacxState.ProgressText = "Ready"
    Write-ReacxLog "Tweaks $Action finished: $ok succeeded, $fail failed." $(if ($fail -gt 0) { "WARN" } else { "OK" })
    if ($needsReboot -and $Action -eq "Apply") { Write-ReacxLog "Restart required for one or more applied tweaks." "WARN" }
}

# ==============================================================================
# SECTION 5: WPF XAML DEFINITION (WinUtil Dark + Reacx Red, .NET 3.5+ Safe)
# ==============================================================================

$script:ReacxXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Reacx"
        Width="1220" Height="760"
        MinWidth="980" MinHeight="620"
        WindowStartupLocation="CenterScreen"
        WindowStyle="None"
        ResizeMode="CanResize"
        Background="#121216"
        Foreground="#E5E7EB"
        FontFamily="Segoe UI">
    <Window.Resources>
        <Style TargetType="Button" x:Key="DarkBtn">
            <Setter Property="Background" Value="#1B1B22"/>
            <Setter Property="Foreground" Value="#F3F4F6"/>
            <Setter Property="BorderBrush" Value="#2C2C36"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="11,6"/>
            <Setter Property="FontSize" Value="12"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="bdr" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                                BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="5" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="bdr" Property="Background" Value="#262630"/>
                                <Setter TargetName="bdr" Property="BorderBrush" Value="#EF4444"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter TargetName="bdr" Property="Opacity" Value="0.4"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style TargetType="Button" x:Key="AccentRedBtn" BasedOn="{StaticResource DarkBtn}">
            <Setter Property="Background" Value="#DC2626"/>
            <Setter Property="BorderBrush" Value="#EF4444"/>
            <Setter Property="Foreground" Value="#FFFFFF"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="bdr" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                                BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="5" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="bdr" Property="Background" Value="#EF4444"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter TargetName="bdr" Property="Opacity" Value="0.4"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style TargetType="Button" x:Key="WinCaptionBtn">
            <Setter Property="Width" Value="40"/>
            <Setter Property="Height" Value="44"/>
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Foreground" Value="#9CA3AF"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="bdr" Background="{TemplateBinding Background}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="bdr" Property="Background" Value="#262630"/>
                                <Setter Property="Foreground" Value="#FFFFFF"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style TargetType="Button" x:Key="WinCloseBtn" BasedOn="{StaticResource WinCaptionBtn}">
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="bdr" Background="{TemplateBinding Background}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="bdr" Property="Background" Value="#DC2626"/>
                                <Setter Property="Foreground" Value="#FFFFFF"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style TargetType="RadioButton" x:Key="SidebarItem">
            <Setter Property="Foreground" Value="#9CA3AF"/>
            <Setter Property="FontSize" Value="13"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Margin" Value="0,1.5"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="RadioButton">
                        <Border x:Name="bdr" Background="Transparent" BorderBrush="Transparent" BorderThickness="3,0,0,0"
                                CornerRadius="0,5,5,0" Padding="13,10">
                            <ContentPresenter HorizontalAlignment="Left" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsChecked" Value="True">
                                <Setter Property="Foreground" Value="#FFFFFF"/>
                                <Setter TargetName="bdr" Property="BorderBrush" Value="#EF4444"/>
                                <Setter TargetName="bdr" Property="Background" Value="#1B1B22"/>
                            </Trigger>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter Property="Foreground" Value="#FCA5A5"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style TargetType="RadioButton" x:Key="PkgPill">
            <Setter Property="Foreground" Value="#D1D5DB"/>
            <Setter Property="FontSize" Value="12"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Margin" Value="0,0,6,0"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="RadioButton">
                        <Border x:Name="bdr" Background="#121216" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="5" Padding="12,6">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsChecked" Value="True">
                                <Setter Property="Foreground" Value="#FFFFFF"/>
                                <Setter TargetName="bdr" Property="Background" Value="#DC2626"/>
                                <Setter TargetName="bdr" Property="BorderBrush" Value="#EF4444"/>
                            </Trigger>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="bdr" Property="BorderBrush" Value="#EF4444"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter TargetName="bdr" Property="Opacity" Value="0.4"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style TargetType="CheckBox" x:Key="RedCheckBox">
            <Setter Property="Foreground" Value="#F3F4F6"/>
            <Setter Property="FontSize" Value="12"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="CheckBox">
                        <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                            <Border x:Name="box" Width="16" Height="16" CornerRadius="3" Background="#121216"
                                    BorderBrush="#4B4B5C" BorderThickness="1.5" Margin="0,0,7,0" VerticalAlignment="Center">
                                <Path x:Name="checkMark" Visibility="Collapsed" Stroke="#FFFFFF" StrokeThickness="2"
                                      Data="M 3,8 L 6.5,11.5 L 12.5,4.5"/>
                            </Border>
                            <ContentPresenter VerticalAlignment="Center"/>
                        </StackPanel>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsChecked" Value="True">
                                <Setter TargetName="box" Property="Background" Value="#DC2626"/>
                                <Setter TargetName="box" Property="BorderBrush" Value="#EF4444"/>
                                <Setter TargetName="checkMark" Property="Visibility" Value="Visible"/>
                            </Trigger>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="box" Property="BorderBrush" Value="#EF4444"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter TargetName="box" Property="Opacity" Value="0.35"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style TargetType="RepeatButton" x:Key="ReacxScrollPageBtn">
            <Setter Property="OverridesDefaultStyle" Value="True"/>
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Focusable" Value="False"/>
            <Setter Property="IsTabStop" Value="False"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="RepeatButton">
                        <Border Background="Transparent"/>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style TargetType="Thumb" x:Key="ReacxScrollThumb">
            <Setter Property="OverridesDefaultStyle" Value="True"/>
            <Setter Property="IsTabStop" Value="False"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Thumb">
                        <Border x:Name="ThumbRect" Background="#24242E" BorderBrush="#343442" BorderThickness="1" CornerRadius="4" Margin="1"/>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="ThumbRect" Property="Background" Value="#3A3A4A"/>
                                <Setter TargetName="ThumbRect" Property="BorderBrush" Value="#EF4444"/>
                            </Trigger>
                            <Trigger Property="IsDragging" Value="True">
                                <Setter TargetName="ThumbRect" Property="Background" Value="#DC2626"/>
                                <Setter TargetName="ThumbRect" Property="BorderBrush" Value="#EF4444"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style TargetType="ScrollBar">
            <Setter Property="OverridesDefaultStyle" Value="True"/>
            <Setter Property="SnapsToDevicePixels" Value="True"/>
            <Setter Property="Background" Value="#0C0C10"/>
            <Style.Triggers>
                <Trigger Property="Orientation" Value="Vertical">
                    <Setter Property="Width" Value="9"/>
                    <Setter Property="MinWidth" Value="9"/>
                    <Setter Property="Margin" Value="4,0,0,0"/>
                    <Setter Property="Template">
                        <Setter.Value>
                            <ControlTemplate TargetType="ScrollBar">
                                <Border Background="{TemplateBinding Background}" CornerRadius="4">
                                    <Track x:Name="PART_Track" IsDirectionReversed="True">
                                        <Track.DecreaseRepeatButton>
                                            <RepeatButton Command="ScrollBar.PageUpCommand" Style="{StaticResource ReacxScrollPageBtn}"/>
                                        </Track.DecreaseRepeatButton>
                                        <Track.Thumb>
                                            <Thumb Style="{StaticResource ReacxScrollThumb}"/>
                                        </Track.Thumb>
                                        <Track.IncreaseRepeatButton>
                                            <RepeatButton Command="ScrollBar.PageDownCommand" Style="{StaticResource ReacxScrollPageBtn}"/>
                                        </Track.IncreaseRepeatButton>
                                    </Track>
                                </Border>
                            </ControlTemplate>
                        </Setter.Value>
                    </Setter>
                </Trigger>
                <Trigger Property="Orientation" Value="Horizontal">
                    <Setter Property="Height" Value="9"/>
                    <Setter Property="MinHeight" Value="9"/>
                    <Setter Property="Margin" Value="0,4,0,0"/>
                    <Setter Property="Template">
                        <Setter.Value>
                            <ControlTemplate TargetType="ScrollBar">
                                <Border Background="{TemplateBinding Background}" CornerRadius="4">
                                    <Track x:Name="PART_Track" IsDirectionReversed="False">
                                        <Track.DecreaseRepeatButton>
                                            <RepeatButton Command="ScrollBar.PageLeftCommand" Style="{StaticResource ReacxScrollPageBtn}"/>
                                        </Track.DecreaseRepeatButton>
                                        <Track.Thumb>
                                            <Thumb Style="{StaticResource ReacxScrollThumb}"/>
                                        </Track.Thumb>
                                        <Track.IncreaseRepeatButton>
                                            <RepeatButton Command="ScrollBar.PageRightCommand" Style="{StaticResource ReacxScrollPageBtn}"/>
                                        </Track.IncreaseRepeatButton>
                                    </Track>
                                </Border>
                            </ControlTemplate>
                        </Setter.Value>
                    </Setter>
                </Trigger>
            </Style.Triggers>
        </Style>

        <Style TargetType="ScrollViewer">
            <Setter Property="OverridesDefaultStyle" Value="True"/>
            <Setter Property="SnapsToDevicePixels" Value="True"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ScrollViewer">
                        <Grid Background="{TemplateBinding Background}">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="Auto"/>
                            </Grid.ColumnDefinitions>
                            <Grid.RowDefinitions>
                                <RowDefinition Height="*"/>
                                <RowDefinition Height="Auto"/>
                            </Grid.RowDefinitions>
                            <ScrollContentPresenter x:Name="PART_ScrollContentPresenter" Grid.Row="0" Grid.Column="0"
                                                    CanContentScroll="{TemplateBinding CanContentScroll}"
                                                    Content="{TemplateBinding Content}"
                                                    ContentTemplate="{TemplateBinding ContentTemplate}"
                                                    Margin="{TemplateBinding Padding}"/>
                            <ScrollBar x:Name="PART_VerticalScrollBar" Grid.Row="0" Grid.Column="1"
                                       Orientation="Vertical"
                                       Value="{TemplateBinding VerticalOffset}"
                                       Maximum="{TemplateBinding ScrollableHeight}"
                                       ViewportSize="{TemplateBinding ViewportHeight}"
                                       Visibility="{TemplateBinding ComputedVerticalScrollBarVisibility}"/>
                            <ScrollBar x:Name="PART_HorizontalScrollBar" Grid.Row="1" Grid.Column="0"
                                       Orientation="Horizontal"
                                       Value="{TemplateBinding HorizontalOffset}"
                                       Maximum="{TemplateBinding ScrollableWidth}"
                                       ViewportSize="{TemplateBinding ViewportWidth}"
                                       Visibility="{TemplateBinding ComputedHorizontalScrollBarVisibility}"/>
                            <Border Grid.Row="1" Grid.Column="1" Background="#0C0C10"/>
                        </Grid>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style TargetType="TextBox" x:Key="RoundedSearchBox">
            <Setter Property="Background" Value="#121216"/>
            <Setter Property="Foreground" Value="#F3F4F6"/>
            <Setter Property="BorderBrush" Value="#2C2C36"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="12,4"/>
            <Setter Property="FontSize" Value="12"/>
            <Setter Property="VerticalContentAlignment" Value="Center"/>
            <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="TextBox">
                        <Border x:Name="Bd"
                                Background="{TemplateBinding Background}"
                                BorderBrush="{TemplateBinding BorderBrush}"
                                BorderThickness="{TemplateBinding BorderThickness}"
                                CornerRadius="15"
                                Padding="{TemplateBinding Padding}">
                            <ScrollViewer x:Name="PART_ContentHost" VerticalAlignment="Center" Focusable="False"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bd" Property="BorderBrush" Value="#4B4B5C"/>
                            </Trigger>
                            <Trigger Property="IsKeyboardFocused" Value="True">
                                <Setter TargetName="Bd" Property="BorderBrush" Value="#EF4444"/>
                                <Setter TargetName="Bd" Property="Background" Value="#16161D"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
    </Window.Resources>

    <Border x:Name="RootWindowBorder" BorderBrush="#262630" BorderThickness="1" Background="#121216">
    <Grid x:Name="RootWindowGrid">
        <Grid.RowDefinitions>
            <RowDefinition Height="44"/>
            <RowDefinition Height="*"/>
        </Grid.RowDefinitions>

        <!-- SINGLE BORDERLESS TOP BAR WITH 3-STRIPE SIDEBAR TOGGLE + REACX MARK + OS INFO + STATUS + (- O X) -->
        <Border x:Name="WindowHeaderBar" Grid.Row="0" Background="#0C0C0F" BorderBrush="#2C2C36" BorderThickness="0,0,0,1">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>

                <StackPanel Grid.Column="0" Orientation="Horizontal" VerticalAlignment="Center" Margin="6,0,0,0">
                    <Button x:Name="BtnToggleSidebar" Style="{StaticResource WinCaptionBtn}" Width="38" ToolTip="Toggle Category Sidebar" Margin="0,0,6,0">
                        <Path Data="M 0,1 L 15,1 M 0,6 L 15,6 M 0,11 L 15,11" Stroke="#D1D5DB" StrokeThickness="1.7" Width="15" Height="12"/>
                    </Button>
                    <Image x:Name="ImgHeaderMark" Width="25" Height="25" Margin="0,0,8,0" Stretch="Uniform"/>
                    <TextBlock Text="REAC" FontSize="15" FontWeight="Bold" Foreground="#FFFFFF" VerticalAlignment="Center"/>
                    <TextBlock Text="X" FontSize="15" FontWeight="Bold" Foreground="#EF4444" Margin="0,0,10,0" VerticalAlignment="Center"/>
                    <Border x:Name="BdrAdmin" Background="#7F1D1D" BorderBrush="#EF4444" BorderThickness="1" CornerRadius="4" Padding="7,1" Margin="0,0,12,0" VerticalAlignment="Center">
                        <TextBlock x:Name="TxtAdminBadge" Text="Administrator" FontSize="10" FontWeight="Bold" Foreground="#FEE2E2"/>
                    </Border>
                    <TextBlock x:Name="TxtHeaderOs" Text="Detecting OS..." FontSize="11.5" Foreground="#9CA3AF" VerticalAlignment="Center"/>
                </StackPanel>

                <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Center">
                    <StackPanel Orientation="Horizontal" VerticalAlignment="Center" Margin="0,0,10,0">
                        <ProgressBar x:Name="PrgMain" Width="88" Height="6" Minimum="0" Maximum="100" Value="0" Background="#16161C" Foreground="#EF4444" BorderBrush="#2C2C36" VerticalAlignment="Center" Margin="0,0,8,0"/>
                        <TextBlock x:Name="TxtStatus" Text="Ready" FontSize="11" Foreground="#FCA5A5" VerticalAlignment="Center" MaxWidth="190" TextTrimming="CharacterEllipsis"/>
                    </StackPanel>
                    <Button x:Name="BtnWinMin" Style="{StaticResource WinCaptionBtn}" ToolTip="Minimize">
                        <Path Data="M 0,5 L 10,5" Stroke="#D1D5DB" StrokeThickness="1.3" Width="10" Height="10"/>
                    </Button>
                    <Button x:Name="BtnWinMax" Style="{StaticResource WinCaptionBtn}" ToolTip="Maximize / Restore">
                        <Rectangle x:Name="RectMaxIcon" Width="9" Height="9" Stroke="#D1D5DB" StrokeThickness="1.3" Fill="Transparent"/>
                    </Button>
                    <Button x:Name="BtnWinClose" Style="{StaticResource WinCloseBtn}" ToolTip="Close">
                        <Path Data="M 0,0 L 9,9 M 9,0 L 0,9" Stroke="#E5E7EB" StrokeThickness="1.4" Width="9" Height="9"/>
                    </Button>
                </StackPanel>
            </Grid>
        </Border>

        <!-- BODY: COLLAPSIBLE LEFT SIDEBAR + WORKSPACE -->
        <Grid Grid.Row="1">
            <Grid.ColumnDefinitions>
                <ColumnDefinition x:Name="SidebarColumn" Width="230"/>
                <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>

            <!-- LEFT SIDEBAR (SEARCH + SECTIONS, NO LOGO, NO PRESETS FOOTER) -->
            <Border x:Name="LeftSidebarBorder" Grid.Column="0" Background="#0F0F13" BorderBrush="#2C2C36" BorderThickness="0,0,1,0" Padding="8,10">
                <ScrollViewer VerticalScrollBarVisibility="Auto">
                    <StackPanel>
                        <!-- Sidebar Search Bar -->
                        <Border x:Name="BdrSidebarSearch" Background="#16161C" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="16" Padding="10,4" Margin="4,0,4,10">
                            <DockPanel>
                                <Path DockPanel.Dock="Left" Width="12" Height="12" Stretch="Uniform" Stroke="#6B7280" StrokeThickness="1.7"
                                      Margin="0,0,7,0" VerticalAlignment="Center" IsHitTestVisible="False"
                                      Data="M 5,1 A 4,4 0 1 0 5,9 A 4,4 0 1 0 5,1 M 8,8 L 12,12"/>
                                <Button x:Name="BtnClearSidebarSearch" DockPanel.Dock="Right" Content="x" Width="20" Height="20" Padding="0" Background="Transparent" BorderThickness="0" Foreground="#9CA3AF" FontSize="11" Cursor="Hand" ToolTip="Clear search"/>
                                <Grid>
                                    <TextBox x:Name="TxtSidebarSearch" Background="Transparent" Foreground="#F3F4F6" BorderThickness="0" FocusVisualStyle="{x:Null}" Padding="2,3" FontSize="12" VerticalContentAlignment="Center"/>
                                    <TextBlock x:Name="TxtSidebarSearchHint" Text="Search tweaks &amp; apps..." Foreground="#6B7280" FontSize="11.5" Margin="4,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
                                </Grid>
                            </DockPanel>
                        </Border>

                        <TextBlock Text="SECTIONS" FontSize="10.5" FontWeight="Bold" Foreground="#6B7280" Margin="13,0,0,5"/>
                        <RadioButton x:Name="NavHome" Content="Home" GroupName="SideNav" Style="{StaticResource SidebarItem}" IsChecked="True"/>
                        <RadioButton x:Name="NavPresets" Content="Presets" GroupName="SideNav" Style="{StaticResource SidebarItem}"/>
                        <RadioButton x:Name="NavEssential" Content="Essential &amp; UI" GroupName="SideNav" Style="{StaticResource SidebarItem}"/>
                        <RadioButton x:Name="NavPrivacy" Content="Privacy &amp; Telemetry" GroupName="SideNav" Style="{StaticResource SidebarItem}"/>
                        <RadioButton x:Name="NavGaming" Content="Gaming &amp; Network" GroupName="SideNav" Style="{StaticResource SidebarItem}"/>
                        <RadioButton x:Name="NavGpu" Content="NVIDIA &amp; AMD GPU" GroupName="SideNav" Style="{StaticResource SidebarItem}"/>
                        <RadioButton x:Name="NavApps" Content="App Installs" GroupName="SideNav" Style="{StaticResource SidebarItem}"/>
                        <RadioButton x:Name="NavWin7" Content="Windows 7 Tweaks" GroupName="SideNav" Style="{StaticResource SidebarItem}"/>
                        <RadioButton x:Name="NavDebloat" Content="Debloat &amp; Startup" GroupName="SideNav" Style="{StaticResource SidebarItem}"/>
                        <RadioButton x:Name="NavConfig" Content="Config &amp; Repairs" GroupName="SideNav" Style="{StaticResource SidebarItem}"/>
                        <RadioButton x:Name="NavUpdates" Content="Windows Updates" GroupName="SideNav" Style="{StaticResource SidebarItem}"/>
                        <RadioButton x:Name="NavWin7Drivers" Content="Win7 Drivers &amp; Apps" GroupName="SideNav" Style="{StaticResource SidebarItem}"/>
                    </StackPanel>
                </ScrollViewer>
            </Border>

            <!-- RIGHT MAIN WORKSPACE -->
            <Grid Grid.Column="1" Margin="16,14,16,14">
                <!-- VIEW H: HOME DASHBOARD (SPECS + ENABLED TWEAKS + DRIVES & DISK HEALTH) -->
                <Grid x:Name="PanelHome" Visibility="Visible">
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>

                    <!-- TOP: FULL SYSTEM SPECIFICATIONS -->
                    <Border Grid.Row="0" Background="#1B1B22" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="6" Padding="14,12" Margin="0,0,0,10">
                        <StackPanel>
                            <DockPanel LastChildFill="False" Margin="0,0,0,10">
                                <TextBlock DockPanel.Dock="Left" Text="SYSTEM SPECIFICATIONS" FontSize="13.5" FontWeight="Bold" Foreground="#EF4444" VerticalAlignment="Center"/>
                                <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
                                    <Button x:Name="BtnRefreshHomeSpecs" Content="Rescan Specs" Style="{StaticResource DarkBtn}" Padding="9,4" FontSize="11.5" Margin="0,0,6,0"/>
                                    <Button x:Name="BtnHomeGoPresets" Content="Presets" Style="{StaticResource AccentRedBtn}" Padding="10,4" FontSize="11.5" Margin="0,0,6,0"/>
                                    <Button x:Name="BtnHomeGoApps" Content="App Installs" Style="{StaticResource DarkBtn}" Padding="10,4" FontSize="11.5"/>
                                </StackPanel>
                            </DockPanel>
                            <Grid>
                                <Grid.ColumnDefinitions>
                                    <ColumnDefinition Width="*"/>
                                    <ColumnDefinition Width="12"/>
                                    <ColumnDefinition Width="*"/>
                                </Grid.ColumnDefinitions>
                                <Grid.RowDefinitions>
                                    <RowDefinition Height="Auto"/>
                                    <RowDefinition Height="Auto"/>
                                    <RowDefinition Height="Auto"/>
                                </Grid.RowDefinitions>

                                <Border Grid.Row="0" Grid.Column="0" Background="#141419" BorderBrush="#262630" BorderThickness="1" CornerRadius="5" Padding="10,7" Margin="0,0,0,6">
                                    <StackPanel>
                                        <TextBlock Text="PROCESSOR (CPU)" FontSize="10" FontWeight="Bold" Foreground="#9CA3AF"/>
                                        <TextBlock x:Name="TxtSpecCpu" Text="Scanning CPU..." FontSize="12" FontWeight="SemiBold" Foreground="#F3F4F6" TextTrimming="CharacterEllipsis"/>
                                    </StackPanel>
                                </Border>
                                <Border Grid.Row="0" Grid.Column="2" Background="#141419" BorderBrush="#262630" BorderThickness="1" CornerRadius="5" Padding="10,7" Margin="0,0,0,6">
                                    <StackPanel>
                                        <TextBlock Text="GRAPHICS (GPU &amp; VRAM)" FontSize="10" FontWeight="Bold" Foreground="#22C55E"/>
                                        <TextBlock x:Name="TxtSpecGpu" Text="Scanning GPU..." FontSize="12" FontWeight="SemiBold" Foreground="#F3F4F6" TextTrimming="CharacterEllipsis"/>
                                    </StackPanel>
                                </Border>

                                <Border Grid.Row="1" Grid.Column="0" Background="#141419" BorderBrush="#262630" BorderThickness="1" CornerRadius="5" Padding="10,7" Margin="0,0,0,6">
                                    <StackPanel>
                                        <TextBlock Text="MEMORY (RAM)" FontSize="10" FontWeight="Bold" Foreground="#F59E0B"/>
                                        <TextBlock x:Name="TxtSpecRam" Text="Scanning RAM..." FontSize="12" FontWeight="SemiBold" Foreground="#F3F4F6" TextTrimming="CharacterEllipsis"/>
                                    </StackPanel>
                                </Border>
                                <Border Grid.Row="1" Grid.Column="2" Background="#141419" BorderBrush="#262630" BorderThickness="1" CornerRadius="5" Padding="10,7" Margin="0,0,0,6">
                                    <StackPanel>
                                        <TextBlock Text="MOTHERBOARD &amp; BIOS" FontSize="10" FontWeight="Bold" Foreground="#9CA3AF"/>
                                        <TextBlock x:Name="TxtSpecBoard" Text="Scanning Board..." FontSize="12" FontWeight="SemiBold" Foreground="#F3F4F6" TextTrimming="CharacterEllipsis"/>
                                    </StackPanel>
                                </Border>

                                <Border Grid.Row="2" Grid.Column="0" Background="#141419" BorderBrush="#262630" BorderThickness="1" CornerRadius="5" Padding="10,7">
                                    <StackPanel>
                                        <TextBlock Text="DISPLAY &amp; POWER PLAN" FontSize="10" FontWeight="Bold" Foreground="#9CA3AF"/>
                                        <TextBlock x:Name="TxtSpecDisplay" Text="Scanning Display..." FontSize="12" FontWeight="SemiBold" Foreground="#F3F4F6" TextTrimming="CharacterEllipsis"/>
                                    </StackPanel>
                                </Border>
                                <Border Grid.Row="2" Grid.Column="2" Background="#141419" BorderBrush="#262630" BorderThickness="1" CornerRadius="5" Padding="10,7">
                                    <StackPanel>
                                        <TextBlock Text="OPERATING SYSTEM" FontSize="10" FontWeight="Bold" Foreground="#EF4444"/>
                                        <TextBlock x:Name="TxtSpecOs" Text="Scanning OS..." FontSize="12" FontWeight="SemiBold" Foreground="#F3F4F6" TextTrimming="CharacterEllipsis"/>
                                    </StackPanel>
                                </Border>
                            </Grid>
                        </StackPanel>
                    </Border>

                    <!-- BOTTOM SPLIT: ENABLED TWEAKS (LEFT) + DRIVES & DISK HEALTH (RIGHT) -->
                    <Grid Grid.Row="1">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="10"/>
                            <ColumnDefinition Width="*"/>
                        </Grid.ColumnDefinitions>

                        <!-- LEFT: ENABLED TWEAKS LIST -->
                        <Border Grid.Column="0" Background="#1B1B22" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="6" Padding="12">
                            <Grid>
                                <Grid.RowDefinitions>
                                    <RowDefinition Height="Auto"/>
                                    <RowDefinition Height="*"/>
                                </Grid.RowDefinitions>
                                <DockPanel Grid.Row="0" LastChildFill="False" Margin="0,0,0,8">
                                    <StackPanel DockPanel.Dock="Left" Orientation="Horizontal" VerticalAlignment="Center">
                                        <TextBlock Text="ENABLED TWEAKS" FontSize="13.5" FontWeight="Bold" Foreground="#22C55E"/>
                                        <TextBlock x:Name="TxtHomeEnabledCount" Text="(0 applied)" FontSize="11.5" Foreground="#9CA3AF" VerticalAlignment="Center" Margin="8,1,0,0"/>
                                    </StackPanel>
                                    <Button x:Name="BtnHomeGoTweaks" DockPanel.Dock="Right" Content="Manage Tweaks" Style="{StaticResource DarkBtn}" Padding="9,4" FontSize="11"/>
                                </DockPanel>
                                <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto">
                                    <StackPanel x:Name="PnlHomeEnabledTweaks"/>
                                </ScrollViewer>
                            </Grid>
                        </Border>

                        <!-- RIGHT: DRIVES & DISK LIFE / HEALTH -->
                        <Border Grid.Column="2" Background="#1B1B22" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="6" Padding="12">
                            <Grid>
                                <Grid.RowDefinitions>
                                    <RowDefinition Height="Auto"/>
                                    <RowDefinition Height="*"/>
                                </Grid.RowDefinitions>
                                <DockPanel Grid.Row="0" LastChildFill="False" Margin="0,0,0,8">
                                    <StackPanel DockPanel.Dock="Left" Orientation="Horizontal" VerticalAlignment="Center">
                                        <TextBlock Text="DRIVES &amp; DISK HEALTH" FontSize="13.5" FontWeight="Bold" Foreground="#EF4444"/>
                                        <TextBlock x:Name="TxtHomeDriveCount" Text="(0 drives)" FontSize="11.5" Foreground="#9CA3AF" VerticalAlignment="Center" Margin="8,1,0,0"/>
                                    </StackPanel>
                                    <Button x:Name="BtnRefreshDrives" DockPanel.Dock="Right" Content="Refresh Drives" Style="{StaticResource DarkBtn}" Padding="9,4" FontSize="11"/>
                                </DockPanel>
                                <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto">
                                    <StackPanel x:Name="PnlHomeDrives"/>
                                </ScrollViewer>
                            </Grid>
                        </Border>
                    </Grid>
                </Grid>

                <!-- VIEW P: PRESETS SECTION -->
                <Grid x:Name="PanelPresets" Visibility="Collapsed">
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>

                    <Border Grid.Row="0" Background="#1B1B22" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="6" Padding="12,10" Margin="0,0,0,12">
                        <DockPanel LastChildFill="False">
                            <StackPanel DockPanel.Dock="Left" VerticalAlignment="Center">
                                <TextBlock Text="Optimization Presets" FontSize="15.5" FontWeight="Bold" Foreground="#EF4444"/>
                                <TextBlock x:Name="TxtPresetsSelectedCount" Text="Selected: 0 tweaks across all sections" FontSize="11.5" Foreground="#9CA3AF" Margin="0,2,0,0"/>
                            </StackPanel>
                            <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
                                <Button x:Name="BtnRefreshStatus" Content="Refresh" Style="{StaticResource DarkBtn}" Margin="0,0,6,0"/>
                                <Button x:Name="BtnUndoTweaks" Content="Undo Selected" Style="{StaticResource DarkBtn}" Margin="0,0,6,0"/>
                                <Button x:Name="BtnRunTweaks" Content="Run Selected Tweaks" Style="{StaticResource AccentRedBtn}"/>
                            </StackPanel>
                        </DockPanel>
                    </Border>

                    <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto">
                        <UniformGrid Columns="2">
                            <Border Background="#1B1B22" BorderBrush="#EF4444" BorderThickness="1" CornerRadius="6" Padding="16" Margin="0,0,6,10">
                                <DockPanel>
                                    <StackPanel DockPanel.Dock="Bottom" Orientation="Horizontal" Margin="0,12,0,0">
                                        <Button x:Name="BtnPresetGaming" Content="Select Gaming" Style="{StaticResource DarkBtn}" Margin="0,0,8,0"/>
                                        <Button x:Name="BtnRunPresetGaming" Content="Apply Gaming Now" Style="{StaticResource AccentRedBtn}"/>
                                    </StackPanel>
                                    <StackPanel>
                                        <TextBlock Text="Competitive Gaming" FontSize="15.5" FontWeight="Bold" Foreground="#FFFFFF" Margin="0,0,0,6"/>
                                        <TextBlock Text="Full low-latency gaming setup: Ultimate Performance power plan, Game Mode, HAGS, MMCSS priority, Win32PrioritySeparation, Nagle off, GPU PowerMizer + MSI Mode, Game DVR off, and telemetry cleanup." TextWrapping="Wrap" Foreground="#D1D5DB" FontSize="12"/>
                                    </StackPanel>
                                </DockPanel>
                            </Border>

                            <Border Background="#1B1B22" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="6" Padding="16" Margin="6,0,0,10">
                                <DockPanel>
                                    <StackPanel DockPanel.Dock="Bottom" Orientation="Horizontal" Margin="0,12,0,0">
                                        <Button x:Name="BtnPresetStandard" Content="Select Standard" Style="{StaticResource DarkBtn}" Margin="0,0,8,0"/>
                                        <Button x:Name="BtnRunPresetStandard" Content="Apply Standard Now" Style="{StaticResource AccentRedBtn}"/>
                                    </StackPanel>
                                    <StackPanel>
                                        <TextBlock Text="Standard Recommended" FontSize="15.5" FontWeight="Bold" Foreground="#FFFFFF" Margin="0,0,0,6"/>
                                        <TextBlock Text="Balanced optimization for everyday gaming &amp; productivity: telemetry reduction, Explorer polish (file extensions, classic menu, dark mode), safe services to Manual, and Delivery Optimization limits." TextWrapping="Wrap" Foreground="#9CA3AF" FontSize="12"/>
                                    </StackPanel>
                                </DockPanel>
                            </Border>

                            <Border Background="#1B1B22" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="6" Padding="16" Margin="0,0,6,0">
                                <DockPanel>
                                    <StackPanel DockPanel.Dock="Bottom" Orientation="Horizontal" Margin="0,12,0,0">
                                        <Button x:Name="BtnPresetMinimal" Content="Select Minimal" Style="{StaticResource DarkBtn}" Margin="0,0,8,0"/>
                                        <Button x:Name="BtnRunPresetMinimal" Content="Apply Minimal Now" Style="{StaticResource AccentRedBtn}"/>
                                    </StackPanel>
                                    <StackPanel>
                                        <TextBlock Text="Minimal / Safe Essentials" FontSize="15.5" FontWeight="Bold" Foreground="#FFFFFF" Margin="0,0,0,6"/>
                                        <TextBlock Text="Lightweight non-invasive preset focused purely on core telemetry reduction, consumer features/ads cleanup, and essential UI polish while keeping system defaults untouched." TextWrapping="Wrap" Foreground="#9CA3AF" FontSize="12"/>
                                    </StackPanel>
                                </DockPanel>
                            </Border>

                            <Border Background="#1B1B22" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="6" Padding="16" Margin="6,0,0,0">
                                <DockPanel>
                                    <StackPanel DockPanel.Dock="Bottom" Orientation="Horizontal" Margin="0,12,0,0">
                                        <Button x:Name="BtnPresetClear" Content="Clear All Selections" Style="{StaticResource DarkBtn}"/>
                                    </StackPanel>
                                    <StackPanel>
                                        <TextBlock Text="Clear Selection" FontSize="15.5" FontWeight="Bold" Foreground="#FFFFFF" Margin="0,0,0,6"/>
                                        <TextBlock Text="Unchecks every currently selected tweak across Essential &amp; UI, Privacy, Gaming &amp; Network, and GPU Tweaks without changing your registry or services." TextWrapping="Wrap" Foreground="#9CA3AF" FontSize="12"/>
                                    </StackPanel>
                                </DockPanel>
                            </Border>
                        </UniformGrid>
                    </ScrollViewer>
                </Grid>

                <!-- VIEW A: SECTION TWEAKS (+ SECTION SEARCH BAR + ACTIONS + OPTIONAL GPU DRIVER PANEL) -->
                <Grid x:Name="PanelTweaksSection" Visibility="Collapsed">
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>

                    <!-- Section Header + Section-Scoped Search Bar -->
                    <Border Grid.Row="0" Background="#1B1B22" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="6" Padding="12,10" Margin="0,0,0,10">
                        <Grid>
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="Auto"/>
                            </Grid.ColumnDefinitions>
                            <StackPanel Grid.Column="0" VerticalAlignment="Center">
                                <StackPanel Orientation="Horizontal">
                                    <TextBlock x:Name="TxtSectionTitle" Text="Essential &amp; UI Tweaks" FontSize="15.5" FontWeight="Bold" Foreground="#EF4444"/>
                                    <TextBlock x:Name="TxtSectionCount" Text="(0 tweaks)" FontSize="12" Foreground="#9CA3AF" VerticalAlignment="Center" Margin="8,2,0,0"/>
                                </StackPanel>
                                <StackPanel Orientation="Horizontal" Margin="0,6,0,0">
                                    <CheckBox x:Name="ChkHideUnsupported" Content="Hide unsupported OS tweaks" Style="{StaticResource RedCheckBox}" IsChecked="False" VerticalAlignment="Center" Margin="0,0,14,0"/>
                                    <Button x:Name="BtnTweaksRun" Content="Run Selected (0)" Style="{StaticResource AccentRedBtn}" Padding="10,4" FontSize="11.5" Margin="0,0,6,0"/>
                                    <Button x:Name="BtnTweaksUndo" Content="Undo" Style="{StaticResource DarkBtn}" Padding="9,4" FontSize="11.5" Margin="0,0,6,0"/>
                                    <Button x:Name="BtnTweaksRefresh" Content="Refresh" Style="{StaticResource DarkBtn}" Padding="9,4" FontSize="11.5"/>
                                </StackPanel>
                            </StackPanel>

                            <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
                                <TextBlock x:Name="TxtSearchScopeLabel" Text="Search section:" FontSize="11.5" Foreground="#9CA3AF" VerticalAlignment="Center" Margin="0,0,8,0"/>
                                <TextBox x:Name="TxtSectionSearch" Width="250" Height="30" Style="{StaticResource RoundedSearchBox}"/>
                                <Button x:Name="BtnClearSearch" Content="Clear" Style="{StaticResource DarkBtn}" Margin="6,0,0,0" Padding="10,5"/>
                            </StackPanel>
                        </Grid>
                    </Border>

                    <!-- GPU Banner & Driver / Tool Installers (Visible when NVIDIA & AMD GPU section selected) -->
                    <Border x:Name="PnlGpuDrivers" Grid.Row="1" Background="#1B1B22" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="6" Padding="12" Margin="0,0,0,10" Visibility="Collapsed">
                        <StackPanel>
                            <DockPanel Margin="0,0,0,8">
                                <TextBlock x:Name="TxtDetectedGpu" DockPanel.Dock="Left" Text="Detected GPU: Scanning..." FontSize="12.5" FontWeight="SemiBold" Foreground="#FFFFFF"/>
                                <TextBlock x:Name="TxtGpuWingetHint" DockPanel.Dock="Right" Text="Winget ready" FontSize="11" Foreground="#9CA3AF"/>
                            </DockPanel>
                            <Grid Margin="0,0,0,8">
                                <Grid.ColumnDefinitions>
                                    <ColumnDefinition Width="*"/>
                                    <ColumnDefinition Width="*"/>
                                </Grid.ColumnDefinitions>

                                <!-- NVIDIA Drivers & Tools -->
                                <Border Grid.Column="0" Background="#141419" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="5" Padding="10" Margin="0,0,5,0">
                                    <StackPanel>
                                        <TextBlock Text="NVIDIA Drivers &amp; Tools" FontSize="12.5" FontWeight="Bold" Foreground="#22C55E" Margin="0,0,0,6"/>
                                        <UniformGrid Columns="2">
                                            <Button x:Name="BtnNvCleanstall" Content="Install NVCleanstall" Style="{StaticResource DarkBtn}" Margin="0,0,4,4" Padding="8,5" FontSize="11.5"/>
                                            <Button x:Name="BtnNvInspector" Content="NVIDIA Profile Inspector" Style="{StaticResource DarkBtn}" Margin="4,0,0,4" Padding="8,5" FontSize="11.5"/>
                                            <Button x:Name="BtnNvDriverSite" Content="NVIDIA Drivers Page" Style="{StaticResource DarkBtn}" Margin="0,0,4,0" Padding="8,5" FontSize="11.5"/>
                                            <Button x:Name="BtnNvCleanCache" Content="Clean NVIDIA Cache" Style="{StaticResource DarkBtn}" Margin="4,0,0,0" Padding="8,5" FontSize="11.5"/>
                                        </UniformGrid>
                                    </StackPanel>
                                </Border>

                                <!-- AMD Drivers & Tools -->
                                <Border Grid.Column="1" Background="#141419" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="5" Padding="10" Margin="5,0,0,0">
                                    <StackPanel>
                                        <TextBlock Text="AMD Radeon Drivers &amp; Tools" FontSize="12.5" FontWeight="Bold" Foreground="#EF4444" Margin="0,0,0,6"/>
                                        <UniformGrid Columns="2">
                                            <Button x:Name="BtnAmdOcat" Content="Install AMD OCAT" Style="{StaticResource DarkBtn}" Margin="0,0,4,4" Padding="8,5" FontSize="11.5"/>
                                            <Button x:Name="BtnAmdUxtu" Content="Ryzen / x86 Tuning Util" Style="{StaticResource DarkBtn}" Margin="4,0,0,4" Padding="8,5" FontSize="11.5"/>
                                            <Button x:Name="BtnAmdDriverSite" Content="AMD Adrenalin Drivers" Style="{StaticResource DarkBtn}" Margin="0,0,4,0" Padding="8,5" FontSize="11.5"/>
                                            <Button x:Name="BtnAmdCleanCache" Content="Clean AMD Shader Cache" Style="{StaticResource DarkBtn}" Margin="4,0,0,0" Padding="8,5" FontSize="11.5"/>
                                        </UniformGrid>
                                    </StackPanel>
                                </Border>
                            </Grid>

                            <!-- Shared GPU Utilities -->
                            <StackPanel Orientation="Horizontal">
                                <TextBlock Text="Shared GPU Tools:" FontSize="11.5" Foreground="#9CA3AF" VerticalAlignment="Center" Margin="0,0,8,0"/>
                                <Button x:Name="BtnGpuDdu" Content="Install DDU" Style="{StaticResource AccentRedBtn}" Margin="0,0,6,0" Padding="10,4" FontSize="11.5"/>
                                <Button x:Name="BtnGpuAfterburner" Content="MSI Afterburner" Style="{StaticResource DarkBtn}" Margin="0,0,6,0" Padding="10,4" FontSize="11.5"/>
                                <Button x:Name="BtnGpuRtss" Content="RTSS" Style="{StaticResource DarkBtn}" Margin="0,0,6,0" Padding="10,4" FontSize="11.5"/>
                                <Button x:Name="BtnGpuZ" Content="GPU-Z" Style="{StaticResource DarkBtn}" Margin="0,0,6,0" Padding="10,4" FontSize="11.5"/>
                                <Button x:Name="BtnGpuCapFrameX" Content="CapFrameX" Style="{StaticResource DarkBtn}" Padding="10,4" FontSize="11.5"/>
                            </StackPanel>
                        </StackPanel>
                    </Border>

                    <!-- Dynamic Section Tweaks List -->
                    <Border Grid.Row="2" Background="#1B1B22" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="6" Padding="8">
                        <ScrollViewer VerticalScrollBarVisibility="Auto">
                            <StackPanel x:Name="PnlSectionTweaks"/>
                        </ScrollViewer>
                    </Border>
                </Grid>

                <!-- VIEW A2: APP INSTALLS (WINGET + CHOCOLATEY BATCH INSTALLER) -->
                <Grid x:Name="PanelApps" Visibility="Collapsed">
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>

                    <!-- Apps Header + Search -->
                    <Border Grid.Row="0" Background="#1B1B22" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="6" Padding="12,10" Margin="0,0,0,8">
                        <Grid>
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="Auto"/>
                            </Grid.ColumnDefinitions>
                            <StackPanel Grid.Column="0" VerticalAlignment="Center">
                                <StackPanel Orientation="Horizontal">
                                    <TextBlock Text="App Installs (Batch Installer)" FontSize="15.5" FontWeight="Bold" Foreground="#EF4444"/>
                                    <TextBlock x:Name="TxtAppCount" Text="(0 apps)" FontSize="12" Foreground="#9CA3AF" VerticalAlignment="Center" Margin="8,2,0,0"/>
                                </StackPanel>
                                <TextBlock x:Name="TxtAppMgrStatus" Text="Detecting package managers..." FontSize="11.5" Foreground="#9CA3AF" Margin="0,3,0,0"/>
                            </StackPanel>
                            <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
                                <TextBlock Text="Search Apps:" FontSize="11.5" Foreground="#9CA3AF" VerticalAlignment="Center" Margin="0,0,8,0"/>
                                <TextBox x:Name="TxtAppSearch" Width="230" Height="30" Style="{StaticResource RoundedSearchBox}"/>
                                <Button x:Name="BtnClearAppSearch" Content="Clear" Style="{StaticResource DarkBtn}" Margin="6,0,0,0" Padding="10,5"/>
                            </StackPanel>
                        </Grid>
                    </Border>

                    <!-- Package Manager Switcher + Batch Actions -->
                    <Border Grid.Row="1" Background="#1B1B22" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="6" Padding="12,9" Margin="0,0,0,8">
                        <DockPanel LastChildFill="False">
                            <StackPanel DockPanel.Dock="Left" Orientation="Horizontal" VerticalAlignment="Center">
                                <TextBlock Text="Package Manager:" FontSize="12" FontWeight="SemiBold" Foreground="#D1D5DB" VerticalAlignment="Center" Margin="0,0,8,0"/>
                                <RadioButton x:Name="OptPkgWinget" Content="Winget (Win10/11)" GroupName="PkgManager" Style="{StaticResource PkgPill}" IsChecked="True"/>
                                <RadioButton x:Name="OptPkgChoco" Content="Chocolatey (Win7-11)" GroupName="PkgManager" Style="{StaticResource PkgPill}"/>
                                <Button x:Name="BtnInstallChoco" Content="Install Chocolatey" Style="{StaticResource DarkBtn}" Padding="10,6" FontSize="11.5"/>
                            </StackPanel>
                            <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
                                <Button x:Name="BtnAppSelectEssentials" Content="Essentials" Style="{StaticResource DarkBtn}" Margin="0,0,6,0" Padding="10,6" FontSize="11.5"/>
                                <Button x:Name="BtnAppSelectAll" Content="Select All" Style="{StaticResource DarkBtn}" Margin="0,0,6,0" Padding="10,6" FontSize="11.5"/>
                                <Button x:Name="BtnAppClear" Content="Clear" Style="{StaticResource DarkBtn}" Margin="0,0,8,0" Padding="10,6" FontSize="11.5"/>
                                <Button x:Name="BtnInstallApps" Content="Install Selected Apps (0)" Style="{StaticResource AccentRedBtn}" Padding="14,6"/>
                            </StackPanel>
                        </DockPanel>
                    </Border>

                    <!-- Categorized App Grid -->
                    <Border Grid.Row="2" Background="#1B1B22" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="6" Padding="10">
                        <ScrollViewer VerticalScrollBarVisibility="Auto">
                            <StackPanel x:Name="PnlAppsContainer"/>
                        </ScrollViewer>
                    </Border>
                </Grid>

                <!-- VIEW A3: WINDOWS 7-ONLY TWEAKS -->
                <Grid x:Name="PanelWin7" Visibility="Collapsed">
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>

                    <Border Grid.Row="0" Background="#1B1B22" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="6" Padding="12,10" Margin="0,0,0,10">
                        <DockPanel LastChildFill="False">
                            <StackPanel DockPanel.Dock="Left" VerticalAlignment="Center">
                                <StackPanel Orientation="Horizontal">
                                    <TextBlock Text="Windows 7 Exclusive Tweaks" FontSize="15" FontWeight="Bold" Foreground="#EF4444" VerticalAlignment="Center"/>
                                    <Border Background="#141419" BorderBrush="#33333F" BorderThickness="1" CornerRadius="4" Padding="7,2" Margin="10,0,0,0" VerticalAlignment="Center">
                                        <TextBlock x:Name="TxtWin7TweakBadge" Text="Win7 OS-Gated" FontSize="10.5" FontWeight="SemiBold" Foreground="#9CA3AF"/>
                                    </Border>
                                </StackPanel>
                                <TextBlock x:Name="TxtWin7Banner" Text="Detecting OS compatibility..." FontSize="11.5" Foreground="#9CA3AF" Margin="0,3,0,0"/>
                            </StackPanel>
                            <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
                                <Button x:Name="BtnWin7GoDrivers" Content="Win7 Drivers &amp; Apps -&gt;" Style="{StaticResource DarkBtn}" Padding="10,6" FontSize="11.5" Margin="0,0,6,0"/>
                                <Button x:Name="BtnWin7UndoTweaks" Content="Undo Selected" Style="{StaticResource DarkBtn}" Padding="10,6" FontSize="11.5" Margin="0,0,6,0"/>
                                <Button x:Name="BtnWin7RunTweaks" Content="Apply Win7 Tweaks" Style="{StaticResource AccentRedBtn}" Padding="12,6" FontSize="11.5"/>
                            </StackPanel>
                        </DockPanel>
                    </Border>

                    <Border Grid.Row="1" Background="#1B1B22" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="6" Padding="12">
                        <ScrollViewer VerticalScrollBarVisibility="Auto">
                            <StackPanel x:Name="PnlWin7Tweaks"/>
                        </ScrollViewer>
                    </Border>
                </Grid>

                <!-- VIEW B: DEBLOAT & STARTUP -->
                <Grid x:Name="PanelDebloat" Visibility="Collapsed">
                    <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                    <Border Grid.Column="0" Background="#1B1B22" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="6" Padding="14" Margin="0,0,6,0">
                        <Grid>
                            <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
                            <StackPanel Grid.Row="0" Margin="0,0,0,8">
                                <TextBlock Text="Safe Appx Bloatware Removal (Win10 / Win11)" FontSize="14.5" FontWeight="Bold" Foreground="#EF4444"/>
                                <TextBlock x:Name="TxtAppxNotice" Text="Excludes Microsoft Store and core system dependencies." FontSize="11.5" Foreground="#9CA3AF"/>
                            </StackPanel>
                            <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto"><StackPanel x:Name="PnlAppxList"/></ScrollViewer>
                            <StackPanel Grid.Row="2" Orientation="Horizontal" Margin="0,10,0,0">
                                <Button x:Name="BtnRemoveAppx" Content="Remove Selected Appx" Style="{StaticResource AccentRedBtn}" Margin="0,0,8,0"/>
                                <Button x:Name="BtnRefreshAppx" Content="Rescan Appx" Style="{StaticResource DarkBtn}"/>
                            </StackPanel>
                        </Grid>
                    </Border>
                    <Border Grid.Column="1" Background="#1B1B22" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="6" Padding="14" Margin="6,0,0,0">
                        <Grid>
                            <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
                            <StackPanel Grid.Row="0" Margin="0,0,0,8">
                                <TextBlock Text="Startup Registry Manager (HKCU / HKLM Run)" FontSize="14.5" FontWeight="Bold" Foreground="#EF4444"/>
                                <TextBlock Text="Works across Windows 7 - 11. Checked entries are backed up before removal." FontSize="11.5" Foreground="#9CA3AF"/>
                            </StackPanel>
                            <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto"><StackPanel x:Name="PnlStartupList"/></ScrollViewer>
                            <StackPanel Grid.Row="2" Orientation="Horizontal" Margin="0,10,0,0">
                                <Button x:Name="BtnRemoveStartup" Content="Remove Selected Startup Entries" Style="{StaticResource AccentRedBtn}" Margin="0,0,8,0"/>
                                <Button x:Name="BtnRefreshStartup" Content="Refresh Startup" Style="{StaticResource DarkBtn}"/>
                            </StackPanel>
                        </Grid>
                    </Border>
                </Grid>

                <!-- VIEW C: CONFIG & REPAIRS -->
                <Grid x:Name="PanelConfig" Visibility="Collapsed">
                    <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                    <Border Grid.Column="0" Background="#1B1B22" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="6" Padding="14" Margin="0,0,6,0">
                        <StackPanel>
                            <TextBlock Text="System Repairs &amp; Maintenance" FontSize="14.5" FontWeight="Bold" Foreground="#EF4444" Margin="0,0,0,10"/>
                            <Button x:Name="BtnRestorePoint" Content="Create System Restore Point" Style="{StaticResource AccentRedBtn}" Margin="0,0,0,8"/>
                            <Button x:Name="BtnSfc" Content="Run sfc /scannow" Style="{StaticResource DarkBtn}" Margin="0,0,0,8"/>
                            <Button x:Name="BtnDism" Content="Run DISM /RestoreHealth (Win8+)" Style="{StaticResource DarkBtn}" Margin="0,0,0,8"/>
                            <Button x:Name="BtnCleanTempWu" Content="Clean Temp &amp; Windows Update Cache" Style="{StaticResource DarkBtn}" Margin="0,0,0,8"/>
                            <Button x:Name="BtnRestartExplorer" Content="Restart Explorer" Style="{StaticResource DarkBtn}"/>
                        </StackPanel>
                    </Border>
                    <Border Grid.Column="1" Background="#1B1B22" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="6" Padding="14" Margin="3,0,3,0">
                        <StackPanel>
                            <TextBlock Text="DNS Switcher (Win7 - Win11)" FontSize="14.5" FontWeight="Bold" Foreground="#EF4444" Margin="0,0,0,10"/>
                            <Button x:Name="BtnDnsCloudflare" Content="Cloudflare (1.1.1.1 / 1.0.0.1)" Style="{StaticResource DarkBtn}" Margin="0,0,0,8"/>
                            <Button x:Name="BtnDnsQuad9" Content="Quad9 (9.9.9.9 / 149.112.112.112)" Style="{StaticResource DarkBtn}" Margin="0,0,0,8"/>
                            <Button x:Name="BtnDnsGoogle" Content="Google (8.8.8.8 / 8.8.4.4)" Style="{StaticResource DarkBtn}" Margin="0,0,0,8"/>
                            <Button x:Name="BtnDnsDhcp" Content="Reset DNS to DHCP" Style="{StaticResource DarkBtn}" Margin="0,0,0,14"/>
                            <Button x:Name="BtnFlushWinsock" Content="Flush DNS &amp; Reset Winsock" Style="{StaticResource AccentRedBtn}"/>
                        </StackPanel>
                    </Border>
                    <Border Grid.Column="2" Background="#1B1B22" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="6" Padding="14" Margin="6,0,0,0">
                        <StackPanel>
                            <TextBlock Text="Profiles &amp; Branding" FontSize="14.5" FontWeight="Bold" Foreground="#EF4444" Margin="0,0,0,10"/>
                            <Button x:Name="BtnExportJson" Content="Export Profile (.json)" Style="{StaticResource DarkBtn}" Margin="0,0,0,8"/>
                            <Button x:Name="BtnImportJson" Content="Import Profile (.json)" Style="{StaticResource DarkBtn}" Margin="0,0,0,14"/>
                            <Button x:Name="BtnSaveLogoPng" Content="Save Red Logo (.png)" Style="{StaticResource AccentRedBtn}"/>
                        </StackPanel>
                    </Border>
                </Grid>

                <!-- VIEW D: UPDATES & APPS -->
                <Grid x:Name="PanelUpdates" Visibility="Collapsed">
                    <Grid.RowDefinitions><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
                    <UniformGrid Grid.Row="0" Columns="3" Margin="0,0,0,10">
                        <Border Background="#1B1B22" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="6" Padding="16" Margin="0,0,6,0">
                            <DockPanel>
                                <Button x:Name="BtnWuDefault" DockPanel.Dock="Bottom" Content="Apply Default Policy" Style="{StaticResource DarkBtn}"/>
                                <StackPanel>
                                    <TextBlock Text="Default (Out-of-Box)" FontSize="15" FontWeight="Bold" Foreground="#FFFFFF" Margin="0,0,0,8"/>
                                    <TextBlock Text="Removes custom Windows Update policy overrides so Windows handles updates normally." TextWrapping="Wrap" Foreground="#9CA3AF" FontSize="12"/>
                                </StackPanel>
                            </DockPanel>
                        </Border>
                        <Border Background="#1B1B22" BorderBrush="#EF4444" BorderThickness="1" CornerRadius="6" Padding="16" Margin="3,0,3,0">
                            <DockPanel>
                                <Button x:Name="BtnWuSecurity" DockPanel.Dock="Bottom" Content="Apply Security Policy" Style="{StaticResource AccentRedBtn}"/>
                                <StackPanel>
                                    <TextBlock Text="Security / Notify + No Auto-Reboot" FontSize="15" FontWeight="Bold" Foreground="#EF4444" Margin="0,0,0,8"/>
                                    <TextBlock Text="Notifies before download, blocks auto-reboot while signed in, defers Feature updates 365d, Quality 4d, and excludes driver overwrites." TextWrapping="Wrap" Foreground="#D1D5DB" FontSize="12"/>
                                </StackPanel>
                            </DockPanel>
                        </Border>
                        <Border Background="#1B1B22" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="6" Padding="16" Margin="6,0,0,0">
                            <DockPanel>
                                <Button x:Name="BtnWuNoReboot" DockPanel.Dock="Bottom" Content="Disable Auto-Reboot" Style="{StaticResource DarkBtn}"/>
                                <StackPanel>
                                    <TextBlock Text="Disable Auto-Reboot Only" FontSize="15" FontWeight="Bold" Foreground="#FFFFFF" Margin="0,0,0,8"/>
                                    <TextBlock Text="Prevents Windows Update from forcefully rebooting your PC while a user session is active." TextWrapping="Wrap" Foreground="#9CA3AF" FontSize="12"/>
                                </StackPanel>
                            </DockPanel>
                        </Border>
                    </UniformGrid>
                    <Border Grid.Row="1" Background="#1B1B22" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="6" Padding="14">
                        <DockPanel LastChildFill="False">
                            <StackPanel DockPanel.Dock="Left" VerticalAlignment="Center">
                                <TextBlock Text="Bulk Package Upgrades (Winget &amp; Chocolatey)" FontSize="13.5" FontWeight="Bold" Foreground="#FFFFFF"/>
                                <TextBlock x:Name="TxtWingetStatus" Text="Checks winget.exe and choco.exe availability automatically." FontSize="11.5" Foreground="#9CA3AF"/>
                            </StackPanel>
                            <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
                                <Button x:Name="BtnChocoUpgradeAll" Content="choco upgrade all" Style="{StaticResource DarkBtn}" Margin="0,0,8,0" Padding="14,8"/>
                                <Button x:Name="BtnWingetUpgradeAll" Content="winget upgrade --all" Style="{StaticResource AccentRedBtn}" Padding="16,8"/>
                            </StackPanel>
                        </DockPanel>
                    </Border>
                </Grid>

                <!-- VIEW G: WIN7 DRIVERS & APPS (CHOCOLATEY-ONLY, UNDER WINDOWS UPDATES) -->
                <Grid x:Name="PanelWin7Drivers" Visibility="Collapsed">
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>

                    <Border Grid.Row="0" Background="#1B1B22" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="6" Padding="12,10" Margin="0,0,0,10">
                        <DockPanel LastChildFill="False">
                            <StackPanel DockPanel.Dock="Left" VerticalAlignment="Center">
                                <TextBlock Text="Windows 7 Drivers, .NET, Browsers, Steam &amp; Emulators" FontSize="15" FontWeight="Bold" Foreground="#EF4444"/>
                                <TextBlock x:Name="TxtWin7DriversBanner" Text="Chocolatey-only installer (Win7 SP1 compatible) - Graphics, Audio, Chipset, .NET, Browsers, Steam &amp; Emulators" FontSize="11.5" Foreground="#9CA3AF" Margin="0,2,0,0"/>
                            </StackPanel>
                            <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
                                <Border Background="#064E3B" BorderBrush="#10B981" BorderThickness="1" CornerRadius="4" Padding="9,5" Margin="0,0,8,0" VerticalAlignment="Center">
                                    <TextBlock x:Name="TxtWin7ChocoBadge" Text="Chocolatey Only (Win7)" FontSize="11" FontWeight="Bold" Foreground="#A7F3D0"/>
                                </Border>
                                <Button x:Name="BtnWin7InstallChoco" Content="Install Chocolatey" Style="{StaticResource DarkBtn}" Padding="10,6" FontSize="11.5"/>
                            </StackPanel>
                        </DockPanel>
                    </Border>

                    <Grid Grid.Row="1">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="1.05*"/>
                            <ColumnDefinition Width="10"/>
                            <ColumnDefinition Width="*"/>
                        </Grid.ColumnDefinitions>

                        <!-- LEFT COLUMN: GRAPHICS, AUDIO, CHIPSET & SDIO DRIVERS -->
                        <Border Grid.Column="0" Background="#1B1B22" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="6" Padding="12">
                            <Grid>
                                <Grid.RowDefinitions>
                                    <RowDefinition Height="Auto"/>
                                    <RowDefinition Height="Auto"/>
                                    <RowDefinition Height="*"/>
                                    <RowDefinition Height="Auto"/>
                                </Grid.RowDefinitions>

                                <DockPanel Grid.Row="0" LastChildFill="False" Margin="0,0,0,8">
                                    <TextBlock DockPanel.Dock="Left" Text="GRAPHICS, AUDIO &amp; DRIVERS" FontSize="12" FontWeight="Bold" Foreground="#FFFFFF" VerticalAlignment="Center"/>
                                    <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
                                        <Button x:Name="BtnWin7SelectDrvCore" Content="Driver Core" Style="{StaticResource DarkBtn}" Padding="8,4" FontSize="11" Margin="0,0,5,0"/>
                                        <Button x:Name="BtnWin7DrvClear" Content="Clear" Style="{StaticResource DarkBtn}" Padding="8,4" FontSize="11" Margin="0,0,6,0"/>
                                        <Button x:Name="BtnInstallWin7Drivers" Content="Install Drivers (0)" Style="{StaticResource AccentRedBtn}" Padding="10,4" FontSize="11"/>
                                    </StackPanel>
                                </DockPanel>

                                <Border Grid.Row="1" Background="#141419" BorderBrush="#262630" BorderThickness="1" CornerRadius="5" Padding="9,7" Margin="0,0,0,8">
                                    <StackPanel>
                                        <TextBlock x:Name="TxtWin7HwGpu" Text="GPU: Scanning..." FontSize="11" FontWeight="SemiBold" Foreground="#F3F4F6" TextTrimming="CharacterEllipsis"/>
                                        <TextBlock x:Name="TxtWin7HwAudio" Text="Audio: Scanning..." FontSize="10.5" Foreground="#9CA3AF" TextTrimming="CharacterEllipsis" Margin="0,2,0,0"/>
                                        <TextBlock x:Name="TxtWin7HwNet" Text="Network: Scanning..." FontSize="10.5" Foreground="#9CA3AF" TextTrimming="CharacterEllipsis" Margin="0,2,0,0"/>
                                    </StackPanel>
                                </Border>

                                <ScrollViewer Grid.Row="2" VerticalScrollBarVisibility="Auto">
                                    <StackPanel x:Name="PnlWin7Drivers"/>
                                </ScrollViewer>

                                <WrapPanel Grid.Row="3" Orientation="Horizontal" Margin="0,8,0,0">
                                    <TextBlock Text="Legacy Drivers:" FontSize="11" Foreground="#9CA3AF" VerticalAlignment="Center" Margin="0,2,6,2"/>
                                    <Button x:Name="BtnWin7NvLegacy" Content="NVIDIA Win7" Style="{StaticResource DarkBtn}" Padding="8,4" FontSize="10.5" Margin="0,2,5,2"/>
                                    <Button x:Name="BtnWin7AmdLegacy" Content="AMD 22.6.1" Style="{StaticResource DarkBtn}" Padding="8,4" FontSize="10.5" Margin="0,2,5,2"/>
                                    <Button x:Name="BtnWin7IntelLegacy" Content="Intel Win7" Style="{StaticResource DarkBtn}" Padding="8,4" FontSize="10.5" Margin="0,2,5,2"/>
                                    <Button x:Name="BtnWin7RealtekWeb" Content="Realtek Audio" Style="{StaticResource DarkBtn}" Padding="8,4" FontSize="10.5" Margin="0,2,5,2"/>
                                    <Button x:Name="BtnWin7DevMgmt" Content="Device Manager" Style="{StaticResource DarkBtn}" Padding="8,4" FontSize="10.5" Margin="0,2,0,2"/>
                                </WrapPanel>
                            </Grid>
                        </Border>

                        <!-- RIGHT COLUMN: .NET RUNTIMES, WIN7 BROWSERS, STEAM & EMULATORS -->
                        <Border Grid.Column="2" Background="#1B1B22" BorderBrush="#2C2C36" BorderThickness="1" CornerRadius="6" Padding="12">
                            <Grid>
                                <Grid.RowDefinitions>
                                    <RowDefinition Height="Auto"/>
                                    <RowDefinition Height="*"/>
                                    <RowDefinition Height="Auto"/>
                                </Grid.RowDefinitions>

                                <DockPanel Grid.Row="0" LastChildFill="False" Margin="0,0,0,8">
                                    <TextBlock DockPanel.Dock="Left" Text=".NET, APPS &amp; EMULATORS" FontSize="12" FontWeight="Bold" Foreground="#FFFFFF" VerticalAlignment="Center"/>
                                    <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
                                        <Button x:Name="BtnWin7SelectPack" Content=".NET + Core" Style="{StaticResource DarkBtn}" Padding="8,4" FontSize="11" Margin="0,0,5,0"/>
                                        <Button x:Name="BtnWin7SelectEmus" Content="Emulators" Style="{StaticResource DarkBtn}" Padding="8,4" FontSize="11" Margin="0,0,5,0"/>
                                        <Button x:Name="BtnWin7AppsClear" Content="Clear" Style="{StaticResource DarkBtn}" Padding="8,4" FontSize="11" Margin="0,0,6,0"/>
                                        <Button x:Name="BtnInstallWin7Apps" Content="Install Apps (0)" Style="{StaticResource AccentRedBtn}" Padding="10,4" FontSize="11"/>
                                    </StackPanel>
                                </DockPanel>

                                <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto">
                                    <StackPanel x:Name="PnlWin7Apps"/>
                                </ScrollViewer>

                                <WrapPanel Grid.Row="2" Orientation="Horizontal" Margin="0,8,0,0">
                                    <TextBlock Text="Microsoft Links:" FontSize="11" Foreground="#9CA3AF" VerticalAlignment="Center" Margin="0,2,6,2"/>
                                    <Button x:Name="BtnWin7Net48Web" Content=".NET 4.8 Offline" Style="{StaticResource DarkBtn}" Padding="8,4" FontSize="10.5" Margin="0,2,5,2"/>
                                    <Button x:Name="BtnWin7KbTls" Content="Win7 TLS 1.2 (KB3140245)" Style="{StaticResource DarkBtn}" Padding="8,4" FontSize="10.5" Margin="0,2,0,2"/>
                                </WrapPanel>
                            </Grid>
                        </Border>
                    </Grid>
                </Grid>
            </Grid>
        </Grid>
    </Grid>
    </Border>
</Window>
'@

# ==============================================================================
# SECTION 6: RUNSPACE WORKER & WPF EVENT BINDINGS
# ==============================================================================

function Get-ReacxWorkerPrelude {
    $defs = New-Object System.Collections.ArrayList
    foreach ($fn in (Get-ChildItem -Path "function:*-Reacx*" -ErrorAction SilentlyContinue)) {
        [void]$defs.Add("function $($fn.Name) {`r`n$($fn.ScriptBlock.ToString())`r`n}")
    }
    return ($defs.ToArray() -join "`r`n")
}

function Start-ReacxGui {
    param([scriptblock]$OnWindowLoaded = $null)

    try {
        Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing -ErrorAction Stop
    } catch {
        throw "WPF (.NET Framework 3.5/4.x) assemblies are missing: $($_.Exception.Message)"
    }

    $osInfo = Get-ReacxOsInfo
    $gpuInfo = Get-ReacxGpuSummary
    $catalog = Get-ReacxTweaksCatalog
    $appsCatalog = Get-ReacxAppsCatalog
    $window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml]$script:ReacxXaml)))

    try { $window.Icon = New-ReacxLogoImage -Variant "AppLogo" -Size 128 } catch {}

    $ctrl = @{}
    $names = @(
        "RootWindowBorder", "RootWindowGrid",
        "WindowHeaderBar", "BtnToggleSidebar", "SidebarColumn", "LeftSidebarBorder",
        "BdrSidebarSearch", "TxtSidebarSearch", "TxtSidebarSearchHint", "BtnClearSidebarSearch",
        "ImgHeaderMark", "BdrAdmin", "TxtAdminBadge", "TxtHeaderOs",
        "BtnWinMin", "BtnWinMax", "RectMaxIcon", "BtnWinClose",
        "NavHome", "NavPresets", "NavEssential", "NavPrivacy", "NavGaming", "NavGpu", "NavApps", "NavWin7", "NavDebloat", "NavConfig", "NavUpdates", "NavWin7Drivers",
        "PanelHome", "TxtSpecCpu", "TxtSpecGpu", "TxtSpecRam", "TxtSpecBoard", "TxtSpecDisplay", "TxtSpecOs",
        "BtnRefreshHomeSpecs", "BtnHomeGoPresets", "BtnHomeGoApps", "BtnHomeGoTweaks",
        "TxtHomeEnabledCount", "PnlHomeEnabledTweaks", "TxtHomeDriveCount", "BtnRefreshDrives", "PnlHomeDrives",
        "PanelPresets", "TxtPresetsSelectedCount",
        "BtnPresetGaming", "BtnPresetStandard", "BtnPresetMinimal", "BtnPresetClear",
        "BtnRunPresetGaming", "BtnRunPresetStandard", "BtnRunPresetMinimal",
        "BtnRunTweaks", "BtnUndoTweaks", "BtnRefreshStatus",
        "BtnTweaksRun", "BtnTweaksUndo", "BtnTweaksRefresh",
        "PrgMain", "TxtStatus",
        "PanelTweaksSection", "PanelApps", "PanelWin7", "PanelDebloat", "PanelConfig", "PanelUpdates", "PanelWin7Drivers",
        "TxtWin7Banner", "TxtWin7TweakBadge", "BtnWin7GoDrivers", "BtnWin7RunTweaks", "BtnWin7UndoTweaks", "PnlWin7Tweaks",
        "TxtWin7DriversBanner", "TxtWin7ChocoBadge", "BtnWin7InstallChoco",
        "TxtWin7HwGpu", "TxtWin7HwAudio", "TxtWin7HwNet",
        "BtnWin7SelectDrvCore", "BtnWin7DrvClear", "BtnInstallWin7Drivers", "PnlWin7Drivers",
        "BtnWin7NvLegacy", "BtnWin7AmdLegacy", "BtnWin7IntelLegacy", "BtnWin7RealtekWeb", "BtnWin7DevMgmt",
        "BtnWin7SelectPack", "BtnWin7SelectEmus", "BtnWin7AppsClear", "BtnInstallWin7Apps", "PnlWin7Apps", "BtnWin7Net48Web", "BtnWin7KbTls",
        "TxtSectionTitle", "TxtSectionCount", "ChkHideUnsupported", "TxtSearchScopeLabel", "TxtSectionSearch", "BtnClearSearch",
        "PnlGpuDrivers", "TxtDetectedGpu", "TxtGpuWingetHint",
        "BtnNvCleanstall", "BtnNvInspector", "BtnNvDriverSite", "BtnNvCleanCache",
        "BtnAmdOcat", "BtnAmdUxtu", "BtnAmdDriverSite", "BtnAmdCleanCache",
        "BtnGpuDdu", "BtnGpuAfterburner", "BtnGpuRtss", "BtnGpuZ", "BtnGpuCapFrameX",
        "PnlSectionTweaks",
        "TxtAppCount", "TxtAppMgrStatus", "TxtAppSearch", "BtnClearAppSearch",
        "OptPkgWinget", "OptPkgChoco", "BtnInstallChoco",
        "BtnAppSelectEssentials", "BtnAppSelectAll", "BtnAppClear", "BtnInstallApps", "PnlAppsContainer",
        "TxtAppxNotice", "PnlAppxList", "BtnRemoveAppx", "BtnRefreshAppx",
        "PnlStartupList", "BtnRemoveStartup", "BtnRefreshStartup",
        "BtnRestorePoint", "BtnSfc", "BtnDism", "BtnCleanTempWu", "BtnRestartExplorer",
        "BtnDnsCloudflare", "BtnDnsQuad9", "BtnDnsGoogle", "BtnDnsDhcp", "BtnFlushWinsock",
        "BtnExportJson", "BtnImportJson", "BtnSaveLogoPng",
        "BtnWuDefault", "BtnWuSecurity", "BtnWuNoReboot", "TxtWingetStatus", "BtnChocoUpgradeAll", "BtnWingetUpgradeAll"
    )
    foreach ($n in $names) { $ctrl[$n] = $window.FindName($n) }

    try { $ctrl.ImgHeaderMark.Source = New-ReacxLogoImage -Variant "Mark" -Size 48 } catch {}

    # Borderless WindowChrome (eliminates the 7px white non-client top strip on Win10/11 while preserving resize/snap)
    $hasWindowChrome = $false
    try {
        $wcType = [type]::GetType("System.Windows.Shell.WindowChrome, PresentationFramework")
        if ($wcType) {
            $wc = New-Object System.Windows.Shell.WindowChrome
            $wc.CaptionHeight = 0
            $wc.ResizeBorderThickness = New-Object System.Windows.Thickness(6)
            $wc.GlassFrameThickness = New-Object System.Windows.Thickness(0)
            $wc.CornerRadius = New-Object System.Windows.CornerRadius(0)
            $wc.UseAeroCaptionButtons = $false
            [System.Windows.Shell.WindowChrome]::SetWindowChrome($window, $wc)
            foreach ($cbBtn in @($ctrl.BtnToggleSidebar, $ctrl.BtnWinMin, $ctrl.BtnWinMax, $ctrl.BtnWinClose)) {
                [System.Windows.Shell.WindowChrome]::SetIsHitTestVisibleInChrome($cbBtn, $true)
            }
            $hasWindowChrome = $true
        }
    } catch {}
    if (-not $hasWindowChrome) {
        $window.ResizeMode = "CanMinimize"
    }

    $verTag = if ($osInfo.DisplayVer) { " ($($osInfo.DisplayVer))" } else { "" }
    $edBadgePrefix = if ($script:ReacxState.Edition -eq "Win7") { "Win7 Edition | " } else { "" }
    $ctrl.TxtHeaderOs.Text = "${edBadgePrefix}$($osInfo.ProductName)$verTag | Build $($osInfo.Build) | $($osInfo.Architecture) | PS $($osInfo.PSVersion)"
    $ctrl.TxtDetectedGpu.Text = "Detected GPU: $($gpuInfo.NamesText)"

    # CaretBrush is .NET 4.0+ only; apply at runtime so .NET 3.5 (stock Win7) loads XAML cleanly
    try {
        foreach ($tb in @($ctrl.TxtSidebarSearch, $ctrl.TxtSectionSearch, $ctrl.TxtAppSearch)) {
            if ($tb -and $tb.PSObject.Properties["CaretBrush"]) { $tb.CaretBrush = "#EF4444" }
        }
    } catch {}

    # Borderless Window Drag, Double-Click Maximize & Taskbar-Safe Bounds (.NET 3.5 WorkArea fallback)
    try {
        $window.MaxHeight = [System.Windows.SystemParameters]::MaximizedPrimaryScreenHeight
        $window.MaxWidth  = [System.Windows.SystemParameters]::MaximizedPrimaryScreenWidth
    } catch {
        $window.MaxHeight = [System.Windows.SystemParameters]::WorkArea.Height
        $window.MaxWidth  = [System.Windows.SystemParameters]::WorkArea.Width
    }
    $toggleMax = {
        if ($window.WindowState -eq "Maximized") { $window.WindowState = "Normal" } else { $window.WindowState = "Maximized" }
    }
    $window.Add_StateChanged({
        $isMax = ($window.WindowState -eq "Maximized")
        $ctrl.RectMaxIcon.StrokeThickness = if ($isMax) { 2 } else { 1.3 }
        if ($hasWindowChrome) {
            $ctrl.RootWindowGrid.Margin = if ($isMax) { "7" } else { "0" }
        }
    })
    $ctrl.WindowHeaderBar.Add_MouseLeftButtonDown({
        param($s, $e)
        if ($e.ClickCount -eq 2) { & $toggleMax }
        elseif ($e.ButtonState -eq "Pressed") { try { $window.DragMove() } catch {} }
    })
    $ctrl.BtnWinMin.Add_Click({ $window.WindowState = "Minimized" })
    $ctrl.BtnWinMax.Add_Click({ & $toggleMax })
    $ctrl.BtnWinClose.Add_Click({ $window.Close() })

    $isWin7Ed = ($script:ReacxState.Edition -eq "Win7")
    if ($isWin7Ed) {
        $window.Title = "Reacx - Windows 7 Edition"
        $ctrl.NavWin7.Visibility = "Visible"
        $ctrl.NavWin7Drivers.Visibility = "Visible"
    } else {
        $window.Title = "Reacx"
        $ctrl.NavWin7.Visibility = "Collapsed"
        $ctrl.NavWin7Drivers.Visibility = "Collapsed"
    }

    if (Test-ReacxAdmin) {
        $ctrl.TxtAdminBadge.Text = "Administrator"
        $ctrl.BdrAdmin.Background = "#7F1D1D"; $ctrl.BdrAdmin.BorderBrush = "#EF4444"
    } else {
        $ctrl.TxtAdminBadge.Text = "Standard User"
        $ctrl.BdrAdmin.Background = "#451A03"; $ctrl.BdrAdmin.BorderBrush = "#F59E0B"
    }

    if ($osInfo.OsKey -eq "Win7") {
        $ctrl.BtnDism.IsEnabled = $false
        $ctrl.BtnDism.ToolTip = "DISM /RestoreHealth requires Windows 8 or newer."
    }

    $hasWinget = Test-ReacxWingetExists
    $hasChoco  = Test-ReacxChocoExists
    $wingetGpuButtons = @($ctrl.BtnNvCleanstall, $ctrl.BtnNvInspector, $ctrl.BtnAmdOcat, $ctrl.BtnAmdUxtu, $ctrl.BtnGpuDdu, $ctrl.BtnGpuAfterburner, $ctrl.BtnGpuRtss, $ctrl.BtnGpuZ, $ctrl.BtnGpuCapFrameX)
    if (-not $hasWinget -or $isWin7Ed) {
        $ctrl.OptPkgWinget.IsEnabled = $false
        $ctrl.OptPkgWinget.Visibility = if ($isWin7Ed) { "Collapsed" } else { "Visible" }
        $ctrl.OptPkgWinget.ToolTip = if ($isWin7Ed) { "Windows 7 Edition uses Chocolatey App Installs" } else { "winget.exe requires Windows 10 or 11" }
        $ctrl.OptPkgChoco.IsChecked = $true
    } else {
        $ctrl.OptPkgWinget.IsChecked = $true
    }
    if (-not $hasWinget) {
        $ctrl.BtnWingetUpgradeAll.IsEnabled = $false
        $ctrl.TxtGpuWingetHint.Text = "Winget unavailable on $($osInfo.OsKey)"
        foreach ($gb in $wingetGpuButtons) { $gb.IsEnabled = $false; $gb.ToolTip = "Requires Windows 10/11 with winget.exe" }
    } else {
        $ctrl.TxtGpuWingetHint.Text = "Winget Ready (Silent GPU Tool Installs)"
    }

    if ($osInfo.OsKey -eq "Win7") {
        $ctrl.TxtWin7Banner.Text = "Windows 7 SP1 Detected: All 8 Windows 7-exclusive tweaks below are active."
        $ctrl.TxtWin7DriversBanner.Text = "Windows 7 SP1 Detected: Chocolatey App Installs & Drivers (Graphics, Audio, Chipset, .NET, Browsers, Steam & Emulators)."
        $ctrl.TxtWin7TweakBadge.Text = "Active on Windows 7"
    } else {
        $ctrl.TxtWin7Banner.Text = "Running on $($osInfo.OsKey): Windows 7-only tweaks are OS-Restricted here. Use Win7 Drivers & Apps for Chocolatey App Installs & Drivers."
        $ctrl.TxtWin7DriversBanner.Text = "Running on $($osInfo.OsKey): Chocolatey App Installs & Drivers for Win7 (Drivers, .NET, Browsers, Steam & Emulators)."
        $ctrl.TxtWin7TweakBadge.Text = "OS-Restricted on $($osInfo.OsKey)"
        $ctrl.BtnWin7RunTweaks.IsEnabled = $false
        $ctrl.BtnWin7UndoTweaks.IsEnabled = $false
    }

    $ui = @{
        CurrentSection   = "Home"
        LastSectionMeta  = @{ Key = "Home"; Title = "Home"; Label = "" }
        SidebarOpen      = $true
        TweakRows        = @{}
        AppRows          = @{}
        Win7DriverRows   = @{}
        Win7AppRows      = @{}
        AppGroups        = @()
        AppxRows         = @{}
        StartupRows      = @{}
        ActiveWorker     = $null
    }

    $ctrl.BtnToggleSidebar.Add_Click({
        $ui.SidebarOpen = (-not $ui.SidebarOpen)
        if ($ui.SidebarOpen) {
            $ctrl.SidebarColumn.Width = New-Object System.Windows.GridLength(230)
            $ctrl.LeftSidebarBorder.Visibility = "Visible"
        } else {
            $ctrl.SidebarColumn.Width = New-Object System.Windows.GridLength(0)
            $ctrl.LeftSidebarBorder.Visibility = "Collapsed"
        }
    })

    $busyButtons = @(
        $ctrl.BtnRunTweaks, $ctrl.BtnUndoTweaks, $ctrl.BtnRefreshStatus,
        $ctrl.BtnTweaksRun, $ctrl.BtnTweaksUndo, $ctrl.BtnTweaksRefresh,
        $ctrl.BtnRunPresetGaming, $ctrl.BtnRunPresetStandard, $ctrl.BtnRunPresetMinimal,
        $ctrl.BtnInstallApps, $ctrl.BtnInstallChoco, $ctrl.BtnWin7InstallChoco, $ctrl.BtnInstallWin7Drivers, $ctrl.BtnInstallWin7Apps,
        $ctrl.BtnRestorePoint, $ctrl.BtnSfc, $ctrl.BtnCleanTempWu,
        $ctrl.BtnDnsCloudflare, $ctrl.BtnDnsQuad9, $ctrl.BtnDnsGoogle, $ctrl.BtnDnsDhcp, $ctrl.BtnFlushWinsock,
        $ctrl.BtnRemoveAppx, $ctrl.BtnRemoveStartup, $ctrl.BtnWuDefault, $ctrl.BtnWuSecurity, $ctrl.BtnWuNoReboot,
        $ctrl.BtnNvCleanCache, $ctrl.BtnAmdCleanCache
    )

    $setBusy = {
        param([bool]$Busy, [string]$Label = "Ready")
        $ctrl.TxtStatus.Text = $Label
        if (-not $Busy) { $ctrl.PrgMain.Value = 0 }
        foreach ($b in $busyButtons) { if ($b) { $b.IsEnabled = (-not $Busy) } }
        if ($osInfo.OsKey -ne "Win7") { $ctrl.BtnDism.IsEnabled = (-not $Busy) }
        if ($osInfo.OsKey -eq "Win7") {
            $ctrl.BtnWin7RunTweaks.IsEnabled = (-not $Busy)
            $ctrl.BtnWin7UndoTweaks.IsEnabled = (-not $Busy)
        }
        if ($hasWinget) {
            $ctrl.BtnWingetUpgradeAll.IsEnabled = (-not $Busy)
            foreach ($gb in $wingetGpuButtons) { $gb.IsEnabled = (-not $Busy) }
        }
        $ctrl.BtnChocoUpgradeAll.IsEnabled = ((-not $Busy) -and (Test-ReacxChocoExists))
    }

    $startWorker = {
        param([string]$Label, [scriptblock]$Script, [hashtable]$Params = @{}, [scriptblock]$OnComplete = $null)
        if ($ui.ActiveWorker) { Write-ReacxLog "Another task is still running." "WARN"; return }
        $script:ReacxState.ProgressPct = 5; $script:ReacxState.ProgressText = $Label
        & $setBusy $true $Label

        $prelude = Get-ReacxWorkerPrelude
        $ps = [PowerShell]::Create()
        $rs = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
        $rs.Open()
        $rs.SessionStateProxy.SetVariable("ReacxState", $script:ReacxState)
        $ps.Runspace = $rs
        [void]$ps.AddScript($prelude); [void]$ps.Invoke(); $ps.Commands.Clear()
        [void]$ps.AddScript($Script.ToString())
        foreach ($k in $Params.Keys) { [void]$ps.AddParameter($k, $Params[$k]) }

        $ui.ActiveWorker = New-Object PSObject -Property @{
            PowerShell = $ps; Runspace = $rs; Handle = $ps.BeginInvoke(); OnComplete = $OnComplete
        }
    }

    $updateSelectedTweakCounts = {
        $selCount = @($ui.TweakRows.Values | Where-Object { $_.CheckBox.IsChecked -and $_.Supported }).Count
        $supCount = @($ui.TweakRows.Values | Where-Object { $_.Supported }).Count
        $ctrl.BtnTweaksRun.Content = "Run Selected ($selCount)"
        $ctrl.BtnRunTweaks.Content = "Run Selected ($selCount)"
        $ctrl.TxtPresetsSelectedCount.Text = "Selected: $selCount tweaks across all sections ($supCount supported on $($osInfo.OsKey))"
    }

    $refreshHomeEnabledTweaks = {
        $ctrl.PnlHomeEnabledTweaks.Children.Clear()
        $catLabels = @{
            "EssentialUI"           = "Essential & UI"
            "PrivacyTelemetry"      = "Privacy"
            "GamingNetworkServices" = "Gaming & Net"
            "GpuTweaks"             = "GPU"
            "Win7Tweaks"            = "Windows 7"
        }
        $enabledRows = @($ui.TweakRows.Values | Where-Object { $_.StatusTxt.Text -eq "Applied" })
        $partialRows = @($ui.TweakRows.Values | Where-Object { $_.StatusTxt.Text -eq "Partial" })
        $ctrl.TxtHomeEnabledCount.Text = "($($enabledRows.Count) enabled" + $(if ($partialRows.Count -gt 0) { ", $($partialRows.Count) partial)" } else { ")" })

        if ($enabledRows.Count -eq 0) {
            $emptyTxt = New-Object System.Windows.Controls.TextBlock
            $emptyTxt.Text = "No tweaks are fully enabled yet. Visit Presets or pick a tweak category to apply optimizations."
            $emptyTxt.Foreground = "#9CA3AF"; $emptyTxt.FontSize = 12; $emptyTxt.TextWrapping = "Wrap"; $emptyTxt.Margin = "2,6"
            [void]$ctrl.PnlHomeEnabledTweaks.Children.Add($emptyTxt)
            return
        }

        foreach ($r in $enabledRows) {
            $t = $r.Tweak
            $card = New-Object System.Windows.Controls.Border
            $card.Background = "#141419"; $card.BorderBrush = "#262630"; $card.BorderThickness = "1"
            $card.CornerRadius = "5"; $card.Padding = "9,7"; $card.Margin = "0,0,0,5"
            $card.ToolTip = $t.Description

            $dp = New-Object System.Windows.Controls.DockPanel
            $catTag = if ($catLabels.ContainsKey($t.Category)) { $catLabels[$t.Category] } else { $t.Category }

            $rightBadge = New-Object System.Windows.Controls.Border
            $rightBadge.Background = "#14532D"; $rightBadge.BorderBrush = "#22C55E"; $rightBadge.BorderThickness = "1"
            $rightBadge.CornerRadius = "3"; $rightBadge.Padding = "5,1"; $rightBadge.VerticalAlignment = "Center"
            [System.Windows.Controls.DockPanel]::SetDock($rightBadge, "Right")
            $rbTxt = New-Object System.Windows.Controls.TextBlock
            $rbTxt.Text = "Enabled"; $rbTxt.FontSize = 9.5; $rbTxt.FontWeight = "Bold"; $rbTxt.Foreground = "#BBF7D0"
            $rightBadge.Child = $rbTxt
            [void]$dp.Children.Add($rightBadge)

            $catBadge = New-Object System.Windows.Controls.Border
            $catBadge.Background = "#27272A"; $catBadge.BorderBrush = "#3F3F46"; $catBadge.BorderThickness = "1"
            $catBadge.CornerRadius = "3"; $catBadge.Padding = "5,1"; $catBadge.Margin = "0,0,7,0"; $catBadge.VerticalAlignment = "Center"
            [System.Windows.Controls.DockPanel]::SetDock($catBadge, "Left")
            $cbTxt = New-Object System.Windows.Controls.TextBlock
            $cbTxt.Text = $catTag; $cbTxt.FontSize = 9.5; $cbTxt.FontWeight = "SemiBold"; $cbTxt.Foreground = "#D4D4D8"
            $catBadge.Child = $cbTxt
            [void]$dp.Children.Add($catBadge)

            $nameTxt = New-Object System.Windows.Controls.TextBlock
            $nameTxt.Text = $t.Name; $nameTxt.FontSize = 11.5; $nameTxt.FontWeight = "SemiBold"; $nameTxt.Foreground = "#F3F4F6"
            $nameTxt.TextTrimming = "CharacterEllipsis"; $nameTxt.VerticalAlignment = "Center"
            [void]$dp.Children.Add($nameTxt)

            $card.Child = $dp
            [void]$ctrl.PnlHomeEnabledTweaks.Children.Add($card)
        }
    }

    $refreshHomeHardware = {
        $specs = Get-ReacxHardwareSpecs
        $ctrl.TxtSpecCpu.Text     = $specs.CpuText
        $ctrl.TxtSpecGpu.Text     = $specs.GpuText
        $ctrl.TxtSpecRam.Text     = $specs.RamText
        $ctrl.TxtSpecBoard.Text   = $specs.BoardText
        $ctrl.TxtSpecDisplay.Text = $specs.DisplayPowerText
        $ctrl.TxtSpecOs.Text      = $specs.OsText

        $ctrl.PnlHomeDrives.Children.Clear()
        $drives = @(Get-ReacxDiskHealth)
        $ctrl.TxtHomeDriveCount.Text = "($($drives.Count) drives)"
        foreach ($drv in $drives) {
            $card = New-Object System.Windows.Controls.Border
            $card.Background = "#141419"; $card.BorderBrush = "#262630"; $card.BorderThickness = "1"
            $card.CornerRadius = "5"; $card.Padding = "10,8"; $card.Margin = "0,0,0,6"

            $sp = New-Object System.Windows.Controls.StackPanel

            $top = New-Object System.Windows.Controls.DockPanel
            $healthB = New-Object System.Windows.Controls.Border
            $healthB.CornerRadius = "3"; $healthB.BorderThickness = "1"; $healthB.Padding = "6,1"; $healthB.VerticalAlignment = "Center"
            [System.Windows.Controls.DockPanel]::SetDock($healthB, "Right")
            $hbTxt = New-Object System.Windows.Controls.TextBlock
            $hbTxt.Text = $drv.HealthBadge; $hbTxt.FontSize = 10; $hbTxt.FontWeight = "Bold"
            if ($drv.HealthTone -eq "Bad") {
                $healthB.Background = "#7F1D1D"; $healthB.BorderBrush = "#EF4444"; $hbTxt.Foreground = "#FECACA"
            } elseif ($drv.HealthTone -eq "Warn") {
                $healthB.Background = "#78350F"; $healthB.BorderBrush = "#F59E0B"; $hbTxt.Foreground = "#FDE68A"
            } else {
                $healthB.Background = "#14532D"; $healthB.BorderBrush = "#22C55E"; $hbTxt.Foreground = "#BBF7D0"
            }
            $healthB.Child = $hbTxt
            [void]$top.Children.Add($healthB)

            $typeB = New-Object System.Windows.Controls.Border
            $typeB.Background = "#27272A"; $typeB.BorderBrush = "#3F3F46"; $typeB.BorderThickness = "1"
            $typeB.CornerRadius = "3"; $typeB.Padding = "5,1"; $typeB.Margin = "0,0,6,0"; $typeB.VerticalAlignment = "Center"
            [System.Windows.Controls.DockPanel]::SetDock($typeB, "Left")
            $tbTxt = New-Object System.Windows.Controls.TextBlock
            $tbTxt.Text = "$($drv.MediaTag) | $($drv.SizeGB) GB"; $tbTxt.FontSize = 9.5; $tbTxt.FontWeight = "Bold"; $tbTxt.Foreground = "#E4E4E7"
            $typeB.Child = $tbTxt
            [void]$top.Children.Add($typeB)

            $titleTxt = New-Object System.Windows.Controls.TextBlock
            $titleTxt.Text = "$($drv.VolumesShort) - $($drv.Model)"
            $titleTxt.FontSize = 11.5; $titleTxt.FontWeight = "SemiBold"; $titleTxt.Foreground = "#FFFFFF"
            $titleTxt.TextTrimming = "CharacterEllipsis"; $titleTxt.VerticalAlignment = "Center"
            [void]$top.Children.Add($titleTxt)
            [void]$sp.Children.Add($top)

            $bar = New-Object System.Windows.Controls.ProgressBar
            $bar.Minimum = 0; $bar.Maximum = 100; $bar.Value = $drv.BarValue; $bar.Height = 5; $bar.Margin = "0,6,0,4"
            $bar.Background = "#1B1B22"; $bar.BorderThickness = "0"
            $bar.Foreground = if ($drv.HealthTone -eq "Bad") { "#EF4444" } elseif ($drv.HealthTone -eq "Warn") { "#F59E0B" } else { "#22C55E" }
            [void]$sp.Children.Add($bar)

            $subTxt = New-Object System.Windows.Controls.TextBlock
            $metaPart = if ($drv.TelemetryMeta) { "  |  $($drv.TelemetryMeta)" } else { "" }
            $subTxt.Text = "Disk $($drv.Index): $($drv.VolumesDetail)$metaPart"
            $subTxt.FontSize = 10.5; $subTxt.Foreground = "#9CA3AF"; $subTxt.TextTrimming = "CharacterEllipsis"
            [void]$sp.Children.Add($subTxt)

            $card.Child = $sp
            [void]$ctrl.PnlHomeDrives.Children.Add($card)
        }
    }

    $refreshStatuses = {
        foreach ($id in $ui.TweakRows.Keys) {
            $row = $ui.TweakRows[$id]
            $st = Get-ReacxTweakStatus -Tweak $row.Tweak -OsInfo $osInfo
            $row.StatusTxt.Text = $st
            if ($st -eq "OS-Restricted") {
                $row.CheckBox.IsEnabled = $false; $row.CheckBox.IsChecked = $false
                $row.RowBorder.Opacity = 0.48
                $row.StatusBdr.Background = "#27272A"; $row.StatusBdr.BorderBrush = "#52525B"; $row.StatusTxt.Foreground = "#A1A1AA"
            } elseif ($st -eq "Applied") {
                $row.CheckBox.IsEnabled = $true; $row.RowBorder.Opacity = 1.0
                $row.StatusBdr.Background = "#14532D"; $row.StatusBdr.BorderBrush = "#22C55E"; $row.StatusTxt.Foreground = "#BBF7D0"
            } elseif ($st -eq "Partial") {
                $row.CheckBox.IsEnabled = $true; $row.RowBorder.Opacity = 1.0
                $row.StatusBdr.Background = "#451A03"; $row.StatusBdr.BorderBrush = "#F59E0B"; $row.StatusTxt.Foreground = "#FDE68A"
            } else {
                $row.CheckBox.IsEnabled = $true; $row.RowBorder.Opacity = 1.0
                $row.StatusBdr.Background = "#18181B"; $row.StatusBdr.BorderBrush = "#3F3F46"; $row.StatusTxt.Foreground = "#D4D4D8"
            }
        }
        & $updateSelectedTweakCounts
        & $refreshHomeEnabledTweaks
    }

    $buildTweaksList = {
        $ctrl.PnlSectionTweaks.Children.Clear()
        $ctrl.PnlWin7Tweaks.Children.Clear()
        $ui.TweakRows.Clear()
        $chkStyle = $window.FindResource("RedCheckBox")

        foreach ($t in $catalog) {
            $sup = Test-ReacxTweakSupported -Tweak $t -OsInfo $osInfo

            $bdr = New-Object System.Windows.Controls.Border
            $bdr.Background = "#141419"; $bdr.BorderBrush = "#2C2C36"; $bdr.BorderThickness = "1"
            $bdr.CornerRadius = "5"; $bdr.Padding = "10,8"; $bdr.Margin = "0,0,0,6"
            $bdr.ToolTip = "$($t.Description)`r`nSupported OS: $($t.SupportedOS -join ', ')"

            $sp = New-Object System.Windows.Controls.StackPanel
            $top = New-Object System.Windows.Controls.DockPanel

            $chk = New-Object System.Windows.Controls.CheckBox
            $chk.Style = $chkStyle; $chk.Content = $t.Name; $chk.FontWeight = "SemiBold"
            $chk.Add_Checked({ & $updateSelectedTweakCounts })
            $chk.Add_Unchecked({ & $updateSelectedTweakCounts })
            [void]$top.Children.Add($chk)

            $badgeStack = New-Object System.Windows.Controls.StackPanel
            $badgeStack.Orientation = "Horizontal"
            [System.Windows.Controls.DockPanel]::SetDock($badgeStack, "Right")

            if ($t.RequiresRestart) {
                $restB = New-Object System.Windows.Controls.Border
                $restB.Background = "#2E1065"; $restB.BorderBrush = "#7C3AED"; $restB.BorderThickness = "1"
                $restB.CornerRadius = "3"; $restB.Padding = "5,1"; $restB.Margin = "0,0,4,0"
                $restT = New-Object System.Windows.Controls.TextBlock; $restT.FontSize = 9.5; $restT.FontWeight = "Bold"; $restT.Text = "Restart"; $restT.Foreground = "#DDD6FE"
                $restB.Child = $restT; [void]$badgeStack.Children.Add($restB)
            }

            $rb = New-Object System.Windows.Controls.Border
            $rb.CornerRadius = "3"; $rb.BorderThickness = "1"; $rb.Padding = "5,1"; $rb.Margin = "0,0,4,0"
            $rt = New-Object System.Windows.Controls.TextBlock; $rt.FontSize = 9.5; $rt.FontWeight = "Bold"; $rt.Text = $t.RiskLevel
            if ($t.RiskLevel -eq "Advanced") { $rb.Background = "#7F1D1D"; $rb.BorderBrush = "#EF4444"; $rt.Foreground = "#FECACA" }
            elseif ($t.RiskLevel -eq "Moderate") { $rb.Background = "#78350F"; $rb.BorderBrush = "#F59E0B"; $rt.Foreground = "#FDE68A" }
            else { $rb.Background = "#064E3B"; $rb.BorderBrush = "#10B981"; $rt.Foreground = "#A7F3D0" }
            $rb.Child = $rt; [void]$badgeStack.Children.Add($rb)

            $sb = New-Object System.Windows.Controls.Border
            $sb.CornerRadius = "3"; $sb.BorderThickness = "1"; $sb.Padding = "5,1"
            $stTxt = New-Object System.Windows.Controls.TextBlock; $stTxt.FontSize = 9.5; $stTxt.FontWeight = "Bold"
            $sb.Child = $stTxt; [void]$badgeStack.Children.Add($sb)
            [void]$top.Children.Add($badgeStack)
            [void]$sp.Children.Add($top)

            $sub = New-Object System.Windows.Controls.TextBlock
            $sub.Text = $t.Description; $sub.FontSize = 11; $sub.Foreground = "#9CA3AF"; $sub.TextWrapping = "Wrap"; $sub.Margin = "23,3,0,0"
            [void]$sp.Children.Add($sub)

            $bdr.Child = $sp
            if ($t.Category -eq "Win7Tweaks") {
                [void]$ctrl.PnlWin7Tweaks.Children.Add($bdr)
            } else {
                [void]$ctrl.PnlSectionTweaks.Children.Add($bdr)
            }

            $ui.TweakRows[$t.Id] = New-Object PSObject -Property @{
                Tweak = $t; Supported = $sup; RowBorder = $bdr; CheckBox = $chk; StatusBdr = $sb; StatusTxt = $stTxt
            }
        }
        & $refreshStatuses
    }

    $applySectionFilter = {
        $sec = $ui.CurrentSection
        $isGlobal = ($sec -eq "SearchAll")
        $qGlobal = "$($ctrl.TxtSidebarSearch.Text)".Trim().ToLowerInvariant()
        $qLocal  = "$($ctrl.TxtSectionSearch.Text)".Trim().ToLowerInvariant()
        $hideUnsup = [bool]$ctrl.ChkHideUnsupported.IsChecked

        $totalInSec = 0; $shownInSec = 0
        foreach ($row in $ui.TweakRows.Values) {
            $t = $row.Tweak
            if ($t.Category -eq "Win7Tweaks") { continue }
            $inSec = $isGlobal -or ($t.Category -eq $sec)
            if (-not $inSec) {
                $row.RowBorder.Visibility = "Collapsed"
                continue
            }
            $totalInSec++
            $q = if ($isGlobal) { $qGlobal } else { $qLocal }
            $matchQ = (-not $q) -or $t.Name.ToLowerInvariant().Contains($q) -or $t.Description.ToLowerInvariant().Contains($q) -or $t.Category.ToLowerInvariant().Contains($q)
            $matchLocal = (-not $isGlobal) -or (-not $qLocal) -or $t.Name.ToLowerInvariant().Contains($qLocal) -or $t.Description.ToLowerInvariant().Contains($qLocal)
            $matchOs = $row.Supported -or (-not $hideUnsup)
            if ($matchQ -and $matchLocal -and $matchOs) {
                $row.RowBorder.Visibility = "Visible"
                $shownInSec++
            } else {
                $row.RowBorder.Visibility = "Collapsed"
            }
        }
        $ctrl.TxtSectionCount.Text = "($shownInSec of $totalInSec tweaks)"
    }

    $switchSection = {
        param([string]$SectionKey, [string]$Title = "", [string]$SearchLabel = "", [bool]$SaveAsLast = $true)
        $ui.CurrentSection = $SectionKey
        if ($SaveAsLast -and $SectionKey -ne "SearchAll") {
            $ui.LastSectionMeta = @{ Key = $SectionKey; Title = $Title; Label = $SearchLabel }
        }
        $isTweakSec = (@("EssentialUI", "PrivacyTelemetry", "GamingNetworkServices", "GpuTweaks", "SearchAll") -contains $SectionKey)
        $ctrl.PanelHome.Visibility          = if ($SectionKey -eq "Home") { "Visible" } else { "Collapsed" }
        $ctrl.PanelPresets.Visibility       = if ($SectionKey -eq "Presets") { "Visible" } else { "Collapsed" }
        $ctrl.PanelTweaksSection.Visibility = if ($isTweakSec) { "Visible" } else { "Collapsed" }
        $ctrl.PanelApps.Visibility          = if ($SectionKey -eq "Apps") { "Visible" } else { "Collapsed" }
        $ctrl.PanelWin7.Visibility          = if ($SectionKey -eq "Win7") { "Visible" } else { "Collapsed" }
        $ctrl.PanelDebloat.Visibility       = if ($SectionKey -eq "Debloat") { "Visible" } else { "Collapsed" }
        $ctrl.PanelConfig.Visibility        = if ($SectionKey -eq "Config") { "Visible" } else { "Collapsed" }
        $ctrl.PanelUpdates.Visibility       = if ($SectionKey -eq "Updates") { "Visible" } else { "Collapsed" }
        $ctrl.PanelWin7Drivers.Visibility   = if ($SectionKey -eq "Win7Drivers") { "Visible" } else { "Collapsed" }

        if ($isTweakSec) {
            $ctrl.TxtSectionTitle.Text = $Title
            $ctrl.TxtSearchScopeLabel.Text = if ($SearchLabel) { "Search ${SearchLabel}:" } else { "Filter results:" }
            $ctrl.PnlGpuDrivers.Visibility = if ($SectionKey -eq "GpuTweaks") { "Visible" } else { "Collapsed" }
            & $applySectionFilter
        }
    }

    $ctrl.NavHome.Add_Checked({      & $switchSection "Home" "Home" "" })
    $ctrl.NavPresets.Add_Checked({   & $switchSection "Presets" "Presets" "" })
    $ctrl.NavEssential.Add_Checked({ & $switchSection "EssentialUI" "Essential & UI Tweaks" "Essential & UI" })
    $ctrl.NavPrivacy.Add_Checked({   & $switchSection "PrivacyTelemetry" "Privacy & Telemetry Tweaks" "Privacy" })
    $ctrl.NavGaming.Add_Checked({    & $switchSection "GamingNetworkServices" "Gaming, Network & Services" "Gaming & Net" })
    $ctrl.NavGpu.Add_Checked({       & $switchSection "GpuTweaks" "NVIDIA & AMD GPU Tweaks & Drivers" "GPU Tweaks" })
    $ctrl.NavApps.Add_Checked({      & $switchSection "Apps" "" "" })
    $ctrl.NavWin7.Add_Checked({      & $switchSection "Win7" "" "" })
    $ctrl.NavDebloat.Add_Checked({   & $switchSection "Debloat" "" "" })
    $ctrl.NavConfig.Add_Checked({    & $switchSection "Config" "" "" })
    $ctrl.NavUpdates.Add_Checked({     & $switchSection "Updates" "" "" })
    $ctrl.NavWin7Drivers.Add_Checked({ & $switchSection "Win7Drivers" "" "" })
    $ctrl.BtnWin7GoDrivers.Add_Click({ $ctrl.NavWin7Drivers.IsChecked = $true })

    $ctrl.BtnHomeGoPresets.Add_Click({ $ctrl.NavPresets.IsChecked = $true })
    $ctrl.BtnHomeGoApps.Add_Click({
        if ($isWin7Ed -and (-not $hasWinget)) { $ctrl.NavWin7Drivers.IsChecked = $true } else { $ctrl.NavApps.IsChecked = $true }
    })
    $ctrl.BtnHomeGoTweaks.Add_Click({  $ctrl.NavEssential.IsChecked = $true })
    $ctrl.BtnRefreshHomeSpecs.Add_Click({ & $refreshHomeHardware; $ctrl.TxtStatus.Text = "Specs & drives refreshed" })
    $ctrl.BtnRefreshDrives.Add_Click({    & $refreshHomeHardware; $ctrl.TxtStatus.Text = "Drives refreshed" })

    $ctrl.TxtSidebarSearch.Add_GotFocus({  $ctrl.BdrSidebarSearch.BorderBrush = "#EF4444" })
    $ctrl.TxtSidebarSearch.Add_LostFocus({ $ctrl.BdrSidebarSearch.BorderBrush = "#2C2C36" })
    $ctrl.TxtSidebarSearch.Add_TextChanged({
        $q = "$($ctrl.TxtSidebarSearch.Text)".Trim()
        $ctrl.TxtSidebarSearchHint.Visibility = if ("$($ctrl.TxtSidebarSearch.Text)".Length -gt 0) { "Collapsed" } else { "Visible" }
        if ($ui.LastSectionMeta.Key -eq "Apps") {
            $ctrl.TxtAppSearch.Text = $q
            return
        }
        if ($q) {
            & $switchSection "SearchAll" "Search Results: '$q'" "" $false
        } else {
            $m = $ui.LastSectionMeta
            & $switchSection $m.Key $m.Title $m.Label $false
        }
    })
    $ctrl.BtnClearSidebarSearch.Add_Click({ $ctrl.TxtSidebarSearch.Text = "" })

    # --- Batch App Installs (Winget + Chocolatey) ---
    $getSelectedPkgManager = { if ($ctrl.OptPkgChoco.IsChecked) { "Chocolatey" } else { "Winget" } }

    $updateSelectedAppCount = {
        $n = @($ui.AppRows.Values | Where-Object { $_.CheckBox.IsChecked -and $_.CheckBox.IsEnabled }).Count
        $ctrl.BtnInstallApps.Content = "Install Selected Apps ($n)"
    }

    $updatePkgManagerUi = {
        $mgr = & $getSelectedPkgManager
        $chocoReady = Test-ReacxChocoExists
        $wgTxt = if ($hasWinget) { "Ready" } else { "Unavailable ($($osInfo.OsKey))" }
        $chTxt = if ($chocoReady) { "Installed" } else { "Not Installed (auto-installs or click Install Chocolatey)" }
        $ctrl.TxtAppMgrStatus.Text = "Winget: $wgTxt | Chocolatey: $chTxt"
        $ctrl.TxtWingetStatus.Text = "Winget: $wgTxt | Chocolatey: $chTxt"
        $ctrl.BtnInstallChoco.Visibility = if ($chocoReady) { "Collapsed" } else { "Visible" }
        $ctrl.BtnChocoUpgradeAll.IsEnabled = $chocoReady

        foreach ($row in $ui.AppRows.Values) {
            $a = $row.App
            $pkgId = if ($mgr -eq "Winget") { $a.WingetId } else { $a.ChocoId }
            if ($pkgId) {
                $row.CheckBox.IsEnabled = $true
                $row.CardBorder.Opacity = 1.0
                $row.PkgBadge.Text = if ($mgr -eq "Winget") { "winget: $pkgId" } else { "choco: $pkgId" }
                $row.PkgBadge.Foreground = "#9CA3AF"
            } else {
                $row.CheckBox.IsEnabled = $false
                $row.CheckBox.IsChecked = $false
                $row.CardBorder.Opacity = 0.45
                $row.PkgBadge.Text = "Winget only"
                $row.PkgBadge.Foreground = "#F59E0B"
            }
        }
        & $updateSelectedAppCount
    }

    $applyAppsFilter = {
        $q = "$($ctrl.TxtAppSearch.Text)".Trim().ToLowerInvariant()
        $shown = 0
        $total = $ui.AppRows.Count
        foreach ($grp in $ui.AppGroups) {
            $grpShown = 0
            foreach ($row in $grp.Rows) {
                $a = $row.App
                $m = (-not $q) -or $a.Name.ToLowerInvariant().Contains($q) -or $a.Description.ToLowerInvariant().Contains($q) -or $a.Category.ToLowerInvariant().Contains($q) -or ("$($a.WingetId)".ToLowerInvariant().Contains($q)) -or ("$($a.ChocoId)".ToLowerInvariant().Contains($q))
                if ($m) {
                    $row.CardBorder.Visibility = "Visible"
                    $grpShown++
                    $shown++
                } else {
                    $row.CardBorder.Visibility = "Collapsed"
                }
            }
            $grp.GroupPanel.Visibility = if ($grpShown -gt 0) { "Visible" } else { "Collapsed" }
        }
        $ctrl.TxtAppCount.Text = "($shown of $total apps)"
    }

    $buildAppsCatalog = {
        $ctrl.PnlAppsContainer.Children.Clear()
        $ui.AppRows.Clear()
        $ui.AppGroups = @()
        $chkStyle = $window.FindResource("RedCheckBox")

        $catOrder = @()
        foreach ($a in $appsCatalog) {
            if ($catOrder -notcontains $a.Category) { $catOrder += $a.Category }
        }
        foreach ($catName in $catOrder) {
            $grpPanel = New-Object System.Windows.Controls.StackPanel
            $grpPanel.Margin = "0,0,0,10"

            $hdr = New-Object System.Windows.Controls.TextBlock
            $hdr.Text = $catName.ToUpperInvariant()
            $hdr.FontSize = 11; $hdr.FontWeight = "Bold"; $hdr.Foreground = "#EF4444"
            $hdr.Margin = "2,0,0,5"
            [void]$grpPanel.Children.Add($hdr)

            $uGrid = New-Object System.Windows.Controls.Primitives.UniformGrid
            $uGrid.Columns = 2

            $grpRows = New-Object System.Collections.ArrayList
            foreach ($a in ($appsCatalog | Where-Object { $_.Category -eq $catName })) {
                $bdr = New-Object System.Windows.Controls.Border
                $bdr.Background = "#141419"; $bdr.BorderBrush = "#2C2C36"; $bdr.BorderThickness = "1"
                $bdr.CornerRadius = "5"; $bdr.Padding = "10,7"; $bdr.Margin = "0,0,6,6"

                $sp = New-Object System.Windows.Controls.StackPanel
                $topDock = New-Object System.Windows.Controls.DockPanel

                $chk = New-Object System.Windows.Controls.CheckBox
                $chk.Style = $chkStyle; $chk.Content = $a.Name; $chk.FontWeight = "SemiBold"
                $chk.Add_Checked({ & $updateSelectedAppCount })
                $chk.Add_Unchecked({ & $updateSelectedAppCount })
                [void]$topDock.Children.Add($chk)

                $pkgTxt = New-Object System.Windows.Controls.TextBlock
                $pkgTxt.FontSize = 10; $pkgTxt.Foreground = "#9CA3AF"; $pkgTxt.VerticalAlignment = "Center"
                [System.Windows.Controls.DockPanel]::SetDock($pkgTxt, "Right")
                [void]$topDock.Children.Add($pkgTxt)
                [void]$sp.Children.Add($topDock)

                $desc = New-Object System.Windows.Controls.TextBlock
                $desc.Text = $a.Description; $desc.FontSize = 11; $desc.Foreground = "#9CA3AF"
                $desc.TextWrapping = "Wrap"; $desc.Margin = "23,2,0,0"
                [void]$sp.Children.Add($desc)

                $bdr.Child = $sp
                [void]$uGrid.Children.Add($bdr)

                $rowObj = New-Object PSObject -Property @{
                    App = $a; CardBorder = $bdr; CheckBox = $chk; PkgBadge = $pkgTxt
                }
                $ui.AppRows[$a.Id] = $rowObj
                [void]$grpRows.Add($rowObj)
            }
            [void]$grpPanel.Children.Add($uGrid)
            [void]$ctrl.PnlAppsContainer.Children.Add($grpPanel)
            $ui.AppGroups += (New-Object PSObject -Property @{ GroupPanel = $grpPanel; Rows = $grpRows.ToArray() })
        }
        & $updatePkgManagerUi
        & $applyAppsFilter
    }

    $ctrl.OptPkgWinget.Add_Checked({ & $updatePkgManagerUi })
    $ctrl.OptPkgChoco.Add_Checked({  & $updatePkgManagerUi })
    $ctrl.TxtAppSearch.Add_TextChanged({ & $applyAppsFilter })
    $ctrl.BtnClearAppSearch.Add_Click({ $ctrl.TxtAppSearch.Text = "" })
    $ctrl.BtnAppSelectEssentials.Add_Click({
        foreach ($r in $ui.AppRows.Values) {
            if ($r.CheckBox.IsEnabled -and $r.CardBorder.Visibility -eq "Visible") {
                $r.CheckBox.IsChecked = [bool]$r.App.Essential
            }
        }
        & $updateSelectedAppCount
    })
    $ctrl.BtnAppSelectAll.Add_Click({
        foreach ($r in $ui.AppRows.Values) {
            if ($r.CheckBox.IsEnabled -and $r.CardBorder.Visibility -eq "Visible") { $r.CheckBox.IsChecked = $true }
        }
        & $updateSelectedAppCount
    })
    $ctrl.BtnAppClear.Add_Click({
        foreach ($r in $ui.AppRows.Values) { $r.CheckBox.IsChecked = $false }
        & $updateSelectedAppCount
    })
    $ctrl.BtnInstallChoco.Add_Click({
        & $startWorker "Installing Chocolatey..." { [void](Install-ReacxChocolatey) } @{} { & $updatePkgManagerUi }
    })
    $ctrl.BtnInstallApps.Add_Click({
        $mgr = & $getSelectedPkgManager
        $ids = @($ui.AppRows.Values | Where-Object { $_.CheckBox.IsChecked -and $_.CheckBox.IsEnabled } | ForEach-Object { $_.App.Id })
        if ($ids.Count -eq 0) { $ctrl.TxtStatus.Text = "No apps selected"; return }
        & $startWorker "Installing $($ids.Count) apps via $mgr..." {
            param($Ids, $Mgr)
            Invoke-ReacxBatchAppInstall -AppIds $Ids -Manager $Mgr
        } @{ Ids = $ids; Mgr = $mgr } { & $updatePkgManagerUi }
    })

    # --- Win7 Drivers (Graphics, Audio, Chipset, SDIO) & .NET / Apps / Emulators (Chocolatey-Only) ---
    $updateWin7SelectedCount = {
        $drvN = @($ui.Win7DriverRows.Values | Where-Object { $_.CheckBox.IsChecked -and $_.CheckBox.IsEnabled }).Count
        $appN = @($ui.Win7AppRows.Values | Where-Object { $_.CheckBox.IsChecked -and $_.CheckBox.IsEnabled }).Count
        $ctrl.BtnInstallWin7Drivers.Content = "Install Drivers ($drvN)"
        $ctrl.BtnInstallWin7Apps.Content = "Install Apps ($appN)"
    }

    $updateWin7PkgUi = {
        $chocoReady = Test-ReacxChocoExists
        if ($chocoReady) {
            $ctrl.TxtWin7ChocoBadge.Text = "Chocolatey Ready (Win7)"
            $ctrl.BtnWin7InstallChoco.Content = "Chocolatey Installed"
        } else {
            $ctrl.TxtWin7ChocoBadge.Text = "Chocolatey Only (Auto-Bootstrap)"
            $ctrl.BtnWin7InstallChoco.Content = "Install Chocolatey"
        }
        foreach ($row in (@($ui.Win7DriverRows.Values) + @($ui.Win7AppRows.Values))) {
            $a = $row.App
            if ($a.ChocoId) {
                $row.CheckBox.IsEnabled = $true
                $row.CardBorder.Opacity = 1.0
                $row.PkgBadge.Text = "choco: $($a.ChocoId)"
                $row.PkgBadge.Foreground = "#9CA3AF"
            } else {
                $row.CheckBox.IsEnabled = $false
                $row.CheckBox.IsChecked = $false
                $row.CardBorder.Opacity = 0.45
                $row.PkgBadge.Text = "No Choco pkg"
                $row.PkgBadge.Foreground = "#F59E0B"
            }
        }
        & $updateWin7SelectedCount
    }

    $newWin7Card = {
        param($AppItem, [scriptblock]$OnToggle, $ChkStyle)
        $bdr = New-Object System.Windows.Controls.Border
        $bdr.Background = "#141419"; $bdr.BorderBrush = "#2C2C36"; $bdr.BorderThickness = "1"
        $bdr.CornerRadius = "5"; $bdr.Padding = "9,6"; $bdr.Margin = "0,0,0,5"

        $sp = New-Object System.Windows.Controls.StackPanel
        $dp = New-Object System.Windows.Controls.DockPanel

        $chk = New-Object System.Windows.Controls.CheckBox
        $chk.Style = $ChkStyle; $chk.Content = $AppItem.Name; $chk.FontWeight = "SemiBold"
        $chk.Add_Checked($OnToggle)
        $chk.Add_Unchecked($OnToggle)
        [void]$dp.Children.Add($chk)

        $pkgTxt = New-Object System.Windows.Controls.TextBlock
        $pkgTxt.FontSize = 9.5; $pkgTxt.Foreground = "#9CA3AF"; $pkgTxt.VerticalAlignment = "Center"
        [System.Windows.Controls.DockPanel]::SetDock($pkgTxt, "Right")
        [void]$dp.Children.Add($pkgTxt)
        [void]$sp.Children.Add($dp)

        $sub = New-Object System.Windows.Controls.TextBlock
        $sub.Text = $AppItem.Description; $sub.FontSize = 10.5; $sub.Foreground = "#9CA3AF"; $sub.TextWrapping = "Wrap"; $sub.Margin = "23,2,0,0"
        [void]$sp.Children.Add($sub)

        $bdr.Child = $sp
        return (New-Object PSObject -Property @{
            App = $AppItem; CardBorder = $bdr; CheckBox = $chk; PkgBadge = $pkgTxt
        })
    }

    $buildWin7DriversAndAppsPanels = {
        $hw7 = Get-ReacxWin7HardwareSummary
        $ctrl.TxtWin7HwGpu.Text   = "GPU: $($hw7.GpuText)"
        $ctrl.TxtWin7HwAudio.Text = "Audio: $($hw7.AudioText)"
        $ctrl.TxtWin7HwNet.Text   = "Network: $($hw7.NetText)"

        $chkStyle = $window.FindResource("RedCheckBox")

        $ctrl.PnlWin7Drivers.Children.Clear()
        $ui.Win7DriverRows.Clear()
        $w7Drivers = Get-ReacxWin7DriversCatalog
        foreach ($d in $w7Drivers) {
            $rowObj = & $newWin7Card $d $updateWin7SelectedCount $chkStyle
            [void]$ctrl.PnlWin7Drivers.Children.Add($rowObj.CardBorder)
            $ui.Win7DriverRows[$d.Id] = $rowObj
        }

        $ctrl.PnlWin7Apps.Children.Clear()
        $ui.Win7AppRows.Clear()
        $w7Apps = @($appsCatalog | Where-Object { $_.Win7Pack })
        $w7Cats = @()
        foreach ($a in $w7Apps) { if ($w7Cats -notcontains $a.Category) { $w7Cats += $a.Category } }

        foreach ($cName in $w7Cats) {
            $hdr = New-Object System.Windows.Controls.TextBlock
            $hdr.Text = $cName.ToUpperInvariant()
            $hdr.FontSize = 10.5; $hdr.FontWeight = "Bold"; $hdr.Foreground = "#EF4444"
            $hdr.Margin = "2,6,0,4"
            [void]$ctrl.PnlWin7Apps.Children.Add($hdr)

            foreach ($a in ($w7Apps | Where-Object { $_.Category -eq $cName })) {
                $rowObj = & $newWin7Card $a $updateWin7SelectedCount $chkStyle
                [void]$ctrl.PnlWin7Apps.Children.Add($rowObj.CardBorder)
                $ui.Win7AppRows[$a.Id] = $rowObj
            }
        }
        & $updateWin7PkgUi
    }

    $ctrl.BtnWin7InstallChoco.Add_Click({
        & $startWorker "Installing Chocolatey for Win7..." { [void](Install-ReacxChocolatey) } @{} { & $updatePkgManagerUi; & $updateWin7PkgUi }
    })
    $ctrl.BtnWin7SelectDrvCore.Add_Click({
        $coreDrvIds = @("drv_realtek_audio", "drv_intel_chipset", "drv_sdio", "drv_openal", "drv_klite_full")
        foreach ($r in $ui.Win7DriverRows.Values) {
            if ($r.CheckBox.IsEnabled) { $r.CheckBox.IsChecked = ($coreDrvIds -contains $r.App.Id) }
        }
        & $updateWin7SelectedCount
    })
    $ctrl.BtnWin7DrvClear.Add_Click({
        foreach ($r in $ui.Win7DriverRows.Values) { $r.CheckBox.IsChecked = $false }
        & $updateWin7SelectedCount
    })
    $ctrl.BtnInstallWin7Drivers.Add_Click({
        $ids = @($ui.Win7DriverRows.Values | Where-Object { $_.CheckBox.IsChecked -and $_.CheckBox.IsEnabled } | ForEach-Object { $_.App.Id })
        if ($ids.Count -eq 0) { $ctrl.TxtStatus.Text = "No Win7 drivers selected"; return }
        & $startWorker "Installing $($ids.Count) Win7 drivers (Chocolatey)..." {
            param($Ids)
            Invoke-ReacxBatchAppInstall -AppIds $Ids -Manager "Chocolatey"
        } @{ Ids = $ids } { & $updatePkgManagerUi; & $updateWin7PkgUi }
    })
    $ctrl.BtnWin7NvLegacy.Add_Click({    Start-Process "https://www.nvidia.com/Download/Find.aspx?lang=en-us" })
    $ctrl.BtnWin7AmdLegacy.Add_Click({   Start-Process "https://www.amd.com/en/support/download/drivers.html" })
    $ctrl.BtnWin7IntelLegacy.Add_Click({ Start-Process "https://www.intel.com/content/www/us/en/download-center/home.html" })
    $ctrl.BtnWin7RealtekWeb.Add_Click({  Start-Process "https://www.realtek.com/Download/List?cate_id=593" })
    $ctrl.BtnWin7DevMgmt.Add_Click({     try { Start-Process "devmgmt.msc" } catch { Write-ReacxLog "Could not launch Device Manager: $($_.Exception.Message)" "WARN" } })

    $ctrl.BtnWin7SelectPack.Add_Click({
        $coreIds = @("app_dotnet48", "app_dotnet6", "app_vcredist", "app_directx", "app_supermium", "app_steam", "app_7zip")
        foreach ($r in $ui.Win7AppRows.Values) {
            if ($r.CheckBox.IsEnabled) { $r.CheckBox.IsChecked = ($coreIds -contains $r.App.Id) }
        }
        & $updateWin7SelectedCount
    })
    $ctrl.BtnWin7SelectEmus.Add_Click({
        foreach ($r in $ui.Win7AppRows.Values) {
            if ($r.CheckBox.IsEnabled) { $r.CheckBox.IsChecked = ($r.App.Category -eq "Emulators") }
        }
        & $updateWin7SelectedCount
    })
    $ctrl.BtnWin7AppsClear.Add_Click({
        foreach ($r in $ui.Win7AppRows.Values) { $r.CheckBox.IsChecked = $false }
        & $updateWin7SelectedCount
    })
    $ctrl.BtnInstallWin7Apps.Add_Click({
        $ids = @($ui.Win7AppRows.Values | Where-Object { $_.CheckBox.IsChecked -and $_.CheckBox.IsEnabled } | ForEach-Object { $_.App.Id })
        if ($ids.Count -eq 0) { $ctrl.TxtStatus.Text = "No Win7 apps selected"; return }
        & $startWorker "Installing $($ids.Count) Win7 apps (Chocolatey)..." {
            param($Ids)
            Invoke-ReacxBatchAppInstall -AppIds $Ids -Manager "Chocolatey"
        } @{ Ids = $ids } { & $updatePkgManagerUi; & $updateWin7PkgUi }
    })
    $ctrl.BtnWin7Net48Web.Add_Click({ Start-Process "https://go.microsoft.com/fwlink/?linkid=2088631" })
    $ctrl.BtnWin7KbTls.Add_Click({    Start-Process "https://www.catalog.update.microsoft.com/Search.aspx?q=KB3140245" })

    $runWin7Tweaks = {
        param([string]$Act)
        $ids = @($ui.TweakRows.Values | Where-Object { $_.Tweak.Category -eq "Win7Tweaks" -and $_.CheckBox.IsChecked -and $_.Supported } | ForEach-Object { $_.Tweak.Id })
        if ($ids.Count -eq 0) { $ctrl.TxtStatus.Text = "No Win7 tweaks selected"; return }
        & $startWorker "$Act $($ids.Count) Win7 tweaks..." {
            param($Ids, $A)
            $cat = Get-ReacxTweaksCatalog
            Invoke-ReacxBatchTweaks -TweakIds $Ids -Catalog $cat -Action $A
        } @{ Ids = $ids; A = $Act } { & $refreshStatuses }
    }
    $ctrl.BtnWin7RunTweaks.Add_Click({  & $runWin7Tweaks "Apply" })
    $ctrl.BtnWin7UndoTweaks.Add_Click({ & $runWin7Tweaks "Revert" })

    $ctrl.TxtSectionSearch.Add_TextChanged({ & $applySectionFilter })
    $ctrl.BtnClearSearch.Add_Click({ $ctrl.TxtSectionSearch.Text = "" })
    $ctrl.ChkHideUnsupported.Add_Checked({ & $applySectionFilter })
    $ctrl.ChkHideUnsupported.Add_Unchecked({ & $applySectionFilter })

    $buildAppxChecklist = {
        $ctrl.PnlAppxList.Children.Clear(); $ui.AppxRows.Clear()
        $chkStyle = $window.FindResource("RedCheckBox")
        if (@("Win10", "Win11") -notcontains $osInfo.OsKey) {
            $ctrl.TxtAppxNotice.Text = "Appx bloatware checklist is Win10/11 only (disabled on $($osInfo.OsKey))."
            $ctrl.BtnRemoveAppx.IsEnabled = $false; $ctrl.BtnRefreshAppx.IsEnabled = $false
            return
        }
        foreach ($b in (Get-ReacxBloatwareList)) {
            $cb = New-Object System.Windows.Controls.CheckBox
            $cb.Style = $chkStyle; $cb.Margin = "0,3"; $cb.IsChecked = [bool]$b.IsInstalled
            $tag = if ($b.IsInstalled) { "[Installed]" } else { "[Not Installed]" }
            $cb.Content = "$($b.Name) $tag - $($b.Note)"
            $cb.Foreground = if ($b.IsInstalled) { "#F3F4F6" } else { "#6B7280" }
            [void]$ctrl.PnlAppxList.Children.Add($cb)
            $ui.AppxRows[$b.Id] = $cb
        }
    }

    $buildStartupList = {
        $ctrl.PnlStartupList.Children.Clear(); $ui.StartupRows.Clear()
        $chkStyle = $window.FindResource("RedCheckBox")
        foreach ($e in (Get-ReacxStartupEntries)) {
            $cb = New-Object System.Windows.Controls.CheckBox
            $cb.Style = $chkStyle; $cb.Margin = "0,4"
            $cb.Content = "[$($e.Scope)] $($e.Name)"
            $cb.ToolTip = "$($e.RegPath)`r`n$($e.Command)"
            $cb.Tag = $e
            [void]$ctrl.PnlStartupList.Children.Add($cb)
            $ui.StartupRows["$($e.Scope)|$($e.Name)"] = $cb
        }
    }

    # --- Presets & Tweak Execution ---
    $selectPreset = {
        param([string]$Name)
        $ids = Get-ReacxPresetIds -PresetName $Name
        $count = 0
        foreach ($row in $ui.TweakRows.Values) {
            $m = ($ids -contains $row.Tweak.Id) -and $row.Supported
            $row.CheckBox.IsChecked = $m
            if ($m) { $count++ }
        }
        & $updateSelectedTweakCounts
        $ctrl.TxtStatus.Text = "$Name preset: $count selected"
        Write-ReacxLog "Selected '$Name' preset ($count supported tweaks)." "INFO"
    }

    $runTweaksAction = {
        param([string]$Act)
        $ids = @($ui.TweakRows.Values | Where-Object { $_.CheckBox.IsChecked -and $_.Supported } | ForEach-Object { $_.Tweak.Id })
        if ($ids.Count -eq 0) { $ctrl.TxtStatus.Text = "No tweaks selected"; return }
        & $startWorker "$Act $($ids.Count) tweaks..." {
            param($Ids, $A)
            $cat = Get-ReacxTweaksCatalog
            Invoke-ReacxBatchTweaks -TweakIds $Ids -Catalog $cat -Action $A
        } @{ Ids = $ids; A = $Act } { & $refreshStatuses }
    }

    $ctrl.BtnPresetGaming.Add_Click({   & $selectPreset "Gaming" })
    $ctrl.BtnPresetStandard.Add_Click({ & $selectPreset "Standard" })
    $ctrl.BtnPresetMinimal.Add_Click({  & $selectPreset "Minimal" })
    $ctrl.BtnRunPresetGaming.Add_Click({   & $selectPreset "Gaming"; & $runTweaksAction "Apply" })
    $ctrl.BtnRunPresetStandard.Add_Click({ & $selectPreset "Standard"; & $runTweaksAction "Apply" })
    $ctrl.BtnRunPresetMinimal.Add_Click({  & $selectPreset "Minimal"; & $runTweaksAction "Apply" })
    $ctrl.BtnPresetClear.Add_Click({
        foreach ($r in $ui.TweakRows.Values) { $r.CheckBox.IsChecked = $false }
        & $updateSelectedTweakCounts
        $ctrl.TxtStatus.Text = "Selection cleared"
    })
    $ctrl.BtnRefreshStatus.Add_Click({ & $refreshStatuses; $ctrl.TxtStatus.Text = "Status refreshed" })
    $ctrl.BtnTweaksRefresh.Add_Click({ & $refreshStatuses; $ctrl.TxtStatus.Text = "Status refreshed" })

    $ctrl.BtnRunTweaks.Add_Click({  & $runTweaksAction "Apply" })
    $ctrl.BtnUndoTweaks.Add_Click({ & $runTweaksAction "Revert" })
    $ctrl.BtnTweaksRun.Add_Click({  & $runTweaksAction "Apply" })
    $ctrl.BtnTweaksUndo.Add_Click({ & $runTweaksAction "Revert" })

    # --- NVIDIA & AMD Driver / Tool Installers ---
    $wireWingetBtn = {
        param($Button, [string]$PkgId, [string]$DisplayName)
        $Button.Tag = @{ Id = $PkgId; Name = $DisplayName }
        $Button.Add_Click({
            param($s, $e)
            $meta = $s.Tag
            & $startWorker "Installing $($meta.Name)..." {
                param($Id, $Name)
                Invoke-ReacxWingetInstall -PackageId $Id -DisplayName $Name
            } @{ Id = $meta.Id; Name = $meta.Name } $null
        })
    }
    & $wireWingetBtn $ctrl.BtnNvCleanstall   "TechPowerUp.NVCleanstall"             "NVCleanstall"
    & $wireWingetBtn $ctrl.BtnNvInspector    "Orbmu2k.nvidiaProfileInspector"       "NVIDIA Profile Inspector"
    & $wireWingetBtn $ctrl.BtnAmdOcat        "AMD.OCAT"                             "AMD OCAT"
    & $wireWingetBtn $ctrl.BtnAmdUxtu        "JamesCJ60.Universalx86TuningUtility"  "Universal x86 Tuning Utility"
    & $wireWingetBtn $ctrl.BtnGpuDdu         "Wagnardsoft.DisplayDriverUninstaller" "Display Driver Uninstaller (DDU)"
    & $wireWingetBtn $ctrl.BtnGpuAfterburner "Guru3D.Afterburner"                   "MSI Afterburner"
    & $wireWingetBtn $ctrl.BtnGpuRtss        "Guru3D.RTSS"                          "RivaTuner Statistics Server"
    & $wireWingetBtn $ctrl.BtnGpuZ           "TechPowerUp.GPU-Z"                    "GPU-Z"
    & $wireWingetBtn $ctrl.BtnGpuCapFrameX   "CXWorld.CapFrameX"                    "CapFrameX"

    $ctrl.BtnNvDriverSite.Add_Click({ Start-Process "https://www.nvidia.com/en-us/geforce/drivers/" })
    $ctrl.BtnAmdDriverSite.Add_Click({ Start-Process "https://www.amd.com/en/support/download/drivers.html" })
    $ctrl.BtnNvCleanCache.Add_Click({ & $startWorker "Cleaning NVIDIA cache..." { Invoke-ReacxShaderCacheClean -Vendor "NVIDIA" } @{} $null })
    $ctrl.BtnAmdCleanCache.Add_Click({ & $startWorker "Cleaning AMD cache..." { Invoke-ReacxShaderCacheClean -Vendor "AMD" } @{} $null })

    # --- Repairs, DNS, Profiles, Debloat & Updates ---
    $ctrl.BtnRestorePoint.Add_Click({ & $startWorker "Creating restore point..." { New-ReacxRestorePoint } @{} $null })
    $ctrl.BtnSfc.Add_Click({ & $startWorker "Running sfc /scannow..." { Invoke-ReacxSfc } @{} $null })
    $ctrl.BtnDism.Add_Click({ & $startWorker "Running DISM..." { Invoke-ReacxDism } @{} $null })
    $ctrl.BtnCleanTempWu.Add_Click({ & $startWorker "Cleaning Temp & WU cache..." { Invoke-ReacxCleanup } @{} $null })
    $ctrl.BtnRestartExplorer.Add_Click({ Restart-ReacxExplorer; $ctrl.TxtStatus.Text = "Explorer restarted" })

    $ctrl.BtnDnsCloudflare.Add_Click({ & $startWorker "Setting Cloudflare DNS..." { Set-ReacxDns -Primary "1.1.1.1" -Secondary "1.0.0.1" -Label "Cloudflare" } @{} $null })
    $ctrl.BtnDnsQuad9.Add_Click({ & $startWorker "Setting Quad9 DNS..." { Set-ReacxDns -Primary "9.9.9.9" -Secondary "149.112.112.112" -Label "Quad9" } @{} $null })
    $ctrl.BtnDnsGoogle.Add_Click({ & $startWorker "Setting Google DNS..." { Set-ReacxDns -Primary "8.8.8.8" -Secondary "8.8.4.4" -Label "Google" } @{} $null })
    $ctrl.BtnDnsDhcp.Add_Click({ & $startWorker "Resetting DNS to DHCP..." { Set-ReacxDns -Primary "" -Secondary "" -Label "DHCP" } @{} $null })
    $ctrl.BtnFlushWinsock.Add_Click({ & $startWorker "Resetting Winsock & DNS..." { Invoke-ReacxNetworkReset } @{} $null })

    $ctrl.BtnExportJson.Add_Click({
        $dlg = New-Object Microsoft.Win32.SaveFileDialog; $dlg.Filter = "JSON (*.json)|*.json"; $dlg.FileName = "reacx-profile.json"
        if ($dlg.ShowDialog()) {
            $ids = @($ui.TweakRows.Values | Where-Object { $_.CheckBox.IsChecked } | ForEach-Object { $_.Tweak.Id })
            $prof = New-Object PSObject -Property @{ tool = "Reacx"; exportedAt = (Get-Date).ToString("o"); tweaks = $ids }
            Write-ReacxTextFile -Path $dlg.FileName -Content (ConvertTo-ReacxJson $prof)
            $ctrl.TxtStatus.Text = "Exported profile"
        }
    })
    $ctrl.BtnImportJson.Add_Click({
        $dlg = New-Object Microsoft.Win32.OpenFileDialog; $dlg.Filter = "JSON (*.json)|*.json"
        if ($dlg.ShowDialog()) {
            $prof = ConvertFrom-ReacxJson (Read-ReacxTextFile $dlg.FileName)
            foreach ($r in $ui.TweakRows.Values) { $r.CheckBox.IsChecked = ($r.Supported -and ($prof.tweaks -contains $r.Tweak.Id)) }
            $ctrl.TxtStatus.Text = "Imported profile"
        }
    })
    $ctrl.BtnSaveLogoPng.Add_Click({
        $dlg = New-Object Microsoft.Win32.SaveFileDialog; $dlg.Filter = "PNG Image (*.png)|*.png"; $dlg.FileName = "reacx-logo.png"
        if ($dlg.ShowDialog()) {
            [void](New-ReacxLogoImage -Variant "AppLogo" -SavePath $dlg.FileName)
            $ctrl.TxtStatus.Text = "Saved Reacx Logo PNG"
        }
    })

    $ctrl.BtnRemoveAppx.Add_Click({
        $pkgs = @($ui.AppxRows.Keys | Where-Object { $ui.AppxRows[$_].IsChecked })
        if ($pkgs.Count -eq 0) { $ctrl.TxtStatus.Text = "No Appx selected"; return }
        & $startWorker "Removing $($pkgs.Count) Appx..." { param($P); Remove-ReacxAppxBloat -PackageIds $P } @{ P = $pkgs } { & $buildAppxChecklist }
    })
    $ctrl.BtnRefreshAppx.Add_Click({ & $buildAppxChecklist })

    $ctrl.BtnRemoveStartup.Add_Click({
        $sel = @($ui.StartupRows.Values | Where-Object { $_.IsChecked } | ForEach-Object { $_.Tag })
        if ($sel.Count -eq 0) { $ctrl.TxtStatus.Text = "No startup items selected"; return }
        & $startWorker "Removing $($sel.Count) startup entries..." {
            param($Entries)
            foreach ($e in $Entries) { Remove-ReacxStartupEntry -RegPath $e.RegPath -Name $e.Name }
        } @{ Entries = $sel } { & $buildStartupList }
    })
    $ctrl.BtnRefreshStartup.Add_Click({ & $buildStartupList })

    $ctrl.BtnWuDefault.Add_Click({ & $startWorker "Applying Default WU..." { Set-ReacxUpdatePolicy -Mode "Default" } @{} $null })
    $ctrl.BtnWuSecurity.Add_Click({ & $startWorker "Applying Security WU..." { Set-ReacxUpdatePolicy -Mode "Security" } @{} $null })
    $ctrl.BtnWuNoReboot.Add_Click({ & $startWorker "Disabling WU Auto-Reboot..." { Set-ReacxUpdatePolicy -Mode "NoAutoReboot" } @{} $null })
    $ctrl.BtnWingetUpgradeAll.Add_Click({ & $startWorker "Running winget upgrade --all..." { Invoke-ReacxWingetUpgradeAll } @{} $null })
    $ctrl.BtnChocoUpgradeAll.Add_Click({  & $startWorker "Running choco upgrade all..." { Invoke-ReacxChocoUpgradeAll } @{} $null })

    # DispatcherTimer for ProgressBar + Async Runspace Completion (no bottom console)
    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(120)
    $timer.Add_Tick({
        while ($script:ReacxState.LogQueue.Count -gt 0) {
            try { [void]$script:ReacxState.LogQueue.Dequeue() } catch { break }
        }
        if ($ui.ActiveWorker) {
            $window.Dispatcher.Invoke([Action]{
                $ctrl.PrgMain.Value = [int]$script:ReacxState.ProgressPct
                $ctrl.TxtStatus.Text = [string]$script:ReacxState.ProgressText
            })
            if ($ui.ActiveWorker.Handle.IsCompleted) {
                $w = $ui.ActiveWorker; $ui.ActiveWorker = $null
                try {
                    [void]$w.PowerShell.EndInvoke($w.Handle)
                    foreach ($e in $w.PowerShell.Streams.Error) { Write-ReacxLog "Worker error: $e" "ERR" }
                } catch {
                    Write-ReacxLog "Worker error: $($_.Exception.Message)" "ERR"
                } finally {
                    $w.PowerShell.Dispose(); $w.Runspace.Close(); $w.Runspace.Dispose()
                    & $setBusy $false "Done"
                    if ($w.OnComplete) { & $w.OnComplete }
                }
            }
        }
    })
    $timer.Start()

    $window.Add_Closed({
        $timer.Stop()
        if ($ui.ActiveWorker) { try { $ui.ActiveWorker.PowerShell.Stop(); $ui.ActiveWorker.PowerShell.Dispose(); $ui.ActiveWorker.Runspace.Dispose() } catch {} }
    })

    & $buildTweaksList
    & $buildAppsCatalog
    if ($isWin7Ed) { & $buildWin7DriversAndAppsPanels }
    & $refreshHomeHardware
    & $switchSection "Home" "Home" ""
    & $buildAppxChecklist
    & $buildStartupList
    Write-ReacxLog "Reacx v$($script:ReacxState.Version) ready | $($osInfo.ProductName) ($($osInfo.OsKey) Build $($osInfo.Build)) | GPU: $($gpuInfo.NamesText)" "OK"

    if ($OnWindowLoaded) { $window.Add_ContentRendered({ & $OnWindowLoaded $window $ctrl }) }
    [void]$window.ShowDialog()
}

# ==============================================================================
# SECTION 7: ENTRYPOINT (CLI / ELEVATION / STA LAUNCH)
# ==============================================================================

$script:ReacxState.DryRun = [bool]$DryRun
$script:ReacxState.SkipElevation = [bool]$SkipElevation
$script:ReacxState.SkipRestore = [bool]$SkipRestorePoint
if ($Win7Edition) { $script:ReacxState.Edition = "Win7" }
Initialize-ReacxDirs

if (-not (Invoke-ReacxSelfElevate -ScriptPath $MyInvocation.MyCommand.Path -ForwardParams $PSBoundParameters)) {
    return
}

if (-not $NoGui -and [System.Threading.Thread]::CurrentThread.ApartmentState -ne [System.Threading.ApartmentState]::STA) {
    $psExe = $null; try { $psExe = (Get-Process -Id $PID -ErrorAction SilentlyContinue).Path } catch {}; if (-not $psExe) { $psExe = "powershell.exe" }
    $launchTarget = if ($MyInvocation.MyCommand.Path) { $MyInvocation.MyCommand.Path } else { New-ReacxTempEntryFile }
    $ap = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-STA", "-File", ('"' + $launchTarget + '"'))
    if ($MyInvocation.MyCommand.Path) {
        if ($DryRun) { $ap += "-DryRun" }; if ($SkipElevation) { $ap += "-SkipElevation" }; if ($SkipRestorePoint) { $ap += "-SkipRestorePoint" }; if ($Win7Edition) { $ap += "-Win7Edition" }
        if ($Preset) { $ap += @("-Preset", ('"' + $Preset + '"')) }; if ($Config) { $ap += @("-Config", ('"' + $Config + '"')) }; if ($Revert) { $ap += "-Revert" }
    }
    Start-Process -FilePath $psExe -ArgumentList ($ap -join " ")
    return
}

if ($NoGui -or $Preset -or $Config) {
    $cat = Get-ReacxTweaksCatalog
    $act = if ($Revert) { "Revert" } else { "Apply" }
    if ($Config) {
        $prof = ConvertFrom-ReacxJson (Read-ReacxTextFile $Config)
        if ($prof.tweaks) { Invoke-ReacxBatchTweaks -TweakIds @($prof.tweaks) -Catalog $cat -Action $act -CreateRestorePoint:(-not $SkipRestorePoint) }
    } elseif ($Preset) {
        $ids = Get-ReacxPresetIds -PresetName $Preset
        if ($ids.Count -eq 0) { throw "Unknown preset '$Preset'. Valid: Standard, Minimal, Gaming" }
        Invoke-ReacxBatchTweaks -TweakIds $ids -Catalog $cat -Action $act -CreateRestorePoint:(-not $SkipRestorePoint)
    }
    if ($NoGui) { return }
}

Start-ReacxGui
