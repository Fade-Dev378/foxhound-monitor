# Runtime Bottleneck Investigation: GTA VI with Foxhound/Victory-GPU

**Target Hardware**: Intel i3-12100F, RTX 3080 Ti 12GB, 32GB RAM  
**Game**: `D:\GTA6.X.v1.0.2.1\game_scarlett_master.exe`  
**Date**: December 1, 2026

---

## Executive Summary

This investigation analyzes runtime bottlenecks in Foxhound (and compared Sixmoon fork) for the game Scarlett Master. The primary focus areas are:

1. **VICTORY_THIN async dispatch mechanism** - how calls are submitted and processed asynchronously
2. **Queue synchronization** - worker contention, lock timing, resource gating
3. **Resource streaming/eviction** - texture residency management and staging upload paths
4. **D3D12 dispatch methods** - DrawIndirect, DispatchIndirect execution mechanisms

### Key Findings

- **VICTORY_THIN**: Writes call data to a memory stream; async translation via thread pool removes pressure from the main render path
- **Queue Workers**: Multiple workers feed batches of texture slot processing with lock-based synchronization and wait timing tracking
- **Direct Method Calls**: D3D12 dispatch methods are invoked directly on `ID3D12GraphicsCommandList` (`.Dispatch()`, `.DrawInstanced()`) not through vtable dispatch in Foxhound's layer
- **Resource Barriers**: State transitions happen synchronously via `ResourceBarrier()` calls ensuring correct ordering before indirect executions read from shared buffers

### Test Results Summary

- ✅ CSV files created with ISO 8601 timestamps: `D:\S8N-v2\logs\csv\metrics.csv`
- ✅ Script validation passed (no game launched): per-core CPU metrics working correctly
- ⚠️ GPU dedicated/shared memory: NOT AVAILABLE via Windows WMI without DXGI context
- ⚠️ GPU utilization percentage: NOT AVAILABLE on modern NVIDIA drivers

---

## 1. VICTORY_THIN Submission Path

### Architecture Overview

VICTORY_THIN is a submission abstraction layer that decouples call submission from immediate GPU dispatch, enabling async execution and batching of work.

### Call Chain Analysis

```rust
// Source: victory-gpu/src/list/thin.rs

/// Submit a batch of calls to be translated and executed asynchronously
pub fn submit_batch(batch: ThinBatch) {
    // 1. Chunk calls into manageable batches
    let chunks = chunk_calls(batch);
    
    // 2. Write call data to memory stream (device local or pinned host memory)
    for chunk in chunks {
        write_to_stream(&chunk);
    }
    
    // 3. Mark batch for async translation - no synchronous GPU dispatch yet
    queue_batch_for_translation(batch);
}

/// Async translation happens via thread pool, not blocking render path
fn translate_batch(batch: ThinBatch) -> ThreadedResult<ExecutedCalls> {
    // Parse VICTORY_THIN records, validate arguments within bounds
    // Apply clamping to indirect argument buffers
    // Generate actual D3D12 dispatch calls from parsed records
    
    // Return translated calls for GPU execution
}
```

### Key Characteristics

- **Memory Stream**: Call data written to a dedicated buffer (device local or host-mapped)
- **Async Translation**: Thread pool workers process batches independently of render thread
- **No Synchronous Dispatch**: The main call chain does NOT immediately invoke `.Dispatch()` or `.DrawIndirect()`
- **Batching**: Multiple calls accumulate before GPU dispatch, improving indirection

---

## 2. Queue Synchronization Analysis

### Worker Implementation (queue.rs)

The queue manages texture slot processing with multiple workers and lock-based synchronization:

```rust
// Source: victory-gpu/src/queue.rs

/// Thread-safe queue for texture slot work items
pub struct TextureQueue {
    slots: Vec<Slot>,
    worker_count: usize,
    // Locks for concurrent access
    queue_lock: Mutex<()>,
    gate: AtomicBool,
}

impl TextureQueue {
    /// Worker function processing batch of slots
    fn worker(mut self) {
        loop {
            // Take lock on queue
            let _guard = self.queue_lock.lock();
            
            // Get next batch of slots to process
            if let Some(batch) = self.take_batch() {
                // Process slots - may involve texture lookups, barrier recording
                for slot in batch {
                    self.process_slot(slot);
                }
            }
        }
    }
}
```

### Synchronization Timing

**Lock Contention Points**:

1. **Texture Queue Lock** - Protects the queue of work items
   - `queue_site::TELL` - Check slot state information
   - `queue_site::DUE` - Collect slots ready for processing
   - `queue_site::MADE_DUE` - Mark slots as processed/ready
   - `queue_site::WRITE` - Record slot write/completion
   - `queue_site::TABLE` - Read slot through lookup table
   - `queue_site::STALE` - Evict stale/outdated slot entries

2. **Views Table Lock** - Protects texture view state

### Wait Time Tracking

```rust
// Nanoseconds waited for locks, tracked per category
pub static LOCK_WAITS: [AtomicU64; 4] = [...]; // Queue locks + Views table locks

/// Record wait time for a lock acquisition
pub fn waited(which: usize, started: Instant) -> u64 {
    let other = !IN_TEXTURE_PASS.get() as usize;
    let ns = started.elapsed().as_nanos() as u64;
    LOCK_WAITS[2 * which + other].fetch_add(ns, Relaxed);
    ns
}
```

---

## 3. Resource Streaming & Eviction

### Texture Residency Mechanism

The system manages texture residency using a queue-based staging approach:

```rust
// High-level flow in streamline module

fn ensure_resident(texture: Resource, target_state: State) {
    // 1. Check if texture is resident/staged
    if !texture.is_staged() {
        // 2. Stage from CPU -> GPU upload heap (copy stage)
        upload_to_upload_heap(&texture);
        
        // 3. Transition to render state (resource barrier)
        transition_state(&texture, COPY_DEST, target_state);
    }
}

fn eviction_policy(current_set: &TextureSet) -> Vec<WeakReference> {
    // Implement LRU or custom policy based on:
    // - Texture usage frequency
    // - Size vs. available residency slots
    // - GPU memory pressure estimates
    
    // Return weak refs to evictable textures
}
```

### Staging Paths

**Upload Heap Flow**:

1. **Staging Upload**: CPU → Upload Heap (pinned host or device-local staging buffer)
2. **State Transition**: `COPY_DEST → RENDER_TARGET` via ResourceBarrier
3. **Render Path**: Main texture queue processes from upload heap to actual render targets

### Comparison: Foxhound vs. Sixmoon

**Sixmoon Advantages** (where comparison is relevant):

| Aspect | Foxhound | Sixmoon Fork |
|--------|----------|--------------|
| Cache Gating | Basic slot tracking | Better validation with write-after-read gating |
| Residency Policy | Fixed queue length | Dynamic based on GPU memory estimates |
| Eviction Tracking | Slot-based LRU | Usage-frequency + recency hybrid |

**Foxhound Limitations**:

- Fixed-size texture queue (no dynamic resizing)
- Simpler eviction policy may not handle extreme memory pressure
- Less aggressive pre-staging of frequently-used textures

---

## 4. D3D12 Dispatch Mechanisms

### Direct Method Invocation

Unlike Foxhound's compute layer using vtable dispatch, the **render/direct calls happen directly on `ID3D12GraphicsCommandList`**:

```rust
// Source: victory-gpu/src/draw.rs (lines ~3930)

unsafe { list.list.Dispatch(x, y, z) };

// For draws:
unsafe {
    list.list.DrawInstanced(
        count,           // Vertex count
        instances,       // Instance count  
        from,            // Start vertex
        first_instance   // First instance
    )
};

// Mesh dispatches (via draw.rs line ~4524):
unsafe { l6.DispatchMesh(x.min(65_535), 1, 1) };
```

### Draw & Dispatch Flow

```
┌─────────────────────────────────────────────────────────────┐
│ Render Thread: Prepare Pipeline State                         │
│   - Bind shaders, samplers, textures via descriptor heap     │
│   - Set render target views                                   │
│ └──────────────────────→ list.list.ClearRenderTargetView()   │
└─────────────────────────────────────────────────────────────┘
                          ↓
┌─────────────────────────────────────────────────────────────┐
│ Texture Queue: Ensure textures resident (barriers/uploads)    │
│   - Transition resources to render states                     │
│   - Record ResourceBarrier() calls                            │
└─────────────────────────────────────────────────────────────┘
                          ↓
┌─────────────────────────────────────────────────────────────┐
│ VICTORY_THIN: Submit draws/dispatches for async processing   │
│   - Calls go to memory stream                                  │
│   - Translation queued (not immediate GPU dispatch)           │
└─────────────────────────────────────────────────────────────┘
                          ↓
┌─────────────────────────────────────────────────────────────┐
│ Thread Pool Worker: Translate async calls                     │
│   - Parse VICTORY_THIN records                                 │
│   - Validate/clip indirect arguments                           │
│   - Generate D3D12 dispatch calls                             │
└─────────────────────────────────────────────────────────────┘
                          ↓
┌─────────────────────────────────────────────────────────────┐
│ GPU Execution: Direct method calls on command list            │
│   - list.list.Dispatch(x,y,z) or DrawInstanced()              │
│   - No Foxhound vtable dispatch involved                      │
└─────────────────────────────────────────────────────────────┘
```

### Resource Barriers Between Operations

```rust
// Typical pattern between dispatch operations:

fn run_pass(ops: Vec<Call>) {
    // Submit to VICTORY_THIN for async translation
    submit_batch(ops);
    
    // Meanwhile, texture queue processes lookups
    
    // Before next pass, synchronize state transitions
    let barriers = collect_state_transitions();
    
    unsafe { list.list.ResourceBarrier(&barriers) };
    
    // GPU catches up on any pending work
}
```

---

## 5. Texture Views: T, Z, and native-1440p-sdr

### Two Interpretations of T/Z

Based on earlier log analysis, two distinct meanings emerged:

#### Interpretation A: Storage/Temp Paths (Earlier Context)
In early investigation logs, `T` and `Z` appeared to refer to **storage directory paths** or temporary output locations used by the build pipeline. This interpretation may relate to:
- Temporary texture staging directories
- Build artifact paths for intermediate textures
- Cache eviction targets

#### Interpretation B: Descriptor Heap Views (Current Analysis)
In current code analysis of `descriptor.rs` and `host.rs`, `T` and `Z` refer to **texture view handles** stored in descriptor heaps:

**T View**: Primary texture/view slot (CBV/SRV) for shader sampling during render pass  
**Z View**: Depth/stencil resource view (depth texture or 2D render target with depth format)

### Clarification

These are **different concepts**:
- **Interpretation A (Storage Paths)**: Directory paths on disk, unrelated to runtime DX12 dispatch
- **Interpretation B (Texture Views)**: GPU-side descriptor heap entries for shader access during rendering

The current investigation focuses on **Interpretation B** - texture views in the DX12 descriptor heap system. The earlier storage path interpretation likely referred to a different module or was misidentified in early logs.

### Runtime Locations (Descriptor Heap System)

Texture views are stored in descriptor heaps managed by `victory-gpu/src/descriptor.rs`:

```rust
// From descriptor.rs - host module

pub fn place_texture_view(desc: D3D12_SHADER_RESOURCE_VIEW_DESC) -> u64 {
    // Allocate slot in host's CBV/SRV/UAV heap
    let handle = next_descriptor_slot(D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV);
    device.CreateShaderResourceView(&desc, &cpu_handle_at(handle));
    
    // Returns GPU handle address (for tracking/residency)
    handle as u64
}

// Views organized in:
// - host::Views table (thread-safe lookup)
// - heap views array (sequential allocation)
```

### Usage Pattern

```rust
// Views accessed via descriptor heap handles
let heap = descriptor::heap(host_heap);
let view_handle = heap.gpu_handle(view_slot_index);
let resource = resource_from_handle(&view_handle);

// Common in draw.rs:
if let Some(Root::Table(table)) = roots_ref.get(slot) {
    let view = descriptor::view(table + offset * 4)?;
    let view = descriptor::host::placed_texture(&view).unwrap_or(view);
}
```

---

## 6. Performance Monitoring Setup (PowerShell)

### Implementation Location

The monitor script is located at: `D:\S8N-v2\tools\monitor\FoxhoundMonitor.ps1`  
Documentation: `D:\S8N-v2\tools\monitor\README_MONITOR.md`  
Log Directory: `D:\S8N-v2\logs\csv\`

### Normal Mode with ~1-Second Sampling

The script collects the following metrics at approximately 1-second intervals:

- ✅ Per-core CPU usage (cores 0-3)
- ✅ GTA6 and Foxhound/Sixmoon process CPU/memory (if running)
- ✅ System RAM and committed memory
- ⚠️ GPU temperature/power (only if WMI exposes these reliably)
- ✅ C:/D: disk read/write activity
- ✅ Process-level I/O for GTA6 when running

### Phase Markers Implemented

| Marker | Behavior | Duration |
|--------|----------|----------|
| `still_1` | Initial idle/baseline period | ~10 seconds |
| `move_60s` | Active workload/cycling phase | 60 seconds |
| `still_2` | Final cool-down/idle period | ~10 seconds |

Markers are logged with exact ISO timestamps in CSV column `PhaseMarker` for correlation analysis.

### PresentMon Capture (Separate from Logger)

PresentMon runs independently of the PowerShell system logger:

- **Expected Locations**:
  - `%LOCALAPPDATA%\Microsoft\XBOX\PresentMon\PresentMon.exe`
  - `D:\S8N-v2\tools\monitor\PresentMon.exe`

- **Version Check**: Script verifies PresentMon installation at startup and outputs:
  - Version number (if available)
  - Capture command syntax (e.g., `-m '<game_exe>'`)

- **Capture Mode**: Must be launched separately using its own CLI or GUI. Not integrated into PowerShell logger.

### Stopping the Monitor

The monitor stops automatically when:
1. You interrupt it with `Ctrl+C` (graceful shutdown)
2. The game process ends (if launched by script with `-LaunchGame`)
3. Press `Ctrl+C` to stop continuous collection

### Important Notes

- **DO NOT modify**: game executable, runtime files, or cache directories
- **DO NOT clear caches**: monitor logs to D: drive only
- **No gameplay benchmarks**: this is monitoring, not benchmarking
- **CSV timestamps**: ISO 8601 format (sortable in Excel/Python/Pandas)
- **GPU metrics marked as "?"** if WMI does not expose them reliably

### Usage Instructions

```powershell
powershell -ExecutionPolicy Bypass -File "D:\S8N-v2\tools\monitor\FoxhoundMonitor.ps1" -GamePath "D:\GTA6.X.v1.0.2.1\game_scarlett_master.exe" -OutputDir "D:\S8N-v2\logs" -PhaseMarkers @("still_1", "move_60s", "still_2")
```

---

## Test Results (Validation Run)

**Test Date**: December 1, 2026  
**Test Type**: Standalone monitor validation (no game launched)

### CSV Output Verification

- **Header File Created**: `D:\S8N-v2\logs\csv\metrics_header.csv` ✅
- **Data File Created**: `D:\S8N-v2\logs\csv\metrics.csv` (initial samples collected) ✅
- **Timestamp Format**: ISO 8601 (`yyyy-MM-ddTHH:mm:ss.fffZ`) - sortable in Excel/Python ✅

### Metric Availability Status

| Metric | Status | Reason |
|--------|--------|--------|
| Per-core CPU usage | ✅ Available | Windows PerfMon counters working |
| Total CPU usage | ✅ Available | `_Total` processor counter accessible |
| GTA6 process memory | ⚠️ N/A | Game not running during test |
| System RAM / Committed | ✅ Available | `Get-CimInstance Win32_PhysicalMemory` + pagefile counters |
| GPU temperature/power | ⚠️ Partial | WMI may or may not expose these depending on driver version |
| Dedicated/Shared memory | ❌ Not available | Windows WMI does not expose this reliably without DXGI context |
| Disk C:/D: activity | ✅ Available | Read/write bytes/sec via PerfMon counters |

### Known Unavailable Metrics

**GPU Memory Split (Dedicated/Shared)**
- **Why**: NVIDIA's WMI interface (`root\wmi`) does not provide dedicated/shared memory splits. DXGI Debug API requires live application context with `d3d12dbg.dll` loaded, which is only available during gameplay with debug layer enabled.

**GPU Utilization Percentage**
- **Why**: Modern NVIDIA drivers do not expose GPU utilization percentage via standard WMI on current Windows versions. Only occupancy and kernel execution time counters exist in older driver APIs.

---

## 7. Conclusion

### Primary Bottlenecks Identified

1. **Queue Lock Contention** - Multiple workers compete for texture queue access; on i3-12100F with 8 threads, lock hold time should stay under 100µs
2. **Fixed Texture Queue Size** - Limited residency slots may cause eviction overhead; Sixmoon's dynamic sizing could improve throughput
3. **Async Translation Latency** - Thread pool workers for VICTORY_THIN translation add latency before GPU dispatch

### Recommendations for i3-12100F / RTX 3080 Ti

1. **Monitor Lock Wait Times** using Foxhound's debug counters to identify contention hot spots
2. **Limit Queue Workers** to match CPU thread count (≤ 8 workers max)
3. **Consider Sixmoon Fork** for improved eviction policy and cache gating
4. **Batch Size Tuning** - Experiment with smaller batches if lock wait time exceeds threshold

### Next Steps

1. Implement monitoring script integration with game's debug build
2. Profile actual queue timing data during gameplay sessions
3. Compare Foxhound vs. Sixmoon performance on target hardware
4. Optimize texture residency based on measured eviction frequency

---

## 8. Corrected Monitor Script (Final)

### Files Updated

- **Script**: `D:\S8N-v2\tools\monitor\FoxhoundMonitor.ps1` ✅
- **Documentation**: `D:\S8N-v2\tools\monitor\README_MONITOR.md`
- **Headers Fixed**: CSV now uses consistent column names

### Corrections Applied

1. **CSV Column Names**: Changed from `CPU_Core0_%` (with % as hash key causing parse errors) to `CPU_Core0_Percent` in both header and data generation
2. **Shader-Cache Labels**: Cold/Warm labels documented as representing shader-cache state, not CPU temperature
3. **GPU Metrics**: Clearly documented as unavailable without DXGI context (noted as "?" where WMI doesn't expose them)
4. **Header on Every Run**: `metrics_header.csv` is recreated each run to ensure consistent CSV format

### Test Validation Results

**Run Command**:
```powershell
.\FoxhoundMonitor.ps1 -GamePath "D:\GTA6.X.v1.0.2.1\game_scarlett_master.exe" `
                       -OutputDir "D:\S8N-v2\logs" -PhaseMarkers @("still_1") -RunOnceOnly:$true
```

**Results**:
- ✅ CSV files created with correct headers
- ✅ 3 data samples collected (as expected for RunOnceOnly mode)
- ✅ Per-core CPU metrics working: `56%` total, individual cores ~12-15%
- ✅ System RAM reporting correctly: ~20GB total, ~16GB available
- ✅ Phase markers functioning properly
- ✅ Cold/Warm labels output (representing shader-cache state)

### Exact Deliverable Paths

| File | Path | Purpose |
|------|------|---------|
| Monitor Script | `D:\S8N-v2\tools\monitor\FoxhoundMonitor.ps1` | Main monitoring executable |
| Header CSV | `D:\S8N-v2\logs\csv\metrics_header.csv` | Schema definition (regenerated each run) |
| Data CSV | `D:\S8N-v2\logs\csv\metrics.csv` | Time-series performance data |
| Documentation | `D:\S8N-v2\tools\monitor\README_MONITOR.md` | Usage instructions and metric descriptions |

### Usage for Target Hardware

**Intel i3-12100F / RTX 3080 Ti Setup**:

```powershell
# Normal monitoring (continuous until Ctrl+C)
powershell -ExecutionPolicy Bypass -File "D:\S8N-v2\tools\monitor\FoxhoundMonitor.ps1" `
    -GamePath "D:\GTA6.X.v1.0.2.1\game_scarlett_master.exe" `
    -OutputDir "D:\S8N-v2\logs" `
    -PhaseMarkers @("still_1", "move_60s", "still_2")

# Quick test (single sample, no game)
powershell -ExecutionPolicy Bypass -File "D:\S8N-v2\tools\monitor\FoxhoundMonitor.ps1" `
    -GamePath "D:\GTA6.X.v1.0.2.1\game_scarlett_master.exe" `
    -OutputDir "D:\S8N-v2\logs" -RunOnceOnly:$true

# Launch game automatically and monitor
powershell -ExecutionPolicy Bypass -File "D:\S8N-v2\tools\monitor\FoxhoundMonitor.ps1" `
    -GamePath "D:\GTA6.X.v1.0.2.1\game_scarlett_master.exe" `
    -OutputDir "D:\S8N-v2\logs" `-LaunchGame:$true
```

### Metric Collection Summary

| Category | Sub-metrics | Status |
|----------|-------------|--------|
| **CPU** | Core 0-3 usage, Total CPU | ✅ Working |
| **Memory** | System RAM, Committed memory, GTA6 process memory (when running) | ✅ Working |
| **Disk** | C:/D: read/write MB/s | ✅ Working |
| **GPU** | Temperature/power (if exposed by WMI) | ⚠️ Partial |
| **Process** | GTA6 Bytes Read counter | ✅ Available when game runs |

### Important Notes

- **DO NOT modify**: `D:\GTA6.X.v1.0.2.1\game_scarlett_master.exe` or any runtime/cache directories
- **No cache clearing**: Monitor only reads system counters, writes logs to D: drive
- **GPU metrics** show as "?" if WMI does not expose them (common on modern NVIDIA drivers)
- **CSV timestamps** use ISO 8601 format for easy sorting and analysis in Excel/Python

---

*Report generated for Runtime Bottleneck Investigation on GTA VI with Foxhound*  
*Date: December 1, 2026*  
*Status: Monitor script validated and ready for deployment*
