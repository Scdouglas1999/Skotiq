# Build the Windows installer (Inno Setup, apps/desktop/installer/installer.iss)
# from the release bundle. Releases publish the zip release.yml packages; this
# installer is for local distribution.
#
# Usage:
#   .\scripts\package_windows.ps1                     # build the release bundle, then the installer
#   .\scripts\package_windows.ps1 -SkipBuild          # installer from the bundle already built
#   .\scripts\package_windows.ps1 -IncludeVendorSdks  # also bundle native\sdk\windows (local only)
#
# SKOTIQ_UPDATE_PUBLIC_KEY, when set, replaces the built-in OTA verification
# key; WINDOWS_SIGNING_CERT_BASE64 (+ _PASSWORD), when set, Authenticode-signs
# the binaries and the installer.

param(
    [switch]$SkipBuild,
    [switch]$IncludeVendorSdks
)

$ErrorActionPreference = 'Stop'

function Assert-Tool($name) {
    if (-not (Get-Command $name -ErrorAction SilentlyContinue)) {
        throw "$name not found on PATH. Please install or add it to PATH."
    }
}

function Invoke-Step($name, [scriptblock]$action) {
    Write-Host "==> $name" -ForegroundColor Cyan
    & $action
    Write-Host "[OK] $name" -ForegroundColor Green
}

# A blank WINDOWS_SIGNING_CERT_BASE64 leaves the files unsigned; a set but
# broken certificate fails the build.
function Invoke-AuthenticodeSign([string[]]$paths) {
    $certB64 = $env:WINDOWS_SIGNING_CERT_BASE64
    if ([string]::IsNullOrWhiteSpace($certB64)) {
        Write-Host "WINDOWS_SIGNING_CERT_BASE64 not set: skipping Authenticode signing." -ForegroundColor DarkYellow
        return
    }
    $targets = @($paths | Where-Object { Test-Path $_ })
    if ($targets.Count -eq 0) {
        Write-Host "Authenticode: no files to sign." -ForegroundColor DarkYellow
        return
    }
    $signtool = Get-ChildItem "C:\Program Files (x86)\Windows Kits\10\bin\*\x64\signtool.exe" -ErrorAction SilentlyContinue |
        Sort-Object FullName -Descending | Select-Object -First 1
    if (-not $signtool) {
        throw "WINDOWS_SIGNING_CERT_BASE64 is set but signtool.exe was not found under the Windows 10 SDK."
    }
    $pfx = Join-Path ([IO.Path]::GetTempPath()) "skotiq_codesign.pfx"
    try {
        [IO.File]::WriteAllBytes($pfx, [Convert]::FromBase64String($certB64))
        & $signtool.FullName sign /fd SHA256 /tr http://timestamp.digicert.com /td SHA256 `
            /f $pfx /p $env:WINDOWS_SIGNING_CERT_PASSWORD @targets
        if ($LASTEXITCODE -ne 0) { throw "signtool sign failed (exit $LASTEXITCODE)" }
        & $signtool.FullName verify /pa @targets
        if ($LASTEXITCODE -ne 0) { throw "signtool verify failed (exit $LASTEXITCODE)" }
        Write-Host "Authenticode-signed $($targets.Count) file(s)." -ForegroundColor DarkGreen
    }
    finally {
        Remove-Item $pfx -Force -ErrorAction SilentlyContinue
    }
}

$repoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $repoRoot

Assert-Tool dart
Assert-Tool iscc

$desktopDir = Join-Path $repoRoot "apps/desktop"
$releaseDir = Join-Path $desktopDir "build/windows/x64/runner/Release"
$installerScript = Join-Path $desktopDir "installer/installer.iss"
$installerOutDir = Join-Path $desktopDir "build/installer"

if (-not $SkipBuild) {
    Invoke-Step "Build the Windows release bundle" {
        # An empty define would disable update trust, so the key is passed
        # only when it is set.
        $flutterArgs = @()
        if (-not [string]::IsNullOrWhiteSpace($env:SKOTIQ_UPDATE_PUBLIC_KEY)) {
            $flutterArgs += "--dart-define=SKOTIQ_UPDATE_PUBLIC_KEY=$($env:SKOTIQ_UPDATE_PUBLIC_KEY)"
        }
        dart (Join-Path $PSScriptRoot "build.dart") release windows -- @flutterArgs
        if ($LASTEXITCODE -ne 0) { throw "build.dart release windows failed (exit $LASTEXITCODE)" }
    }
}

foreach ($required in @("skotiq.exe", "skotiq_bridge.dll", "libraw.dll", "updater.exe")) {
    if (-not (Test-Path (Join-Path $releaseDir $required))) {
        throw "The release bundle has no $required ($releaseDir); run without -SkipBuild."
    }
}

if ($IncludeVendorSdks) {
    Invoke-Step "Stage the vendor SDK DLLs from native\sdk\windows" {
        & (Join-Path $PSScriptRoot "stage_windows_release.ps1") -Profile Release -IncludeVendorSdks
    }
}

Invoke-Step "Authenticode sign Release binaries (optional)" {
    Invoke-AuthenticodeSign (Get-ChildItem $releaseDir -Recurse -Include *.exe, *.dll |
        Select-Object -ExpandProperty FullName)
}

Invoke-Step "Build installer with Inno Setup" {
    New-Item -ItemType Directory -Path $installerOutDir -Force | Out-Null
    iscc "/O$installerOutDir" $installerScript
    if ($LASTEXITCODE -ne 0) { throw "iscc failed (exit $LASTEXITCODE)" }
}

Invoke-Step "Authenticode sign installer (optional)" {
    Invoke-AuthenticodeSign (Get-ChildItem $installerOutDir -Filter *.exe |
        Select-Object -ExpandProperty FullName)
}

Write-Host ""
Write-Host "Done. Installer is under: $installerOutDir" -ForegroundColor Yellow
