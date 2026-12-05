# GLTF / GLB Compression Pipeline

CLI workflows and Windows PowerShell batch scripts to compress `.glb` 3D models (including 1 GB+ high-poly architectural and sculpted assets) for Three.js / WebGL without breaking object hierarchies, animations, or painted UV textures.

---

## Which File / Method Should You Use?

| File / Method | Engine Used | Polygon Reduction | Texture Handling | Speed | UV / Texture Fidelity | Best Used When |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **Manual CLI (Method 1)** | `npx @gltf-transform/cli` | None (0%) | 1024px WebP | Fast | 100% Exact | Compressing a single `.glb` on Windows, macOS, or Linux with full manual control. |
| **`optimize_glb.ps1`** | `npx @gltf-transform/cli` | None (0%) | 1024px WebP | Fast | 100% Exact | Batch-compressing clean/moderate models where zero geometry loss and exact scene graphs are required. |
| **`compressor_25_for_untextured.ps1`** | `gltf-transform` CLI | Aggressive (`25%` -> `14%`) | 512px WebP | Very Fast | Low (may blur/shift painted UVs) | Rapidly shrinking 1 GB+ untextured or simple-material meshes under 25 MB for previews or low-VRAM devices. |
| **`compressor_under25_hq.ps1`** | `gltf-transform` CLI | Moderate (`35%` -> `22%`, locked borders) | 1024px WebP (Q90/85), 14-bit UVs | Fast | Medium-High (minor seam artifacts on dense sculpts) | Pushing large models under 25 MB **without Blender**, while keeping UVs cleaner than default `simplify`. |
| **`compressor_under25_ultra_hq.ps1`** | Headless Blender + `gltf-transform` CLI | Adaptive (`14%`–`55%`, BMesh weld + `Delimit: UV`) | 2048px Base Color / 512px Normal & Roughness, WebP Q92 | Slow | Ultra-High (zero seam cracks) | Maximum `gltf-transform` post-export instancing/dedup (`EXT_mesh_gpu_instancing`) is needed alongside UV-safe decimation. |
| **`compressor_under25_fast.ps1`** *(Recommended for 1 GB+ painted models)* | Headless Blender 5.2+ (`WELD` + `DECIMATE` + `WEIGHTED_NORMAL`) + `dedup` | Adaptive (`14%`–`55%`, C++ weld + `Delimit: UV`) | 2048px Base Color / 512px Normal & Roughness, direct WebP Q92 + Draco | Medium-Fast | Ultra-High (smoothest glossy shading + zero cracks) | Compressing 1 GB+ intricately carved or painted models under 25 MB with exact textures, clean normals, and live timing logs. |

---

## Repository Structure

```text
gltf-safe-compressor/
├── LICENSE
├── README.md
├── optimize_glb.ps1                  # Non-destructive 6-step batch (no decimation)
├── compressor_25_for_untextured.ps1  # Fast aggressive CLI (< 25 MB)
├── compressor_under25_hq.ps1         # UV-locked 14-bit CLI (< 25 MB)
├── compressor_under25_ultra_hq.ps1   # Blender BMesh + gltf-transform (< 25 MB)
└── compressor_under25_fast.ps1       # Fast C++ Blender direct export (< 25 MB)
```

---

## Prerequisites

### 1. Node.js & npm (Required for all methods)
Verify installation in your terminal:

```bash
node -v
npm -v
```

If not installed, download the LTS release from [nodejs.org](https://nodejs.org/), restart your terminal, and re-run the check.

### 2. Global `@gltf-transform/cli` (Required for `compressor_*.ps1`)
`optimize_glb.ps1` and Method 1 fetch the CLI automatically via `npx`. The four `< 25 MB` scripts call `gltf-transform` directly for faster batch execution:

```powershell
npm install -g @gltf-transform/cli
```

### 3. Blender 4.4+ / 5.2+ (Required only for `compressor_under25_ultra_hq.ps1` and `compressor_under25_fast.ps1`)
Download from [blender.org](https://www.blender.org/). Both scripts auto-detect `blender.exe` under `C:\Program Files\Blender Foundation\Blender *\blender.exe` (or update `$BlenderExe` manually at the top of the script).

---

## Method 1: Manual Single-File Compression (Cross-Platform CLI)

Use this workflow to compress a single `.glb` file step-by-step on Windows, macOS, or Linux while preserving object hierarchies, parenting, and animations. Run these commands sequentially from the folder containing `Target.glb`:

1. **Dedup** — Remove duplicate vertices, textures, and accessors:
   ```bash
   npx @gltf-transform/cli dedup Target.glb step1.glb
   ```
2. **Instance** — Create GPU instances for repeated meshes to reduce Three.js draw calls:
   ```bash
   npx @gltf-transform/cli instance step1.glb step2.glb
   ```
3. **Prune** — Remove unused properties, orphaned nodes, and unreferenced materials:
   ```bash
   npx @gltf-transform/cli prune step2.glb step3.glb
   ```
4. **Resize Textures** — Cap textures at `1024x1024` (raise to `2048` if higher texture sharpness is needed):
   ```bash
   npx @gltf-transform/cli resize step3.glb step4.glb --width 1024 --height 1024
   ```
5. **WebP Compression** — Re-encode textures to WebP:
   ```bash
   npx @gltf-transform/cli webp step4.glb step5.glb
   ```
6. **Draco Geometry Compression** — Compress vertex positions, normals, and UVs:
   ```bash
   npx @gltf-transform/cli draco step5.glb Target_Safe.glb
   ```
7. **Cleanup** — After verifying `Target_Safe.glb`, delete the intermediate files:
   ```powershell
   # Windows (PowerShell)
   Remove-Item step1.glb, step2.glb, step3.glb, step4.glb, step5.glb
   ```
   ```bash
   # macOS / Linux (Bash)
   rm step1.glb step2.glb step3.glb step4.glb step5.glb
   ```

---

## Method 2: Automated Batch Compression (Windows PowerShell)

### 1. Clone the Repository
```powershell
git clone https://github.com/ShreyV-bot/gltf-safe-compressor.git
cd gltf-safe-compressor
```

### 2. Configure Input & Output Paths
Open your chosen `.ps1` script in any editor and update the top two lines (and `$MaxSizeMB` if desired):

```powershell
$InputDir  = "C:\input"   # Folder containing original .glb files
$OutputDir = "C:\output"  # Folder where compressed .glb files will be saved
```

### 3. Run the Script
Pick the script matching your use case from the comparison table and run it in PowerShell:

```powershell
# Non-destructive safe compression (outputs *_Safe.glb)
.\optimize_glb.ps1

# Fast aggressive CLI compression under 25 MB (outputs *_Under25.glb)
.\compressor_25_for_untextured.ps1

# High-quality UV-locked CLI compression under 25 MB (outputs *_Under25.glb)
.\compressor_under25_hq.ps1

# Blender BMesh UV-safe + gltf-transform packaging under 25 MB (outputs *_Under25.glb)
.\compressor_under25_ultra_hq.ps1

# Fast C++ Blender UV-safe direct WebP+Draco export under 25 MB (outputs *_Under25.glb)
.\compressor_under25_fast.ps1
```

> **Execution Policy Note:** If Windows blocks `.ps1` scripts, allow execution for the current terminal session first:
> ```powershell
> Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
> ```

---

## How the Scripts Work Under the Hood

* **Auto Multi-Pass Size Guarantee (`compressor_*.ps1`):** Each `< 25 MB` script checks the resulting file size after Pass 1. If a model still exceeds `$MaxSizeMB` (`25 MB` by default), it automatically retries with tighter geometry ratios until the file meets the target cap.
* **Why Blender Is Needed for Heavy Painted Models:** The glTF format physically splits vertices along UV seams, causing CLI simplifiers (`meshoptimizer`) to pull apart seams or smear painted textures during heavy decimation. The Blender scripts weld UV-seam vertices into a watertight mesh, decimate using `Delimit: UV` (skipping small architectural parts under 15,000 polygons), preserve **2048px** resolution for `Base Color` / `Emission` textures while shrinking `Normal` and `Roughness` maps to **512px**, and export with **14-bit UV Draco quantization**.
* **Large File Memory Protection:** All `< 25 MB` scripts automatically set `$env:NODE_OPTIONS = "--max-old-space-size=12288"` to prevent Node.js out-of-memory crashes on 1 GB+ files.
* **Auto-Cleanup:** Temporary `.glb` files are stored in `%TEMP%` and automatically deleted when the batch finishes. The Blender scripts write a reusable worker `.py` file (`uv_safe_decimate.py` or `fast_uv_safe_export.py`) into `$OutputDir`.

---

## Inspecting & Verifying Results

To check vertex counts, texture resolutions, and GPU VRAM allocation before or after compression, run:

```powershell
gltf-transform inspect "path\to\model.glb"
```

After compression, load the output (`*_Safe.glb` or `*_Under25.glb`) in Blender, your Three.js / React Three Fiber app, or [gltf-viewer.donmccurdy.com](https://gltf-viewer.donmccurdy.com/) to verify meshes, UV paint borders, materials, lighting, and hierarchy.

---

## License

This project is licensed under the MIT License. See the [LICENSE](LICENSE) file for details.
