# Seven8Nine V2 Performance Monitor

A small, read-only PowerShell 5.1 sampler for comparing Foxhound and Sixmoon. It does not launch the game, alter runtime settings, clear caches, or modify game/runtime files.

## Start

Open Windows PowerShell 5.1 and run:

    Set-ExecutionPolicy -Scope Process Bypass
    .\FoxhoundMonitor.ps1 -CacheState Unspecified

The default game path is D:\GTA6.X.v1.0.2.1\game_scarlett_master.exe. Override it with -GamePath if needed. Output is written to a new timestamped CSV under D:\S8N-v2\logs\csv.

For one sample only:

    .\FoxhoundMonitor.ps1 -RunOnce -CacheState Warm

## Phase markers

The monitor never advances phases automatically. While it is running, set the marker file from a second PowerShell window:

    Set-Content -Path 'D:\S8N-v2\tools\monitor\phase.txt' -Value 'still_1'
    Set-Content -Path 'D:\S8N-v2\tools\monitor\phase.txt' -Value 'move_60s'
    Set-Content -Path 'D:\S8N-v2\tools\monitor\phase.txt' -Value 'still_2'

Each sample records the current marker. Missing or invalid values are recorded as Unmarked. The file is a user-controlled label; it does not detect movement or pause state.

## Cache-state label

Use -CacheState Cold, -CacheState Warm, or leave Unspecified. This is an operator label, not inferred from temperature or cache inspection. Do not clear caches merely to create a cold run.

## Metrics and limitations

- CPU: aggregate plus eight logical-processor counters. The i3-12100F has 8 logical processors; these are logical instances, not physical-core aggregates.
- Memory: visible RAM, available RAM, system committed bytes, and commit limit. Missing PerfMon values are recorded as ?.
- Disk: C: and D: logical-volume read/write throughput in MB/s. Missing counters are ?.
- Processes: GTA6 (game_scarlett_master), Foxhound (victory), and Sixmoon (sixmoon) are matched by process name without .exe. Multiple instances are aggregated. Working set, cumulative process I/O, PID list, and CPU percentage are recorded. Process CPU is normalized to total logical-processor capacity; the first observation after process start is FirstSample.
- GPU: deliberately not sampled in this lightweight version. Do not treat missing GPU fields as zero; use a separately validated GPU telemetry tool if required.
- Sampling is approximately once per second. Counter reads add some overhead; keep the same monitor version and settings for both candidates.

## CSV behavior

Every run creates a new file named s8n-monitor-yyyyMMdd-HHmmss.csv. It writes one header and one data row per sample; it never appends to an earlier run's file.

Press Ctrl+C in the monitor window to stop. The CSV remains in the output directory.

## Benchmark discipline

Use the same save, location, graphics settings, route, and monitor version for each candidate. Label cache state explicitly and compare cold and warm runs separately. The monitor does not validate shader-cache state. Gameplay benchmarks must be performed by the user, not an automated agent.
