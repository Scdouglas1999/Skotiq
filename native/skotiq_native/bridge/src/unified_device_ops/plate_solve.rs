use super::UnifiedDeviceOps;
use crate::device_manager::get_device_manager;
use crate::solver::SolveHints;
use async_trait::async_trait;
use skotiq_sequencer::{DeviceResult, FrameSolve, ImageData, PlateSolveOps, PlateSolveResult};
use std::sync::atomic::{AtomicBool, Ordering};

#[async_trait]
impl PlateSolveOps for UnifiedDeviceOps {
    fn solver_installed(&self) -> bool {
        skotiq_platesolve::is_solver_available()
    }

    fn astap_catalog_found(&self) -> bool {
        skotiq_platesolve::detect_astap_catalog(None, None).is_some()
    }

    async fn plate_solve(
        &self,
        image_data: &ImageData,
        hint_ra: Option<f64>,
        hint_dec: Option<f64>,
        hint_scale: Option<f64>,
    ) -> DeviceResult<PlateSolveResult> {
        if !solver_installed() {
            return Err(skotiq_sequencer::DeviceError::NO_PLATE_SOLVER);
        }
        tracing::info!("Plate solving image");

        let temp_file =
            crate::util::temp_fits::create_unique_temp_fits_path("skotiq_platesolve_temp");
        let temp_path = temp_file.to_string_lossy().to_string();

        // The optics, so the solver is told the field scale instead of hunting
        // for it. With no focal length or pixel pitch ASTAP sweeps the field of
        // view down from ~9.5°, and on a small field whether that sweep lands
        // is chance.
        //
        // Gathered by the shared helper so this is the same header every other
        // production solve path writes.
        let scale = crate::solver::gather_solve_hints().await;
        scale.log_scale("Plate solve");
        let binning = scale.hints.binning;
        // The header is written for ASTAP to read; the same number also goes
        // out as an explicit `-fov` argument, because a header card is a hope
        // and an argument is an instruction. `hint_scale` from the caller wins
        // when it is a real measurement.
        let scale_hint = hint_scale
            .filter(|s| s.is_finite() && *s > 0.0)
            .or_else(|| scale.arcsec_per_px());

        let header = crate::frame_header::FrameHeader {
            ra: hint_ra.map(|r| r / 15.0),
            dec: hint_dec,
            ..scale.hints.solve_frame_header(image_data)
        };

        crate::frame_header::write_capture_frame(
            temp_path.clone(),
            image_data.width,
            image_data.height,
            image_data.data.clone(),
            header,
        )
        .await
        .map_err(|e| format!("Failed to save temp FITS for plate solve: {}", e))?;

        let mount_id = get_device_manager()
            .rig_device(crate::roles::RigRole::SolveDiagnosticsMount, None)
            .await;
        let mount_before_solve = if let Some(id) = mount_id.as_ref() {
            match tokio::time::timeout(
                std::time::Duration::from_secs(2),
                get_device_manager().mount_get_status(id),
            )
            .await
            {
                Ok(Ok(status)) => serde_json::json!(status),
                other => serde_json::json!({"unavailable": format!("{other:?}")}),
            }
        } else {
            serde_json::Value::Null
        };
        let solve_started_at = chrono::Utc::now();

        // Use the near solve if we have a position, otherwise blind — and
        // either way send the field scale.
        //
        // The 5.0° search radius is the Skotiq default for a near solve
        // and matches the plate-solve UI slider default. It is a literal, not
        // `hint_scale`: degrees of search radius and arcsec/pixel of sampling
        // are not interchangeable, and feeding either a field scale or a solve
        // timeout through this slot silently sets an absurd radius.
        const SEARCH_RADIUS_DEG: f64 = 5.0;
        let position =
            hint_ra
                .zip(hint_dec)
                .map(|(ra_degrees, dec_degrees)| crate::solver::SolvePosition {
                    ra_degrees,
                    dec_degrees,
                    search_radius_deg: SEARCH_RADIUS_DEG,
                });
        let result = crate::solver::solve(
            &temp_path,
            crate::solver::SolveRequest {
                position,
                frame_scale: hint_scale,
                scale: &scale,
                timeout_secs: None,
                downsample: None,
            },
        )
        .await;

        let failure = match &result {
            Ok(solved) if solved.success => None,
            Ok(solved) => Some(solved.error.clone().unwrap_or_else(|| "No solution".into())),
            Err(error) => Some(error.to_string()),
        };
        if let Some(error) = failure {
            super::solve_diagnostics::retain_failed_solve(
                temp_file.clone(),
                serde_json::json!({
                "solve_started_at": solve_started_at.to_rfc3339(),
                "capture_timestamp_unix_seconds": image_data.metadata.timestamp.timestamp(),
                "exposure_secs": image_data.metadata.exposure_time,
                "width": image_data.width, "height": image_data.height,
                "gain": image_data.metadata.gain, "offset": image_data.metadata.offset,
                "temperature_c": image_data.metadata.temperature,
                "binning": binning, "hint_ra_degrees": hint_ra,
                "hint_dec_degrees": hint_dec, "hint_scale_arcsec_per_px": scale_hint,
                "search_radius_degrees": SEARCH_RADIUS_DEG,
                "mount_id": mount_id, "mount_sample_before_solve": mount_before_solve,
                "solver_path": skotiq_platesolve::get_solver_path().map(|p| p.display().to_string()),
                "error": error,
                }),
            )
            .await;
        }
        let _ = std::fs::remove_file(&temp_path);

        let (solved_width, solved_height) = (image_data.width, image_data.height);
        result
            .map(|r| PlateSolveResult {
                ra_degrees: r.ra,
                dec_degrees: r.dec,
                pixel_scale: r.pixel_scale,
                rotation: r.rotation,
                up_position_angle_deg: skotiq_sequencer::up_position_angle_deg(
                    r.cd1_2, r.cd2_2, r.rotation,
                ),
                success: r.success,
                wcs: skotiq_imaging::SipWcs::from_plate_solve(&r, solved_width, solved_height),
            })
            .map_err(|e| format!("Plate solve failed: {}", e).into())
    }

    async fn plate_solve_frame(&self, request: FrameSolve<'_>) -> DeviceResult<PlateSolveResult> {
        let FrameSolve {
            what,
            image,
            camera_id,
            binning,
            position,
            downsample,
            timeout_secs,
        } = request;
        // The scale of the camera this frame came from (not the profile's
        // imaging camera, which a polar alignment is often not using), at the
        // binning the frame was taken at.
        let mut scale = crate::solver::gather_solve_hints_for_camera(Some(camera_id)).await;
        if binning > 0 {
            scale.hints.binning = (binning, binning);
        }
        scale.log_scale("Polar alignment solve");

        let temp_path = crate::util::temp_fits::create_unique_temp_fits_path("polar_align_solve");
        let temp_path_str = temp_path.to_string_lossy().to_string();
        if let Err(e) = write_solve_frame(image.clone(), &temp_path_str, &scale.hints).await {
            return Err(format!("Failed to write temp FITS: {}", e).into());
        }
        let position = position.map(|cone| crate::solver::SolvePosition {
            ra_degrees: cone.ra_degrees,
            dec_degrees: cone.dec_degrees,
            search_radius_deg: cone.radius_deg,
        });
        let result = solve_frame(
            what,
            &temp_path_str,
            position,
            &scale,
            downsample,
            timeout_secs,
        )
        .await;
        let _ = std::fs::remove_file(&temp_path);
        let solved = result?;
        Ok(PlateSolveResult {
            ra_degrees: solved.ra,
            dec_degrees: solved.dec,
            pixel_scale: solved.pixel_scale,
            rotation: solved.rotation,
            up_position_angle_deg: skotiq_sequencer::up_position_angle_deg(
                solved.cd1_2,
                solved.cd2_2,
                solved.rotation,
            ),
            success: true,
            wcs: skotiq_imaging::SipWcs::from_plate_solve(&solved, image.width, image.height),
        })
    }
}

/// Write the frame a solve reads: the camera's own samples, through the
/// writer a saved capture takes, with the field scale in the header. A
/// stretched 8-bit preview loses the faint stars the stretch crushes into the
/// background. No position is stamped into the header: the position hint goes
/// to ASTAP as `-ra`/`-spd` with its search radius rather than as a header
/// card a solver may read as gospel.
pub(crate) async fn write_solve_frame(
    frame: ImageData,
    path: &str,
    hints: &SolveHints,
) -> Result<(), crate::error::SkotiqError> {
    let header = hints.solve_frame_header(&frame);
    crate::frame_header::write_capture_frame(
        path.to_string(),
        frame.width,
        frame.height,
        frame.data,
        header,
    )
    .await
}

/// Solve one written frame: hinted at `position` first, blind as the
/// fallback, both inside `timeout_secs` (the escalation and the budget are
/// [`crate::solver`]'s). `what` names the frame for the operator.
async fn solve_frame(
    what: &str,
    file_path: &str,
    hint: Option<crate::solver::SolvePosition>,
    scale: &crate::solver::SolveScale,
    downsample: u32,
    timeout_secs: f64,
) -> Result<skotiq_imaging::PlateSolveResult, String> {
    let budget = crate::solver::split_solve_budget(timeout_secs, hint.is_some());
    match hint {
        Some(hint) => tracing::info!(
            "Polar alignment {}: solving from the mount at RA {:.4}°, Dec {:.4}° \
             (search radius {:.0}°, -z {}, {:.0}s hinted then {:.0}s blind)",
            what,
            hint.ra_degrees,
            hint.dec_degrees,
            hint.search_radius_deg,
            downsample,
            budget.hinted_secs,
            budget.blind_secs
        ),
        None => tracing::info!(
            "Polar alignment {}: the mount cannot say where it is pointing; solving blind \
             (-z {}, {:.0}s)",
            what,
            downsample,
            budget.blind_secs
        ),
    }

    let result = crate::solver::solve(
        file_path,
        crate::solver::SolveRequest {
            position: hint,
            frame_scale: None,
            scale,
            timeout_secs: Some(timeout_secs.ceil().clamp(1.0, 3600.0) as u32),
            downsample: Some(downsample),
        },
    )
    .await;

    match result {
        Ok(result) if result.success => {
            tracing::info!(
                "Polar alignment {}: solved RA {:.4}°, Dec {:.4}° in {:.1}s",
                what,
                result.ra,
                result.dec,
                result.solve_time_secs
            );
            Ok(result)
        }
        // The ladder's message already names every rung it tried.
        Ok(result) => Err(format!(
            "Plate solve failed for {}: {}",
            what,
            result.error.as_deref().unwrap_or("no solution found")
        )),
        Err(e) => Err(format!("Plate solve failed for {}: {:?}", what, e)),
    }
}

/// Whether a plate solver program is installed. The first solve asked for
/// without one says so in the log; the next one after a solver is set up says
/// nothing until it is gone again.
fn solver_installed() -> bool {
    static TOLD_MISSING: AtomicBool = AtomicBool::new(false);
    let installed = skotiq_platesolve::is_solver_available();
    if first_report_of_missing_solver(installed, &TOLD_MISSING) {
        tracing::warn!("{}", skotiq_sequencer::DeviceError::NO_PLATE_SOLVER);
    }
    installed
}

/// True the first time `installed` is false since it was last true.
fn first_report_of_missing_solver(installed: bool, told_missing: &AtomicBool) -> bool {
    let told = told_missing.swap(!installed, Ordering::Relaxed);
    !installed && !told
}

#[cfg(test)]
mod missing_solver_tests {
    use super::first_report_of_missing_solver;
    use std::sync::atomic::AtomicBool;

    /// A missing solver is told once, not once per frame, and again only after
    /// a solver was set up and went missing once more.
    #[test]
    fn a_missing_solver_is_told_once_per_absence() {
        let told = AtomicBool::new(false);
        let reports: Vec<bool> = [false, false, false, true, false, false]
            .into_iter()
            .map(|installed| first_report_of_missing_solver(installed, &told))
            .collect();
        assert_eq!(reports, [true, false, false, false, true, false]);
    }
}

#[cfg(test)]
mod solve_frame_tests {
    fn raw_frame(width: u32, height: u32, data: Vec<u16>) -> skotiq_device::ImageData {
        skotiq_device::ImageData {
            width,
            height,
            data,
            bits_per_pixel: 16,
            metadata: skotiq_device::ImageMetadata {
                exposure_time: 2.0,
                gain: Some(139),
                offset: Some(21),
                timestamp: chrono::Utc::now(),
                ..Default::default()
            },
            ..Default::default()
        }
    }

    /// The solver reads the frame the camera delivered, sample for sample, not
    /// the stretched 8-bit preview the screen draws: a star 40 ADU above a 1000
    /// ADU sky and the difference between two bright stars both survive.
    #[tokio::test]
    async fn the_solve_frame_is_the_cameras_own_samples() {
        use crate::solver::SolveHints;

        let (width, height) = (16u32, 8u32);
        let mut data = vec![1000u16; (width * height) as usize];
        data[3 * width as usize + 4] = 1040;
        data[5 * width as usize + 10] = 52_000;
        data[5 * width as usize + 11] = 61_000;

        let path = crate::util::temp_fits::create_unique_temp_fits_path("polar_raw_solve_test");
        let path_str = path.to_string_lossy().to_string();
        super::write_solve_frame(
            raw_frame(width, height, data.clone()),
            &path_str,
            &SolveHints::default(),
        )
        .await
        .expect("solve frame write");

        let (image, header) = skotiq_imaging::read_frame(&path).expect("read back the solve frame");
        let _ = std::fs::remove_file(&path);
        assert_eq!((image.width, image.height), (width, height));
        assert_eq!(image.as_u16(), Some(data));
        assert_eq!(header.get_float("EXPTIME"), Some(2.0));
        assert_eq!(header.get_int("GAIN"), Some(139));
    }

    /// The frame polar alignment hands the solver must carry the field scale the
    /// operator already configured. Without `FOCALLEN` and the
    /// binned pixel pitch, ASTAP has no scale to work from and sweeps its
    /// field-of-view ladder — the slow path that fails on fields it would
    /// otherwise solve, three times per alignment run.
    #[tokio::test]
    async fn the_solve_frame_carries_the_field_scale_hints() {
        use crate::solver::SolveHints;

        let path = crate::util::temp_fits::create_unique_temp_fits_path("polar_hint_test");
        let path_str = path.to_string_lossy().to_string();
        // A 416 mm scope and a 3.76 um sensor binned 2x2 — the operator's own
        // profile entry and what the camera reports.
        let hints = SolveHints {
            focal_length_mm: Some(416.0),
            pixel_size_um: Some((3.76, 3.76)),
            binning: (2, 2),
        };
        super::write_solve_frame(raw_frame(8, 6, vec![500; 48]), &path_str, &hints)
            .await
            .expect("solve frame write");

        let (_data, header) = skotiq_imaging::read_frame(&path).expect("read back the solve frame");
        let _ = std::fs::remove_file(&path);
        assert_eq!(header.get_float("FOCALLEN"), Some(416.0));
        let xpixsz = header.get_float("XPIXSZ").expect("XPIXSZ card");
        let ypixsz = header.get_float("YPIXSZ").expect("YPIXSZ card");
        assert!(
            (xpixsz - 7.52).abs() < 1e-6 && (ypixsz - 7.52).abs() < 1e-6,
            "a 3.76 um sensor binned 2x2 has 7.52 um effective pixels, got {xpixsz} x {ypixsz}"
        );
    }

    /// A rig that reports neither optic nor pitch contributes no card, and the
    /// solver behaves exactly as it did before — no invented numbers.
    #[tokio::test]
    async fn the_solve_frame_omits_scale_cards_when_nothing_is_known() {
        use crate::solver::SolveHints;

        let path = crate::util::temp_fits::create_unique_temp_fits_path("polar_hint_absent_test");
        let path_str = path.to_string_lossy().to_string();
        super::write_solve_frame(
            raw_frame(4, 4, vec![0; 16]),
            &path_str,
            &SolveHints::default(),
        )
        .await
        .expect("solve frame write");

        let (_data, header) = skotiq_imaging::read_frame(&path).expect("read back the solve frame");
        let _ = std::fs::remove_file(&path);
        assert_eq!(header.get_float("FOCALLEN"), None);
        assert_eq!(header.get_float("XPIXSZ"), None);
    }
}
