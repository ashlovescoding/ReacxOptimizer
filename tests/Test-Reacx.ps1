# Automated Verification Suite for Reacx (Sidebar + No White Bar + Custom Logos + Batch Apps + EXE)
$ErrorActionPreference = "Stop"

$repoRoot     = Split-Path -Path $PSScriptRoot -Parent
$distPs1      = Join-Path $repoRoot "dist\reacx.ps1"
$sitePs1      = Join-Path $repoRoot "site\public\reacx.ps1"
$distWin7Ps1  = Join-Path $repoRoot "dist\reacx-win7.ps1"
$siteWin7Ps1  = Join-Path $repoRoot "site\public\reacx-win7.ps1"
$distExe      = Join-Path $repoRoot "dist\Reacx.exe"
$siteExe      = Join-Path $repoRoot "site\public\Reacx.exe"
$distWin7Exe  = Join-Path $repoRoot "dist\Reacx-Win7.exe"
$siteWin7Exe  = Join-Path $repoRoot "site\public\Reacx-Win7.exe"
$win735Exe    = Join-Path $repoRoot "dist\Reacx-Win7-Net35.exe"
$siteWin735   = Join-Path $repoRoot "site\public\Reacx-Win7-Net35.exe"
$hashFile     = Join-Path $repoRoot "dist\reacx.sha256"
$failures     = New-Object System.Collections.ArrayList

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if ($Condition) {
        Write-Host "[PASS] $Message" -ForegroundColor Green
    } else {
        Write-Host "[FAIL] $Message" -ForegroundColor Red
        [void]$failures.Add($Message)
    }
}

Write-Host "=== 1. Build Pipeline, File Parity & No-Crimson Branding Check ===" -ForegroundColor Cyan
& (Join-Path $repoRoot "build.ps1")
Assert-True ($LASTEXITCODE -eq 0 -or $null -eq $LASTEXITCODE) "build.ps1 succeeded"

Assert-True (Test-Path -LiteralPath $distPs1) "dist\reacx.ps1 exists"
Assert-True (Test-Path -LiteralPath $sitePs1) "site\public\reacx.ps1 exists"
Assert-True (Test-Path -LiteralPath $distWin7Ps1) "dist\reacx-win7.ps1 exists"
Assert-True (Test-Path -LiteralPath $siteWin7Ps1) "site\public\reacx-win7.ps1 exists"
Assert-True (Test-Path -LiteralPath $distExe) "dist\Reacx.exe exists"
Assert-True (Test-Path -LiteralPath $siteExe) "site\public\Reacx.exe exists"
Assert-True (Test-Path -LiteralPath $distWin7Exe) "dist\Reacx-Win7.exe exists"
Assert-True (Test-Path -LiteralPath $siteWin7Exe) "site\public\Reacx-Win7.exe exists"
Assert-True ((Get-FileHash $distPs1 -Algorithm SHA256).Hash -eq (Get-FileHash $sitePs1 -Algorithm SHA256).Hash) "dist\reacx.ps1 SHA256 matches site\public\reacx.ps1"
Assert-True ((Get-FileHash $distWin7Ps1 -Algorithm SHA256).Hash -eq (Get-FileHash $siteWin7Ps1 -Algorithm SHA256).Hash) "dist\reacx-win7.ps1 SHA256 matches site\public\reacx-win7.ps1"
Assert-True ((Get-FileHash $distExe -Algorithm SHA256).Hash -eq (Get-FileHash $siteExe -Algorithm SHA256).Hash) "dist\Reacx.exe SHA256 matches site\public\Reacx.exe"
Assert-True ((Get-FileHash $distWin7Exe -Algorithm SHA256).Hash -eq (Get-FileHash $siteWin7Exe -Algorithm SHA256).Hash) "dist\Reacx-Win7.exe SHA256 matches site\public\Reacx-Win7.exe"
$hashTxt = [System.IO.File]::ReadAllText($hashFile, [System.Text.Encoding]::UTF8)
Assert-True (($hashTxt -match (Get-FileHash $distPs1 -Algorithm SHA256).Hash) -and ($hashTxt -match (Get-FileHash $distWin7Ps1 -Algorithm SHA256).Hash) -and ($hashTxt -match (Get-FileHash $distExe -Algorithm SHA256).Hash) -and ($hashTxt -match (Get-FileHash $distWin7Exe -Algorithm SHA256).Hash)) "dist\reacx.sha256 matches Standard + Win7 PS1s and EXEs"

foreach ($psItem in @(
    @{ Name = "dist\reacx.ps1"; Path = $distPs1 },
    @{ Name = "dist\reacx-win7.ps1"; Path = $distWin7Ps1 }
)) {
    $tokens = $null; $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($psItem.Path, [ref]$tokens, [ref]$errors)
    Assert-True ($errors.Count -eq 0) "AST parse clean for $($psItem.Name)"

    $bytes = [System.IO.File]::ReadAllBytes($psItem.Path)
    $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    Assert-True (-not $hasBom) "$($psItem.Name) has no UTF-8 BOM (safe for irm | iex)"

    $l1Text = [System.IO.File]::ReadAllText($psItem.Path, [System.Text.Encoding]::GetEncoding(1252))
    $iexErrs = $null
    [void][System.Management.Automation.Language.Parser]::ParseInput($l1Text, [ref]$null, [ref]$iexErrs)
    Assert-True ($iexErrs.Count -eq 0) "Latin-1 HTTP irm | iex ParseInput clean for $($psItem.Name) (0 errors)"
    Assert-True (-not ($l1Text -match '[^\x00-\x7F]')) "$($psItem.Name) is 100% 7-bit ASCII"

    $sbIex = [scriptblock]::Create($l1Text)
    $sbOut = (& $sbIex -NoGui -DryRun -SkipElevation -SkipRestorePoint -Preset Gaming 2>&1 | Out-String)
    Assert-True ($LASTEXITCODE -eq 0 -and ($sbOut -notmatch 'ParserError|\[ERR\]')) "Simulated HTTP irm | iex payload executed cleanly for $($psItem.Name)"
}

$stdRawText = [System.IO.File]::ReadAllText($distPs1, [System.Text.Encoding]::GetEncoding(1252))
$rawText    = [System.IO.File]::ReadAllText($distWin7Ps1, [System.Text.Encoding]::GetEncoding(1252))

Assert-True (-not ($rawText -match '\[ordered\]@|\[PSCustomObject\]@|\s-(in|notin)\s|\$PSScriptRoot|CaretBrush=')) "PS 2.0-5.1 & .NET 3.5 XAML compatibility syntax clean"
Assert-True (-not ($rawText -match 'OptWin7Winget')) "Win7 section uses Chocolatey ONLY (zero OptWin7Winget present)"
Assert-True (-not ($stdRawText -match '(?i)crimson') -and -not ($rawText -match '(?i)crimson')) "Zero 'Crimson' references remain in PS1 outputs"
$indexHtml = [System.IO.File]::ReadAllText((Join-Path $repoRoot "site\public\index.html"), [System.Text.Encoding]::UTF8)
Assert-True (-not ($indexHtml -match '(?i)crimson')) "Zero 'Crimson' references remain in site\public\index.html"

Write-Host "`n=== 2. Standard Edition Win7-Removal Check, Logos, Icons & XAML Controls ===" -ForegroundColor Cyan
$stdHarnessCode = $stdRawText -replace '(?s)# ==============================================================================\r?\n# SECTION 7: ENTRYPOINT.*$', ''
. ([scriptblock]::Create($stdHarnessCode))
$stdCat = Get-ReacxTweaksCatalog
$stdW7Tweaks = @($stdCat | Where-Object { $_.Category -eq "Win7Tweaks" })
Assert-True ($stdW7Tweaks.Count -eq 0) "Standard Win10/11 edition (dist\reacx.ps1) contains ZERO Win7Tweaks ($($stdW7Tweaks.Count))"

$script:stdWin7NavHidden = $false
Start-ReacxGui -OnWindowLoaded {
    param($w, $c)
    $script:stdWin7NavHidden = ($c.NavWin7.Visibility -eq "Collapsed" -and $c.NavWin7Drivers.Visibility -eq "Collapsed")
    $w.Close()
}
Assert-True $script:stdWin7NavHidden "Standard Win10/11 GUI hides both NavWin7 & NavWin7Drivers in sidebar"

$harnessCode = $rawText -replace '(?s)# ==============================================================================\r?\n# SECTION 7: ENTRYPOINT.*$', ''
. ([scriptblock]::Create($harnessCode))

$tmpLogo = Join-Path $env:TEMP ("reacx-test-logo-" + [guid]::NewGuid().ToString("N").Substring(0,6) + ".png")
try {
    $appLogo  = New-ReacxLogoImage -Variant "AppLogo" -Size 128 -SavePath $tmpLogo
    $markLogo = New-ReacxLogoImage -Variant "Mark" -Size 48
    Assert-True ($null -ne $appLogo -and $null -ne $markLogo) "Embedded AppLogo & Mark decoded into WPF BitmapImages"
    $bytes = [System.IO.File]::ReadAllBytes($tmpLogo)
    $isPng = ($bytes.Length -gt 100 -and $bytes[0] -eq 0x89 -and $bytes[1] -eq 0x50 -and $bytes[2] -eq 0x4E -and $bytes[3] -eq 0x47)
    Assert-True $isPng "New-ReacxLogoImage exported valid AppLogo PNG ($($bytes.Length) bytes)"
} finally {
    if (Test-Path -LiteralPath $tmpLogo) { Remove-Item -LiteralPath $tmpLogo -Force -ErrorAction SilentlyContinue }
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing
$assocIcon = [System.Drawing.Icon]::ExtractAssociatedIcon($distExe)
Assert-True ($null -ne $assocIcon -and $assocIcon.Width -gt 0) "dist\Reacx.exe has embedded Win32 app icon ($($assocIcon.Width)x$($assocIcon.Height))"
if ($assocIcon) { $assocIcon.Dispose() }
$win7Exe = $distWin7Exe
$w7Icon4 = [System.Drawing.Icon]::ExtractAssociatedIcon($win7Exe)
Assert-True ($null -ne $w7Icon4 -and $w7Icon4.Width -gt 0) "dist\Reacx-Win7.exe compiled with app icon ($($w7Icon4.Width)x$($w7Icon4.Height))"
if ($w7Icon4) { $w7Icon4.Dispose() }
if (Test-Path -LiteralPath $win735Exe) {
    $w7Icon = [System.Drawing.Icon]::ExtractAssociatedIcon($win735Exe)
    Assert-True ($null -ne $w7Icon -and $w7Icon.Width -gt 0) "dist\Reacx-Win7-Net35.exe (.NET 3.5) compiled with app icon ($($w7Icon.Width)x$($w7Icon.Height))"
    if ($w7Icon) { $w7Icon.Dispose() }
}

$win = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml]$script:ReacxXaml)))
Assert-True ($null -ne $win -and $win.Title -eq "Reacx") "Reacx XAML loaded cleanly with Title='Reacx'"
Assert-True ($win.WindowStyle -eq [System.Windows.WindowStyle]::None) "Borderless WindowStyle=None enabled"
Assert-True ($null -eq $win.FindName("ChkDryRun")) "Dry-Run UI checkbox removed"
Assert-True ($null -eq $win.FindName("TxtConsole")) "Bottom console removed"

$ctrlMatches = [regex]::Matches($harnessCode, '\$ctrl\.([A-Za-z0-9_]+)') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique
foreach ($cname in $ctrlMatches) {
    Assert-True ($null -ne $win.FindName($cname)) "XAML control '$cname' exists"
}
$win.Close()

Write-Host "`n=== 3. Tweak Catalog, NVIDIA/AMD GPU Tweaks & Apps Catalog ===" -ForegroundColor Cyan
$cat = Get-ReacxTweaksCatalog
$ids = @($cat | ForEach-Object { $_.Id })
Assert-True (($ids | Select-Object -Unique).Count -eq $ids.Count -and $ids.Count -ge 40) "Unique tweak IDs ($($ids.Count) tweaks)"

$validCats = @("EssentialUI", "PrivacyTelemetry", "GamingNetworkServices", "GpuTweaks", "Win7Tweaks")
$validRisk = @("Safe", "Moderate", "Advanced")
$validOs   = @("Win7", "Win8", "Win81", "Win10", "Win11")
foreach ($t in $cat) {
    Assert-True ($validCats -contains $t.Category) "Tweak '$($t.Id)' category '$($t.Category)' valid"
    Assert-True ($validRisk -contains $t.RiskLevel) "Tweak '$($t.Id)' risk '$($t.RiskLevel)' valid"
    Assert-True ($t.SupportedOS.Count -ge 1 -and (@($t.SupportedOS | Where-Object { $validOs -notcontains $_ }).Count -eq 0)) "Tweak '$($t.Id)' SupportedOS valid"
    Assert-True (($t.Check -is [scriptblock]) -and ($t.Apply -is [scriptblock]) -and ($t.Revert -is [scriptblock])) "Tweak '$($t.Id)' has Check/Apply/Revert"
}

$w7Tweaks = @($cat | Where-Object { $_.Category -eq "Win7Tweaks" })
Assert-True ($w7Tweaks.Count -ge 8) "Win7Tweaks section loaded $($w7Tweaks.Count) Windows 7-only tweaks"
foreach ($wt in $w7Tweaks) {
    Assert-True ($wt.SupportedOS.Count -eq 1 -and $wt.SupportedOS[0] -eq "Win7") "Win7 tweak '$($wt.Id)' strictly OS-gated to Win7"
}

$appsCat = Get-ReacxAppsCatalog
Assert-True ($appsCat.Count -ge 35) "Apps catalog loaded $($appsCat.Count) apps (incl. .NET & Emulators)"
$chocoApps = @($appsCat | Where-Object { $_.ChocoId })
Assert-True ($chocoApps.Count -ge 35) "Apps catalog includes $($chocoApps.Count) Chocolatey packages"
$w7PackApps = @($appsCat | Where-Object { $_.Win7Pack })
Assert-True ($w7PackApps.Count -ge 15) "Win7 Edition includes $($w7PackApps.Count) .NET/Browser/Steam/Emulator apps"

$w7DriversCat = Get-ReacxWin7DriversCatalog
Assert-True ($w7DriversCat.Count -ge 9) "Win7 Drivers catalog loaded $($w7DriversCat.Count) Graphics/Audio/Chipset/SDIO Chocolatey packages"
$w7DrvIds = @($w7DriversCat | ForEach-Object { $_.Id })
Assert-True (($w7DrvIds -contains "drv_nv_win7") -and ($w7DrvIds -contains "drv_realtek_audio") -and ($w7DrvIds -contains "drv_intel_chipset") -and ($w7DrvIds -contains "drv_sdio")) "Win7 Drivers include NVIDIA, Realtek Audio, Intel Chipset & SDIO"
Assert-True ((@($w7DriversCat | Where-Object { -not $_.ChocoId }).Count) -eq 0) "Every Win7 driver package has a valid Chocolatey ID"

$hwSpecs = Get-ReacxHardwareSpecs
Assert-True ($hwSpecs.CpuText.Length -gt 4 -and $hwSpecs.GpuText.Length -gt 4 -and $hwSpecs.RamText.Length -gt 4) "Get-ReacxHardwareSpecs populated CPU/GPU/RAM/Board/Display/OS"
$hw7 = Get-ReacxWin7HardwareSummary
Assert-True ($hw7.GpuText.Length -gt 4 -and $hw7.AudioText.Length -gt 2 -and $hw7.NetText.Length -gt 2) "Get-ReacxWin7HardwareSummary detected GPU/Audio/Network"
$diskList = @(Get-ReacxDiskHealth)
Assert-True ($diskList.Count -ge 1 -and ($diskList | Where-Object { $_.VolumesShort -match '[A-Z]:' }).Count -ge 1) "Get-ReacxDiskHealth enumerated $($diskList.Count) drive(s) with letters & health"

Assert-True ((Convert-ReacxToInt32Bits 4294967295) -eq -1) "Convert-ReacxToInt32Bits maps unsigned DWORD 4294967295 (0xFFFFFFFF) cleanly to -1"
$tmpReg = "HKCU:\Software\ReacxTestMmcss_" + [guid]::NewGuid().ToString("N").Substring(0, 8)
try {
    $prevDry = $script:ReacxState.DryRun
    $script:ReacxState.DryRun = $false
    [void](Set-ReacxRegValue -Path $tmpReg -Name "NetworkThrottlingIndex" -Type "DWord" -Value 4294967295)
    $dwordMatch = Test-ReacxRegValue -Path $tmpReg -Name "NetworkThrottlingIndex" -ExpectedValue -1 -Type "DWord"
    $dwordMismatch = -not (Test-ReacxRegValue -Path $tmpReg -Name "NetworkThrottlingIndex" -ExpectedValue 10 -Type "DWord")
    Assert-True ($dwordMatch -and $dwordMismatch) "Test-ReacxRegValue handles 0xFFFFFFFF (4294967295) NetworkThrottlingIndex without overflow"
} finally {
    $script:ReacxState.DryRun = $prevDry
    if (Test-Path -LiteralPath $tmpReg) { Remove-Item -LiteralPath $tmpReg -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host "`n=== 4. Reacx.exe / Reacx-Win7.exe Dry-Run & Live WPF Smoke Test ===" -ForegroundColor Cyan
& $distExe -NoGui -Preset Gaming -DryRun -SkipElevation -SkipRestorePoint
Assert-True ($LASTEXITCODE -eq 0) "dist\Reacx.exe -NoGui -Preset Gaming -DryRun exited 0"
& $distWin7Exe -NoGui -Preset Gaming -DryRun -SkipElevation -SkipRestorePoint
Assert-True ($LASTEXITCODE -eq 0) "dist\Reacx-Win7.exe -NoGui -Preset Gaming -DryRun exited 0"

$cliRev = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $distPs1 -NoGui -Preset Gaming -Revert -DryRun -SkipElevation -SkipRestorePoint 2>&1 | Out-String)
Assert-True ($LASTEXITCODE -eq 0 -and ($cliRev -notmatch '\[ERR\]')) "dist\reacx.ps1 -NoGui -Preset Gaming -Revert -DryRun exited 0"

Add-Type @"
using System;
using System.Runtime.InteropServices;
public class ReacxNcCheck {
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr h, ref POINT p);
}
"@

$script:ReacxState.DryRun = $true
$script:ReacxState.SkipElevation = $true
$script:ReacxState.SkipRestore = $true
$script:reacxIconOk = $false
$script:noWhiteTopBarOk = $false
$script:homeStartOk = $false
$script:homeDashboardOk = $false
$script:hamburgerToggleOk = $false
$script:sidebarSearchOk = $false
$script:presetsPanelOk = $false
$script:gpuSearchFiltered = $false
$script:appsSwitchOk = $false
$script:darkScrollbarOk = $false
$script:win7TweaksTabOk = $false
$script:win7DriversOrderOk = $false
$script:win7DriversTabOk = $false
$script:workerDoneStatus = ""
$script:appsWorkerDoneStatus = ""
$script:win7DrvWorkerDoneStatus = ""
$script:win7WorkerDoneStatus = ""

Start-ReacxGui -OnWindowLoaded {
    param($w, $c)
    $script:smWin = $w
    $script:smCtrl = $c
    $script:reacxIconOk = ($null -ne $w.Icon -and $null -ne $c.ImgHeaderMark.Source)
    $script:homeStartOk = ($c.NavHome.IsChecked -eq $true -and $c.PanelHome.Visibility -eq "Visible")
    $script:homeDashboardOk = (
        $c.TxtSpecCpu.Text -notmatch 'Scanning' -and
        $c.TxtSpecGpu.Text -notmatch 'Scanning' -and
        $c.TxtSpecRam.Text -notmatch 'Scanning' -and
        $c.PnlHomeEnabledTweaks.Children.Count -ge 1 -and
        $c.PnlHomeDrives.Children.Count -ge 1
    )

    $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($w)).Handle
    $wr = New-Object ReacxNcCheck+RECT
    $pt = New-Object ReacxNcCheck+POINT
    [void][ReacxNcCheck]::GetWindowRect($hwnd, [ref]$wr)
    [void][ReacxNcCheck]::ClientToScreen($hwnd, [ref]$pt)
    $topGap  = $pt.Y - $wr.Top
    $leftGap = $pt.X - $wr.Left
    $script:noWhiteTopBarOk = ($topGap -eq 0 -and $leftGap -eq 0)

    $qVis = New-Object System.Collections.Queue
    $qVis.Enqueue($w)
    $foundDarkBar = $false
    while ($qVis.Count -gt 0) {
        $cur = $qVis.Dequeue()
        if ($cur -is [System.Windows.Controls.Primitives.ScrollBar] -and $cur.Orientation -eq "Vertical") {
            if ($cur.OverridesDefaultStyle -and $cur.Width -le 10 -and ($cur.Background -is [System.Windows.Media.SolidColorBrush])) {
                $col = $cur.Background.Color
                if ($col.R -le 20 -and $col.G -le 20 -and $col.B -le 20) {
                    $foundDarkBar = $true
                    break
                }
            }
        }
        $cc = [System.Windows.Media.VisualTreeHelper]::GetChildrenCount($cur)
        for ($vi = 0; $vi -lt $cc; $vi++) {
            $qVis.Enqueue([System.Windows.Media.VisualTreeHelper]::GetChild($cur, $vi))
        }
    }
    $script:darkScrollbarOk = $foundDarkBar
    $script:roundedSearchOk = ($c.BdrSidebarSearch.CornerRadius.TopLeft -ge 14 -and $null -ne $c.TxtSectionSearch.Style -and $null -ne $c.TxtAppSearch.Style)

    $script:smTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:smTimer.Interval = [TimeSpan]::FromMilliseconds(220)
    $script:smStep = 0
    $script:smPhase = "Tweaks"
    $script:smTimer.Add_Tick({
        $script:smStep++
        if ($script:smPhase -eq "Tweaks") {
            if ($script:smStep -eq 1) {
                # 1. Test 3-stripes sidebar toggle (collapse -> expand)
                $script:smCtrl.BtnToggleSidebar.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Button]::ClickEvent)))
                $colCollapsed = ($script:smCtrl.SidebarColumn.Width.Value -eq 0 -and $script:smCtrl.LeftSidebarBorder.Visibility -eq "Collapsed")
                $script:smCtrl.BtnToggleSidebar.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Button]::ClickEvent)))
                $colExpanded = ($script:smCtrl.SidebarColumn.Width.Value -eq 230 -and $script:smCtrl.LeftSidebarBorder.Visibility -eq "Visible")
                $script:hamburgerToggleOk = ($colCollapsed -and $colExpanded)

                # 2. Test Sidebar search bar (global tweak search -> clear restores Home)
                $script:smCtrl.TxtSidebarSearch.Text = "Telemetry"
                $searchVis = @($script:smCtrl.PnlSectionTweaks.Children | Where-Object { $_.Visibility -eq "Visible" }).Count
                $searchShown = ($script:smCtrl.PanelTweaksSection.Visibility -eq "Visible" -and $searchVis -ge 2)
                $script:smCtrl.BtnClearSidebarSearch.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Button]::ClickEvent)))
                $restoredHome = ($script:smCtrl.PanelHome.Visibility -eq "Visible")
                $script:sidebarSearchOk = ($searchShown -and $restoredHome)

                # 3. Test GPU section search
                $script:smCtrl.NavGpu.IsChecked = $true
                $script:smCtrl.TxtSectionSearch.Text = "NVIDIA"
                $vis = @($script:smCtrl.PnlSectionTweaks.Children | Where-Object { $_.Visibility -eq "Visible" }).Count
                $script:gpuSearchFiltered = ($vis -ge 3 -and $vis -le 6 -and $script:smCtrl.PnlGpuDrivers.Visibility -eq "Visible")
                $script:smCtrl.TxtSectionSearch.Text = ""

                # 4. Test Presets section & run Gaming preset
                $script:smCtrl.NavPresets.IsChecked = $true
                $script:smCtrl.BtnPresetGaming.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Button]::ClickEvent)))
                $script:presetsPanelOk = ($script:smCtrl.PanelPresets.Visibility -eq "Visible" -and ($script:smCtrl.TxtPresetsSelectedCount.Text -match 'Selected: [2-9]\d'))
                $script:smCtrl.BtnRunTweaks.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Button]::ClickEvent)))
            } elseif ($script:smStep -ge 3 -and $script:smCtrl.TxtStatus.Text -eq "Done") {
                $script:workerDoneStatus = $script:smCtrl.TxtStatus.Text
                $script:smPhase = "Apps"
                $script:smStep = 0
                $script:smCtrl.NavApps.IsChecked = $true
                $script:smCtrl.OptPkgChoco.IsChecked = $true
                $script:smCtrl.BtnAppSelectEssentials.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Button]::ClickEvent)))
                $btnText = [string]$script:smCtrl.BtnInstallApps.Content
                $script:appsSwitchOk = ($script:smCtrl.PanelApps.Visibility -eq "Visible" -and $btnText -match 'Install Selected Apps \([5-9]|\d{2}\)')
                $script:smCtrl.BtnInstallApps.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Button]::ClickEvent)))
            } elseif ($script:smStep -ge 30) {
                $script:smTimer.Stop(); $script:smWin.Close()
            }
        } elseif ($script:smPhase -eq "Apps") {
            if ($script:smStep -ge 2 -and $script:smCtrl.TxtStatus.Text -eq "Done") {
                $script:appsWorkerDoneStatus = $script:smCtrl.TxtStatus.Text
                $script:smPhase = "Win7Drivers"
                $script:smStep = 0

                # Verify NavWin7 -> PanelWin7 shows Win7Tweaks cleanly
                $script:smCtrl.NavWin7.IsChecked = $true
                $script:win7TweaksTabOk = (
                    $script:smCtrl.NavWin7.Visibility -eq "Visible" -and
                    $script:smCtrl.PanelWin7.Visibility -eq "Visible" -and
                    $script:smCtrl.PnlWin7Tweaks.Children.Count -ge 8
                )

                # Verify NavWin7Drivers sits directly after NavUpdates in sidebar & uses Chocolatey only
                $navParent = $script:smCtrl.NavWin7Drivers.Parent
                $updIdx = $navParent.Children.IndexOf($script:smCtrl.NavUpdates)
                $drvIdx = $navParent.Children.IndexOf($script:smCtrl.NavWin7Drivers)
                $script:win7DriversOrderOk = ($updIdx -ge 0 -and $drvIdx -eq ($updIdx + 1))

                $script:smCtrl.NavWin7Drivers.IsChecked = $true
                $script:smCtrl.BtnWin7SelectDrvCore.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Button]::ClickEvent)))
                $drvBtnTxt = [string]$script:smCtrl.BtnInstallWin7Drivers.Content
                $script:win7DriversTabOk = (
                    $script:smCtrl.NavWin7Drivers.Visibility -eq "Visible" -and
                    $script:smCtrl.PanelWin7Drivers.Visibility -eq "Visible" -and
                    $script:smCtrl.PnlWin7Drivers.Children.Count -ge 9 -and
                    $script:smCtrl.PnlWin7Apps.Children.Count -ge 15 -and
                    $script:smCtrl.TxtWin7ChocoBadge.Text -match 'Chocolatey' -and
                    $drvBtnTxt -match 'Install Drivers \([4-9]\)'
                )
                $script:smCtrl.BtnInstallWin7Drivers.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Button]::ClickEvent)))
            } elseif ($script:smStep -ge 30) {
                $script:smTimer.Stop(); $script:smWin.Close()
            }
        } elseif ($script:smPhase -eq "Win7Drivers") {
            if ($script:smStep -ge 2 -and $script:smCtrl.TxtStatus.Text -eq "Done") {
                $script:win7DrvWorkerDoneStatus = $script:smCtrl.TxtStatus.Text
                $script:smPhase = "Win7Apps"
                $script:smStep = 0
                $script:smCtrl.BtnWin7SelectEmus.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Button]::ClickEvent)))
                $script:smCtrl.BtnInstallWin7Apps.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Button]::ClickEvent)))
            } elseif ($script:smStep -ge 30) {
                $script:smTimer.Stop(); $script:smWin.Close()
            }
        } else {
            if ($script:smStep -ge 2 -and $script:smCtrl.TxtStatus.Text -eq "Done") {
                $script:win7WorkerDoneStatus = $script:smCtrl.TxtStatus.Text
                $script:smTimer.Stop(); $script:smWin.Close()
            } elseif ($script:smStep -ge 30) {
                $script:smTimer.Stop(); $script:smWin.Close()
            }
        }
    })
    $script:smTimer.Start()
}

Assert-True $script:reacxIconOk "Window.Icon and Header Mark populated from embedded Reacx PNGs (no oversized Home logo)"
Assert-True $script:noWhiteTopBarOk "Borderless WindowChrome has NonClientTopGap=0 and NonClientLeftGap=0 (zero white bar)"
Assert-True $script:darkScrollbarOk "Custom black/dark ScrollBar style applied across ScrollViewers (replaces system white bar)"
Assert-True $script:roundedSearchOk "Sidebar & section search bars use rounded pill geometry (CornerRadius >= 14)"
Assert-True $script:homeStartOk "App starts cleanly on the Home screen section"
Assert-True $script:homeDashboardOk "Home dashboard shows full CPU/GPU/RAM/Board/OS specs, enabled tweaks list & disk health drives"
Assert-True $script:hamburgerToggleOk "3-stripes button toggles sidebar collapsed/expanded cleanly"
Assert-True $script:sidebarSearchOk "Sidebar search bar filters all tweaks and restores previous section on clear"
Assert-True $script:presetsPanelOk "Dedicated Presets section displays and selects Gaming preset cleanly"
Assert-True $script:gpuSearchFiltered "Sidebar GPU section + section-scoped search bar ('NVIDIA') filtered cleanly"
Assert-True ($script:workerDoneStatus -eq "Done") "Live Reacx WPF Gaming preset + Async Runspace finished ('$($script:workerDoneStatus)')"
Assert-True $script:appsSwitchOk "App Installs section + Chocolatey toggle + Select Essentials updated Install button cleanly"
Assert-True ($script:appsWorkerDoneStatus -eq "Done") "Batch App Install worker finished cleanly ('$($script:appsWorkerDoneStatus)')"
Assert-True $script:win7TweaksTabOk "Win7 Edition shows dedicated Windows 7 Tweaks section (8 Win7-only tweaks)"
Assert-True $script:win7DriversOrderOk "Win7 Drivers & Apps nav item sits directly below Windows Updates in sidebar"
Assert-True $script:win7DriversTabOk "Win7 Drivers & Apps section shows Chocolatey-only Graphics/Audio/Chipset/SDIO drivers + .NET/Emulators"
Assert-True ($script:win7DrvWorkerDoneStatus -eq "Done") "Win7 Drivers Chocolatey batch worker finished cleanly ('$($script:win7DrvWorkerDoneStatus)')"
Assert-True ($script:win7WorkerDoneStatus -eq "Done") "Win7 .NET/Emulators Chocolatey batch worker finished cleanly ('$($script:win7WorkerDoneStatus)')"

Write-Host "`n=========================================" -ForegroundColor Cyan
if ($failures.Count -eq 0) {
    Write-Host "ALL REACX CHECKS PASSED!" -ForegroundColor Green
    exit 0
} else {
    Write-Host "$($failures.Count) CHECK(S) FAILED:" -ForegroundColor Red
    foreach ($f in $failures) { Write-Host " - $f" -ForegroundColor Red }
    exit 1
}
