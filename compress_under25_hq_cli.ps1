$InputDir  = "C:\input"
$OutputDir = "C:\output"
$TempDir   = Join-Path $env:TEMP "gltf_opt_hq_temp"
$MaxSizeMB = 25

$env:NODE_OPTIONS = "--max-old-space-size=12288"

New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null
New-Item -ItemType Directory -Force -Path $TempDir | Out-Null

function Invoke-GlbPass {
    param(
        [string]$InFile,
        [string]$OutFile,
        [string]$WorkDir,
        [double]$Ratio,
        [double]$ErrorTol,
        [string]$LockBorder,
        [int]$TexSize,
        [int]$WebpQuality,
        [int]$QPos,
        [int]$QNorm,
        [int]$QUv
    )

    $StepOpt = Join-Path $WorkDir "step_opt.glb"
    $StepTex = Join-Path $WorkDir "step_tex.glb"
    $StepWeb = Join-Path $WorkDir "step_web.glb"

    gltf-transform optimize "$InFile" "$StepOpt" `
        --compress false `
        --texture-compress false `
        --simplify true `
        --simplify-ratio $Ratio `
        --simplify-error $ErrorTol `
        --simplify-lock-border $LockBorder `
        --flatten false `
        --join false `
        --palette false

    gltf-transform resize "$StepOpt" "$StepTex" --width $TexSize --height $TexSize
    gltf-transform webp "$StepTex" "$StepWeb" --quality $WebpQuality

    gltf-transform draco "$StepWeb" "$OutFile" `
        --method edgebreaker `
        --quantize-position $QPos `
        --quantize-normal $QNorm `
        --quantize-texcoord $QUv

    Remove-Item -Force $StepOpt, $StepTex, $StepWeb -ErrorAction SilentlyContinue
}

$Files = Get-ChildItem -Path $InputDir -Filter "*.glb"

if ($Files.Count -eq 0) {
    Write-Host "No .glb files found in $InputDir" -ForegroundColor Yellow
    exit
}

foreach ($File in $Files) {
    Write-Host "Processing: $($File.Name)..." -ForegroundColor Cyan
    $Final = Join-Path $OutputDir "$($File.BaseName)_Under25.glb"

    # PASS 1: High-precision UVs, locked seams, 1024px WebP Q90, 35% geometry
    Invoke-GlbPass -InFile $File.FullName -OutFile $Final -WorkDir $TempDir `
        -Ratio 0.35 -ErrorTol 0.002 -LockBorder "true" `
        -TexSize 1024 -WebpQuality 90 -QPos 14 -QNorm 10 -QUv 14

    if (-not (Test-Path $Final)) {
        Write-Host "  Error processing $($File.Name)" -ForegroundColor Red
        continue
    }

    $SizeMB = [math]::Round((Get-Item $Final).Length / 1MB, 2)

    # PASS 2: Stronger decimation, UV seams still locked
    if ($SizeMB -ge $MaxSizeMB) {
        Write-Host "  Pass 1 was $SizeMB MB. Running Pass 2 (locked UVs, 22% mesh)..." -ForegroundColor Yellow
        Invoke-GlbPass -InFile $File.FullName -OutFile $Final -WorkDir $TempDir `
            -Ratio 0.22 -ErrorTol 0.005 -LockBorder "true" `
            -TexSize 1024 -WebpQuality 85 -QPos 13 -QNorm 9 -QUv 14
        $SizeMB = [math]::Round((Get-Item $Final).Length / 1MB, 2)
    }

    # PASS 3: Fallback only if dense UV seams blocked decimation in Pass 2
    if ($SizeMB -ge $MaxSizeMB) {
        Write-Host "  Pass 2 was $SizeMB MB. Running Pass 3 (unlocked borders, 14-bit UVs)..." -ForegroundColor Yellow
        Invoke-GlbPass -InFile $File.FullName -OutFile $Final -WorkDir $TempDir `
            -Ratio 0.22 -ErrorTol 0.003 -LockBorder "false" `
            -TexSize 1024 -WebpQuality 85 -QPos 12 -QNorm 9 -QUv 14
        $SizeMB = [math]::Round((Get-Item $Final).Length / 1MB, 2)
    }

    Write-Host "Saved: $Final ($SizeMB MB)`n" -ForegroundColor Green
}

Remove-Item -Recurse -Force $TempDir -ErrorAction SilentlyContinue
Write-Host "All files optimized!" -ForegroundColor Green
