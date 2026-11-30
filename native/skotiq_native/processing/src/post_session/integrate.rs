use super::{
    emit_integration_progress, FRACTION_CALIBRATE, FRACTION_DONE, FRACTION_INTEGRATE,
    FRACTION_INTEGRATE_DONE, FRACTION_NORMALIZE, FRACTION_REGISTER, FRACTION_WEIGHT,
    FRACTION_WRITE,
};
use crate::output::{ensure_parent_dir, write_preview_png};
use crate::post_session::args::{IntegrateSessionArgs, IntegrateSessionResult, PerFrameRecord};
use crate::post_session::calibration_report::build_calibration_report;
use crate::post_session::cancel::{check_stage, RUNS};
use crate::post_session::helpers::{
    build_integration_config, build_master_header, build_normalization_config,
    build_registration_config, build_weight_formula, choose_reference, collect_master_provenance,
    exposures_per_light, header_string, named_reference, reference_score, ReferenceCandidate,
};
use crate::post_session::light_calibration::{CalibratedLight, LightCalibration};
use crate::post_session::master_cards::fits_header_of;
use crate::post_session::multi_night::{
    channel_dispersions, integrate_spool, place, read_calibrated, spool_dir_for, Grid, Mosaic,
    NormalizationReference, OnGrid, Weighting, DEFAULT_MEMORY_BUDGET,
};
use crate::post_session::spool::FrameSpool;
use crate::post_session::telemetry::{
    elapsed_ms, emit_pass_telemetry, file_name, master_noise, report_normalized, PassKind,
    RunningPreview,
};
use skotiq_imaging::frame_weighting::{
    weight_frames, CullPolicy, FrameQuality, FrameQualityConfig,
};
use skotiq_imaging::registration::{ReferenceStars, TransformModel};
use skotiq_imaging::ProductCards;
use skotiq_imaging::{write_fits, FitsHeader, ImageData, PixelType};
use std::path::Path;

/// What the measuring pass keeps of a light: everything but its pixels, which
/// are read again when it is placed on the grid.
struct MeasuredLight {
    path: String,
    exposure_sec: f64,
    /// The sub's own FITS keywords, from which the master inherits
    /// FILTER/OBJECT/INSTRUME/DATE-OBS.
    header: FitsHeader,
    /// The output pedestal in ADU: the calibration's, or the one an already
    /// calibrated sub states.
    pedestal: f32,
    /// Why the light could not be read or calibrated.
    refused: Option<String>,
}

/// One sub after registration, without its pixels (those are in the spool).
struct Registered {
    path: String,
    rms_residual_px: Option<f64>,
    exposure_sec: f64,
    /// Measured on the sub as placed on the grid.
    quality: Option<FrameQuality>,
    accepted: bool,
    reason: Option<String>,
    /// Source→reference transform (identity for the reference); `None` only
    /// when registration failed. Dart drizzles each sub's own pixels with it.
    transform: Option<TransformModel>,
    /// Each channel's dispersion before placement, when normalizing.
    dispersions: Vec<Option<f64>>,
}

/// The single night is one group of the master builder's stages, run in three
/// passes so that every sub is measured before the reference is chosen and
/// weighted as a batch before it is normalized: calibrate and measure, then
/// place on the reference's grid into the spool, then normalize in the spool,
/// then the banded integration.
pub(crate) fn run_integration(
    args: IntegrateSessionArgs,
) -> Result<IntegrateSessionResult, String> {
    run_integration_within(args, DEFAULT_MEMORY_BUDGET)
}

/// [`run_integration`] with `budget` bytes for the spooled subs and one band of
/// the integration; subs past it wait on disk beside the master.
pub(crate) fn run_integration_within(
    args: IntegrateSessionArgs,
    budget: usize,
) -> Result<IntegrateSessionResult, String> {
    if args.light_paths.is_empty() {
        return Err("no light frames supplied".to_string());
    }
    if args.output.master_fits_path.trim().is_empty() {
        return Err("output.masterFitsPath is required".to_string());
    }
    // One exposure per light, or none at all. Refused before the run claims a
    // cancellation id: a mismatched request is never a run.
    let exposures = exposures_per_light(&args.exposures_sec, args.light_paths.len())?;

    let cancel = RUNS.register(&args.run_id)?;
    check_stage(&cancel, "calibrating", None, None)?;
    let run_id = args.run_id.clone();

    let masters = LightCalibration::for_lights(&args.calibration)?;
    // A light that cannot be read or calibrated is left out with the reason,
    // as the multi-night build leaves it out.
    let calibrate = |path: &str, exposure: f64| -> Result<(CalibratedLight, FitsHeader), String> {
        read_calibrated(path, Some(exposure), &masters, Mosaic::Demosaic).map_err(
            |(stage, reason)| match stage {
                "calibration" => format!("calibration failed: {reason}"),
                _ => reason,
            },
        )
    };

    emit_pass_telemetry(
        &run_id,
        PassKind::RunStarted,
        serde_json::json!({
            "lane": args.telemetry.lane,
            "subs": args.light_paths.len(),
            "names": args.light_paths.iter().map(|p| file_name(p)).collect::<Vec<_>>(),
            "exposures": exposures,
            "calibration": {
                "dark": masters.has_dark(),
                "flat": masters.has_flat(),
                "bias": masters.has_bias(),
                "cosmetic": args.calibration.cosmetic_correction,
            },
        }),
    );

    let reg_cfg = build_registration_config(&args.settings.align)?;
    let q_cfg = FrameQualityConfig::default();
    let named = named_reference(&args.reference);
    let auto_reference = named.is_none();
    let total_lights = args.light_paths.len() as u32;
    emit_integration_progress(
        "calibrating",
        FRACTION_CALIBRATE,
        Some(0),
        Some(total_lights),
    );
    let mut measured: Vec<MeasuredLight> = Vec::with_capacity(args.light_paths.len());
    let mut candidates: Vec<ReferenceCandidate> = Vec::with_capacity(args.light_paths.len());
    let mut candidate_of: Vec<usize> = Vec::with_capacity(args.light_paths.len());
    let mut dark_scales: Vec<f64> = Vec::new();
    for (i, path) in args.light_paths.iter().enumerate() {
        check_stage(&cancel, "calibrating", Some(i as u32), Some(total_lights))?;
        match calibrate(path, exposures[i]) {
            Ok((calibrated, header)) => {
                let k = calibrated.dark_scale;
                if (k - 1.0).abs() > 1e-9 && !dark_scales.iter().any(|s| (s - k).abs() < 1e-9) {
                    dark_scales.push(k);
                }
                candidates.push(ReferenceCandidate {
                    path: path.clone(),
                    score: if auto_reference {
                        reference_score(&calibrated.sixteen_bit, &q_cfg)
                    } else {
                        f64::NEG_INFINITY
                    },
                });
                candidate_of.push(i);
                measured.push(MeasuredLight {
                    path: path.clone(),
                    exposure_sec: exposures[i],
                    header,
                    pedestal: calibrated.pedestal,
                    refused: None,
                });
            }
            Err(reason) => {
                tracing::warn!("'{path}' left out of the night: {reason}");
                measured.push(MeasuredLight {
                    path: path.clone(),
                    exposure_sec: exposures[i],
                    header: FitsHeader::new(),
                    pedestal: 0.0,
                    refused: Some(reason),
                });
            }
        }
        // Calibrate phase spans 0.0..0.20 across all lights.
        let done = (i + 1) as u32;
        let frac = if total_lights > 0 {
            FRACTION_REGISTER * (done as f32 / total_lights as f32)
        } else {
            FRACTION_REGISTER
        };
        emit_integration_progress("calibrating", frac, Some(done), Some(total_lights));
        emit_pass_telemetry(
            &run_id,
            PassKind::Calibrated,
            serde_json::json!({
                "index": done,
                "dateObs": header_string(&measured[i].header, "DATE-OBS"),
            }),
        );
    }

    // What the masters above actually are, measured against the night's first
    // light that was read: the first-sub anchor the Dart matcher selects on.
    let anchor = measured
        .iter()
        .find(|l| l.refused.is_none())
        .map_or(&args.light_paths[0], |l| &l.path);
    let calibration_report = build_calibration_report(anchor, &args.calibration);

    // Reference choice consults the star detector the registration uses.
    check_stage(&cancel, "reference", None, None)?;
    emit_pass_telemetry(&run_id, PassKind::ReferenceChoosing, serde_json::json!({}));
    let reference_started = std::time::Instant::now();
    if let Some((name, refused)) = named.and_then(|name| {
        measured
            .iter()
            .find(|l| l.path == name)
            .and_then(|l| l.refused.as_ref())
            .map(|refused| (name, refused))
    }) {
        return Err(format!("reference '{name}' {refused}"));
    }
    if candidates.is_empty() {
        return Err("no light frame could be read and calibrated".to_string());
    }
    let ref_index = candidate_of[choose_reference(
        &args.reference,
        &candidates,
        |c| {
            let light = &measured[candidate_of[c]];
            calibrate(&light.path, light.exposure_sec).map(|(c, _)| c.sixteen_bit)
        },
        &reg_cfg,
    )?];
    let reference = calibrate(&measured[ref_index].path, measured[ref_index].exposure_sec)?
        .0
        .sixteen_bit;
    let reference_stars = ReferenceStars::detect(&reference, &reg_cfg)
        .map_err(|e| format!("reference '{}': {e}", measured[ref_index].path))?;
    let width = reference.width;
    let height = reference.height;
    let channels = reference.channels;
    let chan = channels as usize;
    let mut preview = RunningPreview::new(&args.telemetry, width as usize, height as usize);
    emit_pass_telemetry(
        &run_id,
        PassKind::ReferenceChosen,
        serde_json::json!({
            "index": ref_index + 1,
            "ms": elapsed_ms(reference_started),
            "path": preview.write_reference(&reference),
        }),
    );
    drop(reference);

    // One `registered` report per sub, from the record just pushed.
    let emit_registered = |run_id: &str,
                           i: usize,
                           r: Option<&Registered>,
                           matched: Option<usize>,
                           inliers: Option<usize>,
                           started: std::time::Instant| {
        let Some(r) = r else { return };
        let q = r.quality;
        emit_pass_telemetry(
            run_id,
            PassKind::Registered,
            serde_json::json!({
                "index": i + 1,
                "name": file_name(&r.path),
                "reference": i == ref_index,
                "accepted": r.accepted,
                "reason": r.reason,
                "stars": q.map(|q| q.star_count),
                "fwhm": q.map(|q| q.fwhm),
                "eccentricity": q.and_then(|q| q.eccentricity),
                "background": q.map(|q| q.background),
                "noise": q.map(|q| q.noise),
                "snr": q.map(|q| q.snr),
                "rmsPx": r.rms_residual_px,
                "transform": r.transform.as_ref().map(|t| t.to_row_major().to_vec()),
                "matched": matched,
                "inliers": inliers,
                "ms": elapsed_ms(started),
            }),
        );
    };

    // Registered subs wait in the spool, in registration order, for the batch
    // weighting and normalization.
    let mut spool = FrameSpool::new(
        width as usize,
        height as usize,
        chan,
        measured.len(),
        budget,
        &spool_dir_for(None, &args.output.master_fits_path),
    )?;
    emit_integration_progress(
        "registering",
        FRACTION_REGISTER,
        Some(0),
        Some(total_lights),
    );
    let norm_cfg = if args.settings.normalization.enabled {
        Some(build_normalization_config(&args.settings.normalization)?)
    } else {
        None
    };
    let mut registered: Vec<Registered> = Vec::with_capacity(measured.len());
    for (i, light) in measured.iter().enumerate() {
        // Registering one full-sensor frame is the pipeline's longest
        // uninterruptible step, so the flag is read before each one rather than
        // only at the phase boundary.
        check_stage(&cancel, "registering", Some(i as u32), Some(total_lights))?;
        // Register phase spans 0.20..0.60.
        let done = (i + 1) as u32;
        let frac = if total_lights > 0 {
            FRACTION_REGISTER
                + (FRACTION_WEIGHT - FRACTION_REGISTER) * (done as f32 / total_lights as f32)
        } else {
            FRACTION_WEIGHT
        };
        emit_integration_progress("registering", frac, Some(done), Some(total_lights));
        let registering_started = std::time::Instant::now();
        let loaded = match &light.refused {
            Some(reason) => Err(reason.clone()),
            None => calibrate(&light.path, light.exposure_sec),
        };
        let calibrated = match loaded {
            Ok((calibrated, _)) => calibrated,
            Err(reason) => {
                registered.push(Registered {
                    path: light.path.clone(),
                    rms_residual_px: None,
                    exposure_sec: light.exposure_sec,
                    quality: None,
                    accepted: false,
                    reason: Some(reason),
                    transform: None,
                    dispersions: Vec::new(),
                });
                emit_registered(
                    &run_id,
                    i,
                    registered.last(),
                    None,
                    None,
                    registering_started,
                );
                continue;
            }
        };
        let grid = Grid {
            stars: &reference_stars,
            size: (width, height, channels),
            registration: &reg_cfg,
            defined_by: (i == ref_index).then_some(light.path.as_str()),
            same_size_only: false,
            min_overlap: 0.0,
            max_eccentricity: None,
        };
        let mut matched: Option<usize> = None;
        let mut inliers: Option<usize> = None;
        match place(&light.path, &calibrated, &grid, &Weighting::None) {
            Ok(placed) => {
                if let Some(stats) = &placed.registration {
                    matched = Some(stats.correspondence_count);
                    inliers = Some(stats.inlier_count);
                }
                if placed.quality.is_some() {
                    let samples: Vec<f32> =
                        placed.on_grid.pixels.iter().map(|&v| v as f32).collect();
                    spool.push(&samples)?;
                }
                registered.push(Registered {
                    path: light.path.clone(),
                    rms_residual_px: Some(placed.rms_px()),
                    exposure_sec: light.exposure_sec,
                    quality: placed.quality,
                    accepted: true,
                    reason: None,
                    transform: Some(placed.transform),
                    dispersions: match &norm_cfg {
                        Some(cfg) => channel_dispersions(&calibrated.image, cfg),
                        None => Vec::new(),
                    },
                });
            }
            Err((_, e)) => {
                // A sub that cannot be registered is dropped (not fatal): the
                // rest of the night still integrates, and the record says why.
                registered.push(Registered {
                    path: light.path.clone(),
                    rms_residual_px: None,
                    exposure_sec: light.exposure_sec,
                    quality: None,
                    accepted: false,
                    reason: Some(format!("registration failed: {e}")),
                    transform: None,
                    dispersions: Vec::new(),
                });
            }
        }
        emit_registered(
            &run_id,
            i,
            registered.last(),
            matched,
            inliers,
            registering_started,
        );
    }

    let accepted_idx: Vec<usize> = registered
        .iter()
        .enumerate()
        .filter(|(_, r)| r.accepted && r.quality.is_some())
        .map(|(i, _)| i)
        .collect();
    if accepted_idx.is_empty() {
        return Err("no subs could be registered + measured; nothing to integrate".to_string());
    }

    check_stage(&cancel, "weighting", None, None)?;
    emit_integration_progress("weighting", FRACTION_WEIGHT, None, None);
    let weights: Vec<f64> = if args.settings.weighting.enabled {
        let qualities: Vec<FrameQuality> = accepted_idx
            .iter()
            .map(|&i| registered[i].quality.expect("filtered to Some"))
            .collect();
        let formula = build_weight_formula(&args.settings.weighting)?;
        let report = weight_frames(&qualities, &formula, &CullPolicy::default())
            .ok_or_else(|| "weighting produced no result".to_string())?;
        report.frames.iter().map(|f| f.weight).collect()
    } else {
        vec![1.0; accepted_idx.len()]
    };

    emit_pass_telemetry(
        &run_id,
        PassKind::Weighted,
        serde_json::json!({
            "weights": accepted_idx
                .iter()
                .zip(weights.iter())
                .map(|(&i, &w)| serde_json::json!({ "index": i + 1, "weight": w }))
                .collect::<Vec<_>>(),
        }),
    );

    if !accepted_idx.contains(&ref_index) {
        return Err("reference frame was dropped during registration".to_string());
    }

    // Normalize each spooled sub to the reference, per channel, in place.
    let sub_count = accepted_idx.len();
    let int_cfg = build_integration_config(&args.settings.integration, sub_count)?;
    let spooled = |spool: &FrameSpool, pos: usize| -> Result<OnGrid, String> {
        let mut pixels = Vec::new();
        spool.read_rows(pos, 0, height as usize, &mut pixels)?;
        let covered = pixels.chunks(chan).map(|p| p[0].is_finite()).collect();
        Ok(OnGrid { pixels, covered })
    };
    let ref_pos = accepted_idx
        .iter()
        .position(|&i| i == ref_index)
        .expect("the reference was accepted");
    let normalization = match norm_cfg {
        Some(cfg) => Some(NormalizationReference::new(
            cfg,
            &spooled(&spool, ref_pos)?,
            registered[ref_index].dispersions.clone(),
            width,
            height,
            channels,
        )),
        None => None,
    };
    let norm_total = sub_count as u32;
    emit_integration_progress("normalizing", FRACTION_NORMALIZE, Some(0), Some(norm_total));
    for (pos, &i) in accepted_idx.iter().enumerate() {
        check_stage(&cancel, "normalizing", Some(pos as u32), Some(norm_total))?;
        // Normalize phase spans 0.62..0.80; emitted at the top so the
        // reference frame still advances the bar.
        let done = (pos + 1) as u32;
        let frac = FRACTION_NORMALIZE
            + (FRACTION_INTEGRATE - FRACTION_NORMALIZE) * (done as f32 / norm_total as f32);
        emit_integration_progress("normalizing", frac, Some(done), Some(norm_total));
        if normalization.is_none() && !preview.enabled() {
            continue;
        }
        let mut on_grid = spooled(&spool, pos)?;
        if let Some(normalization) = &normalization {
            if i != ref_index {
                normalization
                    .normalize(&mut on_grid, &registered[i].dispersions)
                    .map_err(|e| {
                        format!("normalization of '{}' failed: {e}", registered[i].path)
                    })?;
                let samples: Vec<f32> = on_grid.pixels.iter().map(|&v| v as f32).collect();
                spool.replace(pos, &samples)?;
            }
        }
        report_normalized(
            &run_id,
            &mut preview,
            i,
            &on_grid.pixels,
            width,
            height,
            chan,
            done == norm_total,
        );
    }

    check_stage(&cancel, "integrating", None, None)?;
    emit_integration_progress("integrating", FRACTION_INTEGRATE, None, None);
    emit_pass_telemetry(
        &run_id,
        PassKind::Integrating,
        serde_json::json!({ "subs": sub_count, "reject": format!("{:?}", int_cfg.reject) }),
    );
    let integrating_started = std::time::Instant::now();
    let integrated = integrate_spool(
        &spool,
        None,
        &weights,
        &int_cfg,
        budget,
        &cancel,
        (total_lights, total_lights as usize),
    )?;
    drop(spool);
    let master = match int_cfg.output_type {
        PixelType::U16 => {
            let adu: Vec<u16> = integrated
                .master
                .iter()
                .map(|&v| v.round().clamp(0.0, 65535.0) as u16)
                .collect();
            ImageData::from_u16(width, height, channels, &adu)
        }
        _ => ImageData::from_f32(width, height, channels, &integrated.master),
    };
    let rejection_map = integrated
        .rejection_map
        .as_ref()
        .map(|map| ImageData::from_f32(width, height, channels, map));
    emit_integration_progress("integrating", FRACTION_INTEGRATE_DONE, None, None);
    emit_pass_telemetry(
        &run_id,
        PassKind::Integrated,
        serde_json::json!({
            "frames": integrated.frames_integrated,
            "totalRejected": integrated.rejected,
            "rejectedFraction": if integrated.samples > 0 {
                integrated.rejected as f64 / integrated.samples as f64
            } else {
                0.0
            },
            "uncovered": integrated.uncovered,
            "noise": master_noise(&master),
            "ms": elapsed_ms(integrating_started),
        }),
    );

    // Write the master FITS. This is the last cancellation point: past the
    // write the master exists, and a run that reported itself cancelled while a
    // complete master sat on disk would misdescribe it.
    check_stage(&cancel, "writing", None, None)?;
    emit_integration_progress("writing", FRACTION_WRITE, None, None);
    let master_path = Path::new(&args.output.master_fits_path);
    ensure_parent_dir(master_path)?;
    // The master takes its WCS and optics cards from the registration
    // reference as written on disk; a reference with no WCS leaves the master
    // without one, and the mosaic stitch leaves such a panel out.
    let reference = fits_header_of(&measured[ref_index].path);
    // Provenance comes from the ACCEPTED subs only: a frame that was rejected
    // contributed no signal and must not name the master's filter or pull
    // DATE-OBS earlier than the data actually integrated.
    let accepted_headers: Vec<_> = accepted_idx
        .iter()
        .map(|&i| measured[i].header.clone())
        .collect();
    let accepted_exposures: Vec<f64> = accepted_idx
        .iter()
        .map(|&i| measured[i].exposure_sec)
        .collect();
    let provenance = collect_master_provenance(&accepted_headers, &accepted_exposures);
    let mut header = build_master_header(
        sub_count,
        &args.settings.integration,
        &int_cfg.reject,
        &provenance,
        reference.as_ref(),
        &calibration_report,
    );
    for k in &dark_scales {
        header.add_history(&format!("Dark scaled by the exposure ratio {k:.4}"));
    }
    if accepted_idx.iter().any(|&i| measured[i].pedestal != 0.0) {
        header.add_history(skotiq_imaging::calibration::PEDESTAL_REMOVED_HISTORY);
    }
    write_fits(master_path, &master, &header)
        .map_err(|e| format!("failed to write master FITS: {e:?}"))?;

    // Optional rejection map FITS.
    let rejection_map_path = if let (Some(p), Some(map)) = (
        args.output.rejection_map_path.as_ref(),
        rejection_map.as_ref(),
    ) {
        if !p.trim().is_empty() {
            let path = Path::new(p);
            ensure_parent_dir(path)?;
            let mut h = FitsHeader::new();
            ProductCards::image_type("REJECTION_MAP").write_to(&mut h);
            h.add_history("Skotiq post-session rejection-count map");
            write_fits(path, map, &h)
                .map_err(|e| format!("failed to write rejection map: {e:?}"))?;
            Some(p.clone())
        } else {
            None
        }
    } else {
        None
    };

    // Optional stretched rejection-map PNG.
    // Flutter cannot decode the scientific FITS map directly. Keep that FITS
    // for inspection and emit a real image sibling for Session Review.
    let rejection_map_preview_path = if let (Some(p), Some(map)) = (
        args.output.rejection_map_preview_path.as_ref(),
        rejection_map.as_ref(),
    ) {
        if !p.trim().is_empty() {
            match write_preview_png(map, Path::new(p)) {
                Ok(()) => Some(p.clone()),
                Err(e) => {
                    tracing::warn!(
                        path = %p,
                        error = %e,
                        "rejection preview PNG write failed; keeping master and FITS map"
                    );
                    None
                }
            }
        } else {
            None
        }
    } else {
        None
    };

    // Optional stretched preview PNG.
    let preview_path = if let Some(p) = args.output.preview_png_path.as_ref() {
        if !p.trim().is_empty() {
            write_preview_png(&master, Path::new(p))?;
            Some(p.clone())
        } else {
            None
        }
    } else {
        None
    };
    // Final boundary: the master (and optional preview) are on disk.
    emit_integration_progress("preview", FRACTION_DONE, None, None);
    emit_pass_telemetry(
        &run_id,
        PassKind::Written,
        serde_json::json!({
            "masterPath": args.output.master_fits_path,
            "previewPath": preview_path,
            "rejectionMapPreviewPath": rejection_map_preview_path,
        }),
    );

    // Assemble per-frame stats + aggregate residual.
    // Map normalized weights back to the accepted frames by position.
    let mut weight_by_index: std::collections::HashMap<usize, f64> =
        std::collections::HashMap::new();
    for (pos, &i) in accepted_idx.iter().enumerate() {
        weight_by_index.insert(i, weights[pos]);
    }

    let mut per_frame_stats = Vec::with_capacity(registered.len());
    let mut residual_sum = 0.0;
    let mut residual_n = 0usize;
    let mut total_integration_sec = 0.0;
    let mut frames_rejected = 0usize;
    for (i, r) in registered.iter().enumerate() {
        let weight = weight_by_index.get(&i).copied().unwrap_or(0.0);
        if r.accepted {
            if let Some(rms) = r.rms_residual_px {
                if i != ref_index {
                    residual_sum += rms;
                    residual_n += 1;
                }
            }
            total_integration_sec += r.exposure_sec;
        } else {
            frames_rejected += 1;
        }
        // Thread this sub's own measured FrameQuality into the record so the
        // Dart side can persist per-sub snr/fwhm/eccentricity (the v42
        // `integrated_master_frames` columns the Night Doctor reads). Quality is
        // `None` only for subs that failed registration/measurement.
        per_frame_stats.push(PerFrameRecord {
            path: r.path.clone(),
            weight,
            rms_residual_px: r.rms_residual_px,
            accepted: r.accepted,
            reason: r.reason.clone(),
            snr: r.quality.map(|q| q.snr),
            // Surface the same measured quality the optimizer needs: `noise`
            // (its variance term) plus the background/star_count context. Without
            // `noise` the Dart morning-report curve is structurally dead.
            noise: r.quality.map(|q| q.noise),
            background: r.quality.map(|q| q.background),
            star_count: r.quality.map(|q| q.star_count),
            fwhm: r.quality.map(|q| q.fwhm),
            eccentricity: r.quality.and_then(|q| q.eccentricity),
            transform: r.transform.as_ref().map(|t| t.to_row_major().to_vec()),
            transform_kind: r.transform.as_ref().map(|t| t.kind.as_wire().to_string()),
        });
    }
    let rms_residual = if residual_n > 0 {
        residual_sum / residual_n as f64
    } else {
        0.0
    };

    Ok(IntegrateSessionResult {
        master_fits_path: args.output.master_fits_path.clone(),
        preview_path,
        rejection_map_path,
        rejection_map_preview_path,
        frames_integrated: integrated.frames_integrated,
        frames_rejected,
        total_integration_sec,
        rms_residual,
        width,
        height,
        channels,
        per_frame_stats,
        calibration: calibration_report,
    })
}
