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
