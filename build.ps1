<#
.SYNOPSIS
    Builds standalone Reacx assets:
      - dist\reacx.ps1 & site\public\reacx.ps1 (with embedded Base64 Reacx logos)
      - dist\Reacx.exe & site\public\Reacx.exe (standalone Win32/WPF GUI launcher with Reacx.ico)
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

$rawScript = [System.IO.File]::ReadAllText($mainSrcPath, [System.Text.Encoding]::UTF8)
$rawScript = $rawScript.Replace("__REACX_APP_LOGO_B64__", $appLogoB64)
$rawScript = $rawScript.Replace("__REACX_MARK_LOGO_B64__", $markLogoB64)
$rawScript = ($rawScript -replace "`r?`n", "`r`n")

$distPs1 = Join-Path $distDir "reacx.ps1"
$sitePs1 = Join-Path $sitePublicDir "reacx.ps1"
# Write WITHOUT UTF-8 BOM so irm <url>/reacx.ps1 | iex never fails with Windows-1252 BOM prefix (EF BB BF)
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($distPs1, $rawScript, $utf8NoBom)
[System.IO.File]::WriteAllText($sitePs1, $rawScript, $utf8NoBom)

# Ensure archived v1.0.0 script is also BOM-free for irm | iex compatibility
$v1Ps1 = Join-Path $root "versions\v1.0.0\reacx-v1.0.0.ps1"
if (Test-Path -LiteralPath $v1Ps1) {
    $v1Text = [System.IO.File]::ReadAllText($v1Ps1, [System.Text.Encoding]::UTF8)
    [System.IO.File]::WriteAllText($v1Ps1, $v1Text, $utf8NoBom)
}

# Compile standalone Reacx.exe via .NET Framework csc.exe
$cscCandidates = @(
    "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe",
    "$env:WINDIR\Microsoft.NET\Framework\v4.0.30319\csc.exe"
)
$cscExe = $cscCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $cscExe) {
    throw ".NET Framework 4.x csc.exe was not found; cannot build Reacx.exe."
}

$distExe = Join-Path $distDir "Reacx.exe"
$siteExe = Join-Path $sitePublicDir "Reacx.exe"

$cscArgs = @(
    "/nologo",
    "/target:winexe",
    "/platform:anycpu",
    "/optimize+",
    "/out:$distExe",
    "/win32icon:$icoPath",
    "/resource:$distPs1,Reacx.reacx.ps1",
    "$launcherCs"
)
$cscOut = & $cscExe @cscArgs 2>&1
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $distExe)) {
    throw "csc.exe failed building Reacx.exe (exit $LASTEXITCODE):`n$($cscOut -join "`n")"
}

Copy-Item -LiteralPath $distExe -Destination $siteExe -Force

# Also build optional .NET 3.5 EXE for stock Windows 7 setups without .NET 4.x installed
$csc35Exe = @(
    "$env:WINDIR\Microsoft.NET\Framework64\v3.5\csc.exe",
    "$env:WINDIR\Microsoft.NET\Framework\v3.5\csc.exe"
) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
$win7Exe = Join-Path $distDir "Reacx-Win7-Net35.exe"
if ($csc35Exe) {
    $csc35Args = @(
        "/nologo", "/target:winexe", "/platform:anycpu", "/optimize+",
        "/out:$win7Exe", "/win32icon:$icoPath", "/resource:$distPs1,Reacx.reacx.ps1", "$launcherCs"
    )
    & $csc35Exe @csc35Args 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $win7Exe)) {
        Copy-Item -LiteralPath $win7Exe -Destination (Join-Path $sitePublicDir "Reacx-Win7-Net35.exe") -Force
    }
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
Copy-Item -LiteralPath $distPs1 -Destination (Join-Path $v2Dir "reacx-v2.0.0.ps1") -Force
Copy-Item -LiteralPath $distExe -Destination (Join-Path $v2Dir "Reacx-v2.0.0.exe") -Force
if (Test-Path -LiteralPath $win7Exe) {
    Copy-Item -LiteralPath $win7Exe -Destination (Join-Path $v2Dir "Reacx-v2.0.0-Win7-Net35.exe") -Force
}

$siteVersionsRoot = Join-Path $sitePublicDir "versions"
foreach ($verDir in (Get-ChildItem -LiteralPath $versionsRoot -Directory -ErrorAction SilentlyContinue)) {
    $dstVer = Join-Path $siteVersionsRoot $verDir.Name
    if (-not (Test-Path -LiteralPath $dstVer)) { New-Item -ItemType Directory -Path $dstVer -Force | Out-Null }
    foreach ($vf in (Get-ChildItem -LiteralPath $verDir.FullName -File)) {
        Copy-Item -LiteralPath $vf.FullName -Destination (Join-Path $dstVer $vf.Name) -Force
    }
}

$ps1Hash = (Get-FileHash -LiteralPath $distPs1 -Algorithm SHA256).Hash
$exeHash = (Get-FileHash -LiteralPath $distExe -Algorithm SHA256).Hash
$hashPath = Join-Path $distDir "reacx.sha256"
$hashBody = "$ps1Hash  reacx.ps1`r`n$exeHash  Reacx.exe`r`n"
[System.IO.File]::WriteAllText($hashPath, $hashBody, (New-Object System.Text.UTF8Encoding($false)))

Write-Host "Built Reacx standalone script & Windows executable:" -ForegroundColor Green
Write-Host "  - $distPs1 ($ps1Hash)"
Write-Host "  - $distExe ($exeHash)"
Write-Host "  - Synced to $sitePublicDir"
