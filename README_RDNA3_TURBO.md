# MiniXS RDNA3 Turbo

AMD **RDNA3** (`RX 7900 XTX` / `RX 7000` series) & **Zen 4 X3D** (`Ryzen 7 7800X3D`) optimized fork of **[Androtim/MiniXS](https://github.com/Androtim/MiniXS)** (`v2.1.1`), incorporating selected GPU submission/command-list ports from **[skuza-oss/vodka](https://github.com/skuza-oss/vodka)** and **105 native SM 6.6 RDNA3 HLSL replacement shaders** — with **zero visual downgrades**.

---

## Verified 3-Minute Real-World A/B Benchmarks

Tested on **Ryzen 7 7800X3D + 32 GB DDR5-6000 + RX 7900 XTX (24 GB)** at **native 4K Series X + full RTGI**, real async mode (no `LARP_GPU_TIMING=1` sync stall), identical save/route/graphics settings:

| Metric (3-min real async) | **MiniXS RDNA3 Turbo (105 HLSL)** | MiniXS RDNA3 Turbo (101 HLSL) | Larp 4.6.1 Turbo | Gain vs Larp |
|---|---:|---:|---:|---:|
| **Average FPS (3 min)** | **44.89 FPS** *(8,727 draws)* | 42.74 FPS *(8,784 draws)* | 36.51 FPS *(6,421 draws)* | **+8.38 FPS (+23.0%)** |
| **Peak FPS** | **50.1 FPS** | 48.5 FPS | 47.4 FPS | **+2.7 FPS** |
| **Avg Frametime / P99** | **22.36 ms / 26.0 ms** | 23.61 ms / 28.5 ms | 27.62 ms / 33.8 ms | **-5.26 ms / -7.8 ms** |
| **5k–7k draws (matched)** | **48.15 FPS** | 45.9 FPS | 36.6 FPS | **+11.55 FPS (+31.6%)** |
| **7k–9k draws (matched)** | **45.54 FPS** | 44.0 FPS | 34.5 FPS | **+11.04 FPS (+32.0%)** |
| **9k–11k draws (matched)** | **43.18 FPS** | 40.1 FPS | 33.9 FPS | **+9.28 FPS (+27.4%)** |
| **11k+ draws (heaviest city)** | **40.23 FPS** | 38.1 FPS | 32.4 FPS | **+7.83 FPS (+24.2%)** |

---

## What's Changed

### 1. Rust Layer & Build Optimizations (`larp-gpu` + `Cargo.toml`)
- **`[profile.turbo]`**: `opt-level = 3`, `lto = "fat"`, `codegen-units = 1`, `debug = "line-tables-only"`, compiled with `-C target-cpu=znver4` (AVX-512 / BMI2) + `mimalloc`.
- **Early GPU overlap (`LARP_SEND_AS_PREPARED=1`)**: Ported VODKA's `sendprep` scheduler (`crates/larp-gpu/src/host/sendprep.rs`, `host.rs`, `queue.rs`, `list.rs`) — overlaps command-list execution ~0.41 ms/frame earlier with 0 ordering violations.
- **Minimal-span root constants (`draw.rs`)**: Uploads only the changed `[lo..=hi]` DWORD slice in `SetRoot32BitConstants`.
- **RDNA3 RT fast-trace toggle (`rt.rs`)**: Ported `LARP_RT_FAST_TRACE=off` (avoids TLAS SAH rebuild penalty on RDNA3).
- **`larp-shader` left untouched**: 100% compatible with upstream MiniXS v2.1.1 shader caches!

### 2. 105 Native SM 6.6 RDNA3 HLSL Replacement Shaders (`shaders/rdna3_turbo/`)
1. **86 MiniXS RT compute shaders** with all **98,476 `precise` qualifiers stripped** (preserving MiniXS's exact `#2806` shadow-mask layout & AMD `NonUniformResourceIndex`), unlocking RDNA3 `V_FMA_F32` / Dual-Issue FP32.
2. **15 VODKA native `[WaveSize(32)]` HLSL shaders**, hardened with `NonUniformResourceIndex(...)` on dynamic descriptor indexing for RDNA3 stability.
3. **4 custom hand-written RDNA3 HLSL shaders**:
   - `f8425d3c03df62a0.compute.hlsl`: Neural face network FP16 tiled GEMM rewritten with native SM 6.6 `float16_t` (`-enable-16bit-types` -> RDNA3 `V_PK_FMA_F16` dual-issue), conflict-free padded LDS (`[64][17]`), and zero dummy `globallycoherent` UAV stores (**`1.270 ms` → `< 0.10 ms`**, **>12× faster**).
   - `d9fcb8a4425fc59b.pixel.hlsl`: Vegetation G-Buffer pixel shader eliminating 8× software `f32↔f16` roundtrips (~224 ops/pixel), manual `quadReadLaneAt` swizzles (replaced by hardware `ddx_coarse`/`ddy_coarse`), and duplicate dither (`0.598 ms` → `~0.33 ms`).
   - `3084ebdc38f9b9ec.pixel.hlsl`: Clean depth-only alpha-test prepass.
   - `fd46520032208bed.compute.hlsl`: Auto-exposure 32-bin luminance histogram with hoisted loop-invariant LUT/curve setup and 8-bank Wave64 LDS.

---

## Build & Usage

### 1. Build `MiniXS.exe` (Turbo profile)
```powershell
$env:RUSTFLAGS = "-C target-cpu=native"   # or -C target-cpu=znver4 on Ryzen 7000
cargo build --profile turbo --bin MiniXS
```

### 2. Compile all 105 RDNA3 HLSL shaders (requires Windows 10/11 SDK `dxc.exe`)
```cmd
scripts\compile_rdna3_shaders.cmd
```
Compiles all 105 `.hlsl` files in parallel (~10 s) into `shaders\rdna3_turbo_dxil\` (automatically enabling `-enable-16bit-types` where needed and copying `.views` / `.interface` sidecars).

### 3. Launch
Edit the paths at the top of `scripts\launch_rdna3_turbo.bat` and run it (recommended RDNA3 settings: `LARP_SUBRENDER_WORKERS=6`, `LARP_RT_FAST_TRACE=off`, `LARP_SEND_AS_PREPARED=1`, `async_compute_enabled = off` in `settings.ini`).

---

## Credits & License
- Upstream project: **[Androtim/MiniXS](https://github.com/Androtim/MiniXS)**
- Selected GPU/shader optimizations ported from: **[skuza-oss/vodka](https://github.com/skuza-oss/vodka)**
- No proprietary game assets, binaries, saves, or caches are included in this repository.
