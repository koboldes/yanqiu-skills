# selftest.ps1 - full-cycle engine rehearsal on E: only (never touches C:).
# v0.3.0 tests:
#   1. Cache-class move -> verify -> undo (Chinese names, >260-char deep path, embedded junction /XJ)
#   2. Data-class keepOld -> deep-write detection -> confirm -> verify(confirmed) -> undo(confirmed)
#   3. Safety gates: orphan .migrating-* refusal, non-empty dest refusal, Restore-GdMigrating with straggler
#   4. Remove-GdDirSafe never deletes files behind an embedded junction
#   5. End-to-end needs-manual-restore -> emergency-undo.ps1 -> undo.ps1 recovery + sentinel round-trip
# Usage: .\selftest.ps1
. "$PSScriptRoot\common.ps1"
$dataRoot = Require-GdDataRoot
$root = Join-Path $dataRoot 'selftest'
$sample = Join-Path $root 'sample'
$linked = Join-Path $root 'linked-target'
$dest = Join-Path (Expand-GdPath ((Get-GdConfig).defaults.moveRoot)) 'selftest\sample'
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

function Build-Fixture {
    if (Test-Path -LiteralPath $sample) { Remove-GdDirSafe $sample | Out-Null }
    if (Test-Path -LiteralPath $linked) { Remove-GdDirSafe $linked | Out-Null }
    if (Test-Path -LiteralPath $dest)   { Remove-GdDirSafe $dest | Out-Null }
    foreach ($o in (Find-GdOrphanMigrating $sample)) { Remove-GdDirSafe $o.FullName | Out-Null }
    foreach ($o in @(Get-ChildItem -LiteralPath $root -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -like 'sample.old-*' -or $_.Name -like 'sample.straggler-*' })) {
        Remove-GdDirSafe $o.FullName | Out-Null
    }
    New-Item -ItemType Directory -Path $sample -Force | Out-Null
    New-Item -ItemType Directory -Path $linked -Force | Out-Null

    Set-Content -LiteralPath (Join-Path $sample 'chi-na-wen-mu-lu-ce-shi.txt') -Value 'baseline content'
    $cn = Join-Path $sample ([char]0x4E2D + [char]0x6587 + 'test')
    New-Item -ItemType Directory -Path $cn -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $cn 'deep-file.bin') -Value ([byte[]](1..255)) -Encoding Byte
    $deep = $sample
    for ($i = 0; $i -lt 14; $i++) { $deep = Join-Path $deep ('nested-level-dir-number-' + $i); New-Item -ItemType Directory -Path $deep -Force | Out-Null }
    Set-Content -LiteralPath (Join-Path $deep 'long-path-terminal.txt') -Value ('x' * 4096)
    & cmd.exe /C "mklink /J `"$sample\embedded-link`" `"$linked`"" 2>&1 | Out-Null
    Set-Content -LiteralPath (Join-Path $linked 'outside-file.txt') -Value 'must NOT be copied or deleted'
}

"=== disk-guard selftest v0.3.0 ($stamp, DataRoot=$dataRoot, never touches C:) ==="
Build-Fixture

$src = Measure-GdDir $sample
if (-not $src) { "!! cannot measure fixture (long-path handling broken?)"; exit 1 }
"fixture: $($src.Files) files, $($src.Bytes) bytes"

"--- [1/5] cache-class move -> verify -> undo ---"
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\move.ps1" -Id selftest -Apply
if ($LASTEXITCODE -ne 0) { "!! [1] move failed"; exit 1 }
$rp = Get-GdReparseInfo $sample
if (-not ($rp -and $rp.IsJunction)) { "!! [1] sample is not a junction after move"; exit 1 }
if (Test-Path -LiteralPath (Join-Path $dest 'embedded-link\outside-file.txt')) { "!! [1] /XJ violated: embedded link copied"; exit 1 }
if (-not (Test-Path -LiteralPath (Join-Path $linked 'outside-file.txt'))) { "!! [1] Remove-GdDirSafe deleted file behind embedded junction!"; exit 1 }
$after = Measure-GdDir $dest
if (-not $after -or $after.Bytes -ne $src.Bytes -or $after.Files -ne $src.Files) { "!! [1] totals mismatch after move"; exit 1 }

& powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\undo.ps1" -Id selftest -Apply
if ($LASTEXITCODE -ne 0) { "!! [1] undo failed"; exit 1 }
$rp2 = Get-GdReparseInfo $sample
$back = Measure-GdDir $sample
if ($rp2 -or -not $back -or $back.Bytes -ne $src.Bytes -or $back.Files -ne $src.Files) { "!! [1] undo mismatch"; exit 1 }
if (Test-Path -LiteralPath $dest) { "!! [1] dest not cleaned after undo"; exit 1 }
"  [1/5] PASSED"

"--- [2/5] data-class keepOld -> deep-write probe -> confirm -> verify(confirmed) -> undo(confirmed) ---"
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\move.ps1" -Id selftest -Apply -KeepOld
if ($LASTEXITCODE -ne 0) { "!! [2] keepOld move failed"; exit 1 }
$oldDir = Get-ChildItem -LiteralPath $root -Directory -Force | Where-Object { $_.Name -like 'sample.old-*' } | Select-Object -First 1
if (-not $oldDir) { "!! [2] .old dir missing after -KeepOld"; exit 1 }
$beforeWrite = (Get-Date).AddSeconds(2)
Start-Sleep -Seconds 3
$deepFile = Join-Path $oldDir.FullName 'chi-na-wen-mu-lu-ce-shi.txt'
Add-Content -LiteralPath $deepFile -Value 'deep-touch'
if (-not (Test-GdDirTouchedAfter -path $oldDir.FullName -since $beforeWrite)) {
    "!! [2] Test-GdDirTouchedAfter missed deep file write!"; exit 1
}
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\verify.ps1" -Confirm selftest
if ($LASTEXITCODE -ne 0) { "!! [2] verify -Confirm failed"; exit 1 }
if (Test-Path -LiteralPath $oldDir.FullName) { "!! [2] .old still exists after confirm"; exit 1 }
if (-not (Test-Path -LiteralPath (Join-Path $linked 'outside-file.txt'))) { "!! [2] confirm deleted file behind embedded junction!"; exit 1 }
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\undo.ps1" -Id selftest -Apply
if ($LASTEXITCODE -ne 0) { "!! [2] undo from confirmed state failed"; exit 1 }
$back2 = Measure-GdDir $sample
if ((Get-GdReparseInfo $sample) -or -not $back2 -or $back2.Files -ne $src.Files) { "!! [2] undo from confirmed mismatch"; exit 1 }
"  [2/5] PASSED"

"--- [3/5] safety gates: orphan .migrating refusal, non-empty dest refusal, straggler rollback ---"
New-Item -ItemType Directory -Path $dest -Force | Out-Null
Set-Content -LiteralPath (Join-Path $dest 'stale.txt') -Value 'existing backup'
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\move.ps1" -Id selftest -Apply 2>&1 | Out-Null
if ($LASTEXITCODE -eq 0) { "!! [3a] move should have refused non-empty dest"; exit 1 }
Remove-GdDirSafe $dest | Out-Null

$fakeMig = "$sample.migrating-20990101-000000"
New-Item -ItemType Directory -Path $fakeMig -Force | Out-Null
Set-Content -LiteralPath (Join-Path $fakeMig 'real-data.txt') -Value 'precious'
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\move.ps1" -Id selftest -Apply 2>&1 | Out-Null
if ($LASTEXITCODE -eq 0) { "!! [3b] move should have refused with orphan .migrating dir"; exit 1 }

$rb = Restore-GdMigrating -src $sample -mig $fakeMig -stamp $stamp
if (-not $rb.Restored -or -not (Test-Path -LiteralPath (Join-Path $sample 'real-data.txt')) -or -not $rb.Straggler) {
    "!! [3c] Restore-GdMigrating failed: $($rb.Message)"; exit 1
}
Remove-GdDirSafe $rb.Straggler | Out-Null
"  [3/5] PASSED"

"--- [4/5] Remove-GdDirSafe embedded-junction protection ---"
Build-Fixture
$delOk = Remove-GdDirSafe $sample
if (-not $delOk) { "!! [4] Remove-GdDirSafe failed on long-path fixture"; exit 1 }
if (-not (Test-Path -LiteralPath (Join-Path $linked 'outside-file.txt'))) {
    "!! [4] Remove-GdDirSafe crawled into embedded junction target!"; exit 1
}
Remove-GdDirSafe $linked | Out-Null
"  [4/5] PASSED"

"--- [5/5] E2E needs-manual-restore -> emergency-undo.ps1 -> undo.ps1 + sentinel round-trip ---"
New-Item -ItemType Directory -Path $sample -Force | Out-Null
Set-Content -LiteralPath (Join-Path $sample 'empty-shell.txt') -Value 'recreated'
$mig5 = "$sample.migrating-20990101-000001"
New-Item -ItemType Directory -Path $mig5 -Force | Out-Null
Set-Content -LiteralPath (Join-Path $mig5 'true-history.txt') -Value 'precious-history'
Add-GdJournal -Id 'selftest' -Kind 'junction' -State 'needs-manual-restore' -Path $sample -Dest $dest -Detail "mig=$mig5; reason=simulated-lock"
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\emergency-undo.ps1" -Id selftest
if ($LASTEXITCODE -ne 0) { "!! [5a] emergency-undo failed on needs-manual-restore"; exit 1 }
if (-not (Test-Path -LiteralPath (Join-Path $sample 'true-history.txt'))) { "!! [5a] true-history.txt not restored!"; exit 1 }
if (Test-Path -LiteralPath $mig5) { "!! [5a] migrating dir still left behind"; exit 1 }
# Clean up selftest fixture & straggler
Remove-GdDirSafe $sample | Out-Null
foreach ($o in @(Get-ChildItem -LiteralPath $root -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -like 'sample.straggler-*' })) {
    Remove-GdDirSafe $o.FullName | Out-Null
}
# Test zero-UAC Startup sentinel install/remove round-trip (restore prior state afterwards)
$wasInstalled = Test-Path -LiteralPath (Get-GdSentinelStartupPath)
$sPath = Install-GdConfirmSentinel
if (-not (Test-Path -LiteralPath $sPath)) { "!! [5b] Install-GdConfirmSentinel did not create file"; exit 1 }
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\sentinel-sweep.ps1"
if ($LASTEXITCODE -ne 0) { "!! [5b] sentinel-sweep.ps1 failed"; exit 1 }
if (-not $wasInstalled) { Uninstall-GdConfirmSentinel | Out-Null }
"  [5/5] PASSED"

"=== SELFTEST PASSED: all 5 v0.3.0 test suites verified ==="
