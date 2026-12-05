$InputDir  = "C:\input"
$OutputDir = "C:\output"
$TempDir    = Join-Path $env:TEMP "gltf_blender_fast_temp"
$PyScript   = Join-Path $OutputDir "fast_uv_safe_export.py"
$MaxSizeMB  = 25
$BlenderExe = "C:\Program Files\Blender Foundation\Blender 5.2\blender.exe"

if (-not (Test-Path $BlenderExe)) {
    $BlenderExe = Get-ChildItem "C:\Program Files\Blender Foundation\Blender *\blender.exe" -ErrorAction SilentlyContinue |
        Sort-Object FullName -Descending | Select-Object -First 1 -ExpandProperty FullName
}

$env:NODE_OPTIONS = "--max-old-space-size=12288"
New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null
New-Item -ItemType Directory -Force -Path $TempDir | Out-Null

@'
import sys
import time
import bpy

argv = sys.argv[sys.argv.index("--") + 1:]
in_path       = argv[0]
out_path      = argv[1]
scale_factor  = float(argv[2])
max_color_res = int(argv[3])
max_data_res  = int(argv[4])
webp_quality  = int(argv[5])
q_pos         = int(argv[6])
q_norm        = int(argv[7])
q_uv          = int(argv[8])

t0 = time.perf_counter()
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=in_path)
t1 = time.perf_counter()

# 1. Identify Base Color / Emission textures vs Normal / Roughness maps
color_images = set()

def collect_upstream_images(socket, visited):
    for link in socket.links:
        node = link.from_node
        if node in visited:
            continue
        visited.add(node)
        if node.type == 'TEX_IMAGE' and node.image is not None:
            color_images.add(node.image)
        for inp in node.inputs:
            if inp.is_linked:
                collect_upstream_images(inp, visited)

for mat in bpy.data.materials:
    nt = getattr(mat, "node_tree", None)
    if not nt:
        continue
    for node in nt.nodes:
        if node.type == 'BSDF_PRINCIPLED':
            for sock_name in ("Base Color", "Emission Color"):
                sock = node.inputs.get(sock_name)
                if sock and sock.is_linked:
                    collect_upstream_images(sock, set())

# 2. In-memory slot-aware texture resize (skip slow img.pack() PNG re-encoding)
for img in bpy.data.images:
    w, h = img.size[0], img.size[1]
    if w == 0 or h == 0:
        continue
    cap = max_color_res if img in color_images else max_data_res
    if max(w, h) > cap:
        ratio = cap / float(max(w, h))
        new_w = max(64, int(round(w * ratio)))
        new_h = max(64, int(round(h * ratio)))
        img.scale(new_w, new_h)

t2 = time.perf_counter()

# 3. Group objects by shared mesh datablock
mesh_to_objs = {}
for obj in bpy.data.objects:
    if obj.type == 'MESH' and obj.data is not None:
        mesh_to_objs.setdefault(obj.data, []).append(obj)

MIN_POLYS = 15000

for mesh, objs in list(mesh_to_objs.items()):
    poly_count = len(mesh.polygons)
    if poly_count < MIN_POLYS:
        continue

    if poly_count >= 2500000:
        base_ratio = 0.14
    elif poly_count >= 1000000:
        base_ratio = 0.20
    elif poly_count >= 400000:
        base_ratio = 0.28
    elif poly_count >= 100000:
        base_ratio = 0.38
    else:
        base_ratio = 0.55

    target_ratio = max(0.06, min(0.90, base_ratio * scale_factor))
    rep_obj = objs[0]

    # Clear split normals and smooth-shade before welding so normals flow across seams
    bpy.context.view_layer.objects.active = rep_obj
    try:
        if mesh.has_custom_normals:
            bpy.ops.mesh.customdata_custom_splitnormals_clear()
    except Exception:
        pass
    mesh.polygons.foreach_set("use_smooth", [True] * poly_count)
    mesh.update()

    # Fast C++ Weld (0.1 mm catches float32 UV-seam drift without BMesh overhead)
    mod_weld = rep_obj.modifiers.new(name="FastWeld", type='WELD')
    mod_weld.merge_threshold = 1e-4

    # UV-delimited Collapse Decimate
    mod_dec = rep_obj.modifiers.new(name="UVSafeDecimate", type='DECIMATE')
    mod_dec.decimate_type = 'COLLAPSE'
    mod_dec.ratio = target_ratio
    mod_dec.delimit = {'UV'}
    mod_dec.use_collapse_triangulate = True

    # Area-weighted normals eliminate glossy shading pinches along UV seams
    mod_wn = rep_obj.modifiers.new(name="CleanNormals", type='WEIGHTED_NORMAL')
    mod_wn.mode = 'FACE_AREA'
    mod_wn.weight = 50
    mod_wn.keep_sharp = False

    depsgraph = bpy.context.evaluated_depsgraph_get()
    eval_obj = rep_obj.evaluated_get(depsgraph)
    new_mesh = bpy.data.meshes.new_from_object(
        eval_obj, preserve_all_data_layers=True, depsgraph=depsgraph
    )

    rep_obj.modifiers.remove(mod_wn)
    rep_obj.modifiers.remove(mod_dec)
    rep_obj.modifiers.remove(mod_weld)

    old_name = mesh.name
    for o in objs:
        o.data = new_mesh
    bpy.data.meshes.remove(mesh)
    new_mesh.name = old_name

t3 = time.perf_counter()

# 4. Direct WebP + Draco GLB export in C++ (no intermediate GLB or post-CLI passes)
export_kwargs = {
    "filepath": out_path,
    "export_format": "GLB",
    "export_texcoords": True,
    "export_normals": True,
    "export_materials": "EXPORT",
    "export_image_format": "WEBP",
    "export_image_quality": webp_quality,
    "export_keep_originals": False,
    "export_lights": True,
    "export_draco_mesh_compression_enable": True,
    "export_draco_mesh_compression_level": 6,
    "export_draco_position_quantization": q_pos,
    "export_draco_normal_quantization": q_norm,
    "export_draco_texcoord_quantization": q_uv,
}
valid_props = set(bpy.ops.export_scene.gltf.get_rna_type().properties.keys())
filtered_kwargs = {k: v for k, v in export_kwargs.items() if k in valid_props}
bpy.ops.export_scene.gltf(**filtered_kwargs)

t4 = time.perf_counter()
print(f"  [TIMING] Import: {t1-t0:.1f}s | Resize: {t2-t1:.1f}s | Decimate: {t3-t2:.1f}s | Export(WebP+Draco): {t4-t3:.1f}s | Total: {t4-t0:.1f}s", flush=True)
'@ | Set-Content -Path $PyScript -Encoding UTF8

function Invoke-FastPass {
    param(
        [string]$InFile,
        [string]$OutFile,
        [double]$ScaleFactor,
        [int]$ColorRes,
        [int]$DataRes,
        [int]$WebpQuality,
        [int]$QPos,
        [int]$QNorm,
        [int]$QUv
    )

    & $BlenderExe -b --factory-startup -t 8 --python "$PyScript" -- `
        "$InFile" "$OutFile" $ScaleFactor $ColorRes $DataRes $WebpQuality $QPos $QNorm $QUv 2>&1 |
        Where-Object { $_ -match "\[TIMING\]|Error|Traceback" }

    return (Test-Path $OutFile)
}

$Files = Get-ChildItem -Path $InputDir -Filter "*.glb"

if ($Files.Count -eq 0) {
    Write-Host "No .glb files found in $InputDir" -ForegroundColor Yellow
    exit
}

foreach ($File in $Files) {
    Write-Host "Processing: $($File.Name)..." -ForegroundColor Cyan
    $StepDedup = Join-Path $TempDir "dedup.glb"
    $Final     = Join-Path $OutputDir "$($File.BaseName)_Under25.glb"

    # Pre-deduplicate once so Blender skips repeated pillars & textures
    gltf-transform dedup "$($File.FullName)" "$StepDedup" | Out-Null
    $SourceForBlender = if (Test-Path $StepDedup) { $StepDedup } else { $File.FullName }

    # PASS 1: 2K Base Color WebP Q92, 512px data maps, 14-bit UVs
    $ok = Invoke-FastPass -InFile $SourceForBlender -OutFile $Final `
        -ScaleFactor 1.0 -ColorRes 2048 -DataRes 512 -WebpQuality 92 -QPos 14 -QNorm 10 -QUv 14

    if (-not $ok) {
        Write-Host "  Failed on $($File.Name)" -ForegroundColor Red
        Remove-Item -Force $StepDedup -ErrorAction SilentlyContinue
        continue
    }

    $SizeMB = [math]::Round((Get-Item $Final).Length / 1MB, 2)

    # PASS 2: Only if over 25 MB
    if ($SizeMB -ge $MaxSizeMB) {
        Write-Host "  Pass 1 was $SizeMB MB. Running Pass 2..." -ForegroundColor Yellow
        Invoke-FastPass -InFile $SourceForBlender -OutFile $Final `
            -ScaleFactor 0.65 -ColorRes 2048 -DataRes 512 -WebpQuality 88 -QPos 13 -QNorm 10 -QUv 14 | Out-Null
        $SizeMB = [math]::Round((Get-Item $Final).Length / 1MB, 2)
    }

    # PASS 3: Fallback for extreme files
    if ($SizeMB -ge $MaxSizeMB) {
        Write-Host "  Pass 2 was $SizeMB MB. Running Pass 3..." -ForegroundColor Yellow
        Invoke-FastPass -InFile $SourceForBlender -OutFile $Final `
            -ScaleFactor 0.48 -ColorRes 1536 -DataRes 256 -WebpQuality 85 -QPos 13 -QNorm 9 -QUv 14 | Out-Null
        $SizeMB = [math]::Round((Get-Item $Final).Length / 1MB, 2)
    }

    Remove-Item -Force $StepDedup -ErrorAction SilentlyContinue
    Write-Host "Saved: $Final ($SizeMB MB)`n" -ForegroundColor Green
}

Remove-Item -Recurse -Force $TempDir -ErrorAction SilentlyContinue
Write-Host "All files optimized!" -ForegroundColor Green
