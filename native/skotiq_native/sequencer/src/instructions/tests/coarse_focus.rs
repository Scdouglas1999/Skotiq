//! Coarse focus from out-of-focus rings, on a rig whose frames are drawn from
//! where the focuser is.
//!
//! The rig is the one of 2026-12-16: 1016 mm at f/4.1 with a central
//! obstruction, 3.8 µm pixels, focus at 69970 and rings about 256 px across
//! at 50000, so 0.0128 px per step. Near focus the frame holds round stars
//! that blur with distance; far from it, rings of the size the optics give.

use super::*;

const FOCUS: i32 = 69_970;
const PX_PER_STEP: f64 = 256.0 / (FOCUS - 50_000) as f64;
const WIDTH: u32 = 1600;
const HEIGHT: u32 = 1200;
/// Below this the defocused star is drawn as a blurred star, above it as a
/// ring.
const RING_FROM_PX: f64 = 20.0;

/// A deterministic noise sequence, so every frame is the same at a position.
fn noise(seed: u64) -> impl FnMut() -> f64 {
    let mut state = seed | 1;
    move || {
        state ^= state << 13;
        state ^= state >> 7;
        state ^= state << 17;
        // Sum of four uniforms: near Gaussian, unit spread.
        let mut sum = 0.0;
        for shift in [0, 16, 32, 48] {
            sum += ((state >> shift) & 0xFFFF) as f64 / 65_535.0;
        }
        (sum - 2.0) * 3.0_f64.sqrt()
    }
}

/// Six out-of-focus stars `diameter` px across, the central obstruction 35%
/// of it, their light spread so a ring 250 px across sits 40 ADU over the
/// sky: under the 20 ADU noise per pixel only as a whole.
fn ring_frame(diameter: f64, seed: u64) -> ImageData {
    let mut light = vec![1000.0_f64; (WIDTH * HEIGHT) as usize];
    let level = (40.0 * (250.0 / diameter).powi(2)).min(30_000.0);
    let outer = diameter / 2.0;
    let inner = 0.35 * outer;
    for (cx, cy) in [
        (350.0, 330.0),
        (800.0, 300.0),
        (1250.0, 350.0),
        (380.0, 870.0),
        (820.0, 900.0),
        (1240.0, 860.0),
    ] {
        let reach = outer.ceil() as i64 + 1;
        for y in (cy as i64 - reach)..=(cy as i64 + reach) {
            for x in (cx as i64 - reach)..=(cx as i64 + reach) {
                if x < 0 || y < 0 || x >= i64::from(WIDTH) || y >= i64::from(HEIGHT) {
                    continue;
                }
                let r = ((x as f64 - cx).powi(2) + (y as f64 - cy).powi(2)).sqrt();
                if r <= outer && r >= inner {
                    light[y as usize * WIDTH as usize + x as usize] += level;
                }
            }
        }
    }
    let mut gauss = noise(seed);
    let data = light
        .into_iter()
        .map(|value| (value + 20.0 * gauss()).round().clamp(0.0, 65_535.0) as u16)
        .collect();
    ImageData {
        width: WIDTH,
        height: HEIGHT,
        data,
        bits_per_pixel: 16,
        metadata: skotiq_device::ImageMetadata {
            exposure_time: 8.0,
            ..Default::default()
        },
        ..Default::default()
    }
}

/// Twenty-five round stars of Gaussian `sigma`.
fn star_frame(sigma: f64, seed: u64) -> ImageData {
    let mut light = vec![1000.0_f64; (WIDTH * HEIGHT) as usize];
    for i in 0..25 {
        let cx = 300.0 + 250.0 * f64::from(i % 5);
        let cy = 200.0 + 200.0 * f64::from(i / 5);
        let reach = (4.0 * sigma).ceil() as i64;
        for y in (cy as i64 - reach)..=(cy as i64 + reach) {
            for x in (cx as i64 - reach)..=(cx as i64 + reach) {
                let r2 = (x as f64 - cx).powi(2) + (y as f64 - cy).powi(2);
                light[y as usize * WIDTH as usize + x as usize] +=
                    20_000.0 * (-r2 / (2.0 * sigma * sigma)).exp();
            }
        }
    }
    let mut gauss = noise(seed);
    let data = light
        .into_iter()
        .map(|value| (value + 20.0 * gauss()).round().clamp(0.0, 65_535.0) as u16)
        .collect();
    ImageData {
        width: WIDTH,
        height: HEIGHT,
        data,
        bits_per_pixel: 16,
        metadata: skotiq_device::ImageMetadata {
            exposure_time: 8.0,
            ..Default::default()
        },
        ..Default::default()
    }
}

/// Sky and noise only.
fn blank_frame(seed: u64) -> ImageData {
    let mut gauss = noise(seed);
    ImageData {
        data: (0..WIDTH * HEIGHT)
            .map(|_| (1000.0 + 20.0 * gauss()).round() as u16)
            .collect(),
        ..star_frame(1.4, seed)
    }
}

/// The frame at `position` with focus at `focus`.
fn frame_at(position: i32, focus: i32) -> ImageData {
    let diameter = f64::from((position - focus).abs()) * PX_PER_STEP;
    let seed = position.unsigned_abs().into();
    if diameter >= RING_FROM_PX {
        ring_frame(diameter, seed)
    } else {
        star_frame(1.4 + f64::from((position - focus).abs()) / 150.0, seed)
    }
}

fn newtonian(start: i32, focus: i32) -> ScriptedDomeRotatorOps {
    ScriptedDomeRotatorOps::new()
        .with_pixel_size_um(3.8)
        .with_focus_model(start, Box::new(move |position| frame_at(position, focus)))
}

struct Run {
    result: InstructionResult,
    position: i32,
    notices: Vec<String>,
    exposures: u32,
}

async fn autofocus(ops: ScriptedDomeRotatorOps, attempts: u32) -> Run {
    let ops = Arc::new(ops);
    let mut ctx = pointing_ctx(ops.clone(), "NGC0891", (2.375, 42.35)).await;
    ctx.run.rig.focuser_id = Some("foc-1".to_string());
    ctx.run.identity.telescope_focal_length_mm = Some(1016.0);
    ctx.run.identity.telescope_aperture_mm = Some(250.0);
    ctx.run.device_retry = crate::instructions::DeviceRetryHandle::default();
    let (tx, mut rx) = tokio::sync::broadcast::channel(256);
    ctx.run.event_tx = Some(tx);
    let config = AutofocusConfig {
        number_of_attempts: attempts,
        exposure_duration: 0.01,
        step_size: 100,
        steps_out: 4,
        exposures_per_point: 1,
        focuser_settle_time_ms: 0,
        ..Default::default()
    };
    let pause = crate::node::context::PauseGate::default();
    let result = execute_autofocus_attempts(&config, &ctx, None, &pause).await;
    let position = ops.focuser_get_position("foc-1").await.unwrap();
    let mut notices = Vec::new();
    while let Ok(event) = rx.try_recv() {
        if let crate::executor::ExecutorEvent::NoticedWarning { message, .. } = event {
            notices.push(message);
        }
    }
    Run {
        result,
        position,
        notices,
        exposures: ops.camera_exposure_calls.load(Ordering::SeqCst),
    }
}

/// The frames of 2026-12-16 at 50000 showed rings and no stars, and the
/// sweep there could only fail. The rings' size leads the focuser to focus,
/// 20000 steps away, and the sweep finds it, within the one attempt.
#[tokio::test(start_paused = true)]
async fn rings_20000_steps_out_lead_the_focuser_to_focus() {
    let run = autofocus(newtonian(50_000, FOCUS), 1).await;

    assert_eq!(
        run.result.status,
        NodeStatus::Success,
        "{:?}",
        run.result.message
    );
    assert!(
        (run.position - FOCUS).abs() <= 100,
        "landed at {}, focus is at {FOCUS}",
        run.position
    );
    let told: Vec<_> = run
        .notices
        .iter()
        .filter(|notice| notice.contains("rings"))
        .collect();
    assert_eq!(told.len(), 1, "{:?}", run.notices);
    assert!(
        told[0].contains("at position 49600") && told[0].contains("the sweep starts there"),
        "{}",
        told[0]
    );
    assert!(
        run.exposures < 30,
        "{} exposures: coarse focus costs a few frames, not sweeps",
        run.exposures
    );
}

/// Rings measured larger the farther out they are, as overlapping rings on a
/// crowded field read: 15000 steps out the probe's scale is twice the scale
/// near focus, the first move stops short, and the readings after it find
/// focus.
#[tokio::test(start_paused = true)]
async fn rings_whose_scale_changes_with_distance_are_still_followed() {
    let ops = ScriptedDomeRotatorOps::new()
        .with_pixel_size_um(3.8)
        .with_focus_model(
            55_000,
            Box::new(|position| {
                let steps = f64::from((position - FOCUS).abs());
                let diameter = steps * PX_PER_STEP * (1.0 + steps / 30_000.0);
                if diameter >= RING_FROM_PX {
                    ring_frame(diameter, position.unsigned_abs().into())
                } else {
                    frame_at(position, FOCUS)
                }
            }),
        );
    let run = autofocus(ops, 1).await;

    assert_eq!(
        run.result.status,
        NodeStatus::Success,
        "{:?} {:?}",
        run.result.message,
        run.notices
    );
    assert!(
        (run.position - FOCUS).abs() <= 100,
        "landed at {}",
        run.position
    );
}

/// Focus on the other side: the probe's rings grow, so the focuser turns
/// back.
#[tokio::test(start_paused = true)]
async fn rings_on_the_far_side_of_focus_turn_the_focuser_back() {
    let run = autofocus(
        newtonian(90_000, FOCUS).with_focuser_travel(100_000, None),
        1,
    )
    .await;

    assert_eq!(
        run.result.status,
        NodeStatus::Success,
        "{:?}",
        run.result.message
    );
    assert!(
        (run.position - FOCUS).abs() <= 100,
        "landed at {}",
        run.position
    );
}

/// The ZWO EAF states 8 µm a step; on this focuser it moved 0.2 µm. The
/// stated figure only sizes the first probe, so focus is still found, and
/// the operator is told what the focuser really moved.
#[tokio::test(start_paused = true)]
async fn a_stated_step_size_forty_times_too_large_still_finds_focus() {
    let run = autofocus(
        newtonian(50_000, FOCUS).with_focuser_travel(100_000, Some(8.0)),
        1,
    )
    .await;

    assert_eq!(
        run.result.status,
        NodeStatus::Success,
        "{:?}",
        run.result.message
    );
    assert!(
        (run.position - FOCUS).abs() <= 100,
        "landed at {}",
        run.position
    );
    let told = run
        .notices
        .iter()
        .find(|notice| notice.contains("rings"))
        .expect("the operator is told");
    assert!(
        told.contains("0.20 µm per step; the focuser states 8.00 µm"),
        "{told}"
    );
}

/// Focus beyond the focuser's travel: the focuser goes back where it was,
/// the operator is told, and the sweep runs there as it did before coarse
/// focus, whatever it makes of the rings.
#[tokio::test(start_paused = true)]
async fn focus_beyond_the_travel_is_not_followed() {
    let run = autofocus(
        newtonian(50_000, FOCUS).with_focuser_travel(60_000, None),
        1,
    )
    .await;

    assert!(
        (run.position - 50_000).abs() <= 400,
        "the sweep ran around where the focuser was: {}",
        run.position
    );
    let told = run
        .notices
        .iter()
        .find(|notice| notice.contains("rings"))
        .expect("the operator is told");
    assert!(
        told.contains("outside the focuser's travel")
            && told.contains("back at 50000")
            && told.contains("the sweep runs as it would have"),
        "{told}"
    );
}

/// Rings whose size does not follow the focuser (a stuck drawtube, a
/// focuser not in the light path) are not chased.
#[tokio::test(start_paused = true)]
async fn rings_that_do_not_change_size_are_not_chased() {
    let ops = ScriptedDomeRotatorOps::new()
        .with_pixel_size_um(3.8)
        .with_focus_model(
            50_000,
            Box::new(|position| ring_frame(250.0, position as u64)),
        );
    let run = autofocus(ops, 1).await;

    assert_eq!(run.result.status, NodeStatus::Failure);
    assert_eq!(run.position, 50_000);
    assert!(
        run.notices
            .iter()
            .any(|notice| notice.contains("did not change with the focuser's position")),
        "{:?}",
        run.notices
    );
}

/// A starless frame without rings (cloud, a closed cover) is the sweep's
/// failure as before, with nothing said about rings.
#[tokio::test(start_paused = true)]
async fn a_frame_without_stars_or_rings_fails_as_before() {
    let ops = ScriptedDomeRotatorOps::new()
        .with_pixel_size_um(3.8)
        .with_focus_model(50_000, Box::new(|position| blank_frame(position as u64)));
    let run = autofocus(ops, 1).await;

    assert_eq!(run.result.status, NodeStatus::Failure);
    assert_eq!(run.position, 50_000);
    assert!(
        run.notices.iter().all(|notice| !notice.contains("rings")),
        "{:?}",
        run.notices
    );
}

/// Near focus a sweep is as it was: no frame is searched for rings and no
/// coarse move is made.
#[tokio::test(start_paused = true)]
async fn a_sweep_near_focus_is_unchanged() {
    let run = autofocus(newtonian(FOCUS + 150, FOCUS), 1).await;

    assert_eq!(
        run.result.status,
        NodeStatus::Success,
        "{:?}",
        run.result.message
    );
    assert!(run.notices.iter().all(|notice| !notice.contains("rings")));
    assert!(
        (run.position - FOCUS).abs() <= 100,
        "landed at {}",
        run.position
    );
}
