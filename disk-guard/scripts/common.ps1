# disk-guard common library. ASCII-only source (PS 5.1 reads .ps1 as ANSI; non-ASCII literals break).
# Dot-source: . "$PSScriptRoot\common.ps1"

$script:GdSkillRoot = Split-Path $PSScriptRoot -Parent
$script:GdCachedDataRoot = $null
$script:GdDataRootChecked = $false

function Get-GdConfig {
    $p = Join-Path $script:GdSkillRoot 'config\tools.json'
    return (Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json)
}

function Get-GdLocalConfigPath {
    return (Join-Path ([Environment]::ExpandEnvironmentVariables('%LOCALAPPDATA%')) 'disk-guard\local.json')
}

function Get-GdCandidateDrives {
    # Returns fixed NTFS non-system drives sorted by FreeBytes descending.
    $sysDrive = if ($env:SystemDrive) { $env:SystemDrive.TrimEnd(':').ToUpper() } else { 'C' }
    $out = @()
    foreach ($di in [System.IO.DriveInfo]::GetDrives()) {
        try {
            if (-not $di.IsReady) { continue }
            if ($di.DriveType -ne [System.IO.DriveType]::Fixed) { continue }
            if ($di.DriveFormat -ine 'NTFS') { continue }
            $letter = $di.Name.Substring(0, 1).ToUpper()
            if ($letter -eq $sysDrive) { continue }
            $media = 'Unknown'
            try {
                $part = Get-Partition -DriveLetter $letter -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($part) {
                    $disk = Get-PhysicalDisk -ErrorAction SilentlyContinue | Where-Object { $_.DeviceId -eq "$($part.DiskNumber)" } | Select-Object -First 1
                    if ($disk -and $disk.MediaType) { $media = [string]$disk.MediaType }
                }
            } catch {}
            $out += [pscustomobject]@{
                Letter    = $letter
                Root      = "$letter`:\"
                FreeBytes = [double]$di.AvailableFreeSpace
                FreeGB    = [math]::Round($di.AvailableFreeSpace / 1GB, 2)
                TotalGB   = [math]::Round($di.TotalSize / 1GB, 2)
                MediaType = $media
                HasExisting = (Test-Path -LiteralPath "$letter`:\disk-guard")
            }
        } catch {}
    }
    return @($out | Sort-Object FreeBytes -Descending)
}

function Set-GdDataRoot([string]$path) {
    $clean = $path.Trim().TrimEnd('\')
    if (-not $clean -or $clean -notmatch '^[A-Za-z]:\\.+') {
        throw "Invalid DataRoot path (must be absolute path like D:\disk-guard): $path"
    }
    $sysDrive = if ($env:SystemDrive) { $env:SystemDrive.TrimEnd(':').ToUpper() } else { 'C' }
    if ($clean.Substring(0,1).ToUpper() -eq $sysDrive) {
        throw "Refusing to set DataRoot on system drive ${sysDrive}: ($clean)"
    }
    $drv = $clean.Substring(0, 3)
    if (-not (Test-Path -LiteralPath $drv)) { throw "Target drive does not exist: $drv" }
    $cfgPath = Get-GdLocalConfigPath
    $dir = Split-Path $cfgPath -Parent
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $obj = [ordered]@{ dataRoot = $clean; updated = (Get-Date -Format 'yyyy-MM-ddTHH:mm:sszzz') }
    ($obj | ConvertTo-Json -Depth 3) | Set-Content -LiteralPath $cfgPath -Encoding UTF8
    $script:GdCachedDataRoot = $clean
    $script:GdDataRootChecked = $true
    return $clean
}

function Get-GdDataRoot {
    # Resolution order (per-machine, never hardcoded to E:):
    #   1. Env var DISK_GUARD_ROOT (explicit override)
    #   2. %LOCALAPPDATA%\disk-guard\local.json (per-machine saved preference, out of git)
    #   3. Existing <Non-C Drive>:\disk-guard folder (auto-discovers existing setups)
    #   4. Non-C fixed NTFS drive with the largest free space -> <Drive>:\disk-guard
    #   5. $null if this machine only has a C: drive (single-drive machines degrade gracefully)
    if ($env:DISK_GUARD_ROOT -and $env:DISK_GUARD_ROOT.Trim() -ne '') {
        return $env:DISK_GUARD_ROOT.Trim().TrimEnd('\')
    }
    if ($script:GdDataRootChecked) { return $script:GdCachedDataRoot }
    $script:GdDataRootChecked = $true

    $localPath = Get-GdLocalConfigPath
    if (Test-Path -LiteralPath $localPath) {
        try {
            $lc = Get-Content -LiteralPath $localPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($lc.dataRoot -and $lc.dataRoot.Trim() -ne '') {
                $r = $lc.dataRoot.Trim().TrimEnd('\')
                $drv = $r.Substring(0, [math]::Min(3, $r.Length))
                if (Test-Path -LiteralPath $drv) {
                    $script:GdCachedDataRoot = $r
                    return $r
                }
            }
        } catch {}
    }

    $cands = Get-GdCandidateDrives
    if ($cands.Count -eq 0) {
        $script:GdCachedDataRoot = $null
        return $null
    }
    $existing = $cands | Where-Object { $_.HasExisting } | Select-Object -First 1
    if ($existing) {
        $script:GdCachedDataRoot = "$($existing.Letter):\disk-guard"
        return $script:GdCachedDataRoot
    }
    $best = $cands | Select-Object -First 1
    $script:GdCachedDataRoot = "$($best.Letter):\disk-guard"
    return $script:GdCachedDataRoot
}

function Require-GdDataRoot {
    $r = Get-GdDataRoot
    if (-not $r) {
        throw "No non-system NTFS data drive detected on this machine. Use scripts\clean.ps1 for C: cleanup, or run scripts\setup.ps1 -DataRoot <path> if you attach a data drive."
    }
    return $r
}

function Expand-GdPath([string]$p) {
    # Resolves {DATA_ROOT} placeholder AND %ENVVAR% (PS 5.1 Get-Content cannot resolve them).
    if (-not $p) { return $p }
    $res = $p
    if ($res -like '*{DATA_ROOT}*') {
        $dr = Get-GdDataRoot
        if ($dr) { $res = $res.Replace('{DATA_ROOT}', $dr) }
    }
    return [Environment]::ExpandEnvironmentVariables($res)
}

function Get-GdReparseInfo([string]$path) {
    # Returns $null (plain/missing), or object { IsJunction; IsCloud; Tag }
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $item = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
    if ($null -eq $item) { return $null }
    if (-not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return $null }
    $tag = ''
    $out = & fsutil reparsepoint query "$path" 2>$null
    if ($LASTEXITCODE -eq 0 -and $out) {
        foreach ($l in $out) {
            if ($l -match '0x9000[0-9a-fA-F]{4}') { return [pscustomobject]@{ IsJunction=$false; IsCloud=$true; Tag='cloud' } }
            if ($l -match '0xa0000003') { $tag = 'junction' }
            elseif ($l -match 'Tag\s*:\s*(0x[0-9a-fA-F]+)') { $tag = $matches[1] }
        }
    }
    return [pscustomobject]@{ IsJunction = ($tag -eq 'junction'); IsCloud = $false; Tag = $tag }
}

function Remove-GdDirSafe([string]$path) {
    # Junction-safe, long-path-safe directory removal (hard rule #3: NEVER crawl through embedded junctions).
    if (-not (Test-Path -LiteralPath $path)) { return $true }
    $rp = Get-GdReparseInfo $path
    if ($rp) {
        & cmd.exe /C "rmdir `"$path`"" 2>&1 | Out-Null
        return (-not (Test-Path -LiteralPath $path))
    }
    & cmd.exe /C "rmdir /s /q `"$path`"" 2>&1 | Out-Null
    if (-not (Test-Path -LiteralPath $path)) { return $true }
    $empty = Join-Path $env:TEMP ("gd-wipe-" + [guid]::NewGuid().ToString('N').Substring(0,8))
    try {
        New-Item -ItemType Directory -Path $empty -Force | Out-Null
        & robocopy "$empty" "$path" /MIR /XJ /R:0 /W:0 /NFL /NDL /NJH /NJS /NP 2>&1 | Out-Null
        & cmd.exe /C "rmdir /s /q `"$path`"" 2>&1 | Out-Null
    } finally {
        if (Test-Path -LiteralPath $empty) { & cmd.exe /C "rmdir /s /q `"$empty`"" 2>&1 | Out-Null }
    }
    return (-not (Test-Path -LiteralPath $path))
}

function Test-GdDirNonEmpty([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return $false }
    $items = Get-ChildItem -LiteralPath $path -Force -ErrorAction SilentlyContinue | Select-Object -First 1
    return ($null -ne $items)
}

function Find-GdOrphanMigrating([string]$src) {
    $parent = Split-Path $src -Parent
    $leaf = Split-Path $src -Leaf
    if (-not $parent -or -not (Test-Path -LiteralPath $parent)) { return @() }
    $hits = @(Get-ChildItem -LiteralPath $parent -Directory -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -like "$leaf.migrating-*" })
    return $hits
}

function Test-GdDirTouchedAfter([string]$path, [datetime]$since) {
    if (-not (Test-Path -LiteralPath $path)) { return $false }
    $root = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
    if ($root -and $root.LastWriteTime -gt $since) { return $true }
    $stack = New-Object System.Collections.Generic.Stack[string]
    $stack.Push($path)
    while ($stack.Count -gt 0) {
        $cur = $stack.Pop()
        try {
            $di = New-Object System.IO.DirectoryInfo($cur)
            foreach ($f in $di.EnumerateFiles()) {
                if ($f.LastWriteTime -gt $since) { return $true }
            }
            foreach ($d in $di.EnumerateDirectories()) {
                if ($d.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
                if ($d.LastWriteTime -gt $since) { return $true }
                $stack.Push($d.FullName)
            }
        } catch {
            return $true
        }
    }
    return $false
}

function Find-GdBlockingProcess {
    # Matches running processes by:
    #   1) ProcessName wildcard against $ProcessPatterns (also captures ExePath for auto-restart)
    #   2) ExecutablePath located inside any $PathHints
    #   3) CommandLine referencing $PathHints ONLY for runtime/CLI hosts (node, python, uv, etc.)
    param(
        [string[]]$ProcessPatterns = @(),
        [string[]]$PathHints = @()
    )
    $cleanPatterns = @($ProcessPatterns | Where-Object { $_ -and $_.Trim() -ne '' } | ForEach-Object { $_.Trim() -replace '\.exe$','' })
    $cleanHints = @($PathHints | Where-Object { $_ -and $_.Trim() -ne '' } | ForEach-Object { $_.Trim().TrimEnd('\').ToLower() })
    if ($cleanPatterns.Count -eq 0 -and $cleanHints.Count -eq 0) { return $null }

    foreach ($pn in $cleanPatterns) {
        $hit = Get-Process -ErrorAction SilentlyContinue |
            Where-Object { $_.Id -ne $PID -and $_.ProcessName -ilike "*$pn*" } |
            Select-Object -First 1
        if ($hit) {
            $exePath = ''
            try { $exePath = $hit.Path } catch {}
            return [pscustomobject]@{ Id = $hit.Id; Name = $hit.ProcessName; ExePath = $exePath; Reason = "name matched '$pn'" }
        }
    }

    if ($cleanHints.Count -gt 0) {
        $runtimeHosts = @(
            'node.exe','python.exe','pythonw.exe','uv.exe','uvx.exe','deno.exe','bun.exe',
            'electron.exe','java.exe','javaw.exe','go.exe','rg.exe','sqlite3.exe'
        )
        $procs = $null
        try { $procs = Get-CimInstance Win32_Process -ErrorAction Stop }
        catch { try { $procs = Get-WmiObject Win32_Process -ErrorAction SilentlyContinue } catch { $procs = @() } }
        if ($procs) {
            $parentMap = @{}
            foreach ($pr in $procs) { $parentMap[[int]$pr.ProcessId] = [int]$pr.ParentProcessId }
            $selfSet = @{}
            $curPid = $PID
            for ($depth = 0; $depth -lt 16 -and $curPid -gt 0; $depth++) {
                if ($selfSet.ContainsKey($curPid)) { break }
                $selfSet[$curPid] = $true
                if ($parentMap.ContainsKey($curPid)) { $curPid = $parentMap[$curPid] } else { break }
            }

            foreach ($pr in $procs) {
                $prId = [int]$pr.ProcessId
                if ($selfSet.ContainsKey($prId)) { continue }
                $pname = if ($pr.Name) { $pr.Name.ToLower() } else { '' }
                $cmd = if ($pr.CommandLine) { $pr.CommandLine.ToLower() } else { '' }
                $exe = if ($pr.ExecutablePath) { $pr.ExecutablePath.ToLower() } else { '' }
                if (-not $cmd -and -not $exe) { continue }
                if ($cmd -like '*disk-guard*') { continue }
                $isRuntime = ($runtimeHosts -contains $pname)
                foreach ($h in $cleanHints) {
                    $hSlash = $h.Replace('\', '/')
                    if ($exe -and ($exe.Contains($h) -or $exe.Contains($hSlash))) {
                        return [pscustomobject]@{ Id = $prId; Name = $pr.Name; ExePath = $pr.ExecutablePath; Reason = "exe inside '$h'" }
                    }
                    if ($isRuntime -and $cmd -and ($cmd.Contains($h) -or $cmd.Contains($hSlash))) {
                        return [pscustomobject]@{ Id = $prId; Name = $pr.Name; ExePath = $pr.ExecutablePath; Reason = "runtime cmdline matched '$h'" }
                    }
                }
            }
        }
    }
    return $null
}

function Restore-GdMigrating([string]$src, [string]$mig, [string]$stamp) {
    if (-not (Test-Path -LiteralPath $mig)) {
        return @{ Restored = $false; Straggler = ''; Message = "migrating source missing: $mig" }
    }
    $straggler = ''
    if (Test-Path -LiteralPath $src) {
        $rp = Get-GdReparseInfo $src
        if ($rp) {
            & cmd.exe /C "rmdir `"$src`"" 2>&1 | Out-Null
        } else {
            $aside = "$src.straggler-$stamp"
            try {
                Rename-Item -LiteralPath $src -NewName (Split-Path $aside -Leaf) -ErrorAction Stop
                $straggler = $aside
            } catch {
                return @{
                    Restored = $false; Straggler = ''
                    Message = "cannot move aside recreated locked dir '$src' ($($_.Exception.Message)); original data intact at '$mig'"
                }
            }
        }
    }
    if (Test-Path -LiteralPath $src) {
        return @{ Restored = $false; Straggler = $straggler; Message = "path '$src' still occupied; original data intact at '$mig'" }
    }
    try {
        Rename-Item -LiteralPath $mig -NewName (Split-Path $src -Leaf) -ErrorAction Stop
        $msg = "restored '$mig' -> '$src'"
        if ($straggler) { $msg += " (recreated straggler preserved at '$straggler')" }
        return @{ Restored = $true; Straggler = $straggler; Message = $msg }
    } catch {
        return @{
            Restored = $false; Straggler = $straggler
            Message = "rename-back failed ($($_.Exception.Message)); original data intact at '$mig'"
        }
    }
}

function Get-GdSentinelStartupPath {
    $startup = [Environment]::GetFolderPath('Startup')
    return (Join-Path $startup 'disk-guard-sentinel.vbs')
}

function Get-GdSentinelTaskName { return 'disk-guard-sentinel' }

function Register-GdSentinelTask {
    # user-level scheduled task (no UAC): repeats every 4h + StartWhenAvailable,
    # so the sweep still fires when the PC stays on for days without a logon event.
    $sweepPs1 = Join-Path $PSScriptRoot 'sentinel-sweep.ps1'
    $arg = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $sweepPs1 + '"'
    try {
        $act = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg
        $trg = New-ScheduledTaskTrigger -Once -At ((Get-Date).AddMinutes(2)) -RepetitionInterval (New-TimeSpan -Hours 4)
        $set = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
        Register-ScheduledTask -TaskName (Get-GdSentinelTaskName) -Action $act -Trigger $trg -Settings $set -Force | Out-Null
        return $true
    } catch {
        return $false
    }
}

function Unregister-GdSentinelTask {
    try {
        $t = Get-ScheduledTask -TaskName (Get-GdSentinelTaskName) -ErrorAction SilentlyContinue
        if ($t) {
            Unregister-ScheduledTask -TaskName (Get-GdSentinelTaskName) -Confirm:$false -ErrorAction SilentlyContinue
            return $true
        }
    } catch {}
    return $false
}

function Install-GdConfirmSentinel {
    $vbsPath = Get-GdSentinelStartupPath
    $sweepPs1 = Join-Path $PSScriptRoot 'sentinel-sweep.ps1'
    $escaped = $sweepPs1.Replace('"', '""')
    $vbs = @(
        ''' disk-guard zero-UAC .old auto-confirm sentinel (self-deletes once all .old are closed out)'
        'Dim sh'
        'Set sh = CreateObject("WScript.Shell")'
        ('sh.Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & "' + $escaped + '" & """", 0, False')
    ) -join "`r`n"
    # Unicode (UTF-16LE + BOM): WSH understands it, and unlike ASCII it does NOT
    # turn non-ASCII chars of the script path into '?' (2026-12-17 bug: Chinese
    # skill folder became '????' -> sentinel silently failed at every logon).
    Set-Content -LiteralPath $vbsPath -Value $vbs -Encoding Unicode
    # also register the periodic user task (every 4h, StartWhenAvailable) so the
    # sweep fires even when nobody logs in (PC left on for days).
    [void](Register-GdSentinelTask)
    return $vbsPath
}

function Uninstall-GdConfirmSentinel {
    $removed = $false
    $vbsPath = Get-GdSentinelStartupPath
    if (Test-Path -LiteralPath $vbsPath) {
        Remove-Item -LiteralPath $vbsPath -Force -ErrorAction SilentlyContinue
        $removed = $true
    }
    if (Unregister-GdSentinelTask) { $removed = $true }
    return $removed
}

function Measure-GdDir([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $fake = Join-Path $env:TEMP 'gd-empty-dst'
    if (-not (Test-Path $fake)) { New-Item -ItemType Directory -Path $fake -Force | Out-Null }
    $o = & robocopy "$path" "$fake" /L /E /XJ /NFL /NDL /NJH /NP /BYTES /R:0 /W:0 2>$null
    $bytes = -1; $files = -1
    foreach ($l in $o) {
        if ($bytes -lt 0 -and $l -match '^\s*(?:\u5B57\u8282|Bytes)\s*[\u003A\uFF1A]?\s+(\d+)') { $bytes = [double]$matches[1] }
        if ($files -lt 0 -and $l -match '^\s*(?:\u6587\u4EF6|Files)\s*[\u003A\uFF1A]?\s+(\d+)') { $files = [double]$matches[1] }
        if ($bytes -ge 0 -and $files -ge 0) { break }
    }
    if ($bytes -lt 0 -or $files -lt 0) { return $null }
    return @{ Bytes = $bytes; Files = $files }
}

function Invoke-GdRobocopy([string]$src, [string]$dst, [switch]$Mirror) {
    if (-not (Test-Path -LiteralPath $dst)) { New-Item -ItemType Directory -Path $dst -Force | Out-Null }
    $mode = if ($Mirror) { '/MIR' } else { '/E' }
    $o = & robocopy "$src" "$dst" $mode /COPY:DAT /DCOPY:DAT /XJ /R:0 /W:0 /NFL /NDL /NJH /NP /BYTES 2>&1
    return @{ Exit = $LASTEXITCODE; Out = $o }
}

function Get-GdJournalPaths {
    $cfg = Get-GdConfig
    $main = Expand-GdPath $cfg.defaults.journalMain
    $paths = @($main)
    $dr = Get-GdDataRoot
    if ($dr -and $cfg.defaults.journalMirror) {
        $mirror = Expand-GdPath ($cfg.defaults.journalMirror -replace '%COMPUTERNAME%', $env:COMPUTERNAME)
        if ($mirror -notlike '*{DATA_ROOT}*') { $paths += $mirror }
    }
    foreach ($p in $paths) {
        $d = Split-Path $p -Parent
        if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    }
    return $paths
}

function Get-GdLogPath {
    $dr = Get-GdDataRoot
    if ($dr) {
        if (-not (Test-Path -LiteralPath $dr)) { New-Item -ItemType Directory -Path $dr -Force | Out-Null }
        return (Join-Path $dr 'move-ai.log')
    }
    $localDir = Split-Path (Get-GdLocalConfigPath) -Parent
    if (-not (Test-Path -LiteralPath $localDir)) { New-Item -ItemType Directory -Path $localDir -Force | Out-Null }
    return (Join-Path $localDir 'move-ai.log')
}

function Add-GdJournal {
    param([string]$Id, [string]$Kind, [string]$State, [string]$Path, [string]$Dest, [string]$Detail, [string]$EnvName, [string]$PrevValue, [bool]$HadPrev)
    $rec = [ordered]@{
        ts = (Get-Date -Format 'yyyy-MM-ddTHH:mm:sszzz'); host = $env:COMPUTERNAME
        id = $Id; kind = $Kind; state = $State
    }
    if ($Path)     { $rec.path = $Path }
    if ($Dest)     { $rec.dest = $Dest }
    if ($Detail)   { $rec.detail = $Detail }
    if ($EnvName)  { $rec.env = $EnvName; $rec.previous = $PrevValue; $rec.hadPrev = $HadPrev }
    $line = ($rec | ConvertTo-Json -Compress -Depth 5)
    foreach ($jp in Get-GdJournalPaths) { Add-Content -LiteralPath $jp -Value $line -Encoding UTF8 }
}

function Get-GdJournal([string]$Id = '') {
    $main = (Get-GdJournalPaths)[0]
    if (-not (Test-Path -LiteralPath $main)) { return @() }
    $all = Get-Content -LiteralPath $main -Encoding UTF8 | Where-Object { $_ -match '\S' } | ForEach-Object { $_ | ConvertFrom-Json }
    if ($Id) { return @($all | Where-Object { $_.id -eq $Id }) }
    return @($all)
}

function Get-GdLatestStates {
    $map = @{}
    foreach ($r in Get-GdJournal) {
        $k = $r.id + '|' + $r.path + '|' + $r.kind + '|' + $r.env
        $map[$k] = $r
    }
    return $map
}
