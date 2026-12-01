# Seven8Nine V2 lightweight performance sampler
# PowerShell 5.1 compatible; read-only with respect to game/runtime/cache files.
# GPU telemetry is omitted rather than reporting unreliable WMI values.

#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$GamePath = 'D:\GTA6.X.v1.0.2.1\game_scarlett_master.exe',
    [string]$OutputDir = 'D:\S8N-v2\logs\csv',
    [ValidateSet('Cold','Warm','Unspecified')]
    [string]$CacheState = 'Unspecified',
    [string]$PhaseFile = 'D:\S8N-v2\tools\monitor\phase.txt',
    [switch]$RunOnce
)
$ErrorActionPreference = 'Stop'
$logicalCpuCount = [Environment]::ProcessorCount
$processSpecs = @(
    @{ Key = 'GTA6'; Name = 'game_scarlett_master' },
    @{ Key = 'Foxhound'; Name = 'victory' },
    @{ Key = 'Sixmoon'; Name = 'sixmoon' }
)
function Get-CounterValue {
    param([string]$Path)
    try {
        $sample = Get-Counter -Counter $Path -MaxSamples 1 -ErrorAction Stop
        if ($sample -and $sample.CounterSamples.Count -gt 0) {
            return [math]::Round([double]$sample.CounterSamples[0].CookedValue, 2)
        }
    } catch {}
    return '?'
}
function Get-ProcessSnapshot {
    param([string]$Name)
    try {
        $items = @(Get-Process -Name $Name -ErrorAction SilentlyContinue)
        if ($items.Count -eq 0) { return $null }
        $working = 0.0; $read = 0.0; $written = 0.0; $cpu = 0.0; $pids = @()
        foreach ($p in $items) {
            $p.Refresh()
            $working += [double]$p.WorkingSet64
            $pids += [string]$p.Id
            try { $read += [double]$p.IOReadBytes } catch {}
            try { $written += [double]$p.IOWriteBytes } catch {}
            try { $cpu += $p.TotalProcessorTime.TotalSeconds } catch {}
        }
        [pscustomobject]@{
            PIDs = ($pids -join ';')
            WorkingSetMB = [math]::Round($working / 1MB, 1)
            ReadMB = [math]::Round($read / 1MB, 2)
            WrittenMB = [math]::Round($written / 1MB, 2)
            CpuSeconds = $cpu
        }
    } catch { return $null }
}
if (-not (Test-Path -LiteralPath $GamePath -PathType Leaf)) {
    Write-Warning "Game executable not found at '$GamePath'. System monitoring will continue."
}
New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null
$runStamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$csvPath = Join-Path $OutputDir "s8n-monitor-$runStamp.csv"
$columns = @(
    'Timestamp','CacheState','Phase',
    'CPU_Total_Percent','CPU_Logical0_Percent','CPU_Logical1_Percent','CPU_Logical2_Percent','CPU_Logical3_Percent',
    'CPU_Logical4_Percent','CPU_Logical5_Percent','CPU_Logical6_Percent','CPU_Logical7_Percent',
    'RAM_Total_MB','RAM_Available_MB','Memory_Committed_MB','Memory_CommitLimit_MB',
    'C_Read_MBps','C_Write_MBps','D_Read_MBps','D_Write_MBps',
    'GTA6_PIDs','GTA6_WorkingSet_MB','GTA6_CPU_Percent','GTA6_IORead_MB','GTA6_IOWrite_MB',
    'Foxhound_PIDs','Foxhound_WorkingSet_MB','Foxhound_CPU_Percent','Foxhound_IORead_MB','Foxhound_IOWrite_MB',
    'Sixmoon_PIDs','Sixmoon_WorkingSet_MB','Sixmoon_CPU_Percent','Sixmoon_IORead_MB','Sixmoon_IOWrite_MB'
)
$columns -join ',' | Set-Content -LiteralPath $csvPath -Encoding UTF8
$previousProcesses = @{}
$previousTime = Get-Date
$sampleNumber = 0
Write-Host "Monitor started. CSV: $csvPath"
Write-Host "Set phase file to still_1, move_60s, or still_2: $PhaseFile"
Write-Host "CacheState is an operator label, never inferred. Ctrl+C stops."

try {
    do {
        $now = Get-Date
        $timestamp = $now.ToString('o')
        $elapsed = [math]::Max(0.001, ($now - $previousTime).TotalSeconds)
        $previousTime = $now
        $phase = 'Unmarked'
        if (Test-Path -LiteralPath $PhaseFile) {
            try {
                $candidate = (Get-Content -LiteralPath $PhaseFile -Raw -ErrorAction Stop).Trim()
                if ($candidate -in @('still_1','move_60s','still_2')) { $phase = $candidate }
            } catch {}
        }
        $cpuTotal = Get-CounterValue '\Processor(_Total)\% Processor Time'
        $cpuLogical = @()
        for ($i = 0; $i -lt 8; $i++) {
            $cpuLogical += Get-CounterValue ("\Processor($i)\% Processor Time")
        }
        $ramTotalMB = '?'
        try {
            $os = Get-CimInstance Win32_OperatingSystem
            $ramTotalMB = [math]::Round(([double]$os.TotalVisibleMemorySize * 1KB) / 1MB, 1)
        } catch {}
        $ramAvailable = Get-CounterValue '\Memory\Available Bytes'
        if ($ramAvailable -is [double] -or $ramAvailable -is [int]) { $ramAvailable = [math]::Round($ramAvailable / 1MB, 1) }
        $committed = Get-CounterValue '\Memory\Committed Bytes'
        if ($committed -is [double] -or $committed -is [int]) { $committed = [math]::Round($committed / 1MB, 1) }
        $commitLimit = Get-CounterValue '\Memory\Commit Limit'
        if ($commitLimit -is [double] -or $commitLimit -is [int]) { $commitLimit = [math]::Round($commitLimit / 1MB, 1) }
        $cRead = Get-CounterValue '\LogicalDisk(C:)\Disk Read Bytes/sec'
        $cWrite = Get-CounterValue '\LogicalDisk(C:)\Disk Write Bytes/sec'
        $dRead = Get-CounterValue '\LogicalDisk(D:)\Disk Read Bytes/sec'
        $dWrite = Get-CounterValue '\LogicalDisk(D:)\Disk Write Bytes/sec'
        foreach ($name in @('cRead','cWrite','dRead','dWrite')) {
            $v = Get-Variable -Name $name -ValueOnly
            if ($v -is [double] -or $v -is [int]) { Set-Variable -Name $name -Value ([math]::Round($v / 1MB, 2)) }
        }
        $row = [ordered]@{
            Timestamp=$timestamp; CacheState=$CacheState; Phase=$phase
            CPU_Total_Percent=$cpuTotal
            CPU_Logical0_Percent=$cpuLogical[0]; CPU_Logical1_Percent=$cpuLogical[1]
            CPU_Logical2_Percent=$cpuLogical[2]; CPU_Logical3_Percent=$cpuLogical[3]
            CPU_Logical4_Percent=$cpuLogical[4]; CPU_Logical5_Percent=$cpuLogical[5]
            CPU_Logical6_Percent=$cpuLogical[6]; CPU_Logical7_Percent=$cpuLogical[7]
            RAM_Total_MB=$ramTotalMB; RAM_Available_MB=$ramAvailable
            Memory_Committed_MB=$committed; Memory_CommitLimit_MB=$commitLimit
            C_Read_MBps=$cRead; C_Write_MBps=$cWrite; D_Read_MBps=$dRead; D_Write_MBps=$dWrite
        }
        foreach ($spec in $processSpecs) {
            $key = $spec.Key
            $snap = Get-ProcessSnapshot -Name $spec.Name
            $cpuPct = '?'
            if ($null -ne $snap) {
                if ($previousProcesses.ContainsKey($key)) {
                    $deltaCpu = $snap.CpuSeconds - $previousProcesses[$key].CpuSeconds
                    $cpuPct = [math]::Round(($deltaCpu / $elapsed) / [math]::Max(1,$logicalCpuCount) * 100, 1)
                } else { $cpuPct = 'FirstSample' }
                $previousProcesses[$key] = $snap
                $row[($key + '_PIDs')] = $snap.PIDs
                $row[($key + '_WorkingSet_MB')] = $snap.WorkingSetMB
                $row[($key + '_CPU_Percent')] = $cpuPct
                $row[($key + '_IORead_MB')] = $snap.ReadMB
                $row[($key + '_IOWrite_MB')] = $snap.WrittenMB
            } else {
                $previousProcesses.Remove($key)
                $row[($key + '_PIDs')] = 'NotRunning'
                $row[($key + '_WorkingSet_MB')] = '?'
                $row[($key + '_CPU_Percent')] = '?'
                $row[($key + '_IORead_MB')] = '?'
                $row[($key + '_IOWrite_MB')] = '?'
            }
        }
        $csvLine = ([pscustomobject]$row | ConvertTo-Csv -NoTypeInformation)[1]
        Add-Content -LiteralPath $csvPath -Value $csvLine -Encoding UTF8
        $sampleNumber++
        Write-Host ("{0} | CPU {1}% | RAM available {2} MB | {3} | sample {4}" -f $timestamp,$cpuTotal,$ramAvailable,$phase,$sampleNumber)
        if ($RunOnce) { break }
        Start-Sleep -Seconds 1
    } while ($true)
}
finally {
    Write-Host "Monitor stopped. Samples: $sampleNumber"
    Write-Host "CSV: $csvPath"
}
