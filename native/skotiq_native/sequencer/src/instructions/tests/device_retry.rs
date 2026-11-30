//! Camera and filter-wheel retries (`instructions::device_retry`).
//!
//! The simulator night soak lost whole runs to a single failed download and a
//! single failed wheel move. These pin the retry: a transient fault is retried
//! under the operator's budget, the frame or filter lands, nothing is written
//! twice; a fault that cannot clear is not retried; zero retries is a
//! single attempt; Stop during the wait between attempts stops at once.

use super::*;

const DOWNLOAD_ERROR: &str =
    "Failed to download image: Injected simulator fault: the driver reported a failure";
const WHEEL_ERROR: &str =
    "Set position failed: Injected simulator fault: the driver reported a failure";

async fn retrying_ctx(
    ops: Arc<ScriptedDomeRotatorOps>,
    policy: DeviceRetryPolicy,
) -> (
    InstructionContext,
    tokio::sync::broadcast::Receiver<crate::executor::ExecutorEvent>,
    std::path::PathBuf,
) {
    let mut ctx = ctx_with_ops(ops).await;
    let dir = std::env::temp_dir().join(format!("sk-device-retry-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&dir).expect("temp dir");
    ctx.run.rig.save_path = Some(dir.clone());
    ctx.run.device_retry = DeviceRetryHandle::new(policy);
    let (tx, rx) = tokio::sync::broadcast::channel(64);
    ctx.run.event_tx = Some(tx);
    (ctx, rx, dir)
}

fn darks(count: u32) -> ExposureConfig {
    ExposureConfig {
        count,
        duration_secs: 0.0,
        frame_type: crate::FrameType::Dark,
        ..ExposureConfig::default()
    }
}

fn retry_warnings(
    events: &mut tokio::sync::broadcast::Receiver<crate::executor::ExecutorEvent>,
) -> Vec<String> {
    let mut warnings = Vec::new();
    while let Ok(event) = events.try_recv() {
        if let crate::executor::ExecutorEvent::Warning { message }
        | crate::executor::ExecutorEvent::NoticedWarning { message, .. } = event
        {
            warnings.push(message);
        }
    }
    warnings
}

#[tokio::test(start_paused = true)]
async fn a_failed_download_retries_the_frame_and_the_burst_completes() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().failing_exposures(&[DOWNLOAD_ERROR]));
    let (ctx, mut events, dir) = retrying_ctx(ops.clone(), DeviceRetryPolicy::default()).await;

    let result = expose_burst(&darks(3), &ctx, |_, _, _| {}).await;
    let _ = std::fs::remove_dir_all(&dir);

    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert_eq!(
        ops.camera_exposure_calls.load(Ordering::SeqCst),
        4,
        "frame 1 is exposed again after its failed download"
    );
    let saved = ops.saved_frame_paths.lock().unwrap().clone();
    assert_eq!(
        saved.len(),
        3,
        "one file per frame and none for the failed attempt: {saved:?}"
    );
    let distinct: std::collections::HashSet<_> = saved.iter().collect();
    assert_eq!(distinct.len(), 3, "no frame is written twice: {saved:?}");
    let contexts = ops.saved_frame_contexts.lock().unwrap().clone();
    let numbers: Vec<_> = contexts.iter().map(|c| c.frame_index).collect();
    assert_eq!(numbers, vec![1, 2, 3], "the retried frame keeps its number");

    let warnings = retry_warnings(&mut events);
    assert_eq!(warnings.len(), 1, "{warnings:?}");
    assert!(
        warnings[0].contains("Camera failed on frame 1/3")
            && warnings[0].contains(DOWNLOAD_ERROR)
            && warnings[0].contains("Retrying in 2 s (retry 1 of 3)"),
        "the operator is told what failed and that it is being retried: {}",
        warnings[0]
    );
}

/// The rig, 2026-11-16: after the camera's USB path dropped for 4 s the
/// camera kept answering status reads while every exposure failed, and the
/// run spent its retries on the broken session and failed. The retry
/// reopens the camera once, says so, and the frame lands.
#[tokio::test(start_paused = true)]
async fn a_broken_camera_session_is_reopened_before_the_retry() {
    const FAILED: &str =
        "Failed to check exposure status: SDK error: ZWO camera reported a failed exposure";
    let ops = Arc::new(ScriptedDomeRotatorOps::new().with_broken_camera_session(FAILED));
    let (ctx, mut events, dir) = retrying_ctx(ops.clone(), DeviceRetryPolicy::default()).await;

    let started = tokio::time::Instant::now();
    let result = expose_burst(&darks(2), &ctx, |_, _, _| {}).await;
    let waited = started.elapsed();
    let _ = std::fs::remove_dir_all(&dir);

    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert_eq!(ops.camera_reopens.load(Ordering::SeqCst), 1);
    assert_eq!(
        ops.camera_exposure_calls.load(Ordering::SeqCst),
        3,
        "frame 1 fails once, then both frames land on the reopened camera"
    );
    assert_eq!(ops.saved_frame_paths.lock().unwrap().len(), 2);
    assert_eq!(waited.as_secs(), 2, "one retry, after the 2 s backoff");
    let warnings = retry_warnings(&mut events);
    assert_eq!(warnings.len(), 1, "{warnings:?}");
    assert!(
        warnings[0].contains("Camera failed on frame 1/2")
            && warnings[0].contains(FAILED)
            && warnings[0]
                .contains("Reopened the camera; retrying in 2 s (reopen 1 of 5 that do not count"),
        "the warning says the camera was reopened: {}",
        warnings[0]
    );
}

/// Rig, 2026-11-16 03:36: the power box link kept flapping, the same frame
/// broke the session again after its one reopen, and the frame used its
/// retries on the broken session. Every broken-session failure reopens
/// the camera, and a reopen that works does not use a retry.
#[tokio::test(start_paused = true)]
async fn a_flapping_camera_link_is_reopened_each_time_without_using_the_retries() {
    let ops = Arc::new(
        ScriptedDomeRotatorOps::new()
            .with_broken_camera_session("ZWO camera reported a failed exposure")
            .flapping_camera_session(3),
    );
    let (ctx, mut events, dir) = retrying_ctx(ops.clone(), DeviceRetryPolicy::default()).await;

    let result = expose_burst(&darks(1), &ctx, |_, _, _| {}).await;
    let _ = std::fs::remove_dir_all(&dir);

    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert_eq!(ops.camera_reopens.load(Ordering::SeqCst), 4);
    assert_eq!(ops.camera_exposure_calls.load(Ordering::SeqCst), 5);
    let warnings = retry_warnings(&mut events);
    assert_eq!(warnings.len(), 4, "{warnings:?}");
    assert!(
        warnings.iter().all(|w| w.contains("Reopened the camera")),
        "{warnings:?}"
    );
}

/// The free reopens are capped: a link that never holds still ends the
/// frame, after the free reopens and the counted retries.
#[tokio::test(start_paused = true)]
async fn a_camera_link_that_never_holds_still_ends_the_frame() {
    let ops = Arc::new(
        ScriptedDomeRotatorOps::new()
            .with_broken_camera_session("ZWO camera reported a failed exposure")
            .flapping_camera_session(100),
    );
    let (ctx, mut events, dir) = retrying_ctx(ops.clone(), DeviceRetryPolicy::default()).await;

    let result = expose_burst(&darks(1), &ctx, |_, _, _| {}).await;
    let _ = std::fs::remove_dir_all(&dir);

    assert_eq!(result.status, NodeStatus::Failure);
    assert_eq!(
        ops.camera_exposure_calls.load(Ordering::SeqCst),
        1 + FREE_REOPENS_PER_OPERATION + 3,
        "the free reopens, then the three counted retries"
    );
    assert_eq!(retry_warnings(&mut events).len(), 8);
}

#[tokio::test(start_paused = true)]
async fn camera_retries_exhausted_fail_the_burst_as_before() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().failing_exposures(&[DOWNLOAD_ERROR; 4]));
    let (ctx, mut events, dir) = retrying_ctx(ops.clone(), DeviceRetryPolicy::default()).await;

    let started = tokio::time::Instant::now();
    let result = expose_burst(&darks(2), &ctx, |_, _, _| {}).await;
    let waited = started.elapsed();
    let _ = std::fs::remove_dir_all(&dir);

    assert_eq!(result.status, NodeStatus::Failure);
    assert_eq!(
        result.message.as_deref(),
        Some(format!("Exposure failed: {DOWNLOAD_ERROR} (after 3 retries)").as_str())
    );
    assert_eq!(ops.camera_exposure_calls.load(Ordering::SeqCst), 4);
    assert!(ops.saved_frame_paths.lock().unwrap().is_empty());
    assert_eq!(retry_warnings(&mut events).len(), 3);
    assert_eq!(
        waited.as_secs(),
        2 + 5 + 10,
        "the backoff is 2 s, 5 s, 10 s"
    );
}

#[tokio::test(start_paused = true)]
async fn zero_camera_retries_is_a_single_attempt() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().failing_exposures(&[DOWNLOAD_ERROR]));
    let (ctx, mut events, dir) = retrying_ctx(
        ops.clone(),
        DeviceRetryPolicy {
            camera_retries: 0,
            filter_wheel_retries: 3,
        },
    )
    .await;

    let result = expose_burst(&darks(2), &ctx, |_, _, _| {}).await;
    let _ = std::fs::remove_dir_all(&dir);

    assert_eq!(result.status, NodeStatus::Failure);
    assert_eq!(
        result.message.as_deref(),
        Some(format!("Exposure failed: {DOWNLOAD_ERROR}").as_str()),
        "the message is exactly what it was before retries existed"
    );
    assert_eq!(ops.camera_exposure_calls.load(Ordering::SeqCst), 1);
    assert!(retry_warnings(&mut events).is_empty());
}

/// A context with no run behind it (an Imaging-tab capture, a wizard) keeps
/// the single attempt.
#[tokio::test(start_paused = true)]
async fn a_context_outside_a_run_does_not_retry() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().failing_exposures(&[DOWNLOAD_ERROR]));
    let ctx = ctx_with_ops(ops.clone()).await;
    assert_eq!(
        ctx.run.device_retry.get(),
        DeviceRetryPolicy::SINGLE_ATTEMPT
    );

    let result = expose_burst(&darks(1), &ctx, |_, _, _| {}).await;

    assert_eq!(result.status, NodeStatus::Failure);
    assert_eq!(ops.camera_exposure_calls.load(Ordering::SeqCst), 1);
}

#[tokio::test(start_paused = true)]
async fn a_disconnected_camera_is_left_to_disconnect_recovery() {
    // What the INDI client says when its server went away mid-run: no "not
    // connected" anywhere in the words, a lost device all the same.
    let error = DeviceError::NotConnected {
        device: crate::device_ops::DeviceKind::Camera,
        message: "Channel closed: Failed to send INDI command to 127.0.0.1:7624: channel \
                  closed. The connection may have been lost."
            .to_string(),
    };
    let ops = Arc::new(ScriptedDomeRotatorOps::new().failing_exposures(&[error]));
    let (ctx, mut events, dir) = retrying_ctx(ops.clone(), DeviceRetryPolicy::default()).await;

    let result = expose_burst(&darks(1), &ctx, |_, _, _| {}).await;
    let _ = std::fs::remove_dir_all(&dir);

    assert_eq!(result.status, NodeStatus::Failure);
    assert_eq!(
        ops.camera_exposure_calls.load(Ordering::SeqCst),
        1,
        "retrying a call to a device that is gone cannot work; the disconnect \
         recovery reconnects it and re-runs the node"
    );
    assert_eq!(
        result.setback(),
        Some(Setback::Disconnected),
        "the failure must be a disconnect so recovery picks it up: {:?}",
        result.message
    );
    assert!(retry_warnings(&mut events).is_empty());
}

/// The kind of failure decides, not its words: a driver fault that happens to
/// say "not connected" is retried like any other fault.
#[tokio::test(start_paused = true)]
async fn words_alone_do_not_make_a_disconnect() {
    let ops =
        Arc::new(ScriptedDomeRotatorOps::new().failing_exposures(&["Camera is not connected"]));
    let (ctx, _events, dir) = retrying_ctx(ops.clone(), DeviceRetryPolicy::default()).await;

    let result = expose_burst(&darks(1), &ctx, |_, _, _| {}).await;
    let _ = std::fs::remove_dir_all(&dir);

    assert_eq!(result.status, NodeStatus::Success);
    assert_eq!(ops.camera_exposure_calls.load(Ordering::SeqCst), 2);
}

#[tokio::test(start_paused = true)]
async fn a_frame_that_fails_image_validation_is_not_retried() {
    let error = DeviceError::InvalidFrame("image is saturated".to_string());
    let ops = Arc::new(ScriptedDomeRotatorOps::new().failing_exposures(&[error]));
    let (ctx, _events, dir) = retrying_ctx(ops.clone(), DeviceRetryPolicy::default()).await;

    let result = expose_burst(&darks(1), &ctx, |_, _, _| {}).await;
    let _ = std::fs::remove_dir_all(&dir);

    assert_eq!(result.status, NodeStatus::Failure);
    assert_eq!(ops.camera_exposure_calls.load(Ordering::SeqCst), 1);
}

/// Stop while the retry waits returns at once, not after the backoff. Real
/// time, so the 2 s wait is genuinely in the way.
#[tokio::test]
async fn stop_during_the_retry_wait_returns_promptly() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().failing_exposures(&[DOWNLOAD_ERROR]));
    let (ctx, mut events, dir) = retrying_ctx(ops.clone(), DeviceRetryPolicy::default()).await;
    let cancel = ctx.cancellation_token.clone();

    let task = tokio::spawn(async move { expose_burst(&darks(2), &ctx, |_, _, _| {}).await });
    loop {
        match events.recv().await {
            Ok(
                crate::executor::ExecutorEvent::Warning { message }
                | crate::executor::ExecutorEvent::NoticedWarning { message, .. },
            ) if message.contains("Retrying in") => break,
            Ok(_) => {}
            Err(e) => panic!("no retry announced: {e}"),
        }
    }
    let stopped_at = std::time::Instant::now();
    cancel.store(true, Ordering::SeqCst);
    let result = tokio::time::timeout(Duration::from_secs(1), task)
        .await
        .expect("Stop must not wait out the backoff")
        .expect("task");
    let _ = std::fs::remove_dir_all(&dir);

    assert!(stopped_at.elapsed() < Duration::from_millis(500));
    assert_eq!(result.status, NodeStatus::Cancelled);
    assert_eq!(
        ops.camera_exposure_calls.load(Ordering::SeqCst),
        1,
        "no new attempt after Stop"
    );
}

#[tokio::test(start_paused = true)]
async fn a_failed_wheel_move_is_retried_and_the_filter_lands() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().failing_filter_moves(&[WHEEL_ERROR]));
    let (ctx, mut events, dir) = retrying_ctx(ops.clone(), DeviceRetryPolicy::default()).await;
    let config = FilterConfig {
        filter_name: "R".to_string(),
        filter_index: Some(2),
        timeout_secs: None,
    };

    let result = execute_filter_change(&config, &ctx, None).await;
    let _ = std::fs::remove_dir_all(&dir);

    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert_eq!(*ops.filter_moves.lock().unwrap(), vec![2, 2]);
    assert_eq!(ops.filter_position.load(Ordering::SeqCst), 2);
    let warnings = retry_warnings(&mut events);
    assert_eq!(warnings.len(), 1, "{warnings:?}");
    assert!(
        warnings[0].contains("Filter wheel failed moving to position 2"),
        "{}",
        warnings[0]
    );
}

/// Autofocus moves to its own filter, and back, through the same retry.
#[tokio::test(start_paused = true)]
async fn the_autofocus_filter_move_is_retried() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().failing_filter_moves(&[WHEEL_ERROR]));
    let (ctx, mut events, dir) = retrying_ctx(ops.clone(), DeviceRetryPolicy::default()).await;

    let result = move_autofocus_filter(&ctx, "R", 2, true).await;
    let _ = std::fs::remove_dir_all(&dir);

    assert_eq!(result, Ok(()));
    assert_eq!(*ops.filter_moves.lock().unwrap(), vec![2, 2]);
    assert_eq!(ops.filter_position.load(Ordering::SeqCst), 2);
    let warnings = retry_warnings(&mut events);
    assert_eq!(warnings.len(), 1, "{warnings:?}");
    assert!(
        warnings[0].contains("Filter wheel failed moving to position 2"),
        "{}",
        warnings[0]
    );
}

/// A wheel that accepts the move and never arrives is caught by the
/// position read-back timeout, and the move is commanded again.
#[tokio::test(start_paused = true)]
async fn a_stalled_wheel_times_out_and_the_move_is_retried() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().stalling_filter_moves(1));
    let (ctx, mut events, dir) = retrying_ctx(ops.clone(), DeviceRetryPolicy::default()).await;
    let config = FilterConfig {
        filter_name: "R".to_string(),
        filter_index: Some(2),
        timeout_secs: Some(5),
    };

    let result = execute_filter_change(&config, &ctx, None).await;
    let _ = std::fs::remove_dir_all(&dir);

    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert_eq!(*ops.filter_moves.lock().unwrap(), vec![2, 2]);
    let warnings = retry_warnings(&mut events);
    assert_eq!(warnings.len(), 1, "{warnings:?}");
    assert!(warnings[0].contains("timed out"), "{}", warnings[0]);
}

#[tokio::test(start_paused = true)]
async fn wheel_retries_exhausted_fail_the_change_as_before() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().failing_filter_moves(&[WHEEL_ERROR; 4]));
    let (ctx, _events, dir) = retrying_ctx(ops.clone(), DeviceRetryPolicy::default()).await;
    let config = FilterConfig {
        filter_name: "R".to_string(),
        filter_index: Some(2),
        timeout_secs: None,
    };

    let result = execute_filter_change(&config, &ctx, None).await;
    let _ = std::fs::remove_dir_all(&dir);

    assert_eq!(result.status, NodeStatus::Failure);
    assert_eq!(
        result.message.as_deref(),
        Some(format!("Filter change failed: {WHEEL_ERROR} (after 3 retries)").as_str())
    );
    assert_eq!(ops.filter_moves.lock().unwrap().len(), 4);
}

#[tokio::test(start_paused = true)]
async fn zero_wheel_retries_is_a_single_attempt() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().failing_filter_moves(&[WHEEL_ERROR]));
    let (ctx, _events, dir) = retrying_ctx(
        ops.clone(),
        DeviceRetryPolicy {
            camera_retries: 3,
            filter_wheel_retries: 0,
        },
    )
    .await;
    let config = FilterConfig {
        filter_name: "R".to_string(),
        filter_index: Some(2),
        timeout_secs: None,
    };

    let result = execute_filter_change(&config, &ctx, None).await;
    let _ = std::fs::remove_dir_all(&dir);

    assert_eq!(result.status, NodeStatus::Failure);
    assert_eq!(
        result.message.as_deref(),
        Some(format!("Filter change failed: {WHEEL_ERROR}").as_str())
    );
    assert_eq!(ops.filter_moves.lock().unwrap().len(), 1);
}

/// The capture loop's own per-burst filter set retries too.
#[tokio::test(start_paused = true)]
async fn the_burst_filter_set_is_retried() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().failing_filter_moves(&[WHEEL_ERROR]));
    let (ctx, _events, dir) = retrying_ctx(ops.clone(), DeviceRetryPolicy::default()).await;
    let config = ExposureConfig {
        filter: Some("R".to_string()),
        filter_index: Some(1),
        ..darks(1)
    };

    let result = expose_burst(&config, &ctx, |_, _, _| {}).await;
    let _ = std::fs::remove_dir_all(&dir);

    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert_eq!(*ops.filter_moves.lock().unwrap(), vec![1, 1]);
    assert_eq!(ops.saved_frame_paths.lock().unwrap().len(), 1);
}

/// The centering frame retries a failed download instead of failing Center.
#[tokio::test(start_paused = true)]
async fn the_centering_frame_retries_a_failed_download() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().failing_exposures(&[DOWNLOAD_ERROR]));
    let (mut ctx, _events, dir) = retrying_ctx(ops.clone(), DeviceRetryPolicy::default()).await;
    ctx.run.rig.mount_id = Some("mount-1".to_string());
    let config = CenterConfig {
        use_target_coords: false,
        custom_ra: Some(12.0),
        custom_dec: Some(45.0),
        max_attempts: 1,
        ..CenterConfig::default()
    };

    let result = execute_center(&config, &ctx, None).await;
    let _ = std::fs::remove_dir_all(&dir);

    assert_eq!(ops.camera_exposure_calls.load(Ordering::SeqCst), 2);
    assert!(
        !result
            .message
            .as_deref()
            .is_some_and(|m| m.contains("Failed to capture image")),
        "{:?}",
        result.message
    );
}

#[test]
fn faults_are_classified_by_whether_a_retry_can_help() {
    use crate::device_ops::DeviceKind;
    use DeviceFault::*;
    for (error, expected) in [
        (DeviceError::from(DOWNLOAD_ERROR), Transient),
        (
            DeviceError::Timeout("Image download on cam exceeded the 120s timeout".to_string()),
            Transient,
        ),
        (
            DeviceError::Cancelled("Exposure cancelled".to_string()),
            Cancelled,
        ),
        (
            DeviceError::NotConnected {
                device: DeviceKind::Camera,
                message: "Simulator device for 'camera.download' is not connected".to_string(),
            },
            Disconnected,
        ),
        (
            DeviceError::InvalidFrame("image is saturated".to_string()),
            Refused,
        ),
        (
            DeviceError::Rejected("Filter 'Hb' not found".to_string()),
            Refused,
        ),
        (
            DeviceError::unsupported("Camera subframes are not supported by this device backend"),
            Refused,
        ),
        (DeviceError::NO_GUIDER, Refused),
    ] {
        assert_eq!(classify_device_fault(&error), expected, "{error}");
    }
}

#[test]
fn the_policy_is_held_to_the_maximum() {
    let handle = DeviceRetryHandle::new(DeviceRetryPolicy {
        camera_retries: 50,
        filter_wheel_retries: 2,
    });
    assert_eq!(
        handle.get(),
        DeviceRetryPolicy {
            camera_retries: MAX_DEVICE_RETRIES,
            filter_wheel_retries: 2,
        }
    );
    assert_eq!(DeviceRetryPolicy::default().camera_retries, 3);
    assert_eq!(DeviceRetryPolicy::default().filter_wheel_retries, 3);
}

fn lights(count: u32) -> ExposureConfig {
    ExposureConfig {
        count,
        duration_secs: 0.0,
        frame_type: crate::FrameType::Light,
        ..ExposureConfig::default()
    }
}

/// Rig, 2026-11-17 05:3x: the power box dropped, the camera was reopened with
/// its cooler back on, and the frame was taken again at once with the sensor
/// at -5.7°C against its -10°C set-point, a light no dark matches. The
/// retried frame waits for the sensor to be back at its set-point.
#[tokio::test(start_paused = true)]
async fn a_frame_retried_on_a_reopened_camera_waits_for_the_set_point() {
    const FAILED: &str = "ZWO camera reported a failed exposure";
    let ops = Arc::new(
        ScriptedDomeRotatorOps::new()
            .with_broken_camera_session(FAILED)
            .with_cooler(Some(true), 90.0)
            .with_camera_temperatures(&[-5.7, -7.5, -9.8, -9.9, -10.0, -10.0]),
    );
    let (mut ctx, _events, dir) = retrying_ctx(ops.clone(), DeviceRetryPolicy::default()).await;
    ctx.set_temp_c = Some(-10.0);

    let started = tokio::time::Instant::now();
    let result = expose_burst(&lights(1), &ctx, |_, _, _| {}).await;
    let waited = started.elapsed();
    let _ = std::fs::remove_dir_all(&dir);

    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert_eq!(ops.camera_exposure_calls.load(Ordering::SeqCst), 2);
    assert!(
        waited >= Duration::from_secs(2 + 20 + 30),
        "the retry waited for the sensor to reach and hold the set-point: {waited:?}"
    );
}

/// A sensor that does not get back to its set-point in the time allowed: the
/// light frame is taken anyway, with a warning.
#[tokio::test(start_paused = true)]
async fn a_reopened_camera_that_stays_warm_takes_the_light_with_a_warning() {
    let ops = Arc::new(
        ScriptedDomeRotatorOps::new()
            .with_broken_camera_session("ZWO camera reported a failed exposure")
            .with_cooler(Some(true), 100.0)
            .with_camera_temperatures(&[-5.7]),
    );
    let (mut ctx, mut events, dir) = retrying_ctx(ops.clone(), DeviceRetryPolicy::default()).await;
    ctx.set_temp_c = Some(-10.0);

    let result = expose_burst(&lights(1), &ctx, |_, _, _| {}).await;
    let _ = std::fs::remove_dir_all(&dir);

    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert_eq!(ops.camera_exposure_calls.load(Ordering::SeqCst), 2);
    let warnings = retry_warnings(&mut events);
    assert!(
        warnings
            .iter()
            .any(|w| w.contains("off its -10.0°C set-point") && w.contains("-5.7°C")),
        "{warnings:?}"
    );
}

/// The Flat Wizard changes filter like a burst does: a failed wheel move is
/// retried under the run's budget, and the filter's focus offset is applied
/// before the first test exposure, so the flats are measured and taken at the
/// focus the lights use.
#[tokio::test(start_paused = true)]
async fn the_flat_wizard_filter_change_is_retried_and_applies_the_focus_offset() {
    let ops = Arc::new(
        ScriptedDomeRotatorOps::new()
            .failing_filter_moves(&[WHEEL_ERROR])
            .with_focus_model(
                10_000,
                Box::new(|_| ImageData {
                    width: 16,
                    height: 16,
                    data: vec![1_000; 16 * 16],
                    bits_per_pixel: 16,
                    ..Default::default()
                }),
            ),
    );
    let (mut ctx, _events, dir) = retrying_ctx(ops.clone(), DeviceRetryPolicy::default()).await;
    ctx.run.rig.mount_id = None;
    ctx.run.rig.filter_focus_reference = Some("L".to_string());
    ctx.run.rig.filter_focus_offsets = std::collections::HashMap::from([("R".to_string(), 40)]);
    let config = crate::FlatWizardConfig {
        panel_location: crate::PanelLocation::DuskSky,
        filter: Some("R".to_string()),
        filter_index: Some(1),
        target_adu: 30_000,
        max_iterations: 1,
        ..Default::default()
    };

    let result = crate::flat_wizard::execute_flat_wizard(&config, &ctx, None).await;
    let _ = std::fs::remove_dir_all(&dir);

    assert_eq!(
        result.setback(),
        Some(Setback::FlatsNotConverged),
        "{:?}",
        result.message
    );
    assert_eq!(*ops.filter_moves.lock().unwrap(), vec![1, 1]);
    assert_eq!(*ops.focuser_moves.lock().unwrap(), vec![10_040]);
}

/// A converged Flat Wizard measures and takes every frame at the filter's
/// focus offset, and moves the focuser for it once: the final burst finds the
/// offset already applied.
#[tokio::test(start_paused = true)]
async fn the_flat_wizard_measures_and_takes_its_flats_at_the_filter_offset_moving_once() {
    let ops = Arc::new(
        ScriptedDomeRotatorOps::new()
            .with_linear_flat_panel(10_000.0)
            .with_focus_model(10_000, Box::new(|_| ImageData::default())),
    );
    let (mut ctx, _events, dir) = retrying_ctx(ops.clone(), DeviceRetryPolicy::default()).await;
    ctx.run.rig.mount_id = None;
    ctx.run.rig.filter_focus_reference = Some("L".to_string());
    ctx.run.rig.filter_focus_offsets = std::collections::HashMap::from([("R".to_string(), 40)]);
    ctx.run.trigger_state = Some(Arc::new(tokio::sync::RwLock::new(
        crate::triggers::TriggerState::new(),
    )));
    let config = crate::FlatWizardConfig {
        panel_location: crate::PanelLocation::DuskSky,
        filter: Some("R".to_string()),
        filter_index: Some(1),
        target_adu: 30_000,
        min_exposure: 0.01,
        max_exposure: 10.0,
        flat_count: 2,
        ..Default::default()
    };

    let result = crate::flat_wizard::execute_flat_wizard(&config, &ctx, None).await;
    let _ = std::fs::remove_dir_all(&dir);

    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert_eq!(*ops.focuser_moves.lock().unwrap(), vec![10_040]);
    let focus = ops.camera_exposure_focus.lock().unwrap().clone();
    assert!(focus.len() > 2, "{focus:?}");
    assert!(focus.iter().all(|&at| at == 10_040), "{focus:?}");
}
