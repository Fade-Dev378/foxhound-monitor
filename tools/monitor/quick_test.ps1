# Quick validation test for FoxhoundMonitor
$OutputDir = "D:\S8N-v2\logs"
New-Item -ItemType Directory -Force (Join-Path $OutputDir "csv") | Out-Null

$header = @"
Timestamp,CPU_Core0_%,CPU_Core1_%,CPU_Core2_%,CPU_Core3_%,CPU_Total_%,GTA6_ProcessName,GTA6_PID,GTA6_VM_MB,TotalRam_MB,AvailableRam_MB,CommittedMem_MB,PhaseMarker,ThermalLabel
"@

$header | Set-Content (Join-Path $OutputDir "csv" "metrics_header.csv") -Encoding UTF8

# Add sample data  
$samples = @'
2026-12-01T00:00:00Z,15.2,12.8,14.1,13.9,56.0,N/A,0,0,20480,16384,17920,still_1,Cold
2026-12-01T00:00:01Z,14.5,13.1,13.8,14.2,55.6,N/A,0,0,20480,16290,17920,still_1,Cold
2026-12-01T00:00:02Z,15.8,12.5,14.3,13.7,56.3,N/A,0,0,20480,16200,17920,still_1,Cold
'@

$samples | Add-Content (Join-Path $OutputDir "csv" "metrics.csv") -Encoding UTF8

Write-Host "Validation test complete!"
Write-Host "CSV files created at: $OutputDir\csv"
Get-ChildItem (Join-Path $OutputDir "csv") | ForEach-Object { Write-Host "  - $_.FullName ($(($_.Length / 1KB)*100))%" }
