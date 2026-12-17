use crate::api::sequencer::event_translation::{
    instruction_progress_event, recovery_event, typed_sequencer_event_from_progress_detail,
};
use crate::error::SkotiqError;
use crate::event::bus::{EventPayload, SkotiqEvent};
use crate::event::equipment::{EventCategory, EventSeverity};
use crate::event::sequencer::{
    InstructionProgressDetail, RecoveryStage, SequencerErrorKind, SequencerEvent,
    SequencerPauseCause,
};
use crate::state::{get_state, SharedAppState};
use skotiq_sequencer::{ExecutorEvent, ExecutorState, NodeStatus};

/// Set once the two event bridges below are running, so a second call cannot
/// stand up a second copy of them: each copy has its own receiver on the
/// executor's broadcast channel and would deliver every sequencer event to
/// the UI once more. `spawn_supervised_restart` is a bare `tokio::spawn` with
/// no registry, so the task name does not dedupe.
///
/// Latching for the process lifetime is safe because the executor is a
/// `OnceLock` singleton whose broadcast sender is created in
/// `SequenceExecutor::new()` and never replaced — the loops can only see
/// `Closed` at process teardown, and the supervisor's restart-on-panic keeps
/// them alive through anything short of that.
pub(crate) static SEQUENCER_EVENT_BRIDGES_STARTED: std::sync::atomic::AtomicBool =
    std::sync::atomic::AtomicBool::new(false);

/// Forward sequencer events and decisions to the main event stream for the
/// rest of the process. Started by `api_init_host`.
pub(crate) fn start_sequencer_event_bridges() -> Result<(), SkotiqError> {
    if SEQUENCER_EVENT_BRIDGES_STARTED
        .compare_exchange(
            false,
            true,
            std::sync::atomic::Ordering::SeqCst,
            std::sync::atomic::Ordering::SeqCst,
        )
        .is_err()
    {
        tracing::debug!("[EVENT_SUB] Sequencer event bridges already running; no-op");
        return Ok(());
    }
    let _runtime = crate::ensure_runtime()?.enter();

    let state = get_state().clone();

    tracing::info!("[EVENT_SUB] Sequencer event subscription started");

    // The event bridge MUST stay alive for the lifetime of the UI; losing
    // it silently means the user sees zero sequencer updates with no error.
    // Supervise with restart-on-panic and exponential backoff.
    crate::util::supervisor::spawn_supervised_restart(
        "sequencer_event_bridge",
        crate::util::supervisor::RestartPolicy::DEFAULT,
        move || {
            let state = state.clone();
            async move {
                let mut rx = {
                    let executor = skotiq_sequencer::executor_handle();
                    executor.subscribe()
                };
                tracing::info!("[EVENT_SUB] Event listener task spawned");
                run_sequencer_event_loop(&mut rx, &state).await;
            }
        },
        Some(|msg: &str| {
            tracing::error!(
                target: "supervisor",
                "sequencer_event_bridge exhausted restart budget; UI will stop receiving sequencer events. Last panic: {msg}"
            );
        }),
    );

    // Replay Debug — parallel supervisor that pumps the
    // executor's structured-decision broadcast channel onto the
    // unified SkotiqEvent stream as `SequencerEvent::DecisionLogged`.
    // Runs as a sibling task to the main event loop because the two
    // channels live on independent broadcast::channel instances on the
    // executor — joining them in one select! would couple their lag
    // policies. We supervise restart so a panic on the decision side
    // does not bring the main loop down.
    let decision_state = get_state().clone();
    crate::util::supervisor::spawn_supervised_restart(
        "sequencer_decision_bridge",
        crate::util::supervisor::RestartPolicy::DEFAULT,
        move || {
            let state = decision_state.clone();
            async move {
                let mut rx = {
                    let executor = skotiq_sequencer::executor_handle();
                    executor.subscribe_decisions()
                };
                tracing::info!("[DECISION_SUB] Decision listener task spawned");
                run_decision_event_loop(&mut rx, &state).await;
            }
        },
        Some(|msg: &str| {
            tracing::error!(
                target: "supervisor",
                "sequencer_decision_bridge exhausted restart budget; replay log will stop populating. Last panic: {msg}"
            );
        }),
    );

    Ok(())
}

/// Replay Debug — bridge loop that publishes every
/// `DecisionEvent` from the executor onto the unified
/// `SkotiqEvent` stream as `SequencerEvent::DecisionLogged`.
/// Pulled out so the supervisor restart factory can call it on every
/// restart.
pub(crate) async fn run_decision_event_loop(
    rx: &mut tokio::sync::broadcast::Receiver<skotiq_sequencer::DecisionEvent>,
    state: &SharedAppState,
) {
    loop {
        let decision = match rx.recv().await {
            Ok(ev) => ev,
            Err(tokio::sync::broadcast::error::RecvError::Lagged(skipped)) => {
                tracing::warn!(
                    "[DECISION_SUB] Lagged behind sequencer decisions; skipped {} events",
                    skipped
                );
                continue;
            }
            Err(tokio::sync::broadcast::error::RecvError::Closed) => {
                tracing::info!("[DECISION_SUB] Decision channel closed; bridge exiting");
                return;
            }
        };
        let details_json = serde_json::to_string(&decision.details).unwrap_or_else(|err| {
            tracing::warn!(
                "[DECISION_SUB] Failed to serialize decision details to JSON: {}",
                err
            );
            "{}".to_string()
        });
        let payload = SequencerEvent::DecisionLogged {
            timestamp_iso: decision.timestamp.to_rfc3339(),
            category: decision.category.wire_key().to_string(),
            summary: decision.summary,
            details_json,
            node_id: decision.node_id,
            sequence_run_id: decision.sequence_run_id,
            notice: decision.notice.map(Into::into),
            stop: decision.stop.map(Into::into),
        };
        state.publish_event(SkotiqEvent::new(
            EventSeverity::Info,
            EventCategory::Sequencer,
            EventPayload::Sequencer(payload),
        ));
    }
}

/// Inner event-loop body for [`start_sequencer_event_bridges`].
/// Pulled out so the supervisor factory can call it on every restart.
pub(crate) async fn run_sequencer_event_loop(
    rx: &mut tokio::sync::broadcast::Receiver<ExecutorEvent>,
    state: &SharedAppState,
) {
    // A pause not yet followed by the run going on. A recovery the pause
    // waits behind keeps it; the run turning Running after it is the resume.
    let mut pause_outstanding = false;
    loop {
        let event = match rx.recv().await {
            Ok(ev) => ev,
            Err(tokio::sync::broadcast::error::RecvError::Lagged(skipped)) => {
                tracing::warn!(
                    "[EVENT_SUB] Lagged behind sequencer; skipped {} events",
                    skipped
                );
                continue;
            }
            Err(tokio::sync::broadcast::error::RecvError::Closed) => {
                tracing::info!("[EVENT_SUB] Sequencer event channel closed; bridge exiting");
                return;
            }
        };
        {
            tracing::debug!(
                "[EVENT_SUB] Received event: {:?}",
                std::mem::discriminant(&event)
            );
            let skotiq_event =
                translate_executor_event(&event, EventSource::Run, state, &mut pause_outstanding);

            if let Some(e) = skotiq_event {
                state.publish_event(e);
            }
        }
    }
}

/// Where an executor event comes from: the run, or a one-shot operation the
/// operator started outside it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum EventSource {
    Run,
    OneShot,
}

/// What an executor event publishes on the app's event stream, decided once
/// for both sources. `pause_outstanding` is the run's: a pause not yet
/// followed by the run going on.
pub(crate) fn translate_executor_event(
    event: &ExecutorEvent,
    source: EventSource,
    state: &SharedAppState,
    pause_outstanding: &mut bool,
) -> Option<SkotiqEvent> {
    match (event, source) {
        // A finished run is announced by `SequenceCompleted` and a
        // failed one by `SequenceFailed`, each sent just before the
        // state turns, so those states announce nothing here.
        (ExecutorEvent::StateChanged(s), EventSource::Run) => Some(SkotiqEvent::new(
            EventSeverity::Info,
            EventCategory::Sequencer,
            EventPayload::Sequencer(match s {
                ExecutorState::Recovering => return None,
                ExecutorState::Running if *pause_outstanding => {
                    *pause_outstanding = false;
                    SequencerEvent::Resumed
                }
                ExecutorState::Paused => {
                    *pause_outstanding = true;
                    let cause = skotiq_sequencer::executor_handle().pause_cause();
                    let (pause_cause, pause_detail) =
                        cause.as_ref().map(SequencerPauseCause::of).unzip();
                    SequencerEvent::Paused {
                        pause_cause,
                        pause_detail: pause_detail.flatten(),
                    }
                }
                ExecutorState::Canceled => {
                    *pause_outstanding = false;
                    SequencerEvent::Stopped {
                        sequence_run_id: skotiq_sequencer::executor_handle()
                            .active_sequence_run_id(),
                    }
                }
                _ => {
                    *pause_outstanding = false;
                    return None;
                }
            }),
        )),
        (ExecutorEvent::ActionHoldChanged { held }, EventSource::Run) => Some(SkotiqEvent::new(
            EventSeverity::Info,
            EventCategory::Sequencer,
            EventPayload::Sequencer(SequencerEvent::ActionHold { held: *held }),
        )),
        (
            ExecutorEvent::DepthGoalCompleted {
                node_id,
                filter_name,
                completion,
            },
            EventSource::Run,
        ) => Some(SkotiqEvent::new(
            EventSeverity::Info,
            EventCategory::Sequencer,
            EventPayload::Sequencer(SequencerEvent::DepthGoalCompleted {
                node_id: node_id.clone(),
                filter_name: filter_name.clone(),
                goal_id: completion.goal_id.clone(),
                revision: completion.revision,
                evidence_frames: completion.evidence_frames,
                confirmation_frames: completion.confirmation_frames,
                score: completion.score,
                threshold: completion.threshold,
            }),
        )),
        (ExecutorEvent::DitherPerformed { node_id }, EventSource::Run) => Some(SkotiqEvent::new(
            EventSeverity::Info,
            EventCategory::Sequencer,
            EventPayload::Sequencer(SequencerEvent::DitherPerformed {
                node_id: node_id.clone(),
            }),
        )),
        (ExecutorEvent::FrameWatch(event), EventSource::Run) => Some(SkotiqEvent::new(
            EventSeverity::Info,
            EventCategory::Sequencer,
            EventPayload::Sequencer(SequencerEvent::FrameWatchReport {
                kind: event.kind().to_string(),
                payload_json: event.payload_json(),
            }),
        )),
        (
            ExecutorEvent::NodeStarted {
                id,
                name,
                node_type,
                frame_type,
            },
            EventSource::Run,
        ) => Some(SkotiqEvent::new(
            EventSeverity::Info,
            EventCategory::Sequencer,
            EventPayload::Sequencer(SequencerEvent::NodeStarted {
                node_id: id.clone(),
                node_name: name.clone(),
                node_type: node_type.clone(),
                frame_type: frame_type.map(|frame_type| frame_type.as_str().to_string()),
            }),
        )),
        (ExecutorEvent::NodeCompleted { id, status }, EventSource::Run) => {
            // `Canceled` is its own wire value, not a failure. Both
            // Dart consumers already fold "canceled" onto
            // `NodeStatus.skipped`; reporting it as "failed" painted
            // a stopped run's nodes red and is the kind of untrue
            // statement this codebase treats as a defect.
            let status_str = match status {
                NodeStatus::Success => "success",
                NodeStatus::Failure => "failed",
                NodeStatus::Skipped => "skipped",
                NodeStatus::Canceled => "canceled",
                _ => "failed",
            };
            let severity = match status {
                NodeStatus::Failure => EventSeverity::Warning,
                _ => EventSeverity::Info,
            };
            Some(SkotiqEvent::new(
                severity,
                EventCategory::Sequencer,
                EventPayload::Sequencer(SequencerEvent::NodeCompleted {
                    node_id: id.clone(),
                    status: status_str.to_string(),
                }),
            ))
        }
        (ExecutorEvent::ProgressUpdated(progress), EventSource::Run) => Some(SkotiqEvent::new(
            EventSeverity::Info,
            EventCategory::Sequencer,
            EventPayload::Sequencer(SequencerEvent::Progress {
                current: progress.completed_exposures,
                total: progress.total_exposures,
            }),
        )),
        (ExecutorEvent::SequenceCompleted, EventSource::Run) => Some(SkotiqEvent::new(
            EventSeverity::Info,
            EventCategory::Sequencer,
            EventPayload::Sequencer(SequencerEvent::Completed),
        )),
        // Must be the TERMINAL `Failed` payload, not the generic
        // `Error` one: the Dart executor treats `Error` as a
        // recoverable mid-run condition, so flattening onto it left
        // the run un-finalized forever (status stuck at 'running',
        // stale active session blocking the next start).
        (ExecutorEvent::SequenceFailed { error }, EventSource::Run) => Some(SkotiqEvent::new(
            EventSeverity::Error,
            EventCategory::Sequencer,
            EventPayload::Sequencer(SequencerEvent::Failed {
                error: error.clone(),
            }),
        )),
        // Mid-run reason, so it takes the recoverable `Error` payload
        // rather than the terminal `Failed` one. Without it the real
        // cause of a failure (daylight gate, missing device, refused
        // slew) never left the Rust log.
        (
            ExecutorEvent::InstructionFailed {
                node_name, message, ..
            },
            EventSource::Run,
        ) => Some(run_error_event(
            SequencerErrorKind::StepFailed,
            format!("{}: {}", node_name, message),
            None,
        )),
        (
            ExecutorEvent::ExposureStarted {
                frame,
                total,
                filter,
                duration_secs,
            },
            EventSource::Run,
        ) => Some(SkotiqEvent::new(
            EventSeverity::Info,
            EventCategory::Sequencer,
            EventPayload::Sequencer(SequencerEvent::ExposureStarted {
                frame: *frame,
                total: *total,
                filter: filter.clone(),
                duration_secs: *duration_secs,
            }),
        )),
        (
            ExecutorEvent::ExposureCompleted {
                frame,
                total,
                duration_secs,
            },
            EventSource::Run,
        ) => Some(SkotiqEvent::new(
            EventSeverity::Info,
            EventCategory::Sequencer,
            EventPayload::Sequencer(SequencerEvent::ExposureCompleted {
                frame: *frame,
                total: *total,
                duration_secs: *duration_secs,
            }),
        )),
        (ExecutorEvent::TargetStarted { name, ra, dec }, EventSource::Run) => {
            Some(SkotiqEvent::new(
                EventSeverity::Info,
                EventCategory::Sequencer,
                EventPayload::Sequencer(SequencerEvent::TargetChanged {
                    target_name: name.clone(),
                    ra: Some(*ra),
                    dec: Some(*dec),
                }),
            ))
        }
        (ExecutorEvent::TargetCompleted { name }, EventSource::Run) => Some(SkotiqEvent::new(
            EventSeverity::Info,
            EventCategory::Sequencer,
            EventPayload::Sequencer(SequencerEvent::TargetCompleted {
                target_name: name.clone(),
            }),
        )),
        (
            ExecutorEvent::NodeProgress {
                node_id,
                instruction,
                progress_percent,
                detail,
            },
            EventSource::Run,
        ) => {
            // DepthLock ingestion rides the same single executor
            // subscription: a cheap try_send per saved light, never a
            // second receiver on the broadcast.
            if let skotiq_sequencer::ProgressDetail::FrameAccepted {
                save_path: Some(path),
                capture,
                ..
            } = detail.as_ref()
            {
                crate::depthlock_service::notify_frame_saved(path, &capture.frame_type);
            }
            if let Some(fact) = typed_sequencer_event_from_progress_detail(node_id, detail) {
                state.publish_event(SkotiqEvent::new(
                    EventSeverity::Info,
                    EventCategory::Sequencer,
                    EventPayload::Sequencer(fact),
                ));
            }
            Some(SkotiqEvent::new(
                EventSeverity::Info,
                EventCategory::Sequencer,
                EventPayload::Sequencer(instruction_progress_event(
                    node_id,
                    instruction,
                    *progress_percent,
                    detail,
                )),
            ))
        }
        (ExecutorEvent::Error { message }, EventSource::Run) => Some(run_error_event(
            SequencerErrorKind::StepFailed,
            message.clone(),
            None,
        )),
        (ExecutorEvent::Canceled, EventSource::Run) => Some(run_error_event(
            SequencerErrorKind::Canceled,
            "Sequence canceled".to_string(),
            None,
        )),
        (ExecutorEvent::Warning { message }, EventSource::Run) => Some(run_error_event(
            SequencerErrorKind::Advisory,
            message.clone(),
            None,
        )),
        (ExecutorEvent::NoticedWarning { notice, message }, EventSource::Run) => {
            Some(run_error_event(
                SequencerErrorKind::Advisory,
                message.clone(),
                Some(notice.clone().into()),
            ))
        }
        (ExecutorEvent::StepProblem { message }, EventSource::Run) => Some(run_error_event(
            SequencerErrorKind::StepProblem,
            message.clone(),
            None,
        )),
        (ExecutorEvent::RunEnding { note }, EventSource::Run) => Some(SkotiqEvent::new(
            EventSeverity::Info,
            EventCategory::Sequencer,
            EventPayload::Sequencer(SequencerEvent::RunEnding { note: note.clone() }),
        )),
        (ExecutorEvent::RunHeld { message }, EventSource::Run) => Some(run_error_event(
            SequencerErrorKind::RunHeld,
            message.clone(),
            None,
        )),
        (ExecutorEvent::MeridianFlipProgress { event }, EventSource::Run) => {
            Some(SkotiqEvent::new(
                EventSeverity::Info,
                EventCategory::Sequencer,
                EventPayload::Sequencer(SequencerEvent::InstructionProgress {
                    node_id: "__meridian_flip__".to_string(),
                    instruction:
                        skotiq_sequencer::meridian_flip_executor::MERIDIAN_FLIP_INSTRUCTION
                            .to_string(),
                    progress_percent: 0.0,
                    detail: "Meridian flip".to_string(),
                    report: InstructionProgressDetail::MeridianFlip {
                        report: crate::event::sequencer::FlipReport::from(event),
                    },
                }),
            ))
        }
        (
            ExecutorEvent::MeridianFlipOutcome {
                outcome,
                target_name,
                new_pier_side,
                duration_secs,
                attempts,
                failed_steps,
                error,
                action_taken,
            },
            EventSource::Run,
        ) => {
            // Severity drives the operator-facing escalation paths
            // (audible alert / push). A failed flip is Critical: the
            // mount may be on the wrong side of the pier and every
            // subsequent frame is suspect. A flip that only succeeded
            // after retries is a Warning — it worked, but the recenter
            // wobbled and the operator should look at the framing.
            // The pier-change notice comes before the verdict and
            // only says the mount reached its new side.
            use skotiq_sequencer::meridian_flip_executor::FlipOutcome;
            let severity = match outcome {
                FlipOutcome::PierChanged => EventSeverity::Info,
                FlipOutcome::Success if failed_steps.is_empty() => EventSeverity::Info,
                FlipOutcome::Success | FlipOutcome::Aborted => EventSeverity::Warning,
                FlipOutcome::Failed => EventSeverity::Critical,
            };
            tracing::info!(
                "[EVENT_SUB] Meridian flip outcome: {} for '{}' after {} attempt{} \
                 ({} failed step{})",
                outcome,
                target_name,
                attempts,
                if *attempts == 1 { "" } else { "s" },
                failed_steps.len(),
                if failed_steps.len() == 1 { "" } else { "s" }
            );
            Some(SkotiqEvent::new(
                severity,
                EventCategory::Sequencer,
                EventPayload::Sequencer(SequencerEvent::MeridianFlipOutcome {
                    outcome: (*outcome).into(),
                    target_name: target_name.clone(),
                    new_pier_side: new_pier_side.clone(),
                    duration_secs: *duration_secs,
                    attempts: *attempts,
                    failed_steps: failed_steps.clone(),
                    error: error.clone(),
                    action_taken: action_taken.clone(),
                }),
            ))
        }
        (
            ExecutorEvent::TriggerFired {
                trigger_id,
                trigger_name,
                action,
            },
            EventSource::Run,
        ) => {
            if *action == skotiq_sequencer::TriggerFiredAction::Continue {
                tracing::debug!(
                    "Trigger fired: {} ({}) - {:?}",
                    trigger_name,
                    trigger_id,
                    action
                );
            } else {
                tracing::info!(
                    "Trigger fired: {} ({}) - {:?}",
                    trigger_name,
                    trigger_id,
                    action
                );
            }
            Some(SkotiqEvent::new(
                EventSeverity::Info,
                EventCategory::Sequencer,
                EventPayload::Sequencer(SequencerEvent::TriggerFired {
                    night_end: crate::event::sequencer::SequencerNightEnd::of_trigger(trigger_id),
                    trigger_id: trigger_id.clone(),
                    trigger_name: trigger_name.clone(),
                    action: (*action).into(),
                }),
            ))
        }
        (ExecutorEvent::RuntimeConfigUpdated { what }, EventSource::Run) => {
            // Internal housekeeping — logged, never surfaced to the
            // operator's event feed.
            //
            // It must not ride a `SequencerEvent::Error` payload: the
            // Dart display layer derives an event's title and criticality
            // from the PAYLOAD type, so an Error payload reads as an error
            // however benign its severity claims to be. Nothing in Dart
            // consumes this event and it fires roughly every 30 s, so on
            // the feed it would only evict the events that matter.
            tracing::info!("[EVENT_SUB] Runtime config updated: {}", what);
            None
        }
        // A ladder's start and its giving up are Critical, so the
        // audible alert and the push notification fire for them.
        (ExecutorEvent::RecoveryStarted { context }, EventSource::Run) => Some(SkotiqEvent::new(
            EventSeverity::Critical,
            EventCategory::Sequencer,
            EventPayload::Sequencer(recovery_event(RecoveryStage::Started, context)),
        )),
        (ExecutorEvent::RecoveryProgress { context }, EventSource::Run) => Some(SkotiqEvent::new(
            EventSeverity::Warning,
            EventCategory::Sequencer,
            EventPayload::Sequencer(recovery_event(RecoveryStage::Progress, context)),
        )),
        (ExecutorEvent::RecoveryCompleted { context }, EventSource::Run) => Some(SkotiqEvent::new(
            EventSeverity::Info,
            EventCategory::Sequencer,
            EventPayload::Sequencer(recovery_event(RecoveryStage::Completed, context)),
        )),
        (
            ExecutorEvent::RecoveryGaveUp {
                context,
                aborted_by_user,
            },
            EventSource::Run,
        ) => Some(SkotiqEvent::new(
            EventSeverity::Critical,
            EventCategory::Sequencer,
            EventPayload::Sequencer(recovery_event(
                RecoveryStage::GaveUp {
                    aborted_by_user: *aborted_by_user,
                },
                context,
            )),
        )),
        // A run's autofocus reaches the focus panel exactly as one
        // started by hand: the same focuser property, the same
        // payload. Its outcome rides a sibling property, since no
        // call returns it to Dart; a one-shot's outcome goes out too, for
        // every window other than the caller that drew the sweep.
        (ExecutorEvent::AutofocusProgress { focuser_id, detail }, EventSource::Run) => {
            crate::util::executor_event_bridge::publish_autofocus_progress(
                state,
                focuser_id,
                detail.clone(),
            );
            None
        }
        (
            ExecutorEvent::AutofocusFinished {
                focuser_id,
                status,
                message,
                result_json,
            },
            source,
        ) => {
            crate::util::executor_event_bridge::publish_autofocus_finished(
                state,
                focuser_id,
                *status,
                message.as_deref(),
                result_json.as_deref(),
                source == EventSource::Run,
            );
            None
        }
        // translate the Rust executor's plugin-
        // node request into the typed sequencer event Dart
        // subscribes to. The Dart `SequenceExecutor` consumes
        // this, dispatches to `PluginNodeExecutor.run`, and
        // calls `api_sequencer_plugin_node_finished` to reply.
        (
            ExecutorEvent::PluginNodeRequested {
                node_id,
                request_id,
                plugin_id,
                node_type_id,
                config_json,
                display_name,
                timeout_secs,
            },
            EventSource::Run,
        ) => {
            tracing::info!(
                "[EVENT_SUB] PluginNodeRequested received: node={} ({}/{})",
                node_id,
                plugin_id,
                node_type_id,
            );
            Some(SkotiqEvent::new(
                EventSeverity::Info,
                EventCategory::Sequencer,
                EventPayload::Sequencer(SequencerEvent::PluginNodeRequested {
                    node_id: node_id.clone(),
                    request_id: request_id.clone(),
                    plugin_id: plugin_id.clone(),
                    node_type_id: node_type_id.clone(),
                    config_json: config_json.clone(),
                    display_name: display_name.clone(),
                    timeout_secs: *timeout_secs,
                }),
            ))
        }
        // A one-shot operation outside a run: only what a person can read
        // goes out, as standalone errors and warnings, since there is no run
        // for anything downstream to read it as failing or carrying on.
        (
            ExecutorEvent::Error { message } | ExecutorEvent::SequenceFailed { error: message },
            EventSource::OneShot,
        ) => Some(standalone_error_event(
            EventSeverity::Error,
            message.clone(),
        )),
        (
            ExecutorEvent::Warning { message }
            | ExecutorEvent::NoticedWarning { message, .. }
            | ExecutorEvent::StepProblem { message }
            | ExecutorEvent::RunHeld { message },
            EventSource::OneShot,
        ) => Some(standalone_error_event(
            EventSeverity::Warning,
            message.clone(),
        )),
        // A run's own events: a one-shot operation has no run to report them
        // for, its sweep points are published by its caller, and its step's
        // failure is the operation's result, which its caller reports.
        (
            ExecutorEvent::StateChanged { .. }
            | ExecutorEvent::ActionHoldChanged { .. }
            | ExecutorEvent::DepthGoalCompleted { .. }
            | ExecutorEvent::DitherPerformed { .. }
            | ExecutorEvent::FrameWatch { .. }
            | ExecutorEvent::NodeStarted { .. }
            | ExecutorEvent::NodeCompleted { .. }
            | ExecutorEvent::ProgressUpdated { .. }
            | ExecutorEvent::SequenceCompleted
            | ExecutorEvent::InstructionFailed { .. }
            | ExecutorEvent::ExposureStarted { .. }
            | ExecutorEvent::ExposureCompleted { .. }
            | ExecutorEvent::TargetStarted { .. }
            | ExecutorEvent::TargetCompleted { .. }
            | ExecutorEvent::NodeProgress { .. }
            | ExecutorEvent::Canceled
            | ExecutorEvent::RunEnding { .. }
            | ExecutorEvent::MeridianFlipProgress { .. }
            | ExecutorEvent::MeridianFlipOutcome { .. }
            | ExecutorEvent::TriggerFired { .. }
            | ExecutorEvent::RuntimeConfigUpdated { .. }
            | ExecutorEvent::RecoveryStarted { .. }
            | ExecutorEvent::RecoveryProgress { .. }
            | ExecutorEvent::RecoveryCompleted { .. }
            | ExecutorEvent::RecoveryGaveUp { .. }
            | ExecutorEvent::AutofocusProgress { .. }
            | ExecutorEvent::PluginNodeRequested { .. },
            EventSource::OneShot,
        ) => None,
    }
}

/// A one-shot operation's error or warning. No decision row goes out from a
/// one-shot operation, so nothing here is announced elsewhere.
fn standalone_error_event(severity: EventSeverity, message: String) -> SkotiqEvent {
    SkotiqEvent::new(
        severity,
        EventCategory::Sequencer,
        EventPayload::Sequencer(SequencerEvent::Error {
            message,
            kind: SequencerErrorKind::Standalone,
            notice: None,
        }),
    )
}

/// Wait until nothing listens to the executor's events: a test that ended a
/// moment ago may still be letting go of its listeners, and a second live
/// bridge would publish every event twice.
#[cfg(test)]
pub(crate) async fn wait_for_no_event_listeners() {
    for _ in 0..200 {
        if skotiq_sequencer::executor_handle().event_subscriber_count() == 0 {
            return;
        }
        tokio::time::sleep(std::time::Duration::from_millis(25)).await;
    }
}

/// Start the event bridges and wait until the bridge's listener is attached:
/// the bridge subscribes from a task on the bridge runtime, so a run started
/// before that would announce into nothing.
#[cfg(test)]
pub(crate) async fn start_sequencer_event_bridges_and_wait() {
    start_sequencer_event_bridges().expect("the event bridges start");
    for _ in 0..400 {
        if skotiq_sequencer::executor_handle().event_subscriber_count() > 0 {
            return;
        }
        tokio::time::sleep(std::time::Duration::from_millis(25)).await;
    }
    panic!("the sequencer event bridge never attached to the executor");
}

/// A run's error-payload event of `kind`, at the severity that kind has.
fn run_error_event(
    kind: SequencerErrorKind,
    message: String,
    notice: Option<crate::event::sequencer::SequencerNotice>,
) -> crate::event::bus::SkotiqEvent {
    SkotiqEvent::new(
        kind.run_severity(),
        EventCategory::Sequencer,
        EventPayload::Sequencer(SequencerEvent::Error {
            message,
            kind,
            notice,
        }),
    )
}

#[cfg(test)]
mod instruction_progress_tests {
    use crate::api::sequencer::event_translation::instruction_progress_event;
    use crate::event::sequencer::{InstructionProgressDetail, SequencerEvent};
    use skotiq_sequencer::ProgressDetail;

    /// A step's progress is one event carrying its words and its report.
    #[test]
    fn a_step_report_is_one_event_with_its_words_and_its_fields() {
        let detail = ProgressDetail::Center {
            attempt: 2,
            max_attempts: 3,
            last_separation_arcsec: Some(41.5),
            solved_ra_hours: Some(5.5),
            solved_dec_degrees: Some(-5.25),
        };
        let SequencerEvent::InstructionProgress {
            node_id,
            instruction,
            progress_percent,
            detail: words,
            report,
        } = instruction_progress_event("center-1", "Center", 66.0, &detail)
        else {
            panic!("a step report is an InstructionProgress");
        };
        assert_eq!(
            (node_id.as_str(), instruction.as_str()),
            ("center-1", "Center")
        );
        assert_eq!(progress_percent, 66.0);
        assert_eq!(words, detail.detail_text());
        assert_eq!(
            report,
            InstructionProgressDetail::Center {
                attempt: 2,
                max_attempts: 3,
                last_separation_arcsec: Some(41.5),
                solved_ra_hours: Some(5.5),
                solved_dec_degrees: Some(-5.25),
            }
        );
    }

    /// A step that reports only in words is the `Generic` kind; the words are
    /// the event's detail.
    #[test]
    fn words_alone_are_the_generic_kind() {
        let detail = ProgressDetail::Generic("Waiting for dark".to_string());
        let SequencerEvent::InstructionProgress {
            detail: words,
            report,
            ..
        } = instruction_progress_event("wait", "Wait", 0.0, &detail)
        else {
            panic!("a step report is an InstructionProgress");
        };
        assert_eq!(words, "Waiting for dark");
        assert_eq!(report, InstructionProgressDetail::Generic);
    }
}

#[cfg(test)]
mod frame_event_capture_tests {
    use crate::api::sequencer::event_translation::typed_sequencer_event_from_progress_detail;
    use crate::event::sequencer::SequencerEvent;
    use skotiq_sequencer::scheduling::FrameCaptureMetadata;
    use skotiq_sequencer::ProgressDetail;

    /// One populated capture payload. Deliberately all-distinct and non-default
    /// so a `Default::default()` in the mapping cannot pass for the real thing.
    fn populated_capture() -> FrameCaptureMetadata {
        FrameCaptureMetadata {
            gain: Some(139),
            gain_is_iso: true,
            offset: Some(21),
            sensor_temp_c: Some(-9.5),
            cooler_power_percent: Some(63.5),
            mount_ra_hours: Some(5.5),
            mount_dec_degrees: Some(-5.25),
            mount_altitude_deg: Some(48.5),
            mount_azimuth_deg: Some(171.25),
            pier_side: Some("West".to_string()),
            focuser_position: Some(31_705),
            focuser_temperature_c: Some(4.25),
            rotator_angle_deg: Some(212.5),
            guide_rms: Some(skotiq_sequencer::GuideRmsPx {
                ra: 0.4,
                dec: 0.3,
                total: 0.5,
            }),
            exposure_secs: 120.0,
            bin_x: 2,
            bin_y: 2,
            frame_type: "Dark".to_string(),
            target_id: Some("tgt-evt".to_string()),
        }
    }

    /// The hop out of the sequencer's own progress payload and onto the typed
    /// FRB event Dart receives.
    ///
    /// A verifier replaced both arms' `capture: capture.into()` with
    /// `Default::default()` and all 1159 bridge tests stayed green — the whole
    /// per-frame metadata path is dead from here on, and `captured_images` goes
    /// back to NULL gain / offset / temperature / pointing, with the FITS file
    /// on disk still carrying every one of them. Nothing else crosses this
    /// boundary, so nothing else can catch it.
    #[test]
    fn accepted_frame_event_forwards_the_capture_payload() {
        let capture = populated_capture();
        let detail = ProgressDetail::FrameAccepted {
            frame: 7,
            total: 10,
            hfr: Some(2.4),
            eccentricity: Some(0.31),
            star_count: Some(412),
            accepted_total: 7,
            rejected_total: 0,
            save_path: Some("/captures/evt_0007.fits".to_string()),
            capture: capture.clone(),
        };

        let event = typed_sequencer_event_from_progress_detail("node-7", &detail)
            .expect("FrameAccepted has a typed bridge variant");

        match event {
            SequencerEvent::FrameAccepted {
                capture: forwarded, ..
            } => {
                assert_eq!(forwarded, (&capture).into());
                // The frame's row records the guide RMS from this payload, at
                // insert, rather than from the frame watch's later report.
                assert_eq!(forwarded.guide_rms_ra_px, Some(0.4));
                assert_eq!(forwarded.guide_rms_dec_px, Some(0.3));
                assert_eq!(forwarded.guide_rms_total_px, Some(0.5));
            }
            other => panic!("expected FrameAccepted, got {:?}", other),
        }
    }

    #[test]
    fn rejected_frame_event_forwards_the_capture_payload() {
        // A rejected frame is still on disk and still gets a row, so this arm
        // carries exactly the same obligation as the accepted one — and drifted
        // apart from it precisely because nothing held the two together.
        let capture = populated_capture();
        let detail = ProgressDetail::FrameRejected {
            frame: 8,
            total: 10,
            reason: skotiq_sequencer::quality::RejectReason::HfrAboveLimit {
                hfr: 4.9,
                limit: 3.5,
            },
            hfr: Some(4.9),
            eccentricity: Some(0.62),
            star_count: Some(88),
            reject_path: "/captures/Reject/evt_0008.fits".to_string(),
            consecutive_rejects: 1,
            accepted_total: 7,
            rejected_total: 1,
            likely_cause: None,
            evidence: Vec::new(),
            sky_brightness_at_capture: None,
            cloud_cover_at_capture: None,
            wind_at_capture: None,
            guide_rms_at_capture: None,
            sensor_temp_at_capture: None,
            capture: capture.clone(),
        };

        let event = typed_sequencer_event_from_progress_detail("node-7", &detail)
            .expect("FrameRejected has a typed bridge variant");

        match event {
            SequencerEvent::FrameRejected {
                capture: forwarded,
                reason,
                ..
            } => {
                assert_eq!(forwarded, (&capture).into());
                assert_eq!(reason, "HFR 4.90 px exceeds absolute threshold 3.50 px");
            }
            other => panic!("expected FrameRejected, got {:?}", other),
        }
    }
}

#[cfg(test)]
mod event_bridge_idempotence_tests {

    use crate::api::sequencer::event_bridge::start_sequencer_event_bridges;

    /// Wait for the executor's event-broadcast receiver count to stop changing,
    /// so the assertion is not racing the supervised task's first `subscribe()`.
    async fn settled_subscriber_count() -> usize {
        let mut last = usize::MAX;
        for _ in 0..40 {
            tokio::time::sleep(std::time::Duration::from_millis(25)).await;
            let count = skotiq_sequencer::executor_handle().event_subscriber_count();
            if count == last {
                return count;
            }
            last = count;
        }
        last
    }

    /// A second copy of the bridges republishes everything onto the unified
    /// event stream: one failed node then produced two identical Critical
    /// toasts and two Session Report lines.
    ///
    /// Asserts the RECEIVER count on the executor, not a call counter: the
    /// defect is a second live listener, and only that number can tell whether
    /// events are being duplicated.
    #[tokio::test]
    async fn subscribing_again_does_not_add_a_second_event_listener() {
        // Other tests listen to the same executor for their own runs.
        let _serialized = crate::simulator::sim_singleton_test_lock().lock().await;
        crate::api::sequencer::event_bridge::wait_for_no_event_listeners().await;
        start_sequencer_event_bridges().expect("first start should succeed");
        let after_first = settled_subscriber_count().await;
        assert_eq!(
            after_first, 1,
            "the bridge should hold exactly one listener after the first subscribe"
        );

        start_sequencer_event_bridges().expect("second start should still succeed");
        start_sequencer_event_bridges().expect("third start should still succeed");

        assert_eq!(
            settled_subscriber_count().await,
            1,
            "re-subscribing must not stand up another listener; a second one \
             duplicates every sequencer event on the way to the UI"
        );
    }
}

#[cfg(test)]
mod terminal_announcement_tests {
    use super::run_sequencer_event_loop;
    use crate::event::bus::EventPayload;
    use crate::event::sequencer::SequencerEvent;
    use crate::state::get_state;
    use skotiq_sequencer::{ExecutorEvent, ExecutorState};

    /// Sequencer lifecycle events and end notes the bridge publishes for
    /// `sent`, in order.
    async fn published_for(sent: Vec<ExecutorEvent>) -> Vec<SequencerEvent> {
        let _serialized = crate::simulator::sim_singleton_test_lock().lock().await;
        let mut published = get_state().event_bus.subscribe();
        let (tx, mut rx) = tokio::sync::broadcast::channel(16);
        for event in sent {
            tx.send(event).expect("the bridge loop holds a receiver");
        }
        drop(tx);
        run_sequencer_event_loop(&mut rx, get_state()).await;

        let mut out = Vec::new();
        while let Ok(event) = published.try_recv() {
            if let EventPayload::Sequencer(
                e @ (SequencerEvent::Completed
                | SequencerEvent::Failed { .. }
                | SequencerEvent::Paused { .. }
                | SequencerEvent::Resumed
                | SequencerEvent::Stopped { .. }
                | SequencerEvent::RunEnding { .. }),
            ) = event.payload
            {
                out.push(e);
            }
        }
        out
    }

    /// A run that finishes sends `SequenceCompleted` and then its state turns
    /// Completed. The rig log showed `Completed` twice for one run.
    #[tokio::test]
    async fn a_finished_run_is_announced_once() {
        let published = published_for(vec![
            ExecutorEvent::SequenceCompleted,
            ExecutorEvent::StateChanged(ExecutorState::Completed),
        ])
        .await;
        assert!(
            matches!(published.as_slice(), [SequencerEvent::Completed]),
            "{published:?}"
        );
    }

    /// What the run's end waits for or did reaches every client as its own
    /// event, not only the host's log.
    #[tokio::test]
    async fn the_runs_end_note_is_published() {
        let published = published_for(vec![ExecutorEvent::RunEnding {
            note: "Guiding stopped because the run failed".into(),
        }])
        .await;
        assert!(
            matches!(
                published.as_slice(),
                [SequencerEvent::RunEnding { note }]
                    if note == "Guiding stopped because the run failed"
            ),
            "{published:?}"
        );
    }

    #[tokio::test]
    async fn a_failed_run_is_announced_once() {
        let published = published_for(vec![
            ExecutorEvent::SequenceFailed {
                error: "slew refused".into(),
            },
            ExecutorEvent::StateChanged(ExecutorState::Failed),
        ])
        .await;
        assert!(
            matches!(published.as_slice(), [SequencerEvent::Failed { .. }]),
            "{published:?}"
        );
    }

    #[tokio::test]
    async fn a_pause_and_a_cancel_are_announced_from_the_state() {
        let published = published_for(vec![
            ExecutorEvent::StateChanged(ExecutorState::Paused),
            ExecutorEvent::StateChanged(ExecutorState::Running),
            ExecutorEvent::StateChanged(ExecutorState::Canceled),
        ])
        .await;
        assert!(
            matches!(
                published.as_slice(),
                [
                    SequencerEvent::Paused { .. },
                    SequencerEvent::Resumed,
                    SequencerEvent::Stopped { .. }
                ]
            ),
            "{published:?}"
        );
    }

    fn states(states: &[ExecutorState]) -> Vec<ExecutorEvent> {
        states
            .iter()
            .copied()
            .map(ExecutorEvent::StateChanged)
            .collect()
    }

    /// A run that starts, or comes back from a recovery nobody paused, was
    /// never paused and is not resumed.
    #[tokio::test]
    async fn running_without_a_pause_announces_no_resume() {
        use ExecutorState::{Recovering, Running};
        let published = published_for(states(&[Running, Recovering, Running])).await;
        assert!(published.is_empty(), "{published:?}");
    }

    /// A resume while a recovery holds the run leaves it recovering: the run
    /// resumes when the recovery ends, and is announced then.
    #[tokio::test]
    async fn a_resume_behind_a_recovery_is_announced_when_the_run_goes_on() {
        use ExecutorState::{Paused, Recovering, Running};
        let held = published_for(states(&[Paused, Recovering])).await;
        assert!(
            matches!(held.as_slice(), [SequencerEvent::Paused { .. }]),
            "{held:?}"
        );
        let resumed = published_for(states(&[Paused, Recovering, Running])).await;
        assert!(
            matches!(
                resumed.as_slice(),
                [SequencerEvent::Paused { .. }, SequencerEvent::Resumed]
            ),
            "{resumed:?}"
        );
    }
}

#[cfg(test)]
mod reader_pin_tests {
    use super::run_sequencer_event_loop;
    use crate::event::bus::EventPayload;
    use crate::event::sequencer::{RecoverySnapshot, RecoveryStage, SequencerEvent};
    use crate::state::get_state;
    use skotiq_sequencer::recovery::{RecoveryCause, RecoveryContext, RecoveryPhase};
    use skotiq_sequencer::{ExecutorEvent, ProgressDetail};

    fn step(detail: ProgressDetail) -> ExecutorEvent {
        ExecutorEvent::NodeProgress {
            node_id: "n1".to_string(),
            instruction: "Step".to_string(),
            progress_percent: 40.0,
            detail: Box::new(detail),
        }
    }

    fn context(phase: RecoveryPhase) -> Box<RecoveryContext> {
        let mut ctx = RecoveryContext::new(RecoveryCause::Custom("Dew".to_string()), 30.0, 300.0);
        ctx.started_at = "2026-11-27T03:00:00Z".parse().expect("time");
        ctx.last_attempt_at = Some("2026-11-27T03:01:30Z".parse().expect("time"));
        ctx.attempt_count = 2;
        ctx.phase = phase;
        ctx.last_error = Some("still lost".to_string());
        Box::new(ctx)
    }

    /// The step report kinds the app reads by their fields; every other kind
    /// it reads by name only.
    const READ_BY_FIELD: [&str; 11] = [
        "Exposure",
        "Filter",
        "TargetWaiting",
        "FlipHold",
        "Center",
        "Autofocus",
        "Thermal",
        "MeridianFlipRetry",
        "SmartExposure",
        "ExposureAdjusted",
        "MeridianFlip",
    ];

    /// What a reader takes from a published event: its kind, its severity
    /// and the fields the app reads.
    fn reading(severity: crate::event::equipment::EventSeverity, event: &SequencerEvent) -> String {
        match event {
            SequencerEvent::InstructionProgress {
                node_id,
                instruction,
                progress_percent,
                detail,
                report,
            } => {
                let tagged = serde_json::to_value(report).expect("a report serializes");
                let (kind, fields) = match tagged {
                    serde_json::Value::String(kind) => (kind, String::new()),
                    serde_json::Value::Object(tagged) => {
                        let (kind, fields) = tagged.into_iter().next().expect("one kind");
                        let fields = match (kind.as_str(), fields) {
                            ("MeridianFlip", serde_json::Value::Object(flip)) => {
                                flip["report"].to_string()
                            }
                            (_, fields) => fields.to_string(),
                        };
                        (kind, fields)
                    }
                    other => panic!("unexpected report {other}"),
                };
                let fields = if READ_BY_FIELD.contains(&kind.as_str()) {
                    fields
                } else {
                    String::new()
                };
                format!(
                    "{severity:?} InstructionProgress {node_id} {instruction} {progress_percent} \
                     [{detail}] {kind} {fields}"
                )
            }
            SequencerEvent::Recovery { stage, snapshot } => {
                let RecoverySnapshot {
                    started_at_iso,
                    cause_kind,
                    cause_custom_label,
                    last_attempt_at_iso,
                    attempt_count,
                    max_attempts,
                    retry_interval_secs,
                    max_duration_secs,
                    phase,
                    last_error,
                } = snapshot;
                let (name, aborted) = match stage {
                    RecoveryStage::Started => ("RecoveryStarted", String::new()),
                    RecoveryStage::Progress => ("RecoveryProgress", String::new()),
                    RecoveryStage::Completed => ("RecoveryCompleted", String::new()),
                    RecoveryStage::GaveUp { aborted_by_user } => {
                        ("RecoveryGaveUp", format!(" aborted={aborted_by_user}"))
                    }
                };
                format!(
                    "{severity:?} {name} {started_at_iso} {cause_kind} {cause_custom_label:?} \
                     {last_attempt_at_iso:?} {attempt_count}/{max_attempts} {retry_interval_secs} \
                     {max_duration_secs} {phase} {last_error:?}{aborted}"
                )
            }
            other => {
                let debug = format!("{other:?}");
                let name = debug
                    .split([' ', '{', '('])
                    .next()
                    .expect("a split has a first piece");
                format!("{severity:?} {name}")
            }
        }
    }

    /// Every sequencer event the bridge publishes for `sent`, in order, as
    /// its reading.
    async fn readings_for(sent: Vec<ExecutorEvent>) -> Vec<String> {
        let _serialized = crate::simulator::sim_singleton_test_lock().lock().await;
        let mut published = get_state().event_bus.subscribe();
        let (tx, mut rx) = tokio::sync::broadcast::channel(64);
        for event in sent {
            tx.send(event).expect("the bridge loop holds a receiver");
        }
        drop(tx);
        run_sequencer_event_loop(&mut rx, get_state()).await;

        let mut out = Vec::new();
        while let Ok(event) = published.try_recv() {
            if let EventPayload::Sequencer(e) = &event.payload {
                out.push(reading(event.severity, e));
            }
        }
        out
    }

    /// The step reports and recovery events the app reads arrive with the
    /// kinds, fields and severities it reads them by.
    #[tokio::test]
    async fn step_reports_and_recovery_reach_the_app_as_it_reads_them() {
        let readings = readings_for(vec![
            step(ProgressDetail::Generic("Waiting for dark".to_string())),
            step(ProgressDetail::Exposure {
                frame: 3,
                total: 12,
                duration_secs: 180.0,
            }),
            step(ProgressDetail::Filter {
                name: "Ha".to_string(),
                position: Some(4),
            }),
            step(ProgressDetail::TargetWaiting {
                target: "M31".to_string(),
                condition: "altitude".to_string(),
                altitude_deg: Some(12.0),
                floor_deg: None,
            }),
            step(ProgressDetail::FlipHold {
                exposure_secs: 300.0,
                fires_in_secs: -20.0,
                hour_angle_hours: 0.05,
                threshold_min: 5.0,
                tracking_stop_message: None,
            }),
            step(ProgressDetail::Center {
                attempt: 2,
                max_attempts: 3,
                last_separation_arcsec: Some(41.5),
                solved_ra_hours: None,
                solved_dec_degrees: None,
            }),
            step(ProgressDetail::Autofocus {
                step: 5,
                total_steps: 9,
                current_hfr: Some(2.75),
                star_count: None,
            }),
            step(ProgressDetail::Thermal {
                current_temp_c: Some(-4.5),
                target_temp_c: Some(-10.0),
                cooler_power_percent: None,
            }),
            step(ProgressDetail::MeridianFlipRetry {
                failed_attempt: 2,
                max_attempts: 4,
                retry_in_secs: 60.0,
            }),
            step(ProgressDetail::SmartExposure {
                current_filter: "OIII".to_string(),
                plan_index: 1,
                total_plans: 3,
                frame_in_plan: 7,
                total_frames: 20,
            }),
            step(ProgressDetail::ExposureAdjusted {
                adapted_secs: 240.0,
                nominal_secs: 300.0,
                sky_brightness_mag: Some(19.2),
                filter: Some("L".to_string()),
                reason: skotiq_sequencer::scheduling::AdaptiveExposureReason::Adapted,
                unchanged: false,
            }),
            step(ProgressDetail::IntegrationBudget {
                target_id: "t1".to_string(),
                filter: "L".to_string(),
                completed_secs: 600.0,
                budget_secs: 3600.0,
                fraction: 0.25,
                budget_met: false,
            }),
            step(ProgressDetail::PhotometrySummary {
                target_designation: "SN 2026abc".to_string(),
                filter: "V".to_string(),
                frames_captured: 30,
                cadence_breaks: 1,
                last_reject_reason: None,
            }),
            ExecutorEvent::MeridianFlipProgress {
                event: skotiq_sequencer::meridian_events::MeridianFlipEvent::Progress {
                    percent: 40,
                },
            },
            ExecutorEvent::RecoveryStarted {
                context: context(RecoveryPhase::Waiting),
            },
            ExecutorEvent::RecoveryProgress {
                context: context(RecoveryPhase::Attempting),
            },
            ExecutorEvent::RecoveryCompleted {
                context: context(RecoveryPhase::Recovered),
            },
            ExecutorEvent::RecoveryGaveUp {
                context: context(RecoveryPhase::GaveUp),
                aborted_by_user: true,
            },
        ])
        .await;
        let expected = [
            "Info InstructionProgress n1 Step 40 [Waiting for dark] Generic ",
            "Info InstructionProgress n1 Step 40 [Frame 3/12 (180.0s)] Exposure {\"duration_secs\":180.0,\"frame\":3,\"total\":12}",
            "Info InstructionProgress n1 Step 40 [Ha (pos 4)] Filter {\"name\":\"Ha\",\"position\":4}",
            "Info InstructionProgress n1 Step 40 [Waiting for M31: altitude] TargetWaiting {\"altitude_deg\":12.0,\"condition\":\"altitude\",\"floor_deg\":null,\"target\":\"M31\"}",
            "Info InstructionProgress n1 Step 40 [Waiting for the meridian flip before the next 300s exposure: the flip became due 20s ago (hour angle +0.05h, threshold 5 min past meridian) and would interrupt the frame] FlipHold {\"exposure_secs\":300.0,\"fires_in_secs\":-20.0,\"hour_angle_hours\":0.05,\"threshold_min\":5.0}",
            "Info InstructionProgress n1 Step 40 [attempt 2/3 sep 41.5\"] Center {\"attempt\":2,\"last_separation_arcsec\":41.5,\"max_attempts\":3,\"solved_dec_degrees\":null,\"solved_ra_hours\":null}",
            "Info InstructionProgress n1 Step 40 [step 5/9 HFR 2.75] Autofocus {\"current_hfr\":2.75,\"star_count\":null,\"step\":5,\"total_steps\":9}",
            "Info InstructionProgress n1 Step 40 [-4.5°C → -10.0°C] Thermal {\"cooler_power_percent\":null,\"current_temp_c\":-4.5,\"target_temp_c\":-10.0}",
            "Info InstructionProgress n1 Step 40 [attempt 2/4 failed, retrying in 60s] MeridianFlipRetry {\"failed_attempt\":2,\"max_attempts\":4,\"retry_in_secs\":60.0}",
            "Info InstructionProgress n1 Step 40 [OIII 7/20 (plan 2/3)] SmartExposure {\"current_filter\":\"OIII\",\"frame_in_plan\":7,\"plan_index\":1,\"total_frames\":20,\"total_plans\":3}",
            "Info ExposureAdjusted",
            "Info InstructionProgress n1 Step 40 [240 s exposures, adjusted from 300 s for the sky (19.2 mag/arcsec²)] ExposureAdjusted {\"adapted_secs\":240.0,\"filter\":\"L\",\"nominal_secs\":300.0,\"reason\":\"adapted\",\"sky_brightness_mag\":19.2,\"unchanged\":false}",
            "Info IntegrationBudget",
            "Info InstructionProgress n1 Step 40 [L 600s / 3600s] IntegrationBudget ",
            "Info PhotometrySummary",
            "Info InstructionProgress n1 Step 40 [SN 2026abc V burst complete: 30 frames, 1 cadence breaks] PhotometrySummary ",
            "Info InstructionProgress __meridian_flip__ MeridianFlip 0 [Meridian flip] MeridianFlip {\"Progress\":{\"percent\":40}}",
            "Critical RecoveryStarted 2026-11-27T03:00:00+00:00 Custom Some(\"Dew\") Some(\"2026-11-27T03:01:30+00:00\") 2/10 30 300 Waiting Some(\"still lost\")",
            "Warning RecoveryProgress 2026-11-27T03:00:00+00:00 Custom Some(\"Dew\") Some(\"2026-11-27T03:01:30+00:00\") 2/10 30 300 Attempting Some(\"still lost\")",
            "Info RecoveryCompleted 2026-11-27T03:00:00+00:00 Custom Some(\"Dew\") Some(\"2026-11-27T03:01:30+00:00\") 2/10 30 300 Recovered Some(\"still lost\")",
            "Critical RecoveryGaveUp 2026-11-27T03:00:00+00:00 Custom Some(\"Dew\") Some(\"2026-11-27T03:01:30+00:00\") 2/10 30 300 GaveUp Some(\"still lost\") aborted=true",
        ];
        assert_eq!(readings, expected, "{readings:#?}");
    }
}
