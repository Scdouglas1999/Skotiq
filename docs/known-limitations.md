# Compatibility

What Skotiq runs on, what it needs from you, and the few things it doesn't do yet.
For installation help, see the [setup guide](getting-started/installation.md). For
equipment, see the [hardware list](supported-hardware-by-platform.md).

## Platforms

- **Windows and Linux x64** desktop packages, and an **Android** companion for
  64-bit phones and tablets.
- **No macOS or iOS packages yet.** The desktop app builds for macOS from source.
- The imaging host and every linked client run the same release. Update the host
  first; the link screen says which side to update if they differ.

## Equipment

- **ASCOM COM is Windows-only.** On Linux, use INDI, ASCOM Alpaca or a native driver.
- **Vendor SDKs aren't bundled.** The native camera and device drivers start working
  once you've installed the manufacturer's own library and driver.
- **INDI and Alpaca** support depends on the driver: Skotiq uses what the driver
  offers and tells you when a control isn't available.
- **Plate solving** needs ASTAP or astrometry.net installed.

## Remote access and alerts

- A headless host listens only on the local machine until you set a password. See
  [securing a headless host](headless-secure-setup.md).
- Email, webhook and Telegram secrets are stored in the operating system's keyring.
  A host with no keyring (a Linux box with no desktop session, for example) can't
  store them, and the alert settings say so.
- Push from outside your own network needs your own Firebase or Apple credentials.

## Updates and signing

- Updates are downloaded from GitHub Releases and checked against the signing key
  built into the app. The Android app keeps the same signing key between releases,
  so it updates in place.
- Windows executables aren't code-signed, so Windows may show a SmartScreen warning.
  Check the download against `SHA256SUMS.txt`.

## Weather

Internet location and cloud forecasts are approximate. If automation should stop for
weather, use a local safety monitor or weather sensor.
