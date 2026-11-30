//! Mosaic-stitching pipeline — project N plate-solved panel masters onto a
//! shared tangent-plane canvas and blend them into one mosaic master.
//!
//! This module exposes the native panel-mosaic stitcher
//! ([`skotiq_imaging::mosaic_stitch`]) to Dart through the same
//! **JSON-in / JSON-out** boundary the rest of the post-session / finishing
//! surface uses (see [`crate::post_session`] for the canonical template and
//! the rationale). Every knob — resampler, normalization toggle, blend mode,
//! feather width, output pixel scale, output/coverage/preview paths — rides
//! inside the JSON payload, so adding one never triggers a
//! `flutter_rust_bridge` regen. The boundary is exactly one
//! `String -> Result<String, String>` function:
//!
//! * [`stitch_mosaic`] — read each panel FITS (image + WCS from its CD-matrix
//!   header), stitch onto a common gnomonic canvas, write the `F32` master, an
//!   optional `F32` coverage plane, and an optional stretched preview PNG.
//!
//! The stitch is **stateless per call** (no process-wide singleton) and
//! CPU-bound; the Dart side runs it off the UI isolate. As everywhere in this
//! surface, every failure mode (no panels, unreadable FITS, missing WCS, a
//! degenerate solve, a canvas blow-up, a write failure) surfaces as
//! `Err(String)` — never a silent partial mosaic.

use crate::json_call::{self, JsonCallError};
use crate::output::ensure_parent_dir;
use serde::{Deserialize, Serialize};
use skotiq_imaging::mosaic_stitch::{
    self, MosaicBlend, MosaicError, MosaicPanel, MosaicStitchConfig,
};
use skotiq_imaging::registration::Interpolator;
use skotiq_imaging::{read_frame, write_fits, FitsHeader, SipWcs};
use skotiq_imaging::{MasterFrameKind, MasterHeader, ProductCards};
use std::path::Path;

// JSON contracts

/// One panel feeding the mosaic.
///
/// `fits_path` is the integrated, plate-solved panel master. The panel WCS is
/// **read from that FITS header** (`CRVAL1/2`, `CRPIX1/2`, `CD1_1..CD2_2`, or a
/// `CDELT`/`CROTA` fallback), its SIP distortion included. The optional `wcs`
/// block (the `integrated_masters` WCS columns, eight linear numbers) places a
/// panel whose header carries no WCS.
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct PanelArgs {
    /// FITS path of the integrated panel master.
    fits_path: String,
    /// A linear WCS for a panel whose header has none.
    wcs: Option<WcsArgs>,
}

/// An explicit CD-matrix WCS. Degrees / pixels, FITS
/// 1-based `CRPIX`. Field names are the literal FITS WCS keywords
/// (`crval1`, `crpix1`, `cd1_1`, …) — no camelCase rename, so the JSON keys
/// match the CD-matrix columns the caller already carries.
#[derive(Debug, Clone, Copy, Deserialize)]
struct WcsArgs {
    crval1: f64,
    crval2: f64,
    crpix1: f64,
    crpix2: f64,
    cd1_1: f64,
    cd1_2: f64,
    cd2_1: f64,
    cd2_2: f64,
}

impl From<WcsArgs> for SipWcs {
    fn from(w: WcsArgs) -> Self {
        SipWcs::tan_only(
            w.crval1, w.crval2, w.crpix1, w.crpix2, w.cd1_1, w.cd1_2, w.cd2_1, w.cd2_2,
        )
    }
}

/// Stitch tunables. Each unset field falls back to the
/// [`MosaicStitchConfig::default`] (Lanczos-3, normalize on, feather blend,
/// 64 px feather, median panel scale).
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct StitchConfigArgs {
    /// An [`Interpolator`] word; unset or blank is Lanczos-3.
    resampler: Option<String>,
    /// Cross-panel photometric matching. Default `true`.
    normalize: Option<bool>,
    /// `"feather"` (default) | `"none"`.
    blend: Option<String>,
    /// Feather ramp width in output pixels. Default `64`.
    feather_px: Option<f64>,
    /// Output pixel scale (arcsec/px). Unset / `<= 0` ⇒ median panel scale.
    output_pixel_scale_arcsec: Option<f64>,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct OutputArgs {
    /// Output FITS path for the linear `F32` mosaic master (required).
    mosaic_fits_path: String,
    /// Optional output FITS path for the `F32` per-pixel coverage plane.
    coverage_fits_path: Option<String>,
    /// Optional stretched preview PNG path for the mosaic master.
    preview_png_path: Option<String>,
}

/// Top-level request for [`stitch_mosaic`].
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct StitchMosaicArgs {
    /// The panel masters to stitch.
    panels: Vec<PanelArgs>,
    /// Stitch tunables (optional; defaults applied per field).
    config: StitchConfigArgs,
    output: OutputArgs,
}

/// Response for [`stitch_mosaic`].
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct StitchMosaicResult {
    /// Path the `F32` mosaic master was written to.
    output_path: String,
    /// Path the coverage plane was written to, when requested.
    coverage_path: Option<String>,
    /// Path the preview PNG was written to, when requested.
    preview_png_path: Option<String>,
    /// Output canvas width in pixels.
    out_width: u32,
    /// Output canvas height in pixels.
    out_height: u32,
    /// Number of overlapping panel pairs found.
    overlap_pairs: usize,
    /// Mean of the solved per-panel gains (diagnostic).
    mean_panel_gain: f64,
}

// Public FFI entry point

/// The work behind the bridge's `api_stitch_mosaic`, which describes the request
/// and the reply.
pub fn stitch_mosaic(args_json: String) -> Result<String, JsonCallError> {
    json_call::json_call::<StitchMosaicArgs, _>("stitch", &args_json, stitch_mosaic_impl)
}

fn stitch_mosaic_impl(args: StitchMosaicArgs) -> Result<StitchMosaicResult, String> {
    if args.panels.is_empty() {
        return Err("no panels supplied to the mosaic stitcher".to_string());
    }
    if args.output.mosaic_fits_path.trim().is_empty() {
        return Err("output.mosaicFitsPath is required".to_string());
    }

    // Read each panel master + resolve its WCS.
    let mut panels: Vec<MosaicPanel> = Vec::with_capacity(args.panels.len());
    for (idx, pa) in args.panels.iter().enumerate() {
        if pa.fits_path.trim().is_empty() {
            return Err(format!("panel {idx} has an empty fitsPath"));
        }
        let (image, header) = read_frame(Path::new(&pa.fits_path))
            .map_err(|e| format!("failed to read panel '{}': {e:?}", pa.fits_path))?;
        let wcs = wcs_from_header(&header)
            .or_else(|| pa.wcs.map(SipWcs::from))
            .ok_or_else(|| {
                format!(
                    "panel '{}' has no usable WCS (need CRVAL1/2 + CD matrix or CDELT/CROTA)",
                    pa.fits_path
                )
            })?;
        panels.push(MosaicPanel { image, wcs });
    }

    let cfg = build_config(&args.config)?;

    let output = mosaic_stitch::stitch_mosaic(&panels, &cfg).map_err(|e| describe_error(&e))?;

    // Write the F32 master, stamping the output canvas WCS.
    let master_path = Path::new(&args.output.mosaic_fits_path);
    ensure_parent_dir(master_path)?;
    let mut header = MasterHeader {
        cards: ProductCards::master(MasterFrameKind::Light).with_calstat("Skotiq mosaic stitch"),
        optics: None,
        integration_s: None,
        filter: None,
        object: None,
        instrument: None,
        date_obs: None,
        sub_exposure_s: None,
        rejection: None,
        calibration_warns: None,
    }
    .header();
    header.set_int("NPANELS", output.stats.panels as i64);
    header.set_int("OVRLPPRS", output.stats.overlap_pairs as i64);
    header.set_float("MOSGAIN", output.stats.mean_panel_gain);
    output.wcs.write_to_header(&mut header);
    header.add_history("Skotiq mosaic stitch (WCS-projected panel composite)");
    write_fits(master_path, &output.master, &header)
        .map_err(|e| format!("failed to write mosaic master: {e:?}"))?;

    // Optional coverage plane FITS.
    let coverage_path = match args.output.coverage_fits_path.as_ref() {
        Some(p) if !p.trim().is_empty() => {
            let path = Path::new(p);
            ensure_parent_dir(path)?;
            let mut h = FitsHeader::new();
            ProductCards::image_type("COVERAGE_MAP").write_to(&mut h);
            output.wcs.write_to_header(&mut h);
            h.add_history("Skotiq mosaic per-pixel contributing-weight (coverage) plane");
            write_fits(path, &output.coverage, &h)
                .map_err(|e| format!("failed to write coverage plane: {e:?}"))?;
            Some(p.clone())
        }
        _ => None,
    };

    // Optional stretched preview PNG.
    // BEST-EFFORT: the preview is a cosmetic convenience, not a real output. A
    // stitch is expensive (read + project + blend every panel); aborting the
    // whole run because an 8-bit sibling PNG failed to write would throw away the
    // master + coverage — the artifacts that actually matter. So a preview-write
    // failure is logged and skipped, never propagated.
    let preview_png_path = match args.output.preview_png_path.as_ref() {
        Some(p) if !p.trim().is_empty() => {
            match crate::output::write_preview_png(&output.master, Path::new(p)) {
                Ok(()) => Some(p.clone()),
                Err(e) => {
                    tracing::warn!(
                        path = %p,
                        error = %e,
                        "mosaic preview PNG write failed; returning master/coverage without a \
                         mosaic preview (best-effort)"
                    );
                    None
                }
            }
        }
        _ => None,
    };

    Ok(StitchMosaicResult {
        output_path: args.output.mosaic_fits_path,
        coverage_path,
        preview_png_path,
        out_width: output.stats.out_width,
        out_height: output.stats.out_height,
        overlap_pairs: output.stats.overlap_pairs,
        mean_panel_gain: output.stats.mean_panel_gain,
    })
}

/// Build a [`MosaicStitchConfig`] from the JSON args, applying the per-field
/// defaults and rejecting unknown enum strings loudly.
fn build_config(args: &StitchConfigArgs) -> Result<MosaicStitchConfig, String> {
    let mut cfg = MosaicStitchConfig::default();
    if let Some(r) = args.resampler.as_ref() {
        cfg.resampler = match r.trim() {
            "" => Interpolator::Lanczos3,
            token => Interpolator::from_wire(token)
                .ok_or_else(|| format!("unknown resampler '{}'", token.to_ascii_lowercase()))?,
        };
    }
    if let Some(n) = args.normalize {
        cfg.normalize = n;
    }
    if let Some(b) = args.blend.as_ref() {
        cfg.blend = match b.trim().to_ascii_lowercase().as_str() {
            "" | "feather" => MosaicBlend::Feather,
            "none" | "average" => MosaicBlend::None,
            other => return Err(format!("unknown blend '{other}'")),
        };
    }
    if let Some(f) = args.feather_px {
        if f > 0.0 {
            cfg.feather_px = f;
        }
    }
    cfg.output_pixel_scale_arcsec = match args.output_pixel_scale_arcsec {
        Some(s) if s > 0.0 => Some(s),
        _ => None,
    };
    Ok(cfg)
}

/// Map a [`MosaicError`] to a human-readable FFI error string.
fn describe_error(e: &MosaicError) -> String {
    match e {
        MosaicError::NoPanels => "no panels supplied to the mosaic stitcher".to_string(),
        MosaicError::Dimensionless => "a panel has zero width or height".to_string(),
        MosaicError::DegenerateWcs => {
            "a panel (or the output canvas) has a degenerate, non-invertible WCS".to_string()
        }
        MosaicError::ChannelMismatch => "panels have mismatched channel counts".to_string(),
        MosaicError::CanvasTooLarge { pixels } => {
            format!("output canvas too large: {pixels} pixels (check the panel WCS)")
        }
    }
}

/// The WCS a FITS header carries, its SIP distortion included: the panel's
/// distortion is defined over the panel, so its edges land where the solve
/// says.
fn wcs_from_header(header: &FitsHeader) -> Option<SipWcs> {
    SipWcs::from_header(header)
}

#[cfg(test)]
mod tests {
    use super::*;
    use skotiq_imaging::{ImageData, PixelType};
    use std::sync::atomic::{AtomicU64, Ordering};

    static COUNTER: AtomicU64 = AtomicU64::new(0);

    /// The registration warp, the mosaic and the atlas read one resampler
    /// vocabulary: every spelling one of them takes, all of them take.
    #[test]
    fn every_warp_reads_the_same_resampler_words() {
        use crate::post_session::args::AlignArgs;
        use crate::post_session::helpers::build_registration_config;
        for (word, kernel) in [
            ("bilinear", Interpolator::Bilinear),
            ("linear", Interpolator::Bilinear),
            ("catmullRom", Interpolator::CatmullRom),
            ("catmull_rom", Interpolator::CatmullRom),
            ("catmull-rom", Interpolator::CatmullRom),
            ("catmull", Interpolator::CatmullRom),
            ("lanczos3", Interpolator::Lanczos3),
            ("Lanczos", Interpolator::Lanczos3),
            ("", Interpolator::Lanczos3),
        ] {
            let align = AlignArgs {
                resampler: word.to_string(),
                ..AlignArgs::default()
            };
            let registration = build_registration_config(&align).expect(word);
            assert_eq!(registration.interpolator, kernel, "align {word:?}");
            let stitch = StitchConfigArgs {
                resampler: Some(word.to_string()),
                ..StitchConfigArgs::default()
            };
            assert_eq!(
                build_config(&stitch).expect(word).resampler,
                kernel,
                "mosaic {word:?}"
            );
            assert_eq!(
                crate::sky_atlas::parse_interp(word),
                Ok(kernel),
                "atlas {word:?}"
            );
        }
        let align = AlignArgs {
            resampler: "cubic".to_string(),
            ..AlignArgs::default()
        };
        assert_eq!(
            build_registration_config(&align).unwrap_err(),
            "unknown resampler 'cubic'"
        );
        assert_eq!(
            crate::sky_atlas::parse_interp(" Cubic "),
            Err("unknown interpolator 'cubic'".to_string())
        );
    }

    /// A scratch directory that deletes itself when the test ends. Cleanup runs
    /// from `Drop`, so it happens even while a panic unwinds out of a failing test.
    struct TempDir(std::path::PathBuf);

    impl std::ops::Deref for TempDir {
        type Target = Path;
        fn deref(&self) -> &Path {
            &self.0
        }
    }

    // Deref alone does not satisfy a generic `AsRef<Path>` bound, which several
    // call sites here rely on.
    impl AsRef<Path> for TempDir {
        fn as_ref(&self) -> &Path {
            &self.0
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            // Best-effort: a test asserting on a half-removed tree should fail
            // on its own assertion, not on cleanup.
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    fn temp_dir(tag: &str) -> TempDir {
        let n = COUNTER.fetch_add(1, Ordering::Relaxed);
        let p = std::env::temp_dir().join(format!(
            "sk_mosaic_ffi_{}_{}_{}",
            tag,
            std::process::id(),
            n
        ));
        std::fs::create_dir_all(&p).unwrap();
        TempDir(p)
    }

    /// CD-matrix WCS for an axis-aligned tangent plane (no rotation), RA flipping
    /// left, CRPIX at the geometric centre.
    fn make_wcs(ra: f64, dec: f64, scale_arcsec: f64, w: u32, h: u32) -> SipWcs {
        let scale_deg = scale_arcsec / 3600.0;
        SipWcs::tan_only(
            ra,
            dec,
            w as f64 / 2.0 + 0.5,
            h as f64 / 2.0 + 0.5,
            -scale_deg,
            0.0,
            0.0,
            scale_deg,
        )
    }

    /// Write a synthetic single-channel F32 panel master (ramp field) to a FITS
    /// file with its WCS stamped, and return its path.
    fn write_panel(
        dir: &Path,
        tag: &str,
        wcs: &SipWcs,
        w: u32,
        h: u32,
        base: f32,
    ) -> std::path::PathBuf {
        let data: Vec<f32> = (0..(w * h)).map(|i| base + (i % 997) as f32).collect();
        let image = ImageData::from_f32(w, h, 1, &data);
        let mut header = FitsHeader::new();
        wcs.write_to_header(&mut header);
        let path = dir.join(format!("{tag}.fits"));
        write_fits(&path, &image, &header).expect("write synthetic panel");
        path
    }

    #[test]
    fn stitch_two_panels_round_trip() {
        // Two RA-overlapping panels at the same dec; same scale.
        let ra0: f64 = 120.0;
        let dec0: f64 = 10.0;
        let scale: f64 = 4.0;
        let (w, h) = (96u32, 96u32);
        let half_w_deg = (w as f64 / 2.0) * (scale / 3600.0) / dec0.to_radians().cos();
        let wcs_a = make_wcs(ra0, dec0, scale, w, h);
        let wcs_b = make_wcs(ra0 - half_w_deg, dec0, scale, w, h);
        let dir = temp_dir("stitch_two_panels_round_trip");
        let pa = write_panel(&dir, "a", &wcs_a, w, h, 100.0);
        let pb = write_panel(&dir, "b", &wcs_b, w, h, 100.0);

        let master_out = dir.join("master.fits");
        let coverage_out = dir.join("coverage.fits");
        let preview_out = dir.join("preview.png");

        let args = serde_json::json!({
            "panels": [ { "fitsPath": pa.to_string_lossy() }, { "fitsPath": pb.to_string_lossy() } ],
            "config": { "normalize": true, "blend": "feather", "resampler": "lanczos3" },
            "output": {
                "mosaicFitsPath": master_out.to_string_lossy(),
                "coverageFitsPath": coverage_out.to_string_lossy(),
                "previewPngPath": preview_out.to_string_lossy()
            }
        })
        .to_string();

        let resp = stitch_mosaic(args).expect("stitch should succeed");
        let result: StitchMosaicResult = serde_json::from_str(&resp).unwrap();

        assert!(master_out.exists(), "master FITS must be on disk");
        assert!(coverage_out.exists(), "coverage FITS must be on disk");
        assert!(preview_out.exists(), "preview PNG must be on disk");
        assert!(result.out_width > w, "union wider than a single panel");
        assert!(result.overlap_pairs >= 1, "panels overlap");

        // The written master must carry the output canvas WCS.
        let (master_img, master_hdr) = read_frame(&master_out).unwrap();
        assert_eq!(master_img.pixel_type, PixelType::F32);
        assert!(master_hdr.get_float("CRVAL1").is_some(), "master has WCS");
        assert_eq!(
            master_hdr.get_int("NPANELS"),
            Some(2),
            "panel count stamped"
        );
    }

    /// A star near a panel's edge lands on the mosaic where the panel's SIP
    /// solution puts it on the sky, not where its linear part alone would.
    #[test]
    fn a_panel_is_placed_by_its_sip_solution() {
        place_a_star_by_the_sip_solution("a_panel_is_placed_by_its_sip_solution", false);
    }

    /// The caller's linear copy of a panel's WCS (the database's eight CD
    /// numbers) does not replace the SIP solution the panel's header holds.
    #[test]
    fn a_linear_wcs_copy_does_not_replace_the_headers_sip_solution() {
        place_a_star_by_the_sip_solution("a_linear_wcs_copy_does_not_replace", true);
    }

    fn place_a_star_by_the_sip_solution(name: &str, send_linear_copy: bool) {
        let (w, h) = (64u32, 64u32);
        let wcs = make_wcs(120.0, 10.0, 4.0, w, h);
        let mut header = FitsHeader::new();
        wcs.write_to_header(&mut header);
        header.set_int("A_ORDER", 2);
        header.set_float("A_2_0", 3e-3);
        header.set_int("B_ORDER", 2);
        header.set_float("B_0_2", 3e-3);
        let (star_x, star_y) = (3usize, 32usize);
        let mut data = vec![100.0f32; (w * h) as usize];
        data[star_y * w as usize + star_x] = 10_000.0;
        let dir = temp_dir(name);
        let panel = dir.join("panel.fits");
        write_fits(&panel, &ImageData::from_f32(w, h, 1, &data), &header).unwrap();
        let master_out = dir.join("master.fits");
        let mut entry = serde_json::json!({ "fitsPath": panel.to_string_lossy() });
        if send_linear_copy {
            entry["wcs"] = serde_json::json!({
                "crval1": wcs.crval1, "crval2": wcs.crval2,
                "crpix1": wcs.crpix1, "crpix2": wcs.crpix2,
                "cd1_1": wcs.cd1_1, "cd1_2": wcs.cd1_2,
                "cd2_1": wcs.cd2_1, "cd2_2": wcs.cd2_2
            });
        }
        let args = serde_json::json!({
            "panels": [ entry ],
            "config": { "normalize": false, "resampler": "bilinear" },
            "output": { "mosaicFitsPath": master_out.to_string_lossy() }
        })
        .to_string();
        stitch_mosaic(args).expect("stitch");

        let (master, master_header) = read_frame(&master_out).unwrap();
        let canvas = SipWcs::from_header(&master_header).unwrap();
        let solve = SipWcs::from_header(&header).unwrap();
        let (ra, dec) = solve.pixel_to_world(star_x as f64, star_y as f64);
        let (want_x, want_y) = canvas.world_to_pixel(ra, dec).unwrap();
        let samples = master.samples_f64();
        let brightest = (0..samples.len())
            .max_by(|&a, &b| samples[a].total_cmp(&samples[b]))
            .unwrap();
        let (got_x, got_y) = (
            (brightest % master.width as usize) as f64,
            (brightest / master.width as usize) as f64,
        );
        assert!(
            (got_x - want_x).abs() <= 1.0 && (got_y - want_y).abs() <= 1.0,
            "star at ({got_x}, {got_y}), the solve puts it at ({want_x:.1}, {want_y:.1})"
        );
    }

    #[test]
    fn missing_wcs_errors() {
        // A panel FITS with no WCS keywords at all.
        let data = vec![1.0f32; 64 * 64];
        let image = ImageData::from_f32(64, 64, 1, &data);
        let header = FitsHeader::new();
        let dir = temp_dir("missing_wcs_errors");
        let path = dir.join("nowcs.fits");
        write_fits(&path, &image, &header).unwrap();

        let master_out = dir.join("master_nowcs.fits");
        let args = serde_json::json!({
            "panels": [ { "fitsPath": path.to_string_lossy() } ],
            "output": { "mosaicFitsPath": master_out.to_string_lossy() }
        })
        .to_string();
        let err = stitch_mosaic(args).unwrap_err();
        assert!(err.contains("no usable WCS"), "got: {err}");
    }

    #[test]
    fn explicit_wcs_places_a_panel_whose_header_has_none() {
        let right = make_wcs(250.0, -40.0, 3.0, 80, 80);
        let data = vec![500.0f32; 80 * 80];
        let image = ImageData::from_f32(80, 80, 1, &data);
        let dir = temp_dir("explicit_wcs_places_a_panel_whose_header_has_none");
        let path = dir.join("no_header_wcs.fits");
        write_fits(&path, &image, &FitsHeader::new()).unwrap();

        let master_out = dir.join("master_explicit.fits");
        let args = serde_json::json!({
            "panels": [ {
                "fitsPath": path.to_string_lossy(),
                "wcs": {
                    "crval1": right.crval1, "crval2": right.crval2,
                    "crpix1": right.crpix1, "crpix2": right.crpix2,
                    "cd1_1": right.cd1_1, "cd1_2": right.cd1_2,
                    "cd2_1": right.cd2_1, "cd2_2": right.cd2_2
                }
            } ],
            "output": { "mosaicFitsPath": master_out.to_string_lossy() }
        })
        .to_string();
        let resp = stitch_mosaic(args).expect("explicit-WCS stitch succeeds");
        let _: StitchMosaicResult = serde_json::from_str(&resp).unwrap();
        let (_img, hdr) = read_frame(&master_out).unwrap();
        let out_ra = hdr.get_float("CRVAL1").unwrap();
        assert!(
            (out_ra - 250.0).abs() < 1.0,
            "out RA {out_ra} should be ~250"
        );
    }

    #[test]
    fn empty_panels_errors() {
        let args = serde_json::json!({
            "panels": [],
            "output": { "mosaicFitsPath": "/tmp/never.fits" }
        })
        .to_string();
        let err = stitch_mosaic(args).unwrap_err();
        assert!(err.contains("no panels"), "got: {err}");
    }

    #[test]
    fn cdelt_fallback_wcs_parses() {
        // A header with only CRVAL + CDELT (no CD matrix) must still yield a
        // usable WCS via the synthesis path.
        let mut header = FitsHeader::new();
        header.set_float("CRVAL1", 30.0);
        header.set_float("CRVAL2", 45.0);
        header.set_float("CRPIX1", 50.0);
        header.set_float("CRPIX2", 50.0);
        header.set_float("CDELT1", -0.001);
        header.set_float("CDELT2", 0.001);
        let wcs = wcs_from_header(&header).expect("CDELT fallback yields WCS");
        assert!((wcs.cd1_1 - (-0.001)).abs() < 1e-12);
        assert!((wcs.cd2_2 - 0.001).abs() < 1e-12);
        assert_eq!(wcs.crval1, 30.0);
    }
}

#[cfg(test)]
mod reply_fixture_tests {
    use super::*;
    use crate::reply_fixtures::check_or_write;

    #[test]
    fn stitch_mosaic_reply_fixture() {
        check_or_write(
            "stitch_mosaic",
            &StitchMosaicResult {
                output_path: "/out/M31_mosaic.fits".to_string(),
                coverage_path: Some("/out/M31_mosaic_coverage.fits".to_string()),
                preview_png_path: Some("/out/M31_mosaic.png".to_string()),
                out_width: 11800,
                out_height: 7600,
                overlap_pairs: 3,
                mean_panel_gain: 1.07,
            },
        );
    }
}

/// The request keys this module reads (see [`skotiq_wire_fixtures::pin_args`]).
#[cfg(test)]
mod args_fixture_tests {
    #[test]
    fn args_fixture() {
        skotiq_wire_fixtures::pin_args::<super::StitchMosaicArgs>("stitch_mosaic");
    }
}
