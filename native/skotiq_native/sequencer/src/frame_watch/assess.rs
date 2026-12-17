//! Measuring a saved light frame: read it back, take its sky background and
//! plate solve it.

use super::classify::SolveOutcome;
use crate::device_ops::{ImageData, SharedDeviceOps};

/// What a saved frame measured.
#[derive(Debug, Clone, PartialEq)]
pub struct MeasuredFrame {
    pub width: u32,
    pub height: u32,
    pub background_adu: Option<f64>,
    pub solve: SolveOutcome,
    /// The frame's shorter side on the sky, from the solved pixel scale.
    pub field_short_side_arcmin: Option<f64>,
}

/// Samples the background median is taken from: enough for a stable median,
/// few enough that a 16-megapixel frame costs a few milliseconds.
const BACKGROUND_SAMPLES: usize = 200_000;

/// How a saved frame is plate solved.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum FrameSolve {
    /// Near its target (degrees), widening as the solver does.
    Near { ra_deg: f64, dec_deg: f64 },
    /// It has no target to solve near.
    Blind,
    /// Not solved: the mount reported pointing beyond
    /// [`FRAME_SOLVE_REACH_DEG`] from the target, so the frame is not on it.
    Skip,
}

/// The widest search a solve near a position makes before it solves blind
/// (the bridge solver's wide rung). A frame the mount pointed farther than
/// this from its target cannot be found near it.
pub const FRAME_SOLVE_REACH_DEG: f64 = 30.0;

impl FrameSolve {
    /// How to solve a frame of the target at `target` (degrees) that the
    /// mount reported pointed at `mount` (degrees), each when known. A blind
    /// solve is only the backup: without a target the frame is solved near
    /// where the mount points, and blind only when neither is known (or the
    /// hinted rungs fail, which the solver's ladder handles).
    pub fn for_frame(target: Option<(f64, f64)>, mount: Option<(f64, f64)>) -> Self {
        let Some((ra_deg, dec_deg)) = target else {
            return match mount {
                Some((ra_deg, dec_deg)) => Self::Near { ra_deg, dec_deg },
                None => Self::Blind,
            };
        };
        let far = mount.is_some_and(|(mount_ra, mount_dec)| {
            skotiq_astro_math::angular_separation(mount_ra, mount_dec, ra_deg, dec_deg)
                > FRAME_SOLVE_REACH_DEG
        });
        if far {
            Self::Skip
        } else {
            Self::Near { ra_deg, dec_deg }
        }
    }
}

/// Read `path` back and measure it, solving it as `solve` says; a solve that
/// errors or finds nothing is [`SolveOutcome::Failed`].
pub async fn measure_saved_frame(
    device_ops: &SharedDeviceOps,
    path: &str,
    solve: FrameSolve,
) -> Result<MeasuredFrame, String> {
    let owned = path.to_string();
    let image = tokio::task::spawn_blocking(move || load_frame(&owned))
        .await
        .map_err(|e| format!("reading the frame back failed: {e}"))??;
    let background_adu = sky_background(&image.data);
    let (hint_ra_deg, hint_dec_deg) = match solve {
        FrameSolve::Near { ra_deg, dec_deg } => (Some(ra_deg), Some(dec_deg)),
        FrameSolve::Blind => (None, None),
        FrameSolve::Skip => {
            return Ok(MeasuredFrame {
                width: image.width,
                height: image.height,
                background_adu,
                solve: SolveOutcome::NotAttempted,
                field_short_side_arcmin: None,
            })
        }
    };
    let solve = match device_ops
        .plate_solve(&image, hint_ra_deg, hint_dec_deg, None)
        .await
    {
        Ok(result)
            if result.success && result.pixel_scale.is_finite() && result.pixel_scale > 0.0 =>
        {
            if let Some(wcs) = result.wcs.clone() {
                write_solved_wcs(path, wcs).await;
            }
            SolveOutcome::Solved {
                ra_deg: result.ra_degrees,
                dec_deg: result.dec_degrees,
                pixel_scale_arcsec: result.pixel_scale,
                rotation_deg: result.rotation,
            }
        }
        Ok(_) => SolveOutcome::Failed,
        Err(crate::device_ops::DeviceError::NO_PLATE_SOLVER) => SolveOutcome::NotAttempted,
        Err(e) => {
            tracing::info!("[FRAME_WATCH] Plate solve of {} failed: {}", path, e);
            SolveOutcome::Failed
        }
    };
    let field_short_side_arcmin = match solve {
        SolveOutcome::Solved {
            pixel_scale_arcsec, ..
        } => Some(f64::from(image.width.min(image.height)) * pixel_scale_arcsec / 60.0),
        _ => None,
    };
    Ok(MeasuredFrame {
        width: image.width,
        height: image.height,
        background_adu,
        solve,
        field_short_side_arcmin,
    })
}

/// Record the solve in the frame itself, so a stacker or PixInsight can use
/// the frame without solving it again. A frame that cannot be rewritten keeps
/// its header; the solve still counts.
async fn write_solved_wcs(path: &str, wcs: skotiq_imaging::SipWcs) {
    let owned = std::path::PathBuf::from(path);
    let outcome =
        tokio::task::spawn_blocking(move || skotiq_imaging::write_wcs_into_frame(&owned, &wcs))
            .await;
    match outcome {
        Ok(Ok(())) => tracing::debug!("[FRAME_WATCH] Wrote the solved WCS into {}", path),
        Ok(Err(e)) => tracing::warn!(
            "[FRAME_WATCH] Could not write the solved WCS into {}: {}",
            path,
            e
        ),
        Err(e) => tracing::warn!(
            "[FRAME_WATCH] Writing the solved WCS into {} stopped: {}",
            path,
            e
        ),
    }
}

fn load_frame(path: &str) -> Result<ImageData, String> {
    let (image, header) = skotiq_imaging::read_frame(std::path::Path::new(path))
        .map_err(|e| format!("could not read {path}: {e}"))?;
    let data = image
        .as_u16()
        .ok_or_else(|| format!("{path} is not a 16-bit frame"))?;
    Ok(ImageData {
        width: image.width,
        height: image.height,
        data,
        bits_per_pixel: 16,
        metadata: skotiq_device::ImageMetadata {
            exposure_time: skotiq_imaging::acquisition(&header)
                .exposure_s
                .unwrap_or(0.0),
            ..Default::default()
        },
        ..Default::default()
    })
}

/// Median of an even sample of the pixels: the sky level, since stars cover a
/// tiny fraction of a deep-sky frame.
pub fn sky_background(data: &[u16]) -> Option<f64> {
    if data.is_empty() {
        return None;
    }
    let step = (data.len() / BACKGROUND_SAMPLES).max(1);
    let mut sample: Vec<u16> = data.iter().step_by(step).copied().collect();
    let mid = sample.len() / 2;
    let (_, median, _) = sample.select_nth_unstable(mid);
    Some(f64::from(*median))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A blind solve is only the backup: a frame with no target is solved
    /// near where the mount points, and blind only when nothing is known.
    #[test]
    fn a_frame_is_solved_near_the_best_known_position_before_blind() {
        let m42 = (83.7144, -5.4759);
        assert_eq!(
            FrameSolve::for_frame(Some(m42), Some(m42)),
            FrameSolve::Near {
                ra_deg: m42.0,
                dec_deg: m42.1
            }
        );
        assert_eq!(
            FrameSolve::for_frame(None, Some(m42)),
            FrameSolve::Near {
                ra_deg: m42.0,
                dec_deg: m42.1
            },
            "no target: near the mount's position"
        );
        assert_eq!(FrameSolve::for_frame(None, None), FrameSolve::Blind);
    }

    #[test]
    fn the_background_is_the_sky_level_not_the_stars() {
        let mut data = vec![1000u16; 1_000_000];
        for px in data.iter_mut().step_by(50) {
            *px = 60_000;
        }
        assert_eq!(sky_background(&data), Some(1000.0));
        assert_eq!(sky_background(&[]), None);
    }

    #[test]
    fn a_frame_stating_its_exposure_as_exposure_reads_it() {
        let dir = std::env::temp_dir().join(format!("sk-assess-exposure-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("light.fits");
        let mut header = skotiq_imaging::FitsHeader::new();
        header.set_float("EXPOSURE", 90.0);
        skotiq_imaging::write_fits(
            &path,
            &skotiq_imaging::ImageData::from_u16(2, 2, 1, &[1, 2, 3, 4]),
            &header,
        )
        .unwrap();
        let frame = load_frame(path.to_str().unwrap()).unwrap();
        std::fs::remove_dir_all(&dir).unwrap();
        assert_eq!(frame.metadata.exposure_time, 90.0);
    }

    struct NoSolverOps {
        inner: crate::device_ops::NullDeviceOps,
    }

    #[async_trait::async_trait]
    impl crate::device_ops::PlateSolveOps for NoSolverOps {
        fn solver_installed(&self) -> bool {
            false
        }

        fn astap_catalog_found(&self) -> bool {
            false
        }

        async fn plate_solve(
            &self,
            _: &ImageData,
            _: Option<f64>,
            _: Option<f64>,
            _: Option<f64>,
        ) -> crate::device_ops::DeviceResult<crate::device_ops::PlateSolveResult> {
            Err(crate::device_ops::DeviceError::NO_PLATE_SOLVER)
        }
    }

    crate::forward_device_ops!(NoSolverOps => inner: MountOps, CameraOps, FocuserOps, FilterWheelOps, RotatorOps, GuiderOps, DomeOps, CoverCalibratorOps, SafetyOps, FrameStoreOps, OperatorNotifyOps, ConnectionOps, SiteOps);

    /// With no solver installed a frame is measured but not solved: that is
    /// no solve attempted, not a failed one.
    #[tokio::test]
    async fn a_frame_with_no_solver_installed_is_not_a_failed_solve() {
        let dir = std::env::temp_dir().join(format!("frame-watch-nosolver-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("frame.fits");
        let image = skotiq_imaging::ImageData::from_u16(40, 30, 1, &vec![900u16; 40 * 30]);
        skotiq_imaging::write_fits(&path, &image, &skotiq_imaging::FitsHeader::new()).unwrap();

        let ops: SharedDeviceOps = std::sync::Arc::new(NoSolverOps {
            inner: crate::device_ops::NullDeviceOps,
        });
        let measured = measure_saved_frame(
            &ops,
            path.to_str().unwrap(),
            FrameSolve::Near {
                ra_deg: 35.6,
                dec_deg: 42.3,
            },
        )
        .await
        .unwrap();
        assert_eq!(measured.solve, SolveOutcome::NotAttempted);
        assert_eq!(measured.background_adu, Some(900.0));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[tokio::test]
    async fn a_saved_frame_is_read_back_measured_and_solved() {
        let dir = std::env::temp_dir().join(format!("frame-watch-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("frame.fits");
        let image = skotiq_imaging::ImageData::from_u16(400, 300, 1, &vec![1200u16; 400 * 300]);
        let mut header = skotiq_imaging::FitsHeader::new();
        header.set_float("EXPTIME", 120.0);
        skotiq_imaging::write_fits(&path, &image, &header).unwrap();

        let ops: SharedDeviceOps = std::sync::Arc::new(crate::device_ops::NullDeviceOps);
        let measured = measure_saved_frame(
            &ops,
            path.to_str().unwrap(),
            FrameSolve::Near {
                ra_deg: 35.6,
                dec_deg: 42.3,
            },
        )
        .await
        .unwrap();
        assert_eq!((measured.width, measured.height), (400, 300));
        assert_eq!(measured.background_adu, Some(1200.0));
        let _ = std::fs::remove_dir_all(&dir);
    }
}
