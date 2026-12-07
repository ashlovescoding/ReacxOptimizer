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
