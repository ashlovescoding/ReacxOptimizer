<#
.SYNOPSIS
    Reacx PC Optimizer & Gaming Tweaker - Modular Local Entrypoint (Win7 - Win11)
.EXAMPLE
    .\Reacx.ps1
    .\Reacx.ps1 -DryRun -SkipElevation
    .\Reacx.ps1 -NoGui -Preset Gaming -DryRun -SkipElevation
#>
[CmdletBinding()]
param(
    [string]$Preset,
    [string]$Config,
    [switch]$Revert,
    [switch]$NoGui,
    [switch]$DryRun,
    [switch]$SkipElevation,
    [switch]$SkipRestorePoint
)

$ErrorActionPreference = "Stop"
$srcRoot = Split-Path -Parent $MyInvocation.MyCommand.Path

$moduleFiles = @(
    "functions\Core.ps1",
    "functions\SystemInfo.ps1",
    "functions\GamingEngine.ps1",
    "functions\TweakEngine.ps1",
    "functions\TweakCatalog.ps1",
    "functions\AppEngine.ps1",
    "functions\ConfigEngine.ps1",
    "ui\GuiController.ps1"
)
foreach ($rel in $moduleFiles) {
    $full = Join-Path $srcRoot $rel
    if (-not (Test-Path -LiteralPath $full)) {
        throw "Missing Reacx module: $full"
    }
    . $full
}

$script:ReacxState.DryRun = [bool]$DryRun
$script:ReacxState.SkipElevation = [bool]$SkipElevation
$script:ReacxState.SkipRestore = [bool]$SkipRestorePoint
Initialize-ReacxDirectories

if (-not (Invoke-ReacxSelfElevate -ScriptPath $MyInvocation.MyCommand.Path -ForwardParams $PSBoundParameters)) {
    return
}

if (-not $NoGui -and [System.Threading.Thread]::CurrentThread.ApartmentState -ne [System.Threading.ApartmentState]::STA) {
    Write-ReacxLog "WPF requires STA mode. Relaunching PowerShell with -STA..." "INFO"
    $psExe = $null
    try { $psExe = (Get-Process -Id $PID -ErrorAction SilentlyContinue).Path } catch {}
    if (-not $psExe) { $psExe = "powershell.exe" }
    $argParts = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-STA", "-File", ('"' + $MyInvocation.MyCommand.Path + '"'))
    if ($DryRun) { $argParts += "-DryRun" }
    if ($SkipElevation) { $argParts += "-SkipElevation" }
    if ($SkipRestorePoint) { $argParts += "-SkipRestorePoint" }
    if ($Preset) { $argParts += @("-Preset", ('"' + $Preset + '"')) }
    if ($Config) { $argParts += @("-Config", ('"' + $Config + '"')) }
    if ($Revert) { $argParts += "-Revert" }
    Start-Process -FilePath $psExe -ArgumentList ($argParts -join " ")
    return
}

$appsCatalog     = ConvertFrom-ReacxJson -JsonText (Read-ReacxTextFile -Path (Join-Path $srcRoot "config\apps.json"))
$presetsCatalog  = ConvertFrom-ReacxJson -JsonText (Read-ReacxTextFile -Path (Join-Path $srcRoot "config\presets.json"))
$featuresCatalog = ConvertFrom-ReacxJson -JsonText (Read-ReacxTextFile -Path (Join-Path $srcRoot "config\features.json"))
$tweaksCatalog   = Get-ReacxTweakCatalog
$xamlString      = Read-ReacxTextFile -Path (Join-Path $srcRoot "ui\MainWindow.xaml")

if ($NoGui -or $Preset -or $Config) {
    $action = if ($Revert) { "Revert" } else { "Apply" }

    if ($Config) {
        $prof = Import-ReacxProfile -Path $Config
        if ($prof.tweaks -and @($prof.tweaks).Count -gt 0) {
            Invoke-ReacxBatchTweaks -TweakIds @($prof.tweaks) -TweaksCatalog $tweaksCatalog -Action $action -CreateRestorePoint:(-not $SkipRestorePoint) | Out-Null
        }
        if ($prof.apps -and @($prof.apps).Count -gt 0 -and -not $Revert) {
            $selectedApps = @($appsCatalog.apps | Where-Object { $prof.apps -contains $_.id })
            if ($selectedApps.Count -gt 0) {
                Invoke-ReacxWingetPackages -Apps $selectedApps -Action "Install"
            }
        }
    } elseif ($Preset) {
        $p = $presetsCatalog.tweakPresets | Where-Object { $_.id -eq $Preset -or $_.name -eq $Preset } | Select-Object -First 1
        if (-not $p) {
            $avail = ($presetsCatalog.tweakPresets | ForEach-Object { $_.id }) -join ", "
            throw "Unknown preset '$Preset'. Available: $avail"
        }
        Invoke-ReacxBatchTweaks -TweakIds @($p.tweaks) -TweaksCatalog $tweaksCatalog -Action $action -CreateRestorePoint:(-not $SkipRestorePoint) | Out-Null
    }

    if ($NoGui) { return }
}

Start-ReacxGui -XamlString $xamlString -AppsCatalog $appsCatalog -TweaksCatalog $tweaksCatalog -PresetsCatalog $presetsCatalog -FeaturesCatalog $featuresCatalog
