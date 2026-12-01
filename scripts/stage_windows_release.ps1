# Stage native/runtime DLLs next to the Windows desktop executable: the one
# list of what a Windows bundle carries besides the Flutter build. Required
# after `flutter build windows`, which does not copy LibRaw, the MSVC runtime
# or the vendor SDKs into build\windows\x64\runner\<Profile>.
#
# Usage:
#   .\scripts\stage_windows_release.ps1              # Release output
#   .\scripts\stage_windows_release.ps1 -Profile Debug
#   .\scripts\stage_windows_release.ps1 -Dev -IncludeFujifilmSdk   # scripts/dev.ps1

param(
    [ValidateSet('Release', 'Debug')]
    [string]$Profile = 'Release',

    # Where to stage; defaults to the Flutter runner output of -Profile.
    [string]$OutputDir = '',

    # A development run before `flutter run` has built the output directory:
    # create it, and take the Dart native assets only when they exist
    # (`flutter run` installs them itself).
    [switch]$Dev,

    # Local development only. Official artifacts must leave this disabled
    # until every included vendor's redistribution terms are cleared.
    [switch]$IncludeVendorSdks,

    # Local development only, for the same reason: the Fujifilm X Acquire SDK
    # DLLs from the SDK download or the X Acquire install.
    [switch]$IncludeFujifilmSdk
)

$ErrorActionPreference = 'Stop'

$ProjectRoot = Split-Path -Parent $PSScriptRoot
$NativeDir = Join-Path $ProjectRoot 'native\skotiq_native'
$DesktopDir = Join-Path $ProjectRoot 'apps\desktop'
if ([string]::IsNullOrWhiteSpace($OutputDir)) {
    $OutputDir = Join-Path $DesktopDir "build\windows\x64\runner\$Profile"
}

if (-not (Test-Path $OutputDir)) {
    if (-not $Dev) {
        throw "Flutter output directory not found: $OutputDir`nRun flutter build windows first."
    }
    New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
}

function Copy-RequiredFile($source, $dest) {
    if (-not (Test-Path $source)) {
        throw "Required file not found: $source"
    }
    Copy-Item -Path $source -Destination $dest -Force
    Write-Host "  -> $dest" -ForegroundColor Green
}

function Copy-OptionalFile($source, $dest) {
    if (Test-Path $source) {
        Copy-Item -Path $source -Destination $dest -Force
        Write-Host "  -> $dest" -ForegroundColor DarkGreen
    }
}

function Assert-Dll64Bit($path) {
    $bytes = [System.IO.File]::ReadAllBytes($path)
    $peOffset = [BitConverter]::ToInt32($bytes, 0x3C)
    $machine = [BitConverter]::ToUInt16($bytes, $peOffset + 4)
    if ($machine -ne 0x8664) {
        throw "DLL is not 64-bit: $path (machine=$machine)"
    }
}

Write-Host "Staging native DLLs for Windows $Profile -> $OutputDir" -ForegroundColor Cyan

# ---------------------------------------------------------------------------
# skotiq_bridge.dll (Rust)
# ---------------------------------------------------------------------------
# The bridge is always the release build: the Flutter runner bundles
# target\release whatever its own mode is (apps/desktop/windows/CMakeLists.txt).
$bridgeSource = Join-Path $NativeDir 'target\release\skotiq_bridge.dll'
if (-not (Test-Path $bridgeSource)) {
    Write-Host "Bridge DLL missing; building it..." -ForegroundColor Yellow
    dart (Join-Path $PSScriptRoot 'build.dart') bridge
    if ($LASTEXITCODE -ne 0) {
        throw "Bridge build failed (exit $LASTEXITCODE)"
    }
}

$bridgeDest = Join-Path $OutputDir 'skotiq_bridge.dll'
Write-Host "Copying skotiq_bridge.dll"
Copy-RequiredFile $bridgeSource $bridgeDest
Assert-Dll64Bit $bridgeDest
$srcHash = (Get-FileHash $bridgeSource -Algorithm SHA256).Hash
$dstHash = (Get-FileHash $bridgeDest -Algorithm SHA256).Hash
if ($srcHash -ne $dstHash) {
    throw "skotiq_bridge.dll copy verification failed (hash mismatch)"
}

# Also keep apps/desktop copies in sync (dev.ps1 / FRB expectations)
$bridgeMirrorDirs = @(
    (Join-Path $DesktopDir 'skotiq_bridge.dll'),
    (Join-Path $DesktopDir 'windows\skotiq_bridge.dll'),
    (Join-Path $DesktopDir "build\windows\x64\runner\Debug\skotiq_bridge.dll"),
    (Join-Path $DesktopDir "build\windows\x64\runner\Release\skotiq_bridge.dll")
)
foreach ($mirror in $bridgeMirrorDirs) {
    $mirrorDir = Split-Path -Parent $mirror
    if (Test-Path $mirrorDir) {
        Copy-Item -Path $bridgeSource -Destination $mirror -Force
    }
}

# ---------------------------------------------------------------------------
# libraw.dll (required to load skotiq_bridge.dll on Windows)
# ---------------------------------------------------------------------------
$librawSource = Join-Path $ProjectRoot 'lib\libraw\libraw.dll'
if (-not (Test-Path $librawSource)) {
    $librawFallbacks = @(
        (Join-Path $DesktopDir 'windows\runner\Release\libraw.dll'),
        (Join-Path $ProjectRoot 'libraw.dll')
    )
    foreach ($fb in $librawFallbacks) {
        if (Test-Path $fb) {
            $librawSource = $fb
            break
        }
    }
}

if (-not (Test-Path $librawSource)) {
    throw @"
libraw.dll not found. skotiq_bridge.dll depends on it and will not load.

Place a 64-bit RELEASE libraw.dll at:
  lib\libraw\libraw.dll
"@
}

$librawDest = Join-Path $OutputDir 'libraw.dll'
Write-Host "Copying libraw.dll"
Copy-RequiredFile $librawSource $librawDest
Assert-Dll64Bit $librawDest

# ---------------------------------------------------------------------------
# Dart native assets (sqlite3 and any future package build-hook outputs)
# ---------------------------------------------------------------------------
$nativeAssetsDir = Join-Path $DesktopDir 'build\native_assets\windows'
$nativeAssetDlls = @()
if (Test-Path $nativeAssetsDir) {
    $nativeAssetDlls = @(Get-ChildItem -Path $nativeAssetsDir -Filter '*.dll' -File)
}
if ($nativeAssetDlls.Count -eq 0) {
    if (-not $Dev) {
        throw "No Dart native-asset DLLs found in: $nativeAssetsDir"
    }
    Write-Host "No Dart native assets yet (flutter run installs them)" -ForegroundColor DarkYellow
}
else {
    Write-Host "Copying Dart native assets"
}
foreach ($dll in $nativeAssetDlls) {
    $dest = Join-Path $OutputDir $dll.Name
    Copy-RequiredFile $dll.FullName $dest
    Assert-Dll64Bit $dest
}

$sqliteDest = Join-Path $OutputDir 'sqlite3.dll'
if (-not $Dev -and -not (Test-Path $sqliteDest)) {
    throw "sqlite3.dll was not produced by Dart build hooks"
}

# ---------------------------------------------------------------------------
# MSVC runtime (bundled for machines without VS installed)
# ---------------------------------------------------------------------------
Write-Host "Copying MSVC runtime DLLs (optional, from System32)"
$runtimeDlls = @(
    'vcruntime140.dll',
    'vcruntime140_1.dll',
    'msvcp140.dll'
)
foreach ($name in $runtimeDlls) {
    $src = Join-Path $env:SystemRoot "System32\$name"
    Copy-OptionalFile $src (Join-Path $OutputDir $name)
}

# ---------------------------------------------------------------------------
# Vendor device SDKs (camera / focuser / filter-wheel drivers the native bridge
# loads at runtime). sdk_loader searches next to the executable first, so any
# DLL in native\sdk\windows\ ships beside the exe and is found without the user
# installing the vendor's driver package. An empty folder bundles nothing.
# ---------------------------------------------------------------------------
$sdkDir = Join-Path $ProjectRoot 'native\sdk\windows'
if ($IncludeVendorSdks -and (Test-Path $sdkDir)) {
    $sdkDlls = @(Get-ChildItem -Path $sdkDir -Filter '*.dll' -File -ErrorAction SilentlyContinue)
    if ($sdkDlls.Count -gt 0) {
        Write-Host "Bundling $($sdkDlls.Count) vendor device SDK DLL(s) from native\sdk\windows" -ForegroundColor Cyan
        foreach ($dll in $sdkDlls) {
            $dest = Join-Path $OutputDir $dll.Name
            Copy-RequiredFile $dll.FullName $dest
            Assert-Dll64Bit $dest
        }
    }
    else {
        Write-Host "No vendor SDK DLLs in native\sdk\windows (devices need vendor drivers installed)" -ForegroundColor DarkYellow
    }
}
elseif ($IncludeVendorSdks) {
    Write-Host "Vendor SDK staging requested, but native\sdk\windows does not exist" -ForegroundColor DarkYellow
}
else {
    Write-Host "Vendor SDK staging disabled (official release-safe default)" -ForegroundColor DarkYellow
}

# ---------------------------------------------------------------------------
# Fujifilm X Acquire SDK (XAPI.dll and the per-model FF0000API.dll ...
# FF0020API.dll modules), from the SDK download or the X Acquire install.
# ---------------------------------------------------------------------------
if ($IncludeFujifilmSdk) {
    $fujiSearchPaths = @(
        (Join-Path $env:USERPROFILE 'Downloads\SDK13200\SDK13200\REDISTRIBUTABLES\Windows\64bit'),
        'C:\Program Files\Fujifilm\X Acquire',
        'C:\Program Files (x86)\Fujifilm\X Acquire'
    )
    $fujiSource = $fujiSearchPaths | Where-Object { Test-Path (Join-Path $_ 'XAPI.dll') } | Select-Object -First 1
    if ($fujiSource) {
        $fujiDlls = @('XAPI.dll')
        for ($i = 0; $i -le 20; $i++) {
            $fujiDlls += ('FF{0:D4}API.dll' -f $i)
        }
        Write-Host "Copying Fujifilm SDK DLLs from $fujiSource" -ForegroundColor Cyan
        foreach ($dll in $fujiDlls) {
            Copy-OptionalFile (Join-Path $fujiSource $dll) (Join-Path $OutputDir $dll)
        }
    }
    else {
        Write-Host "Fujifilm SDK not found (only needed for Fujifilm cameras); searched:" -ForegroundColor DarkYellow
        $fujiSearchPaths | ForEach-Object { Write-Host "  $_" -ForegroundColor DarkYellow }
    }
}

# ---------------------------------------------------------------------------
# Verify load chain
# ---------------------------------------------------------------------------
$requiredDlls = @('skotiq_bridge.dll', 'libraw.dll')
if (-not $Dev) {
    $requiredDlls += 'sqlite3.dll'
}
foreach ($required in $requiredDlls) {
    $path = Join-Path $OutputDir $required
    if (-not (Test-Path $path)) {
        throw "Staging incomplete: missing $required"
    }
}

Write-Host ""
Write-Host "Staging complete. Launch:" -ForegroundColor Yellow
Write-Host "  $(Join-Path $OutputDir 'skotiq.exe')"
