# relocate.ps1 - env-var growth cutoff (strategy=env). NEVER touches TMP/TEMP (hard rule).
# v0.3.0: migratePairs uses the same hardened safety gates as move.ps1 (orphan check, process check,
# two-phase pre-warm + short freeze, mklink verification, read-through probe, verified rollback).
# Records previousValue in journal (missing vs empty distinguished) so undo restores exactly.
# Usage: .\relocate.ps1 -All [-Apply]  |  .\relocate.ps1 -Id <entryId> [-Apply]
param(
    [string]$Id = '',
    [switch]$All,
    [switch]$Apply
)
. "$PSScriptRoot\common.ps1"
$null = Require-GdDataRoot
$cfg = Get-GdConfig
$forbidden = @('TMP','TEMP','Path')
$entries = $cfg.entries | Where-Object { $_.strategy -eq 'env' } |
    Where-Object { if ($All) { $true } else { $_.id -eq $Id } }
if (-not $entries) { Write-Error "no env entries matched (Id=$Id)"; exit 2 }
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
"disk-guard relocate  mode=$(if($Apply){'APPLY'}else{'DRY-RUN'})"

foreach ($entry in $entries) {
    $present = $false
    foreach ($tp in $entry.triggerPaths) { if (Test-Path -LiteralPath (Expand-GdPath $tp)) { $present = $true; break } }
    if (-not $present) { "  skip $($entry.id): tool not present"; continue }
    $procPatterns = if ($entry.processes) { @($entry.processes) } else { @() }

    # --- migrate old data (data-class env knobs): pre-warm -> freeze -> delta -> verify -> mklink + probe -> keep .old ---
    foreach ($pair in $entry.migratePairs) {
        $old = Expand-GdPath $pair.from
        $ev = $entry.envVars | Where-Object { $_.name -eq $pair.toVar } | Select-Object -First 1
        if (-not $ev) { Write-Error "$($entry.id): migratePairs references unknown var $($pair.toVar)"; exit 2 }
        $new = Expand-GdPath $ev.value

        $orphans = Find-GdOrphanMigrating $old
        if ($orphans.Count -gt 0) {
            Write-Error "migrate $($entry.id): orphan migrating dir(s) detected for '$old' - inspect or run undo.ps1 -Id $($entry.id) first"
            exit 1
        }
        $rp = Get-GdReparseInfo $old
        if ($rp) { "  migrate $($entry.id): $old already reparse/junction - nothing to move"; continue }
        if (-not (Test-Path -LiteralPath $old)) { "  migrate $($entry.id): $old absent - env alone suffices"; continue }
        if (Test-GdDirNonEmpty $new) {
            Write-Warning "migrate $($entry.id): dest $new not empty - MERGE MANUALLY then rerun; env NOT set, refusing to shadow data"
            exit 1
        }
        "  migrate $($entry.id): $old -> $new"
        if (-not $Apply) { continue }

        $blocker = Find-GdBlockingProcess -ProcessPatterns $procPatterns -PathHints @($old)
        if ($blocker) {
            Write-Error "migrate $($entry.id): blocking process $($blocker.Name) (pid=$($blocker.Id), $($blocker.Reason)) - close app first"
            exit 1
        }

        Add-GdJournal -Id $entry.id -Kind 'junction' -State 'pending' -Path $old -Dest $new

        # Phase 1: pre-warm copy while $old stays untouched
        $rcWarm = Invoke-GdRobocopy $old $new -Mirror
        if ($rcWarm.Exit -ge 8) {
            Remove-GdDirSafe $new | Out-Null
            Write-Error "migrate pre-warm copy failed for $old (exit=$($rcWarm.Exit)) - source untouched, env not set"
            Add-GdJournal -Id $entry.id -Kind 'junction' -State 'failed-copy' -Path $old -Detail "prewarm exit=$($rcWarm.Exit)"
            exit 1
        }
        $blocker2 = Find-GdBlockingProcess -ProcessPatterns $procPatterns -PathHints @($old)
        if ($blocker2) {
            Remove-GdDirSafe $new | Out-Null
            Write-Error "migrate aborted: app launched during pre-warm ($($blocker2.Name) pid=$($blocker2.Id)) - source untouched, env not set"
            Add-GdJournal -Id $entry.id -Kind 'junction' -State 'aborted-process-started' -Path $old
            exit 1
        }

        # Phase 2: short freeze window
        $mig = "$old.migrating-$stamp"
        try { Rename-Item -LiteralPath $old -NewName (Split-Path $mig -Leaf) -ErrorAction Stop }
        catch {
            Remove-GdDirSafe $new | Out-Null
            Write-Error "migrate rename locked (app running?) for $old - nothing changed"
            Add-GdJournal -Id $entry.id -Kind 'junction' -State 'failed-rename' -Path $old
            exit 1
        }
        $rc = Invoke-GdRobocopy $mig $new -Mirror
        $a = Measure-GdDir $mig; $b = Measure-GdDir $new
        if ($rc.Exit -ge 8 -or $null -eq $a -or $null -eq $b -or $a.Bytes -ne $b.Bytes -or $a.Files -ne $b.Files) {
            $rb = Restore-GdMigrating -src $old -mig $mig -stamp $stamp
            Add-GdJournal -Id $entry.id -Kind 'junction' -State $(if($rb.Restored){'failed-verify'}else{'needs-manual-restore'}) -Path $old -Dest $new -Detail "mig=$mig; $($rb.Message)"
            Write-Error "migrate copy/verify failed for $old (exit=$($rc.Exit)) - $($rb.Message); env untouched"
            exit 1
        }
        & cmd.exe /C "mklink /J `"$old`" `"$new`"" 2>&1 | Out-Null
        $rp2 = Get-GdReparseInfo $old
        $probe = "$old\.gd-probe-$stamp"
        $okProbe = $false
        if ($rp2 -and $rp2.IsJunction) {
            Set-Content -LiteralPath $probe -Value 'x' -ErrorAction SilentlyContinue
            $okProbe = (Test-Path -LiteralPath $probe) -and (Test-Path -LiteralPath "$new\.gd-probe-$stamp")
            Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
        }
        if (-not ($rp2 -and $rp2.IsJunction -and $okProbe)) {
            $rb = Restore-GdMigrating -src $old -mig $mig -stamp $stamp
            Add-GdJournal -Id $entry.id -Kind 'junction' -State $(if($rb.Restored){'failed-link'}else{'needs-manual-restore'}) -Path $old -Dest $new -Detail "mig=$mig; $($rb.Message)"
            Write-Error "migrate mklink/probe failed for $old - $($rb.Message); env untouched"
            exit 1
        }
        $old2 = "$old.old-$stamp"
        Rename-Item -LiteralPath $mig -NewName (Split-Path $old2 -Leaf)
        Add-GdJournal -Id $entry.id -Kind 'junction' -State 'awaiting_confirm' -Path $old -Dest $new -Detail "old=$old2"
        "    done (junction verified at old path; .old awaits verify -Confirm $($entry.id))"
    }

    # --- set env vars ---
    foreach ($ev in $entry.envVars) {
        if ($ev.name -in $forbidden) { Write-Error "refusing forbidden env var: $($ev.name)"; exit 1 }
        $targetVal = Expand-GdPath $ev.value
        $cur = [Environment]::GetEnvironmentVariable($ev.name, 'User')
        if ($cur -eq $targetVal) { "  ok  $($entry.id) $($ev.name) already set"; continue }
        "  set $($entry.id) $($ev.name): '$cur' -> '$targetVal'"
        if ($Apply) {
            if (-not (Test-Path -LiteralPath $targetVal)) { New-Item -ItemType Directory -Path $targetVal -Force | Out-Null }
            [Environment]::SetEnvironmentVariable($ev.name, $targetVal, 'User')
            Add-GdJournal -Id $entry.id -Kind 'env' -State 'set' -EnvName $ev.name -PrevValue ([string]$cur) -HadPrev ($null -ne $cur)
        }
    }
}
if (-not $Apply) { "dry-run only; rerun with -Apply (undo via undo.ps1 -Id <entryId> -Apply)" }
