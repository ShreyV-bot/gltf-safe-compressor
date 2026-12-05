$InputDir  = "C:\input"
$OutputDir = "C:\output"
$TempDir   = Join-Path $env:TEMP "gltf_opt_temp"
$MaxSizeMB = 25

# Allow Node.js up to 12 GB RAM for 1.2 GB source GLBs
$env:NODE_OPTIONS = "--max-old-space-size=12288"

New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null
New-Item -ItemType Directory -Force -Path $TempDir | Out-Null

$Files = Get-ChildItem -Path $InputDir -Filter "*.glb"

if ($Files.Count -eq 0) {
    Write-Host "No .glb files found in $InputDir" -ForegroundColor Yellow
    exit
}

foreach ($File in $Files) {
    Write-Host "Processing: $($File.Name)..." -ForegroundColor Cyan

    $TempOpt = Join-Path $TempDir "opt.glb"
    $Final   = Join-Path $OutputDir "$($File.BaseName)_Under25.glb"

    # PASS 1 (Balanced): Keep 25% geometry (75% reduction), 512px WebP (4x less VRAM), tight Draco
    gltf-transform optimize "$($File.FullName)" "$TempOpt" `
        --compress false `
        --texture-compress webp `
        --texture-size 512 `
        --simplify true `
        --simplify-ratio 0.25 `
        --simplify-error 0.01 `
        --flatten false `
        --join false `
        --palette false

    gltf-transform draco "$TempOpt" "$Final" `
        --method edgebreaker `
        --quantize-position 12 `
        --quantize-normal 8 `
        --quantize-texcoord 10

    $SizeMB = [math]::Round((Get-Item $Final).Length / 1MB, 2)

    # PASS 2 (Auto-fallback): Only triggers if file is still over 25 MB
    if ($SizeMB -ge $MaxSizeMB) {
        Write-Host "  Pass 1 was $SizeMB MB (over $MaxSizeMB MB). Running stronger Pass 2..." -ForegroundColor Yellow

        gltf-transform optimize "$($File.FullName)" "$TempOpt" `
            --compress false `
            --texture-compress webp `
            --texture-size 512 `
            --simplify true `
            --simplify-ratio 0.14 `
            --simplify-error 0.02 `
            --flatten false `
            --join false `
            --palette false

        gltf-transform draco "$TempOpt" "$Final" `
            --method edgebreaker `
            --quantize-position 11 `
            --quantize-normal 8 `
            --quantize-texcoord 10

        $SizeMB = [math]::Round((Get-Item $Final).Length / 1MB, 2)
    }

    Remove-Item -Force $TempOpt -ErrorAction SilentlyContinue
    Write-Host "Saved: $Final ($SizeMB MB)`n" -ForegroundColor Green
}

Remove-Item -Recurse -Force $TempDir -ErrorAction SilentlyContinue
Write-Host "All files optimized!" -ForegroundColor Green
