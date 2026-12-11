# audit.ps1 - discovery layer (read-only): measure C: residents independent of any list, cross-match
# tools.json, and queue unmatched big items for classification. Junction/cloud dirs are labelled, never counted as C: residents.
# Usage: .\audit.ps1 [-MinGB 0.3] [-Roots '<custom list>']
param(
    [double]$MinGB = 0.15,
    [string[]]$Roots = @(
        '%LOCALAPPDATA%',
        '%APPDATA%',
        '%USERPROFILE%',
        '%PROGRAMDATA%'
    )
)
. "$PSScriptRoot\common.ps1"
$cfg = Get-GdConfig

# known-path index: tools.json paths + env triggerPaths + vendor cguard stock targets
$known = @{}
foreach ($e in $cfg.entries) {
    foreach ($raw in $e.paths) { $known[(Expand-GdPath $raw).TrimEnd('\').ToLower()] = $e }
    if ($e.strategy -eq 'env' -and $e.triggerPaths) {
        foreach ($raw in $e.triggerPaths) { $known[(Expand-GdPath $raw).TrimEnd('\').ToLower()] = $e }
    }
}
$stockFile = Join-Path $script:GdSkillRoot 'vendor\cguard-config\targets.json'
if (Test-Path -LiteralPath $stockFile) {
    $stock = Get-Content -LiteralPath $stockFile -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($t in $stock.targets) {
        foreach ($raw in $t.paths) {
            $k = (Expand-GdPath $raw).TrimEnd('\').ToLower()
            if (-not $known.ContainsKey($k)) { $known[$k] = [pscustomobject]@{ id = $t.id; strategy = "clean(cguard-stock)" } }
        }
    }
}
function Resolve-Known([string]$dir) {
    $d = $dir.TrimEnd('\').ToLower()
    if ($known.ContainsKey($d)) { return @{ e = $known[$d]; rel = 'exact' } }
    foreach ($k in $known.Keys) {
        if ($d.StartsWith($k + '\')) { return @{ e = $known[$k]; rel = "inside $($known[$k].id)" } }   # scan dir is under a known path
        if ($k.StartsWith($d + '\')) {
            # known paths nested below this dir -> report child strategies
            $subs = @()
            foreach ($k2 in $known.Keys) { if ($k2.StartsWith($d + '\')) { $e2 = $known[$k2]; if ($subs -notcontains "$($e2.id):$($e2.strategy)") { $subs += "$($e2.id):$($e2.strategy)" } } }
            return @{ e = $null; rel = ('contains ' + ($subs -join ' ')) }
        }
    }
    return $null
}

$dr = Get-GdDataRoot
$cands = Get-GdCandidateDrives
$drvSummary = if ($cands.Count -gt 0) {
    ($cands | ForEach-Object { "$($_.Letter):($($_.MediaType), $($_.FreeGB)GB free)" }) -join ', '
} else { 'none (single C: drive)' }
"dataRoot = $(if($dr){$dr}else{'(none)'})  |  dataDrives = $drvSummary"
$rootsResolved = @($Roots | ForEach-Object { (Expand-GdPath $_).TrimEnd('\').ToLower() })
$rows = @()
foreach ($rootRaw in $Roots) {
    $root = Expand-GdPath $rootRaw
    if (-not (Test-Path -LiteralPath $root)) { continue }
    foreach ($c in (Get-ChildItem -LiteralPath $root -Directory -Force -ErrorAction SilentlyContinue)) {
        $rp = Get-GdReparseInfo $c.FullName
        if ($rp) {
            $state = if ($rp.IsJunction) { 'junction (0 C bytes; check target before trusting)' } elseif ($rp.IsCloud) { 'cloud placeholder (0 physical)' } else { "reparse tag=$($rp.Tag)" }
            $rows += [pscustomobject]@{ GB = 0; Path = $c.FullName; Note = $state }
            continue
        }
        $dn = $c.FullName.TrimEnd('\').ToLower()
        $isContainer = $false
        foreach ($rr in $rootsResolved) { if ($rr.StartsWith($dn + '\')) { $isContainer = $true; break } }
        if ($isContainer) { continue }   # parent of a scanned root, would double-count
        $m = Measure-GdDir $c.FullName
        if ($null -eq $m) { $rows += [pscustomobject]@{ GB = -1; Path = $c.FullName; Note = 'measure failed (ACL?)' }; continue }
        $gb = $m.Bytes / 1GB
        if ($gb -lt $MinGB) { continue }
        $hit = Resolve-Known $c.FullName
        $note = if ($hit -and $hit.e) { "known: $($hit.e.strategy) ($($hit.rel))" } elseif ($hit) { "known: $($hit.rel)" } else { 'UNMATCHED -> classify' }
        $rows += [pscustomobject]@{ GB = [math]::Round($gb, 2); Path = $c.FullName; Note = $note }
    }
}
"audit top residents (>= $MinGB GB, junction/cloud excluded from C: accounting)"
$rows | Sort-Object GB -Descending | ForEach-Object {
    '{0,8:N2} GB  [{1}]  {2}' -f $_.GB, $_.Note, $_.Path
}
$un = $rows | Where-Object { $_.Note -like 'UNMATCHED*' }
if ($un) {
    "`npending classification queue ($($un.Count)) - decide once, it joins tools.json for every machine:"
    $un | ForEach-Object { "  {0,8:N2} GB  {1}" -f $_.GB, $_.Path }
    "  strategy priority: native > env > clean > junction; assets/chat/db = report-only"
} else { "`nno unmatched residents >= ${MinGB}GB - list fully covers this machine" }
