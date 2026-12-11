# install-watchdog.ps1 - installs or removes the zero-UAC logon .old confirm sentinel.
# NOTE: Moves are NEVER auto-triggered at logon (always run scripts\start-move-ai.cmd manually).
# This sentinel ONLY auto-confirms .old backups past 7d TTL when healthy & untouched, then self-deletes.
# Usage:
#   .\install-watchdog.ps1            (no UAC needed; installs user Startup sentinel)
#   .\install-watchdog.ps1 -Uninstall (removes Startup sentinel + legacy scheduled task if accessible)
param(
    [switch]$Uninstall
)
. "$PSScriptRoot\common.ps1"

if ($Uninstall) {
    $rm = Uninstall-GdConfirmSentinel
    if ($rm) { "removed startup sentinel: $(Get-GdSentinelStartupPath)" }
    else     { "startup sentinel was not installed" }
    # Best-effort cleanup of legacy v0.2 scheduled task if present
    $q = schtasks /query /tn '\disk-guard-moveai' 2>&1
    if ($LASTEXITCODE -eq 0) {
        schtasks /delete /tn '\disk-guard-moveai' /f 2>&1 | ForEach-Object { $_ }
    }
    "sentinel uninstalled"
    exit 0
}

$p = Install-GdConfirmSentinel
"zero-UAC .old confirm sentinel installed: $p"
"  runs hidden at logon -> ONLY cleans .old past TTL when junction healthy & untouched -> self-deletes"
"  NOTE: to move AI data dirs, double-click: $(Join-Path $PSScriptRoot 'start-move-ai.cmd')"
