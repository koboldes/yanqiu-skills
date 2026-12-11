# clean.ps1 - generates cguard-runtime targets, then delegates scan/clean to vendor cguard.
# Runtime file = stock targets (temp-user minAgeDays raised 0->1, in-use temp files) + tools.json clean-tier
# entries; any target whose paths are all currently junctions (already moved out) is DROPPED so
# watch/clean never crawls through a link into E: (v3 P0-2 fix).
# Usage: .\clean.ps1 scan | .\clean.ps1 clean [-Force...]   (extra args pass through to cguard)
param(
    [Parameter(Mandatory=$true)][ValidateSet('scan','clean')][string]$Command,
    [Parameter(ValueFromRemainingArguments=$true)][string[]]$Rest
)
. "$PSScriptRoot\common.ps1"
$cfg = Get-GdConfig
$stockFile = Join-Path $script:GdSkillRoot 'vendor\cguard-config\targets.json'
$stock = Get-Content -LiteralPath $stockFile -Raw -Encoding UTF8 | ConvertFrom-Json

function Test-PathUnderReparse([string]$p) {
    # true if $p itself or ANY ancestor (down to root) is a reparse point:
    # a junction root (e.g. legacy CherryStudio) makes child paths resolve onto other drives
    $cur = $p
    while ($true) {
        $rp = Get-GdReparseInfo $cur
        if ($rp -and ($rp.IsJunction -or $rp.IsCloud)) { return $true }
        $parent = Split-Path $cur -Parent
        if (-not $parent -or $parent -eq $cur) { return $false }
        $cur = $parent
    }
}

function Test-AllMoved([string[]]$paths) {
    foreach ($raw in $paths) {
        $p = Expand-GdPath $raw
        if (Test-PathUnderReparse $p) { return $true }  # sits on/behind a link => not C content, skip whole target
    }
    return $false
}

$targets = @()
foreach ($t in $stock.targets) {
    if (-not $t.paths) { $targets += $t; continue }        # empty-path stock entries pass through untouched
    if (Test-AllMoved $t.paths) { "runtime: drop moved target $($t.id)"; continue }
    $copy = $t | ConvertTo-Json -Depth 8 | ConvertFrom-Json  # deep copy before patching
    if ($copy.id -eq 'temp-user' -and [int]$copy.minAgeDays -lt 1) { $copy.minAgeDays = 1 }
    $targets += $copy
}
$stockIds = @($stock.targets | ForEach-Object { $_.id })
foreach ($e in ($cfg.entries | Where-Object { $_.strategy -eq 'clean' })) {
    if ($stockIds -contains $e.id) { "runtime: $($e.id) already covered by stock target, skip merge"; continue }
    if (Test-AllMoved $e.paths) { "runtime: skip moved clean entry $($e.id)"; continue }
    $targets += [pscustomobject]@{
        id = $e.id; tier = $e.tier; group = 'guard'; label = $e.label
        description = "from tools.json ($($e.source)); $($e.notes)"
        paths = $e.paths; minAgeDays = $(if ($null -ne $e.minAgeDays) { $e.minAgeDays } else { 0 })
        keep = $(if ($e.keep) { $e.keep } else { @() })
        reclaim = 'delete-contents'
    }
}
$runtimeDir = Expand-GdPath '%LOCALAPPDATA%\disk-guard'
if (-not (Test-Path $runtimeDir)) { New-Item -ItemType Directory -Path $runtimeDir -Force | Out-Null }
$runtime = Join-Path $runtimeDir 'targets.runtime.json'
@{ version = $cfg.version; updated = (Get-Date -Format 'yyyy-MM-dd'); targets = $targets } |
    ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $runtime -Encoding UTF8
"runtime targets -> $runtime ($($targets.Count) entries)"
$cguard = Join-Path $script:GdSkillRoot 'vendor\cguard.ps1'
& powershell -NoProfile -ExecutionPolicy Bypass -File $cguard $Command -TargetsFile $runtime @Rest
