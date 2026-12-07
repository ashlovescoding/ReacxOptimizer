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
