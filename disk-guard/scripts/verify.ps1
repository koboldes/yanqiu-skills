# verify.ps1 - read-only health check: junctions intact (app-upgrade "bridge demolition" detector),
# dest reachable, read-through probe, env vars untampered, .old past TTL listing, orphan .migrating detector.
# -Confirm <id> finalizes an awaiting_confirm move (verifies junction health first, then removes .old safely).
param([string]$Confirm = '', [switch]$Deep)
. "$PSScriptRoot\common.ps1"
$cfg = Get-GdConfig

if ($Confirm) {
    $latest = Get-GdJournal -Id $Confirm | Where-Object { $_.state -eq 'awaiting_confirm' } | Select-Object -Last 1
    if (-not $latest) { Write-Error "no awaiting_confirm record for $Confirm"; exit 2 }
    if ($latest.detail -notmatch 'old=(\S.*)') { Write-Error "malformed record detail: $($latest.detail)"; exit 2 }
    $old = $matches[1].Trim()
    if (-not (Test-Path -LiteralPath $old)) { Write-Error ".old already gone: $old"; exit 2 }
    # Safety check: never delete .old unless the junction bridge and destination are still healthy
    $rp = Get-GdReparseInfo $latest.path
    if (-not ($rp -and $rp.IsJunction)) {
        Write-Error "refusing to confirm: junction is NOT healthy at '$($latest.path)' - keeping '$old' intact"
        exit 1
    }
    if ($latest.dest -and (-not (Test-Path -LiteralPath $latest.dest))) {
        Write-Error "refusing to confirm: destination missing at '$($latest.dest)' - keeping '$old' intact"
        exit 1
    }
    $okDel = Remove-GdDirSafe $old
    if (-not $okDel) { Write-Error "failed to remove .old (locked?): $old"; exit 1 }
    Add-GdJournal -Id $Confirm -Kind $latest.kind -State 'confirmed' -Path $latest.path -Dest $latest.dest -Detail "removed $old"
    "confirmed: removed $old  (space released)"
    exit 0
}

"disk-guard verify (read-only)   ttl=$($cfg.defaults.oldTtlDays)d"
$now = Get-Date
$issues = 0
$allJournal = Get-GdJournal
$latestAll = Get-GdLatestStates

# Helper to recover dest from earlier records if a legacy 'confirmed' record omitted dest
function Resolve-RecordDest($rec) {
    if ($rec.dest) { return $rec.dest }
    $prior = $allJournal | Where-Object { $_.id -eq $rec.id -and $_.path -eq $rec.path -and $_.dest } | Select-Object -Last 1
    if ($prior) { return $prior.dest }
    return ''
}

foreach ($r in $latestAll.Values) {
    if ($r.state -eq 'needs-manual-restore') {
        "  !! NEEDS MANUAL RESTORE ($($r.id)): $($r.path)  [$($r.detail)]"
        $issues++; continue
    }
    if ($r.kind -ne 'junction') { continue }
    if ($r.state -notin @('done','awaiting_confirm','confirmed')) { continue }
    $rp = Get-GdReparseInfo $r.path
    if (-not $rp) {
        if (Test-Path -LiteralPath $r.path) { "  !! BRIDGE DOWN (plain dir - update rebuilt it, app writes C: again): $($r.path)" }
        else { "  !! PATH GONE entirely: $($r.path)" }
        $issues++; continue
    }
    if ($rp.IsCloud) { "  ?? cloud placeholder where junction expected: $($r.path)"; $issues++; continue }
    if (-not $rp.IsJunction) { "  ?? reparse but not junction (tag=$($rp.Tag)): $($r.path)"; $issues++; continue }
    $dest = Resolve-RecordDest $r
    if ($dest -and (-not (Test-Path -LiteralPath $dest))) { "  !! DEST GONE (dangling junction): $($r.path) -> $dest"; $issues++; continue }
    $probe = Join-Path $r.path '.gd-probe-verify'
    Set-Content -LiteralPath $probe -Value 'x' -ErrorAction SilentlyContinue
    $ok = Test-Path -LiteralPath $probe
    Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
    if (-not $ok) { "  !! READ/WRITE THROUGH FAILED: $($r.path)"; $issues++; continue }
    if ($r.state -eq 'awaiting_confirm') {
        $old = ''
        if ($r.detail -match 'old=(\S.*)') { $old = $matches[1].Trim() }
        if ($old -and (Test-Path -LiteralPath $old)) {
            $movedAt = [datetime]$r.ts
            $days = [math]::Round(($now - $movedAt).TotalDays, 1)
            $pastTtl = ($days -ge $cfg.defaults.oldTtlDays)
            if ($pastTtl -or $Deep) {
                $touched = Test-GdDirTouchedAfter -path $old -since ($movedAt.AddSeconds(30))
                if ($touched) {
                    "  !! .old WRITTEN AFTER MOVE ($days d) - app may be writing to old path: $old"
                    $issues++
                } elseif ($pastTtl) {
                    "  ~ .old past TTL ($days d >= $($cfg.defaults.oldTtlDays)d), free it: verify.ps1 -Confirm $($r.id)   [$old]"
                } else {
                    "  ok (awaiting_confirm, .old $days d, deep-clean): $($r.path)"
                }
            } else {
                "  ok (awaiting_confirm, .old $days d): $($r.path)"
            }
        } else { "  ok (awaiting_confirm, .old already removed manually?): $($r.path)" }
    } else {
        "  ok ($($r.state)): $($r.path) -> $dest"
    }
}

# Orphan .migrating-* detector across all managed paths (junction + env migratePairs)
$seenPaths = @{}
foreach ($entry in $cfg.entries) {
    $cands = @()
    if ($entry.strategy -eq 'junction' -and $entry.paths) { $cands += @($entry.paths) }
    if ($entry.strategy -eq 'env' -and $entry.migratePairs) {
        foreach ($mp in $entry.migratePairs) { $cands += $mp.from }
    }
    foreach ($raw in $cands) {
        $p = Expand-GdPath $raw
        $pk = $p.ToLower()
        if ($seenPaths.ContainsKey($pk)) { continue }
        $seenPaths[$pk] = $true
        $orphs = Find-GdOrphanMigrating $p
        foreach ($o in $orphs) {
            "  !! ORPHAN MIGRATING DIR ($($entry.id)): $($o.FullName)  (inspect or run undo.ps1 -Id $($entry.id))"
            $issues++
        }
    }
}

# Env drift: compare current user env against config values (key matches Get-GdLatestStates: id|path|kind|env)
foreach ($entry in ($cfg.entries | Where-Object { $_.strategy -eq 'env' })) {
    foreach ($ev in $entry.envVars) {
        $k = "$($entry.id)||env|$($ev.name)"
        $r = $latestAll[$k]
        if (-not $r -or $r.state -eq 'undone') { continue }
        $expected = Expand-GdPath $ev.value
        $cur = [Environment]::GetEnvironmentVariable($ev.name, 'User')
        if ($cur -ne $expected) {
            "  !! ENV DRIFT: $($ev.name) = '$cur' expected '$expected'  (rerun relocate.ps1 -Id $($entry.id) -Apply)"
            $issues++
        } else {
            "  ok (env): $($ev.name) = '$cur'"
        }
    }
}

"verify done. issues=$issues  (BRIDGE DOWN: app update deleted our junction -> old data rests on dest, new writes on C:; inspect then move again)"
if ($issues -gt 0) { exit 1 }
exit 0
