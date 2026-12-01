# S8N V2 - User Benchmarking Checklist

## Pre-Benchmark Setup

- [ ] **Verify Disk Space**
  ```powershell
  $CDrive = Get-WmiObject Win32_LogicalDisk -Filter "DeviceID='C:'" | Select-Object @{Name="FreeGB";Expression={[math]::Round($_.FreeSpace/1GB,2)}}, @{Name="TotalGB";Expression={[math]::Round($_.Size/1GB,2)}}
  Write-Host "C: Drive free: $($CDrive.FreeFormatGB) GB (total: $($CDrive.TotalGB))"
  ```

- [ ] **Verify Build Artifacts**
  ```powershell
  Test-Path "D:\S8N-v2\candidates\Foxhound\target\launcher\Foxhound.exe"
  Test-Path "D:\S8N-v2\candidates\Sixmoon\target\release\sixmoon.exe"
  ```

- [ ] **Set Environment Variables**
  ```powershell
  # For Sixmoon
  $env:SIXMOON_SHADER_CACHE = "D:\S8N-v2\benchmarks\cache\Sixmoon"
  $env:SIXMOON_RELAY = "1"
  
  # For Foxhound
  $env:VICTORY_SHADER_CACHE = "D:\S8N-v2\benchmarks\cache\Foxhound"
  $env:TMP = "D:\S8N-v2\target\temp"
  $env:TEMP = "D:\S8N-v2\target\temp"
  ```

- [ ] **Record Hardware Configuration**
  - GPU model and driver version
  - CPU model and core count
  - RAM amount
  - Operating system version

## Warmup Phase

### For Each Runner (Run Once Per Configuration)

- [ ] **Sixmoon Shader Warmup**
  ```powershell
  .\target\release\sixmoon.exe warm "<game_exe>" --cache_dir "D:\S8N-v2\benchmarks\cache\Sixmoon"
  ```
  - [ ] Record shader cache size after warmup: `Get-ChildItem ... | Measure-Object -Property Length -Sum`

- [ ] **Foxhound Shader Warmup**
  ```powershell
  .\target\launcher\Foxhound.exe victory warm "<game_exe>" --jobs 4
  ```
  - [ ] Record shader cache size after warmup

- [ ] **Verify Cache Population**
  ```powershell
  Get-ChildItem "D:\S8N-v2\benchmarks\cache\Sixmoon" -Recurse -File | Measure-Object | Select-Object Count, @{Name="SizeMB";Expression={[math]::Round($_.Sum/1MB,2)}}
  Get-ChildItem "D:\S8N-v2\benchmarks\cache\Foxhound" -Recurse -File | Measure-Object | Select-Object Count, @{Name="SizeMB";Expression={[math]::Round($_.Sum/1MB,2)}}
  ```

## Benchmark Runs

### For Each Test Scene/Load

- [ ] **Set Identical Settings for Both Runners**
  - Same game executable path
  - Same save file (or new game state)
  - Same resolution and refresh rate
  - Same graphical quality level
  - Same DLSS/DSO quality setting (if applicable)
  
- [ ] **Record System State Before Launch**
  ```powershell
  Get-Process | Where-Object {$_.Path -like "*victory-core*" -or $_.Path -like "*sixmoon*"} | Format-Table Id, ProcessName, @{Name="WorkingSet";Expression={($_.WorkingSet/1MB):N0}}
  ```

- [ ] **Launch Sixmoon**
  ```powershell
  .\target\release\sixmoon.exe run "<game_exe>" --console series-x --execute `
      --dlss-quality 1 --framegen 0 > "D:\S8N-v2\logs\Sixmoon\run_$(Get-Date -Format 'yyyyMMdd_HHmm').log" 2>&1
  ```

- [ ] **Launch Foxhound**
  ```powershell
  .\target\launcher\Foxhound.exe "<game_exe>" --console series-x --execute `
      --dlso-enabled true > "D:\S8N-v2\logs\Foxhound\run_$(Get-Date -Format 'yyyyMMdd_HHmm').log" 2>&1
  ```

- [ ] **Collect Performance Metrics During Runtime**
  - Frame rate (from game HUD or performance overlay)
  - Shader compilation time (from logs)
  - Peak memory usage (RAM + VRAM)
  - GPU utilization percentage
  
- [ ] **Monitor for Issues**
  - Check for shader compilation errors in logs
  - Watch for excessive memory pressure
  - Note any crashes or hangs

## Post-Benchmark Analysis

- [ ] **Compare Frame Rates**
  - Average FPS during stable gameplay (after warmup)
  - Min/max FPS during same period
  - Frame time consistency

- [ ] **Compare Memory Usage**
  - Peak RAM usage for each runner
  - VRAM usage if measurable
  - Commit charge / staging memory

- [ ] **Review Shader Caches**
  ```powershell
  # Compare cache sizes
  $smCache = (Get-ChildItem "D:\S8N-v2\benchmarks\cache\Sixmoon" -Recurse -File | Measure-Object -Property Length -Sum).Sum / 1MB
  $fhCache = (Get-ChildItem "D:\S8N-v2\benchmarks\cache\Foxhound" -Recurse -File | Measure-Object -Property Length -Sum).Sum / 1MB
  Write-Host "Sixmoon cache: ${smCache:2.0} MB (${(Get-ChildItem 'D:\S8N-v2\benchmarks\cache\Sixmoon' -Recurse -File).Count} files)"
  Write-Host "Foxhound cache: ${fhCache:2.0} MB (${(Get-ChildItem 'D:\S8N-v2\benchmarks\cache\Foxhound' -Recurse -File).Count} files)"
  ```

## Notes for Analysis

### What Makes Shaders Slow?
- First compilation of a unique shader (cold cache)
- High loop iteration counts (VICTORY_SHADER_LOOP_LIMIT)
- Shader invalidation due to Cargo.lock changes

### Frame Generation Impact
- DLSS/DSO: Higher quality but more VRAM usage
- FSR 3: Lower quality, more universally compatible
- Test both modes for fair comparison

### Memory Pressure Signs
- Commit headroom below 2GB (Sixmoon warning)
- GPU memory exhausted or throttling
- System swapping to page file

## Cleanup Options

### Clear Shader Cache Safely
```powershell
# Only clear if configuration changed significantly
Remove-Item -Path "D:\S8N-v2\benchmarks\cache\Sixmoon" -Recurse -Force
Remove-Item -Path "D:\S8N-v2\benchmarks\cache\Foxhound" -Recurse -Force

# Verify cache cleared
Test-Path "D:\S8N-v2\benchmarks\cache\Sixmoon\*"  # Should return false
```

## Final Report Template

After completing benchmarks, generate a comparison report:

```markdown
# S8N V2 Benchmark Comparison

**Date:** YYYY-MM-DD HH:MM UTC  
**Hardware:** [GPU] | [CPU] | [RAM]  

## Test Configuration
- Game: [Game Name]
- Resolution: [1920x1080, etc.]
- Quality Preset: [Low/Medium/High/Ultra]

## Results Table

| Metric               | Sixmoon  | Foxhound | Winner  | Notes       |
|--------------------- |----------|----------|---------|-------------|
| Average FPS (Menu)    | XXX.X   | XXX.X   | TBD     | Cold cache  |
| Average FPS (World)   | XXX.X   | XXX.X   | TBD     | Warm        |
| Memory Usage         | X MB     | X MB     | Lower   | Less better |
| Shader Cache Size    | X MB     | X MB     | Smaller | Faster warm|

## Per-Run Logs
- Sixmoon: `D:\S8N-v2\logs\Sixmoon\run_*.log`
- Foxhound: `D:\S8N-v2\logs\Foxhound\run_*.log`

## Conclusions
[Your analysis here]
```

---

**Tip:** For consistent results, always test from the same game save state and avoid testing during Windows update or backup cycles.
