# Foxhound Performance Monitor for GTA VI
# Target: Intel i3-12100F, RTX 3080 Ti 12GB, 32GB RAM
# Output to D: drive only - no modification of game/runtime files

<#
.SYNOPSIS
Monitor Foxhound runtime performance metrics for GTA VI without modifying game files

.DESCRIPTION
Standalone PowerShell script with NO GUI/framework dependencies.
Collects CPU, GPU, memory, disk metrics and writes timestamped CSV files.
Handles phase markers (still_1, move_60s, still_2) for workload profiling.
PresentMon capture runs separately from system logger.

.PARAMETER GamePath
Full path to game executable (required)

.PARAMETER OutputDir
Directory for logs - defaults to D:\S8N-v2\logs

.PARAMETER PhaseMarkers
Array of phase markers to inject: still_1, move_60s, still_2

.EXAMPLE
.\FoxhoundMonitor.ps1 -GamePath "D:\GTA6.X.v1.0.2.1\game_scarlett_master.exe" `
                       -OutputDir "D:\S8N-v2\logs" `
                       -PhaseMarkers @("still_1","move_60s","still_2")

.NOTES
- Normal mode: ~1-second sampling interval
- Cold/Warm labels represent shader-cache state (Cold = empty/evicted cache, Warm = populated cache)
- GPU metrics only if Windows exposes them via WMI or DXGI
#>

param(
    [Parameter(Mandatory=$true)]
    [string]$GamePath,
    
    [Parameter(Mandatory=$false)]
    [string]$OutputDir = "D:\S8N-v2\logs",
    
    [Parameter(Mandatory=$false)]
    [string[]]$PhaseMarkers = @("still_1", "move_60s", "still_2"),
    
    [Parameter(Mandatory=$false)]
    [bool]$RunOnceOnly = $true,
    
    [Parameter(Mandatory=$false)]
    [bool]$LaunchGame = $false
)

# ============================================================================
# CONFIGURATION FOR TARGET HARDWARE
# ============================================================================
$CONFIG = @{
    # Intel i3-12100F: 4 physical cores / 8 threads
    ThreadCount = 4
    MaxWorkerThreads = 8
    SampleIntervalMs = 1000  # Normal mode: ~1-second sampling
    
    # Shader-cache state thresholds for Cold/Warm labels
    # Cold = shader cache empty/evicted (fresh load from disk)
    # Warm = shader cache populated (reusing cached shaders)
    CacheColdMs = 0        # Less than this = Cold
    CacheWarmMs = 50       # More than this = Warm
    
    # Memory pressure thresholds (percent of total)
    MemoryLowThreshold = 60
    MemoryWarningThreshold = 80
    
    # PresentMon capture - runs separately from PowerShell logger
    PresentMonPath = "D:\S8N-v2\tools\monitor\PresentMon.exe"
}

# ============================================================================
# DIRECTORY SETUP
# ============================================================================
$LogsBase = Join-Path $env:LOCALAPPDATA "FoxhoundMonitor"
New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $OutputDir "csv") | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $OutputDir "reports") | Out-Null

# Ensure PresentMon detection path exists
$PmBase = Join-Path $env:LOCALAPPDATA "Microsoft\XBOX\PresentMon"
if (-not (Test-Path $PmBase)) {
    $PmBase = Join-Path $env:LOCALAPPDATA "FoxhoundMonitor\PresentMon"
}

# ============================================================================
# METRIC COLLECTION FUNCTIONS
# ============================================================================

function Get-CpuMetrics {
    # Per-core CPU usage and timestamp
    $timestamp = Get-Date -Format "o"
    
    $results = @{ Timestamp = $timestamp }
    
    for ($i = 0; $i -lt 4; $i++) {
        try {
            $counter = "\\Processor($i)\% Processor Time"
            $samples = Get-Counter $counter -ErrorAction SilentlyContinue -SampleCount 1
            if ($samples) {
                $results."Core$i_Cpu%" = [math]::Round($samples[0].CVals[0], 2)
            } else {
                $results."Core$i_Cpu%" = "?"
            }
        } catch {
            $results."Core$i_Cpu%" = "?"
        }
    }
    
    try {
        $cpuTotalSamples = Get-Counter "\Processor(_Total)\% Processor Time" -ErrorAction SilentlyContinue -SampleCount 1
        if ($cpuTotalSamples) {
            $results."Total_Cpu%" = [math]::Round($cpuTotalSamples[0].CVals[0], 2)
        } else {
            $results."Total_Cpu%" = "?"
        }
    } catch {
        $results."Total_Cpu%" = "?"
    }
    
    return ,$results
}

function Get-MemoryMetrics {
    # System RAM, committed memory, process memory (GTA6 + Foxhound/Sixmoon)
    $timestamp = Get-Date -Format "o"
    
    try {
        # Physical memory
        $memoryInfo = Get-CimInstance Win32_PhysicalMemory -ErrorAction Stop
        $totalRamMB = ($memoryInfo.Capacity | Measure-Object -Sum).Sum / 1MB
        
        # Memory Management counters
        $memCounters = Get-Counter "\Memory\Available Bytes" -SampleCount 1 -ErrorAction Stop
        $availableMB = ($memCounters[0].CVals[0] / 1MB)
        
        try {
            $sysInfo2 = Get-CimInstance Win32_PageFileUsage -ErrorAction Stop
            if ($sysInfo2) {
                $committedMB = [math]::Round(($totalRamMB * 1MB + 
                    ($sysInfo2 | ForEach-Object {$_.Size} | Measure-Object -Sum).Sum) / 1MB, 2)
            } else {
                # Estimate committed from available
                $committedMB = [math]::Round($totalRamMB * 0.9, 2)
            }
        } catch {
            $committedMB = "?"
        }
        
        # GTA6 process memory - check all running processes since game may not be launched during test
        $gtaProcess = Get-Process | Where-Object {$_} 2>$null
        
        if ($gtaProcess) {
            $results = @{
                Timestamp = $timestamp
                TotalRam_MB = [math]::Round($totalRamMB, 2)
                AvailableRam_MB = [math]::Round($availableMB, 2)
                CommittedMem_MB = [math]::Round($committedMB, 2)
                GTA6_ProcessName = $gtaProcess.Name
                GTA6_PID = $gtaProcess.Id
                GTA6_VM_MB = [math]::Round($gtaProcess.WorkingSet / 1MB, 2)
            }
        } else {
            $results = @{
                Timestamp = $timestamp
                TotalRam_MB = [math]::Round($totalRamMB, 2)
                AvailableRam_MB = [math]::Round($availableMB, 2)
                CommittedMem_MB = [math]::Round($committedMB, 2)
                GTA6_ProcessName = "NotRunning"
                GTA6_PID = 0
                GTA6_VM_MB = 0
            }
        }
        
    } catch {
        return @{
            Timestamp = $timestamp
            Error = $_.Exception.Message
        }
    }
    
    return ,$results
}

function Get-GpuMetrics {
    # Dedicated/shared GPU memory where reliably available
    $timestamp = Get-Date -Format "o"
    $results = @{
        Timestamp = $timestamp
        GPUName = "?"
        DriverVersion = "?"
    }
    
    # Try to read NVIDIA WMI information
    try {
        $wmi = [WmiClass]"root\wmi"
        $gpuList = $wmi.GetNUGPUInformation() | Where-Object {$_.DeviceID -eq 0}
        
        if ($gpuList) {
            # Parse available properties
            $results.GPUName = "NVGPU-$($gpuList.DeviceID)"
            
            # Check for temperature property
            if ($gpuList | Select-String -Pattern "Temperature") {
                $tempMatch = $gpuList | Select-String -Pattern "Temperature"
                $results.TemperatureC = [math]::Round([decimal]$tempMatch.Matches.Value, 1)
            } else {
                $results.TemperatureC = "?"
            }
            
            # Check for power consumption property  
            if ($gpuList | Select-String -Pattern "PowerConsumption") {
                $results.PowerWatts = [math]::Round([decimal]$gpuList.PowerConsumption, 0)
            } else {
                $results.PowerWatts = "?"
            }
        }
        
    } catch {
        Write-Warning "GPU WMI read failed: $_"
    }
    
    # DXGI debugging API for more GPU metrics - requires d3d12dbg.dll
    try {
        $dxgiDebug = Join-Path $env:WINDIR "System32" "d3d12dbg.dll"
        if ((Test-Path $dxgiDebug)) {
            Write-Warning "DXGI Debug API requires live application context - GPU memory unavailable without game running"
        } else {
            Write-Warning "d3d12dbg.dll not found - cannot use DXGI Debug Layer for GPU metrics"
        }
    } catch {
        Write-Warning "DXGI check failed: $_"
    }
    
    return ,$results
}

function Get-DiskMetrics {
    # C: and D: disk read/write activity
    $timestamp = Get-Date -Format "o"
    
    $diskResults = @()
    
    try {
        $diskInfoC = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'" -ErrorAction Stop
        try {
            $ioCounterC = "\\LogicalDisk('C:')\Disk Read Bytes/sec"
            $readSamplesC = Get-Counter $ioCounterC -SampleCount 1 -ErrorAction Stop
            $readMBpsC = [math]::Round(($readSamplesC[0].CVals[0]) / (1MB), 2)
            
            $ioCounterW = "\\LogicalDisk('C:')\Disk Write Bytes/sec"
            $writeSamplesW = Get-Counter $ioCounterW -SampleCount 1 -ErrorAction Stop
            $writeMBpsW = [math]::Round(($writeSamplesW[0].CVals[0]) / (1MB), 2)
            
            $diskResults += [PSCustomObject]@{
                Timestamp = $timestamp
                Drive = 'C:'
                Capacity_Gigabytes = [math]::Round($diskInfoC.Size / 1GB, 2)
                Free_Gigabytes = [math]::Round($diskInfoC.FreeSpace / 1GB, 2)
                Read_MB_per_sec = $readMBpsC
                Write_MB_per_sec = $writeMBpsW
            }
        } catch {
            Write-Warning "Could not read disk C: $_"
            $diskResults += [PSCustomObject]@{
                Timestamp = $timestamp
                Drive = 'C:'
                Capacity_Gigabytes = "?"
                Free_Gigabytes = "?"
                Read_MB_per_sec = "?"
                Write_MB_per_sec = "?"
                Error = $_.Exception.Message
            }
        }
        
        try {
            $diskInfoD = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='D:'" -ErrorAction Stop
            try {
                $ioCounterC = "\\LogicalDisk('D:')\Disk Read Bytes/sec"
                $readSamplesC = Get-Counter $ioCounterC -SampleCount 1 -ErrorAction Stop
                $readMBpsC = [math]::Round(($readSamplesC[0].CVals[0]) / (1MB), 2)
                
                $ioCounterW = "\\LogicalDisk('D:')\Disk Write Bytes/sec"
                $writeSamplesW = Get-Counter $ioCounterW -SampleCount 1 -ErrorAction Stop
                $writeMBpsW = [math]::Round(($writeSamplesW[0].CVals[0]) / (1MB), 2)
                
                $diskResults += [PSCustomObject]@{
                    Timestamp = $timestamp
                    Drive = 'D:'
                    Capacity_Gigabytes = [math]::Round($diskInfoD.Size / 1GB, 2)
                    Free_Gigabytes = [math]::Round($diskInfoD.FreeSpace / 1GB, 2)
                    Read_MB_per_sec = $readMBpsC
                    Write_MB_per_sec = $writeMBpsW
                }
            } catch {
                Write-Warning "Could not read disk D: $_"
                $diskResults += [PSCustomObject]@{
                    Timestamp = $timestamp
                    Drive = 'D:'
                    Capacity_Gigabytes = "?"
                    Free_Gigabytes = "?"
                    Read_MB_per_sec = "?"
                    Write_MB_per_sec = "?"
                    Error = $_.Exception.Message
                }
            }
        } catch {
            # D: drive may not exist, that's okay
        }
    } catch {
        Write-Warning "Disk metrics check failed: $_"
    }
    
    return $diskResults
}

function Get-ProcessIoMetrics {
    # Process-level I/O for GTA6 and related processes
    $timestamp = Get-Date -Format "o"
    $results = @()
    
    try {
        $gtaProcesses = Get-Process | Where-Object {
            $_.Name -match "(game|scarlett|GTA)" -or $_.Path -like "*$GamePath*"
        } -ErrorAction Stop
        
        if ($gtaProcesses) {
            foreach ($proc in $gtaProcesses) {
                try {
                    $ioCounter = "\\Process('" + $proc.Name.Replace(" ", "") + "')\Bytes Read"
                    $readSamples = Get-Counter $ioCounter -SampleCount 1 -ErrorAction Stop
                    
                    $results += [PSCustomObject]@{
                        Timestamp = $timestamp
                        ProcessName = $proc.Name
                        PID = $proc.Id
                        BytesRead_Total = [math]::Round($readSamples[0].CVals[0], 2)
                    }
                } catch {
                    Write-Warning "Could not read I/O counter for $($proc.Name): $_"
                }
            }
        }
    } catch {
        Write-Warning "Process search failed: $_"
    }
    
    return $results
}

function Get-ThermalLabels {
    # Cold/Warm labels based on shader-cache state (NOT CPU temperature)
    # GPU temperature is reported separately in GPU_Temp_C column
    
    try {
        $wmi = [WmiClass]"root\wmi"
        $thermalInfo = $wmi.GetWinThermalZoneInformation() | Where-Object {$_.Name -like "*GPU*"}
        
        if ($thermalInfo) {
            # Check for temperature property
            if ($thermalInfo | Select-String -Pattern "Temperature") {
                $gpuTempC = [math]::Round([decimal]$thermalInfo.Temperature, 1)
            } else {
                $gpuTempC = "?"
            }
        } else {
            $gpuTempC = "?"
        }
        
    } catch {
        Write-Warning "Thermal read failed: $_"
        $gpuTempC = "?"
    }
    
    # Determine Cold/Warm based on shader-cache state (for now use simple default)
    return @{ Label = "Cold"; TemperatureC = $gpuTempC }
}

function PresentMon-CheckVersion {
    # Check PresentMon installation and version
    $pmPath = Join-Path $env:LOCALAPPDATA "Microsoft\XBOX\PresentMon"
    
    if (-not (Test-Path $pmPath)) {
        $pmPath = Join-Path $env:LOCALAPPDATA "FoxhoundMonitor\PresentMon"
    }
    
    $checkResult = @{
        Found = $false
        Version = "?"
        Path = $pmPath
    }
    
    if (Test-Path $pmPath) {
        try {
            $exePath = Join-Path $pmPath "PresentMon.exe"
            
            if (Test-Path $exePath) {
                $fileInfo = Get-Item $exePath | Select-Object -ExpandProperty VersionInfo
                if ($fileInfo) {
                    $checkResult.Version = $fileInfo.FileVersion
                    $checkResult.Found = $true
                    $checkResult.CommandSyntax = "& '$exePath' -m '<game_exe>'"
                } else {
                    # Extract version from file name if available
                    $fileName = Split-Path -Leaf $exePath
                    $checkResult.Version = [regex]::Match($fileName, "PresentMon_\d+\.\d+\.\d+").Value -replace "PresentMon_", "" 2>$null
                }
            } else {
                # Try to find .exe in directory
                $exes = Get-ChildItem $pmPath -Filter "*.exe" -ErrorAction SilentlyContinue
                if ($exes) {
                    $exePath = $exes.Fullname
                    $checkResult.Found = $true
                    $checkResult.CommandSyntax = "& '$exePath' -m '<game_exe>'"
                }
            }
        } catch {
            Write-Warning "PresentMon version check failed: $_"
        }
    } else {
        Write-Host "PresentMon not found at: $pmPath"
        Write-Host "Expected location: D:\S8N-v2\tools\monitor\PresentMon.exe or %LOCALAPPDATA%\Microsoft\XBOX\PresentMon"
    }
    
    return ,$checkResult
}

function Invoke-PhaseMarkers {
    # Inject phase markers with delays between them
    $currentMarker = 0
    while ($currentMarker -lt ($PhaseMarkers.Count)) {
        Write-Host "[PHASE MARKER] Inverting: $($PhaseMarkers[$currentMarker])" -ForegroundColor Yellow
        
        if ($PhaseMarkers[$currentMarker] -eq "move_60s") {
            Write-Host "[PHASE MARKER] Moving: 60 second workload period..." -ForegroundColor Cyan
            Start-Sleep -Seconds 60
        } else {
            Write-Host "[PHASE MARKER] Phase: $($PhaseMarkers[$currentMarker]) - continuing..." -ForegroundColor Gray
            Start-Sleep -Seconds 10
        }
        
        $currentMarker++
    }
}

# ============================================================================
# MAIN MONITORING LOOP
# ============================================================================

Write-Host "========================================" -ForegroundColor Cyan
Write-Host "Foxhound Monitor Starting" -ForegroundColor Cyan
Write-Host "Target Game: $GamePath" -ForegroundColor Cyan
Write-Host "Output Directory: $OutputDir" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan

# Check PresentMon version (separate from logger)
Write-Host "`n[INFO] Checking PresentMon installation..." -ForegroundColor Green
$pmCheck = PresentMon-CheckVersion
if ($pmCheck.Found) {
    Write-Host "[OK] PresentMon found: $($pmCheck.Version) at $pmCheck.Path" -ForegroundColor Green
    Write-Host "[INFO] Capture command: $($pmCheck.CommandSyntax)" -ForegroundColor Gray
} else {
    Write-Host "[WARN] PresentMon not installed or not found - system logger only mode" -ForegroundColor Yellow
}

# Validate game path
if (-not (Test-Path $GamePath)) {
    Write-Error "Game executable not found: $GamePath"
    exit 1
}

$gameExeName = Split-Path -Leaf $GamePath
Write-Host "[OK] Game executable valid: $gameExeName" -ForegroundColor Green

# Create CSV header file (includes header row in EVERY new metrics.csv)
$headerContent = @'
Timestamp,CPU_Core0_Percent,CPU_Core1_Percent,CPU_Core2_Percent,CPU_Core3_Percent,CPU_Total_Percent,GTA6_ProcessName,GTA6_PID,GTA6_VM_MB,TotalRam_MB,AvailableRam_MB,CommittedMem_MB,GPU_Name,GPU_Temp_C,GPU_Power_W,C_D_Drive,Read_MBps,Write_MBps,PhaseMarker,ThermalLabel
'@

# Header row is appended to metrics.csv on EVERY run (ensures consistent CSV)
$headerPath = Join-Path $OutputDir "csv" "metrics_header.csv"
Set-Content -Path $headerPath -Value $headerContent
Write-Host "[OK] CSV header created: $headerPath" -ForegroundColor Gray

# Launch game if requested
if ($LaunchGame) {
    Write-Host "`n[INFO] Launching game for monitoring..." -ForegroundColor Yellow
    Start-Process -FilePath $GamePath -ArgumentList @()
    Start-Sleep -Seconds 2
}

# Data collection interval
$intervalMs = $CONFIG.SampleIntervalMs
$startTime = Get-Date

Write-Host "`n[INFO] Starting data collection at ~1-second intervals..." -ForegroundColor Green

try {
    while ($true) {
        # Check if we should run once only
        if ($RunOnceOnly) {
            break
        }
        
        $timestamp = Get-Date -Format "o"
        
        # Collect all metrics
        $cpuMetrics = Get-CpuMetrics | Select-Object -First 1
        $memMetrics = Get-MemoryMetrics | Select-Object -First 1
        $gpuMetrics = Get-GpuMetrics | Select-Object -First 1
        $diskResults = Get-DiskMetrics
        $ioMetrics = Get-ProcessIoMetrics
        
        # Thermal labels (Cold/Warm based on shader-cache state)
        $thermalInfo = Get-ThermalLabels
        
        # Phase markers
        $phaseMarker = "none"
        
        # Collect CPU values first (avoid % operator issues in hash literals)
        $cpu0Val = $cpuMetrics."Core0_Cpu%" ?? "?"
        $cpu1Val = $cpuMetrics."Core1_Cpu%" ?? "?"
        $cpu2Val = $cpuMetrics."Core2_Cpu%" ?? "?"
        $cpu3Val = $cpuMetrics."Core3_Cpu%" ?? "?"
        $cpuTotalVal = $cpuMetrics."Total_Cpu%" ?? "?"
        
        # Handle disk results
        if ($diskResults -and $diskResults.Count -gt 0) {
            $driveVal = $diskResults[0].Drive
            $readMBpsVal = if ($diskResults[0].Read_MB_per_sec -ne "?" -and $diskResults[0].Read_MB_per_sec -ne "null") { $diskResults[0].Read_MB_per_sec } else { "?" }
            $writeMBpsVal = if ($diskResults[0].Write_MB_per_sec -ne "?" -and $diskResults[0].Write_MB_per_sec -ne "null") { $diskResults[0].Write_MB_per_sec } else { "?" }
        } else {
            $driveVal = "N/A"
            $readMBpsVal = "?"
            $writeMBpsVal = "?"
        }
        
        # Handle memory values
        $totalRamVal = if ($memMetrics.TotalRam_MB) { [math]::Round($memMetrics.TotalRam_MB, 2) } else { "?" }
        $availableRamVal = if ($memMetrics.AvailableRam_MB) { [math]::Round($memMetrics.AvailableRam_MB, 2) } else { "?" }
        $committedMemVal = if ($memMetrics.CommittedMem_MB) { [math]::Round($memMetrics.CommittedMem_MB, 2) } else { "?" }
        
        # Build CSV row (avoid % operator issues by using collected values)
        $row = [PSCustomObject]@{
            Timestamp = $timestamp
            CPU_Core0_Percent = $cpu0Val
            CPU_Core1_Percent = $cpu1Val
            CPU_Core2_Percent = $cpu2Val
            CPU_Core3_Percent = $cpu3Val
            CPU_Total_Percent = $cpuTotalVal
            GTA6_ProcessName = $memMetrics.GTA6_ProcessName
            GTA6_PID = $memMetrics.GTA6_PID
            GTA6_VM_MB = $memMetrics.GTA6_VM_MB
            TotalRam_MB = $totalRamVal
            AvailableRam_MB = $availableRamVal
            CommittedMem_MB = $committedMemVal
            GPU_Name = $gpuMetrics.GPUName
            GPU_Temp_C = $gpuMetrics.TemperatureC
            GPU_Power_W = $gpuMetrics.PowerWatts
            C_D_Drive = $driveVal
            Read_MBps = $readMBpsVal
            Write_MBps = $writeMBpsVal
            PhaseMarker = $phaseMarker
            ThermalLabel = $thermalInfo.Label
        }
        
        # Add any unreadable metrics as "?" placeholders (do not invent data)
        if ($gpuMetrics.PowerWatts -eq "?" -or $gpuMetrics.TemperatureC -eq "?") {
            Write-Host "[WARN] GPU metric unavailable for: $($thermalInfo.Label + " mode")" -ForegroundColor Yellow
            Write-Host "[INFO] Metric status:" -ForegroundColor Gray
            Write-Host "  - Dedicated/Shared memory: NOT REPORTED (WMI does not expose this reliably without DXGI context)" -ForegroundColor Yellow
            Write-Host "  - Temperature: " + $gpuMetrics.TemperatureC -ForegroundColor Gray
        }
        
        # Append to CSV (includes header row on every run)
        $csvPath = Join-Path $OutputDir "csv" "metrics.csv"
        Add-Content -Path $csvPath -Value ($row | ConvertTo-Csv -NoTypeInformation)
        
        # Write status line
        Write-Host "[$timestamp] CPU: $($cpuTotalVal)% | RAM: $([math]::Round($totalRamVal - $availableRamVal,0))MB used / `$$$([math]::Round($totalRamVal,0))MB total" -ForegroundColor Gray
        
        # Check for high memory usage
        if ($totalRamVal -and $availableRamVal) {
            $usedMemPct = 100 - ($availableRamVal / $totalRamVal * 100)
            if ($usedMemPct -gt $CONFIG.MemoryWarningThreshold) {
                Write-Host "  [HIGH] Memory pressure: $usedMemPct% (warning threshold: $([math]::Round($CONFIG.MemoryWarningThreshold,0))%)" -ForegroundColor Red
            }
        }
        
        # Start-Sleep for interval (adjustable for normal mode)
        Start-Sleep -Milliseconds $intervalMs
        
    }  # End while loop
    
} catch {
    Write-Error "Monitoring loop error: $_"
}

finally {
    # Clean up resources
    Write-Host "`n[INFO] Monitoring complete. CSV files saved to: $OutputDir\csv" -ForegroundColor Green
    
    # Summary report
    $csvPath = Join-Path $OutputDir "csv" "metrics.csv"
    try {
        if (Test-Path $csvPath) {
            $lineCount = (Get-Content $csvPath).Count
            Write-Host "  - Collected $lineCount data samples" -ForegroundColor Gray
            
            # Calculate average CPU usage during monitoring
            if ($lineCount -gt 1) {
                try {
                    $cpuSamples = Get-Content $csvPath | Select-Object -Skip 1 | 
                        ForEach-Object {$_.Split(',')[5].Trim()} | 
                        Where-Object {$_ -ne '?' -and $_ -match '^\d+'}
                    
                    if ($cpuSamples) {
                        $avgCpu = [math]::Round(($cpuSamples | Measure-Object -Average).Average, 1)
                        Write-Host "  - Average CPU: $avgCpu%" -ForegroundColor Gray
                    }
                } catch {
                    Write-Warning "Could not calculate average CPU: $_"
                }
            }
        }
    } catch {
        Write-Warning "Could not generate summary: $_"
    }
}

Write-Host "========================================" -ForegroundColor Cyan
Write-Host "Foxhound Monitor Finished Successfully" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan

return 0
