# move-ai.ps1 - manual/interactive AI-data relocation launcher (universal across any data drive).
# Recommended trigger: double-click scripts\start-move-ai.cmd (never runs unattended at logon).
#
# Flow:
#   0. Resolve per-machine DataRoot (auto-detect or interactive setup on first run) + print rollback reminder.
#   1. Run sentinel-sweep.ps1 to auto-confirm any healthy .old backups past TTL.
#   2. Check pending data entries for leftovers (.migrating-* or non-empty dest) with interactive resolution.
#   3. Wait (-Wait) for blocking apps to exit (auto-recording their .exe path for restart), then run move.ps1.
#   4. Restart closed app automatically + arm zero-UAC sentinel (Startup vbs + 4h task) for TTL .old auto-confirm.
param(
    [string[]]$Ids = @('zcode-root','zcode-desktop','gemini-data','workbuddy-root'),
    [switch]$Wait,
    [switch]$Interactive,
    [int]$TimeoutMin = 1440,
    [int]$StartupGraceSec = 0,
    [int]$QuietSec = 6,
    [string]$RestartExe = ''
)
. "$PSScriptRoot\common.ps1"

# If interactive and user hasn't explicitly configured local.json yet, let them confirm/choose target drive if multiple exist
if ($Interactive -and (-not $env:DISK_GUARD_ROOT) -and (-not (Test-Path -LiteralPath (Get-GdLocalConfigPath)))) {
    $cands = Get-GdCandidateDrives
    if ($cands.Count -gt 1) {
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'setup.ps1')
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
        $script:GdDataRootChecked = $false
    }
}

$dataRoot = Get-GdDataRoot
if (-not $dataRoot) {
    Write-Error "No non-system NTFS data drive detected. Use scripts\clean.ps1 for C: cleanup, or attach a data drive and run scripts\setup.ps1."
    exit 1
}

$log = Get-GdLogPath
$undoCmd = Join-Path $PSScriptRoot 'emergency-undo.cmd'
$setupPs1 = Join-Path $PSScriptRoot 'setup.ps1'
function Log($m) { $l = "$(Get-Date -Format 'MM-dd HH:mm:ss') $m"; Add-Content -LiteralPath $log -Value $l -Encoding UTF8; Write-Host $l }

# Single-instance guard
$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\disk-guard-moveai-lock', [ref]$createdNew)
if (-not $createdNew) {
    Log "=== move-ai skipped: another instance is already running ==="
    exit 0
}

try {
    $cfg = Get-GdConfig
    $ttl = $cfg.defaults.oldTtlDays

    Write-Host "========================================================================"
    Write-Host "  disk-guard AI Data Relocation  (keepOld=${ttl}d auto-confirm sentinel)"
    Write-Host "  Target DataRoot : $dataRoot  (change via scripts\setup.ps1)"
    Write-Host "  EMERGENCY ROLLBACK (1-second restore back to C:):"
    Write-Host "    Close the app, then double-click:"
    Write-Host "    $undoCmd"
    Write-Host "========================================================================"
    Log "=== move-ai run (root=$dataRoot, ids: $($Ids -join ',')) wait=$Wait interactive=$Interactive quiet=${QuietSec}s ==="

    # ---------- A. run .old close-out sweep ----------
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'sentinel-sweep.ps1')

    # ---------- B. helpers ----------
    function Get-EntryMoveRoot($entry) {
        if ($entry.tier -eq 'data' -and $cfg.defaults.aiRoot) { return (Expand-GdPath $cfg.defaults.aiRoot) }
        return (Expand-GdPath $cfg.defaults.moveRoot)
    }

    function Format-SizeSummary([string]$path) {
        if (-not (Test-Path -LiteralPath $path)) { return '(absent)' }
        $m = Measure-GdDir $path
        if ($null -eq $m) { return '(unreadable)' }
        return ("{0:N2} GB, {1} files" -f ($m.Bytes / 1GB), $m.Files)
    }

    function Get-PendingIds([string[]]$candidateIds) {
        $out = @()
        foreach ($id in $candidateIds) {
            $e = $cfg.entries | Where-Object { $_.id -eq $id } | Select-Object -First 1
            if (-not $e) { continue }
            foreach ($raw in $e.paths) {
                $p = Expand-GdPath $raw
                $rp = Get-GdReparseInfo $p
                if ((Test-Path -LiteralPath $p) -and -not $rp) { $out += $id; break }
            }
        }
        return $out
    }

    function Get-EntryBlockInfo([string[]]$targetIds) {
        $procs = @(); $paths = @()
        foreach ($id in $targetIds) {
            $e = $cfg.entries | Where-Object { $_.id -eq $id } | Select-Object -First 1
            if (-not $e) { continue }
            if ($e.processes) { $procs += @($e.processes) }
            foreach ($raw in $e.paths) { $paths += (Expand-GdPath $raw) }
        }
        return @{ Procs = @($procs | Select-Object -Unique); Paths = @($paths | Select-Object -Unique) }
    }

    $script:CapturedRestartExes = @()
    $helperExes = @('node.exe','python.exe','pythonw.exe','uv.exe','uvx.exe','deno.exe','bun.exe','cmd.exe','powershell.exe','pwsh.exe','rg.exe','sqlite3.exe')

    function Wait-UntilClear([string[]]$procPatterns, [string[]]$pathHints, [string]$label) {
        $deadline = (Get-Date).AddMinutes($TimeoutMin)
        $quietTarget = [math]::Max(3, $QuietSec)
        $quietStreak = 0
        $lastBlocker = ''
        while ((Get-Date) -lt $deadline) {
            $hit = Find-GdBlockingProcess -ProcessPatterns $procPatterns -PathHints $pathHints
            if ($hit) {
                # Auto-capture GUI app exe path so we can restart it cleanly regardless of install location
                if ($hit.ExePath -and (Test-Path -LiteralPath $hit.ExePath)) {
                    $leaf = (Split-Path $hit.ExePath -Leaf).ToLower()
                    if (($helperExes -notcontains $leaf) -and ($script:CapturedRestartExes -notcontains $hit.ExePath)) {
                        $script:CapturedRestartExes += $hit.ExePath
                    }
                }
                $sig = "$($hit.Name):$($hit.Id)"
                if ($sig -ne $lastBlocker) {
                    Log "WAITING ($label): close '$($hit.Name)' (pid=$($hit.Id), $($hit.Reason)) - including system tray; will proceed automatically..."
                    $lastBlocker = $sig
                }
                $quietStreak = 0
            } else {
                if ($quietStreak -eq 0 -and $lastBlocker -ne '') {
                    Log "app exited ($label); confirming ${quietTarget}s quiet window..."
                }
                $quietStreak += 3
                if ($quietStreak -ge $quietTarget) { return $true }
            }
            Start-Sleep -Seconds 3
        }
        return $false
    }

    # ---------- C. detect & interactively resolve leftovers (.migrating-* or non-empty dest) ----------
    $skipIds = @{}
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    foreach ($id in $Ids) {
        $e = $cfg.entries | Where-Object { $_.id -eq $id } | Select-Object -First 1
        if (-not $e) { continue }
        $mRoot = Get-EntryMoveRoot $e
        foreach ($raw in $e.paths) {
            $src = Expand-GdPath $raw
            $dest = Join-Path (Join-Path $mRoot $id) (Split-Path $src -Leaf)
            $orphs = Find-GdOrphanMigrating $src

            if ($orphs.Count -gt 0) {
                $mig = ($orphs | Sort-Object LastWriteTime -Descending | Select-Object -First 1).FullName
                Log "LEFTOVER detected for $id : orphan migrating backup found!"
                Write-Host "  Original path : $src  -> $(Format-SizeSummary $src)"
                Write-Host "  Migrating dir : $mig  -> $(Format-SizeSummary $mig)"
                Write-Host "  Target dir    : $dest -> $(Format-SizeSummary $dest)"
                if (-not $Interactive) {
                    Log "non-interactive mode: refusing to guess. Double-click '$undoCmd' or 'start-move-ai.cmd' to resolve."
                    exit 1
                }
                Write-Host "  Choose action for $id :"
                Write-Host "    [1] Restore .migrating back to original path first (SAFEST, recommended)"
                Write-Host "    [2] Skip $id for now"
                Write-Host "    [3] Abort everything"
                $ans = (Read-Host "  Enter 1 / 2 / 3").Trim()
                if ($ans -eq '1') {
                    $bi1 = Get-EntryBlockInfo @($id)
                    if (-not (Wait-UntilClear -procPatterns $bi1.Procs -pathHints $bi1.Paths -label "restore $id")) {
                        Log "TIMEOUT waiting for app to close before restore"; exit 1
                    }
                    $rb = Restore-GdMigrating -src $src -mig $mig -stamp $stamp
                    if (-not $rb.Restored) { Log "restore failed: $($rb.Message)"; exit 1 }
                    Add-GdJournal -Id $id -Kind 'junction' -State 'undone' -Path $src -Detail $rb.Message
                    Log "restored: $($rb.Message)"
                } elseif ($ans -eq '2') {
                    $skipIds[$id] = $true; break
                } else {
                    Log "aborted by user"; exit 0
                }
            }

            $rp = Get-GdReparseInfo $src
            if ((Test-Path -LiteralPath $src) -and (-not $rp) -and (Test-GdDirNonEmpty $dest)) {
                Log "LEFTOVER detected for $id : target directory is NOT empty!"
                Write-Host "  Source dir : $src  -> $(Format-SizeSummary $src)"
                Write-Host "  Target dir : $dest -> $(Format-SizeSummary $dest)"
                if (-not $Interactive) {
                    Log "non-interactive mode: refusing /MIR overwrite. Double-click 'start-move-ai.cmd' to resolve."
                    exit 1
                }
                Write-Host "  Choose action for $id :"
                Write-Host "    [1] Remove stale target and proceed moving fresh C: data"
                Write-Host "    [2] Skip $id for now"
                Write-Host "    [3] Abort everything"
                $ans2 = (Read-Host "  Enter 1 / 2 / 3").Trim()
                if ($ans2 -eq '1') {
                    $delOk = Remove-GdDirSafe $dest
                    if (-not $delOk) { Log "failed to clean stale target: $dest"; exit 1 }
                    Log "cleaned stale target: $dest"
                } elseif ($ans2 -eq '2') {
                    $skipIds[$id] = $true; break
                } else {
                    Log "aborted by user"; exit 0
                }
            }
        }
    }

    $need = @(Get-PendingIds $Ids | Where-Object { -not $skipIds.ContainsKey($_) })
    if ($need.Count -gt 0) {
        if ($Wait) {
            if ($StartupGraceSec -gt 0) {
                Log "startup grace: waiting ${StartupGraceSec}s..."
                Start-Sleep -Seconds $StartupGraceSec
            }
            $bi = Get-EntryBlockInfo $need
            Log "pending moves: $($need -join ',')"
            $clear = Wait-UntilClear -procPatterns $bi.Procs -pathHints $bi.Paths -label ($need -join ',')
            if (-not $clear) { Log "TIMEOUT with apps still open - aborting, nothing moved"; exit 1 }
            Log "apps clear, starting relocation..."
        } else {
            Log "pending moves: $($need -join ',') (no -Wait; each move self-prechecks and refuses if app open)"
        }
    } else {
        Log "no pending moves (all selected data dirs already junctioned, skipped, or absent)"
    }

    $overall = 0
    $failedGroups = @{}
    $movedCount = 0
    foreach ($id in $need) {
        $e = $cfg.entries | Where-Object { $_.id -eq $id } | Select-Object -First 1
        $groupKey = if ($e -and $e.processes) { (($e.processes | ForEach-Object { $_.ToLower() } | Sort-Object -Unique) -join '|') } else { $id }
        if ($failedGroups.ContainsKey($groupKey)) {
            Log "--- skip $id (sibling in group '$groupKey' failed; avoiding split-brain) ---"
            continue
        }
        Log "--- move $id ---"
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'move.ps1') -Id $id -Apply 2>&1 | ForEach-Object { Log "  $_" }
        if ($LASTEXITCODE -ne 0) {
            Log "  $id FAILED (exit=$LASTEXITCODE) - see details above"
            $failedGroups[$groupKey] = $true
            $overall = 1
        } else {
            Log "  $id moved OK (.old kept as ${ttl}d rollback backup)"
            $movedCount++
        }
    }

    # Restart app: explicit -RestartExe takes priority, else restart any GUI app captured while waiting
    if ($overall -eq 0 -and $movedCount -gt 0) {
        $toRestart = @()
        if ($RestartExe -and (Test-Path -LiteralPath $RestartExe)) {
            $toRestart = @($RestartExe)
        } elseif ($script:CapturedRestartExes.Count -gt 0) {
            $toRestart = $script:CapturedRestartExes
        }
        foreach ($exe in $toRestart) {
            Log "restarting app: $exe"
            Start-Process -FilePath $exe
        }
    }

    # ---------- D. ensure lightweight zero-UAC .old confirm sentinel is armed if any .old awaits ----------
    $stillAwait = @((Get-GdLatestStates).Values | Where-Object {
        $_.state -eq 'awaiting_confirm' -and $_.detail -match 'old=(\S.*)' -and (Test-Path -LiteralPath ($matches[1].Trim()))
    })
    if ($stillAwait.Count -gt 0) {
        $sentPath = Install-GdConfirmSentinel
        Log "auto-confirm sentinel armed (zero-UAC, .old cleanup ONLY after ${ttl}d): $sentPath"
    } else {
        Uninstall-GdConfirmSentinel | Out-Null
        Log "no .old backups awaiting confirm; sentinel not needed"
    }
    if ($movedCount -gt 0) {
        Write-Host ""
        Write-Host "  Reminder: if anything looks off, close the app and double-click:"
        Write-Host "    $undoCmd"
    }
    exit $overall
} finally {
    if ($mutex) {
        try { $mutex.ReleaseMutex() } catch {}
        $mutex.Dispose()
    }
}
