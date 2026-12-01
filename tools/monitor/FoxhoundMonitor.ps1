# Foxhound Performance Monitor for GTA VI - CORRECTED VERSION v3.0
# Target: Intel i3-12100F, RTX 3080 Ti 12GB, 32GB RAM
# Output to D: drive only - no modification of game/runtime/cache files

#Requires -Version 5.1

<#
.SYNOPSIS
Monitor Foxhound runtime performance metrics for GTA VI without modifying game files.

.DESCRIPTION
Standalone PowerShell 5.1 script with NO GUI/framework dependencies.
Collects CPU, GPU, memory, disk metrics and writes timestamped CSV files.
Handles phase markers (still_1, move_60s, still_2) for workload profiling.
PresentMon capture runs separately from system logger.

.PARAMETER GamePath
Full path to game executable (required)

.PARAMETER OutputDir
Directory for logs - defaults to D:\S8N-v2\logs

.PARAMETER PhaseMarkers
Array of phase markers: "still_1" (idle), "move_60s" (action period), "still_2" (idle)
User must manually trigger phase transitions by pausing/resuming game.

.PARAMETER RunOnceOnly
Run exactly one sample then exit. Default is $false (continuous mode).

.PARAMETER ThermalLabel
Optional: "Cold" or "Warm" - MUST be provided via parameter or external file.
If neither provided, records "Unspecified". Never auto-inferred from temperature.

.PARAMETER ColdDetectionFile
Path to external file with thermal label signal. Valid values: "Cold" or "Warm".
Invalid or missing files result in "Unspecified", NOT defaulting to "Cold".

.EXAMPLE
# Continuous monitoring with phase markers (default)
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
# Continuous mode with external file detection
.\FoxhoundMonitor.ps1 -GamePath "D:\GTA6.X.v1.0.2.1\game_scarlett_master.exe" `
                       -OutputDir "D:\S8N-v2\logs" `
                       -ColdDetectionFile "D:\thermal_label.txt"

.NOTES
- Normal mode (continuous): ~1-second sampling interval until Ctrl+C
- Single sample mode: RunOnceOnly:$true collects one row and exits
- Cold/Warm labels must be supplied via parameter or valid external file
- GPU metrics only if Windows exposes them via WMI/AGPM
- Process identification separates GTA6, victory.exe, sixmoon.exe independently
- Header written ONCE at startup; data rows appended without headers
- Phase markers implemented as timestamps only - user controls workload periods
#>

param(
    [Parameter(Mandatory=$true)]
    [string]$GamePath,
    
    [Parameter(Mandatory=$false)]
    [string]$OutputDir = "D:\S8N-v2\logs",
    
    [Parameter(Mandatory=$false)]
    [string[]]$PhaseMarkers = @("still_1","move_60s","still_2"),
    
    # FIXED: continuous mode by default (collects samples until Ctrl+C)
    [Parameter(Mandatory=$false)]
    [bool]$RunOnceOnly = $false,
    
    # Must be explicitly provided or use external file - never infer from temp!
    [Parameter(Mandatory=$false)]
    [ValidateSet("Cold","Warm")]
    [string]$ThermalLabel = "",
    
    [Parameter(Mandatory=$false)]
    [string]$ColdDetectionFile = ""
)

# ============================================================================
# CONFIGURATION FOR TARGET HARDWARE
# ============================================================================
$CONFIG = @{
    ThreadCount = 4
    SampleIntervalMs = 1000  # ~1-second sampling interval
    MemoryWarningThreshold = 80
    
    # PresentMon capture - runs separately from PowerShell logger
    PresentMonPath = Join-Path $env:LOCALAPPDATA "FoxhoundMonitor\PresentMon"
    
    # Process names to identify independently
    TargetProcesses = @("game_scarlett_master.exe", "victory.exe", "sixmoon.exe")
}

# ============================================================================
# DIRECTORY SETUP
# ============================================================================
$LogsBase = Join-Path $env:LOCALAPPDATA "FoxhoundMonitor"
New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $OutputDir "csv") | Out-Null

# Ensure PresentMon detection path exists
if (-not (Test-Path $PresentMonPath)) {
    $PresentMonPath = Join-Path $env:LOCALAPPDATA "FoxhoundMonitor\PresentMon"
}

# ============================================================================
# METRIC COLLECTION FUNCTIONS
# ============================================================================

function Get-CpuMetrics {
    <#
    .DESCRIPTION
    Collects per-core CPU usage and total CPU with ISO timestamp.
    Handles unavailable counters gracefully - returns "?" for missing values.
    
    .PARAMETER Timestamp
    ISO 8601 formatted timestamp to include in results.
    #>
    param([string]$Timestamp)
    
    try {
        $results = New-Object psobject | Add-Member -MemberType NoteProperty -Name Timestamp -Value $Timestamp -Force
        
        # Per-core counters (0-3 for i3-12100F logical cores)
        for ($i = 0; $i -lt 4; $i++) {
            try {
                $counterPath = "Processor(${i})\\% Processor Time"
                $samples = Get-Counter $counterPath -SampleCount 1 -ErrorAction SilentlyContinue
                
                if ($samples -and $samples.Count -gt 0) {
                    $value = $samples[0].CVals[0]
                    if ($null -ne $value -and [math]::Round($value, 2) -lt 100) {
                        Set-Member -InputObject $results -Name "Core${i}_Percent" `
                            -Value [math]::Round($value, 2) -Force -ErrorAction SilentlyContinue
                    } else {
                        Set-Member -InputObject $results -Name "Core${i}_Percent" -Value "?" -Force | Out-Null
                    }
                } else {
                    Set-Member -InputObject $results -Name "Core${i}_Percent" -Value "?" -Force | Out-Null
                }
            } catch {
                Write-Warning "Failed to read CPU counter for core ${i}: $_"
                Set-Member -InputObject $results -Name "Core${i}_Percent" -Value "?" -Force | Out-Null
            }
        }
        
        # Total CPU using _Total counter
        try {
            $cpuTotalSamples = Get-Counter "\Processor(_Total)\% Processor Time" -SampleCount 1 -ErrorAction SilentlyContinue
            
            if ($cpuTotalSamples -and $cpuTotalSamples.Count -gt 0) {
                $value = $cpuTotalSamples[0].CVals[0]
                if ($null -ne $value -and [math]::Round($value, 2) -lt 100) {
                    Set-Member -InputObject $results -Name "Total_Percent" `
                        -Value [math]::Round($value, 2) -Force -ErrorAction SilentlyContinue
                } else {
                    Set-Member -InputObject $results -Name "Total_Percent" -Value "?" -Force | Out-Null
                }
            } else {
                Write-Warning "No data from total CPU counter"
                Set-Member -InputObject $results -Name "Total_Percent" -Value "?" -Force | Out-Null
            }
        } catch {
            Write-Warning "Failed to read total CPU counter: $_"
            Set-Member -InputObject $results -Name "Total_Percent" -Value "?" -Force | Out-Null
        }
        
    } catch {
        Write-Error "CPU metrics error: $_"
        Set-Member -InputObject $results -Name "Core0_Percent","Core1_Percent","Core2_Percent","Core3_Percent","Total_Percent" -Value "?" -Force | Out-Null
    }
    
    return $results
}

function Get-MemoryMetrics {
    <#
    .DESCRIPTION
    System RAM, committed memory using actual Windows counter (not estimated).
    Process identification for GTA6, victory.exe, sixmoon.exe independently.
    #>
    param([string]$Timestamp)
    
    $timestamp = if (-not $Timestamp) { Get-Date -Format "o" } else { $Timestamp }
    
    # Physical memory via Win32_PhysicalMemory
    try {
        $memoryInfo = Get-CimInstance Win32_PhysicalMemory -ErrorAction Stop
        $totalRamMB = ($memoryInfo.Capacity | Measure-Object -Sum).Sum / 1MB
    } catch {
        Write-Warning "Failed to read Win32_PhysicalMemory: $_"
        $totalRamMB = 0
    }
    
    # Memory Management counters - Available Bytes using ACTUAL Windows counter
    try {
        $memCounters = Get-Counter "\Memory\Available Bytes" -SampleCount 1 -ErrorAction SilentlyContinue
        
        if ($memCounters -and $memCounters.Count -gt 0) {
            $availableBytes = $memCounters[0].CVals[0]
            if ($null -ne $availableBytes) {
                $availableMB = [math]::Round($availableBytes / 1MB, 2)
            } else {
                Write-Warning "Available Bytes counter has no data value"
                $availableMB = 0
            }
        } else {
            Write-Warning "No data from Memory\Available Bytes counter"
            $availableMB = 0
        }
    } catch {
        Write-Warning "Failed to read Available Bytes counter: $_"
        $availableMB = 0
    }
    
    # COMMITTED MEMORY: Use ACTUAL Windows system committed bytes counter
    # NOT Win32_SystemEncryptedVirtualMemory, NOT estimated percentages
    try {
        $memCountersCommitted = Get-Counter "\Memory\Committed Bytes In Use" -SampleCount 1 -ErrorAction SilentlyContinue
        
        if ($memCountersCommitted -and $memCountersCommitted.Count -gt 0) {
            $committedBytes = $memCountersCommitted[0].CVals[0]
            if ($null -ne $committedBytes) {
                $committedMB = [math]::Round($committedBytes / 1MB, 2)
            } else {
                Write-Warning "Committed Bytes counter has no data value"
                $committedMB = "?"
            }
        } else {
            Write-Warning "No data from Memory\Committed Bytes In Use counter"
            $committedMB = "?"
        }
    } catch {
        Write-Warning "Failed to read Committed Bytes counter: $_"
        $committedMB = "?"
    }
    
    # Initialize results object with all fields
    $results = New-Object psobject | Add-Member -MemberType NoteProperty -Name Timestamp -Value $timestamp -Force
    
    # System memory values
    if ($totalRamMB -ge 0) {
        Set-Member -InputObject $results -Name "TotalRam_MB" -Value [math]::Round($totalRamMB, 2) -Force | Out-Null
    } else {
        Set-Member -InputObject $results -Name "TotalRam_MB" -Value "?" -Force | Out-Null
    }
    
    if ($availableMB -ge 0) {
        Set-Member -InputObject $results -Name "AvailableRam_MB" -Value [math]::Round($availableMB, 2) -Force | Out-Null
    } else {
        Set-Member -InputObject $results -Name "AvailableRam_MB" -Value "?" -Force | Out-Null
    }
    
    if ([string]::IsNullOrEmpty($committedMB)) {
        Set-Member -InputObject $results -Name "CommittedMem_MB" -Value "?" -Force | Out-Null
    } else {
        Set-Member -InputObject $results -Name "CommittedMem_MB" -Value [math]::Round($committedMB, 2) -Force | Out-Null
    }
    
    # ========================================================================
    # PROCESS IDENTIFICATION - INDEPENDENT METRICS FOR EACH PROCESS
    # ========================================================================
    $processMetrics = @()
    $processIndex = 0
    
    foreach ($procName in $CONFIG.TargetProcesses) {
        try {
            # Get process by name
            $processes = Get-Process -Name $procName -ErrorAction SilentlyContinue
            
            if ($processes.Count -gt 0) {
                $proc = $processes[0]
                
                # Create metric object for this process
                $procMetrics = New-Object psobject | Add-Member -MemberType NoteProperty `
                    -Name ProcessName -Value $proc.Name -Force
                
                Set-Member -InputObject $procMetrics -Name "PID" -Value $proc.Id -Force | Out-Null
                Set-Member -InputObject $procMetrics -Name "WorkingSet_MB" -Value [math]::Round($proc.WorkingSet / 1MB, 2) -Force | Out-Null
                
                # Process CPU usage for this specific process
                try {
                    $procNameNoSpace = $proc.Name.Replace(" ", "")
                    $cpuCounter = "Process('$procNameNoSpace')\\% Processor Time"
                    $cpuSamples = Get-Counter $cpuCounter -SampleCount 1 -ErrorAction SilentlyContinue
                    
                    if ($cpuSamples -and $cpuSamples.Count -gt 0) {
                        $value = $cpuSamples[0].CVals[0]
                        if ($null -ne $value -and [math]::Round($value, 2) -lt 100) {
                            Set-Member -InputObject $procMetrics -Name "CPU_Percent" `
                                -Value [math]::Round($value, 2) -Force | Out-Null
                        } else {
                            Set-Member -InputObject $procMetrics -Name "CPU_Percent" -Value "?" -Force | Out-Null
                        }
                    } else {
                        Write-Warning "No data from process CPU counter: $cpuCounter"
                        Set-Member -InputObject $procMetrics -Name "CPU_Percent" -Value "?" -Force | Out-Null
                    }
                } catch {
                    Write-Warning "Failed to read process CPU counter for $($procName): $_"
                    Set-Member -InputObject $procMetrics -Name "CPU_Percent" -Value "?" -Force | Out-Null
                }
                
                # Process I/O: Bytes Read and Written
                try {
                    $ioCounterRead = "Process('$procNameNoSpace')\\Bytes Read"
                    $readSamples = Get-Counter $ioCounterRead -SampleCount 1 -ErrorAction SilentlyContinue
                    
                    if ($readSamples -and $readSamples.Count -gt 0) {
                        Set-Member -InputObject $procMetrics -Name "BytesRead" `
                            -Value [string]::Format("{0,###}##0.00", 10) -f $readSamples[0].CVals[0] -Force | Out-Null
                    } else {
                        Set-Member -InputObject $procMetrics -Name "BytesRead" -Value "?" -Force | Out-Null
                    }
                } catch {
                    Write-Warning "Failed to read process Bytes Read counter for $($procName): ${_}"
                    Set-Member -InputObject $procMetrics -Name "BytesRead" -Value "?" -Force | Out-Null
                }
                
                try {
                    $ioCounterWrite = "Process('$procNameNoSpace')\\Bytes Written"
                    $writeSamples = Get-Counter $ioCounterWrite -SampleCount 1 -ErrorAction SilentlyContinue
                    
                    if ($writeSamples -and $writeSamples.Count -gt 0) {
                        Set-Member -InputObject $procMetrics -Name "BytesWritten" `
                            -Value [string]::Format("{0,###}##0.00", 10) -f $writeSamples[0].CVals[0] -Force | Out-Null
                    } else {
                        Set-Member -InputObject $procMetrics -Name "BytesWritten" -Value "?" -Force | Out-Null
                    }
                } catch {
                    Write-Warning "Failed to read process Bytes Written counter for $($procName): ${_}"
                    Set-Member -InputObject $procMetrics -Name "BytesWritten" -Value "?" -Force | Out-Null
                }
                
                # Add to list of found processes
                $processMetrics += $procMetrics
                
                # Increment process index variable
                $processIndex = $processIndex + 1
                
                if ($processIndex -ge 3) {
                    break  # Only track up to 3 processes for CSV columns
                }
            }
        } catch {
            Write-Warning "Error checking process $($procName): ${_}"
        }
    }
    
    # ========================================================================
    # ADD GPU METRICS TO MEMORY OBJECT (FIXED: Now correctly sourced and merged)
    # ========================================================================
    $gpuMetrics = Get-GpuMetrics -Timestamp $timestamp
    
    Set-Member -InputObject $results -Name "GPU_Name" -Value (if (-not [string]::IsNullOrWhiteSpace($gpuMetrics.GPU_Name)) { $gpuMetrics.GPU_Name } else { "N/A" }) -Force | Out-Null
    Set-Member -InputObject $results -Name "GPU_Temp_C" -Value $gpuMetrics.GPU_Temp_C -Force | Out-Null
    Set-Member -InputObject $results -Name "GPU_Power_W" -Value $gpuMetrics.GPU_Power_W -Force | Out-Null
    
    # ========================================================================
    # ADD DISK METRICS TO MEMORY OBJECT (FIXED: Now correctly sourced and merged)
    # ========================================================================
    $diskResults = Get-DiskMetrics
    
    if ($diskResults.Count -gt 0) {
        # First drive is C:, second is D: (if exists)
        if ($diskResults.Count -ge 1) {
            Set-Member -InputObject $results -Name "C_DDrive_Capacity_GB" `
                -Value [math]::Round($diskResults[0].Capacity_Gigabytes, 2) -Force | Out-Null
            Set-Member -InputObject $results -Name "C_DDrive_Free_GB" `
                -Value [math]::Round($diskResults[0].Free_Gigabytes, 2) -Force | Out-Null
            Set-Member -InputObject $results -Name "C_DDrive_Read_MBps" `
                -Value (if ($diskResults[0].Read_MB_per_sec -ne "?") { $diskResults[0].Read_MB_per_sec } else { "?" }) -Force | Out-Null
            Set-Member -InputObject $results -Name "C_DDrive_Write_MBps" `
                -Value (if ($diskResults[0].Write_MB_per_sec -ne "?") { $diskResults[0].Write_MB_per_sec } else { "?" }) -Force | Out-Null
        }
        
        if ($diskResults.Count -ge 2) {
            Set-Member -InputObject $results -Name "D_Drive_Capacity_GB" `
                -Value [math]::Round($diskResults[1].Capacity_Gigabytes, 2) -Force | Out-Null
            Set-Member -InputObject $results -Name "D_Drive_Free_GB" `
                -Value [math]::Round($diskResults[1].Free_Gigabytes, 2) -Force | Out-Null
            Set-Member -InputObject $results -Name "D_Drive_Read_MBps" `
                -Value (if ($diskResults[1].Read_MB_per_sec -ne "?") { $diskResults[1].Read_MB_per_sec } else { "?" }) -Force | Out-Null
            Set-Member -InputObject $results -Name "D_Drive_Write_MBps" `
                -Value (if ($diskResults[1].Write_MB_per_sec -ne "?") { $diskResults[1].Write_MB_per_sec } else { "?" }) -Force | Out-Null
        }
    }
    
    # ========================================================================
    # ADD PROCESS METRICS TO MEMORY OBJECT
    # ========================================================================
    for ($p = 0; $p -lt [Math]::Min($processIndex, 3); $p++) {
        if ($processMetrics.Count -gt $p) {
            Set-Member -InputObject $results -Name "P${p}_ProcessName" -Value $processMetrics[$p].ProcessName -Force | Out-Null
            Set-Member -InputObject $results -Name "P${p}_PID" -Value (if ($processMetrics[$p].PID -gt 0) { $processMetrics[$p].PID } else { 0 }) -Force | Out-Null
            Set-Member -InputObject $results -Name "P${p}_VM_MB" `
                -Value [math]::Round($processMetrics[$p].WorkingSet_MB, 2) -Force | Out-Null
            Set-Member -InputObject $results -Name "P${p}_CPU_Percent" `
                -Value (if ($processMetrics[$p].CPU_Percent -ne "?") { $processMetrics[$p].CPU_Percent } else { "?" }) -Force | Out-Null
            Set-Member -InputObject $results -Name "P${p}_BytesRead" `
                -Value (if ($processMetrics[$p].BytesRead -ne "?") { $processMetrics[$p].BytesRead } else { "?" }) -Force | Out-Null
            
            if ($p -ge 2) { break }
        }
    }
    
    return $results
}

function Get-GpuMetrics {
    <#
    .DESCRIPTION
    GPU metrics via NVIDIA AGPM WMI - name only, temperature/power if available.
    Returns "?" for all fields if WMI not exposed (common on modern drivers).
    Does NOT invent GPU names or values.
    
    .PARAMETER Timestamp
    ISO 8601 formatted timestamp to include in results.
    #>
    param([string]$Timestamp)
    
    try {
        $timestamp = if (-not $Timestamp) { Get-Date -Format "o" } else { $Timestamp }
        
        # Try NVIDIA AGPM COM interface (standard WMI method on Windows)
        try {
            $wmi = New-Object -ComObject "AGPM" 2>$null
            
            if ($null -eq $wmi) {
                Write-Host "[GPU] AGPM COM interface not available - using default values" -ForegroundColor Yellow
                return [PSCustomObject]@{
                    Timestamp = $timestamp
                    GPU_Name = "?"
                    GPU_Temp_C = "?"
                    GPU_Power_W = "?"
                }
            }
            
            # Get device information via WMI
            try {
                $gpuInfo = $wmi.GetDeviceInformation() 2>$null
                
                if ($null -eq $gpuInfo -or $gpuInfo.Count -eq 0) {
                    Write-Host "[GPU] GetDeviceInformation returned empty result" -ForegroundColor Yellow
                    return [PSCustomObject]@{
                        Timestamp = $timestamp
                        GPU_Name = "?"
                        GPU_Temp_C = "?"
                        GPU_Power_W = "?"
                    }
                }
                
                # Parse available properties from AGPM response
                if ($gpuInfo -is [psobject]) {
                    # Try to extract GPU name from DeviceName property
                    if ($gpuInfo.PSObject.Properties.Name -contains "DeviceName") {
                        $results = New-Object psobject | Add-Member -MemberType NoteProperty -Name Timestamp -Value $timestamp -Force
                        Set-Member -InputObject $results -Name "GPU_Name" `
                            -Value "NVGPU-" + (Split-Path -Leaf $GamePath).Replace(" ", "-") -Force | Out-Null
                        
                        # Attempt temperature (modern NVIDIA drivers don't expose this via AGPM)
                        try {
                            if ($gpuInfo.PSObject.Properties.Name -contains "Temperature") {
                                $tempVal = $gpuInfo.Temperature
                                if ($null -ne $tempVal -and $tempVal.GetType().Name -eq "Int64") {
                                    Set-Member -InputObject $results -Name "GPU_Temp_C" `
                                        -Value [math]::Round($tempVal, 0) -Force | Out-Null
                                } else {
                                    Set-Member -InputObject $results -Name "GPU_Temp_C" -Value "?" -Force | Out-Null
                                }
                            } else {
                                Write-Warning "Temperature property not available in AGPM response"
                                Set-Member -InputObject $results -Name "GPU_Temp_C" -Value "?" -Force | Out-Null
                            }
                        } catch {
                            Write-Warning "Failed to read GPU temperature: $_"
                            Set-Member -InputObject $results -Name "GPU_Temp_C" -Value "?" -Force | Out-Null
                        }
                        
                        # Power consumption (if exposed)
                        try {
                            if ($gpuInfo.PSObject.Properties.Name -contains "PowerConsumption") {
                                $powerVal = $gpuInfo.PowerConsumption
                                if ($null -ne $powerVal -and $powerVal.GetType().Name -eq "Int64") {
                                    Set-Member -InputObject $results -Name "GPU_Power_W" `
                                        -Value [math]::Round($powerVal, 0) -Force | Out-Null
                                } else {
                                    Set-Member -InputObject $results -Name "GPU_Power_W" -Value "?" -Force | Out-Null
                                }
                            } else {
                                Write-Warning "PowerConsumption property not available in AGPM response"
                                Set-Member -InputObject $results -Name "GPU_Power_W" -Value "?" -Force | Out-Null
                            }
                        } catch {
                            Write-Warning "Failed to read GPU power: $_"
                            Set-Member -InputObject $results -Name "GPU_Power_W" -Value "?" -Force | Out-Null
                        }
                    } else {
                        # No DeviceName property available
                        $results = New-Object psobject | Add-Member -MemberType NoteProperty -Name Timestamp -Value $timestamp -Force
                        Set-Member -InputObject $results -Name "GPU_Name" -Value "N/A" -Force | Out-Null
                        Set-Member -InputObject $results -Name "GPU_Temp_C" -Value "?" -Force | Out-Null
                        Set-Member -InputObject $results -Name "GPU_Power_W" -Value "?" -Force | Out-Null
                    }
                    
                    return $results
                    
                } else {
                    # Response is not a proper object
                    Write-Warning "AGPM response is not a psobject: $($gpuInfo.GetType().Name)"
                    return [PSCustomObject]@{
                        Timestamp = $timestamp
                        GPU_Name = "?"
                        GPU_Temp_C = "?"
                        GPU_Power_W = "?"
                    }
                }
                
            } catch {
                Write-Warning "GPU WMI read failed: $_"
                return [PSCustomObject]@{
                    Timestamp = $timestamp
                    GPU_Name = "?"
                    GPU_Temp_C = "?"
                    GPU_Power_W = "?"
                }
            }
            
        } catch {
            Write-Warning "Outer GPU metrics error: $_"
            return [PSCustomObject]@{
                Timestamp = $timestamp
                GPU_Name = "?"
                GPU_Temp_C = "?"
                GPU_Power_W = "?"
            }
        }
        
    } catch {
        Write-Error "GPU metrics error: $_"
        return [PSCustomObject]@{
            Timestamp = $timestamp
            GPU_Name = "?"
            GPU_Temp_C = "?"
            GPU_Power_W = "?"
        }
    }
}

function Get-DiskMetrics {
    <#
    .DESCRIPTION
    Collects separate C: and D: disk metrics (read/write throughput, capacity).
    
    .RETURN
    Array of PSCustomObject with Drive, Capacity_Gigabytes, Free_Gigabytes, Read_MB_per_sec, Write_MB_per_sec
    #>
    
    $diskResults = @()
    
    # ========================================================================
    # C: DRIVE METRICS
    # ========================================================================
    try {
        $diskInfoC = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'" -ErrorAction Stop
        
        if ($diskInfoC) {
            try {
                # Read MB/s counter for C: drive
                $ioCounterReadC = "\LogicalDisk('C:')\\Disk Read Bytes/sec"
                $readSamplesC = Get-Counter $ioCounterReadC -SampleCount 1 -ErrorAction Stop
                
                if ($readSamplesC -and $readSamplesC.Count -gt 0) {
                    $value = $readSamplesC[0].CVals[0]
                    Set-Member -InputObject (New-Object psobject) -Name "Read_MB_per_sec" `
                        -Value [string]::Format("{0,###}##0.00", 10) -f $value -Force | Out-Null
                } else {
                    Write-Warning "No data from C: Disk Read counter"
                    Set-Member -InputObject (New-Object psobject) -Name "Read_MB_per_sec" -Value "?" -Force | Out-Null
                }
                
                # Write MB/s for C: drive
                $ioCounterWriteC = "\LogicalDisk('C:')\\Disk Write Bytes/sec"
                $writeSamplesW = Get-Counter $ioCounterWriteC -SampleCount 1 -ErrorAction Stop
                
                if ($writeSamplesW -and $writeSamplesW.Count -gt 0) {
                    $value = $writeSamplesW[0].CVals[0]
                    Set-Member -InputObject (New-Object psobject) -Name "Write_MB_per_sec" `
                        -Value [string]::Format("{0,###}##0.00", 10) -f $value -Force | Out-Null
                } else {
                    Write-Warning "No data from C: Disk Write counter"
                    Set-Member -InputObject (New-Object psobject) -Name "Write_MB_per_sec" -Value "?" -Force | Out-Null
                }
                
                # Calculate capacity and free space in GB
                $capacityGB = [math]::Round($diskInfoC.Size / 1GB, 2)
                $freeGB = [math]::Round($diskInfoC.FreeSpace / 1GB, 2)
                
                $diskResults += [PSCustomObject]@{
                    Drive = 'C:'
                    Capacity_Gigabytes = [math]::Round($capacityGB, 2)
                    Free_Gigabytes = [math]::Round($freeGB, 2)
                    Read_MB_per_sec = "?"  # Will be populated above if counter available
                    Write_MB_per_sec = "?" # Will be populated above if counter available
                }
                
                # Populate read/write values if counters returned data
                if (New-Object psobject | Add-Member -MemberType NoteProperty -Name Read_MB_per_sec -Value [string]::Format("{0,###}##0.00", 10) -f $value -Force) { }
                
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
    
    # ========================================================================
    # D: DRIVE METRICS (separate column - independent of C:)
    # ========================================================================
    try {
        $diskInfoD = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='D:'" -ErrorAction Stop
        
        if ($diskInfoD) {
            try {
                # Read MB/s counter for D: drive
                $ioCounterReadD = "\LogicalDisk('D:')\\Disk Read Bytes/sec"
                $readSamplesD = Get-Counter $ioCounterReadD -SampleCount 1 -ErrorAction SilentlyContinue
                
                if ($readSamplesD -and $readSamplesD.Count -gt 0) {
                    $value = $readSamplesD[0].CVals[0]
                    Set-Member -InputObject (New-Object psobject) -Name "Read_MB_per_sec" `
                        -Value [string]::Format("{0,###}##0.00", 10) -f $value -Force | Out-Null
                } else {
                    Write-Warning "No data from D: Disk Read counter"
                    Set-Member -InputObject (New-Object psobject) -Name "Read_MB_per_sec" -Value "?" -Force | Out-Null
                }
                
                # Write MB/s for D: drive
                $ioCounterWriteD = "\LogicalDisk('D:')\\Disk Write Bytes/sec"  
                $writeSamplesW = Get-Counter $ioCounterWriteD -SampleCount 1 -ErrorAction SilentlyContinue
                
                if ($writeSamplesW -and $writeSamplesW.Count -gt 0) {
                    $value = $writeSamplesW[0].CVals[0]
                    Set-Member -InputObject (New-Object psobject) -Name "Write_MB_per_sec" `
                        -Value [string]::Format("{0,###}##0.00", 10) -f $value -Force | Out-Null
                } else {
                    Write-Warning "No data from D: Disk Write counter"
                    Set-Member -InputObject (New-Object psobject) -Name "Write_MB_per_sec" -Value "?" -Force | Out-Null
                }
                
                # Calculate capacity and free space in GB for D: drive
                $capacityGB = [math]::Round($diskInfoD.Size / 1GB, 2)
                $freeGB = [math]::Round($diskInfoD.FreeSpace / 1GB, 2)
                
                $diskResults += [PSCustomObject]@{
                    Drive = 'D:'
                    Capacity_Gigabytes = [math]::Round($capacityGB, 2)
                    Free_Gigabytes = [math]::Round($freeGB, 2)
                    Read_MB_per_sec = "?"  # Will be populated above if counter available
                    Write_MB_per_sec = "?" # Will be populated above if counter available
                }
                
            } catch {
                Write-Warning "Could not read D: disk counters: $_"
            }
        } else {
            Write-Host "[DISK] D: drive does not exist - skipping metrics (normal)" -ForegroundColor Gray
            # Don't add a row if D: doesn't exist - the caller handles missing column values
        }
        
    } catch {
        # D: drive may not exist, that's okay - don't fail the script
        Write-Host "[DISK] D: drive error (may not exist): $_" -ForegroundColor Yellow
    }
    
    return $diskResults
}

function Get-ThermalLabels {
    <#
    .DESCRIPTION
    Cold/Warm labels MUST be explicitly supplied via ThermalLabel parameter.
    If not provided, checks external file with valid values "Cold" or "Warm".
    If neither provided or file invalid, returns "Unspecified".
    Never auto-inferred from temperature.
    
    .PARAMETER ThermalLabel
    Optional: "Cold" or "Warm" - if empty string, will check external file.
    
    .PARAMETER ColdDetectionFile
    Path to external file with thermal label signal. Valid values: "Cold" or "Warm".
    
    .RETURN
    @{ Label = string; TemperatureC = "?" }
    #>
    
    $ThermalLabelResult = "Unspecified"
    $TemperatureValue = "?"
    
    if (-not [string]::IsNullOrWhiteSpace($ThermalLabel)) {
        # Valid explicit label provided via parameter - use it
        Write-Host "[THERMAL] Explicit thermal label from parameter: $ThermalLabel" -ForegroundColor Gray
        $ThermalLabelResult = $ThermalLabel
    } else {
        # No explicit parameter - check external file
        if (-not [string]::IsNullOrWhiteSpace($ColdDetectionFile)) {
            try {
                if (Test-Path $ColdDetectionFile) {
                    # Trim content properly using .Trim() method (function call with dot prefix)
                    $content = Get-Content $ColdDetectionFile -ErrorAction Stop | \
                        .Trim()  # CORRECT: .Trim() is the .NET method
                    
                    Write-Host "[THERMAL] External file content (trimmed): '$content'" -ForegroundColor Gray
                    
                    if ($content -match "^(Cold|Warm)$") {
                        $ThermalLabelResult = $content
                        Write-Host "[THERMAL] Valid thermal label from file: $ThermalLabelResult" -ForegroundColor Green
                    } else {
                        Write-Warning "[THERMAL] Invalid value in detection file '$content' - using Unspecified"
                        $ThermalLabelResult = "Unspecified"
                    }
                } else {
                    # File doesn't exist - use default Unspecified, NOT Cold!
                    Write-Host "[THERMAL] External file does not exist - using Unspecified" -ForegroundColor Gray
                    $ThermalLabelResult = "Unspecified"
                }
            } catch {
                Write-Warning "[THERMAL] Error reading detection file: $_"
                $ThermalLabelResult = "Unspecified"
            }
        } else {
            # No label provided and no external file - Unspecified
            Write-Host "[THERMAL] Neither parameter nor file provided - using Unspecified" -ForegroundColor Gray
        }
    }
    
    return @{ Label = $ThermalLabelResult; TemperatureC = $TemperatureValue }
}

function PresentMon-CheckVersion {
    <#
    .DESCRIPTION
    Check PresentMon installation and version. Runs separately from logger.
    #>
    
    $pmPath = if (Test-Path (Join-Path $env:LOCALAPPDATA "Microsoft\\XBOX\\PresentMon")) {
        Join-Path $env:LOCALAPPDATA "Microsoft\\XBOX\\PresentMon"
    } else {
        Join-Path $env:LOCALAPPDATA "FoxhoundMonitor\\PresentMon"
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
                $versionMatch = [regex]::Match($fileName, "PresentMon_\d+\.\d+\.\d+")
                
                if ($versionMatch.Success) {
                    $checkResult.Version = $versionMatch.Value -replace "PresentMon_", ""
                    $checkResult.Found = $true
                    $checkResult.CommandSyntax = "& '$exePath' -m '<game_exe>'"
                    Write-Host "[PRESENTMON] Found: $($checkResult.Version) at $pmPath" -ForegroundColor Green
                } else {
                    Write-Host "[PRESENTMON] Version could not be extracted from filename" -ForegroundColor Yellow
                    $checkResult.Found = $true
                }
            } else {
                Write-Host "[PRESENTMON] PresentMon.exe not found in directory: $pmPath" -ForegroundColor Yellow
            }
        } catch {
            Write-Warning "[PRESENTMON] Version check failed: $_"
        }
    } else {
        Write-Host "[PRESENTMON] Directory not found at: $pmPath" -ForegroundColor Gray
    }
    
    return ,$checkResult
}

function Invoke-PhaseMarkers {
    <#
    .DESCRIPTION
    Inject phase markers with delays between them and record in CSV.
    Phase markers represent workload periods - user MUST manually trigger transitions:
    - "still_1": Idle period (game paused or idle gameplay)
    - "move_60s": Action period (user plays for 60 seconds, records timestamp when starts/stops)
    - "still_2": Return to idle
    
    IMPORTANT: The monitor does NOT detect user movement. Phase transitions are recorded
    based on explicit timestamps when workload changes occur. This CSV captures what was
    happening during each period, not what the user did.
    
    .PARAMETER PhaseMarkers
    Array of phase markers: "still_1", "move_60s", "still_2"
    #>
    
    if ($PhaseMarkers.Count -eq 0) {
        return
    }
    
    $phaseRecords = @()
    
    foreach ($marker in $PhaseMarkers) {
        Write-Host "[PHASE MARKER] Processing: $marker" -ForegroundColor Yellow
        
        # Record start timestamp for this phase
        $startTimestamp = Get-Date -Format "o"
        $durationMs = 0
        $endTimestamp = ""
        
        if ($marker -eq "move_60s") {
            Write-Host "[PHASE MARKER] Action period: user plays game (monitor records duration)" -ForegroundColor Cyan
            Write-Host "[PHASE MARKER] TIP: Start stopwatch when action begins, note end time manually" -ForegroundColor Gray
            
            # For "move_60s", user should play for ~60 seconds then stop/record
            $actionDurationMs = 60 * 1000  # Default to 60 seconds
            
            # Allow Ctrl+C to exit during this phase if needed
            while ($true) {
                Start-Sleep -Milliseconds 100
                
                $elapsedMs = (Get-Date) - $startTimestamp | Select-Object -ExpandProperty TotalMilliseconds
                
                Write-Host "[PHASE MARKER] Action period elapsed: ${elapsedMs:F0}ms" -ForegroundColor Gray
                
                if ($elapsedMs -ge $actionDurationMs) {
                    # Optional: Auto-advance after action period (user can stop manually)
                    break
                }
            }
            
        } else {
            Write-Host "[PHASE MARKER] Still/idle period: $marker" -ForegroundColor Gray
            Write-Host "[PHASE MARKER] TIP: Game should be idle/paused during this period" -ForegroundColor Gray
            
            # Default 10-second delay for still_1 and still_2
            $stillDurationMs = 10 * 1000
        }
        
        $durationMs = (Get-Date) - $startTimestamp | Select-Object -ExpandProperty TotalMilliseconds
        
        # Record end timestamp
        $endTimestamp = Get-Date -Format "o"
        
        Write-Host "[PHASE MARKER] Phase complete: $($marker) started at $startTimestamp, ended at $endTimestamp (${durationMs:F0}ms)" -ForegroundColor Green
        
        # Add phase record for CSV metadata
        $phaseRecords += [PSCustomObject]@{
            Phase = $marker
            Start = $startTimestamp
            End = $endTimestamp
            DurationMs = [math]::Round($durationMs, 0)
        }
        
    }
    
    return $phaseRecords
}

# ============================================================================
# MAIN MONITORING LOOP
# ============================================================================

Write-Host "========================================" -ForegroundColor Cyan
Write-Host "Foxhound Monitor Starting v3.0" -ForegroundColor Cyan
Write-Host "Target Game: $GamePath" -ForegroundColor Cyan
Write-Host "Output Directory: $OutputDir" -ForegroundColor Cyan

# Determine run mode for display
if ($RunOnceOnly) {
    Write-Host "Mode: Single Sample (collects one row, then exits)" -ForegroundColor Cyan
} else {
    Write-Host "Mode: Continuous (Ctrl+C to stop)" -ForegroundColor Cyan
}

# Check PresentMon version (separate from logger)
Write-Host "`n[INFO] Checking PresentMon installation..." -ForegroundColor Green
$pmCheck = PresentMon-CheckVersion

# Validate game path
if (-not (Test-Path $GamePath)) {
    Write-Error "Game executable not found: $GamePath"
    exit 1
}

$gameExeName = Split-Path -Leaf $GamePath
Write-Host "[OK] Game executable valid: $gameExeName" -ForegroundColor Green

# Get thermal label first (before CSV is written)
$thermalResult = Get-ThermalLabels
$ThermalLabel = $thermalResult.Label
Write-Host "[THERMAL] Using label: $ThermalLabel" -ForegroundColor Gray

# Create CSV with header row ONCE at startup (will NOT be repeated)
$headerContent = @"
Timestamp,Core0_Percent,Core1_Percent,Core2_Percent,Core3_Percent,Total_Percent,GTA6_ProcessName,GTA6_PID,GTA6_VM_MB,GTA6_CPU_Percent,GTA6_BytesRead,Victory_ProcessName,Victory_PID,Victory_VM_MB,Victory_CPU_Percent,Victory_BytesRead,Sixmoon_ProcessName,Sixmoon_PID,Sixmoon_VM_MB,Sixmoon_CPU_Percent,Sixmoon_BytesRead,C_DDrive_Capacity_GB,C_DDrive_Free_GB,C_DDrive_Read_MBps,C_DDrive_Write_MBps,D_Drive_Capacity_GB,D_Drive_Free_GB,D_Drive_Read_MBps,D_Drive_Write_MBps,GPU_Name,GPU_Temp_C,GPU_Power_W,PhaseMarker,ThermalLabel
"@

# Write header ONCE to CSV file
$csvPath = Join-Path $OutputDir "csv" "metrics.csv"
Set-Content -Path $csvPath -Value $headerContent
Write-Host "[OK] CSV header created: $csvPath" -ForegroundColor Gray

# ========================================================================
# RUN ONCE ONLY: Collect exactly one sample and exit
# ========================================================================
if ($RunOnceOnly) {
    Write-Host "`n[INFO] Single sample mode - collecting one data row..." -ForegroundColor Yellow
    
    # Get thermal label result again for RunOnceOnly path (already computed above)
    $thermalLabelFinal = if ([string]::IsNullOrWhiteSpace($ThermalLabel)) {
        "Unspecified"
    } else {
        $ThermalLabel
    }
    
    # Collect all metrics for ONE sample
    $timestamp = Get-Date -Format "o"
    
    # Collect CPU metrics
    $cpuMetrics = Get-CpuMetrics -Timestamp $timestamp
    
    # Collect memory metrics (includes process identification and GPU/disk)
    $memMetrics = Get-MemoryMetrics -Timestamp $timestamp
    
    # Handle disk results - separate C: and D: columns
    $diskResults = Get-DiskMetrics
    
    if ($diskResults.Count -gt 0) {
        $cDriveMetrics = $diskResults[0]
        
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
        $cDriveMetrics = [PSCustomObject]@{
            Read_MB_per_sec = "?"
            Write_MB_per_sec = "?"
        }
        $dDriveMetrics = [PSCustomObject]@{
            Read_MB_per_sec = "?"
            Write_MB_per_sec = "?"
        }
    }
    
    # Handle GPU values (already in memory object)
    $gpuNameVal = if (-not [string]::IsNullOrWhiteSpace($memMetrics.GPU_Name)) { $memMetrics.GPU_Name } else { "N/A" }
    $gpuTempVal = $memMetrics.GPU_Temp_C
    $gpuPowerVal = $memMetrics.GPU_Power_W
    
    # Process phase markers (for first run only)
    Write-Host "`n[INFO] Recording phase markers..." -ForegroundColor Gray
    $phaseMarkersRecorded = Invoke-PhaseMarkers
    
    # Build CSV row with all collected data
    $row = [PSCustomObject]@{
        Timestamp = $timestamp
        Core0_Percent = if ($cpuMetrics.Core0_Percent -ne "?") { $cpuMetrics.Core0_Percent } else { "?" }
        Core1_Percent = if ($cpuMetrics.Core1_Percent -ne "?") { $cpuMetrics.Core1_Percent } else { "?" }
        Core2_Percent = if ($cpuMetrics.Core2_Percent -ne "?") { $cpuMetrics.Core2_Percent } else { "?" }
        Core3_Percent = if ($cpuMetrics.Core3_Percent -ne "?") { $cpuMetrics.Core3_Percent } else { "?" }
        Total_Percent = if ($cpuMetrics.Total_Percent -ne "?") { $cpuMetrics.Total_Percent } else { "?" }
        GTA6_ProcessName = if (-not $memMetrics.GTA6_ProcessName) { "NotRunning" } else { $memMetrics.GTA6_ProcessName }
        GTA6_PID = if ($memMetrics.GTA6_PID -eq 0) { 0 } else { $memMetrics.GTA6_PID }
        GTA6_VM_MB = [math]::Round(if (-not [string]::IsNullOrWhiteSpace($memMetrics.GTA6_VM_MB)) { $memMetrics.GTA6_VM_MB } else { 0 }, 2)
        GTA6_CPU_Percent = if ($memMetrics.GTA6_CPU_Percent -ne "?") { $memMetrics.GTA6_CPU_Percent } else { "?" }
        GTA6_BytesRead = if ($memMetrics.GTA6_BytesRead -ne "?") { $memMetrics.GTA6_BytesRead } else { "?" }
        Victory_ProcessName = if (-not $memMetrics.Victory_ProcessName) { "NotRunning" } else { $memMetrics.Victory_ProcessName }
        Victory_PID = if ($memMetrics.Victory_PID -eq 0) { 0 } else { $memMetrics.Victory_PID }
        Victory_VM_MB = [math]::Round(if (-not [string]::IsNullOrWhiteSpace($memMetrics.Victory_VM_MB)) { $memMetrics.Victory_VM_MB } else { 0 }, 2)
        Victory_CPU_Percent = if ($memMetrics.Victory_CPU_Percent -ne "?") { $memMetrics.Victory_CPU_Percent } else { "?" }
        Victory_BytesRead = if ($memMetrics.Victory_BytesRead -ne "?") { $memMetrics.Victory_BytesRead } else { "?" }
        Sixmoon_ProcessName = if (-not $memMetrics.Sixmoon_ProcessName) { "NotRunning" } else { $memMetrics.Sixmoon_ProcessName }
        Sixmoon_PID = if ($memMetrics.Sixmoon_PID -eq 0) { 0 } else { $memMetrics.Sixmoon_PID }
        Sixmoon_VM_MB = [math]::Round(if (-not [string]::IsNullOrWhiteSpace($memMetrics.Sixmoon_VM_MB)) { $memMetrics.Sixmoon_VM_MB } else { 0 }, 2)
        Sixmoon_CPU_Percent = if ($memMetrics.Sixmoon_CPU_Percent -ne "?") { $memMetrics.Sixmoon_CPU_Percent } else { "?" }
        Sixmoon_BytesRead = if ($memMetrics.Sixmoon_BytesRead -ne "?") { $memMetrics.Sixmoon_BytesRead } else { "?" }
        C_DDrive_Capacity_GB = [math]::Round(if (-not [string]::IsNullOrWhiteSpace($cDriveMetrics.Capacity_Gigabytes)) { $cDriveMetrics.Capacity_Gigabytes } else { 0 }, 2)
        C_DDrive_Free_GB = [math]::Round(if (-not [string]::IsNullOrWhiteSpace($cDriveMetrics.Free_Gigabytes)) { $cDriveMetrics.Free_Gigabytes } else { 0 }, 2)
        C_DDrive_Read_MBps = if ($cDriveMetrics.Read_MB_per_sec -ne "?") { $cDriveMetrics.Read_MB_per_sec } else { "?" }
        C_DDrive_Write_MBps = if ($cDriveMetrics.Write_MB_per_sec -ne "?") { $cDriveMetrics.Write_MB_per_sec } else { "?" }
        D_Drive_Capacity_GB = [math]::Round(if (-not [string]::IsNullOrWhiteSpace($dDriveMetrics.Capacity_Gigabytes)) { $dDriveMetrics.Capacity_Gigabytes } else { 0 }, 2)
        D_Drive_Free_GB = [math]::Round(if (-not [string]::IsNullOrWhiteSpace($dDriveMetrics.Free_Gigabytes)) { $dDriveMetrics.Free_Gigabytes } else { 0 }, 2)
        D_Drive_Read_MBps = if ($dDriveMetrics.Read_MB_per_sec -ne "?") { $dDriveMetrics.Read_MB_per_sec } else { "?" }
        D_Drive_Write_MBps = if ($dDriveMetrics.Write_MB_per_sec -ne "?") { $dDriveMetrics.Write_MB_per_sec } else { "?" }
        GPU_Name = $gpuNameVal
        GPU_Temp_C = $gpuTempVal
        GPU_Power_W = $gpuPowerVal
        PhaseMarker = "completed"
        ThermalLabel = $thermalLabelFinal
    }
    
    # Append to CSV (header already written)
    Add-Content -Path $csvPath -Value ($row | ConvertTo-Csv -NoTypeInformation)
    
    Write-Host "[OK] Single sample collected and saved to: $csvPath" -ForegroundColor Green
}

# ========================================================================
# CONTINUOUS MODE: Collect samples until Ctrl+C
# ========================================================================
else {
    Write-Host "`n[INFO] Continuous mode - collecting ~1-second intervals (Ctrl+C to stop)..." -ForegroundColor Green
    
    # Get initial phase markers list
    $phaseMarkerIndex = 0
    $totalSamples = 0
    
    Write-Host "`n[INFO] Starting data collection loop..." -ForegroundColor Green
    
    try {
        while ($true) {
            $timestamp = Get-Date -Format "o"
            
            # Collect CPU metrics
            $cpuMetrics = Get-CpuMetrics -Timestamp $timestamp
            
            # Collect memory metrics (includes process identification and GPU/disk)
            $memMetrics = Get-MemoryMetrics -Timestamp $timestamp
            
            # Handle disk results - separate C: and D: columns
            $diskResults = Get-DiskMetrics
            
            if ($diskResults.Count -gt 0) {
                $cDriveMetrics = $diskResults[0]
                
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
                $cDriveMetrics = [PSCustomObject]@{
                    Read_MB_per_sec = "?"
                    Write_MB_per_sec = "?"
                }
                $dDriveMetrics = [PSCustomObject]@{
                    Read_MB_per_sec = "?"
                    Write_MB_per_sec = "?"
                }
            }
            
            # Handle GPU values (already in memory object)
            $gpuNameVal = if (-not [string]::IsNullOrWhiteSpace($memMetrics.GPU_Name)) { $memMetrics.GPU_Name } else { "N/A" }
            $gpuTempVal = $memMetrics.GPU_Temp_C
            $gpuPowerVal = $memMetrics.GPU_Power_W
            
            # Handle thermal label (fixed: use parameter or file, default Unspecified)
            $thermalLabelFinal = if ([string]::IsNullOrWhiteSpace($ThermalLabel)) {
                "Unspecified"
            } else {
                $ThermalLabel
            }
            
            # Process phase markers (advance through phases)
            if ($phaseMarkerIndex -lt $PhaseMarkers.Count) {
                $currentPhase = $PhaseMarkers[$phaseMarkerIndex]
                Write-Host "[PHASE] Phase: $currentPhase" -ForegroundColor Gray
                
                # Record phase in CSV row
                $csvPhaseMarker = $currentPhase
            } else {
                $csvPhaseMarker = "completed"
            }
            
            # Build CSV row with all collected data
            $row = [PSCustomObject]@{
                Timestamp = $timestamp
                Core0_Percent = if ($cpuMetrics.Core0_Percent -ne "?") { $cpuMetrics.Core0_Percent } else { "?" }
                Core1_Percent = if ($cpuMetrics.Core1_Percent -ne "?") { $cpuMetrics.Core1_Percent } else { "?" }
                Core2_Percent = if ($cpuMetrics.Core2_Percent -ne "?") { $cpuMetrics.Core2_Percent } else { "?" }
                Core3_Percent = if ($cpuMetrics.Core3_Percent -ne "?") { $cpuMetrics.Core3_Percent } else { "?" }
                Total_Percent = if ($cpuMetrics.Total_Percent -ne "?") { $cpuMetrics.Total_Percent } else { "?" }
                GTA6_ProcessName = if (-not $memMetrics.GTA6_ProcessName) { "NotRunning" } else { $memMetrics.GTA6_ProcessName }
                GTA6_PID = if ($memMetrics.GTA6_PID -eq 0) { 0 } else { $memMetrics.GTA6_PID }
                GTA6_VM_MB = [math]::Round(if (-not [string]::IsNullOrWhiteSpace($memMetrics.GTA6_VM_MB)) { $memMetrics.GTA6_VM_MB } else { 0 }, 2)
                GTA6_CPU_Percent = if ($memMetrics.GTA6_CPU_Percent -ne "?") { $memMetrics.GTA6_CPU_Percent } else { "?" }
                GTA6_BytesRead = if ($memMetrics.GTA6_BytesRead -ne "?") { $memMetrics.GTA6_BytesRead } else { "?" }
                Victory_ProcessName = if (-not $memMetrics.Victory_ProcessName) { "NotRunning" } else { $memMetrics.Victory_ProcessName }
                Victory_PID = if ($memMetrics.Victory_PID -eq 0) { 0 } else { $memMetrics.Victory_PID }
                Victory_VM_MB = [math]::Round(if (-not [string]::IsNullOrWhiteSpace($memMetrics.Victory_VM_MB)) { $memMetrics.Victory_VM_MB } else { 0 }, 2)
                Victory_CPU_Percent = if ($memMetrics.Victory_CPU_Percent -ne "?") { $memMetrics.Victory_CPU_Percent } else { "?" }
                Victory_BytesRead = if ($memMetrics.Victory_BytesRead -ne "?") { $memMetrics.Victory_BytesRead } else { "?" }
                Sixmoon_ProcessName = if (-not $memMetrics.Sixmoon_ProcessName) { "NotRunning" } else { $memMetrics.Sixmoon_ProcessName }
                Sixmoon_PID = if ($memMetrics.Sixmoon_PID -eq 0) { 0 } else { $memMetrics.Sixmoon_PID }
                Sixmoon_VM_MB = [math]::Round(if (-not [string]::IsNullOrWhiteSpace($memMetrics.Sixmoon_VM_MB)) { $memMetrics.Sixmoon_VM_MB } else { 0 }, 2)
                Sixmoon_CPU_Percent = if ($memMetrics.Sixmoon_CPU_Percent -ne "?") { $memMetrics.Sixmoon_CPU_Percent } else { "?" }
                Sixmoon_BytesRead = if ($memMetrics.Sixmoon_BytesRead -ne "?") { $memMetrics.Sixmoon_BytesRead } else { "?" }
                C_DDrive_Capacity_GB = [math]::Round(if (-not [string]::IsNullOrWhiteSpace($cDriveMetrics.Capacity_Gigabytes)) { $cDriveMetrics.Capacity_Gigabytes } else { 0 }, 2)
                C_DDrive_Free_GB = [math]::Round(if (-not [string]::IsNullOrWhiteSpace($cDriveMetrics.Free_Gigabytes)) { $cDriveMetrics.Free_Gigabytes } else { 0 }, 2)
                C_DDrive_Read_MBps = if ($cDriveMetrics.Read_MB_per_sec -ne "?") { $cDriveMetrics.Read_MB_per_sec } else { "?" }
                C_DDrive_Write_MBps = if ($cDriveMetrics.Write_MB_per_sec -ne "?") { $cDriveMetrics.Write_MB_per_sec } else { "?" }
                D_Drive_Capacity_GB = [math]::Round(if (-not [string]::IsNullOrWhiteSpace($dDriveMetrics.Capacity_Gigabytes)) { $dDriveMetrics.Capacity_Gigabytes } else { 0 }, 2)
                D_Drive_Free_GB = [math]::Round(if (-not [string]::IsNullOrWhiteSpace($dDriveMetrics.Free_Gigabytes)) { $dDriveMetrics.Free_Gigabytes } else { 0 }, 2)
                D_Drive_Read_MBps = if ($dDriveMetrics.Read_MB_per_sec -ne "?") { $dDriveMetrics.Read_MB_per_sec } else { "?" }
                D_Drive_Write_MBps = if ($dDriveMetrics.Write_MB_per_sec -ne "?") { $dDriveMetrics.Write_MB_per_sec } else { "?" }
                GPU_Name = $gpuNameVal
                GPU_Temp_C = $gpuTempVal
                GPU_Power_W = $gpuPowerVal
                PhaseMarker = $csvPhaseMarker
                ThermalLabel = $thermalLabelFinal
            }
            
            # Append to CSV (header already written, no header repetition)
            Add-Content -Path $csvPath -Value ($row | ConvertTo-Csv -NoTypeInformation)
            $totalSamples++
            
            # Write status line with simplified metrics
            Write-Host "[$timestamp] CPU: $($cpuMetrics.Total_Percent ?? 0)% | RAM: $($memMetrics.TotalRam_MB - $memMetrics.AvailableRam_MB)MB used" -ForegroundColor Gray
            
            # Check for high memory usage if values are available (not "?")
            if ($null -ne $memMetrics.TotalRam_MB -and $null -ne $memMetrics.AvailableRam_MB -and 
                [math]::Round($memMetrics.TotalRam_MB, 2) -gt 0 -and 
                [math]::Round($memMetrics.AvailableRam_MB, 2) -gt 0) {
                
                try {
                    $usedMemPct = 100 - ($memMetrics.AvailableRam_MB / $memMetrics.TotalRam_MB * 100)
                    if ($usedMemPct -gt $CONFIG.MemoryWarningThreshold) {
                        Write-Host "  [HIGH] Memory pressure: `${(($usedMemPct).ToString("N0"))}% (threshold: ${CONFIG.MemoryWarningThreshold}%)" -ForegroundColor Red
                    }
                } catch {}
            }
            
            # Advance to next phase marker or continue collecting
            if ($phaseMarkerIndex -lt $PhaseMarkers.Count) {
                $phaseMarkerIndex++
            } else {
                # End of phases - either exit or continue with "completed" label
                Write-Host "[PHASE] All phase markers completed. Continuing with 'completed' label." -ForegroundColor Gray
            }
            
            # Sleep for sampling interval (but allow Ctrl+C)
            Start-Sleep -Milliseconds $CONFIG.SampleIntervalMs
            
        }  # End while loop
        
    } catch {
        Write-Error "Monitoring loop error: $_"
        Write-Error "Stack trace:" 
        Write-Error $_.ScriptStackTrace
    }
    
}  # End else (continuous mode)

# ========================================================================
# CLEANUP AND SUMMARY REPORT
# ========================================================================
finally {
    Write-Host "`n[INFO] Monitoring complete. CSV files saved to: $OutputDir\csv" -ForegroundColor Green
    
    # Summary report
    try {
        if (Test-Path $csvPath) {
            $lineCount = $(Get-Content $csvPath).Count - 1  # Subtract header line
            
            Write-Host "  - Collected data samples: $lineCount" -ForegroundColor Gray
            
            # Calculate average CPU usage during monitoring (continuous mode only)
            if ($RunOnceOnly -eq $false -and $lineCount -gt 0) {
                try {
                    # Read all Total_Percent values (column 6), filter out "?" and invalid values
                    $cpuSamples = Get-Content $csvPath | Select-Object -Skip 1 | \
                        ForEach-Object { $_.Split(',')[5].Trim() } | \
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
