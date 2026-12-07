<#
.SYNOPSIS
    Builds standalone Reacx assets for both Standard (Win8-11) and Windows 7 Editions:
      - dist\reacx.ps1 & site\public\reacx.ps1 (Standard Win8-11 edition, no Win7 tweaks)
      - dist\reacx-win7.ps1 & site\public\reacx-win7.ps1 (Windows 7 Edition: Win7 tweaks + Chocolatey-only Drivers & Apps)
      - dist\Reacx.exe, dist\Reacx-Win7.exe, dist\Reacx-Win7-Net35.exe
      - dist\reacx.sha256
#>
[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
$root          = Split-Path -Parent $MyInvocation.MyCommand.Path
$srcRoot       = Join-Path $root "src"
$assetsRoot    = Join-Path $root "assets"
$distDir       = Join-Path $root "dist"
$sitePublicDir = Join-Path $root "site\public"

foreach ($d in @($distDir, $sitePublicDir)) {
    if (-not (Test-Path -LiteralPath $d)) {
        New-Item -ItemType Directory -Path $d -Force | Out-Null
    }
}

$mainSrcPath  = Join-Path $srcRoot "ReacxMain.ps1"
$launcherCs   = Join-Path $srcRoot "ReacxLauncher.cs"
$appLogoPng   = Join-Path $assetsRoot "reacx-logo-256.png"
$markLogoPng  = Join-Path $assetsRoot "reacx-mark-96.png"
$icoPath      = Join-Path $assetsRoot "reacx.ico"

foreach ($req in @($mainSrcPath, $launcherCs, $appLogoPng, $markLogoPng, $icoPath)) {
    if (-not (Test-Path -LiteralPath $req)) {
        throw "Required build asset missing: $req"
    }
}

$appLogoB64  = [System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($appLogoPng))
$markLogoB64 = [System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($markLogoPng))

$baseScript = [System.IO.File]::ReadAllText($mainSrcPath, [System.Text.Encoding]::UTF8)
$baseScript = $baseScript.Replace("__REACX_APP_LOGO_B64__", $appLogoB64)
$baseScript = $baseScript.Replace("__REACX_MARK_LOGO_B64__", $markLogoB64)
$baseScript = ($baseScript -replace "`r?`n", "`r`n")

$stdScript  = $baseScript.Replace("__REACX_EDITION__", "Standard")
$win7Script = $baseScript.Replace("__REACX_EDITION__", "Win7")

$distPs1     = Join-Path $distDir "reacx.ps1"
$sitePs1     = Join-Path $sitePublicDir "reacx.ps1"
$distWin7Ps1 = Join-Path $distDir "reacx-win7.ps1"
$siteWin7Ps1 = Join-Path $sitePublicDir "reacx-win7.ps1"

# Write WITHOUT UTF-8 BOM so irm <url>/reacx*.ps1 | iex never fails with Windows-1252 BOM prefix (EF BB BF)
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($distPs1, $stdScript, $utf8NoBom)
[System.IO.File]::WriteAllText($sitePs1, $stdScript, $utf8NoBom)
[System.IO.File]::WriteAllText($distWin7Ps1, $win7Script, $utf8NoBom)
[System.IO.File]::WriteAllText($siteWin7Ps1, $win7Script, $utf8NoBom)

# Ensure archived v1.0.0 script is also BOM-free for irm | iex compatibility
$v1Ps1 = Join-Path $root "versions\v1.0.0\reacx-v1.0.0.ps1"
if (Test-Path -LiteralPath $v1Ps1) {
    $v1Text = [System.IO.File]::ReadAllText($v1Ps1, [System.Text.Encoding]::UTF8)
    [System.IO.File]::WriteAllText($v1Ps1, $v1Text, $utf8NoBom)
}

# Compile standalone EXEs via .NET Framework csc.exe
$cscCandidates = @(
    "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe",
    "$env:WINDIR\Microsoft.NET\Framework\v4.0.30319\csc.exe"
)
$cscExe = $cscCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $cscExe) {
    throw ".NET Framework 4.x csc.exe was not found; cannot build Reacx.exe."
}

$csc35Exe = @(
    "$env:WINDIR\Microsoft.NET\Framework64\v3.5\csc.exe",
    "$env:WINDIR\Microsoft.NET\Framework\v3.5\csc.exe"
) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1

function Build-ReacxExe {
    param([string]$Compiler, [string]$OutPath, [string]$PayloadPs1)
    $cArgs = @(
        "/nologo",
        "/target:winexe",
        "/platform:anycpu",
        "/optimize+",
        "/out:$OutPath",
        "/win32icon:$icoPath",
        "/resource:$PayloadPs1,Reacx.reacx.ps1",
        "$launcherCs"
    )
    $out = & $Compiler @cArgs 2>&1
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $OutPath)) {
        throw "csc.exe failed building $OutPath (exit $LASTEXITCODE):`n$($out -join "`n")"
    }
}

$distExe        = Join-Path $distDir "Reacx.exe"
$siteExe        = Join-Path $sitePublicDir "Reacx.exe"
$distWin7Exe    = Join-Path $distDir "Reacx-Win7.exe"
$siteWin7Exe    = Join-Path $sitePublicDir "Reacx-Win7.exe"
$distWin735Exe  = Join-Path $distDir "Reacx-Win7-Net35.exe"
$siteWin735Exe  = Join-Path $sitePublicDir "Reacx-Win7-Net35.exe"

Build-ReacxExe -Compiler $cscExe -OutPath $distExe -PayloadPs1 $distPs1
Copy-Item -LiteralPath $distExe -Destination $siteExe -Force

Build-ReacxExe -Compiler $cscExe -OutPath $distWin7Exe -PayloadPs1 $distWin7Ps1
Copy-Item -LiteralPath $distWin7Exe -Destination $siteWin7Exe -Force

if ($csc35Exe) {
    Build-ReacxExe -Compiler $csc35Exe -OutPath $distWin735Exe -PayloadPs1 $distWin7Ps1
    Copy-Item -LiteralPath $distWin735Exe -Destination $siteWin735Exe -Force
}

foreach ($assetCopy in @("reacx-logo.png", "reacx-mark.png", "reacx.ico")) {
    $srcA = Join-Path $assetsRoot $assetCopy
    if (Test-Path -LiteralPath $srcA) {
        Copy-Item -LiteralPath $srcA -Destination (Join-Path $sitePublicDir $assetCopy) -Force
    }
}

# Sync versioned archive (v2.0.0 latest + preserved historical versions) into versions/ and site/public/versions/
$versionsRoot = Join-Path $root "versions"
$v2Dir = Join-Path $versionsRoot "v2.0.0"
if (-not (Test-Path -LiteralPath $v2Dir)) { New-Item -ItemType Directory -Path $v2Dir -Force | Out-Null }
Copy-Item -LiteralPath $distPs1     -Destination (Join-Path $v2Dir "reacx-v2.0.0.ps1") -Force
Copy-Item -LiteralPath $distWin7Ps1 -Destination (Join-Path $v2Dir "reacx-v2.0.0-win7.ps1") -Force
Copy-Item -LiteralPath $distExe     -Destination (Join-Path $v2Dir "Reacx-v2.0.0.exe") -Force
Copy-Item -LiteralPath $distWin7Exe -Destination (Join-Path $v2Dir "Reacx-v2.0.0-Win7.exe") -Force
if (Test-Path -LiteralPath $distWin735Exe) {
    Copy-Item -LiteralPath $distWin735Exe -Destination (Join-Path $v2Dir "Reacx-v2.0.0-Win7-Net35.exe") -Force
}

$siteVersionsRoot = Join-Path $sitePublicDir "versions"
foreach ($verDir in (Get-ChildItem -LiteralPath $versionsRoot -Directory -ErrorAction SilentlyContinue)) {
    $dstVer = Join-Path $siteVersionsRoot $verDir.Name
    if (-not (Test-Path -LiteralPath $dstVer)) { New-Item -ItemType Directory -Path $dstVer -Force | Out-Null }
    foreach ($vf in (Get-ChildItem -LiteralPath $verDir.FullName -File)) {
        Copy-Item -LiteralPath $vf.FullName -Destination (Join-Path $dstVer $vf.Name) -Force
    }
}

$ps1Hash     = (Get-FileHash -LiteralPath $distPs1 -Algorithm SHA256).Hash
$w7Ps1Hash   = (Get-FileHash -LiteralPath $distWin7Ps1 -Algorithm SHA256).Hash
$exeHash     = (Get-FileHash -LiteralPath $distExe -Algorithm SHA256).Hash
$w7ExeHash   = (Get-FileHash -LiteralPath $distWin7Exe -Algorithm SHA256).Hash
$hashLines = @(
    "$ps1Hash  reacx.ps1",
    "$w7Ps1Hash  reacx-win7.ps1",
    "$exeHash  Reacx.exe",
    "$w7ExeHash  Reacx-Win7.exe"
)
if (Test-Path -LiteralPath $distWin735Exe) {
    $w735Hash = (Get-FileHash -LiteralPath $distWin735Exe -Algorithm SHA256).Hash
    $hashLines += "$w735Hash  Reacx-Win7-Net35.exe"
}
$hashPath = Join-Path $distDir "reacx.sha256"
[System.IO.File]::WriteAllText($hashPath, (($hashLines -join "`r`n") + "`r`n"), $utf8NoBom)

Write-Host "Built Reacx Standard (Win8-11) & Windows 7 Edition assets:" -ForegroundColor Green
Write-Host "  - $distPs1 ($ps1Hash)"
Write-Host "  - $distWin7Ps1 ($w7Ps1Hash)"
Write-Host "  - $distExe ($exeHash)"
Write-Host "  - $distWin7Exe ($w7ExeHash)"
Write-Host "  - Synced to $sitePublicDir"
