# setup.ps1 - configure or inspect the per-machine disk-guard data root (saved in %LOCALAPPDATA%\disk-guard\local.json, never committed to git).
# Usage:
#   .\setup.ps1                          (interactive drive/path picker)
#   .\setup.ps1 -DataRoot "D:\disk-guard" (set directly)
#   .\setup.ps1 -Show                    (print current resolved root & available drives)
param(
    [string]$DataRoot = '',
    [switch]$Show
)
. "$PSScriptRoot\common.ps1"

$cands = Get-GdCandidateDrives
$cur = Get-GdDataRoot
$localCfg = Get-GdLocalConfigPath

if ($Show) {
    Write-Host "Current resolved DataRoot : $(if($cur){$cur}else{'(none - single C: drive machine)'})"
    Write-Host "Local config file         : $localCfg (exists=$(Test-Path -LiteralPath $localCfg))"
    Write-Host "DISK_GUARD_ROOT env var   : $(if($env:DISK_GUARD_ROOT){$env:DISK_GUARD_ROOT}else{'(not set)'})"
    Write-Host "Available non-C NTFS drives:"
    if ($cands.Count -eq 0) { Write-Host "  (none)" }
    foreach ($c in $cands) {
        $tag = if ($c.HasExisting) { ' [existing disk-guard]' } else { '' }
        Write-Host ("  {0}:  free {1,7:N2} GB / {2,7:N2} GB  ({3}){4}" -f $c.Letter, $c.FreeGB, $c.TotalGB, $c.MediaType, $tag)
    }
    exit 0
}

if ($DataRoot) {
    $saved = Set-GdDataRoot $DataRoot
    Write-Host "Saved per-machine DataRoot: $saved  ($localCfg)"
    exit 0
}

Write-Host "========================================================================"
Write-Host "  disk-guard Target Data Directory Setup (saved per-machine, not in git)"
Write-Host "========================================================================"
Write-Host "Current resolved DataRoot: $(if($cur){$cur}else{'(none)'})"
Write-Host ""
if ($cands.Count -eq 0) {
    Write-Host "No non-system NTFS drive found on this machine."
    Write-Host "You can still use scripts\clean.ps1 for C: cleanup; move/relocate requires a secondary NTFS drive."
    exit 1
}

Write-Host "Available target drives:"
for ($i = 0; $i -lt $cands.Count; $i++) {
    $c = $cands[$i]
    $tag = if ($c.HasExisting) { ' [existing disk-guard]' } else { '' }
    Write-Host ("  [{0}] {1}:\disk-guard   (free {2:N2} GB / {3:N2} GB, {4}){5}" -f ($i + 1), $c.Letter, $c.FreeGB, $c.TotalGB, $c.MediaType, $tag)
}
Write-Host "  [C] Enter a custom path (e.g. D:\MyData\disk-guard)"
Write-Host "  [K] Keep current ($cur)"
Write-Host ""
$ans = (Read-Host "Choose option [1-$($cands.Count), C, or K]").Trim()
if (-not $ans -or $ans -ieq 'K') {
    if ($cur) {
        Set-GdDataRoot $cur | Out-Null
        Write-Host "Confirmed DataRoot: $cur"
    }
    exit 0
}
if ($ans -ieq 'C') {
    $custom = (Read-Host "Enter full target path (non-C drive, e.g. D:\MyData\disk-guard)").Trim()
    $saved = Set-GdDataRoot $custom
    Write-Host "Saved per-machine DataRoot: $saved"
    exit 0
}
if ($ans -match '^\d+$') {
    $idx = [int]$ans - 1
    if ($idx -lt 0 -or $idx -ge $cands.Count) { Write-Error "Invalid choice: $ans"; exit 1 }
    $chosen = "$($cands[$idx].Letter):\disk-guard"
    $saved = Set-GdDataRoot $chosen
    Write-Host "Saved per-machine DataRoot: $saved"
    exit 0
}
Write-Error "Invalid choice: $ans"
exit 1
