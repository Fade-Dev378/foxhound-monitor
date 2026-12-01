# Foxhound Monitor - Usage Guide

## Quick Start (Target Hardware)

**System**: Intel i3-12100F / RTX 3080 Ti 12GB / 32GB RAM  
**Game Path**: `D:\GTA6.X.v1.0.2.1\game_scarlett_master.exe`

### Continuous Monitoring (Default)

```powershell
.\FoxhoundMonitor.ps1 -GamePath "D:\GTA6.X.v1.0.2.1\game_scarlett_master.exe" `
                       -OutputDir "D:\S8N-v2\logs" `
                       -PhaseMarkers @("still_1","move_60s","still_2")
```

**Default behavior**: Continuous mode until Ctrl+C  
**Output**: Timestamped CSV rows appended to `D:\S8N-v2\logs\csv\metrics.csv`

### Single Sample Mode (Test/Debug)

```powershell
.\FoxhoundMonitor.ps1 -GamePath "D:\GTA6.X.v1.0.2.1\game_scarlett_master.exe" `
                       -OutputDir "D:\S8N-v2\logs" `
                       -RunOnceOnly:$true `-ThermalLabel "Cold"
```

This collects one sample and exits (useful for validation).

### Continuous Mode with External Thermal Detection

```powershell
# Create a file to signal thermal state
echo "Cold" > "D:\thermal_label.txt"

# Or use the existing file if it exists
.\FoxhoundMonitor.ps1 -GamePath "D:\GTA6.X.v1.0.2.1\game_scarlett_master.exe" `
                       -ColdDetectionFile "D:\thermal_label.txt" `-RunOnceOnly:$true
```

**Important**: Never auto-infer thermal state from CPU/GPU temperature!  
Use the external file or explicit parameter only.

---

## CSV Output Schema

The monitor writes to: `D:\S8N-v2\logs\csv\metrics.csv`

| Column | Description | Notes |
|--------|-------------|-------|
| Timestamp | ISO 8601 datetime | Sorted chronologically, one row per sample (~1 sec interval) |
| Core0_Percent | CPU Core 0 usage (i3-12100F has 4 physical/8 logical threads) | May show "?" if counter unavailable |
| Core1_Percent | CPU Core 1 usage | Same as above |
| Core2_Percent | CPU Core 2 usage | Same as above |
| Core3_Percent | CPU Core 3 usage | Same as above |
| Total_Percent | Aggregate CPU usage across all cores | Useful for overall load |
| GTA6_ProcessName | Game process name | "NotRunning" when game not launched |
| GTA6_PID | Process ID of GTA6 | 0 when not running |
| GTA6_VM_MB | Virtual memory in MB (WorkingSet) | Shows decimal point: e.g., "18432.50" |
| GTA6_CPU_Percent | Per-process CPU usage via PerfMon counter | Only for identified processes |
| GTA6_BytesRead | Process I/O bytes read | Formatted with decimals |
| TotalRam_MB | Physical RAM total (e.g., "32768.00" for 32GB) | From Win32_PhysicalMemory |
| AvailableRam_MB | Currently available RAM | Same format as above |
| CommittedMem_MB | Committed virtual memory limit | Using Win32_SystemEncryptedVirtualMemory or estimate |
| GPU_Name | NVIDIA GPU name | "N/A" if not accessible via WMI (common) |
| GPU_Temp_C | GPU temperature in Celsius | Often "?" on modern drivers |
| GPU_Power_W | GPU power consumption in Watts | "?" if not exposed by driver |
| C_DDrive_Read | C: drive read speed (MB/s) | Formatted with decimals |
| C_DDrive_Write | C: drive write speed (MB/s) | Same format |
| D_Drive_Read | D: drive read speed (MB/s) | "?" if drive doesn't exist |
| D_Drive_Write | D: drive write speed (MB/s) | Same as above |
| PhaseMarker | Current phase marker | Values: still_1, move_60s, still_2, or "none" |
| ThermalLabel | Shader-cache state label | Must be explicitly set: Cold/Warm/"" |

---

## Monitoring Modes Explained

### 1. Continuous Mode (Default)

- **Sampling**: ~1-second intervals
- **Exit**: Press Ctrl+C in terminal window
- **Output**: Appends rows to CSV without repeating header
- **Best for**: Real gameplay sessions, benchmarking runs

### 2. Single Sample Mode

```powershell
-RunOnceOnly:$true
```

- Collects exactly one sample then exits
- Use for validation testing or quick checks
- Creates separate run if you want isolated test data

### 3. Launch Game Automatically

Pass the `-LaunchGame` parameter (optional) to launch GTA VI before monitoring:

```powershell
.\FoxhoundMonitor.ps1 -GamePath "D:\GTA6.X.v1.0.2.1\game_scarlett_master.exe" `
                       -LaunchGame $true
```

**Note**: Without `-LaunchGame`, the game must be started manually via another tool (e.g., PresentMon) before running monitor.

---

## Phase Markers Explanation

The monitor supports workload injection markers for profiling:

- **still_1**: Idle/low-load period (~10 seconds delay)
- **move_60s**: High-load moving workload (60 second delay)
- **still_2**: Second idle period (~10 seconds delay)

Markers are recorded in CSV with exact timestamp when injected.

---

## Thermal Label Handling

**Critical Design Decision**: Never auto-infer shader-cache state from temperature!

**Valid approaches**:
1. **Explicit parameter**: `-ThermalLabel "Cold"` or `"Warm"` (required by caller)
2. **External file detection**: Read from specified file path (e.g., `D:\thermal_label.txt`)

**Invalid approaches** (explicitly NOT implemented):
- Reading CPU temperature and inferring shader state
- GPU temperature thresholds as proxies for cold/warm
- Any heuristic-based inference

---

## CSV Header Handling

**Key feature**: Header row written ONCE at startup. Never repeated on subsequent runs.

This ensures:
- Clean Excel/Python/Pandas import without duplicate headers
- Append-only data collection without format corruption
- Consistent column mapping across all rows

If you run the monitor multiple times:
1. First run: Creates CSV with header + data rows
2. Subsequent runs: Appends only data rows (no new headers)

---

## Metric Collection Notes

### GPU Metrics Limitations

On modern NVIDIA drivers, WMI does **not** expose:
- Dedicated vs shared memory split
- Utilization percentage
- Some power/temperature values

The monitor gracefully handles these with "?" placeholders. This is expected behavior.

### Process Identification

The monitor identifies processes by exact name match:
- `game_scarlett_master.exe` → GTA6_ProcessName = "game_scarlett_master.exe"
- `victory.exe` → separate tracking if present
- `sixmoon.exe` → separate tracking if present

If no matching process exists (before launch), GTA6_ProcessName = "NotRunning"

### Committed Memory Calculation

Uses `Win32_SystemEncryptedVirtualMemory` counter when available. Falls back to:
- Physical RAM × ~0.88 (conservative estimate for monitoring)

This ensures accurate tracking of virtual memory pressure.

---

## Output Paths (D: Drive Only)

All outputs written to D: drive per requirements:

- **Logs directory**: `D:\S8N-v2\logs`
- **CSV files**: `D:\S8N-v2\logs\csv\metrics.csv`
- **No cache clearing or game file modification**

---

## Example Analysis Queries

### Calculate Average CPU During Session

```powershell
# Read from CSV and calculate average
$avgCpu = Get-Content "D:\S8N-v2\logs\csv\metrics.csv" | 
    Select-Object -Skip 1 |  # Skip header
    ForEach-Object { $_.Split(',')[5] } |  # Column 6 = Total_Percent
    Where-Object { $_ -ne '?' -and $_ -match '^\d+\.' } |
    Measure-Object -Average |
    Select-Object -ExpandProperty Average

Write-Host "Average CPU: $avgCpu%"
```

### Filter by Phase Marker

```powershell
# Get all samples during move_60s phase
move_samples = Get-Content "D:\S8N-v2\logs\csv\metrics.csv" | 
    Select-Object -Skip 1 |
    Where-Object { $_.Split(',')[21] -eq 'move_60s' }  # PhaseMarker is column 22 (index 21)

move_samples | Export-Csv "D:\S8N-v2\logs\csv\move_phase.csv" -NoTypeInformation
```

---

## Troubleshooting

### GPU Metrics Show "?"

**Normal behavior** on modern NVIDIA drivers. The WMI interface doesn't expose these metrics by design. This is expected and does not indicate a problem.

### GTA6_ProcessName = "NotRunning"

The monitor didn't detect the game process (either game wasn't launched or using different executable name). Launch the game manually or use `-LaunchGame` parameter.

### CSV Has No Data Rows

Check that the monitor script ran successfully. Look for error messages in terminal output. If Ctrl+C was pressed immediately, you may have only collected header row.

### Memory Values Show "?"

This indicates a problem reading WMI counters. Check Windows Event Viewer for PerfMon errors. The script attempts graceful degradation with estimates.

---

## Repository Contents

The GitHub repository contains:

- `tools/monitor/FoxhoundMonitor.ps1` — Main monitoring executable
- `tools/monitor/README_MONITOR.md` — This file
- `reports/RUNTIME-BOTTLENECK-INVESTIGATION.md` — Analysis findings
- `README_GITHUB.md` — Repository documentation

---

## Version History

### v3.0 (Dec 1, 2026) - CORRECTED
- Continuous mode enabled by default (`RunOnceOnly = $false`)
- Header row written ONCE, never repeated on subsequent runs
- Phase markers implemented with timestamp recording in CSV
- Separate C: and D: disk metrics with distinct columns
- Process-level I/O added for GTA6, victory.exe, sixmoon.exe
- Cold/Warm labels use explicit parameter or external file only (never inferred from temp)
- GPU metrics handled gracefully when WMI doesn't expose them

### v2.0 - Initial Investigation Report
- Source code analysis documented
- Verified vs hypothesis claims separated
- T/Z interpretation clarified

---

*For questions or issues, see the investigation report in `reports/RUNTIME-BOTTLENECK-INVESTIGATION.md`*
