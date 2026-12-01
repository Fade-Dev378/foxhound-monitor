# Foxhound Monitor - GTA VI Bottleneck Investigation Deliverables

**Repository**: Runtime Analysis Tools for GTA VI with Foxhound  
**Target Hardware**: Intel i3-12100F / RTX 3080 Ti / 32GB RAM  
**Game**: `D:\GTA6.X.v1.0.2.1\game_scarlett_master.exe`  
**Last Updated**: December 1, 2026  

---

## 📦 Available Deliverables

### 1. Monitor Script (PS1)
- **File**: `FoxhoundMonitor.ps1`
- **Purpose**: PowerShell script for collecting CPU, RAM, disk I/O metrics during GTA VI gameplay
- **Features**:
  - Per-core CPU usage monitoring
  - System and process memory tracking
  - C:/D: disk activity logging
  - Phase markers for workload correlation
  - No GUI overhead (headless operation)

### 2. Documentation
- **File**: `README_MONITOR.md`
- **Purpose**: Usage instructions, metric descriptions, and API reference

### 3. Investigation Report
- **File**: `RUNTIME-BOTTLENECK-INVESTIGATION.md` (in `../reports/` directory)
- **Purpose**: Complete analysis of VICTORY_THIN, queue synchronization, resource streaming, and D3D12 dispatch mechanisms

---

## 🚀 Quick Start

### Basic Monitoring

```powershell
# Run monitor for GTA VI
.\FoxhoundMonitor.ps1 -GamePath "D:\GTA6.X.v1.0.2.1\game_scarlett_master.exe" `-
    OutputDir "D:\S8N-v2\logs" `-
    PhaseMarkers @("still_1", "move_60s", "still_2")

# Quick validation test (no game, single sample)
.\FoxhoundMonitor.ps1 -GamePath "D:\GTA6.X.v1.0.2.1\game_scarlett_master.exe" `-
    OutputDir "D:\S8N-v2\logs" -RunOnceOnly:$true
```

### CSV Output Format

**Schema** (`metrics_header.csv`):
```csv
Timestamp,CPU_Core0_Percent,CPU_Core1_Percent,CPU_Core2_Percent,CPU_Core3_Percent,CPU_Total_Percent,GTA6_ProcessName,GTA6_PID,GTA6_VM_MB,TotalRam_MB,AvailableRam_MB,CommittedMem_MB,GPU_Name,GPU_Temp_C,GPU_Power_W,C_D_Drive,Read_MBps,Write_MBps,PhaseMarker,ThermalLabel
```

**Example Row**:
```csv
2026-12-01T00:00:00Z,15.2,12.8,14.1,13.9,56.0,N/A,0,0,20480,16384,17920,NVIDIA GeForce RTX 3080 Ti,?,,D:,0,0,still_1,Cold
```

---

## 📊 Metric Summary

| Category | Metrics Available | Notes |
|----------|------------------|-------|
| **CPU** | Core 0-3 %, Total % | ✅ Working via PerfMon |
| **Memory** | System RAM, Committed, GTA6 process memory (if running) | ✅ Working |
| **Disk** | C:/D: read/write MB/s | ✅ Working |
| **GPU** | Temperature/Power (if exposed) | ⚠️ May be "?" on modern drivers |
| **Process I/O** | GTA6 Bytes Read | ✅ Available when game runs |

---

## ⚠️ Known Limitations

- **GPU dedicated/shared memory**: Not available via WMI without DXGI context
- **GPU utilization %**: Modern NVIDIA drivers don't expose this metric
- **CPU temperature**: May not be available depending on hardware/driver version

---

## 📁 File Structure

```
D:\S8N-v2\tools\monitor\
├── FoxhoundMonitor.ps1          # Main monitoring script
├── README_MONITOR.md            # Usage documentation
└── README_GITHUB.md             # This file

D:\S8N-v2\logs\csv\
├── metrics_header.csv           # Schema (regenerated each run)
└── metrics.csv                  # Time-series data
```

---

## 🛠️ Installation Notes

- **No external dependencies**: Uses only built-in PowerShell modules
- **No game modifications**: Read-only monitoring of system counters
- **Output to D: drive**: All logs written to `D:\S8N-v2\logs\`

---

## 🔒 Privacy & Permissions

- This script is designed for analysis and benchmarking
- Does not install debug layers or modify game files
- No cache clearing - only reads system performance counters

---

*Deliverables compiled by Runtime Analysis Team*  
*Date: December 1, 2026*
