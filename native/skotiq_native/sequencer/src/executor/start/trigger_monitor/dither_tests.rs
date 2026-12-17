//! Trigger dithers and the frames around them, as the field test of
//! 2026-12-16 ran them on M42.

use super::dispatch::Flow;
use super::policy::Dispatch;
use super::recenter_tests::recenter_rig;
use super::*;

/// The operator's dither that night: 5 px, settle below 1.5 px held for 30 s.
fn field_dither() -> crate::DitherConfig {
    crate::DitherConfig {
        pixels: 5.0,
        settle_pixels: 1.5,
        settle_time: 30.0,
        settle_timeout: 120.0,
        ..crate::DitherConfig::default()
    }
}

fn dispatch(trigger_id: &str, trigger_name: &str, action: RecoveryAction) -> Dispatch {
    Dispatch {
        trigger_id: trigger_id.to_string(),
        trigger_name: trigger_name.to_string(),
        fired: FiredTriggerAction {
            action,
            end_without_parking: false,
            notify_only: false,
        },
        cooldown_secs: None,
    }
}

/// Finding 19: the 03:13:27.85 trigger dither was followed by a light frame
/// at 03:13:30.73, while PHD2 was still settling. The next frame must wait
/// for the dither to settle or time out.
#[tokio::test(start_paused = true)]
async fn the_next_frame_waits_for_a_trigger_dither_to_settle() {
    let mut rig = recenter_rig().await;
    let state = rig.dispatcher.rig.trigger_state.clone();
    // The capture loop asks for the train 2.9 s into the dither, as the
    // 03:13:30.73 frame did.
    let capture = tokio::spawn(async move {
        tokio::time::sleep(std::time::Duration::from_millis(2_900)).await;
        let mut state = state.write().await;
        let holder = state.imaging_train.hold().map(|hold| hold.holder);
        let free = state
            .imaging_train
            .try_claim("the next exposure", 30.0)
            .is_some();
        (holder, free)
    });

    let flow = rig
        .dispatcher
        .run_tick(
            crate::triggers::RunMode::Running,
            vec![dispatch(
                "dither_interval",
                "Dither Interval",
                RecoveryAction::Dither(field_dither()),
            )],
        )
        .await;
    assert!(matches!(flow, Flow::Next));

    let (holder, free) = capture.await.unwrap();
    assert_eq!(rig.ops.call_count("guider_dither"), 1, "the dither ran");
    assert_eq!(
        holder,
        Some("dither"),
        "the imaging train is held while the dither settles"
    );
    assert!(!free, "no frame starts while the dither settles");
    assert!(
        rig.dispatcher
            .rig
            .trigger_state
            .read()
            .await
            .imaging_train
            .hold()
            .is_none(),
        "the train is free once the dither has settled"
    );
}

/// A dither that fires while a frame is exposing waits for that frame, then
/// holds the train through its settle; the next frame starts after it.
#[tokio::test(start_paused = true)]
async fn a_dither_fired_mid_frame_waits_for_the_frame_then_holds_the_next_one() {
    let mut rig = recenter_rig().await;
    let state = rig.dispatcher.rig.trigger_state.clone();
    let frame = state
        .write()
        .await
        .imaging_train
        .try_claim("the next exposure", 15.0)
        .unwrap();
    let capture_state = state.clone();
    let capture = tokio::spawn(async move {
        // The frame in flight ends 3 s after the dither fired; the capture
        // loop asks for the train again half a second later.
        tokio::time::sleep(std::time::Duration::from_secs(3)).await;
        capture_state.write().await.imaging_train.release(frame);
        tokio::time::sleep(std::time::Duration::from_millis(500)).await;
        let state = capture_state.read().await;
        state.imaging_train.hold().map(|hold| hold.holder)
    });
    let started = tokio::time::Instant::now();

    rig.dispatcher
        .run_tick(
            crate::triggers::RunMode::Running,
            vec![dispatch(
                "dither_interval",
                "Dither Interval",
                RecoveryAction::Dither(field_dither()),
            )],
        )
        .await;
    let took = started.elapsed();

    assert_eq!(
        capture.await.unwrap(),
        Some("dither"),
        "the frame after the one in flight waits for the dither"
    );
    assert_eq!(rig.ops.call_count("guider_dither"), 1);
    // The frame's last 3 s, then the scripted guider's 5 s settle.
    assert!(
        took >= std::time::Duration::from_secs(8) && took < std::time::Duration::from_secs(12),
        "the dither waits out the frame and its settle, nothing more: {took:?}"
    );
}

/// Finding 23, the same tick: an autofocus and a dither come due together.
/// The autofocus runs and the dither is skipped and counted as done.
#[tokio::test(start_paused = true)]
async fn an_autofocus_due_with_a_dither_runs_and_the_dither_is_skipped() {
    let mut rig = recenter_rig().await;
    {
        let mut state = rig.dispatcher.rig.trigger_state.write().await;
        state.latches.completed_exposures = 12;
        state.latches.last_dither_frame = 9;
    }

    let flow = rig
        .dispatcher
        .run_tick(
            crate::triggers::RunMode::Running,
            vec![
                dispatch(
                    "dither_interval",
                    "Dither Interval",
                    RecoveryAction::Dither(field_dither()),
                ),
                dispatch(
                    "autofocus_interval",
                    "Autofocus Interval",
                    RecoveryAction::Autofocus,
                ),
            ],
        )
        .await;
    assert!(matches!(flow, Flow::Next));

    assert_eq!(
        rig.ops.call_count("guider_dither"),
        0,
        "no dither; calls={:?}",
        rig.ops.calls()
    );
    let state = rig.dispatcher.rig.trigger_state.read().await;
    assert_eq!(
        state.latches.last_dither_frame, 12,
        "the skipped dither counts as done, so it does not fire again at once"
    );
    assert!(
        !state.latches.autofocus_under_way,
        "the autofocus has ended"
    );
}

/// Finding 23, as it happened: the Autofocus Interval trigger fired at
/// 03:19:42.62 and waited for the imaging train; the plan's own dither
/// started at 03:19:45.62, the autofocus stopped guiding 40 ms later and the
/// dither was counted as a failure. While an autofocus waits or runs, a
/// dither is skipped, not started.
#[tokio::test(start_paused = true)]
async fn a_dither_while_an_autofocus_waits_for_the_train_is_skipped() {
    let rig = recenter_rig().await;
    let state = rig.dispatcher.rig.trigger_state.clone();
    // A filter change holds the train, as it did at 03:19:42.
    let filter_change = state
        .write()
        .await
        .imaging_train
        .try_claim("a filter change", 49.0)
        .unwrap();
    let target = rig.dispatcher.rig.target().await;
    let ctx = rig.dispatcher.rig.instruction_context(target, &rig.run);
    let mut dispatcher = rig.dispatcher;
    let autofocus = tokio::spawn(async move {
        dispatcher
            .run_synthetic(
                "autofocus_interval",
                "Autofocus Interval",
                FiredTriggerAction {
                    action: RecoveryAction::Autofocus,
                    end_without_parking: false,
                    notify_only: false,
                },
            )
            .await;
        dispatcher
    });
    tokio::time::sleep(std::time::Duration::from_secs(3)).await;

    let result = crate::instructions::execute_dither(&field_dither(), &ctx, None).await;

    assert_eq!(
        result.status,
        NodeStatus::Skipped,
        "the dither stands down for the autofocus: {:?}",
        result.message
    );
    assert_eq!(
        rig.ops.call_count("guider_dither"),
        0,
        "nothing is sent to PHD2"
    );
    assert_eq!(
        state.read().await.latches.consecutive_dither_failures,
        0,
        "a dither skipped for autofocus is no failure"
    );
    state.write().await.imaging_train.release(filter_change);
    let _ = autofocus.await.unwrap();
    assert!(!state.read().await.latches.autofocus_under_way);
}
