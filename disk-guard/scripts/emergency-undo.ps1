# emergency-undo.ps1 - interactive 1-second rollback & leftover recovery launcher.
# Triggered by double-clicking scripts\emergency-undo.cmd (or scripted with -Id <id>).
# Automatically waits for the owning app to exit before calling undo.ps1 -Apply.
param(
    [string]$Id = '',
    [int]$TimeoutMin = 60
)
. "$PSScriptRoot\common.ps1"
$cfg = Get-GdConfig

function Get-RecoverableEntries {
    $latest = Get-GdLatestStates
    $byId = @{}

    # 1. From journal states
    foreach ($r in $latest.Values) {
        if ($r.kind -ne 'junction') { continue }
        if ($r.state -in @('needs-manual-restore','failed-link','failed-merge','failed-probe','failed-verify','failed-copy')) {
            # Only list failed/interrupted entries if an actual .migrating-* backup still exists on disk
            $hasMig = ((Find-GdOrphanMigrating $r.path).Count -gt 0)
            if (-not $hasMig -and ($r.detail -match 'mig=([^;]+)')) { $hasMig = (Test-Path -LiteralPath $matches[1].Trim()) }
            if (-not $hasMig) { continue }
            $byId[$r.id] = [pscustomobject]@{ Id = $r.id; State = $r.state; Path = $r.path; Mode = 'recover from .migrating backup' }
            continue
        }
        if ($r.state -in @('awaiting_confirm','done','confirmed')) {
            $mode = switch ($r.state) {
                'awaiting_confirm' { '1s instant restore from .old' }
                default { 'copy back from E: to C:' }
            }
            $byId[$r.id] = [pscustomobject]@{ Id = $r.id; State = $r.state; Path = $r.path; Mode = $mode }
        }
    }

    # 2. Also scan disk for any orphan .migrating-* not yet reflected in journal
    foreach ($e in $cfg.entries) {
        if ($e.strategy -ne 'junction' -or -not $e.paths) { continue }
        if ($byId.ContainsKey($e.id)) { continue }
        foreach ($raw in $e.paths) {
            $p = Expand-GdPath $raw
            $orphs = Find-GdOrphanMigrating $p
            if ($orphs.Count -gt 0) {
                $byId[$e.id] = [pscustomobject]@{ Id = $e.id; State = 'orphan-migrating'; Path = $p; Mode = 'recover orphan .migrating dir' }
                break
            }
        }
    }
    return @($byId.Values | Sort-Object Id)
}

function Invoke-WaitAndUndo([string]$targetId) {
    $e = $cfg.entries | Where-Object { $_.id -eq $targetId } | Select-Object -First 1
    if ($e -and $targetId -ne 'selftest') {
        $procs = if ($e.processes) { @($e.processes) } else { @() }
        $paths = if ($e.paths) { @($e.paths | ForEach-Object { Expand-GdPath $_ }) } else { @() }
        $deadline = (Get-Date).AddMinutes($TimeoutMin)
        $lastSig = ''
        while ((Get-Date) -lt $deadline) {
            $hit = Find-GdBlockingProcess -ProcessPatterns $procs -PathHints $paths
            if (-not $hit) { break }
            $sig = "$($hit.Name):$($hit.Id)"
            if ($sig -ne $lastSig) {
                Write-Host "  WAITING: please close '$($hit.Name)' (pid=$($hit.Id), $($hit.Reason)) - including system tray..."
                $lastSig = $sig
            }
            Start-Sleep -Seconds 2
        }
    }
    Write-Host "  Running undo for '$targetId'..."
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'undo.ps1') -Id $targetId -Apply
    return $LASTEXITCODE
}

Write-Host "========================================================================"
Write-Host "  disk-guard EMERGENCY UNDO (restore moved/interrupted data back to C:)"
Write-Host "========================================================================"

if ($Id) {
    $rc = Invoke-WaitAndUndo $Id
    exit $rc
}

$items = Get-RecoverableEntries
if ($items.Count -eq 0) {
    Write-Host "No moved or interrupted junction entries found to undo."
    exit 0
}

Write-Host "Available items to restore:"
for ($i = 0; $i -lt $items.Count; $i++) {
    $it = $items[$i]
    Write-Host ("  [{0}] {1,-16} | {2} | {3}" -f ($i + 1), $it.Id, $it.Mode, $it.Path)
}
Write-Host "  [A] Restore ALL listed items"
Write-Host "  [Q] Quit (change nothing)"
Write-Host ""
$choice = (Read-Host "Choose item number, A, or Q").Trim()
if (-not $choice -or $choice -ieq 'Q') {
    Write-Host "Cancelled. Nothing changed."
    exit 0
}

$selected = @()
if ($choice -ieq 'A') {
    $selected = $items
} elseif ($choice -match '^\d+$') {
    $idx = [int]$choice - 1
    if ($idx -lt 0 -or $idx -ge $items.Count) { Write-Error "Invalid selection: $choice"; exit 1 }
    $selected = @($items[$idx])
} else {
    Write-Error "Invalid selection: $choice"; exit 1
}

$overall = 0
foreach ($s in $selected) {
    $rc = Invoke-WaitAndUndo $s.Id
    if ($rc -ne 0) { $overall = 1 }
}

# Retire Startup sentinel if no awaiting_confirm .old remains
$stillAwait = @((Get-GdLatestStates).Values | Where-Object {
    $_.state -eq 'awaiting_confirm' -and $_.detail -match 'old=(\S.*)' -and (Test-Path -LiteralPath ($matches[1].Trim()))
})
if ($stillAwait.Count -eq 0) { Uninstall-GdConfirmSentinel | Out-Null }

if ($overall -eq 0) { Write-Host "`nDone! You can now relaunch your app." }
else { Write-Host "`nCompleted with warnings/errors above. Check output before relaunching." }
exit $overall
