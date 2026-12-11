# MiniXS RDNA3 Turbo

[![Download Latest Release](https://img.shields.io/badge/Download-Latest%20Release%20(.zip)-brightgreen?style=for-the-badge&logo=github)](https://github.com/zephire21a/MiniXS-RDNA3-Turbo/releases/latest)

**EN:** AMD **RDNA3** (`RX 7900 XTX` / `RX 7000`) & **Ryzen X3D** optimized fork of **[Androtim/MiniXS](https://github.com/Androtim/MiniXS)** (`v2.1.1`), integrating selected GPU submission/command-list ports from **[skuza-oss/vodka](https://github.com/skuza-oss/vodka)** and **105 native SM 6.6 RDNA3 HLSL replacement shaders** — with **zero visual downgrades**.

**FR :** Fork optimisé **AMD RDNA3 (`RX 7000`)** de **[Androtim/MiniXS](https://github.com/Androtim/MiniXS)** (`v2.1.1`) intégrant les ports GPU clés de **[skuza-oss/vodka](https://github.com/skuza-oss/vodka)** + **105 shaders HLSL SM 6.6 natifs RDNA3** — **zéro perte visuelle** et **100 % compatible avec le cache de shaders MiniXS v2.1.1**.

---

## Téléchargement rapide / Quick Download

1. Va dans **[Releases](https://github.com/zephire21a/MiniXS-RDNA3-Turbo/releases/latest)** et télécharge **`MiniXS-RDNA3-Turbo-v2.1.1.zip`**.
2. Extrais le `.zip` dans un dossier (tout est inclus : `MiniXS.exe` universel AVX2, `MiniXS_Zen4_AVX512.exe` pour Ryzen 7000/9000, `SDL3.dll`, `D3D12/`, les **105 shaders `.dxil` précompilés** et le lanceur `.bat`).
3. Ouvre `Lancer_MiniXS_RDNA3.bat` dans le Bloc-notes, mets le chemin vers ton `game_scarlett_master.exe`, enregistre et lance !
4. *(Conseillé sur AMD RDNA3 : `async_compute_enabled = off` dans `settings.ini`.)*

---

## Benchmarks réels 3 min (4K natif Series X + RTGI complet)

Testé sur **Ryzen 7 7800X3D + 32 Go DDR5-6000 + AMD RX 7900 XTX (24 Go)** en mode async réel (sans `LARP_GPU_TIMING=1`), même sauvegarde, même trajet 3 min et mêmes options graphiques :

| Métrique (bench 3 min réel) | **MiniXS RDNA3 Turbo (105 HLSL)** | MiniXS RDNA3 Turbo (101 HLSL) | Larp 4.6.1 Turbo | Gain vs Larp |
|---|---:|---:|---:|---:|
| **FPS moyen (3 min)** | **44,89 FPS** *(8 727 draws)* | 42,74 FPS *(8 784 draws)* | 36,51 FPS *(6 421 draws)* | **+8,38 FPS (+23,0 %)** |
| **Pic FPS** | **50,1 FPS** | 48,5 FPS | 47,4 FPS | **+2,7 FPS** |
| **Frametime moyen / P99** | **22,36 ms / 26,0 ms** | 23,61 ms / 28,5 ms | 27,62 ms / 33,8 ms | **-5,26 ms / -7,8 ms** |
| **5k–7k draws** | **48,15 FPS** | 45,9 FPS | 36,6 FPS | **+11,55 FPS (+31,6 %)** |
| **7k–9k draws** | **45,54 FPS** | 44,0 FPS | 34,5 FPS | **+11,04 FPS (+32,0 %)** |
| **9k–11k draws** | **43,18 FPS** | 40,1 FPS | 33,9 FPS | **+9,28 FPS (+27,4 %)** |
| **11k+ draws (ville lourde)** | **40,23 FPS** | 38,1 FPS | 32,4 FPS | **+7,83 FPS (+24,2 %)** |

---

## Optimisations incluses / Key Optimizations

### 1. Couche Rust & Compilation (`larp-gpu` + `[profile.turbo]`)
- **Build Turbo** : Fat LTO (`lto = "fat"`), `opt-level = 3`, `codegen-units = 1`, allocateur `mimalloc` (`x86-64-v3` universel + build dédié `znver4` AVX-512 pour Ryzen 7000/9000).
- **`LARP_SEND_AS_PREPARED=1`** *(porté de VODKA)* : soumission GPU anticipée (`crates/larp-gpu/src/host/sendprep.rs`), ~0,41 ms/frame de chevauchement GPU gagné, 0 violation d'ordre.
- **Minimal-span root constants** *(porté de VODKA)* : n'envoie que la plage `[lo..=hi]` modifiée dans `SetRoot32BitConstants`.
- **`LARP_RT_FAST_TRACE=off`** : évite la pénalité de reconstruction TLAS SAH sur AMD RDNA3.
- **Compatibilité cache 100 %** : `larp-shader` reste strictement identique à MiniXS v2.1.1 (aucune recompilation du cache de 83 000 shaders).

### 2. 105 Shaders HLSL SM 6.6 Natifs RDNA3 (`shaders/rdna3_turbo/`)
- **86 shaders RT compute MiniXS** nettoyés de leurs **98 476 qualificateurs `precise`** (débloque `V_FMA_F32` et le Dual-Issue FP32 sur RDNA3, layout `#2806` intact).
- **15 shaders natifs `[WaveSize(32)]`** de VODKA durcis avec `NonUniformResourceIndex(...)` sur les index dynamiques pour RDNA3.
- **4 nouveaux shaders HLSL RDNA3 réécrits à la main** :
  - `f8425d3c03df62a0.compute.hlsl` : GEMM FP16 réseau visages en vrai `float16_t` natif SM 6.6 (`-enable-16bit-types` → `V_PK_FMA_F16` dual-issue), LDS paddé `[64][17]` sans conflits de banques, 0 faux `bufferStore` (`1,270 ms` → **`< 0,10 ms`**, **>12× plus rapide**).
  - `d9fcb8a4425fc59b.pixel.hlsl` : G-Buffer végétation sans allers-retours logiciels `f32↔f16` (~224 ops/pixel économisées), `ddx_coarse`/`ddy_coarse` matériels (`0,598 ms` → **`~0,33 ms`**).
  - `3084ebdc38f9b9ec.pixel.hlsl` : pré-passe alpha depth nettoyée.
  - `fd46520032208bed.compute.hlsl` : histogramme exposition 32-bin avec hoisting hors boucle et LDS 8 banques Wave64.

---

## Compiler depuis les sources / Build from Source

```powershell
# 1. Build MiniXS.exe (universal x86-64-v3 or native)
$env:RUSTFLAGS = "-C target-cpu=x86-64-v3"
cargo build --profile turbo --bin MiniXS

# 2. Compile all 105 RDNA3 HLSL shaders (Windows 10/11 SDK dxc.exe)
scripts\compile_rdna3_shaders.cmd
```

Details & full notes: [README_RDNA3_TURBO.md](README_RDNA3_TURBO.md).

## Crédits / Credits
- Projet amont / Upstream: **[Androtim/MiniXS](https://github.com/Androtim/MiniXS)**
- Ports GPU & shaders sélectionnés: **[skuza-oss/vodka](https://github.com/skuza-oss/vodka)**
- **Aucun fichier propriétaire du jeu, cache ou sauvegarde n'est inclus.**
