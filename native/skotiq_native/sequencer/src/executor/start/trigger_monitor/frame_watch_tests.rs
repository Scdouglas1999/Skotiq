//! The frame watch inside a running trigger monitor, fed the rig night of
//! 2026-10-23/24 frame by frame: the frame events the capture loop sent, the
//! plate solves the app logged, and the simulator rig acting on what the
//! watch decides.

use super::dispatch::Dispatcher;
use super::frame_watch::{FrameWatchStage, Measurer, TARGET_DRIFT_TRIGGER_ID};
use super::*;
use crate::device_ops::MountOps;
use crate::executor::scenario_sim_tests::ScriptedDeviceOps;
use crate::frame_watch::assess::MeasuredFrame;
use crate::frame_watch::fixture::{
    rows, Row, FIELD_SHORT_SIDE_ARCMIN, TARGET_DEC_DEG, TARGET_RA_DEG,
};
use crate::frame_watch::{FrameAssessed, FrameWatchEvent, HorizonObstructionReport};

const SITE_LAT: f64 = 39.9719;
const SITE_LON: f64 = -75.3576;

fn plan() -> SequenceDefinition {
    let header: crate::TargetHeaderConfig = serde_json::from_value(serde_json::json!({
        "target_name": "NGC0891", "ra_hours": TARGET_RA_DEG / 15.0,
        "dec_degrees": TARGET_DEC_DEG, "rotation": null, "priority": 0,
        "min_altitude": 30.0, "max_altitude": null
    }))
    .expect("target header");
    serde_json::from_value(serde_json::json!({
        "id": "plan",
        "name": "NGC0891 Plan",
        "root_node_id": "root",
        "nodes": [
            {
                "id": "root", "name": "root", "enabled": true, "children": ["ngc891"],
                "node_type": serde_json::to_value(crate::NodeType::Loop(crate::LoopConfig::default())).unwrap(),
            },
            {
                "id": "ngc891", "name": "NGC0891", "enabled": true, "children": [],
                "node_type": serde_json::to_value(crate::NodeType::TargetHeader(header)).unwrap(),
            }
        ],
        "metadata": {}
    }))
    .expect("plan")
}

struct Harness {
    dispatcher: Dispatcher,
    stage: FrameWatchStage,
    events: broadcast::Sender<ExecutorEvent>,
    seen: broadcast::Receiver<ExecutorEvent>,
    ops: Arc<ScriptedDeviceOps>,
    /// The target id the capture loop stamps on each frame.
    target_id: Option<String>,
    /// Where the mount reports it pointed for each frame (RA, Dec degrees).
    mount_pointing: Option<(f64, f64)>,
    /// The guide RMS the guider showed as each frame was saved.
    guide_rms: Option<crate::GuideRmsPx>,
    /// The folder the frames are saved in; empty for a bare file name.
    frame_dir: String,
}

impl Harness {
    async fn new() -> Self {
        Self::with_plan_and_rows(plan(), rows()).await
    }

    async fn with_plan_and_rows(plan: SequenceDefinition, frames: Vec<Row>) -> Self {
        // Each frame is "measured" from the night's logged solve.
        let solves: HashMap<String, Row> = frames
            .into_iter()
            .map(|r| (format!("row-{}.fits", r.id), r))
            .collect();
        // A frame measured without a solve gets none, as the real measurer
        // does.
        let measurer: Measurer = Arc::new(move |path: String, solve| {
            let name = std::path::Path::new(&path)
                .file_name()
                .map(|n| n.to_string_lossy().into_owned())
                .unwrap_or_default();
            let row = solves.get(&name).cloned();
            Box::pin(async move {
                let row = row.ok_or_else(|| format!("no such frame {path}"))?;
                let outcome = if solve == crate::frame_watch::assess::FrameSolve::Skip {
                    crate::frame_watch::SolveOutcome::NotAttempted
                } else {
                    row.solve
                };
                let solved = matches!(outcome, crate::frame_watch::SolveOutcome::Solved { .. });
                Ok(MeasuredFrame {
                    width: 4656,
                    height: 3520,
                    background_adu: None,
                    solve: outcome,
                    field_short_side_arcmin: solved.then_some(FIELD_SHORT_SIDE_ARCMIN),
                })
            })
        });
        Self::with_plan_and_measurer(plan, measurer).await
    }

    async fn with_plan_and_measurer(plan: SequenceDefinition, measurer: Measurer) -> Self {
        let ops = Arc::new(ScriptedDeviceOps::new());
        *ops.pointing.lock().unwrap() = Some((TARGET_RA_DEG / 15.0, TARGET_DEC_DEG));
        *ops.observer_location.lock().unwrap() = Some((SITE_LAT, SITE_LON));
        let mut manager = TriggerManager::new();
        manager.create_standard_triggers();
        {
            let lock = manager.state();
            let mut s = lock.write().await;
            s.set_target(TARGET_RA_DEG, TARGET_DEC_DEG);
            s.target.current_target_name = Some("NGC0891".to_string());
            s.telemetry.weather_safe = true;
        }
        let (events, seen) = broadcast::channel(4096);
        let (decisions, _) = broadcast::channel(4096);
        let (requests, _recovery) = mpsc::channel(4);
        let stage = FrameWatchStage::with_measurer(
            events.subscribe(),
            measurer,
            Some(plan.clone()),
            crate::frame_watch::FrameWatchConfig::from_metadata(&plan.metadata),
        );
        let mut run = Run::detached(
            ops.clone(),
            RunCell::starting_in(events.clone(), ExecutorState::Running),
        );
        run.decisions.tx = decisions;
        run.plan.sequence = Some(plan);
        run.triggers = Arc::new(RwLock::new(manager));
        run.rig = RunRig {
            mount_id: Some("mount".into()),
            camera_id: Some("camera".into()),
            latitude: Some(SITE_LAT),
            longitude: Some(SITE_LON),
            ..Default::default()
        };
        run.teardown.node_tree_has_ended();
        let dispatcher = Dispatcher::new(
            &run,
            run.build_context(std::time::Instant::now(), requests.clone())
                .await,
            requests,
        )
        .await;
        Self {
            dispatcher,
            stage,
            events,
            seen,
            ops,
            target_id: None,
            mount_pointing: None,
            guide_rms: None,
            frame_dir: String::new(),
        }
    }

    /// Send the frame event the capture loop sent for `row`, with the
    /// grader's verdict of that night.
    async fn save(&mut self, row: &Row) {
        self.dispatcher
            .rig
            .trigger_state
            .write()
            .await
            .set_filter(row.filter.clone());
        let capture = crate::device_ops::FrameCaptureMetadata {
            mount_ra_hours: self.mount_pointing.map(|(ra_deg, _)| ra_deg / 15.0),
            mount_dec_degrees: self.mount_pointing.map(|(_, dec_deg)| dec_deg),
            mount_altitude_deg: Some(row.alt),
            mount_azimuth_deg: Some(row.az),
            pier_side: Some(row.pier.clone()),
            exposure_secs: row.exposure_secs,
            bin_x: 1,
            bin_y: 1,
            frame_type: "Light".to_string(),
            target_id: self.target_id.clone(),
            guide_rms: self.guide_rms,
            ..Default::default()
        };
        let path = format!("{}row-{}.fits", self.frame_dir, row.id);
        let detail = if row.db_accepted {
            ProgressDetail::FrameAccepted {
                frame: 1,
                total: 1,
                hfr: row.hfr,
                eccentricity: row.ecc,
                star_count: row.stars,
                accepted_total: 0,
                rejected_total: 0,
                save_path: Some(path),
                capture,
            }
        } else {
            ProgressDetail::FrameRejected {
                frame: 1,
                total: 1,
                reason: row.db_reject().expect("a rejected row"),
                hfr: row.hfr,
                eccentricity: row.ecc,
                star_count: row.stars,
                reject_path: path,
                consecutive_rejects: 1,
                accepted_total: 0,
                rejected_total: 0,
                likely_cause: None,
                evidence: Vec::new(),
                sky_brightness_at_capture: None,
                cloud_cover_at_capture: None,
                wind_at_capture: None,
                guide_rms_at_capture: None,
                sensor_temp_at_capture: None,
                capture,
            }
        };
        let _ = self.events.send(ExecutorEvent::NodeProgress {
            node_id: "lights".to_string(),
            instruction: "Exposure".to_string(),
            progress_percent: 100.0,
            detail: Box::new(detail),
        });
    }

    /// Tick until the frame watch has reported `path` (or the run ended).
    async fn tick_until_reported(
        &mut self,
        path: &str,
        log: &mut Vec<ExecutorEvent>,
    ) -> Option<Vec<(String, RecoveryAction)>> {
        for _ in 0..200 {
            if let Some(end) = self
                .stage
                .tick(&mut self.dispatcher, RunMode::Running)
                .await
            {
                self.drain(log);
                return Some(end);
            }
            let before = log.len();
            self.drain(log);
            if log[before..]
                .iter()
                .any(|e| assessed(e).is_some_and(|a| a.save_path == path))
            {
                return None;
            }
            tokio::time::sleep(std::time::Duration::from_millis(5)).await;
        }
        panic!("{path} was never reported");
    }

    fn drain(&mut self, log: &mut Vec<ExecutorEvent>) {
        while let Ok(event) = self.seen.try_recv() {
            log.push(event);
        }
    }
}

fn assessed(event: &ExecutorEvent) -> Option<&FrameAssessed> {
    match event {
        ExecutorEvent::FrameWatch(e) => match e.as_ref() {
            FrameWatchEvent::FrameAssessed(a) => Some(a),
            _ => None,
        },
        _ => None,
    }
}

fn obstruction(event: &ExecutorEvent) -> Option<&HorizonObstructionReport> {
    match event {
        ExecutorEvent::FrameWatch(e) => match e.as_ref() {
            FrameWatchEvent::HorizonObstruction(h) => Some(h),
            _ => None,
        },
        _ => None,
    }
}

fn fired(log: &[ExecutorEvent], id: &str) -> usize {
    log.iter()
        .filter(|e| matches!(e, ExecutorEvent::TriggerFired { trigger_id, .. } if trigger_id == id))
        .count()
}

fn warnings(log: &[ExecutorEvent]) -> Vec<&str> {
    log.iter()
        .filter_map(|e| match e {
            ExecutorEvent::Warning { message } | ExecutorEvent::NoticedWarning { message, .. } => {
                Some(message.as_str())
            }
            _ => None,
        })
        .collect()
}

#[tokio::test(start_paused = true)]
async fn the_night_replayed_recenters_without_learning_an_unverified_obstruction() {
    // Keep the original night's threshold for this historical replay.
    let mut legacy_plan = plan();
    legacy_plan.metadata.insert(
        "frame_watch".into(),
        r#"{"drift_limit_fraction":0.10,"obstruction_detection":true}"#.into(),
    );
    let mut h = Harness::with_plan_and_rows(legacy_plan, rows()).await;
    let mut log = Vec::new();
    let mut ended = None;
    let mut drift_fired_after = None;
    let mut hold_seen_at = None;
    for row in rows().iter().filter(|r| (620..=720).contains(&r.id)) {
        // The frame's own exposure and download.
        tokio::time::sleep(std::time::Duration::from_secs_f64(row.exposure_secs + 8.0)).await;
        h.save(row).await;
        let before = fired(&log, TARGET_DRIFT_TRIGGER_ID);
        if let Some(end) = h
            .tick_until_reported(&format!("row-{}.fits", row.id), &mut log)
            .await
        {
            ended = Some((row.id, end));
            break;
        }
        if drift_fired_after.is_none() && fired(&log, TARGET_DRIFT_TRIGGER_ID) > before {
            drift_fired_after = Some(row.id);
        }
        if hold_seen_at.is_none()
            && h.dispatcher
                .rig
                .trigger_state
                .read()
                .await
                .latches
                .autofocus_hold
                .is_some()
        {
            hold_seen_at = Some(row.id);
        }
    }

    // Every frame is recorded with its solve; pre-flip frames sit on target.
    let records: Vec<&FrameAssessed> = log.iter().filter_map(assessed).collect();
    let record = |id: u32| {
        records
            .iter()
            .find(|a| a.save_path == format!("row-{id}.fits"))
            .copied()
            .unwrap()
    };
    assert!(record(630).plate_solved && !record(630).off_target);
    assert!(record(630).offset_arcmin.unwrap() < 1.5);
    assert!((record(630).altitude_deg.unwrap() - 79.27).abs() < 0.01);
    assert!(!record(640).plate_solved && record(640).solve_attempted);

    // The first solved frame after the flip asks for one recenter, which the
    // simulator rig runs before the next frame.
    assert_eq!(drift_fired_after, Some(641));
    assert!(record(641).off_target);
    assert!(record(641)
        .exclusion_reason
        .as_deref()
        .unwrap()
        .starts_with("Off target: center 31.6 arcmin"));
    assert!(h.ops.calls().iter().any(|c| c.starts_with("plate_solve")));
    assert!(warnings(&log)
        .iter()
        .any(|w| w.contains("31.6 arcmin from the target (limit 4.6 arcmin)")));
    // On the night the mount never came back, so recenters stop after three.
    assert_eq!(
        fired(&log, TARGET_DRIFT_TRIGGER_ID),
        3,
        "{:?}",
        warnings(&log)
    );
    assert!(warnings(&log)
        .iter()
        .any(|w| w.contains("No more recenters are tried")));

    // The trees: noticed at their altitude and azimuth, probed, confirmed.
    let w = warnings(&log);
    let notice = w
        .iter()
        .position(|w| w.starts_with("Possible obstruction or cloud at alt 64.8°, az 286.2°"))
        .expect("possible-obstruction notice");
    assert!(!w[notice].contains("likely cloud"));
    assert!(w
        .iter()
        .any(|w| w.starts_with("Checking the sky higher up")));
    assert!(w
        .iter()
        .any(|w| w.contains("not been verified on this pier side")));
    assert!(log.iter().all(|e| obstruction(e).is_none()));
    assert!(
        ended.is_none(),
        "unverified pointing must not be saved as an obstruction"
    );
    // Autofocus was held once the frames went bad.
    assert!(hold_seen_at.is_some());
}

#[tokio::test(start_paused = true)]
async fn autofocus_is_held_on_trailed_and_starless_frames_and_runs_once_they_recover() {
    let mut h = Harness::new().await;
    let mut log = Vec::new();
    // An interval autofocus is due on every frame.
    {
        let mut manager = h.dispatcher.trigger_manager.write().await;
        manager.add_trigger(
            crate::triggers::Trigger::new(
                "autofocus_interval",
                "Autofocus Interval",
                crate::TriggerType::AutofocusInterval {
                    every_n_frames: 1,
                    every_minutes: 0,
                },
                RecoveryAction::Autofocus,
            )
            .with_cooldown(0),
        );
        let state = manager.state();
        state.write().await.increment_exposure_count();
    }
    let all = rows();
    let row = |id: u32| all.iter().find(|r| r.id == id).unwrap().clone();
    let due = |h: &Harness| {
        let manager = h.dispatcher.trigger_manager.clone();
        async move {
            let mut manager = manager.write().await;
            manager
                .check_all()
                .await
                .iter()
                .any(|f| f.trigger_id() == "autofocus_interval")
        }
    };

    // R_0079 (row 594) was rejected at eccentricity 0.85: trailed.
    h.save(&row(594)).await;
    h.tick_until_reported("row-594.fits", &mut log).await;
    assert!(!due(&h).await, "autofocus waits on trailed stars");
    let _ = h.stage.tick(&mut h.dispatcher, RunMode::Running).await;
    h.drain(&mut log);
    assert!(
        warnings(&log)
            .iter()
            .any(|w| w
                .starts_with("Autofocus is due but waits: the last frame's stars were trailed")),
        "{:?}",
        warnings(&log)
    );

    // A clean frame on target releases it.
    h.save(&row(596)).await;
    h.tick_until_reported("row-596.fits", &mut log).await;
    assert!(due(&h).await, "autofocus runs once frames recover");
    assert!(warnings(&log)
        .iter()
        .any(|w| w.starts_with("Frames have recovered; the autofocus that was waiting runs now")));
}

/// The rig at 08:55 on 2026-10-26: NGC 891's last frame (one star, behind the
/// trees) was reported after the run had moved on to M67. Judged as an M67
/// frame it had no baseline, so it read as clean, released the autofocus hold
/// and a focus sweep ran on a starless sky. A frame is judged against the
/// target it was taken on, and a frame with too few stars to measure holds
/// autofocus whatever the baseline.
#[tokio::test(start_paused = true)]
async fn the_last_frame_of_a_target_holds_autofocus_after_the_run_moves_on() {
    let mut h = Harness::new().await;
    h.target_id = Some("ngc891".to_string());
    let mut log = Vec::new();
    let all = rows();
    let row = |id: u32| all.iter().find(|r| r.id == id).unwrap().clone();
    for id in 620..=630 {
        h.save(&row(id)).await;
        h.tick_until_reported(&format!("row-{id}.fits"), &mut log)
            .await;
    }
    assert!(h
        .dispatcher
        .rig
        .trigger_state
        .read()
        .await
        .latches
        .autofocus_hold
        .is_none());

    // The run moves on to M67 before NGC 891's last frame is reported.
    {
        let mut state = h.dispatcher.rig.trigger_state.write().await;
        state.set_target(8.8567 * 15.0, 11.8);
        state.target.current_target_name = Some("M67".to_string());
    }
    let mut last = row(706);
    assert_eq!(last.stars, Some(1));
    last.filter = "G".to_string();
    h.save(&last).await;
    h.tick_until_reported("row-706.fits", &mut log).await;

    let hold = h
        .dispatcher
        .rig
        .trigger_state
        .read()
        .await
        .latches
        .autofocus_hold
        .clone();
    assert_eq!(
        hold.as_deref(),
        Some("the last frame lost most of its stars")
    );
}

#[tokio::test(start_paused = true)]
async fn drift_from_first_frame_runs_centering_to_that_reference() {
    let mut first = rows().remove(0);
    let reference_dec = TARGET_DEC_DEG + 15.0 / 3600.0;
    first.solve = crate::frame_watch::SolveOutcome::Solved {
        ra_deg: TARGET_RA_DEG,
        dec_deg: reference_dec,
        pixel_scale_arcsec: 0.79,
        rotation_deg: 0.0,
    };
    let mut drifted = first.clone();
    drifted.id += 1;
    drifted.solve = crate::frame_watch::SolveOutcome::Solved {
        ra_deg: TARGET_RA_DEG,
        dec_deg: reference_dec + 31.0 / 3600.0,
        pixel_scale_arcsec: 0.79,
        rotation_deg: 0.0,
    };
    let mut h = Harness::with_plan_and_rows(plan(), vec![first.clone(), drifted.clone()]).await;
    let mut log = Vec::new();
    for row in [&first, &drifted] {
        h.save(row).await;
        assert!(h
            .tick_until_reported(&format!("row-{}.fits", row.id), &mut log)
            .await
            .is_none());
    }
    let frames: Vec<_> = log.iter().filter_map(assessed).collect();
    assert_eq!(frames.len(), 2);
    assert!(!frames[0].off_target);
    assert!(frames[1].off_target);
    assert!((frames[1].offset_arcmin.unwrap() * 60.0 - 31.0).abs() < 1e-4);
    assert_eq!(fired(&log, TARGET_DRIFT_TRIGGER_ID), 1);
    assert!(h.ops.calls().iter().any(|c| c.starts_with("plate_solve")));
    // Center's final solve is reported to trigger state, proving the actual
    // instruction received the measured reference rather than catalog Dec.
    let state = h.dispatcher.rig.trigger_state.read().await;
    assert_eq!(state.target.last_plate_solve_dec, Some(reference_dec));
    assert_eq!(
        state.target.target_dec,
        Some(TARGET_DEC_DEG),
        "the planned target stays unchanged"
    );
    assert!(warnings(&log)
        .iter()
        .any(|w| w.contains("from the first frame (limit 0.5 arcmin)")));
}

/// Finding 40 of 2026-12-16: a frame marked Off target after it was saved
/// stayed in the capture folder while the grader's rejects went to Reject.
/// An accepted frame the watch excludes now moves there; a grader reject,
/// already there, does not.
#[tokio::test(start_paused = true)]
async fn an_excluded_frame_moves_to_the_reject_folder() {
    let dir = std::env::temp_dir().join(format!("skotiq-fw-move-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let mut first = rows().remove(0);
    first.solve = crate::frame_watch::SolveOutcome::Solved {
        ra_deg: TARGET_RA_DEG,
        dec_deg: TARGET_DEC_DEG,
        pixel_scale_arcsec: 0.79,
        rotation_deg: 0.0,
    };
    let mut drifted = first.clone();
    drifted.id += 1;
    drifted.solve = crate::frame_watch::SolveOutcome::Solved {
        ra_deg: TARGET_RA_DEG,
        dec_deg: TARGET_DEC_DEG + 72.0 / 3600.0,
        pixel_scale_arcsec: 0.79,
        rotation_deg: 0.0,
    };
    let mut h = Harness::with_plan_and_rows(plan(), vec![first.clone(), drifted.clone()]).await;
    h.frame_dir = format!("{}/", dir.display());
    let mut log = Vec::new();
    for row in [&first, &drifted] {
        let path = format!("{}row-{}.fits", h.frame_dir, row.id);
        std::fs::write(&path, b"frame").unwrap();
        h.save(row).await;
        assert!(h.tick_until_reported(&path, &mut log).await.is_none());
    }
    let frames: Vec<_> = log.iter().filter_map(assessed).collect();
    assert_eq!(frames[0].moved_to, None);
    assert!(frames[1].exclusion_reason.is_some());
    let moved = dir.join("Reject").join(format!("row-{}.fits", drifted.id));
    assert_eq!(frames[1].moved_to.as_deref(), moved.to_str());
    assert!(moved.is_file());
    assert!(!dir.join(format!("row-{}.fits", drifted.id)).exists());
    assert!(dir.join(format!("row-{}.fits", first.id)).is_file());
    let _ = std::fs::remove_dir_all(&dir);
}

/// A frame's guide RMS is the one the guider showed as it was saved (the
/// RMS its header states, by PHD2's rule), not a second statistic of the
/// run's lock-distance samples.
#[tokio::test(start_paused = true)]
async fn a_frame_reports_the_guide_rms_its_header_states() {
    let first = rows().remove(0);
    let mut h = Harness::with_plan_and_rows(plan(), vec![first.clone()]).await;
    h.guide_rms = Some(crate::GuideRmsPx {
        ra: 0.3,
        dec: 0.4,
        total: 0.5,
    });
    h.dispatcher
        .rig
        .trigger_state
        .write()
        .await
        .update_guiding_rms(9.0, Some(1.5));
    let mut log = Vec::new();
    h.save(&first).await;
    assert!(h
        .tick_until_reported(&format!("row-{}.fits", first.id), &mut log)
        .await
        .is_none());
    let frame = log
        .iter()
        .find_map(assessed)
        .expect("the frame is reported");
    assert_eq!(frame.guide_rms_ra, Some(0.3));
    assert_eq!(frame.guide_rms_dec, Some(0.4));
    assert_eq!(frame.guide_rms_total, Some(0.5));
}

/// Owner rule: a setting edited during a run applies from its next step. The
/// operator widens the drift limit after the first frame; the second frame's
/// 31 arcsec drift is then within it and nothing recenters.
#[tokio::test(start_paused = true)]
async fn a_drift_limit_edited_during_the_run_judges_the_next_frame() {
    let mut first = rows().remove(0);
    let reference_dec = TARGET_DEC_DEG + 15.0 / 3600.0;
    first.solve = crate::frame_watch::SolveOutcome::Solved {
        ra_deg: TARGET_RA_DEG,
        dec_deg: reference_dec,
        pixel_scale_arcsec: 0.79,
        rotation_deg: 0.0,
    };
    let mut drifted = first.clone();
    drifted.id += 1;
    drifted.solve = crate::frame_watch::SolveOutcome::Solved {
        ra_deg: TARGET_RA_DEG,
        dec_deg: reference_dec + 31.0 / 3600.0,
        pixel_scale_arcsec: 0.79,
        rotation_deg: 0.0,
    };
    let mut h = Harness::with_plan_and_rows(plan(), vec![first.clone(), drifted.clone()]).await;
    let mut log = Vec::new();
    h.save(&first).await;
    assert!(h
        .tick_until_reported(&format!("row-{}.fits", first.id), &mut log)
        .await
        .is_none());

    h.dispatcher.rig.runtime_config.edit(|config| {
        config.frame_watch = Some(crate::frame_watch::FrameWatchConfig {
            drift_limit_arcsec: Some(60.0),
            ..Default::default()
        })
    });
    h.save(&drifted).await;
    assert!(h
        .tick_until_reported(&format!("row-{}.fits", drifted.id), &mut log)
        .await
        .is_none());

    let frames: Vec<_> = log.iter().filter_map(assessed).collect();
    assert_eq!(frames.len(), 2);
    assert!(!frames[1].off_target, "31 arcsec is within the new 60");
    assert_eq!(fired(&log, TARGET_DRIFT_TRIGGER_ID), 0);
}

#[tokio::test(start_paused = true)]
async fn final_frames_all_finish_solving_without_starting_a_recenter() {
    let mut frames: Vec<_> = rows().into_iter().take(3).collect();
    for (i, row) in frames.iter_mut().enumerate() {
        row.solve = crate::frame_watch::SolveOutcome::Solved {
            ra_deg: TARGET_RA_DEG,
            dec_deg: TARGET_DEC_DEG + i as f64 / 60.0,
            pixel_scale_arcsec: 0.79,
            rotation_deg: 0.0,
        };
    }
    frames[2].db_accepted = false;
    frames[2].db_reason = "HFR 2.49 px exceeds absolute threshold 2.00 px".to_string();
    let mut h = Harness::with_plan_and_rows(plan(), frames.clone()).await;
    assert!(
        h.dispatcher
            .trigger_manager
            .read()
            .await
            .get_trigger("drift_limit")
            .is_none(),
        "the built-in catalog/pixel trigger must not override the first-frame reference"
    );
    h.target_id = Some("ngc891".into());
    for row in &frames {
        h.save(row).await;
    }
    h.dispatcher
        .rig
        .trigger_state
        .write()
        .await
        .clear_target_state();
    let mut done = false;
    for _ in 0..200 {
        if h.stage.finish_tick(&h.dispatcher).await {
            done = true;
            break;
        }
        tokio::task::yield_now().await;
    }
    assert!(done, "the last frames must drain");
    let mut log = Vec::new();
    h.drain(&mut log);
    let assessed: Vec<_> = log.iter().filter_map(assessed).collect();
    assert_eq!(assessed.len(), frames.len());
    assert!(assessed
        .iter()
        .all(|frame| frame.solve_attempted && frame.plate_solved));
    assert!(assessed[2].off_target);
    assert_eq!(fired(&log, TARGET_DRIFT_TRIGGER_ID), 0);
    assert!(
        !h.ops
            .calls()
            .iter()
            .any(|c| c.starts_with("plate_solve") || c.starts_with("mount_slew")),
        "finishing measurements must not move the rig or take more exposures"
    );
}

/// The phone check: a plan with no slew imaged with the mount far from its
/// target, and the frame watch solved every frame near the target, failed,
/// widened and then solved blind for the full 30 s, while frames came every
/// 10 s: a growing queue that held every other solve behind it. A frame the
/// mount reports pointed beyond the widest hinted search from its target is
/// not on it, and is measured without a solve; a frame near it is solved
/// near the target as before.
#[tokio::test(start_paused = true)]
async fn a_frame_the_mount_pointed_far_from_its_target_is_not_solved() {
    use crate::frame_watch::assess::FrameSolve;
    let asked: Arc<std::sync::Mutex<Vec<FrameSolve>>> = Arc::default();
    let record = asked.clone();
    let measurer: Measurer = Arc::new(move |_path: String, solve| {
        record.lock().unwrap().push(solve);
        Box::pin(async move {
            Ok(MeasuredFrame {
                width: 4656,
                height: 3520,
                background_adu: Some(900.0),
                solve: crate::frame_watch::SolveOutcome::NotAttempted,
                field_short_side_arcmin: None,
            })
        })
    });
    let mut h = Harness::with_plan_and_measurer(plan(), measurer).await;
    let row = rows().into_iter().next().unwrap();
    h.mount_pointing = Some((TARGET_RA_DEG + 84.0, 0.0));
    h.save(&row).await;
    h.mount_pointing = Some((TARGET_RA_DEG + 0.2, TARGET_DEC_DEG));
    h.save(&row).await;
    for _ in 0..200 {
        if h.stage.finish_tick(&h.dispatcher).await {
            break;
        }
        tokio::task::yield_now().await;
    }

    assert_eq!(
        *asked.lock().unwrap(),
        vec![
            FrameSolve::Skip,
            FrameSolve::Near {
                ra_deg: TARGET_RA_DEG,
                dec_deg: TARGET_DEC_DEG
            },
        ]
    );
}

/// Finding 43: the drift check judged OIII_0025 (shot 22:57) at 23:00:49,
/// with the field already 8.7' off, because each frame waited its turn at the
/// solver. Frames that queued while one was measured are still judged in
/// order, but only the newest is solved.
#[tokio::test(start_paused = true)]
async fn frames_queued_behind_a_solve_are_judged_in_order_and_only_the_newest_is_solved() {
    use crate::frame_watch::assess::FrameSolve;
    let asked: Arc<std::sync::Mutex<Vec<(String, FrameSolve)>>> = Arc::default();
    let record = asked.clone();
    let measurer: Measurer = Arc::new(move |path: String, solve| {
        record.lock().unwrap().push((path, solve));
        Box::pin(async move {
            Ok(MeasuredFrame {
                width: 4656,
                height: 3520,
                background_adu: Some(900.0),
                solve: crate::frame_watch::SolveOutcome::NotAttempted,
                field_short_side_arcmin: None,
            })
        })
    });
    let mut h = Harness::with_plan_and_measurer(plan(), measurer).await;
    let frames: Vec<Row> = rows().into_iter().take(3).collect();
    h.mount_pointing = Some((TARGET_RA_DEG, TARGET_DEC_DEG));
    for row in &frames {
        h.save(row).await;
    }
    let mut log = Vec::new();
    let newest = format!("row-{}.fits", frames[2].id);
    assert!(h.tick_until_reported(&newest, &mut log).await.is_none());

    let near = FrameSolve::Near {
        ra_deg: TARGET_RA_DEG,
        dec_deg: TARGET_DEC_DEG,
    };
    let asked = asked.lock().unwrap().clone();
    assert_eq!(
        asked,
        vec![
            (format!("row-{}.fits", frames[0].id), FrameSolve::Skip),
            (format!("row-{}.fits", frames[1].id), FrameSolve::Skip),
            (newest.clone(), near),
        ],
        "the two stale frames are measured without a solve"
    );
    let reported: Vec<_> = log
        .iter()
        .filter_map(assessed)
        .map(|frame| frame.save_path.clone())
        .collect();
    assert_eq!(
        reported,
        frames
            .iter()
            .map(|row| format!("row-{}.fits", row.id))
            .collect::<Vec<_>>(),
        "every frame is judged, in the order it was saved"
    );
}

/// The phone check: the run's end waited two minutes for the last frames'
/// plate solves while the phone showed the run still Running and the host
/// logged nothing. The run says what its end waits for, only while frames
/// are still being solved.
#[tokio::test(start_paused = true)]
async fn the_run_end_says_it_waits_for_the_last_frames_plate_solves() {
    let frames: Vec<Row> = rows().into_iter().take(2).collect();
    let mut h = Harness::with_plan_and_rows(plan(), frames.clone()).await;
    assert!(
        h.stage.finish_tick(&h.dispatcher).await,
        "nothing to wait for"
    );
    assert_eq!(h.dispatcher.run.state.progress().message, None);

    for row in &frames {
        h.save(row).await;
    }
    let mut done = false;
    for _ in 0..200 {
        if h.stage.finish_tick(&h.dispatcher).await {
            done = true;
            break;
        }
        tokio::task::yield_now().await;
    }
    assert!(done, "the last frames must drain");
    let waits = "Ending the run: finishing the plate solves of the last 2 frames (up to 120 s)";
    assert_eq!(
        h.dispatcher.run.state.progress().message.as_deref(),
        Some(waits)
    );
    // The progress message reaches no client; the run's event does.
    let mut log = Vec::new();
    h.drain(&mut log);
    let told: Vec<_> = log
        .iter()
        .filter_map(|event| match event {
            ExecutorEvent::RunEnding { note } => Some(note.as_str()),
            _ => None,
        })
        .collect();
    assert_eq!(told, [waits], "told once");
}

#[tokio::test(start_paused = true)]
async fn a_late_drift_result_does_not_recenter_the_previous_target() {
    let mut h = Harness::new().await;
    h.dispatcher
        .rig
        .trigger_state
        .write()
        .await
        .set_target(120.0, 10.0);
    h.dispatcher
        .run_frame_recenter(
            TARGET_DRIFT_TRIGGER_ID,
            "Recenter after drift",
            super::actions::recenter::FrameReference {
                target_ra_deg: TARGET_RA_DEG,
                target_dec_deg: TARGET_DEC_DEG,
                ra_deg: TARGET_RA_DEG,
                dec_deg: TARGET_DEC_DEG + 15.0 / 3600.0,
            },
        )
        .await;
    assert!(!h
        .ops
        .calls()
        .iter()
        .any(|c| c.starts_with("plate_solve") || c.starts_with("mount_slew")));
}

#[tokio::test(start_paused = true)]
async fn probe_return_does_not_release_capture_before_recentering() {
    let mut h = Harness::new().await;
    let state = h.dispatcher.rig.trigger_state.clone();
    let cancel = h.dispatcher.run.is_canceled.clone();
    let mut claim = TriggerCameraClaim::acquire(&state, &cancel, &RecoveryAction::Recenter).await;
    {
        let recovery = h.dispatcher.recenter_holding_claim(
            "obstruction_probe_return",
            "Back on target",
            &mut claim,
        );
        tokio::pin!(recovery);
        tokio::select! {
            _ = &mut recovery => {},
            _ = tokio::time::sleep(std::time::Duration::from_secs(1)) => {
                assert!(state.write().await.imaging_train.try_claim("next light", 120.0).is_none());
                recovery.await;
            }
        }
    }
    assert!(
        claim.is_held(),
        "caller must retain the claim through failure handling"
    );
    claim.release().await;
    assert!(state
        .write()
        .await
        .imaging_train
        .try_claim("next light", 120.0)
        .is_some());
}

#[tokio::test(start_paused = true)]
async fn unverified_pointing_on_new_pier_side_cannot_be_learned_as_horizon() {
    let frames: Vec<_> = rows()
        .into_iter()
        .map(|mut row| {
            if row.id >= 640 {
                row.solve = crate::frame_watch::SolveOutcome::Failed;
            }
            row
        })
        .collect();
    let mut detecting = plan();
    detecting.metadata.insert(
        "frame_watch".into(),
        r#"{"drift_limit_arcsec":30,"use_first_frame_reference":true,"obstruction_detection":true}"#
            .into(),
    );
    let mut h = Harness::with_plan_and_rows(detecting, frames.clone()).await;
    let mut log = Vec::new();
    for row in frames.iter().filter(|r| (620..=720).contains(&r.id)) {
        tokio::time::sleep(std::time::Duration::from_secs_f64(row.exposure_secs + 8.0)).await;
        h.save(row).await;
        if h.tick_until_reported(&format!("row-{}.fits", row.id), &mut log)
            .await
            .is_some()
        {
            break;
        }
    }
    assert!(
        !log.iter().any(|e| obstruction(e).is_some()),
        "unverified pointing must not become permanent horizon data"
    );
    assert!(warnings(&log)
        .iter()
        .any(|w| w.contains("not been verified on this pier side")));
    assert!(
        log.iter()
            .filter_map(assessed)
            .all(|frame| !frame.obstructed),
        "a discarded obstruction must not keep rejecting later frames as blocked"
    );
}

#[tokio::test(start_paused = true)]
async fn refused_probe_return_honors_failure_policy_without_exposing() {
    for action in [
        crate::FlipFailureAction::PauseAndAlert,
        crate::FlipFailureAction::AbortAndPark,
    ] {
        let mut h = Harness::new().await;
        assert!(h
            .dispatcher
            .trigger_manager
            .write()
            .await
            .set_meridian_flip_config(crate::MeridianFlipConfig {
                failure_action: action,
                ..Default::default()
            }));
        let mount = h.dispatcher.rig.devices().mount_id.clone().unwrap();
        h.ops.mount_park(&mount).await.unwrap();
        let state = h.dispatcher.rig.trigger_state.clone();
        let mut claim = TriggerCameraClaim::acquire(
            &state,
            &h.dispatcher.run.is_canceled,
            &RecoveryAction::Recenter,
        )
        .await;
        let flow = h
            .dispatcher
            .recenter_holding_claim("obstruction_probe_return", "Back on target", &mut claim)
            .await;
        match action {
            crate::FlipFailureAction::PauseAndAlert => {
                assert!(matches!(flow, super::dispatch::Flow::Next));
                assert!(h.dispatcher.run.is_paused.load(Ordering::Relaxed));
            }
            crate::FlipFailureAction::AbortAndPark => {
                assert!(matches!(flow, super::dispatch::Flow::Terminate(_)));
                assert!(h.dispatcher.run.is_canceled());
            }
        }
        assert!(
            !h.ops
                .calls()
                .iter()
                .any(|c| c.starts_with("camera_start_exposure")
                    || c.starts_with("mount_slew")
                    || c.starts_with("plate_solve")),
            "{:?}",
            h.ops.calls()
        );
        assert!(state.read().await.imaging_train.hold().is_some());
    }
}

/// Twelve clean frames solved on target, then the target sinks behind a tree
/// line the site learned on an earlier night.
fn frames_into_a_learned_tree_line() -> Vec<Row> {
    (0..16u32)
        .map(|i| {
            let collapsed = i >= 12;
            Row {
                id: 900 + i,
                filter: "L".into(),
                exposure_secs: 60.0,
                hfr: Some(2.8),
                stars: Some(if collapsed { 3 } else { 2500 }),
                ecc: Some(0.5),
                alt: 70.0 - 0.5 * f64::from(i),
                az: 286.0,
                pier: "East".into(),
                db_accepted: true,
                captured_at: 1_792_652_308.0 + 70.0 * f64::from(i),
                solve: if collapsed {
                    crate::frame_watch::SolveOutcome::Failed
                } else {
                    crate::frame_watch::SolveOutcome::Solved {
                        ra_deg: TARGET_RA_DEG,
                        dec_deg: TARGET_DEC_DEG,
                        pixel_scale_arcsec: 1.0,
                        rotation_deg: 0.0,
                    }
                },
                db_reason: String::new(),
            }
        })
        .collect()
}

fn tree_line_plan(action: &str) -> SequenceDefinition {
    let mut plan = plan();
    plan.metadata.insert(
        "frame_watch".into(),
        format!(
            r#"{{"drift_limit_arcsec":30,"use_first_frame_reference":true,
                "obstruction_detection":true,"obstruction_action":"{action}",
                "learned_horizon":[{{"azimuth_deg":286.0,"altitude_deg":66.0}}]}}"#
        ),
    );
    plan
}

async fn image_into_the_tree_line(
    action: &str,
) -> (
    Harness,
    Vec<ExecutorEvent>,
    Option<Vec<(String, RecoveryAction)>>,
) {
    let frames = frames_into_a_learned_tree_line();
    let mut h = Harness::with_plan_and_rows(tree_line_plan(action), frames.clone()).await;
    let mut log = Vec::new();
    let mut ended = None;
    for row in &frames {
        tokio::time::sleep(std::time::Duration::from_secs_f64(row.exposure_secs + 8.0)).await;
        h.save(row).await;
        if let Some(end) = h
            .tick_until_reported(&format!("row-{}.fits", row.id), &mut log)
            .await
        {
            ended = Some(end);
            break;
        }
    }
    (h, log, ended)
}

/// Owner 2026-11-17: an obstruction the operator turned detection on for
/// only tells them by default. The run keeps imaging, nothing is parked, and
/// the guess is not saved to the site's horizon.
#[tokio::test(start_paused = true)]
async fn a_confirmed_obstruction_only_notifies_unless_the_operator_chose_to_move_on() {
    let (h, log, ended) = image_into_the_tree_line("notify").await;
    assert!(ended.is_none(), "the run must go on");
    assert!(
        warnings(&log).iter().any(
            |w| w.starts_with("Possible obstruction: NGC0891 looks blocked")
                && w.contains("Imaging continues")
        ),
        "{:?}",
        warnings(&log)
    );
    assert!(log.iter().all(|e| obstruction(e).is_none()));
    assert!(!h.ops.calls().iter().any(|c| c.starts_with("mount_park")));

    let (h, log, ended) = image_into_the_tree_line("move_on").await;
    let ended = ended.expect("Move on ends the night when no other target is up");
    assert!(ended
        .iter()
        .any(|(id, action)| id == "obstruction" && matches!(action, RecoveryAction::ParkAndAbort)));
    assert!(log
        .iter()
        .any(|e| obstruction(e).is_some_and(|o| o.action == "end_of_night")));
    assert!(h.ops.calls().iter().any(|c| c.starts_with("mount_park")));
}

/// Finding 42 (2026-12-16): the main camera's field slid 2.3' in 13 min while
/// PHD2 held its star. The watch tells the operator once that the main and
/// guide scopes are moving relative to each other, as a notice the app
/// notifies from, and the run carries on without moving the mount.
#[tokio::test(start_paused = true)]
async fn a_field_sliding_under_held_guiding_is_told_once_and_the_run_carries_on() {
    let mut wide_limit = plan();
    wide_limit
        .metadata
        .insert("frame_watch".into(), r#"{"drift_limit_arcsec":900}"#.into());
    // One 30 s frame a minute, sliding 0.18'/min toward the south.
    let frames: Vec<Row> = (0..15u32)
        .map(|i| {
            let mut row = rows()[0].clone();
            row.id = 9000 + i;
            row.db_accepted = true;
            row.exposure_secs = 30.0;
            row.solve = crate::frame_watch::SolveOutcome::Solved {
                ra_deg: TARGET_RA_DEG,
                dec_deg: TARGET_DEC_DEG - 0.18 * f64::from(i) / 60.0,
                pixel_scale_arcsec: 0.79,
                rotation_deg: 0.0,
            };
            row
        })
        .collect();
    let mut h = Harness::with_plan_and_rows(wide_limit, frames.clone()).await;
    h.guide_rms = Some(crate::GuideRmsPx {
        ra: 3.0,
        dec: 2.8,
        total: 4.1,
    });
    let mut log = Vec::new();
    for row in &frames {
        tokio::time::sleep(std::time::Duration::from_secs(60)).await;
        h.save(row).await;
        assert!(h
            .tick_until_reported(&format!("row-{}.fits", row.id), &mut log)
            .await
            .is_none());
    }
    let notices: Vec<_> = log
        .iter()
        .filter_map(|e| match e {
            ExecutorEvent::NoticedWarning {
                notice: crate::decision::RunNotice::ProblemNoticed { source, problem },
                ..
            } if source == "Main and guide scopes" => Some(problem.clone()),
            _ => None,
        })
        .collect();
    assert_eq!(notices.len(), 1, "{:?}", warnings(&log));
    assert!(
        notices[0].contains("moving relative to each other"),
        "{}",
        notices[0]
    );
    assert!(notices[0].contains("south"), "{}", notices[0]);
    assert_eq!(fired(&log, TARGET_DRIFT_TRIGGER_ID), 0);
    let calls = h.ops.calls();
    assert!(
        !calls.iter().any(|c| c.starts_with("mount_slew")
            || c.starts_with("mount_sync")
            || c.starts_with("guider_stop")),
        "{calls:?}"
    );
}

/// Guided frames that hold still, a deliberate move of the field when
/// `between` is sent after the sixth, and guided frames that hold still 2'
/// south of the first ones. Returns the "Main and guide scopes" notices.
async fn slide_notices_across(between: Option<ExecutorEvent>) -> Vec<String> {
    let mut wide_limit = plan();
    wide_limit
        .metadata
        .insert("frame_watch".into(), r#"{"drift_limit_arcsec":900}"#.into());
    let frames: Vec<Row> = (0..12u32)
        .map(|i| {
            let mut row = rows()[0].clone();
            row.id = 9100 + i;
            row.db_accepted = true;
            row.exposure_secs = 30.0;
            let shift = if i < 6 { 0.0 } else { 2.0 / 60.0 };
            row.solve = crate::frame_watch::SolveOutcome::Solved {
                ra_deg: TARGET_RA_DEG,
                dec_deg: TARGET_DEC_DEG - shift,
                pixel_scale_arcsec: 0.79,
                rotation_deg: 0.0,
            };
            row
        })
        .collect();
    let mut h = Harness::with_plan_and_rows(wide_limit, frames.clone()).await;
    h.guide_rms = Some(crate::GuideRmsPx {
        ra: 3.0,
        dec: 2.8,
        total: 4.1,
    });
    let mut log = Vec::new();
    for (i, row) in frames.iter().enumerate() {
        tokio::time::sleep(std::time::Duration::from_secs(60)).await;
        if i == 6 {
            if let Some(event) = between.clone() {
                let _ = h.events.send(event);
                // The move takes a while; the next frame starts after it.
                assert!(h
                    .stage
                    .tick(&mut h.dispatcher, RunMode::Running)
                    .await
                    .is_none());
                tokio::time::sleep(std::time::Duration::from_secs(60)).await;
            }
        }
        h.save(row).await;
        assert!(h
            .tick_until_reported(&format!("row-{}.fits", row.id), &mut log)
            .await
            .is_none());
    }
    log.iter()
        .filter_map(|e| match e {
            ExecutorEvent::NoticedWarning {
                notice: crate::decision::RunNotice::ProblemNoticed { source, problem },
                ..
            } if source == "Main and guide scopes" => Some(problem.clone()),
            _ => None,
        })
        .collect()
}

/// The field slide (guiding insights) against the moves recenter and
/// autofocus make: a recenter fired by a trigger, a weather hold and an
/// autofocus whose focuser shifts the image each move the field once on
/// purpose. Frames on either side of one are not compared, so a single 2'
/// step is not told as the main and guide scopes moving apart; the same step
/// with nothing in between still is.
#[tokio::test(start_paused = true)]
async fn a_deliberate_move_of_the_field_is_not_told_as_the_scopes_moving_apart() {
    let unexplained = slide_notices_across(None).await;
    assert_eq!(unexplained.len(), 1, "an unexplained 2' step is a slide");

    let fired = |action| ExecutorEvent::TriggerFired {
        trigger_id: "t".to_string(),
        trigger_name: "t".to_string(),
        action,
    };
    for between in [
        fired(TriggerFiredAction::Recenter),
        fired(TriggerFiredAction::PauseAndWaitForClear),
        ExecutorEvent::AutofocusProgress {
            focuser_id: "focuser".to_string(),
            detail: "{}".to_string(),
        },
    ] {
        let told = slide_notices_across(Some(between.clone())).await;
        assert!(told.is_empty(), "{between:?} was told as a slide: {told:?}");
    }
}

/// The grader's move of an off-target frame to Reject against recenter's
/// stale-frame skipping (finding 43): frames queued behind a solve are
/// measured without one, so nothing says where they pointed and they stay
/// where they were saved; the newest, solved off target, moves.
#[tokio::test(start_paused = true)]
async fn a_frame_measured_without_a_solve_is_never_moved_to_reject() {
    let dir = std::env::temp_dir().join(format!("skotiq-fw-stale-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let mut first = rows().remove(0);
    first.solve = crate::frame_watch::SolveOutcome::Solved {
        ra_deg: TARGET_RA_DEG,
        dec_deg: TARGET_DEC_DEG,
        pixel_scale_arcsec: 0.79,
        rotation_deg: 0.0,
    };
    let drifted: Vec<Row> = (1..=3u32)
        .map(|i| {
            let mut row = first.clone();
            row.id += i;
            row.solve = crate::frame_watch::SolveOutcome::Solved {
                ra_deg: TARGET_RA_DEG,
                dec_deg: TARGET_DEC_DEG + 72.0 / 3600.0,
                pixel_scale_arcsec: 0.79,
                rotation_deg: 0.0,
            };
            row
        })
        .collect();
    let mut all = vec![first.clone()];
    all.extend(drifted.iter().cloned());
    let mut h = Harness::with_plan_and_rows(plan(), all.clone()).await;
    h.frame_dir = format!("{}/", dir.display());
    for row in &all {
        std::fs::write(format!("{}row-{}.fits", h.frame_dir, row.id), b"frame").unwrap();
    }
    let frame_dir = h.frame_dir.clone();
    let path = |row: &Row| format!("{frame_dir}row-{}.fits", row.id);
    let mut log = Vec::new();
    h.save(&first).await;
    assert!(h
        .tick_until_reported(&path(&first), &mut log)
        .await
        .is_none());
    // Three frames saved while the watch was busy: one batch.
    for row in &drifted {
        h.save(row).await;
    }
    assert!(h
        .tick_until_reported(&path(&drifted[2]), &mut log)
        .await
        .is_none());

    let frames: Vec<_> = log.iter().filter_map(assessed).collect();
    assert_eq!(frames.len(), 4);
    for stale in &frames[1..3] {
        assert!(!stale.solve_attempted, "{}", stale.save_path);
        assert_eq!(stale.exclusion_reason, None, "{}", stale.save_path);
        assert_eq!(stale.moved_to, None, "{}", stale.save_path);
        assert!(std::path::Path::new(&stale.save_path).is_file());
    }
    assert!(frames[3].exclusion_reason.is_some());
    let moved = dir
        .join("Reject")
        .join(format!("row-{}.fits", drifted[2].id));
    assert_eq!(frames[3].moved_to.as_deref(), moved.to_str());
    let _ = std::fs::remove_dir_all(&dir);
}
