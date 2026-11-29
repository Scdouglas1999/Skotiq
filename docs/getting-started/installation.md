# Installation Guide

This guide matches the official Skotiq 9.5.0 downloads. Read the
[9.5.0 release notes](../release/v9.5.0.md),
[supported-hardware matrix](../supported-hardware-by-platform.md), and
[compatibility notes](../known-limitations.md) before connecting equipment.

Release engineering validates this guide against
`docs/release-validation-template.md`,
`docs/supported-hardware-by-platform.md`, `docs/known-limitations.md`,
`docs/production-readiness/linux-release-ci-recipe.md`, and
`docs/production-readiness/linux-release-package-metadata.json`. A Linux
artifact is not promoted without passing its recorded `runtimeSmokeChecks`.

## Downloads

Open the [Skotiq releases
page](https://github.com/Scdouglas1999/Skotiq/releases) and download the
artifact for your platform:

| Platform | 8.0.0 artifact | Distribution status |
| --- | --- | --- |
| Windows x64 | `skotiq-8.0.0-windows-x64.zip` | Portable; executable not code-signed |
| Linux x64 | `skotiq-8.0.0-linux-x64.tar.gz` | Portable tar bundle |
| Android | `skotiq-8.0.0-android-arm64-v8a.apk` | Signed sideload companion for 64-bit devices |
| macOS | None | Build from source for development |
| iOS | None | Build from source with your Apple signing identity |

`SHA256SUMS.txt` in each release lists the checksum of every package. (The
`linux-x64-update.zip` is for the in-app updater; download the tar.gz.) Desktop archives
include `SKOTIQ-LICENSE.txt`, `THIRD_PARTY_NOTICES.md`, and the applicable
third-party license text. `SOURCE-COMMIT.txt` records the exact source commit
used to build each desktop archive.

## System requirements

### Windows

- Windows 10 or 11, 64-bit
- 8 GB RAM minimum; 16 GB recommended
- DirectX 11-capable GPU with 2 GB VRAM
- Approximately 500 MB for the app, plus image/catalog storage
- ASCOM Platform and device drivers when using local ASCOM COM devices

### Linux

- x86-64 Linux with glibc 2.35 or newer (Ubuntu 22.04 / Debian Bookworm or
  equivalent)
- 8 GB RAM minimum; 16 GB recommended
- OpenGL 3.3-capable GPU
- GTK 3, libsecret, libusb, libudev, and OpenSSL runtime libraries
- OpenGL, EGL, and GLES runtime libraries. For Debian/Ubuntu headless or Xvfb
  installations, install `libgl1 libegl1 libgles2 libgl1-mesa-dri` for Mesa
  software rendering; Flutter loads GLES even in headless mode.
- A reachable INDI server for INDI equipment control

Debian Bookworm builds bundle LibRaw but still use its system dependencies:
`libjpeg62-turbo` (`libjpeg.so.62`), `liblcms2-2`, `libgomp1`, and the standard
GCC/C++ runtime libraries. A newer glibc alone does not make that bundle
compatible with a distribution that provides a different JPEG ABI.

Vendor-native USB devices may require
vendor udev rules, libraries, and group membership.

## Windows installation

1. Download `skotiq-8.0.0-windows-x64.zip` and `SHA256SUMS.txt`.
2. Optionally verify it in PowerShell:

   ```powershell
   Get-FileHash .\skotiq-8.0.0-windows-x64.zip -Algorithm SHA256
   ```

   Compare the result with the zip's line in `SHA256SUMS.txt`.
3. Extract the entire archive to a writable folder. Do not run the executable
   from inside the ZIP.
4. Run `skotiq.exe`.
5. Windows SmartScreen may show “Windows protected your PC” because the executable is
   not code-signed. Confirm the file hash and GitHub release source before using
   “More info” → “Run anyway.”
6. Install ASCOM Platform and the matching device drivers before configuring
   ASCOM hardware.

The official archive includes the Skotiq bridge, LibRaw, and required MSVC
runtime DLLs. It does **not** redistribute vendor camera/mount SDK DLLs. Install
a compatible vendor library yourself or use ASCOM/Alpaca.

## Linux installation

1. Download `skotiq-8.0.0-linux-x64.tar.gz` and `SHA256SUMS.txt`.
2. Verify and extract it:

   ```bash
   sha256sum -c --ignore-missing SHA256SUMS.txt
   tar -xzf skotiq-8.0.0-linux-x64.tar.gz
   cd skotiq-8.0.0-linux-x64
   ./skotiq
   ```

Use the `./skotiq` launcher, not `skotiq.bin` directly; the launcher
loads the archive's ABI-matched LibRaw first (and the hermetic `libsqlite3.so`
native asset from `package:sqlite3`).

To install it for your user, with a menu entry and icon, run the installer
from the extracted folder:

```bash
./install.sh
```

It copies the folder to `~/.local/opt/skotiq-<version>`, adds Skotiq to the
application menu (`~/.local/share/applications/skotiq.desktop`), installs the
icon, and links `~/.local/bin/skotiq` when that folder exists. It needs no
root. Installing a newer version replaces the older version's menu entry,
including one made by hand from the older instructions; the older version's
folder stays until you delete it. `./install.sh --remove`, run from the
installed folder, removes that version and its entry. Your observing data is
kept elsewhere and neither step touches it.

You can also run the archive in place with `./skotiq` without installing it.

The app already sets its Wayland app id and X11 `WM_CLASS` to
`com.skotiq.desktop`, so the entry resolves to the running window.

For INDI, install and start the server/drivers through your distribution. For
example, Ubuntu users can install the appropriate INDI packages and then point
Skotiq at that server. The official archive does not bundle INDI or vendor
device SDKs.

## Android companion installation

1. Download `skotiq-8.0.0-android-arm64-v8a.apk` to the Android device.
2. Verify the SHA-256 if your download tool supports it.
3. Allow “Install unknown apps” for the browser/file manager you used, then
   open the APK.
4. This is a signed sideload package distributed through GitHub, rather than
   the Play Store. It runs on 64-bit (`arm64-v8a`) phones and tablets, which
   is nearly every device sold since 2017.
5. Pair it with a running Skotiq desktop/headless host over the LAN.

The mobile app is a companion for monitoring and light control; the desktop is
the full equipment-control surface.

## First launch

Skotiq was previously released under another name. On first launch it moves an
existing install's data across automatically, so settings, profiles and history
carry over without manual copying.

1. Open Tonight and confirm the UI loads without an error banner.
2. Create an equipment profile under Equipment.
3. Open the Planetarium (Ctrl+K, then type its name) and confirm the sky
   view renders.
4. Connect one device at a time and verify telemetry before issuing motion or
   exposure commands.
5. Run at least one complete supervised session on your exact rig before using
   unattended automation.

Check Settings → File Paths for the resolved database, log and capture locations.
Application settings and the database can live in different directories, and
`SKOTIQ_DATA_DIR` / `SKOTIQ_DATABASE_DIR` can relocate them. Use the built-in
backup and restore workflow when moving an installation.

## Updating

Desktop and Android builds check GitHub Releases for updates and verify signed
platform manifests against the trusted public key embedded in the app. The
desktop bundle includes its updater. Manual installation remains available:

1. Create a backup from Settings → Backup & Restore.
2. Read the target release notes and known limitations.
3. Download and verify the new artifact from GitHub.
4. Keep the old portable folder until the new build opens your profile and you
   have verified the migration.
5. Replace/extract the new bundle, launch it, and confirm your equipment profile
   before connecting hardware.

The 8.0 release checks include migration from a schema v51 profile (created by
tagged v4.3.0 code) to v62 on a copied database. Your own backup remains the
rollback path. Android uses a new application identity after the rename, so
install Skotiq separately and pair it with your host again.

## Troubleshooting

- Windows SmartScreen: verify the SHA-256 and release source, then use “More
  info” → “Run anyway.”
- Missing Windows device: install ASCOM/vendor drivers; official artifacts do
  not include vendor SDK DLLs.
- Linux startup/library error: run `ldd ./skotiq.bin` from the extracted
  directory and install the missing system library. Start via `./skotiq`.
- Pairing failure: keep both devices on the same LAN, allow Skotiq through
  the host firewall, and retry QR/manual pairing.

Continue with [Connecting Your First Device](first-connection.md) and
[Capturing Your First Image](first-image.md). For help, use the
[troubleshooting guide](../troubleshooting/common-issues.md) or
[GitHub Issues](https://github.com/Scdouglas1999/Skotiq/issues).
