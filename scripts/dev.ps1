# Skotiq Development Build Script
# =====================================
# This script ensures all build artifacts are in sync:
#   1. Regenerates Flutter Rust Bridge bindings
#   2. Rebuilds the Rust native library
#   3. Stages the native DLLs next to the app (scripts/stage_windows_release.ps1)
#   4. Optionally runs the Flutter app
#
# Usage:
#   .\scripts\dev.ps1           # Full rebuild + run
#   .\scripts\dev.ps1 -NoRun    # Full rebuild, don't run
#   .\scripts\dev.ps1 -SkipFrb  # Skip FRB regeneration (faster if only Dart changed)

param(
    [switch]$NoRun,
    [switch]$SkipFrb,
    [switch]$Release,
    [switch]$Clean
)

$ErrorActionPreference = "Stop"

# Colors for output
function Write-Step($msg) { Write-Host ("`n==> " + $msg) -ForegroundColor Cyan }
function Write-Ok($msg) { Write-Host ("  [OK] " + $msg) -ForegroundColor Green }
function Write-Warn($msg) { Write-Host ("  [!] " + $msg) -ForegroundColor Yellow }
function Write-Err($msg) { Write-Host ("  [X] " + $msg) -ForegroundColor Red }

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ProjectRoot = Split-Path -Parent $ScriptDir
$NativeDir = Join-Path $ProjectRoot "native\skotiq_native"
$DesktopDir = Join-Path $ProjectRoot "apps\desktop"
$BridgeDir = Join-Path $ProjectRoot "packages\skotiq_bridge"

Write-Host ""
Write-Host "==================================================================" -ForegroundColor Magenta
Write-Host "           Skotiq Development Build Script                    " -ForegroundColor Magenta
Write-Host "==================================================================" -ForegroundColor Magenta
Write-Host ""

# ---------------------------
# Step 0: Clean if requested
# ---------------------------
if ($Clean) {
    Write-Step "Cleaning build artifacts..."

    Set-Location $DesktopDir
    flutter clean 2>$null
    Write-Ok "Flutter cleaned"

    Set-Location $NativeDir
    cargo clean 2>$null
    Write-Ok "Cargo cleaned"
}

# ---------------------------
# Step 1: Set up environment for ffigen
# ---------------------------
Write-Step "Setting up build environment..."

# Detect LLVM version
$LlvmVersions = Get-ChildItem "C:\Program Files\LLVM\lib\clang" -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name
if ($LlvmVersions) {
    $LlvmVersion = $LlvmVersions | Sort-Object -Descending | Select-Object -First 1
    Write-Ok ("Found LLVM " + $LlvmVersion)
} else {
    Write-Err "LLVM not found at C:\Program Files\LLVM"
    exit 1
}

# Detect MSVC version
$MsvcVersions = Get-ChildItem "C:\Program Files\Microsoft Visual Studio\2022\Community\VC\Tools\MSVC" -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name
if ($MsvcVersions) {
    $MsvcVersion = $MsvcVersions | Sort-Object -Descending | Select-Object -First 1
    Write-Ok ("Found MSVC " + $MsvcVersion)
} else {
    Write-Err "MSVC not found"
    exit 1
}

# Detect Windows SDK version
$SdkVersions = Get-ChildItem "C:\Program Files (x86)\Windows Kits\10\Include" -ErrorAction SilentlyContinue | Where-Object { $_.Name -match "^\d+\." } | Select-Object -ExpandProperty Name
if ($SdkVersions) {
    $SdkVersion = $SdkVersions | Sort-Object -Descending | Select-Object -First 1
    Write-Ok ("Found Windows SDK " + $SdkVersion)
} else {
    Write-Err "Windows SDK not found"
    exit 1
}

# Set CPATH for ffigen (required for stdbool.h)
$env:CPATH = @(
    "C:\Program Files\LLVM\lib\clang\$LlvmVersion\include",
    "C:\Program Files\Microsoft Visual Studio\2022\Community\VC\Tools\MSVC\$MsvcVersion\include",
    "C:\Program Files (x86)\Windows Kits\10\Include\$SdkVersion\ucrt",
    "C:\Program Files (x86)\Windows Kits\10\Include\$SdkVersion\um",
    "C:\Program Files (x86)\Windows Kits\10\Include\$SdkVersion\shared"
) -join ";"

Write-Ok "CPATH configured for ffigen"

# ---------------------------
# Step 2: Regenerate FRB bindings
# ---------------------------
if (-not $SkipFrb) {
    Write-Step "Regenerating Flutter Rust Bridge bindings..."

    Set-Location $NativeDir

    $frbOutput = flutter_rust_bridge_codegen generate 2>&1

    if ($LASTEXITCODE -ne 0 -and $frbOutput -notmatch "Done!") {
        Write-Err "FRB codegen failed"
        Write-Host $frbOutput
        exit 1
    }

    if ($frbOutput -match "SEVERE") {
        Write-Warn "FRB completed with warnings (this is usually OK)"
    } else {
        Write-Ok "FRB bindings regenerated"
    }

    # The event wire codec is generated from the event unions FRB just wrote.
    Set-Location (Join-Path $PSScriptRoot "..")
    dart run packages/skotiq_bridge/tool/generate_event_wire.dart | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Err "Event wire codec generation failed"
        exit 1
    }
    Write-Ok "Event wire codec regenerated"

    # The core device models are generated from the FRB device types.
    Set-Location (Join-Path $PSScriptRoot "../packages/skotiq_core")
    dart run tool/generate_device_models.dart | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Err "Core device model generation failed"
        exit 1
    }
    Write-Ok "Core device models regenerated"

    # The app's step-kind table is generated from the sequencer's pinned facts.
    dart run tool/generate_node_facts.dart | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Err "Native step facts generation failed"
        exit 1
    }
    Write-Ok "Native step facts regenerated"

    # The interpolation catalog and the native word tables are generated from
    # the fixtures the native tests pin.
    dart run tool/generate_interpolation_catalog.dart | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Err "Interpolation catalog generation failed"
        exit 1
    }
    dart run tool/generate_wire_tables.dart | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Err "Wire table generation failed"
        exit 1
    }
    Set-Location (Join-Path $PSScriptRoot "..")
    Write-Ok "Interpolation catalog and wire tables regenerated"
} else {
    Write-Warn "Skipping FRB regeneration (SkipFrb flag set)"
}

# ---------------------------
# Step 3: Build Rust library
# ---------------------------
Write-Step "Building Rust native library..."

Set-Location $NativeDir

$BuildProfile = "release"

dart (Join-Path $PSScriptRoot "build.dart") bridge

if ($LASTEXITCODE -ne 0) {
    Write-Err "Cargo build failed"
    exit 1
}

Write-Ok ("Rust library built (" + $BuildProfile + ")")

# ---------------------------
# Step 4: Stage the native DLLs next to the Flutter app
# ---------------------------
Write-Step "Staging native DLLs (bridge, libraw, Fujifilm SDK) for Debug and Release..."

foreach ($RunnerProfile in @("Debug", "Release")) {
    & (Join-Path $PSScriptRoot "stage_windows_release.ps1") -Profile $RunnerProfile -Dev -IncludeFujifilmSdk
}

Write-Ok "Native DLLs staged"

# ---------------------------
# Step 5: Run Flutter (optional)
# ---------------------------
if (-not $NoRun) {
    Write-Step "Starting Flutter app..."

    Set-Location $DesktopDir

    Write-Host ""
    Write-Host "==================================================================" -ForegroundColor DarkGray
    Write-Host ""

    flutter run -d windows
} else {
    Write-Host ""
    Write-Ok "Build complete! Run with: flutter run -d windows"
    Write-Host ""
}
