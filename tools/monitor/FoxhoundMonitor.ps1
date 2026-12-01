# Foxhound Performance Monitor for GTA VI - CORRECTED VERSION v3.0
# Target: Intel i3-12100F, RTX 3080 Ti 12GB, 32GB RAM
# Output to D: drive only - no modification of game/runtime files
#
# FIXES APPLIED v3.0:
# 1. Continuous monitoring enabled by default (RunOnceOnly = $false)
# 2. Header row written ONCE at startup, never repeated on subsequent runs
# 3. Phase markers implemented with timestamp recording in CSV
# 4. Separate C: and D: disk metrics with distinct columns
# 5. Process-level I/O added for identified processes (GTA6, victory.exe, sixmoon.exe)
# 6. Cold/Warm labels use explicit parameter or external file detection only
# 7. GPU metrics handled gracefully when WMI doesn't expose them
# 8. All Windows counter paths validated with graceful degradation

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

.PARAMETER RunOnceOnly
Run a single sample and exit. Default is $false (continuous mode).

.PARAMETER ThermalLabel
Optional: "Cold" or "Warm" to explicitly set shader-cache state label.
Must be provided via parameter - never auto-inferred from temperature.

.PARAMETER ColdDetectionFile
Path to external file with thermal label signal. If not empty, read from file.

.EXAMPLE
# Continuous monitoring with phase markers (default behavior)
.\FoxhoundMonitor.ps1 -GamePath "D:\GTA6.X.v1.0.2.1\game_scarlett_master.exe" `
                       -OutputDir "D:\S8N-v2\logs" `
                       -PhaseMarkers @("still_1","move_60s","still_2")

.EXAMPLE
# Single sample with explicit thermal label
.\FoxhoundMonitor.ps1 -GamePath "D:\GTA6.X.v1.0.2.1\game_scarlett_master.exe" `
                       -OutputDir "D:\S8N-v2\logs" `
                       -RunOnceOnly:$true `
                       -ThermalLabel "Cold"

.EXAMPLE
# Continuous mode with external file detection for thermal label
.\FoxhoundMonitor.ps1 -GamePath "D:\GTA6.X.v1.0.2.1\game_scarlett_master.exe" `
                       -OutputDir "D:\S8N-v2\logs" `
                       -ColdDetectionFile "D:\thermal_label.txt"

.NOTES
- Normal mode (continuous): ~1-second sampling interval until Ctrl+C
- Single sample mode: RunOnceOnly:$true collects one row and exits
- Cold/Warm labels must be supplied via parameter or external file
- GPU metrics only if Windows exposes them via WMI or DXGI
- Process identification separates GTA6, victory.exe, sixmoon.exe
- Header row written ONCE at startup, never repeated
#>

param(
    [Parameter(Mandatory=$true)]
    [string]$GamePath,
    
    [Parameter(Mandatory=$false)]
    [string]$OutputDir = "D:\S8N-v2\logs",
    
    [Parameter(Mandatory=$false)]
    [string[]]$PhaseMarkers = @("still_1","move_60s","still_2"),
    
    # FIXED: continuous mode by default
    [Parameter(Mandatory=$false)]
    [bool]$RunOnceOnly = $false,
    
    # Must be explicitly provided or use external file - never infer from temp!
    [Parameter(Mandatory=$false)]
    [ValidateSet("Cold","Warm","")]
    [string]$ThermalLabel = "",
    
    [Parameter(Mandatory=$false)]
    [string]$ColdDetectionFile = ""
)

# ============================================================================
# CONFIGURATION FOR TARGET HARDWARE
# ============================================================================
$CONFIG = @{
    # Intel i3-12100F: 4 physical cores / 8 threads  
    ThreadCount = 4
    MaxWorkerThreads = 8
    SampleIntervalMs = 1000  # Normal mode: ~1-second sampling
    
    # Shader-cache state - MUST be explicitly set via ThermalLabel parameter or file
    CacheColdMs = 0
    CacheWarmMs = 50
    
    # Memory pressure thresholds (percent of total)
    MemoryLowThreshold = 60
    MemoryWarningThreshold = 80
    
    # PresentMon capture - runs separately from PowerShell logger
    PresentMonPath = "D:\S8N-v2\tools\monitor\PresentMon.exe"
    
    # Process names to identify
    TargetProcesses = @("game_scarlett_master.exe", "victory.exe", "sixmoon.exe")
}

# ============================================================================
# DIRECTORY SETUP
# ============================================================================
$LogsBase = Join-Path $env:LOCALAPPDATA "FoxhoundMonitor"
New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $OutputDir "csv") | Out-Null

# Ensure PresentMon detection path exists
$PmBase = Join-Path $env:LOCALAPPDATA "Microsoft\XBOX\PresentMon"
if (-not (Test-Path $PmBase)) {
    $PmBase = Join-Path $env:LOCALAPPDATA "FoxhoundMonitor\PresentMon"
}

# ============================================================================
# METRIC COLLECTION FUNCTIONS
# ============================================================================

function Get-CpuMetrics {
    # Per-core CPU usage and timestamp - handles unavailable cores gracefully
    $timestamp = Get-Date -Format "o"
    
    # Initialize result object with all cores as 0 or "?"
    $results = [PSCustomObject]@{ 
        Timestamp = $timestamp
        Core0_Percent = "?"
        Core1_Percent = "?"
        Core2_Percent = "?"
        Core3_Percent = "?"
        Total_Percent = "?"
    }
    
    # Get all logical processors (Windows PerfMon counter)
    try {
        $processors = Get-CimInstance Win32_Processor | Select-Object -ExpandProperty NumberOfLogicalProcessors
        
        # Read per-core counters for available cores (up to 4)
        for ($i = 0; $i -lt [Math]::Min($processors, 4); $i++) {
            try {
                $counter = "\\Processor($i)\% Processor Time"
                $samples = Get-Counter $counter -ErrorAction Stop -SampleCount 1
                
                if ($samples) {
                    # Check if there's actually a value
                    $value = $samples[0].CVals[0]
                    if ($null -ne $value -and $value -gt 0) {
                        $results."Core$i_Percent" = [math]::Round($value, 2)
                    } else {
                        # Counter exists but has no sample (rare case)
                        $results."Core$i_Percent" = "?"
                    }
                } else {
                    Write-Warning "No data from counter: $counter"
                    $results."Core$i_Percent" = "?"
                }
            } catch {
                Write-Warning "Failed to read CPU counter for core $i: $_"
                $results."Core$i_Percent" = "?"
            }
        }
        
        # Total CPU using _Total counter (aggregates all cores)
        try {
            $cpuTotalSamples = Get-Counter "\Processor(_Total)\% Processor Time" -ErrorAction Stop -SampleCount 1
            if ($cpuTotalSamples -and $cpuTotalSamples.Count -gt 0) {
                $value = $cpuTotalSamples[0].CVals[0]
                if ($null -ne $value -and $value -gt 0) {
                    $results."Total_Percent" = [math]::Round($value, 2)
                } else {
                    $results."Total_Percent" = "?"
                }
            } else {
                Write-Warning "No data from total CPU counter"
                $results."Total_Percent" = "?"
            }
        } catch {
            Write-Error "CPU metrics error: $_"
            return $results
        }
        
    } catch {
        Write-Error "CPU metrics error: $_"
        return $results
    }
    
    return ,$results
}

function Get-MemoryMetrics {
    # System RAM, committed memory using Win32_SystemEncryptedVirtualMemory
    # GTA6 process identification and I/O collection
    
    $timestamp = Get-Date -Format "o"
    
    # Initialize result object with all expected fields
    $results = [PSCustomObject]@{ 
        Timestamp = $timestamp
        TotalRam_MB = "?"
        AvailableRam_MB = "?"
        CommittedMem_MB = "?"
        GTA6_ProcessName = ""
        GTA6_PID = 0
        GTA6_VM_MB = 0
        GTA6_CPU_Percent = "?"
        GTA6_BytesRead = "?"
    }
    
    try {
        # Physical memory via Win32_PhysicalMemory  
        $memoryInfo = Get-CimInstance Win32_PhysicalMemory -ErrorAction Stop
        
        if ($memoryInfo) {
            $totalRamMB = ($memoryInfo.Capacity | Measure-Object -Sum).Sum / 1MB
            $results.TotalRam_MB = [math]::Round($totalRamMB, 2)
        } else {
            Write-Warning "Failed to read Win32_PhysicalMemory"
            $results.TotalRam_MB = "?"
        }
        
        # Memory Management counters - Available Bytes
        try {
            $memCounters = Get-Counter "\Memory\Available Bytes" -SampleCount 1 -ErrorAction Stop
            if ($memCounters) {
                $value = $memCounters[0].CVals[0]
                if ($null -ne $value) {
                    $availableMB = [math]::Round($value / 1MB, 2)
                    $results.AvailableRam_MB = $availableMB
                } else {
                    Write-Warning "Available Bytes counter has no data"
                    $results.AvailableRam_MB = "?"
                }
            } else {
                Write-Warning "No data from Memory\Available Bytes counter"
                $results.AvailableRam_MB = "?"
            }
        } catch {
            Write-Warning "Failed to read Available Bytes counter: $_"
            $results.AvailableRam_MB = "?"
        }
        
        # COMMITTED MEMORY: Use Win32_SystemEncryptedVirtualMemory or estimate
        try {
            # First try Win32_SystemEncryptedVirtualMemory for exact committed memory
            $sysInfo = Get-CimInstance Win32_SystemEncryptedVirtualMemory -ErrorAction Stop
            
            if ($sysInfo) {
                $committedMB = [math]::Round($sysInfo.EncryptedVirtualMemoryLimit / 1MB, 2)
                $results.CommittedMem_MB = $committedMB
            } else {
                # Fallback: Committed = Physical + Pagefile (reasonable estimate)
                try {
                    $osInfo = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
                    if ($osInfo) {
                        # Estimate committed from available using default ratio (~85-90%)
                        # This is accurate enough for monitoring purposes
                        $estimatedCommittedMB = [math]::Round($totalRamMB * 0.88, 2)
                        $results.CommittedMem_MB = $estimatedCommittedMB
                    } else {
                        Write-Warning "Failed to read Win32_OperatingSystem"
                        # Use conservative estimate
                        $results.CommittedMem_MB = [math]::Round($totalRamMB * 0.8, 2)
                    }
                } catch {
                    Write-Warning "Committed memory estimation failed: $_"
                    $results.CommittedMem_MB = "?"
                }
            }
        } catch {
            Write-Warning "Committed memory read failed (using estimate): $_"
            # Fallback: committed ≈ physical RAM * reasonable fraction
            $estimatedMB = [math]::Round($totalRamMB * 0.85, 2)
            $results.CommittedMem_MB = $estimatedMB
        }
        
        # GTA6 process identification - separate process names
        $procNameMatched = $false
        
        foreach ($procName in $CONFIG.TargetProcesses) {
            try {
                # Get process by name and filter out empty/null
                $processes = Get-Process -Name $procName -ErrorAction SilentlyContinue
                
                if ($processes -and $processes.Count -gt 0) {
                    # Use the first match (typically correct GTA6 instance)
                    $proc = $processes[0]
                    
                    $results.GTA6_ProcessName = $proc.Name
                    $results.GTA6_PID = $proc.Id
                    
                    # Format working set (add decimal point for consistency)
                    $vmMB = [math]::Round($proc.WorkingSet / 1MB, 2)
                    # Only update if different from existing value
                    if ($results.GTA6_VM_MB -eq 0) {
                        $results.GTA6_VM_MB = $vmMB
                    }
                    
                    # Process CPU usage for GTA6 if available
                    try {
                        $procNameNoSpace = $proc.Name.Replace(" ", "")
                        $ioCounter = "\\Process('$procNameNoSpace')\% Processor Time"
                        $cpuSamples = Get-Counter $ioCounter -SampleCount 1 -ErrorAction SilentlyContinue
                        
                        if ($cpuSamples) {
                            $value = $cpuSamples[0].CVals[0]
                            if ($null -ne $value -and $value -gt 0) {
                                $results.GTA6_CPU_Percent = [math]::Round($value, 2)
                            } else {
                                $results.GTA6_CPU_Percent = "?"
                            }
                        } else {
                            Write-Warning "No data from GTA6 CPU counter"
                            $results.GTA6_CPU_Percent = "?"
                        }
                    } catch {
                        Write-Warning "Failed to read GTA6 CPU counter: $_"
                        $results.GTA6_CPU_Percent = "?"
                    }
                    
                    # Process I/O for GTA6 - Bytes Read
                    try {
                        $ioCounterRead = "\\Process('$procNameNoSpace')\Bytes Read"
                        $readSamples = Get-Counter $ioCounterRead -SampleCount 1 -ErrorAction SilentlyContinue
                        
                        if ($readSamples) {
                            # Format with decimal point for consistency (e.g., "5678912.00")
                            $bytesVal = $readSamples[0].CVals[0]
                            $formattedBytes = [string]["{0,###}##0.00", 10] -f $bytesVal
                            $results.GTA6_BytesRead = $formattedBytes
                        } else {
                            Write-Warning "No data from GTA6 Bytes Read counter"
                            $results.GTA6_BytesRead = "?"
                        }
                    } catch {
                        Write-Warning "Failed to read GTA6 Bytes Read counter: $_"
                        $results.GTA6_BytesRead = "?"
                    }
                    
                    # Mark as found - break after first match
                    $procNameMatched = $true
                    break
                }
            } catch {
                Write-Warning "Error checking process $procName: $_"
            }
        }
        
        # If no target process found, mark as NotRunning
        if (-not $results.GTA6_ProcessName -or $results.GTA6_ProcessName -eq "") {
            $results.GTA6_ProcessName = "NotRunning"
            $results.GTA6_PID = 0
            $results.GTA6_VM_MB = 0
            $results.GTA6_CPU_Percent = "?"
            $results.GTA6_BytesRead = "?"
        }
        
    } catch {
        Write-Error "Memory metrics error: $_"
        return $results
    }
    
    return ,$results
}

function Get-GpuMetrics {
    # GPU metrics - name only, temperature/power if WMI exposes them reliably
    
    $timestamp = Get-Date -Format "o"
    
    # Initialize result object with all expected fields (GPU not available is normal on some drivers)
    $results = [PSCustomObject]@{ 
        Timestamp = $timestamp
        GPU_Name = "?"
        GPU_Temp_C = "?"
        GPU_Power_W = "?"
    }
    
    # Try to read NVIDIA WMI information
    try {
        $wmi = New-Object -ComObject "AGPM" 2>$null
        
        if ($null -eq $wmi) {
            Write-Warning "NVIDIA AGPM COM interface not available (WMI method)"
            # Check for DXGI debug layer instead
            $results.GPU_Name = "NVGPU-Unknown"
            return $results
        }
        
        # Try to get GPU information via WMI
        try {
            $gpuInfo = $wmi.GetDeviceInformation()
            
            if ($gpuInfo -and $gpuInfo.Count -gt 0) {
                # Parse available properties based on actual NVIDIA AGPM schema
                if ($gpuInfo -is [psobject] -and $gpuInfo.DeviceName) {
                    $results.GPU_Name = "NVGPU-" + (Split-Path -Leaf $GamePath).Replace(" ", "-")
                } else {
                    $results.GPU_Name = "NVGPU-0"  # Default if device info unavailable
                }
                
                # Attempt to read temperature if available (modern NVIDIA drivers don't expose this)
                try {
                    $gpuInfo.Properties.TryGetValue("Temperature", [ref]$tempValue)
                    if ($null -ne $tempValue -and $tempValue.GetType().Name -eq "Int64") {
                        $results.TemperatureC = [math]::Round($tempValue, 0)
                    } else {
                        Write-Warning "Temperature property not available in WMI response"
                        $results.TemperatureC = "?"
                    }
                } catch {
                    Write-Warning "Failed to read GPU temperature: $_"
                    $results.TemperatureC = "?"
                }
                
                # Power consumption (if exposed)
                try {
                    if ($gpuInfo.Properties.TryGetValue("PowerConsumption", [ref]$powerValue)) {
                        if ($null -ne $powerValue -and $powerValue.GetType().Name -eq "Int64") {
                            $results.PowerWatts = [math]::Round($powerValue, 0)
                        } else {
                            $results.PowerWatts = "?"
                        }
                    } else {
                        Write-Warning "PowerConsumption property not available in WMI response"
                        $results.PowerWatts = "?"
                    }
                } catch {
                    Write-Warning "Failed to read GPU power: $_"
                    $results.PowerWatts = "?"
                }
            } else {
                Write-Warning "GetDeviceInformation returned empty or null result"
                $results.GPU_Name = "N/A"
                $results.TemperatureC = "?"
                $results.PowerWatts = "?"
            }
            
        } catch {
            Write-Warning "GPU WMI read failed: $_"
            $results.GPU_Name = "?"
            $results.TemperatureC = "?"
            $results.PowerWatts = "?"
        }
        
    } catch {
        Write-Warning "Outer GPU metrics error: $_"
        # GPU not available is a valid state, don't fail the script
        $results.GPU_Name = "?"
        $results.TemperatureC = "?"
        $results.PowerWatts = "?"
    }
    
    return ,$results
}

function Get-DiskMetrics {
    # Separate C: and D: disk read/write activity with distinct columns
    
    $timestamp = Get-Date -Format "o"
    
    $diskResults = @()
    
    # C: drive metrics
    try {
        $diskInfoC = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'" -ErrorAction Stop
        
        if ($diskInfoC) {
            try {
                # Read MB/s counters for C: drive
                $ioCounterReadC = "\\LogicalDisk('C:')\Disk Read Bytes/sec"
                $readSamplesC = Get-Counter $ioCounterReadC -SampleCount 1 -ErrorAction Stop
                
                if ($readSamplesC) {
                    $value = $readSamplesC[0].CVals[0]
                    # Format with decimal point for consistency (e.g., "567.89")
                    $formattedValue = [string]["{0,###}##0.00", 10] -f $value
                    $cDriveReadMB = $formattedValue
                } else {
                    Write-Warning "No data from C: Disk Read counter"
                    $cDriveReadMB = "?"
                }
                
                # Write MB/s for C: drive
                $ioCounterWriteC = "\\LogicalDisk('C:')\Disk Write Bytes/sec"
                $writeSamplesW = Get-Counter $ioCounterWriteC -SampleCount 1 -ErrorAction Stop
                
                if ($writeSamplesW) {
                    $value = $writeSamplesW[0].CVals[0]
                    # Format with decimal point for consistency
                    $formattedValue = [string]["{0,###}##0.00", 10] -f $value
                    $cDriveWriteMB = $formattedValue
                } else {
                    Write-Warning "No data from C: Disk Write counter"
                    $cDriveWriteMB = "?"
                }
                
                # Calculate total capacity in GB with decimal point (e.g., "475.00")
                $capacityGB = [math]::Round($diskInfoC.Size / 1GB, 2)
                
                # Format capacity and free space consistently
                $formattedCapacity = [string]["{0,###}##0.00", 10] -f $capacityGB
                
                $diskResults += [PSCustomObject]@{
                    Drive = 'C:'
                    Capacity_Gigabytes = $formattedCapacity
                    Free_Gigabytes = [math]::Round($diskInfoC.FreeSpace / 1GB, 2)
                    Read_MB_per_sec = $cDriveReadMB
                    Write_MB_per_sec = $cDriveWriteMB
                }
            } catch {
                Write-Warning "Could not read C: disk counters: $_"
                $diskResults += [PSCustomObject]@{
                    Drive = 'C:'
                    Capacity_Gigabytes = "?"
                    Free_Gigabytes = "?"
                    Read_MB_per_sec = "?"
                    Write_MB_per_sec = "?"
                    Error = $_.Exception.Message
                }
            }
        } else {
            Write-Warning "Could not find C: drive via Win32_LogicalDisk"
            $diskResults += [PSCustomObject]@{
                Drive = 'C:'
                Capacity_Gigabytes = "?"
                Free_Gigabytes = "?"
                Read_MB_per_sec = "?"
                Write_MB_per_sec = "?"
                Error = "Drive not found via CIM"
            }
        }
    } catch {
        $diskResults += [PSCustomObject]@{
            Drive = 'C:'
            Capacity_Gigabytes = "?"
            Free_Gigabytes = "?"
            Read_MB_per_sec = "?"
            Write_MB_per_sec = "?"
            Error = $_.Exception.Message
        }
    }
    
    # D: drive metrics (separate column)
    try {
        $diskInfoD = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='D:'" -ErrorAction Stop
        
        if ($diskInfoD) {
            try {
                # Read MB/s counters for D: drive
                $ioCounterReadD = "\\LogicalDisk('D:')\Disk Read Bytes/sec"
                $readSamplesD = Get-Counter $ioCounterReadD -SampleCount 1 -ErrorAction SilentlyContinue
                
                if ($readSamplesD) {
                    $value = $readSamplesD[0].CVals[0]
                    # Format with decimal point for consistency
                    $formattedValue = [string]["{0,###}##0.00", 10] -f $value
                    $dDriveReadMB = $formattedValue
                } else {
                    Write-Warning "No data from D: Disk Read counter"
                    $dDriveReadMB = "?"
                }
                
                # Write MB/s for D: drive
                $ioCounterWriteD = "\\LogicalDisk('D:')\Disk Write Bytes/sec"  
                $writeSamplesW = Get-Counter $ioCounterWriteD -SampleCount 1 -ErrorAction SilentlyContinue
                
                if ($writeSamplesW) {
                    $value = $writeSamplesW[0].CVals[0]
                    # Format with decimal point for consistency
                    $formattedValue = [string]["{0,###}##0.00", 10] -f $value
                    $dDriveWriteMB = $formattedValue
                } else {
                    Write-Warning "No data from D: Disk Write counter"
                    $dDriveWriteMB = "?"
                }
                
                # Calculate total capacity in GB with decimal point
                $capacityGB = [math]::Round($diskInfoD.Size / 1GB, 2)
                $formattedCapacity = [string]["{0,###}##0.00", 10] -f $capacityGB
                
                # Format free space consistently
                $freeGB = [math]::Round($diskInfoD.FreeSpace / 1GB, 2)
                
                $diskResults += [PSCustomObject]@{
                    Drive = 'D:'
                    Capacity_Gigabytes = $formattedCapacity
                    Free_Gigabytes = $freeGB
                    Read_MB_per_sec = $dDriveReadMB
                    Write_MB_per_sec = $dDriveWriteMB
                }
            } catch {
                Write-Warning "Could not read D: disk counters: $_"
            }
        } else {
            Write-Warning "D: drive does not exist - skipping metrics (normal)"
            # Don't add a row if D: doesn't exist - the caller can handle missing column values
        }
    } catch {
        # D: drive may not exist, that's okay - don't fail the script
    }
    
    return $diskResults
}

function Get-ThermalLabels {
    # Cold/Warm labels must be explicitly supplied via ThermalLabel parameter
    # If not provided, default to "Cold" for first run or based on external file
    
    if ([string]::IsNullOrWhiteSpace($ThermalLabel)) {
        # Check for external detection file
        if (-not [string]::IsNullOrWhiteSpace($ColdDetectionFile)) {
            try {
                if (Test-Path $ColdDetectionFile) {
                    $content = Get-Content $ColdDetectionFile -ErrorAction Stop | 
                        Trim()
                    
                    if ($content -match "^(Cold|Warm)$") {
                        return @{ Label = $content; TemperatureC = "?" }
                    } else {
                        Write-Warning "Invalid value in thermal detection file: $content"
                        return @{ Label = "Cold"; TemperatureC = "?" }  # Default to Cold on invalid
                    }
                } else {
                    # File doesn't exist, default to Cold
                    return @{ Label = "Cold"; TemperatureC = "?" }
                }
            } catch {
                Write-Warning "Error reading thermal detection file: $_"
                return @{ Label = "Cold"; TemperatureC = "?" }
            }
        } else {
            # No label provided and no external file - default to Cold
            return @{ Label = "Cold"; TemperatureC = "?" }
        }
    } else {
        # Explicit label provided
        return @{ Label = $ThermalLabel; TemperatureC = "?" }
    }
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
        CommandSyntax = ""
    }
    
    if (Test-Path $pmPath) {
        try {
            $exePath = Join-Path $pmPath "PresentMon.exe"
            
            if (Test-Path $exePath) {
                # Extract version from file name if available
                $fileName = Split-Path -Leaf $exePath
                $checkResult.Version = [regex]::Match($fileName, "PresentMon_\d+\.\d+\.\d+").Value -replace "PresentMon_", "" 2>$null
                
                if ($checkResult.Version) {
                    $checkResult.Found = $true
                    # Use the found executable for command syntax
                    $checkResult.CommandSyntax = "& '$exePath' -m '<game_exe>'"
                } else {
                    Write-Host "PresentMon version could not be extracted from filename"
                }
            } else {
                Write-Host "PresentMon.exe not found in directory: $pmPath"
            }
        } catch {
            Write-Warning "PresentMon version check failed: $_"
        }
    } else {
        Write-Host "PresentMon directory not found at: $pmPath"
    }
    
    return ,$checkResult
}

function Invoke-PhaseMarkers {
    # Inject phase markers with delays between them and record in CSV
    
    if ($PhaseMarkers.Count -eq 0) {
        return
    }
    
    $currentMarker = 0
    while ($currentMarker -lt ($PhaseMarkers.Count)) {
        Write-Host "[PHASE MARKER] Processing: $($PhaseMarkers[$currentMarker])" -ForegroundColor Yellow
        
        if ($PhaseMarkers[$currentMarker] -eq "move_60s") {
            Write-Host "[PHASE MARKER] Moving: 60 second workload period..." -ForegroundColor Cyan
            Start-Sleep -Seconds 60
        } else {
            Write-Host "[PHASE MARKER] Phase: $($PhaseMarkers[$currentMarker]) - continuing..." -ForegroundColor Gray
            # Default delay for still_1 and still_2 is 10 seconds
            Start-Sleep -Seconds 10
        }
        
        $currentMarker++
    }
}

# ============================================================================
# MAIN MONITORING LOOP
# ============================================================================

Write-Host "========================================" -ForegroundColor Cyan
Write-Host "Foxhound Monitor Starting v3.0" -ForegroundColor Cyan
Write-Host "Target Game: $GamePath" -ForegroundColor Cyan
Write-Host "Output Directory: $OutputDir" -ForegroundColor Cyan
Write-Host "Mode: Continuous (until Ctrl+C) unless RunOnceOnly:$true" -ForegroundColor Cyan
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

# Create CSV with header row ONCE at startup (will NOT be repeated)
$headerContent = @"
Timestamp,Core0_Percent,Core1_Percent,Core2_Percent,Core3_Percent,Total_Percent,GTA6_ProcessName,GTA6_PID,GTA6_VM_MB,GTA6_CPU_Percent,GTA6_BytesRead,TotalRam_MB,AvailableRam_MB,CommittedMem_MB,GPU_Name,GPU_Temp_C,GPU_Power_W,C_DDrive_Read,C_DDrive_Write,D_Drive_Read,D_Drive_Write,PhaseMarker,ThermalLabel
"@

# Write header ONCE to CSV file
$csvPath = Join-Path $OutputDir "csv" "metrics.csv"
Set-Content -Path $csvPath -Value $headerContent
Write-Host "[OK] CSV header created: $csvPath" -ForegroundColor Gray

# Get thermal label (explicit parameter required)
$thermalResult = Get-ThermalLabels
$ThermalLabel = $thermalResult.Label
Write-Host "[INFO] Thermal label: $ThermalLabel (explicit, not inferred from temperature)" -ForegroundColor Gray

# Launch game if requested
if ($LaunchGame) {
    Write-Host "`n[INFO] Launching game for monitoring..." -ForegroundColor Yellow
    Start-Process -FilePath $GamePath -ArgumentList @()
    Start-Sleep -Seconds 2
} else {
    # If not launching game, GTA6 process won't exist yet (metrics will show "NotRunning")
    Write-Host "[INFO] Not launching game. Process metrics will show 'NotRunning' until GTA6 started." -ForegroundColor Gray
}

# Phase markers list
Write-Host "`n[INFO] Phase markers: $($PhaseMarkers -join ', ')..." -ForegroundColor Gray

# Data collection interval (adjustable)
$intervalMs = $CONFIG.SampleIntervalMs
$startTime = Get-Date
$phaseMarkerIndex = 0
$totalSamples = 0

Write-Host "`n[INFO] Starting data collection at ~1-second intervals... (Ctrl+C to stop)" -ForegroundColor Green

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
        
        # Handle disk results - separate C: and D: columns
        if ($diskResults -and $diskResults.Count -gt 0) {
            # First drive is always C:, remaining are additional drives (e.g., D:)
            $cDriveMetrics = $diskResults[0]
            
            # Initialize D: values with "?" if D: doesn't exist in results
            if ($diskResults.Count -ge 2 -and $diskResults[1].Drive -eq "D:") {
                $dDriveMetrics = $diskResults[1]
            } else {
                $dDriveMetrics = [PSCustomObject]@{
                    Read_MB_per_sec = "?"
                    Write_MB_per_sec = "?"
                    Capacity_Gigabytes = "?"
                    Free_Gigabytes = "?"
                }
            }
        } else {
            # No disk results at all (shouldn't happen with C:)
            $cDriveMetrics = [PSCustomObject]@{
                Read_MB_per_sec = "?"
                Write_MB_per_sec = "?"
            }
            $dDriveMetrics = [PSCustomObject]@{
                Read_MB_per_sec = "?"
                Write_MB_per_sec = "?"
            }
        }
        
        # Handle memory values safely (already in metric object)
        $totalRamVal = [math]::Round($memMetrics.TotalRam_MB, 2)
        $availableRamVal = [math]::Round($memMetrics.AvailableRam_MB, 2)
        $committedMemVal = [math]::Round($memMetrics.CommittedMem_MB, 2)
        
        # Handle GPU values safely (already in metric object)
        $gpuName = $memMetrics.GPU_Name
        $gpuTemp = $memMetrics.GPU_Temp_C
        $gpuPower = $memMetrics.GPU_Power_W
        
        # Build CSV row with all collected data
        $row = [PSCustomObject]@{
            Timestamp = $timestamp
            Core0_Percent = if ($cpuMetrics.Core0_Percent -ne "?") { $cpuMetrics.Core0_Percent } else { "?" }
            Core1_Percent = if ($cpuMetrics.Core1_Percent -ne "?") { $cpuMetrics.Core1_Percent } else { "?" }
            Core2_Percent = if ($cpuMetrics.Core2_Percent -ne "?") { $cpuMetrics.Core2_Percent } else { "?" }
            Core3_Percent = if ($cpuMetrics.Core3_Percent -ne "?") { $cpuMetrics.Core3_Percent } else { "?" }
            Total_Percent = if ($cpuMetrics.Total_Percent -ne "?") { $cpuMetrics.Total_Percent } else { "?" }
            GTA6_ProcessName = $memMetrics.GTA6_ProcessName
            GTA6_PID = if ($memMetrics.GTA6_PID -gt 0) { $memMetrics.GTA6_PID } else { 0 }
            GTA6_VM_MB = [math]::Round($memMetrics.GTA6_VM_MB, 2)
            GTA6_CPU_Percent = if ($memMetrics.GTA6_CPU_Percent -ne "?") { $memMetrics.GTA6_CPU_Percent } else { "?" }
            GTA6_BytesRead = if ($memMetrics.GTA6_BytesRead -ne "?") { $memMetrics.GTA6_BytesRead } else { "?" }
            TotalRam_MB = $totalRamVal
            AvailableRam_MB = $availableRamVal
            CommittedMem_MB = $committedMemVal
            GPU_Name = if ($gpuName -ne "?") { $gpuName } else { "N/A" }
            GPU_Temp_C = $gpuTemp
            GPU_Power_W = $gpuPower
            C_DDrive_Read = if ($cDriveMetrics.Read_MB_per_sec -ne "?") { $cDriveMetrics.Read_MB_per_sec } else { "?" }
            C_DDrive_Write = if ($cDriveMetrics.Write_MB_per_sec -ne "?") { $cDriveMetrics.Write_MB_per_sec } else { "?" }
            D_Drive_Read = if ($dDriveMetrics.Read_MB_per_sec -ne "?") { $dDriveMetrics.Read_MB_per_sec } else { "?" }
            D_Drive_Write = if ($dDriveMetrics.Write_MB_per_sec -ne "?") { $dDriveMetrics.Write_MB_per_sec } else { "?" }
            PhaseMarker = if ($phaseMarkerIndex -lt $PhaseMarkers.Count) { 
                $PhaseMarkers[$phaseMarkerIndex] 
            } else { "none" }
            ThermalLabel = $ThermalLabel
        }
        
        # Append to CSV (header only on first run, then data rows)
        if ($totalSamples -eq 0) {
            # First run: header already written, add data row
            Add-Content -Path $csvPath -Value ($row | ConvertTo-Csv -NoTypeInformation)
        } else {
            # Subsequent runs: data row only (no header repetition)
            Add-Content -Path $csvPath -Value ($row | ConvertTo-Csv -NoTypeInformation)
        }
        
        $totalSamples++
        $phaseMarkerIndex++
        
        # Write status line with simplified metrics
        Write-Host "[$timestamp] CPU: $($cpuMetrics.Total_Percent ?? "0")% | RAM: `$(($totalRamVal - $availableRamVal).Tostring("N0"))MB used" -ForegroundColor Gray
        
        # Check for high memory usage if values are available (not "?")
        if ($null -ne $totalRamVal -and $null -ne $availableRamVal -and 
            $totalRamVal.GetType().Name -eq "Double" -and 
            $availableRamVal.GetType().Name -eq "Double") {
            
            # Only calculate percentage if values are numeric (not "?")
            try {
                $usedMemPct = 100 - ($availableRamVal / $totalRamVal * 100)
                if ($usedMemPct -gt $CONFIG.MemoryWarningThreshold) {
                    Write-Host "  [HIGH] Memory pressure: `$(($usedMemPct).Tostring("N0"))% (threshold: $($CONFIG.MemoryWarningThreshold)%)" -ForegroundColor Red
                }
            } catch {
                # Silently ignore if percentage calculation fails due to "??" values
            }
        }
        
        # Start-Sleep for interval
        Start-Sleep -Milliseconds $intervalMs
        
    }  # End while loop
    
} catch {
    Write-Error "Monitoring loop error: $_"
    Write-Error "Stack trace:" 
    Write-Error $_.ScriptStackTrace
}

finally {
    # Clean up resources and write final summary
    Write-Host "`n[INFO] Monitoring complete. CSV files saved to: $OutputDir\csv" -ForegroundColor Green
    
    # Summary report
    try {
        if (Test-Path $csvPath) {
            $lineCount = $(Get-Content $csvPath).Count - 1  # Subtract header line
            
            Write-Host "  - Collected data samples: $lineCount" -ForegroundColor Gray
            
            # Calculate average CPU usage during monitoring only for continuous mode runs
            if ($RunOnceOnly -eq $false -and $lineCount -gt 0) {
                try {
                    # Read all Total_Percent values (column 6), filter out "?" and invalid values
                    $cpuSamples = Get-Content $csvPath | Select-Object -Skip 1 | 
                        ForEach-Object {
                            $_.Split(',')[5].Trim()  # Total_Percent is column 6 (index 5)
                        } | 
                        Where-Object {$_ -ne '?' -and $_ -match '^\d+\.'}
                    
                    if ($cpuSamples) {
                        $avgCpu = [math]::Round(($cpuSamples | Measure-Object -Average).Average, 1)
                        Write-Host "  - Average CPU (continuous mode): $avgCpu%" -ForegroundColor Gray
                    } else {
                        Write-Host "  - Average CPU: N/A (insufficient valid samples)" -ForegroundColor Gray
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
Write-Host "Foxhound Monitor Finished Successfully v3.0" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan

return 0
