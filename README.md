<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/branding/banner.gif">
  <source media="(prefers-color-scheme: light)" srcset="assets/branding/banner-light.gif">
  <img src="assets/branding/banner.png" width="960" alt="Skotiq — astrophotography capture software">
</picture>

# Skotiq

**Your whole night, in focus.**

Plan, capture, calibrate and integrate in one astrophotography workspace.
**Free to use. All features included. Optional support through Patreon.**

[![Latest release](https://img.shields.io/github/v/release/Scdouglas1999/Skotiq?label=latest&color=2ea44f)](https://github.com/Scdouglas1999/Skotiq/releases/latest)
[![Desktop](https://img.shields.io/badge/desktop-Windows_%7C_Linux-2563eb)](#downloads)
[![Companion](https://img.shields.io/badge/companion-Android-7c3aed)](#running-it-from-somewhere-else)
[![License](https://img.shields.io/badge/license-source_available-64748b)](LICENSE)

[**Download 9.5.0**](https://github.com/Scdouglas1999/Skotiq/releases/latest) · [Documentation](docs/index.md) · [Release notes](docs/release/v9.5.0.md) · [Known limitations](docs/known-limitations.md) · [Patreon](https://www.patreon.com/c/SeanDouglas)

<img src="assets/screenshots/tonight.png" width="1000" alt="Skotiq Tonight during a three-target LRGB run on M31: the plan and its steps, the latest frame, the frame strip, HFR, guiding and focus history, and the connected equipment">

<sub>Rendered from the app over a sample night. The frame is a raw 30 s sub of M31 from the author's rig.</sub>

</div>

---

Plan your targets, connect your equipment, frame the field and run the night from one
workspace. Skotiq brings sequencing, autofocus, guiding, weather monitoring and
post-session processing together around a shared equipment profile and session.

A Rust core handles device control and image processing, with a Flutter desktop
interface and remote access from a second computer or Android companion. A headless
host can keep the observatory running while clients connect and disconnect.

> [!NOTE]
> Skotiq is the renamed Nightshade. Existing installs migrate settings, equipment
> profiles, sequences, targets, and history on first run — see
> [the rename note](docs/release/rebrand-skotiq.md). On Android it's a fresh install
> (`com.skotiq.mobile`) that re-pairs in a minute.

## A night, start to finish

<table>
<tr>
<td width="50%" valign="top">
<img src="assets/screenshots/plan-best-tonight.png" width="100%" alt="Skotiq Plan ranking the OpenNGC catalog for tonight, each target with its transit time, altitude and time above 30 degrees, beside the top pick's altitude curve, size against the camera field and the reasons it was chosen">
<p><b>Work out what to shoot.</b> Everything in the catalog, scored for tonight against
how high it gets, when it transits, how long it stays up, where the Moon is and what your
horizon blocks. Click one and you get its altitude curve and a suggested exposure.</p>
</td>
<td width="50%" valign="top">
<img src="assets/screenshots/framing.png" width="100%" alt="Skotiq framing for NGC 7331: the camera's 1.00 by 0.75 degree field of view drawn over SDSS color survey imagery of the galaxy, with Stephan's Quintet below it, the target's altitude tonight and the sensor size and image scale from the active equipment profile">
<p><b>Frame it before you waste the clear sky.</b> Your actual sensor and focal length
over real survey imagery, so you can see whether it fits and which way to rotate.
Mosaic panels get laid out here too.</p>
</td>
</tr>
<tr>
<td valign="top">
<img src="assets/screenshots/equipment.png" width="100%" alt="Skotiq Equipment with a ZWO ASI1600MM-Cool at -10 °C, a Pegasus NYX-101 tracking, a ZWO EAF focuser, a seven-slot filter wheel and PHD2 guiding all connected, beside the profile's readiness and device health">
<p><b>Connect once.</b> Save the rig as a profile — camera, mount, focuser, filter wheel,
guider and the optics in front of them — and it brings the lot back next time.</p>
</td>
<td valign="top">
<img src="assets/screenshots/sequencer.png" width="100%" alt="Skotiq Sequencer with a three-target plan running: NGC 7331, M31 and M1 each acquired, then an LRGB exposure block and a meridian flip watchdog, and the dawn teardown steps, as a table with counts and clock times">
<p><b>Build the run.</b> Steps you drag together: cool the camera, autofocus, loop through
filters, dither, flip, park. A twelve-hour run reads as a table with counts and finish
times rather than a tree you scroll through.</p>
</td>
</tr>
<tr>
<td valign="top">
<img src="assets/screenshots/imaging.png" width="100%" alt="Skotiq Imaging showing the latest M31 frame with its HFR and star count, beside the capture settings and the session's frame count and integration">
<p><b>Watch the frames come in.</b> Star count, HFR and eccentricity measured off each
frame as it lands, so you find out focus has drifted before you've lost an hour to it.</p>
</td>
<td valign="top">
<img src="assets/screenshots/guiding.png" width="100%" alt="Skotiq Guiding with PHD2: the guide star, an RA and Dec trace at 0.66 arcseconds RMS, star statistics, and the dither and calibration controls alongside">
<p><b>Guide without alt-tabbing.</b> Drive PHD2 from here, or use the built-in multi-star
guider. Capture waits for the dither to settle either way.</p>
</td>
</tr>
<tr>
<td valign="top">
<img src="assets/screenshots/weather.png" width="100%" alt="Skotiq Weather on a clear night: the GOES satellite frame over the observing site with the alert radius marked, and the forecast at zero percent cloud with no alert">
<p><b>See the clouds coming.</b> Live satellite imagery over your site, with an alert
radius you set. Weather, your safety monitor, twilight and free disk space all feed one
answer about whether it's safe to carry on.</p>
</td>
<td valign="top">
<img src="assets/screenshots/darkroom.png" width="100%" alt="Skotiq Darkroom on M31: the L, R, G and B masters built from the week's nights, tonight's frames ready to fold in, every night of the target on one timeline, and the darks, bias and flats each filter is calibrated with">
<p><b>Process what you shot.</b> The Darkroom stacks each filter's frames into masters,
calibrated with the darks, bias and flats it matches from your library, and drafts the
color composite for you at dawn. The picture of M31 above is a raw 30 s sub from the
author's rig.</p>
</td>
</tr>
<tr>
<td colspan="2" valign="top">
<img src="assets/screenshots/analytics-history.png" width="100%" alt="Skotiq Analytics History: totals over every night on record, then each night with its run, status, elapsed time, frames, integration and median HFR">
<p><b>Look back at it.</b> Every session with its frame count, integration time and
median HFR, the guiding history, and what the automation decided and why. Frames get
labeled, never deleted or thrown out for you.</p>
</td>
</tr>
</table>

## What else is in there

Sequences are built from steps, and the steps cover the awkward parts: retries, meridian
flips, dithering, V-curve autofocus, calibration frames, and conditions and loops around
any of it. If the machine restarts mid-run, the sequence can pick up where it left off.

When the app doesn't know whether it's safe — no weather data, a sensor that's gone
quiet — it treats that as *not safe* rather than assuming things are fine. Bad weather,
a full disk, or an emergency stop can hold the run and send the mount to park with the
dome and cover shut.

Automated decisions get written down as they happen, so when something goes wrong at 2am
you can read back what the app thought it was doing instead of guessing.

There's a fair amount beyond plain capture, too:

- **Tonight** is the night-control room: the target, the plan with clock times, the
  frame stage, charts for guiding and focus, the night's log, the devices, the
  conditions, and the recovery state — one screen, not six panels.
- **Smart Night** builds the night's plan for you: targets that fit the dark hours,
  filters that suit each target type, rotated frame by frame, and the flats and darks
  the night needs, reusing what your calibration library already has.
- **DepthLock** measures a faint structure you mark on every matching frame, across
  nights, and tells you when it has reached the depth you asked for. The imaging
  computer does the measuring; a phone or second desktop only marks the region.
- **Live stacking** builds a running stack while you capture, so you can see the target
  come up during the night.
- **The Flat Wizard** finds the exposure for each filter's flats, from a flat panel or
  the twilight sky. Sequences and Smart Night drive a flat panel's light, brightness
  and cover.
- **Your Sky** builds a personal atlas out of your own plate-solved frames, filling in
  as you shoot more.
- **First Light** goes through transient candidates and cross-matches them. It can
  submit to TNS directly; AAVSO and MPC come out as files you send yourself.
- **Constellation** and **Collaborative Sky** handle shared calibration libraries,
  mosaic panels a group can split between them, and live shared sessions. They only
  work against a server you or your club runs — there's no public Skotiq server and no
  default address.
- **Science tools** for photometric calibration against catalog references, period
  analysis, and report exports.
- **Backup** to a local folder, WebDAV, or S3-compatible storage (AWS, MinIO,
  Backblaze), with credentials kept in your operating system's keyring.

## Running it from somewhere else

You can run Skotiq as a normal desktop app, or leave it running on the computer at the
telescope and connect from elsewhere. The machine with the hardware stays in charge
either way.

| | Good for | What you get |
|---|---|---|
| **Desktop app** | Setting up, planning, imaging, going through results | Everything |
| **A second PC** | A proper remote control room | The full desktop app linked to the host's live session over the network — same screens, same frames, same run |
| **Headless host** | An observatory PC you don't sit at | The same program with `--headless`, plus a password-protected API and a browser dashboard at `/dashboard` |
| **Android app** | Checking from bed, or stopping something | A remote control for the host: pairing, monitoring, the run, equipment, flats, DepthLock, alerts and backups. The host does the work, so the night carries on if the phone disconnects |

A few things worth knowing before you put a host on a network:

- It only listens on the local machine (port 8080) until you set up a password.
  Putting it on the network without one takes a deliberate command-line flag.
- With no password set, anything that matters returns "not authorized". Only pairing
  and the dashboard page stay reachable, so a fresh machine can still be set up.
- Access tokens can be view-only, control or admin, or limited to particular things.
- Push notifications work over your own network out of the box. Push from outside your
  network is written but does nothing until you supply your own Firebase or Apple
  credentials.

Read the [secure setup guide](docs/headless-secure-setup.md) before exposing a host to
a network you don't control, and the [firewall notes](docs/troubleshooting/firewall.md)
if a second device can't find it.

## Hardware

Skotiq talks to gear four ways. A yes means Skotiq can look for and connect to
devices that way on that platform — what any individual driver can actually do is up
to the driver, and it tells you once it connects.

| | Windows | Linux | macOS | Notes |
|---|:---:|:---:|:---:|---|
| **ASCOM COM** | Yes | — | — | Needs the ASCOM Platform and your device drivers installed |
| **ASCOM Alpaca** | Yes | Yes | Yes | Network devices and bridges |
| **INDI** | Yes | Yes | Yes | Needs an INDI server it can reach; how much works varies by driver |
| **Native SDK** | If installed | If installed | If installed | Only works once you've installed the manufacturer's own library and driver |

This is the same table the app shows under Settings → Connection. If they ever
disagree, that's a bug worth reporting.

There are native camera drivers for **ZWO ASI, QHY, Player One, SVBony, Atik, FLI,
Moravian and the Touptek family**, DSLR and mirrorless cameras through **libgphoto2**
(Canon, Nikon, Sony and others) and **Fujifilm**'s own SDK, and native mount support for **SkyWatcher/Synta,
iOptron and LX200-style serial mounts** (Meade, OnStep, Losmandy, 10Micron). The
downloads here contain none of the manufacturers' own libraries — those paths only
light up once you've installed the vendor's driver yourself.

**Plate solving needs ASTAP or astrometry.net.** Install one and point Skotiq at it;
there's no solver built in.

**Guiding** works through PHD2, or with Skotiq's own multi-star guider.

Have a look at the [hardware list](docs/supported-hardware-by-platform.md) before
building a profile.

## Downloads

| File | Platform | Notes |
|---|---|---|
| `skotiq-9.5.0-windows-x64.zip` | Windows x64 | Portable — extract and run. Not code-signed yet |
| `skotiq-9.5.0-linux-x64.tar.gz` | Linux x64 | Portable bundle, needs glibc 2.35 or newer |
| `skotiq-9.5.0-android-arm64-v8a.apk` | Android | The companion app, for 64-bit phones and tablets |
| `skotiq-9.5.0-linux-x64-update.zip`, `manifest-*.json` | — | Used by the built-in updater; you don't need to download these |

**There's no macOS or iOS build.** The Mac version compiles, but nothing is packaged
and neither has ever been run against hardware. Treat them as source only.

`SHA256SUMS.txt` lists a checksum for every file so you can check it downloaded intact. The desktop
archives also contain the license, the third-party notices, and a note of the exact
commit they were built from.

Desktop and Android updates use signed manifests verified against the key embedded
in the app. Windows executables are not code-signed, so Windows may display a
SmartScreen warning. Back up your settings and database before upgrading.

**What you need to run it.** On Windows: Windows 10 or 11 (64-bit), 8 GB of RAM
(16 GB is better), a reasonably modern GPU, and the ASCOM Platform if you use ASCOM
drivers. On Linux: 64-bit with glibc 2.35 or newer, an OpenGL 3.3 GPU, and GTK 3,
libsecret, libusb, libudev and OpenSSL. USB gear also needs the manufacturer's udev
rules and the right group membership. Allow about 500 MB for the app, plus room for
your catalogs and frames.

## Getting started

1. Download the file for your platform from
   [Releases](https://github.com/Scdouglas1999/Skotiq/releases/latest), and check its
   checksum in `SHA256SUMS.txt`.
2. Extract the whole thing somewhere you can write to. Don't run it from inside the
   zip.
3. Start it — `skotiq.exe` on Windows, `./skotiq` on Linux. Windows may warn about an
   unsigned program; verify the download before running it.
4. **Download the sky catalogs on first run.** They aren't bundled, because they're
   large. Settings → Catalogs → Download catalogs fetches the star and deep-sky
   catalogs, about 60 MB. Until you do, the planetarium only has a handful of bright
   stars and the planner has nothing to score.
5. Install whatever your rig needs that Skotiq can't ship: the ASCOM Platform and your
   drivers on Windows, an INDI server on Linux, PHD2 if you guide with it, and ASTAP
   or astrometry.net for plate solving.
6. Connect your first device and save an equipment profile.

Longer versions: [installation](docs/getting-started/installation.md) →
[first connection](docs/getting-started/first-connection.md) →
[first image](docs/getting-started/first-image.md).

To run it as an observatory machine instead:

```
skotiq --headless --require-auth
```

## Tested under the night sky

NGC 891 data from **eight nights in October 2026** has been captured and integrated
with Skotiq on the owner's Windows rig: a Pegasus NYX-101 mount, ZWO ASI1600MM-Cool
camera, ZWO EAF focuser, eight-slot filter wheel and PHD2 guiding. The finished
LRGB + Hα image combines 824 accepted exposures totaling 27h 19m 30s, with 2× drizzle.
Final image finishing was performed in PixInsight with GraXpert and RC Astro tools;
it is not an automatic Darkroom result. This evidence describes that rig, not every
supported hardware combination.

See [compatibility and known limitations](docs/known-limitations.md) for hardware
coverage, platform availability and remaining limitations. Subsequent integration
changes are validated separately by automated checks.

## Building it yourself

It's a Flutter workspace over a Rust core, joined with `flutter_rust_bridge` and
managed with Melos. Use the scripts — they keep the generated code and the native
libraries in step.

```bash
dart pub global activate melos
melos bootstrap
./scripts/dev.sh          # Linux and macOS
```

On Windows that's `melos run dev` instead.

| Command | What it does |
|---|---|
| `./scripts/dev.sh` / `melos run dev` | Regenerate the bridge, build Rust, launch the desktop app |
| `./scripts/dev.sh --skip-frb` / `melos run dev:quick` | The same, without regenerating the bridge |
| `melos run generate` | Regenerate the database, model and bridge code |
| `melos run test` | Run the tests |
| `melos run analyze` | Static analysis |
| `melos run build:desktop:linux` | Build the Linux release |
| `melos run build:desktop:windows` | Build the Windows release |

CI uses Flutter 3.44.1 and stable Rust. Platform prerequisites, and what to do when
the bridge misbehaves, are in the [developer docs](docs/index.md) and the
[bridge guide](docs/FRB_TROUBLESHOOTING.md).

## Documentation

| Getting going | Using it | How it works |
|---|---|---|
| [Installation](docs/getting-started/installation.md) | [Supported hardware](docs/supported-hardware-by-platform.md) | [Architecture](docs/architecture.md) |
| [First connection](docs/getting-started/first-connection.md) | [Known limitations](docs/known-limitations.md) | [Plugin SDK](docs/plugin_sdk/README.md) |
| [First image](docs/getting-started/first-image.md) | [Securing a headless host](docs/headless-secure-setup.md) | [HTTP API](docs/api/README.md) |
| [9.5.0 release notes](docs/release/v9.5.0.md) | [Backup and moving machines](docs/migration-backup-restore.md) | [Contributing](.github/CONTRIBUTING.md) |
| [The rename](docs/release/rebrand-skotiq.md) | [Remote control](docs/remote-control.md) | [Changelog](docs/CHANGELOG.md) |
| | [DepthLock](docs/depthlock.md) | |

The [Plugin SDK](docs/plugin_sdk/README.md) covers plugins built into the app, with
working examples in `packages/skotiq_plugins`. Dropping a third-party plugin binary
into a released build isn't supported.

## Support and contribute

Skotiq is independently developed by Sean Douglas. **All features are free to use;
Patreon is entirely optional.** There is no feature unlock or required subscription.

[**Support Skotiq on Patreon →**](https://www.patreon.com/c/SeanDouglas)

Support helps fund development, hardware testing and compatibility work. Membership
options are described on Patreon. Reporting reproducible issues, improving the docs
and sharing your imaging experience also help the project.

[Report a bug](https://github.com/Scdouglas1999/Skotiq/issues) with your operating
system, equipment and driver versions, reproduction steps and relevant logs.
See [Contributing](.github/CONTRIBUTING.md) for development guidance and
[Security](.github/SECURITY.md) for private vulnerability reports.

## License

Skotiq is source-available, which isn't the same as open source. You can read, build
and audit it under the terms in [LICENSE](LICENSE). Please read those terms before
redistributing it or building something on top of it.

---

<div align="center">

[Download](https://github.com/Scdouglas1999/Skotiq/releases/latest) · [Docs](docs/index.md) · [Issues](https://github.com/Scdouglas1999/Skotiq/issues) · [Patreon](https://www.patreon.com/c/SeanDouglas)

</div>
