# ==============================================================================
# SECTION 2B: WINGET APP INSTALLER ENGINE (Gated on Windows 10/11)
# ==============================================================================

function Test-ReacxWingetSupportedOS {
    $osInfo = Get-ReacxOsInfo
    return (@("Win10", "Win11") -contains $osInfo.OsKey)
}

function Test-ReacxWingetAvailable {
    if (-not (Test-ReacxWingetSupportedOS)) { return $false }
    $cmd = Get-Command winget.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $true }
    $localApp = Join-Path $env:LOCALAPPDATA "Microsoft\WindowsApps\winget.exe"
    return (Test-Path -LiteralPath $localApp)
}

function Get-ReacxInstalledWingetIds {
    $installed = @{}
    if (-not (Test-ReacxWingetAvailable)) { return $installed }

    try {
        $lines = & winget.exe list --accept-source-agreements 2>$null
        foreach ($line in $lines) {
            if ($line -match '\s([A-Za-z0-9][A-Za-z0-9._+-]+\.[A-Za-z0-9._+-]+)\s') {
                $installed[$Matches[1].ToLowerInvariant()] = $true
            }
        }
    } catch {}
    return $installed
}

function Invoke-ReacxWingetPackages {
    param(
        [Parameter(Mandatory = $true)]$Apps,
        [string]$Action = "Install"
    )

    if (-not (Test-ReacxWingetSupportedOS)) {
        Write-ReacxLog "Winget requires Windows 10 or Windows 11." "WARN"
        return
    }
    if (-not (Test-ReacxWingetAvailable)) {
        Write-ReacxLog "Winget is not installed on this machine. Install 'App Installer' from Microsoft Store." "ERR"
        return
    }

    $verb = if ($Action -eq "Install") { "install" } else { "uninstall" }
    $ok = 0
    $fail = 0
    $total = @($Apps).Count
    $idx = 0

    foreach ($app in $Apps) {
        $idx++
        if ($total -gt 0) {
            $script:ReacxState.ProgressPct = [int](($idx / $total) * 100)
            $script:ReacxState.ProgressText = "$Action ($idx/$total): $($app.name)"
        }

        $id = $app.wingetId
        if ($script:ReacxState.DryRun) {
            Write-ReacxLog "Would run: winget $verb --id $id --exact" "DRYRUN"
            $ok++
            continue
        }

        Write-ReacxLog "${Action}: $($app.name) [$id]..." "INFO"
        $argsList = @(
            $verb,
            "--id", $id,
            "--exact",
            "--silent",
            "--accept-source-agreements",
            "--disable-interactivity"
        )
        if ($Action -eq "Install") {
            $argsList += "--accept-package-agreements"
        }

        try {
            $out = & winget.exe @argsList 2>&1 | Out-String
            if ($LASTEXITCODE -eq 0) {
                Write-ReacxLog "$Action succeeded: $($app.name)" "OK"
                $ok++
            } elseif ($Action -eq "Install" -and ($out -match 'already installed|No available upgrade found')) {
                Write-ReacxLog "$($app.name) is already installed and up to date." "OK"
                $ok++
            } else {
                Write-ReacxLog "$Action failed for $($app.name) (exit $LASTEXITCODE)." "WARN"
                $fail++
            }
        } catch {
            Write-ReacxLog "$Action error for $($app.name): $($_.Exception.Message)" "ERR"
            $fail++
        }
    }

    $script:ReacxState.ProgressPct = 100
    $script:ReacxState.ProgressText = "Ready"
    Write-ReacxLog "App $Action batch finished: $ok succeeded, $fail failed." $(if ($fail -gt 0) { "WARN" } else { "OK" })
}

function Invoke-ReacxWingetUpgradeAll {
    if (-not (Test-ReacxWingetSupportedOS)) {
        Write-ReacxLog "Winget upgrade requires Windows 10 or Windows 11." "WARN"
        return
    }
    if (-not (Test-ReacxWingetAvailable)) {
        Write-ReacxLog "Winget is not available." "ERR"
        return
    }
    if ($script:ReacxState.DryRun) {
        Write-ReacxLog "Would run: winget upgrade --all --silent" "DRYRUN"
        return
    }
    $script:ReacxState.ProgressPct = 20
    $script:ReacxState.ProgressText = "Upgrading Winget packages..."
    Write-ReacxLog "Upgrading all Winget-managed packages (this may take a few minutes)..." "INFO"
    & winget.exe upgrade --all --silent --accept-package-agreements --accept-source-agreements --disable-interactivity 2>&1 | ForEach-Object {
        $line = "$_".Trim()
        if ($line -and $line.Length -gt 3 -and $line -notmatch '^[-\\|/]+$') {
            Write-ReacxLog $line "INFO"
        }
    }
    $script:ReacxState.ProgressPct = 100
    $script:ReacxState.ProgressText = "Ready"
    Write-ReacxLog "Winget upgrade pass complete." "OK"
}
