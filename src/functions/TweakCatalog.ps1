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
