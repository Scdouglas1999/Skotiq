//! bridge ExecutorEvents from one-shot bridge-API instruction
//! sites (e.g. `api_run_autofocus`, `api_start_polar_alignment`) into the bridge's
//! shared SkotiqEvent bus.
//!
//! ## Why
//!
//! Several bridge-side APIs construct an `InstructionContext` directly to run
//! a single sequencer instruction outside the live `SequenceExecutor` —
//! examples include the standalone autofocus API and the polar-alignment
//! routine. With `event_tx: None` in the context, instruction-level emergencies
//! such as FITS-save failures reach the tracing log and nothing else, so the
//! user never sees them.
//!
//! The live sequencer already has its own broadcast channel (see
//! `SequenceExecutor::event_tx`). For the one-shot bridge sites we need an
//! adapter: a freshly-created `broadcast::Sender<ExecutorEvent>` whose
//! receiver pumps incoming events into `state.publish_event(...)` using the
//! existing `SequencerEvent::Error` payload so Dart subscribers see them on
//! the same SkotiqEvent stream as a live-sequence error.
//!
//! ## Lifetime
//!
//! `spawn_executor_event_bridge` returns a `broadcast::Sender<ExecutorEvent>`.
//! Hand it (cloned) into the `event_tx` field of the InstructionContext. The
//! background task lives as long as at least one sender clone exists; once the
//! caller drops the context and the original sender, the task exits cleanly.
//!
//! ## Error vs. info routing
//!
//! `ExecutorEvent::Error` -> `EventSeverity::Error` + `SequencerEvent::Error`.
//! Every payload published here has kind `Standalone`: there is no run, so
//! nothing downstream may read it as a run failing or carrying on.
//! Warnings go out at `EventSeverity::Warning`. A run's own events (progress,
//! node and exposure bookkeeping, triggers, recovery) are not published: a
//! one-shot operation has no run to report them for.

use crate::api::sequencer::event_bridge::{translate_executor_event, EventSource};
use crate::event::equipment::EventSeverity;
use crate::state::SharedAppState;
use skotiq_sequencer::ExecutorEvent;
use tokio::sync::broadcast;

/// Buffer enough events to handle a short burst from a single instruction
/// (autofocus emits a handful of progress updates per V-curve frame). 32 is
/// the same order of magnitude as the per-supervisor task channels elsewhere
/// in the bridge.
const EVENT_BRIDGE_CAPACITY: usize = 32;

/// Spawn the bridge task and return a sender the caller can clone into an
/// `RunShared::event_tx`. The task exits when every sender clone is
/// dropped.
///
/// The returned sender is `clone`-able; pass `Some(sender.clone())` into the
/// `event_tx` field. The original `sender` must outlive the InstructionContext
/// (typically it's held in a local binding for the duration of the call).
pub fn spawn_executor_event_bridge(state: SharedAppState) -> broadcast::Sender<ExecutorEvent> {
    let (tx, mut rx) = broadcast::channel::<ExecutorEvent>(EVENT_BRIDGE_CAPACITY);

    tokio::spawn(async move {
        loop {
            match rx.recv().await {
                Ok(event) => {
                    forward_event(&state, event);
                }
                Err(broadcast::error::RecvError::Lagged(skipped)) => {
                    tracing::warn!(
                        "[ExecutorEventBridge] lagged behind; skipped {} events",
                        skipped
                    );
                }
                Err(broadcast::error::RecvError::Closed) => {
                    tracing::debug!("[ExecutorEventBridge] sender dropped; bridge exiting");
                    return;
                }
            }
        }
    });

    tx
}

/// Publish one point of an autofocus sweep as the focuser's
/// `AutofocusProgress` property, the payload every focus panel draws its
/// V-curve from, whoever started the sweep.
pub(crate) fn publish_autofocus_progress(state: &SharedAppState, focuser_id: &str, detail: String) {
    state.publish_equipment_event(
        crate::event::equipment::EquipmentEvent::PropertyChanged {
            device_type: "focuser".to_string(),
            device_id: focuser_id.to_string(),
            property: "AutofocusProgress".to_string(),
            value: detail,
        },
        EventSeverity::Info,
    );
}

/// Publish an autofocus sweep's outcome as the focuser's `AutofocusFinished`
/// property, the one shape every window settles its focus panel from,
/// whoever started the sweep. `in_run` says a sequence ran it: a run tells a
/// sweep that missed focus by its own continuation notice.
pub(crate) fn publish_autofocus_finished(
    state: &SharedAppState,
    focuser_id: &str,
    status: skotiq_sequencer::NodeStatus,
    message: Option<&str>,
    result_json: Option<&str>,
    in_run: bool,
) {
    let result = result_json.and_then(|json| serde_json::from_str::<serde_json::Value>(json).ok());
    let value = serde_json::json!({
        "status": status,
        "message": message,
        "result": result,
        "in_run": in_run,
    });
    state.publish_equipment_event(
        crate::event::equipment::EquipmentEvent::PropertyChanged {
            device_type: "focuser".to_string(),
            device_id: focuser_id.to_string(),
            property: "AutofocusFinished".to_string(),
            value: value.to_string(),
        },
        EventSeverity::Info,
    );
}

fn forward_event(state: &SharedAppState, event: ExecutorEvent) {
    if let Some(published) =
        translate_executor_event(&event, EventSource::OneShot, state, &mut false)
    {
        state.publish_event(published);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::event::bus::EventPayload;
    use crate::event::equipment::EquipmentEvent;
    use crate::event::sequencer::SequencerEvent;
    use skotiq_sequencer::NodeStatus;

    /// An autofocus started through the REST API succeeded and
    /// the host's focus panel read "point 13 of 13" all night: the one-shot
    /// bridge dropped the sweep's end, so only the API caller learned of it.
    #[tokio::test]
    async fn a_one_shot_autofocus_end_reaches_every_window() {
        let state = crate::state::AppState::new();
        let mut events = state.event_bus.subscribe();
        let tx = spawn_executor_event_bridge(state.clone());

        tx.send(ExecutorEvent::AutofocusFinished {
            focuser_id: "native:zwo_eaf:0".to_string(),
            status: NodeStatus::Success,
            message: None,
            result_json: Some(r#"{"best_position":45416,"best_hfr":2.35}"#.to_string()),
        })
        .unwrap();
        drop(tx);

        let event = tokio::time::timeout(std::time::Duration::from_secs(5), events.recv())
            .await
            .expect("the outcome was published")
            .unwrap();
        let EventPayload::Equipment(EquipmentEvent::PropertyChanged {
            device_id,
            property,
            value,
            ..
        }) = event.payload
        else {
            panic!("unexpected event {:?}", event.payload);
        };
        assert_eq!(device_id, "native:zwo_eaf:0");
        assert_eq!(property, "AutofocusFinished");
        let value: serde_json::Value = serde_json::from_str(&value).unwrap();
        assert_eq!(value["status"], "Success");
        assert_eq!(value["in_run"], false, "a one-shot sweep is not a run's");
        assert_eq!(value["result"]["best_position"], 45416);
    }

    /// A run's found focus reaches the app with `in_run` and the filter the
    /// sweep measured through, which the app records it under.
    #[tokio::test]
    async fn a_run_autofocus_end_carries_its_filter_and_in_run() {
        let state = crate::state::AppState::new();
        let mut events = state.event_bus.subscribe();

        publish_autofocus_finished(
            &state,
            "native:zwo_eaf:0",
            NodeStatus::Success,
            None,
            Some(r#"{"best_position":25075,"best_hfr":2.4,"filter_name":"L"}"#),
            true,
        );

        let event = events.try_recv().expect("the outcome was published");
        let EventPayload::Equipment(EquipmentEvent::PropertyChanged { value, .. }) = event.payload
        else {
            panic!("unexpected event {:?}", event.payload);
        };
        let value: serde_json::Value = serde_json::from_str(&value).unwrap();
        assert_eq!(value["in_run"], true);
        assert_eq!(value["result"]["filter_name"], "L");
    }

    /// A standalone centering or autofocus reports its steps on the executor
    /// channel too. Those reached the app's log as "[ExecutorEvent]
    /// Discriminant(4)"; only what the operator can read goes out now.
    #[tokio::test]
    async fn a_one_shot_operation_logs_only_what_a_person_can_read() {
        let state = crate::state::AppState::new();
        let mut events = state.event_bus.subscribe();
        let tx = spawn_executor_event_bridge(state.clone());

        tx.send(ExecutorEvent::NodeProgress {
            node_id: "center".to_string(),
            instruction: "Center".to_string(),
            progress_percent: 50.0,
            detail: Box::new(skotiq_sequencer::ProgressDetail::Generic(
                "Solving".to_string(),
            )),
        })
        .unwrap();
        tx.send(ExecutorEvent::ExposureStarted {
            frame: 1,
            total: 1,
            filter: None,
            duration_secs: 5.0,
        })
        .unwrap();
        tx.send(ExecutorEvent::InstructionFailed {
            node_name: "Center".to_string(),
            message: "the frame did not solve".to_string(),
            cancelled: false,
        })
        .unwrap();
        tx.send(ExecutorEvent::Warning {
            message: "done".to_string(),
        })
        .unwrap();
        drop(tx);

        let mut messages = Vec::new();
        loop {
            let event = tokio::time::timeout(std::time::Duration::from_secs(5), events.recv())
                .await
                .expect("the warning was published")
                .unwrap();
            let EventPayload::Sequencer(SequencerEvent::Error { message, .. }) = event.payload
            else {
                panic!("unexpected event {:?}", event.payload);
            };
            let last = message == "done";
            messages.push((event.severity, message));
            if last {
                break;
            }
        }
        assert_eq!(
            messages,
            vec![(EventSeverity::Warning, "done".to_string())],
            "a step's failure is the operation's result, which its caller reports"
        );
    }
}
