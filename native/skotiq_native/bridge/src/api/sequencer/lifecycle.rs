use super::runtime_config::AssignedDevices;
use super::SequencerState;
use crate::error::{ErrorKind, SkotiqError};
use crate::event::bus::{EventPayload, SkotiqEvent};
use crate::event::equipment::{EventCategory, EventSeverity};
use crate::event::sequencer::SequencerEvent;
use crate::state::get_state;
use crate::unified_device_ops::create_unified_device_ops;
use skotiq_sequencer::{ExecutorState, SequenceDefinition, StartError};

// Keep the standalone flip's admission and a sequence start from both passing.
// Held for the whole standalone flip, and only while a sequence start is
// being admitted: once the run is in, the executor state already refuses a flip.
fn acquire_run_start_guard() -> Result<tokio::sync::MutexGuard<'static, ()>, SkotiqError> {
    static GATE: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());
    GATE.try_lock().map_err(|_| {
        SkotiqError::operation_failed(
            "Cannot start: a standalone meridian flip or sequence start is already in progress"
                .into(),
        )
    })
}

/// One finding of [`api_sequencer_check_wire_json`].
#[derive(Debug, Clone)]
pub struct ApiSequenceWireIssue {
    /// Refuses the load; otherwise a warning.
    pub is_error: bool,
    pub title: String,
    pub description: String,
    pub code: String,
    pub affected_node_id: Option<String>,
    pub resolution_hint: Option<String>,
}

/// The findings against a sequence's wire JSON before it is loaded without
/// the app's own pre-flight (the host's load route). See
/// [`skotiq_sequencer::wire_check`].
#[flutter_rust_bridge::frb(sync)]
pub fn api_sequencer_check_wire_json(json: String) -> Vec<ApiSequenceWireIssue> {
    skotiq_sequencer::wire_check::check_sequence_wire(&json)
        .into_iter()
        .map(|issue| ApiSequenceWireIssue {
            is_error: issue.severity == skotiq_sequencer::wire_check::WireIssueSeverity::Error,
            title: issue.title,
            description: issue.description,
            code: issue.code,
            affected_node_id: issue.affected_node_id,
            resolution_hint: issue.resolution_hint,
        })
        .collect()
}

/// Load a sequence from JSON
pub async fn api_sequencer_load_json(json: String) -> Result<(), SkotiqError> {
    tracing::info!("Loading sequence from JSON");

    let definition: SequenceDefinition = serde_json::from_str(&json)
        .map_err(|e| SkotiqError::invalid_input(format!("Failed to parse sequence JSON: {}", e)))?;

    let mut executor = skotiq_sequencer::get_executor().write().await;
    executor
        .load_sequence(definition)
        .map_err(|e| SkotiqError::operation_failed(format!("Failed to load sequence: {}", e)))?;

    tracing::info!("Sequence loaded successfully");
    Ok(())
}

/// Start the sequence executor
pub async fn api_sequencer_start() -> Result<(), SkotiqError> {
    let _start_guard = acquire_run_start_guard()?;
    tracing::info!("Starting sequence execution");

    let mut executor = skotiq_sequencer::get_executor().write().await;
    start_loaded_run(&mut executor).await?;

    // A run starts only with a plan loaded.
    let sequence_name = executor.sequence_name().unwrap_or_default().to_string();
    let calibration_only = executor.runs_calibration_only();
    get_state().publish_event(SkotiqEvent::new(
        EventSeverity::Info,
        EventCategory::Sequencer,
        EventPayload::Sequencer(SequencerEvent::Started {
            sequence_name,
            calibration_only,
        }),
    ));

    Ok(())
}

/// Start the run `executor` holds. It drives the rig through the bridge's
/// device ops, unless a test installed its own double.
async fn start_loaded_run(
    executor: &mut skotiq_sequencer::SequenceExecutor,
) -> Result<(), SkotiqError> {
    install_rig_device_ops(executor);
    executor.start().await.map_err(start_refused)
}

fn install_rig_device_ops(executor: &mut skotiq_sequencer::SequenceExecutor) {
    if !executor.has_device_ops() {
        executor.set_device_ops(create_unified_device_ops());
    }
}

fn start_refused(e: StartError) -> SkotiqError {
    let message = format!("Failed to start sequence: {e}");
    match e {
        StartError::NotIdle(_) => SkotiqError::refused(ErrorKind::ExecutorNotIdle, message),
        StartError::NoSequence => SkotiqError::refused(ErrorKind::NoSequenceLoaded, message),
        StartError::Refused(_) => SkotiqError::operation_failed(message),
    }
}

/// Pause the sequence executor. `origin` names who asked (weather, a safety
/// pause, the operator); a pause that reaches a run a manual action holds
/// keeps it paused after the action releases it, and the release names it.
pub async fn api_sequencer_pause(origin: Option<String>) -> Result<(), SkotiqError> {
    tracing::info!(origin = origin.as_deref(), "Pausing sequence execution");

    let executor = skotiq_sequencer::executor_handle();
    executor
        .pause_from(origin)
        .await
        .map_err(|e| SkotiqError::operation_failed(format!("Failed to pause sequence: {}", e)))?;

    // The executor announces the pause itself when its run state turns
    // Paused (see `event_bridge`), as it does for a pause a trigger makes.
    Ok(())
}

/// Resume a paused run. Refused while a manual action holds it: only the
/// action's end ([`api_sequencer_end_action_hold`]) lets a held run go on.
pub async fn api_sequencer_resume() -> Result<(), SkotiqError> {
    tracing::info!("Resuming sequence execution");
    crate::sequence_run::resume().await
}

/// End `holder`'s hold at the end of its manual action, and resume the run
/// when the hold is what paused it. A run the hold found paused, or one no
/// longer paused, is left as it is. Returns whether the run was resumed. The
/// hold ends even when the resume then fails, and the run stays paused. When
/// another pause took over the run the hold paused, the run stays paused
/// under it and the call is refused with a run-still-paused error,
/// naming that pause.
pub async fn api_sequencer_end_action_hold(holder: String) -> Result<bool, SkotiqError> {
    tracing::info!(
        holder = holder.as_str(),
        "Ending a manual action's hold on the run"
    );
    match skotiq_sequencer::executor_handle()
        .end_action_hold(&holder)
        .map_err(run_command_refused)?
    {
        skotiq_sequencer::HoldEnd::Resume => {
            crate::sequence_run::resume().await?;
            Ok(true)
        }
        skotiq_sequencer::HoldEnd::LeavePaused => Ok(false),
    }
}

/// Hold the run for a manual action of `holder`: a running run is paused, a
/// paused one stays paused, and until the holder releases it nothing else
/// resumes or skips it. Stop is never held back.
pub async fn api_sequencer_hold_for_action(holder: String) -> Result<(), SkotiqError> {
    tracing::info!(
        holder = holder.as_str(),
        "Holding the run for a manual action"
    );
    skotiq_sequencer::executor_handle()
        .hold_for_action(&holder)
        .await
        .map_err(run_command_refused)
}

/// End `holder`'s hold on the run without resuming it. Returns whether
/// `holder` held it.
pub fn api_sequencer_release_action_hold(holder: String) -> bool {
    tracing::info!(
        holder = holder.as_str(),
        "Releasing a manual action's hold on the run"
    );
    skotiq_sequencer::executor_handle().release_action_hold(&holder)
}

pub(crate) fn run_command_refused(e: skotiq_sequencer::RunCommandError) -> SkotiqError {
    match e {
        skotiq_sequencer::RunCommandError::HeldByAction => {
            SkotiqError::refused(ErrorKind::RunHeldByAction, e.to_string())
        }
        skotiq_sequencer::RunCommandError::StillPaused(paused_by) => {
            SkotiqError::run_still_paused(paused_by)
        }
        skotiq_sequencer::RunCommandError::Failed(reason) => SkotiqError::operation_failed(reason),
    }
}

/// Stop the sequence executor. `origin` names the CALLER — `None` /
/// `"operator"` for a human, `"scheduler"` for the autopilot — so the
/// executor can record an autopilot stop as the system event it is
/// instead of operator evidence.
pub async fn api_sequencer_stop(origin: Option<String>) -> Result<(), SkotiqError> {
    tracing::info!(origin = origin.as_deref(), "Stopping sequence execution");

    // The executor is held only to ask: its stopping phase can run the plan's
    // shutdown steps for minutes, and status reads go through the same lock.
    let (run_id, run_in_flight, stopping) = {
        let mut executor = skotiq_sequencer::get_executor().write().await;
        let run_id = executor.handle().active_sequence_run_id();
        let run_in_flight = executor.has_run_in_flight();
        let stopping = executor
            .request_stop(skotiq_sequencer::StopOrigin::from_wire(origin.as_deref()))
            .await;
        (run_id, run_in_flight, stopping)
    };
    stopping
        .finished()
        .await
        .map_err(|e| SkotiqError::operation_failed(format!("Failed to stop sequence: {}", e)))?;

    // Dual-rig — stop any piggybacking secondary capture loop so a stopped
    // primary sequence doesn't leave the secondary camera exposing forever.
    if let Err(e) = crate::api::secondary_rig::api_secondary_rig_stop().await {
        tracing::warn!("Failed to stop secondary rig on sequence stop: {}", e);
    }

    // A run that was in flight announces its own end when its state turns
    // (see `event_bridge`): Stopped when the stop cancelled it. Only a stop
    // with no run to end is announced from here.
    if !run_in_flight {
        get_state().publish_event(SkotiqEvent::new(
            EventSeverity::Info,
            EventCategory::Sequencer,
            EventPayload::Sequencer(SequencerEvent::Stopped {
                sequence_run_id: run_id,
            }),
        ));
    }

    Ok(())
}

/// Skip to the next instruction
pub async fn api_sequencer_skip() -> Result<(), SkotiqError> {
    tracing::info!("Skipping current instruction");

    skotiq_sequencer::executor_handle()
        .skip()
        .await
        .map_err(|e| match e {
            skotiq_sequencer::RunCommandError::Failed(reason) => {
                SkotiqError::operation_failed(format!("Failed to skip: {reason}"))
            }
            held => run_command_refused(held),
        })?;

    Ok(())
}

/// Jump execution to a specific node id, marking preceding siblings as
/// Skipped. Honoured on the next container's
/// tree-walk step; the currently-running instruction (e.g. an exposure burst)
/// completes before the jump takes effect. Returns an error if the executor
/// is not running (caller should gate the UI button on execution state).
pub async fn api_sequencer_skip_to_node(node_id: String) -> Result<(), SkotiqError> {
    tracing::info!("Skipping execution to node: {}", node_id);

    let executor = skotiq_sequencer::executor_handle();
    executor.skip_to_node(node_id).await.map_err(|e| match e {
        skotiq_sequencer::RunCommandError::Failed(reason) => {
            SkotiqError::operation_failed(format!("Failed to skip to node: {reason}"))
        }
        held => run_command_refused(held),
    })?;

    Ok(())
}

/// Reset the sequence executor
pub async fn api_sequencer_reset() -> Result<(), SkotiqError> {
    tracing::info!("Resetting sequence executor");

    let mut executor = skotiq_sequencer::get_executor().write().await;
    executor.reset().await;

    Ok(())
}

/// Dart side reports the verdict of a plugin-dispatched
/// node back to the Rust executor, echoing the request's `request_id`; a
/// reply to an earlier visit of the node is dropped. Routes to
/// `ExecutorCommand::PluginNodeFinished`. The Rust instruction node
/// awaiting on the matching pending oneshot unblocks with Success or
/// Failure based on `success`.
///
/// `structured_detail_json` is an optional opaque JSON payload the plugin
/// author emits as the node's final progress event. Invalid JSON is
/// logged at warn and dropped (the verdict still applies).
///
/// Returns an error if the executor is not currently running — the
/// caller should treat that as a stale reply (the run was cancelled
/// between dispatch and reply) and drop the result.
pub async fn api_sequencer_plugin_node_finished(
    node_id: String,
    request_id: String,
    success: bool,
    message: Option<String>,
    structured_detail_json: Option<String>,
) -> Result<(), SkotiqError> {
    tracing::info!(
        "[PLUGIN] api_sequencer_plugin_node_finished: node={}, request={}, success={}, message={:?}",
        node_id,
        request_id,
        success,
        message,
    );
    let executor = skotiq_sequencer::executor_handle();
    executor
        .plugin_node_finished(
            node_id,
            request_id,
            success,
            message,
            structured_detail_json,
        )
        .await
        .map_err(|e| {
            SkotiqError::operation_failed(format!("Failed to deliver plugin node verdict: {}", e))
        })?;
    Ok(())
}

/// Get the current sequencer state
pub async fn api_sequencer_get_state() -> SequencerState {
    let executor = skotiq_sequencer::executor_handle();
    SequencerState::new(executor.progress(), executor.held_by_action())
}

// Sequencer checkpoint / crash recovery

/// Checkpoint info returned to Dart
#[derive(Debug, Clone)]
pub struct CheckpointInfoApi {
    pub sequence_name: String,
    pub timestamp: String,
    pub completed_exposures: u32,
    pub completed_integration_secs: f64,
    pub can_resume: bool,
    pub age_seconds: i64,
    /// How the run ended ("stopped", "failed", "ended_early"); `None` when the
    /// app died under it, which is the only interrupted run.
    pub ended: Option<String>,
    /// The app's `sequence_runs` row of the run the checkpoint was saved
    /// from; `None` for a checkpoint written before it was recorded.
    pub sequence_run_id: Option<i64>,
    /// The app's `imaging_sessions` row that run filed its frames in.
    pub imaging_session_id: Option<i64>,
    /// What the plan images: "sequence" or "mosaic".
    pub kind: String,
    /// Frames each Take Exposures step of the plan already has, by node id;
    /// empty for a checkpoint written before it was recorded.
    pub frames_done_by_step: std::collections::HashMap<String, u32>,
    /// Frames each Smart Exposure step of the plan already has, by node id
    /// and then filter name.
    pub filter_frames_done_by_step:
        std::collections::HashMap<String, std::collections::HashMap<String, u32>>,
}

/// Set the checkpoint directory for crash recovery
pub async fn api_sequencer_set_checkpoint_dir(path: String) -> Result<(), SkotiqError> {
    tracing::info!("Setting checkpoint directory to: {}", path);
    let mut executor = skotiq_sequencer::get_executor().write().await;
    executor.set_checkpoint_dir(path);
    Ok(())
}

/// Check if a recoverable checkpoint exists
pub fn api_sequencer_has_checkpoint() -> bool {
    let executor = skotiq_sequencer::get_executor().blocking_read();
    executor.has_recoverable_checkpoint()
}

/// Get info about the current checkpoint. `Ok(None)` when there is none; an
/// `Err` when the file cannot be read.
pub fn api_sequencer_get_checkpoint_info() -> Result<Option<CheckpointInfoApi>, SkotiqError> {
    let executor = skotiq_sequencer::get_executor().blocking_read();
    let info = executor
        .get_checkpoint_info()
        .map_err(SkotiqError::operation_failed)?;
    Ok(info.map(|info| CheckpointInfoApi {
        sequence_name: info.sequence_name,
        timestamp: info.timestamp.to_rfc3339(),
        completed_exposures: info.completed_exposures,
        completed_integration_secs: info.completed_integration_secs,
        can_resume: info.can_resume,
        age_seconds: info.age_seconds,
        ended: info.ended.map(|end| end.as_str().to_string()),
        sequence_run_id: info.records.sequence_run_id,
        imaging_session_id: info.records.imaging_session_id,
        kind: info.kind.as_str().to_string(),
        frames_done_by_step: info.frames_done_by_step,
        filter_frames_done_by_step: info.filter_frames_done_by_step,
    }))
}

/// Resume sequence from checkpoint
pub async fn api_sequencer_resume_from_checkpoint() -> Result<(), SkotiqError> {
    tracing::info!("Resuming sequence from checkpoint");
    let mut executor = skotiq_sequencer::get_executor().write().await;
    install_rig_device_ops(&mut executor);

    executor
        .resume_from_checkpoint()
        .await
        .map_err(SkotiqError::operation_failed)
}

/// Ask the RUNNING sequence to flip at its next safe point.
///
/// The counterpart of [`api_perform_meridian_flip`], which is refused during a
/// run. The flip runs through the run's own meridian trigger: it waits for the
/// frame in flight, then stops guiding, flips, re-centers, refocuses if
/// configured, restarts guiding and settles. Returns once the request is
/// queued; the result arrives as the usual meridian-flip outcome event. An
/// `Err` carries the operator-facing reason the flip cannot run now (target
/// not yet past the meridian, mount parked or not tracking, already flipped,
/// the run paused, ...).
pub async fn api_sequencer_request_meridian_flip() -> Result<(), SkotiqError> {
    let executor = skotiq_sequencer::get_executor().read().await;
    executor
        .request_meridian_flip()
        .await
        .map_err(SkotiqError::operation_failed)
}

/// Standalone meridian flip — runs the canonical [`MeridianFlipExecutor`]
/// OUTSIDE any running sequence.
///
/// This is what the Dart-side standalone meridian monitor calls to flip an
/// attended non-sequencer session instead of only alerting while the mount
/// tracks into the pier. It runs the same engine with the same timeouts,
/// altitude check, re-center and refocus semantics as the in-sequence path.
///
/// Refuses while the sequence executor is Running/Paused/Stopping/
/// Recovering — two engines commanding one mount is how pier crashes
/// happen; the in-sequence trigger owns flips there.
#[allow(clippy::too_many_arguments)]
pub async fn api_perform_meridian_flip(
    devices: AssignedDevices,
    target_name: String,
    target_ra_hours: f64,
    target_dec_degrees: f64,
    pause_guiding: bool,
    auto_center: bool,
    refocus_after: bool,
    resume_guiding: bool,
    settle_time_secs: f64,
) -> Result<(), SkotiqError> {
    let _start_guard = acquire_run_start_guard()?;
    {
        let state = skotiq_sequencer::executor_handle().state();
        match state {
            ExecutorState::Idle
            | ExecutorState::Completed
            | ExecutorState::Failed
            | ExecutorState::Cancelled => {}
            ExecutorState::Running
            | ExecutorState::Paused
            | ExecutorState::Stopping
            | ExecutorState::Recovering => {
                return Err(SkotiqError::operation_failed(format!(
                    "Cannot run a standalone meridian flip while the sequencer is {:?} — \
                     the in-sequence meridian trigger owns flips during a sequence.",
                    state
                )));
            }
        }
    }

    tracing::info!(
        "[MERIDIAN] Standalone flip requested for '{}' (RA {:.4}h, Dec {:.4}°, mount {:?})",
        target_name,
        target_ra_hours,
        target_dec_degrees,
        devices.mount_id
    );

    let config = skotiq_sequencer::MeridianFlipConfig {
        pause_guiding,
        auto_center,
        refocus_after,
        resume_guiding,
        settle_time: settle_time_secs,
        ..Default::default()
    };

    let instruction = skotiq_sequencer::standalone_flip_instruction(
        create_unified_device_ops(),
        devices,
        target_name.clone(),
        target_ra_hours,
        target_dec_degrees,
    );
    let Some(flip) = skotiq_sequencer::Flip::of(&instruction) else {
        return Err(SkotiqError::operation_failed(
            "A meridian flip needs a connected mount".into(),
        ));
    };
    let (progress_tx, mut progress_rx) = tokio::sync::broadcast::channel(64);
    let state = get_state().clone();
    let forwarding = tokio::spawn(async move {
        super::event_bridge::run_sequencer_event_loop(&mut progress_rx, &state).await;
    });
    let mut flip_executor =
        skotiq_sequencer::MeridianFlipExecutor::new(config).with_progress_event_tx(progress_tx);
    let result = flip_executor.execute(&flip).await;
    drop(flip_executor);
    if let Err(error) = forwarding.await {
        tracing::error!("Standalone flip telemetry stopped unexpectedly: {error}");
    }
    match result {
        skotiq_sequencer::FlipResult::Success {
            new_pier_side,
            duration_secs,
        } => {
            tracing::info!(
                "[MERIDIAN] Standalone flip for '{}' completed: pier {:?}, {:.1}s",
                target_name,
                new_pier_side,
                duration_secs
            );
            Ok(())
        }
        skotiq_sequencer::FlipResult::Failed {
            error,
            action_taken,
        } => Err(SkotiqError::operation_failed(format!(
            "Meridian flip failed: {} (configured failure action: {:?})",
            error, action_taken
        ))),
        skotiq_sequencer::FlipResult::Aborted { reason } => Err(SkotiqError::operation_failed(
            format!("Meridian flip aborted: {}", reason),
        )),
    }
}

/// Save current execution state as checkpoint
pub async fn api_sequencer_save_checkpoint() -> Result<(), SkotiqError> {
    tracing::info!("Saving checkpoint");
    let executor = skotiq_sequencer::get_executor().read().await;
    executor
        .save_checkpoint()
        .await
        .map_err(|e| SkotiqError::operation_failed(e))
}

/// Clear/discard checkpoint (call when sequence completes normally or user discards)
pub fn api_sequencer_clear_checkpoint() -> Result<(), SkotiqError> {
    tracing::info!("Clearing checkpoint");
    let executor = skotiq_sequencer::get_executor().blocking_read();
    executor
        .clear_checkpoint()
        .map_err(|e| SkotiqError::operation_failed(e))
}

#[cfg(test)]
mod still_paused_tests {
    use super::*;

    const FIXTURE: &str = "ffi_replies/run_still_paused.json";

    /// `test_fixtures/ffi_replies/run_still_paused.json`: the refusal a
    /// release raises when another pause keeps the run paused carries that
    /// pause's origin as it was given, and the app reads it from there.
    /// Regenerate with `SKOTIQ_WRITE_FIXTURES=1 cargo test -p skotiq_bridge
    /// still_paused`.
    #[test]
    fn a_release_another_pause_outlives_names_that_pause_once() {
        let error = run_command_refused(skotiq_sequencer::RunCommandError::StillPaused(
            "weather turned unsafe".to_string(),
        ));
        let SkotiqError {
            kind: crate::error::ErrorKind::RunStillPaused,
            message: paused_by,
            ..
        } = &error
        else {
            panic!("{error:?}");
        };
        skotiq_wire_fixtures::pin_json(
            FIXTURE,
            &serde_json::json!({ "pausedBy": paused_by }),
            "the still-paused refusal changed; regenerate the fixture and update the app's reader",
        );
        assert_eq!(paused_by, "weather turned unsafe");
        assert_eq!(
            error.to_string(),
            "Operation failed: The run is still paused: weather turned unsafe."
        );
    }
}

#[cfg(test)]
mod start_refusal_tests {
    use super::*;

    /// The start refusals a caller answers by kind carry it; every refusal
    /// keeps the words and the display it always had.
    #[test]
    fn start_refusals_carry_their_kind_and_keep_their_words() {
        let cases = [
            (
                StartError::NotIdle(ExecutorState::Running),
                Some(ErrorKind::ExecutorNotIdle),
                "Failed to start sequence: Cannot start: executor is Running",
            ),
            (
                StartError::NoSequence,
                Some(ErrorKind::NoSequenceLoaded),
                "Failed to start sequence: No sequence loaded",
            ),
            (
                StartError::Refused("no save path".into()),
                None,
                "Failed to start sequence: no save path",
            ),
        ];
        for (error, kind, words) in cases {
            let refused = start_refused(error);
            assert_eq!(refused.to_string(), format!("Operation failed: {words}"));
            match (refused, kind) {
                (
                    SkotiqError {
                        kind: got, message, ..
                    },
                    Some(kind),
                ) => {
                    assert_eq!(got, kind);
                    assert_eq!(message, words);
                }
                (
                    SkotiqError {
                        kind: crate::error::ErrorKind::OperationFailed,
                        message,
                        ..
                    },
                    None,
                ) => assert_eq!(message, words),
                (other, kind) => panic!("{other:?} for {kind:?}"),
            }
        }
    }
}

#[cfg(test)]
mod run_lifecycle_tests {
    use crate::api::sequencer::lifecycle::api_sequencer_start;
    use crate::state::get_state;

    /// A run reads the host's site through the device layer, as each step
    /// starts, so a frame's database row and its FITS header get the same
    /// altitude; a clear leaves the run on the last site it had.
    #[tokio::test]
    async fn a_run_reads_the_hosts_site_through_the_device_layer() {
        let _serialized = crate::simulator::sim_singleton_test_lock().lock().await;
        let previous = get_state().get_observer_location().ok().flatten();
        let site = |latitude, longitude| {
            Some(crate::storage::ObserverLocation {
                latitude,
                longitude,
                elevation: 30.0,
            })
        };
        get_state()
            .set_observer_location(site(41.5, -71.25))
            .expect("test site should be settable");

        let run_site = skotiq_sequencer::RunSite::new(super::create_unified_device_ops());
        assert_eq!(run_site.read(), Some((41.5, -71.25)));

        get_state()
            .set_observer_location(site(-33.9, 18.4))
            .expect("test site should be settable");
        assert_eq!(run_site.read(), Some((-33.9, 18.4)));

        get_state().set_observer_location(None).expect("clears");
        assert_eq!(run_site.read(), Some((-33.9, 18.4)));

        get_state()
            .set_observer_location(previous)
            .expect("the previous site should be restorable");
    }

    #[tokio::test]
    async fn standalone_flip_ownership_rejects_competing_sequence_and_flip() {
        let _serialized = crate::simulator::sim_singleton_test_lock().lock().await;
        let guard = super::acquire_run_start_guard().unwrap();
        let start = api_sequencer_start().await.unwrap_err().to_string();
        assert!(start.contains("already in progress"), "{start}");
        let flip = super::api_perform_meridian_flip(
            super::AssignedDevices {
                mount_id: Some("sim_mount_1".into()),
                ..Default::default()
            },
            "test".into(),
            5.5,
            20.0,
            false,
            false,
            false,
            false,
            0.0,
        )
        .await
        .unwrap_err()
        .to_string();
        assert!(flip.contains("already in progress"), "{flip}");
        drop(guard);
        assert!(super::acquire_run_start_guard().is_ok());
    }

    /// A start with no device ops installed runs against the rig's: the app
    /// does not have to install them before every start.
    #[tokio::test]
    async fn a_start_installs_the_rig_device_ops() {
        let _serialized = crate::simulator::sim_singleton_test_lock().lock().await;
        let mut sequence = skotiq_sequencer::SequenceDefinition::new("Long wait".to_string());
        sequence.nodes.push(skotiq_sequencer::NodeDefinition {
            id: "wait".to_string(),
            name: "Wait".to_string(),
            node_type: skotiq_sequencer::NodeType::Delay(skotiq_sequencer::DelayConfig {
                seconds: 120.0,
            }),
            enabled: true,
            children: vec![],
        });
        sequence.root_node_id = Some("wait".to_string());
        let mut executor = skotiq_sequencer::SequenceExecutor::new();
        executor.load_sequence(sequence).expect("sequence loads");
        assert!(!executor.has_device_ops());

        super::start_loaded_run(&mut executor)
            .await
            .expect("the run starts without the app installing device ops");
        assert!(executor.has_device_ops());
        executor.stop().await.expect("the run stops");
    }

    /// The run's start names the plan it runs (the app shows "Started
    /// sequence: <name>") and says whether it takes only calibration frames.
    #[tokio::test]
    async fn starting_a_run_announces_the_plan_by_name() {
        let _serialized = crate::simulator::sim_singleton_test_lock().lock().await;
        let mut sequence = skotiq_sequencer::SequenceDefinition::new("M 31 mosaic".to_string());
        sequence.nodes.push(skotiq_sequencer::NodeDefinition {
            id: "wait".to_string(),
            name: "Wait".to_string(),
            node_type: skotiq_sequencer::NodeType::Delay(skotiq_sequencer::DelayConfig {
                seconds: 0.01,
            }),
            enabled: true,
            children: vec![],
        });
        sequence.root_node_id = Some("wait".to_string());
        {
            let mut executor = skotiq_sequencer::get_executor().write().await;
            executor.set_device_ops(std::sync::Arc::new(
                skotiq_sequencer::device_ops::NullDeviceOps,
            ));
            executor.load_sequence(sequence).expect("sequence loads");
        }
        let mut events = get_state().event_bus.subscribe();

        api_sequencer_start().await.expect("run starts");
        skotiq_sequencer::get_executor()
            .write()
            .await
            .stop()
            .await
            .ok();

        let mut started = Vec::new();
        while let Ok(event) = events.try_recv() {
            if let crate::event::bus::EventPayload::Sequencer(
                crate::event::sequencer::SequencerEvent::Started {
                    sequence_name,
                    calibration_only,
                },
            ) = event.payload
            {
                started.push((sequence_name, calibration_only));
            }
        }
        assert_eq!(started, vec![("M 31 mosaic".to_string(), false)]);
    }

    /// A run that is stopped turns Cancelled and the event bridge announces
    /// that as Stopped. The Stop command announced a second Stopped of its
    /// own, which every client on the wire received.
    #[tokio::test]
    async fn stopping_a_run_announces_stopped_once() {
        let _serialized = crate::simulator::sim_singleton_test_lock().lock().await;
        let mut sequence = skotiq_sequencer::SequenceDefinition::new("Long wait".to_string());
        sequence.nodes.push(skotiq_sequencer::NodeDefinition {
            id: "wait".to_string(),
            name: "Wait".to_string(),
            node_type: skotiq_sequencer::NodeType::Delay(skotiq_sequencer::DelayConfig {
                seconds: 120.0,
            }),
            enabled: true,
            children: vec![],
        });
        sequence.root_node_id = Some("wait".to_string());
        {
            let mut executor = skotiq_sequencer::get_executor().write().await;
            executor.set_device_ops(std::sync::Arc::new(
                skotiq_sequencer::device_ops::NullDeviceOps,
            ));
            executor.load_sequence(sequence).expect("sequence loads");
        }
        // The process's one pair of event bridges, as the host starts them:
        // a test-local loop beside them would deliver every event twice.
        crate::api::sequencer::event_bridge::start_sequencer_event_bridges()
            .expect("the event bridges start");
        let mut events = get_state().event_bus.subscribe();

        api_sequencer_start().await.expect("run starts");
        crate::api::sequencer::lifecycle::api_sequencer_stop(None)
            .await
            .expect("run stops");

        let mut stopped = 0;
        let deadline = tokio::time::Instant::now() + std::time::Duration::from_secs(10);
        // Collect until the bus has been quiet for a moment after a Stopped.
        loop {
            let wait = if stopped == 0 {
                deadline - tokio::time::Instant::now()
            } else {
                std::time::Duration::from_millis(500)
            };
            match tokio::time::timeout(wait, events.recv()).await {
                Ok(Ok(event)) => {
                    if matches!(
                        event.payload,
                        crate::event::bus::EventPayload::Sequencer(
                            crate::event::sequencer::SequencerEvent::Stopped { .. }
                        )
                    ) {
                        stopped += 1;
                    }
                }
                Ok(Err(_)) | Err(_) => break,
            }
        }
        assert_eq!(stopped, 1, "one stop is one Stopped on the wire");
    }

    /// With no run to end, the Stop command is the only thing that can say
    /// the sequencer is stopped.
    #[tokio::test]
    async fn stopping_with_no_run_still_announces_stopped() {
        let _serialized = crate::simulator::sim_singleton_test_lock().lock().await;
        skotiq_sequencer::get_executor().write().await.reset().await;
        let mut events = get_state().event_bus.subscribe();

        crate::api::sequencer::lifecycle::api_sequencer_stop(None)
            .await
            .expect("stop is accepted");

        let mut stopped = 0;
        while let Ok(event) = events.try_recv() {
            if matches!(
                event.payload,
                crate::event::bus::EventPayload::Sequencer(
                    crate::event::sequencer::SequencerEvent::Stopped { .. }
                )
            ) {
                stopped += 1;
            }
        }
        assert_eq!(stopped, 1);
    }

    /// The run announces its own pause when its state turns Paused, so the
    /// Pause command must not announce one as well: the log showed every
    /// operator pause twice. With no run there is nothing to pause at all.
    #[tokio::test]
    async fn pause_command_does_not_announce_a_pause_itself() {
        let _serialized = crate::simulator::sim_singleton_test_lock().lock().await;
        let mut events = get_state().event_bus.subscribe();

        let _ = crate::api::sequencer::lifecycle::api_sequencer_pause(None).await;

        while let Ok(event) = events.try_recv() {
            assert!(
                !matches!(
                    event.payload,
                    crate::event::bus::EventPayload::Sequencer(
                        crate::event::sequencer::SequencerEvent::Paused { .. }
                    )
                ),
                "the Pause command published a Paused event of its own"
            );
        }
    }
}
