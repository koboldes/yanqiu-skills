# undo.ps1 - journal-driven rollback. Per-path independent transactions, never cascades.
# v0.3.0: supports awaiting_confirm, done, confirmed, and needs-manual-restore / failed-* orphan recovery.
# Usage: .\undo.ps1 -Id <entryId> [-Apply]
param(
    [Parameter(Mandatory=$true)][string]$Id,
    [switch]$Apply
)
. "$PSScriptRoot\common.ps1"
$cfg = Get-GdConfig
$entry = $cfg.entries | Where-Object { $_.id -eq $Id } | Select-Object -First 1
$recs = Get-GdJournal -Id $Id
if ($recs.Count -eq 0) { Write-Error "no journal records for $Id"; exit 2 }

# Last record per path/env decides action
$map = @{}
foreach ($r in $recs) {
    $k = if ($r.kind -eq 'env') { "ENV|$($r.env)" } else { "$($r.kind)|$($r.path)" }
    $map[$k] = $r
}

function Resolve-UndoDest($rec) {
    if ($rec.dest) { return $rec.dest }
    $prior = $recs | Where-Object { $_.path -eq $rec.path -and $_.dest } | Select-Object -Last 1
    if ($prior) { return $prior.dest }
    return ''
}

"disk-guard undo '$Id'  mode=$(if($Apply){'APPLY'}else{'DRY-RUN'})   ($($map.Count) item(s))"
if ($Apply -and $entry -and $Id -ne 'selftest') {
    $procPatterns = if ($entry.processes) { @($entry.processes) } else { @() }
    $pathHints = @($map.Values | Where-Object { $_.path } | ForEach-Object { $_.path })
    $blocker = Find-GdBlockingProcess -ProcessPatterns $procPatterns -PathHints $pathHints
    if ($blocker) {
        Write-Error "blocking process running: $($blocker.Name) (pid=$($blocker.Id), $($blocker.Reason)) - close the app before undo"
        exit 1
    }
}

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$done = 0; $fail = 0
foreach ($k in $map.Keys) {
    $r = $map[$k]
    if (-not $Apply) { "  would undo: $k  (state=$($r.state))"; continue }
    if ($k -like 'ENV|*') {
        if ($r.hadPrev) { [Environment]::SetEnvironmentVariable($r.env, $r.previous, 'User') }
        else            { [Environment]::SetEnvironmentVariable($r.env, $null,  'User') }
        Add-GdJournal -Id $Id -Kind 'env' -State 'undone' -EnvName $r.env -PrevValue $r.previous -HadPrev $r.hadPrev
        "  env restored: $($r.env)"; $done++; continue
    }
    $src = $r.path

    # Recover from interrupted/failed move (.migrating-* still on disk)
    if ($r.state -in @('needs-manual-restore','failed-link','failed-merge','failed-probe','failed-verify','failed-copy')) {
        $mig = ''
        if ($r.detail -match 'mig=([^;]+)') { $mig = $matches[1].Trim() }
        if (-not $mig -or (-not (Test-Path -LiteralPath $mig))) {
            $orphs = Find-GdOrphanMigrating $src
            if ($orphs.Count -gt 0) { $mig = ($orphs | Sort-Object LastWriteTime -Descending | Select-Object -First 1).FullName }
        }
        if ($mig -and (Test-Path -LiteralPath $mig)) {
            $rb = Restore-GdMigrating -src $src -mig $mig -stamp $stamp
            if ($rb.Restored) {
                Add-GdJournal -Id $Id -Kind $r.kind -State 'undone' -Path $src -Detail $rb.Message
                "  recovered from migrating backup: $($rb.Message)"; $done++
            } else {
                Write-Warning "recovery failed: $($rb.Message)"; $fail++
            }
        } else {
            "  nothing to recover (no .migrating dir found; state=$($r.state)): $k"
        }
        continue
    }

    if ($r.state -eq 'awaiting_confirm') {
        $old = ''
        if ($r.detail -match 'old=(.+)') { $old = $matches[1].Trim() }
        if (-not $old -or (-not (Test-Path -LiteralPath $old))) {
            Write-Warning ".old missing: $old"; $fail++; continue
        }
        $rb = Restore-GdMigrating -src $src -mig $old -stamp $stamp
        if ($rb.Restored) {
            Add-GdJournal -Id $Id -Kind $r.kind -State 'undone' -Path $src -Detail $rb.Message
            "  restored from .old: $($rb.Message)"; $done++
        } else {
            Write-Warning "failed to restore .old: $($rb.Message)"; $fail++
        }
        continue
    }

    if ($r.state -in @('done','confirmed')) {
        # Data lives at dest; drop the junction, robocopy back, verify, then clean dest safely
        $dest = Resolve-UndoDest $r
        if (-not $dest -or (-not (Test-Path -LiteralPath $dest))) { Write-Warning "dest missing, cannot undo: $dest"; $fail++; continue }
        $rp = Get-GdReparseInfo $src
        if ($rp -and $rp.IsJunction) { & cmd.exe /C "rmdir `"$src`"" 2>&1 | Out-Null }
        if (Test-Path -LiteralPath $src) {
            Write-Warning "source path still exists and is not a removable junction: $src"; $fail++; continue
        }
        $rc = Invoke-GdRobocopy $dest $src
        $a = Measure-GdDir $dest; $b = Measure-GdDir $src
        if ($rc.Exit -ge 8 -or $null -eq $a -or $null -eq $b -or $a.Bytes -ne $b.Bytes -or $a.Files -ne $b.Files) {
            # Copy-back unverified: remove partial $src, keep dest as the only trusted copy, relink so the app still works
            Remove-GdDirSafe $src | Out-Null
            & cmd.exe /C "mklink /J `"$src`" `"$dest`"" 2>&1 | Out-Null
            Write-Warning "copy-back verify failed for $src; dest kept, junction re-linked"
            Add-GdJournal -Id $Id -Kind $r.kind -State 'undo-failed-relinked' -Path $src -Dest $dest
            $fail++; continue
        }
        Remove-GdDirSafe $dest | Out-Null
        Add-GdJournal -Id $Id -Kind $r.kind -State 'undone' -Path $src
        "  copied back and verified: $src"; $done++
        continue
    }
    "  nothing to undo (state=$($r.state)): $k"
}
if (-not $Apply -and $map.Count -gt 0) { "dry-run only; rerun with -Apply" }
"undo summary: done=$done fail=$fail"
if ($fail -gt 0) { exit 1 }
exit 0
