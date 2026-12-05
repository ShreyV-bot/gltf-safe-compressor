$InputDir  = "C:\input"
$OutputDir = "C:\output"
$TempDir    = Join-Path $env:TEMP "gltf_blender_ultra_temp"
$PyScript   = Join-Path $OutputDir "uv_safe_decimate.py"
$MaxSizeMB  = 25

# Auto-detect latest Blender installation (override path manually if installed elsewhere)
$BlenderExe = Get-ChildItem "C:\Program Files\Blender Foundation\Blender *\blender.exe" -ErrorAction SilentlyContinue |
    Sort-Object FullName -Descending | Select-Object -First 1 -ExpandProperty FullName

if (-not $BlenderExe) {
    Write-Host "Could not auto-detect blender.exe. Set `$BlenderExe manually at the top of the script." -ForegroundColor Red
    exit 1
}
Write-Host "Using Blender: $BlenderExe" -ForegroundColor Cyan

$env:NODE_OPTIONS = "--max-old-space-size=12288"
New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null
New-Item -ItemType Directory -Force -Path $TempDir | Out-Null

# Write the headless Blender UV-safe decimation + slot-aware texture resize script
@'
import sys
import bpy
import bmesh

argv = sys.argv[sys.argv.index("--") + 1:]
in_path = argv[0]
out_path = argv[1]
scale_factor = float(argv[2])
max_color_res = int(argv[3])
max_data_res = int(argv[4])

bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=in_path)

# 1. Trace which images feed Base Color / Emission vs Normal / Roughness / Metallic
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
    if not mat.use_nodes or not mat.node_tree:
        continue
    for node in mat.node_tree.nodes:
        if node.type == 'BSDF_PRINCIPLED':
            for sock_name in ("Base Color", "Emission Color"):
                sock = node.inputs.get(sock_name)
                if sock and sock.is_linked:
                    collect_upstream_images(sock, set())

# 2. Slot-aware texture resizing (2048px for painted baseColor, 512px for normal/roughness)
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
        try:
            img.pack()
        except Exception:
            pass

# 3. Group objects by mesh datablock to preserve instancing
mesh_to_objs = {}
for obj in bpy.data.objects:
    if obj.type == 'MESH' and obj.data is not None:
        mesh_to_objs.setdefault(obj.data, []).append(obj)

MIN_POLYS = 15000

for mesh, objs in list(mesh_to_objs.items()):
    poly_count = len(mesh.polygons)
    if poly_count < MIN_POLYS:
        continue

    # Adaptive ratio: trim ultra-dense 2M-4M meshes more, protect hero carvings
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

    # Weld split UV-seam vertices into a watertight mesh (keeps per-loop UVs intact)
    bm = bmesh.new()
    bm.from_mesh(mesh)
    bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=1e-5)
    bm.to_mesh(mesh)
    bm.free()

    # Decimate with UV-seam protection
    mod = rep_obj.modifiers.new(name="UVSafeDecimate", type='DECIMATE')
    mod.decimate_type = 'COLLAPSE'
    mod.ratio = target_ratio
    mod.delimit = {'UV'}
    mod.use_collapse_triangulate = True

    depsgraph = bpy.context.evaluated_depsgraph_get()
    eval_obj = rep_obj.evaluated_get(depsgraph)
    new_mesh = bpy.data.meshes.new_from_object(
        eval_obj, preserve_all_data_layers=True, depsgraph=depsgraph
    )
    rep_obj.modifiers.remove(mod)

    old_name = mesh.name
    for o in objs:
        o.data = new_mesh
    bpy.data.meshes.remove(mesh)
    new_mesh.name = old_name

    # Rebuild clean smooth normals across the now-watertight seams
    bpy.context.view_layer.objects.active = rep_obj
    try:
        if new_mesh.has_custom_normals:
            bpy.ops.mesh.customdata_custom_splitnormals_clear()
    except Exception:
        pass
    new_mesh.polygons.foreach_set("use_smooth", [True] * len(new_mesh.polygons))
    new_mesh.update()

# 4. Export lossless-image GLB for gltf-transform final packaging
bpy.ops.export_scene.gltf(
    filepath=out_path,
    export_format='GLB',
    export_texcoords=True,
    export_normals=True,
    export_materials='EXPORT',
    export_image_format='AUTO',
    export_lights=True,
    export_draco_mesh_compression_enable=False,
)
'@ | Set-Content -Path $PyScript -Encoding UTF8

function Invoke-UltraPass {
    param(
        [string]$InFile,
        [string]$OutFile,
        [string]$WorkDir,
        [double]$ScaleFactor,
        [int]$ColorRes,
        [int]$DataRes,
        [int]$WebpQuality,
        [int]$QPos,
        [int]$QNorm,
        [int]$QUv
    )

    $StepBlend = Join-Path $WorkDir "step_blend.glb"
    $StepDedup = Join-Path $WorkDir "step_dedup.glb"
    $StepInst  = Join-Path $WorkDir "step_inst.glb"
    $StepPrune = Join-Path $WorkDir "step_prune.glb"
    $StepWebp  = Join-Path $WorkDir "step_webp.glb"

    & $BlenderExe -b --factory-startup -t 8 --python "$PyScript" -- `
        "$InFile" "$StepBlend" $ScaleFactor $ColorRes $DataRes | Out-Null

    if (-not (Test-Path $StepBlend)) {
        return $false
    }

    # Lossless cleanup + high-quality WebP + 14-bit UV Draco (NO simplify, NO weld)
    gltf-transform dedup    "$StepBlend" "$StepDedup"
    gltf-transform instance "$StepDedup" "$StepInst"
    gltf-transform prune    "$StepInst"  "$StepPrune"
    gltf-transform webp     "$StepPrune" "$StepWebp" --quality $WebpQuality
    gltf-transform draco    "$StepWebp"  "$OutFile" `
        --method edgebreaker `
        --quantize-position $QPos `
        --quantize-normal $QNorm `
        --quantize-texcoord $QUv

    Remove-Item -Force $StepBlend, $StepDedup, $StepInst, $StepPrune, $StepWebp -ErrorAction SilentlyContinue
    return (Test-Path $OutFile)
}

$Files = Get-ChildItem -Path $InputDir -Filter "*.glb"

if ($Files.Count -eq 0) {
    Write-Host "No .glb files found in $InputDir" -ForegroundColor Yellow
    exit
}

foreach ($File in $Files) {
    Write-Host "Processing: $($File.Name)..." -ForegroundColor Cyan
    $Final = Join-Path $OutputDir "$($File.BaseName)_Under25.glb"

    # PASS 1: 2048px painted Base Color (WebP Q92), 512px Normal/Roughness, 14-bit UVs
    $ok = Invoke-UltraPass -InFile $File.FullName -OutFile $Final -WorkDir $TempDir `
        -ScaleFactor 1.0 -ColorRes 2048 -DataRes 512 -WebpQuality 92 -QPos 14 -QNorm 10 -QUv 14

    if (-not $ok) {
        Write-Host "  Failed during Blender/glTF pass on $($File.Name)" -ForegroundColor Red
        continue
    }

    $SizeMB = [math]::Round((Get-Item $Final).Length / 1MB, 2)

    # PASS 2: Tighter adaptive decimation, still 2048px Base Color + 14-bit UVs
    if ($SizeMB -ge $MaxSizeMB) {
        Write-Host "  Pass 1 was $SizeMB MB. Running Pass 2 (tighter adaptive mesh, 2K Base Color)..." -ForegroundColor Yellow
        Invoke-UltraPass -InFile $File.FullName -OutFile $Final -WorkDir $TempDir `
            -ScaleFactor 0.65 -ColorRes 2048 -DataRes 512 -WebpQuality 88 -QPos 13 -QNorm 10 -QUv 14 | Out-Null
        $SizeMB = [math]::Round((Get-Item $Final).Length / 1MB, 2)
    }

    # PASS 3: Fallback only for extreme files (1536px Base Color, 14-bit UVs preserved)
    if ($SizeMB -ge $MaxSizeMB) {
        Write-Host "  Pass 2 was $SizeMB MB. Running Pass 3 (1536px Base Color, 14-bit UVs)..." -ForegroundColor Yellow
        Invoke-UltraPass -InFile $File.FullName -OutFile $Final -WorkDir $TempDir `
            -ScaleFactor 0.48 -ColorRes 1536 -DataRes 256 -WebpQuality 85 -QPos 13 -QNorm 9 -QUv 14 | Out-Null
        $SizeMB = [math]::Round((Get-Item $Final).Length / 1MB, 2)
    }

    Write-Host "Saved: $Final ($SizeMB MB)`n" -ForegroundColor Green
}

Remove-Item -Recurse -Force $TempDir -ErrorAction SilentlyContinue
Write-Host "All files optimized!" -ForegroundColor Green
