//! Replays of the rig night of 2026-10-23/24 (NGC 891, run 37, captured_images
//! rows 529-720), with each frame's measured HFR, star count, eccentricity,
//! pointing and the background plate solve the app logged for it.
//!
//! What happened that night, frame by frame: G_0089 (row 639) was exposing
//! when the mount stopped tracking and kept 868 stars against about 2,050 on
//! its neighbors; B_0086 (row 640), the first frame after the flip, trailed to
//! HFR 3.15 against about 2.0. After the flip every solved frame sat about
//! 31.6 arcmin from the target for two hours. From row 688 (alt 65.2, az 286)
//! the target set behind the trees east of the pier and the stars collapsed.

use super::fixture::{
    rows, rows_from, Row, FIELD_SHORT_SIDE_ARCMIN, TARGET_DEC_DEG, TARGET_RA_DEG,
};
use super::*;
use crate::quality::{
    filter_baseline_key, grade_frame_with_baselines, FilterBaseline, FirstFramesHfrByFilter,
    FrameBaselines, FrameMetrics, ImageQualityCheck, RejectReason,
    DEFAULT_ECCENTRICITY_BASELINE_PERCENT, DEFAULT_STAR_COUNT_DROP_PERCENT,
};
use std::collections::{BTreeSet, HashMap};

/// The rig's grading settings that night (skotiq.log 2026-10-23 00:51:47):
/// HFR 3.5 px, HFR baseline +50%, eccentricity 0.8, at least 10 stars, which
/// arms the 50% star-count drop.
fn rig_check() -> ImageQualityCheck {
    ImageQualityCheck {
        hfr_threshold: Some(3.5),
        hfr_baseline_percent: Some(50.0),
        eccentricity_threshold: Some(0.8),
        eccentricity_baseline_percent: None,
        star_count_min: Some(10),
        star_count_drop_percent: Some(DEFAULT_STAR_COUNT_DROP_PERCENT),
        guide_rms_limit_arcsec: None,
        guide_peak_limit_arcsec: None,
        max_consecutive_rejects: 3,
    }
}

/// What the app grades with by default: no absolute limit,
/// every check against the target and filter's own recent frames.
fn relative_check() -> ImageQualityCheck {
    ImageQualityCheck {
        hfr_threshold: None,
        hfr_baseline_percent: Some(50.0),
        eccentricity_threshold: None,
        eccentricity_baseline_percent: Some(DEFAULT_ECCENTRICITY_BASELINE_PERCENT),
        star_count_min: None,
        star_count_drop_percent: Some(DEFAULT_STAR_COUNT_DROP_PERCENT),
        guide_rms_limit_arcsec: None,
        guide_peak_limit_arcsec: None,
        max_consecutive_rejects: 3,
    }
}

/// Grade every row the way `expose.rs` does, returning (id, reject reason).
fn grade_night(rows: &[Row]) -> Vec<(u32, Option<RejectReason>)> {
    grade_night_with(rows, &rig_check())
}

fn grade_night_with(rows: &[Row], check: &ImageQualityCheck) -> Vec<(u32, Option<RejectReason>)> {
    let mut baselines: HashMap<String, FilterBaseline> = HashMap::new();
    let mut first_frames = FirstFramesHfrByFilter::default();
    rows.iter()
        .map(|row| {
            let key = filter_baseline_key(Some("NGC0891"), Some(&row.filter), None);
            let (filter_hfr, stars, ecc) = baselines
                .get(&key)
                .map(|b| (b.hfr(), b.star_count_at(Some(row.alt)), b.eccentricity()))
                .unwrap_or((None, None, None));
            let metrics = FrameMetrics {
                hfr: row.hfr,
                eccentricity: row.ecc,
                star_count: row.stars,
                trail: None,
                guide: None,
            };
            let grade = grade_frame_with_baselines(
                check,
                &metrics,
                &FrameBaselines {
                    hfr: filter_hfr.or(first_frames.hfr(Some(&row.filter), None)),
                    star_count: stars,
                    eccentricity: ecc,
                },
            );
            if grade.is_pass() {
                first_frames.record(Some(&row.filter), None, row.hfr);
                baselines.entry(key).or_default().record_frame(
                    row.stars,
                    row.hfr,
                    row.ecc,
                    Some(row.alt),
                );
            }
            (row.id, grade.reject_reason().copied())
        })
        .collect()
}

#[test]
fn the_grader_rejects_the_untracked_and_trailed_frames_and_no_good_frame() {
    let rows = rows();
    assert_eq!(rows.len(), 192);
    let graded = grade_night(&rows);
    let reason = |id: u32| graded.iter().find(|(i, _)| *i == id).unwrap().1;

    let row = |id: u32| rows.iter().find(|r| r.id == id).unwrap();
    assert!(
        row(639).db_accepted && row(640).db_accepted,
        "the night kept both"
    );
    let g_0089 = reason(639).expect("G_0089 is rejected");
    assert!(
        matches!(
            g_0089,
            RejectReason::StarCountBelowBaseline { count: 868, .. }
        ),
        "G_0089 is judged against its neighbors, not the early 965: {g_0089}"
    );
    let b_0086 = reason(640).expect("B_0086 is rejected");
    assert!(
        matches!(b_0086, RejectReason::HfrAboveBaseline { .. }),
        "{b_0086}"
    );
    assert!(b_0086
        .to_string()
        .starts_with("HFR 3.15 px exceeds baseline"));

    // Before the trees, the only other rejects are the frames the eccentricity
    // limit already rejected on the night.
    let eccentricity_rejects: BTreeSet<u32> = rows
        .iter()
        .filter(|r| r.id < 688 && matches!(r.db_reject(), Some(RejectReason::Eccentricity { .. })))
        .map(|r| r.id)
        .collect();
    let new_rejects: BTreeSet<u32> = graded
        .iter()
        .filter(|(id, r)| *id < 688 && r.is_some())
        .map(|(id, _)| *id)
        .collect();
    let expected: BTreeSet<u32> = eccentricity_rejects
        .iter()
        .copied()
        .chain([639, 640])
        .collect();
    assert_eq!(new_rejects, expected);

    // The early low-altitude frames are not rejected against a baseline built
    // from them (G_0064, row 539, kept 687 stars at alt 42).
    assert!(reason(539).is_none());
    // The trees: from row 688 on every frame is rejected.
    for row in rows.iter().filter(|r| r.id >= 688) {
        assert!(reason(row.id).is_some(), "row {} passed", row.id);
    }
}

/// The relative checks the app ships by default catch the same night without
/// any absolute limit: the untracked and trailed frames and the trees, and no
/// frame the night kept as good.
#[test]
fn the_relative_defaults_reject_the_bad_frames_and_no_good_frame() {
    let rows = rows();
    let graded = grade_night_with(&rows, &relative_check());
    let reason = |id: u32| graded.iter().find(|(i, _)| *i == id).unwrap().1;

    assert!(matches!(
        reason(639),
        Some(RejectReason::StarCountBelowBaseline { count: 868, .. })
    ));
    assert!(matches!(
        reason(640),
        Some(RejectReason::HfrAboveBaseline { .. })
    ));
    for row in rows.iter().filter(|r| r.id >= 688) {
        assert!(reason(row.id).is_some(), "row {} passed", row.id);
    }
    // Before the trees, anything else rejected is a frame the absolute
    // eccentricity limit also rejected on the night.
    let eccentricity_rejects: BTreeSet<u32> = rows
        .iter()
        .filter(|r| r.id < 688 && matches!(r.db_reject(), Some(RejectReason::Eccentricity { .. })))
        .map(|r| r.id)
        .collect();
    let others: BTreeSet<u32> = graded
        .iter()
        .filter(|(id, r)| *id < 688 && *id != 639 && *id != 640 && r.is_some())
        .map(|(id, _)| *id)
        .collect();
    assert!(
        others.is_subset(&eccentricity_rejects),
        "rejected good frames: {:?}",
        others.difference(&eccentricity_rejects).collect::<Vec<_>>()
    );
}

struct Replay {
    verdicts: Vec<(u32, FrameVerdict)>,
}

impl Replay {
    fn actions(&self) -> Vec<(u32, WatchAction)> {
        self.verdicts
            .iter()
            .flat_map(|(id, v)| v.actions.iter().cloned().map(move |a| (*id, a)))
            .collect()
    }

    fn verdict(&self, id: u32) -> &FrameVerdict {
        &self.verdicts.iter().find(|(i, _)| *i == id).unwrap().1
    }
}

/// Feed the night to a [`FrameWatch`]. A recenter is taken to finish one
/// minute after the frame that asked for it (on the night none ran, so the
/// mount stayed off target), and a probe higher in the sky finds stars when
/// `probe_finds_stars`.
fn replay(
    config: FrameWatchConfig,
    ids: std::ops::RangeInclusive<u32>,
    probe_finds_stars: bool,
) -> Replay {
    replay_rows(rows(), config, ids, probe_finds_stars)
}

fn replay_rows(
    rows: Vec<Row>,
    config: FrameWatchConfig,
    ids: std::ops::RangeInclusive<u32>,
    probe_finds_stars: bool,
) -> Replay {
    let graded = grade_night(&rows);
    let mut watch = FrameWatch::new(config);
    let mut verdicts = Vec::new();
    for row in rows.iter().filter(|r| ids.contains(&r.id)) {
        let reason = graded.iter().find(|(i, _)| *i == row.id).unwrap().1;
        let obs = observation(row, reason);
        let mut verdict = watch.observe(&obs);
        let mut follow_ups = Vec::new();
        for action in &verdict.actions {
            match action {
                WatchAction::Recenter { .. } => watch.recentered(row.captured_at + 60.0),
                WatchAction::Probe { .. } => {
                    if let Some(found) = watch.probe_result(probe_finds_stars) {
                        follow_ups.push(found);
                    }
                }
                _ => {}
            }
        }
        verdict.actions.extend(follow_ups);
        verdicts.push((row.id, verdict));
    }
    Replay { verdicts }
}

fn observation(row: &Row, reason: Option<RejectReason>) -> FrameObservation {
    FrameObservation {
        save_path: format!("row-{}", row.id),
        target_id: None,
        target_name: Some("NGC0891".to_string()),
        filter: Some(row.filter.clone()),
        exposure_secs: row.exposure_secs,
        exposure_started_secs: row.captured_at - row.exposure_secs,
        grader_reject: reason,
        star_count: row.stars,
        hfr: row.hfr,
        eccentricity: row.ecc,
        altitude_deg: Some(row.alt),
        azimuth_deg: Some(row.az),
        pier_side: Some(row.pier.clone()),
        solve: row.solve.clone(),
        target_ra_deg: Some(TARGET_RA_DEG),
        target_dec_deg: Some(TARGET_DEC_DEG),
        field_short_side_arcmin: Some(FIELD_SHORT_SIDE_ARCMIN),
        background_adu: None,
        guide_rms: None,
        guiding_lost: false,
        mount_not_tracking: false,
    }
}

/// The watch with obstruction detection on, as an operator who turned it on
/// runs it (it is off by default).
fn detecting() -> FrameWatchConfig {
    FrameWatchConfig {
        obstruction_detection: true,
        ..FrameWatchConfig::default()
    }
}

#[test]
fn the_post_flip_offset_is_caught_on_the_first_solved_frame() {
    // Replay this historical night with its original field-relative threshold.
    let config = FrameWatchConfig {
        drift_limit_arcsec: None,
        use_first_frame_reference: false,
        ..detecting()
    };
    let replay = replay(config, 529..=687, true);
    // Before the flip the solved centers sit within about 1 arcmin.
    for id in 529..=639 {
        let v = replay.verdict(id);
        assert!(!v.off_target, "row {id}: {:?}", v.offset_arcmin);
        assert!(
            v.offset_arcmin.unwrap() < 1.5,
            "row {id}: {:?}",
            v.offset_arcmin
        );
    }
    let recenters: Vec<u32> = replay
        .actions()
        .into_iter()
        .filter_map(|(id, a)| matches!(a, WatchAction::Recenter { .. }).then_some(id))
        .collect();
    assert_eq!(recenters.first(), Some(&641), "{recenters:?}");
    let first = replay.verdict(641);
    let offset = first.offset_arcmin.unwrap();
    assert!((offset - 31.6).abs() < 0.5, "{offset}");
    assert!((first.drift_limit_arcmin.unwrap() - 4.63).abs() < 0.05);
    assert!(first
        .exclusion_reason
        .as_deref()
        .unwrap()
        .starts_with(OFF_TARGET_PREFIX));
    // The frame after it was already exposing when the recenter ran: off
    // target, but it asks for nothing more.
    assert!(replay.verdict(642).off_target);
    assert!(!recenters.contains(&642));
    // Every solved post-flip frame is off target and none counts.
    for (id, v) in &replay.verdicts {
        if *id > 640 && v.offset_arcmin.is_some() {
            assert!(v.off_target && v.exclusion_reason.is_some(), "row {id}");
        }
    }
}

#[test]
fn the_trees_are_reported_at_their_altitude_and_azimuth_then_confirmed() {
    let config = FrameWatchConfig {
        drift_limit_arcsec: None,
        use_first_frame_reference: false,
        ..detecting()
    };
    let replay = replay(config, 529..=720, true);
    let obstruction_actions: Vec<(u32, WatchAction)> = replay
        .actions()
        .into_iter()
        .filter(|(_, a)| !matches!(a, WatchAction::Recenter { .. }))
        .collect();
    // Nothing on the good frames: G_0089's lone collapse is one frame.
    assert!(
        obstruction_actions.iter().all(|(id, _)| *id >= 688),
        "{obstruction_actions:?}"
    );
    let (told_at, told) = &obstruction_actions[0];
    assert_eq!(*told_at, 689);
    match told {
        WatchAction::PossibleObstructionOrCloud { at, frames } => {
            assert_eq!(*frames, 2);
            assert!((at.altitude_deg - 64.8).abs() < 0.1 && (at.azimuth_deg - 286.2).abs() < 0.2);
        }
        other => panic!("expected a possible-obstruction notice, got {other:?}"),
    }
    // Two failed solves (rows 690, 691) while the target sinks: probe at 691.
    let (probe_at, probe) = &obstruction_actions[1];
    assert_eq!(*probe_at, 691);
    let WatchAction::Probe { onset } = probe else {
        panic!("expected a probe, got {probe:?}");
    };
    assert!((onset.altitude_deg - 65.15).abs() < 0.05, "{onset:?}");
    assert!((onset.azimuth_deg - 286.22).abs() < 0.05, "{onset:?}");
    let (confirmed_at, confirmed) = &obstruction_actions[2];
    assert_eq!(*confirmed_at, 691);
    assert_eq!(
        confirmed,
        &WatchAction::Obstruction {
            onset: *onset,
            learned: false
        }
    );
    // Later collapsed frames count as obstructed and none as integration.
    for id in 692..=720 {
        let v = replay.verdict(id);
        if v.collapsed {
            assert!(v.obstructed, "row {id}");
            assert!(v
                .exclusion_reason
                .as_deref()
                .is_some_and(|r| r.starts_with(OBSTRUCTED_PREFIX)));
        }
    }
}

#[test]
fn a_learned_horizon_point_confirms_the_trees_on_the_second_frame_without_a_probe() {
    let config = FrameWatchConfig {
        learned_horizon: vec![HorizonPoint {
            azimuth_deg: 286.2,
            altitude_deg: 65.2,
        }],
        ..detecting()
    };
    let replay = replay(config, 600..=720, false);
    let actions: Vec<(u32, WatchAction)> = replay
        .actions()
        .into_iter()
        .filter(|(_, a)| !matches!(a, WatchAction::Recenter { .. }))
        .collect();
    assert!(matches!(
        actions.first(),
        Some((689, WatchAction::Obstruction { learned: true, .. }))
    ));
    assert!(!actions
        .iter()
        .any(|(_, a)| matches!(a, WatchAction::Probe { .. })));
}

#[test]
fn a_probe_that_finds_cloud_does_not_end_the_target_and_backs_off() {
    let replay = replay(detecting(), 529..=720, false);
    let actions = replay.actions();
    assert!(!actions
        .iter()
        .any(|(_, a)| matches!(a, WatchAction::Obstruction { .. })));
    let probes: Vec<u32> = actions
        .iter()
        .filter_map(|(id, a)| matches!(a, WatchAction::Probe { .. }).then_some(*id))
        .collect();
    assert_eq!(probes.first(), Some(&691));
    for pair in probes.windows(2) {
        assert!(pair[1] - pair[0] >= 8, "probes too close: {probes:?}");
    }
}

/// Clouds on a rising target: the stars collapse and come back. The operator
/// is told and then told the frames recovered; nothing is probed or ended.
#[test]
fn cloud_over_a_rising_target_is_reported_and_imaging_carries_on() {
    let mut watch = FrameWatch::new(detecting());
    let frame = |i: u32, stars: u32, solved: bool| FrameObservation {
        save_path: format!("f{i}"),
        target_id: None,
        target_name: Some("M 33".to_string()),
        filter: Some("L".to_string()),
        exposure_secs: 120.0,
        exposure_started_secs: f64::from(i) * 130.0,
        grader_reject: (stars <= 1000).then_some(RejectReason::StarCountBelowMinimum {
            count: stars,
            minimum: 1000,
        }),
        star_count: Some(stars),
        hfr: Some(2.0),
        eccentricity: Some(0.5),
        altitude_deg: Some(40.0 + f64::from(i) * 0.5),
        azimuth_deg: Some(110.0),
        pier_side: Some("West".to_string()),
        solve: if solved {
            SolveOutcome::Solved {
                ra_deg: 23.46,
                dec_deg: 30.66,
                pixel_scale_arcsec: 0.79,
                rotation_deg: 0.0,
            }
        } else {
            SolveOutcome::Failed
        },
        target_ra_deg: Some(23.46),
        target_dec_deg: Some(30.66),
        field_short_side_arcmin: Some(46.0),
        background_adu: None,
        guide_rms: None,
        guiding_lost: true,
        mount_not_tracking: false,
    };
    let mut actions = Vec::new();
    for i in 0..5 {
        actions.extend(watch.observe(&frame(i, 2000, true)).actions);
    }
    for i in 5..10 {
        let v = watch.observe(&frame(i, 300, false));
        assert!(v.collapsed && v.degraded.is_some() && !v.obstructed);
        assert_eq!(v.exclusion_reason, None, "cloud is graded, not excluded");
        actions.extend(v.actions);
    }
    // One clean frame could be a gap in the cloud; two in a row end the run.
    let first_clean = watch.observe(&frame(10, 2050, true));
    assert_eq!(first_clean.degraded, None);
    assert!(first_clean.actions.is_empty(), "{:?}", first_clean.actions);
    let recovered = watch.observe(&frame(11, 2040, true));
    actions.extend(recovered.actions);
    assert_eq!(actions.len(), 2, "{actions:?}");
    assert!(matches!(
        actions[0],
        WatchAction::PossibleObstructionOrCloud { frames: 2, .. }
    ));
    assert_eq!(actions[1], WatchAction::Recovered { frames: 5 });
}

fn watch_actions(replay: &Replay) -> Vec<(u32, WatchAction)> {
    replay
        .actions()
        .into_iter()
        .filter(|(_, a)| !matches!(a, WatchAction::Recenter { .. }))
        .collect()
}

/// 10-22: the target sank into the same trees. G_0035 (row 334) kept 0.64 of
/// its stars between frames that kept under half, and the operator was told
/// "Stars are back" while the target sank further in. A partly blocked frame
/// does not end the run of collapsed frames.
#[test]
fn a_partly_blocked_frame_does_not_report_the_stars_back() {
    let rows = rows_from(include_str!("fixtures/ngc891_2026_10_22_trees.csv"));
    let replay = replay_rows(rows, detecting(), 315..=335, true);
    let actions = watch_actions(&replay);
    assert!(
        !actions
            .iter()
            .any(|(_, a)| matches!(a, WatchAction::Recovered { .. })),
        "{actions:?}"
    );
    assert!(matches!(
        actions.first(),
        Some((
            333,
            WatchAction::PossibleObstructionOrCloud { frames: 2, .. }
        ))
    ));
    let partial = replay.verdict(334);
    assert!(!partial.collapsed, "{partial:?}");
    assert!(replay.verdict(335).collapsed);
}

/// 10-23: the mount stopped tracking at alt 83. B_0058 (row 525) lost half its
/// stars; the next three frames, 91 min later, were trails. That was reported
/// as "Possible obstruction or cloud" from "the last 2 frames". Frames an hour
/// apart are not one run, and trails are not an obstruction.
#[test]
fn trails_and_frames_an_hour_apart_are_not_an_obstruction() {
    let rows = rows_from(include_str!("fixtures/ngc891_2026_10_23_untracked.csv"));
    let replay = replay_rows(rows, detecting(), 505..=528, true);
    let actions = watch_actions(&replay);
    assert!(actions.is_empty(), "{actions:?}");
    assert!(replay.verdict(525).collapsed);
    for id in 526..=528 {
        let v = replay.verdict(id);
        assert!(v.trailed, "row {id}: {v:?}");
        assert_eq!(
            v.degraded.as_deref(),
            Some("the last frame lost most of its stars"),
            "row {id}: autofocus is held on it"
        );
    }
}

/// The same frames without the trails, an hour apart: the pause alone starts
/// a new run.
#[test]
fn a_long_pause_starts_a_new_run_of_collapsed_frames() {
    let mut watch = FrameWatch::new(detecting());
    let frame = |i: u32, start: f64, stars: u32| FrameObservation {
        save_path: format!("f{i}"),
        target_id: None,
        target_name: Some("NGC0891".to_string()),
        filter: Some("L".to_string()),
        exposure_secs: 120.0,
        exposure_started_secs: start,
        grader_reject: (stars <= 1000).then_some(RejectReason::StarCountBelowMinimum {
            count: stars,
            minimum: 1000,
        }),
        star_count: Some(stars),
        hfr: Some(2.0),
        eccentricity: Some(0.5),
        altitude_deg: Some(60.0),
        azimuth_deg: Some(280.0),
        pier_side: Some("East".to_string()),
        solve: SolveOutcome::NotAttempted,
        target_ra_deg: None,
        target_dec_deg: None,
        field_short_side_arcmin: None,
        background_adu: None,
        guide_rms: None,
        guiding_lost: false,
        mount_not_tracking: false,
    };
    for i in 0..5 {
        assert!(watch
            .observe(&frame(i, f64::from(i) * 130.0, 2000))
            .actions
            .is_empty());
    }
    assert!(watch.observe(&frame(5, 650.0, 400)).actions.is_empty());
    let later = watch.observe(&frame(6, 650.0 + 91.0 * 60.0, 400));
    assert!(later.actions.is_empty(), "{:?}", later.actions);
    let next = watch.observe(&frame(7, 650.0 + 93.0 * 60.0, 400));
    assert!(matches!(
        next.actions.as_slice(),
        [WatchAction::PossibleObstructionOrCloud { frames: 2, .. }]
    ));
}

/// The night ends on an obstruction only after a second confirmation: the
/// first probe that finds stars above starless frames, with nothing else in
/// the plan up, starts a new watch.
#[test]
fn an_obstruction_that_would_end_the_night_is_confirmed_twice() {
    let rows = rows();
    let graded = grade_night(&rows);
    let mut watch = FrameWatch::new(detecting());
    let mut confirmations = Vec::new();
    for row in rows.iter().filter(|r| r.id >= 529) {
        let reason = graded.iter().find(|(i, _)| *i == row.id).unwrap().1;
        let obs = FrameObservation {
            save_path: format!("row-{}", row.id),
            target_id: None,
            target_name: Some("NGC0891".to_string()),
            filter: Some(row.filter.clone()),
            exposure_secs: row.exposure_secs,
            exposure_started_secs: row.captured_at - row.exposure_secs,
            grader_reject: reason,
            star_count: row.stars,
            hfr: row.hfr,
            eccentricity: row.ecc,
            altitude_deg: Some(row.alt),
            azimuth_deg: Some(row.az),
            pier_side: Some(row.pier.clone()),
            solve: row.solve.clone(),
            target_ra_deg: None,
            target_dec_deg: None,
            field_short_side_arcmin: None,
            background_adu: None,
            guide_rms: None,
            guiding_lost: false,
            mount_not_tracking: false,
        };
        let verdict = watch.observe(&obs);
        for action in verdict.actions {
            if let WatchAction::Probe { .. } = action {
                if let Some(WatchAction::Obstruction { .. }) = watch.probe_result(true) {
                    confirmations.push((row.id, watch.confirm_before_ending()));
                }
            }
        }
    }
    assert_eq!(
        confirmations.first(),
        Some(&(691, false)),
        "{confirmations:?}"
    );
    let ends = confirmations.iter().find(|(_, end)| *end);
    assert!(
        ends.is_some_and(|(id, _)| *id > 693),
        "the second confirmation needs a new run of frames: {confirmations:?}"
    );
}

fn drift_frame(offset_arcsec: f64) -> FrameObservation {
    let mut obs = observation(&rows()[0], None);
    obs.solve = SolveOutcome::Solved {
        ra_deg: TARGET_RA_DEG,
        dec_deg: TARGET_DEC_DEG + offset_arcsec / 3600.0,
        pixel_scale_arcsec: 0.79,
        rotation_deg: 0.0,
    };
    obs
}

#[test]
fn first_solved_frame_is_the_fixed_reference_and_recenter_destination() {
    let mut watch = FrameWatch::new(detecting());
    let mut failed = drift_frame(0.0);
    failed.solve = SolveOutcome::Failed;
    assert_eq!(watch.observe(&failed).offset_arcmin, None);
    // Deliberately away from the catalog center: the first frame defines
    // framing, so that initial offset must not cause a correction.
    let first = drift_frame(120.0);
    let initial = watch.observe(&first);
    assert!(!initial.off_target);
    assert!(initial.offset_arcmin.unwrap() < 1e-6);
    for drift in [10.0, 20.0, 29.0] {
        let v = watch.observe(&drift_frame(120.0 + drift));
        assert!(!v.off_target);
        assert!((v.offset_arcmin.unwrap() * 60.0 - drift).abs() < 1e-4);
    }
    let v = watch.observe(&drift_frame(151.0));
    assert!(v.off_target);
    assert!(
        matches!(v.actions.as_slice(), [WatchAction::Recenter { ra_deg, dec_deg, .. }]
        if (*ra_deg - TARGET_RA_DEG).abs() < 1e-9
        && (*dec_deg - (TARGET_DEC_DEG + 120.0 / 3600.0)).abs() < 1e-9)
    );

    watch.recentered(first.exposure_started_secs + 1.0);
    let mut later = drift_frame(151.0);
    later.filter = Some("R".into());
    later.pier_side = Some("East".into());
    // A frame already exposing during the correction is assessed, but
    // cannot request another correction.
    assert!(watch.observe(&later).actions.is_empty());
    later.exposure_started_secs += 300.0;
    assert!(
        watch.observe(&later).off_target,
        "recentering, filters and flips must not reset the reference"
    );
    assert_eq!(watch.observe(&first).offset_arcmin, initial.offset_arcmin);
}

#[test]
fn angular_limit_distinguishes_small_drift_and_respects_disable() {
    for (offset_arcsec, limit_arcsec, expected) in [
        (29.0, 30.0, false),
        (31.0, 30.0, true),
        (120.0, 30.0, true),
        (120.0, 180.0, false),
        (120.0, 0.0, false),
    ] {
        let config = FrameWatchConfig {
            drift_limit_arcsec: Some(limit_arcsec),
            ..detecting()
        };
        let mut watch = FrameWatch::new(config);
        watch.observe(&drift_frame(15.0));
        let v = watch.observe(&drift_frame(15.0 + offset_arcsec));
        assert_eq!(
            v.off_target, expected,
            "offset {offset_arcsec}, limit {limit_arcsec}"
        );
        assert_eq!(
            v.actions
                .iter()
                .any(|a| matches!(a, WatchAction::Recenter { .. })),
            expected
        );
        assert!(
            (v.offset_arcmin.unwrap() * 60.0 - offset_arcsec).abs() < 1e-4,
            "drift is still measured when recentering is disabled"
        );
    }
}

/// Finding 40 of 2026-12-16: R_0001, G_0001 to G_0004 and B_0001 of M42 were
/// marked Off target 1.2 to 1.3 arcmin from the first frame with the drift
/// limit at 30 arcsec, about 3% of a 45 arcmin field. By default a frame past
/// the recenter limit still stops counting; with an exclusion limit in percent
/// of the field the run recenters and keeps the frame.
#[test]
fn a_frame_a_few_percent_of_the_field_off_is_recentered_and_kept_with_an_exclusion_limit() {
    // The M42 frames: 3520 px on the short side at 0.77 arcsec/px.
    let m42_frame = |offset_arcsec: f64| {
        let mut obs = drift_frame(offset_arcsec);
        obs.field_short_side_arcmin = Some(3520.0 * 0.77 / 60.0);
        obs
    };
    let observe = |config: FrameWatchConfig| {
        let mut watch = FrameWatch::new(config);
        watch.observe(&m42_frame(0.0));
        watch.observe(&m42_frame(72.0))
    };

    let today = observe(FrameWatchConfig {
        drift_limit_arcsec: Some(30.0),
        ..detecting()
    });
    assert!(today.off_target);
    assert!(
        today
            .exclusion_reason
            .as_deref()
            .is_some_and(|r| r.starts_with(OFF_TARGET_PREFIX) && r.contains("limit 0.5 arcmin")),
        "{today:?}"
    );

    let five_percent = observe(FrameWatchConfig {
        drift_limit_arcsec: Some(30.0),
        exclude_offset_percent: 5.0,
        ..detecting()
    });
    assert!(five_percent.off_target, "the run still recenters");
    assert!(five_percent
        .actions
        .iter()
        .any(|a| matches!(a, WatchAction::Recenter { .. })));
    assert_eq!(five_percent.exclusion_reason, None, "and the frame counts");

    // Past the exclusion limit (5% of 45.2 arcmin is 2.3 arcmin) it stops
    // counting, recentering on or off.
    for drift_limit_arcsec in [Some(30.0), Some(0.0)] {
        let mut watch = FrameWatch::new(FrameWatchConfig {
            drift_limit_arcsec,
            exclude_offset_percent: 5.0,
            ..detecting()
        });
        watch.observe(&m42_frame(0.0));
        let far = watch.observe(&m42_frame(150.0));
        assert!(
            far.exclusion_reason
                .as_deref()
                .is_some_and(|r| r.contains("limit 2.3 arcmin")),
            "{far:?}"
        );
    }
}

#[test]
fn references_are_separate_per_target_and_survive_revisiting() {
    let mut watch = FrameWatch::new(detecting());
    let mut a = drift_frame(0.0);
    a.target_id = Some("panel-a".into());
    watch.observe(&a);
    let mut b = drift_frame(120.0);
    b.target_id = Some("panel-b".into());
    assert!(!watch.observe(&b).off_target);
    let mut returning = drift_frame(60.0);
    returning.target_id = a.target_id.clone();
    assert!(watch.observe(&returning).off_target);
    assert!(!watch.observe(&b).off_target);
    // A new run gets a fresh reference.
    let mut next_run = FrameWatch::new(detecting());
    assert!(!next_run.observe(&returning).off_target);
}

/// The grader's trail check rejects frames whose stars the detector reads as
/// round; the watch takes that reject as trailed stars all the same.
#[test]
fn a_frame_rejected_as_trailed_reads_as_trailed_though_its_stars_measure_round() {
    let frame = |grader_reject| FrameObservation {
        save_path: "trailed".to_string(),
        target_id: None,
        target_name: Some("NGC0891".to_string()),
        filter: Some("L".to_string()),
        exposure_secs: 120.0,
        exposure_started_secs: 0.0,
        grader_reject,
        star_count: Some(1500),
        hfr: Some(2.0),
        eccentricity: Some(0.5),
        altitude_deg: Some(60.0),
        azimuth_deg: Some(280.0),
        pier_side: Some("East".to_string()),
        solve: SolveOutcome::NotAttempted,
        target_ra_deg: Some(TARGET_RA_DEG),
        target_dec_deg: Some(TARGET_DEC_DEG),
        field_short_side_arcmin: Some(FIELD_SHORT_SIDE_ARCMIN),
        background_adu: None,
        guide_rms: None,
        guiding_lost: false,
        mount_not_tracking: false,
    };
    let trailed = frame(Some(RejectReason::Trailed {
        length_px: 24.5,
        width_px: 2.1,
        axis_ratio: 11.7,
    }));
    assert_eq!(
        FrameWatch::new(detecting())
            .observe(&trailed)
            .degraded
            .as_deref(),
        Some("the last frame's stars were trailed")
    );
    let soft = frame(Some(RejectReason::HfrAboveLimit {
        hfr: 4.0,
        limit: 3.0,
    }));
    assert_eq!(FrameWatch::new(detecting()).observe(&soft).degraded, None);
}

/// Finding 39: the 22:19 autofocus sweep ran unguided and left the field
/// 1.3 arcmin (78") from the first frame; guiding then held it there. Against
/// the 30" limit every later frame was off target and the run recentered.
/// With the rebaseline on, the first solved frame after the autofocus is the
/// new reference, and drift from there is judged as before.
#[test]
fn the_first_frame_after_an_autofocus_can_be_the_new_drift_reference() {
    let at = |started_secs: f64, offset_arcsec: f64| {
        let mut obs = drift_frame(offset_arcsec);
        obs.exposure_started_secs = started_secs;
        obs
    };
    let field_night = |rebaseline: bool| {
        let mut watch = FrameWatch::new(FrameWatchConfig {
            drift_limit_arcsec: Some(30.0),
            rebaseline_after_autofocus: rebaseline,
            ..detecting()
        });
        watch.observe(&at(0.0, 0.0));
        watch.autofocus_finished(400.0);
        (
            watch.observe(&at(410.0, 78.0)),
            watch.observe(&at(520.0, 78.0 + 31.0)),
        )
    };

    let (after_sweep, later) = field_night(false);
    assert!(after_sweep.off_target, "off by default, as on the night");
    assert!(later.off_target);

    let (after_sweep, later) = field_night(true);
    assert!(
        !after_sweep.off_target && after_sweep.offset_arcmin.unwrap() < 1e-6,
        "the first frame after the sweep is the reference: {:?}",
        after_sweep.offset_arcmin
    );
    assert!(
        later.off_target,
        "31\" of drift past the new reference is still caught: {:?}",
        later.offset_arcmin
    );
}

/// Only a frame that began after the autofocus can be the new reference: one
/// saved late from before the sweep is still judged against the old one.
#[test]
fn a_frame_from_before_the_autofocus_does_not_rebaseline() {
    let mut watch = FrameWatch::new(FrameWatchConfig {
        drift_limit_arcsec: Some(30.0),
        rebaseline_after_autofocus: true,
        ..detecting()
    });
    let mut first = drift_frame(0.0);
    first.exposure_started_secs = 0.0;
    watch.observe(&first);
    watch.autofocus_finished(400.0);
    let mut before = drift_frame(10.0);
    before.exposure_started_secs = 300.0;
    let v = watch.observe(&before);
    assert!((v.offset_arcmin.unwrap() * 60.0 - 10.0).abs() < 1e-4);
}
