# Foxhound Monitor for GTA VI - Instructions

## Quick Start

### Running the Monitor (Normal Mode)

```powershell
# Run with game path and phase markers
D:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe `
  -ExecutionPolicy Bypass `
  -File "D:\S8N-v2\tools\monitor\FoxhoundMonitor.ps1" `
  -GamePath "D:\GTA6.X.v1.0.2.1\game_scarlett_master.exe" `
  -OutputDir "D:\S8N-v2\logs" `
  -PhaseMarkers @("still_1", "move_60s", "still_2")
```

### Expected Output

- **CSV files** saved to: `D:\S8N-v2\logs\csv\metrics.csv`
- **Header file**: `D:\S8N-v2\logs\csv\metrics_header.csv`
- **Phase markers** logged as timestamps in CSV column `PhaseMarker`
- **Thermal labels** (Cold/Warm/Hot) in CSV column `ThermalLabel`

## Metrics Collected (Normal Mode: ~1s interval)

| Metric | Status | Notes |
|--------|--------|-------|
| Per-core CPU usage (0-3) | ✅ Available | Via Windows PerfMon counters |
| Total CPU usage | ✅ Available | `_Total` processor counter |
| GTA6 process memory | ⚠️ If running | Reads `WorkingSet` of matching process |
| System RAM / Committed | ✅ Available | Physical + pagefile info |
| GPU metrics | ⚠️ Partial | Temperature/power if WMI exposes them |
| Dedicated/Shared memory | ❌ Not available | Windows does not expose this reliably without DXGI context |
| C:/D: disk activity | ✅ Available | Read/write bytes/sec via PerfMon |
| Process I/O (GTA6) | ⚠️ If running | Bytes read counter if process exists |

## Known Unavailable Metrics & Why

### GPU Dedicated/Shared Memory Split
- **Status**: NOT REPORTED
- **Why**: Windows WMI (`root\wmi`) does not expose dedicated/shared memory splits. DXGI Debug API requires a live application context with `d3d12dbg.dll` loaded, which is only available when the game/runtime is actively using debug layer. Without this, metrics are marked as "?" in output.

### GPU Utilization Percentage
- **Status**: NOT REPORTED  
- **Why**: NVIDIA does not expose `% utilization` via standard WMI on newer drivers. Only occupancy and kernel execution time counters exist, which require different access patterns not implemented here.

## Phase Markers

The script accepts these phase markers to structure workload profiling:

| Marker | Behavior |
|--------|----------|
| `still_1` | Initial idle/baseline period (first ~10s) |
| `move_60s` | 60-second active gameplay/cycle period |
| `still_2` | Final cool-down/idle period (last ~10s) |

Markers are logged with exact timestamps in CSV output for correlation with other metrics.

## PresentMon Capture (Separate from Logger)

PresentMon is a separate tool for frame capture and runtime profiling. It:
- Runs independently of PowerShell logger
- Is checked at startup for version and command syntax
- Must be launched separately using its own CLI or GUI

### Finding PresentMon Location
```powershell
# Expected locations (in order):
$env:LOCALAPPDATA\Microsoft\XBOX\PresentMon\PresentMon.exe
D:\S8N-v2\tools\monitor\PresentMon.exe
```

If found, the script outputs its version and capture command syntax to stdout.

## Stopping the Monitor

The monitor stops automatically when:
1. You interrupt it with `Ctrl+C` (graceful shutdown)
2. The game process ends (if launched by script)
3. The loop completes (if `-RunOnceOnly:$true`)

### Cleanup (Not Required)
```powershell
# Optional: Remove collected logs
Remove-Item -Path "D:\S8N-v2\logs\csv\*.csv" -Force
```

## Output File Locations

| File | Location | Description |
|------|----------|-------------|
| `metrics.csv` | `D:\S8N-v2\logs\csv\` | Time-series data (1s samples) |
| `metrics_header.csv` | `D:\S8N-v2\logs\csv\` | CSV header with column names |

## Configuration Tuning

Edit `$CONFIG` block at top of script to adjust:

```powershell
$CONFIG = @{
    SampleIntervalMs = 1000        # Sampling interval (ms)
    MemoryWarningThreshold = 80    # Warning at % total memory
    WarmCpuTempC = 70              # Warm thermal threshold
}
```

## Important Notes

- **DO NOT modify**: game executable, runtime files, or cache directories
- **DO NOT clear caches**: monitor logs to D: only
- **No gameplay benchmarks**: this is monitoring, not benchmarking
- **CSV timestamps**: ISO 8601 format (sortable in Excel/Python/Pandas)

## Troubleshooting

### CSV not being written?
```powershell
# Check if output directory is writable
Test-Path "D:\S8N-v2\logs"
New-Item -ItemType Directory -Force "D:\S8N-v2\logs" | Out-Null
```

### GPU metrics showing "?"
This is expected - Windows WMI does not reliably expose GPU memory or utilization. Check NVIDIA control panel for alternative monitoring tools.

### PresentMon not found?
This is optional - the PowerShell logger works independently. Install PresentMon via Microsoft Store or Epic launcher if frame capture is needed separately.
