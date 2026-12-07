# ==============================================================================
# SECTION 2D: DECLARATIVE TWEAK ENGINE (CHECK / APPLY / REVERT + OS GATING)
# ==============================================================================

function Test-ReacxTweakSupported {
    param(
        $Tweak,
        $OsInfo = $null
    )
    if (-not $OsInfo) { $OsInfo = Get-ReacxOsInfo }

    if ($Tweak.SupportedOS -and @($Tweak.SupportedOS).Count -gt 0) {
        if (-not (@($Tweak.SupportedOS) -contains $OsInfo.OsKey)) {
            return $false
        }
    }
    if ($Tweak.OsMinBuild -and ([int]$Tweak.OsMinBuild -gt 0)) {
        if ($OsInfo.Build -lt [int]$Tweak.OsMinBuild) {
            return $false
        }
    }
    return $true
}

function Get-ReacxTweakStatus {
    param(
        $Tweak,
        $OsInfo = $null
    )
    if (-not $OsInfo) { $OsInfo = Get-ReacxOsInfo }

    if (-not (Test-ReacxTweakSupported -Tweak $Tweak -OsInfo $OsInfo)) {
        return "Unsupported"
    }

    if ($Tweak.Check -and ($Tweak.Check -is [scriptblock])) {
        try {
            $res = & $Tweak.Check $Tweak
            if ($res -is [string]) { return $res }
            if ($res) { return "Applied" } else { return "Default" }
        } catch {
            Write-ReacxLog "Status check failed for '$($Tweak.Id)': $($_.Exception.Message)" "WARN"
            return "Unknown"
        }
    }

    return "Unknown"
}

function Invoke-ReacxTweak {
    param(
        [Parameter(Mandatory = $true)]$Tweak,
        [string]$Action = "Apply"
    )

    $osInfo = Get-ReacxOsInfo
    if (-not (Test-ReacxTweakSupported -Tweak $Tweak -OsInfo $osInfo)) {
        $sup = ($Tweak.SupportedOS -join "/")
        Write-ReacxLog "Skipped '$($Tweak.Name)': requires $sup (detected $($osInfo.OsKey) build $($osInfo.Build))." "WARN"
        return (New-Object PSObject -Property @{ Id = $Tweak.Id; Name = $Tweak.Name; Status = "Skipped"; RequiresRestart = $false })
    }

    try {
        if ($Action -eq "Apply") {
            Write-ReacxLog "Applying: $($Tweak.Name)" "INFO"
            if ($Tweak.Apply -and ($Tweak.Apply -is [scriptblock])) {
                & $Tweak.Apply $Tweak
            }
            Write-ReacxLog "Completed: $($Tweak.Name)" "OK"
        } else {
            Write-ReacxLog "Reverting: $($Tweak.Name)" "INFO"
            if ($Tweak.Revert -and ($Tweak.Revert -is [scriptblock])) {
                & $Tweak.Revert $Tweak
            }
            Write-ReacxLog "Reverted: $($Tweak.Name)" "OK"
        }

        return (New-Object PSObject -Property @{
            Id              = $Tweak.Id
            Name            = $Tweak.Name
            Status          = "Success"
            RequiresRestart = [bool]$Tweak.RequiresRestart
        })
    } catch {
        Write-ReacxLog "Failed '$($Tweak.Name)': $($_.Exception.Message)" "ERR"
        return (New-Object PSObject -Property @{
            Id              = $Tweak.Id
            Name            = $Tweak.Name
            Status          = "Failed"
            RequiresRestart = $false
            Error           = $_.Exception.Message
        })
    }
}

function Invoke-ReacxBatchTweaks {
    param(
        [Parameter(Mandatory = $true)][string[]]$TweakIds,
        [Parameter(Mandatory = $true)]$TweaksCatalog,
        [string]$Action = "Apply",
        [switch]$CreateRestorePoint
    )

    if ($CreateRestorePoint -and $Action -eq "Apply" -and -not $script:ReacxState.SkipRestore) {
        New-ReacxRestorePoint -Description "Reacx Pre-Tweak Backup" | Out-Null
    }

    $lookup = @{}
    foreach ($t in $TweaksCatalog) {
        $lookup[$t.Id] = $t
    }

    $results = New-Object System.Collections.ArrayList
    $needsReboot = $false
    $total = @($TweakIds).Count
    $idx = 0

    foreach ($id in $TweakIds) {
        $idx++
        if ($total -gt 0) {
            $script:ReacxState.ProgressPct = [int](($idx / $total) * 100)
            $script:ReacxState.ProgressText = "$Action ($idx/$total): $id"
        }
        if (-not $lookup.ContainsKey($id)) {
            Write-ReacxLog "Unknown tweak ID '$id'; skipped." "WARN"
            continue
        }
        $res = Invoke-ReacxTweak -Tweak $lookup[$id] -Action $Action
        [void]$results.Add($res)
        if ($res.RequiresRestart -and $res.Status -eq "Success") {
            $needsReboot = $true
        }
    }

    $script:ReacxState.ProgressPct = 100
    $script:ReacxState.ProgressText = "Ready"

    $okCount   = @($results | Where-Object { $_.Status -eq "Success" }).Count
    $failCount = @($results | Where-Object { $_.Status -eq "Failed" }).Count
    Write-ReacxLog "Batch $Action finished: $okCount succeeded, $failCount failed." $(if ($failCount -gt 0) { "WARN" } else { "OK" })
    if ($needsReboot) {
        Write-ReacxLog "Some applied tweaks require a system restart to take full effect." "WARN"
    }

    return (New-Object PSObject -Property @{
        Results         = ,$results.ToArray()
        SuccessCount    = $okCount
        FailedCount     = $failCount
        RequiresRestart = $needsReboot
    })
}
