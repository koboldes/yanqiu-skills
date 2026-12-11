# move.ps1 - junction relocation engine (dry-run by default; -Apply to execute)
# Usage: .\move.ps1 -Id <entryId> [-Apply] [-KeepOld] [-OverwriteDest]
# v0.3.0 hardened two-phase timeline:
#   precheck (no orphan .migrating, dest empty, no blocking process/cmdline)
#   -> phase 1 pre-warm robocopy ($src stays in place; abort cleanly if app starts)
#   -> phase 2 re-check processes -> atomic ren .migrating (~1s freeze window)
#   -> fast delta robocopy -> strict dual-verify -> mklink /J -> read-through probe
#   -> keep .old or junction-safe delete; any failure runs verified Restore-GdMigrating.
param(
    [Parameter(Mandatory=$true)][string]$Id,
    [switch]$Apply,
    [switch]$KeepOld,
    [switch]$OverwriteDest
)
. "$PSScriptRoot\common.ps1"

$cfg = Get-GdConfig
$entry = $cfg.entries | Where-Object { $_.id -eq $Id }
if (-not $entry) { Write-Error "entry not found in tools.json: $Id"; exit 2 }
if ($entry.strategy -ne 'junction') {
    Write-Error "entry '$Id' strategy is '$($entry.strategy)'; move.ps1 only handles strategy=junction (structural rule: one path, one strategy)"
    exit 2
}
# data-tier entries land under aiRoot (home for relocated program data); cache-tier under moveRoot
$null = Require-GdDataRoot
$moveRoot = if ($entry.tier -eq 'data' -and $cfg.defaults.aiRoot) { Expand-GdPath $cfg.defaults.aiRoot } else { Expand-GdPath $cfg.defaults.moveRoot }
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$shouldKeepOld = ([bool]$entry.keepOld) -or $KeepOld.IsPresent   # distinct var name (PS vars are case-insensitive)
"disk-guard move '$Id'  mode=$(if($Apply){'APPLY'}else{'DRY-RUN'})  source=$(if($shouldKeepOld){'keep-old (await confirm)'}else{'delete-on-verified'})"
"  dest root: $moveRoot"

$planned = @()
$srcHints = @()
foreach ($raw in $entry.paths) {
    $src = Expand-GdPath $raw
    $srcHints += $src
    $orphans = Find-GdOrphanMigrating $src
    if ($orphans.Count -gt 0) {
        $olist = ($orphans | ForEach-Object { $_.FullName }) -join ', '
        Write-Error "orphan migrating dir(s) detected for '$src': $olist - inspect or run undo.ps1 -Id $Id before moving again (refusing to clobber)"
        exit 1
    }
    $rp = Get-GdReparseInfo $src
    if ($rp) { "  SKIP (already reparse/cloud): $src"; continue }
    if (-not (Test-Path -LiteralPath $src)) { "  SKIP (not present): $src"; continue }
    $dest = Join-Path (Join-Path $moveRoot $Id) (Split-Path $src -Leaf)
    if ((Test-GdDirNonEmpty $dest) -and (-not $OverwriteDest)) {
        Write-Error "destination is NOT empty: $dest - inspect/merge or remove stale copy first (or pass -OverwriteDest); refusing /MIR overwrite"
        exit 1
    }
    $m = Measure-GdDir $src
    if ($null -eq $m) { Write-Error "cannot measure source (verify aborted): $src"; exit 1 }
    $planned += [pscustomobject]@{ Src=$src; Dest=$dest; Bytes=$m.Bytes; Files=$m.Files; DestExisted=(Test-Path -LiteralPath $dest) }
    "  plan: $src  ->  $dest   ({0:N2} GB, {1} files)" -f ($m.Bytes/1GB), $m.Files
}
if ($planned.Count -eq 0) { "nothing to do"; exit 0 }
if (-not $Apply) { "dry-run only; rerun with -Apply"; exit 0 }

# Process/cmdline precheck (catches both named binaries and helper node/python CLIs running from target paths)
$procPatterns = @()
if ($entry.processes) { $procPatterns = @($entry.processes) }
$checkHints = if ($Id -eq 'selftest') { @() } else { $srcHints }
$blocker = Find-GdBlockingProcess -ProcessPatterns $procPatterns -PathHints $checkHints
if ($blocker) {
    Write-Error "blocking process running: $($blocker.Name) (pid=$($blocker.Id), $($blocker.Reason)) - close the app first (nothing changed)"
    exit 1
}

# Destination free space >= needed*1.1 + 100MB
$drive = (Split-Path $moveRoot -Qualifier).TrimEnd(':')
$free = (Get-PSDrive $drive).Free
$need = (($planned | Measure-Object Bytes -Sum).Sum * 1.1) + 100MB
if ($free -lt $need) { Write-Error ("target drive {0}: free {1:N2} GB < needed {2:N2} GB" -f $drive, ($free/1GB), ($need/1GB)); exit 1 }

$fail = 0
$restoredCount = 0
$manualNeeded = 0

function Complete-MoveRollback([string]$src, [string]$mig, [string]$dest, [string]$reason, [string]$failState, [bool]$cleanDest) {
    $rb = Restore-GdMigrating -src $src -mig $mig -stamp $stamp
    if ($cleanDest -and (Test-Path -LiteralPath $dest)) {
        Remove-GdDirSafe $dest | Out-Null
    }
    if ($rb.Restored) {
        $script:restoredCount++
        Write-Warning "$reason -> ROLLED BACK: $($rb.Message)"
        Add-GdJournal -Id $Id -Kind 'junction' -State $failState -Path $src -Dest $dest -Detail "$reason; $($rb.Message)"
    } else {
        $script:manualNeeded++
        Write-Warning "$reason -> NEEDS MANUAL RESTORE: $($rb.Message)"
        Write-Warning "  RECOVERY: close the app, move/remove '$src', then rename '$mig' back to '$(Split-Path $src -Leaf)' (or run undo.ps1 -Id $Id -Apply)"
        Add-GdJournal -Id $Id -Kind 'junction' -State 'needs-manual-restore' -Path $src -Dest $dest -Detail "mig=$mig; reason=$reason; $($rb.Message)"
    }
}

foreach ($p in $planned) {
    $src, $dest = $p.Src, $p.Dest
    $cleanDestOnAbort = (-not $p.DestExisted)
    Add-GdJournal -Id $Id -Kind 'junction' -State 'pending' -Path $src -Dest $dest

    # --- Phase 1: pre-warm copy while $src remains untouched in place ---
    # Minimizes freeze window from ~60s to ~1s so an app launched mid-copy never sees a missing dir.
    $rcWarm = Invoke-GdRobocopy $src $dest -Mirror
    if ($rcWarm.Exit -ge 8) {
        if ($cleanDestOnAbort) { Remove-GdDirSafe $dest | Out-Null }
        Write-Warning "pre-warm robocopy failed exit=$($rcWarm.Exit): $src (source untouched)"
        Add-GdJournal -Id $Id -Kind 'junction' -State 'failed-copy' -Path $src -Detail "prewarm exit=$($rcWarm.Exit)"
        $fail++; continue
    }

    # --- Phase 1.5: re-check processes right before atomic freeze ---
    $blocker2 = Find-GdBlockingProcess -ProcessPatterns $procPatterns -PathHints $checkHints
    if ($blocker2) {
        if ($cleanDestOnAbort) { Remove-GdDirSafe $dest | Out-Null }
        Write-Warning "app launched during pre-warm copy: $($blocker2.Name) (pid=$($blocker2.Id), $($blocker2.Reason)) - aborted cleanly (source untouched)"
        Add-GdJournal -Id $Id -Kind 'junction' -State 'aborted-process-started' -Path $src -Detail "$($blocker2.Name) pid=$($blocker2.Id)"
        $fail++; continue
    }

    # --- Phase 2: short freeze window (atomic rename -> fast delta sync -> dual verify -> link -> probe) ---
    $mig = "$src.migrating-$stamp"
    try { Rename-Item -LiteralPath $src -NewName (Split-Path $mig -Leaf) -ErrorAction Stop }
    catch {
        if ($cleanDestOnAbort) { Remove-GdDirSafe $dest | Out-Null }
        Write-Warning "rename failed (locked?): $src (source untouched)"
        Add-GdJournal -Id $Id -Kind 'junction' -State 'failed-rename' -Path $src
        $fail++; continue
    }

    # Fast delta sync from frozen tree
    $rc = Invoke-GdRobocopy $mig $dest -Mirror
    if ($rc.Exit -ge 8) {
        Complete-MoveRollback -src $src -mig $mig -dest $dest -reason "delta robocopy failed exit=$($rc.Exit)" -failState 'failed-copy' -cleanDest $cleanDestOnAbort
        $fail++; continue
    }

    # Strict dual verification (bytes AND files)
    $a = Measure-GdDir $mig; $b = Measure-GdDir $dest
    if ($null -eq $a -or $null -eq $b -or $a.Bytes -ne $b.Bytes -or $a.Files -ne $b.Files) {
        $det = "verify mismatch src=$($a.Bytes)/$($a.Files) dst=$($b.Bytes)/$($b.Files)"
        Complete-MoveRollback -src $src -mig $mig -dest $dest -reason $det -failState 'failed-verify' -cleanDest $false
        $fail++; continue
    }

    # If the app started during the short freeze window, abort and roll back cleanly instead of deleting locked files
    $blocker3 = Find-GdBlockingProcess -ProcessPatterns $procPatterns -PathHints $checkHints
    if ($blocker3) {
        Complete-MoveRollback -src $src -mig $mig -dest $dest -reason "app started during cutover ($($blocker3.Name) pid=$($blocker3.Id))" -failState 'aborted-process-started' -cleanDest $cleanDestOnAbort
        $fail++; continue
    }

    # If something recreated $src during the short freeze window (without active blocking process), merge & safely clear
    if (Test-Path -LiteralPath $src) {
        $rc2 = Invoke-GdRobocopy $src $dest
        if ($rc2.Exit -ge 8) {
            Complete-MoveRollback -src $src -mig $mig -dest $dest -reason "straggler merge failed exit=$($rc2.Exit)" -failState 'failed-merge' -cleanDest $false
            $fail++; continue
        }
        $removed = Remove-GdDirSafe $src
        if (-not $removed) {
            Complete-MoveRollback -src $src -mig $mig -dest $dest -reason "cannot remove recreated '$src' (locked)" -failState 'failed-link' -cleanDest $false
            $fail++; continue
        }
    }

    $out = & cmd.exe /C "mklink /J `"$src`" `"$dest`"" 2>&1
    $rp = Get-GdReparseInfo $src
    if (-not ($rp -and $rp.IsJunction)) {
        Complete-MoveRollback -src $src -mig $mig -dest $dest -reason "mklink failed ($($out -join ' '))" -failState 'failed-link' -cleanDest $false
        $fail++; continue
    }

    # Read-through probe: write via the junction path, confirm it lands in dest
    $probe = "$src\.gd-probe-$stamp"
    Set-Content -LiteralPath $probe -Value 'x' -ErrorAction SilentlyContinue
    $okProbe = (Test-Path -LiteralPath $probe) -and (Test-Path -LiteralPath "$dest\.gd-probe-$stamp")
    Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
    if (-not $okProbe) {
        Complete-MoveRollback -src $src -mig $mig -dest $dest -reason "read-through probe failed" -failState 'failed-probe' -cleanDest $false
        $fail++; continue
    }

    # Source disposition (policy: cache -> junction-safe delete; data -> keep .old until verify -Confirm)
    if ($shouldKeepOld) {
        $old = "$src.old-$stamp"
        Rename-Item -LiteralPath $mig -NewName (Split-Path $old -Leaf)
        Add-GdJournal -Id $Id -Kind 'junction' -State 'awaiting_confirm' -Path $src -Dest $dest -Detail "old=$old"
        "  OK (awaiting_confirm, kept $old)"
    } else {
        $delOk = Remove-GdDirSafe $mig
        if (-not $delOk) {
            Write-Warning "junction active, but could not remove '$mig' - remove manually when unlocked"
            Add-GdJournal -Id $Id -Kind 'junction' -State 'done' -Path $src -Dest $dest -Detail "leftover_mig=$mig"
        } else {
            Add-GdJournal -Id $Id -Kind 'junction' -State 'done' -Path $src -Dest $dest
            "  OK (moved, source reclaimed)"
        }
    }
}

if ($fail -gt 0) {
    if ($manualNeeded -gt 0) {
        "completed with $fail failure(s) - $manualNeeded path(s) REQUIRE MANUAL RESTORE (see warnings above); $restoredCount rolled back"
    } else {
        "completed with $fail failure(s) - all failed paths were safely untouched or rolled back"
    }
    exit 1
}
"all paths moved. run: verify.ps1 -Id $Id ; then launch the app to confirm"
