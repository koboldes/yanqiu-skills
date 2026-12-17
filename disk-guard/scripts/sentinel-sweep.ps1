# sentinel-sweep.ps1 - zero-UAC sentinel (logon vbs + 4h user task) for .old close-out ONLY.
# NEVER initiates any move! Only checks awaiting_confirm .old dirs past TTL:
#   journal age >= oldTtlDays AND junction healthy AND .old untouched (deep scan)
#   -> runs verify.ps1 -Confirm <id> to free C: space.
# TTL is elapsed wall-clock time since the move (independent of reboots/logons).
# Retires itself (Startup vbs + scheduled task removed) once no awaiting_confirm .old remains.
. "$PSScriptRoot\common.ps1"
$log = Get-GdLogPath
function Log($m) { $l = "$(Get-Date -Format 'MM-dd HH:mm:ss') [sentinel] $m"; Add-Content -LiteralPath $log -Value $l -Encoding UTF8; Write-Host $l }

$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\disk-guard-sentinel-lock', [ref]$createdNew)
if (-not $createdNew) { exit 0 }

try {
    $cfg = Get-GdConfig
    $ttl = $cfg.defaults.oldTtlDays
    $latest = Get-GdLatestStates
    $await = @($latest.Values | Where-Object { $_.state -eq 'awaiting_confirm' })
    $processed = 0
    foreach ($r in $await) {
        $old = ''
        if ($r.detail -match 'old=(\S.*)') { $old = $matches[1].Trim() }
        if (-not $old -or -not (Test-Path -LiteralPath $old)) { continue }
        $movedAt = [datetime]$r.ts
        $days = [math]::Round(((Get-Date) - $movedAt).TotalDays, 2)
        if ($days -lt $ttl) { continue }
        $rp = Get-GdReparseInfo $r.path
        if (-not ($rp -and $rp.IsJunction)) {
            Log "$($r.id) past TTL (${days}d) but junction UNHEALTHY - kept for review: $($r.path)"
            continue
        }
        $touched = Test-GdDirTouchedAfter -path $old -since ($movedAt.AddSeconds(30))
        if ($touched) {
            Log "$($r.id) past TTL (${days}d) but .old had WRITES AFTER move ($old) - kept for review"
            continue
        }
        Log "$($r.id) moved ${days}d ago, junction healthy, .old untouched -> auto-confirm"
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'verify.ps1') -Confirm $r.id 2>&1 | ForEach-Object { Log "  $_" }
        $processed++
    }

    $stillAwait = @((Get-GdLatestStates).Values | Where-Object {
        $_.state -eq 'awaiting_confirm' -and $_.detail -match 'old=(\S.*)' -and (Test-Path -LiteralPath ($matches[1].Trim()))
    })
    if ($stillAwait.Count -eq 0) {
        $removed = Uninstall-GdConfirmSentinel
        if ($removed -or $processed -gt 0) {
            Log "all .old backups closed out - sentinel retired (startup launcher + 4h task removed)"
        }
    } elseif ($processed -gt 0) {
        Log "sweep done; $($stillAwait.Count) awaiting-confirm .old remaining"
    }
} finally {
    if ($mutex) {
        try { $mutex.ReleaseMutex() } catch {}
        $mutex.Dispose()
    }
}
