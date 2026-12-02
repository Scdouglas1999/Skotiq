//! DepthLock completion through the real executor.
//!
//! A two-filter Smart Exposure run against a recording device double and a
//! scripted verdict source proves the contract in `depth_goal.rs`: an achieved
//! verdict for the bound revision retires that plan at the next batch
//! boundary, the other plan runs to its authored count, the completion is
//! explained by one `DepthGoalCompleted` event, and every way the verdict can
//! be wrong or missing (other revision, no store, still collecting) leaves
//! the bounded plan exactly as authored.

use super::*;
use crate::depth_goal::{DepthGoalBinding, DepthGoalCompletion, DepthGoalOps, DepthGoalVerdict};
use crate::device_ops::{CameraOps, FilterWheelOps, GuiderOps};
use crate::device_ops::{DeviceResult, ExposureRequest, NullDeviceOps};
use crate::{FilterPlan, NodeType, SequenceDefinition, SmartExposureConfig};
use async_trait::async_trait;
use std::collections::HashMap;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex};

/// Delegates to [`NullDeviceOps`] except that filter moves are instant and
/// every exposure is counted under the filter the wheel was last set to.
struct RecordingOps {
    inner: NullDeviceOps,
    current_filter: Mutex<Option<String>>,
    exposures_by_filter: Mutex<HashMap<String, u32>>,
    total_exposures: Arc<AtomicU32>,
    /// Exposures by filter and dithers, in the order they ran.
    timeline: Mutex<Vec<String>>,
    /// The rig has no guider: every dither is refused as not configured.
    guider_absent: bool,
    /// Raised by every dither: a next-target request arriving while the
    /// guider settles.
    next_target_on_dither: Option<Arc<std::sync::atomic::AtomicBool>>,
    /// The pixels of every dither, in order.
    dither_pixels: Mutex<Vec<f64>>,
}

impl RecordingOps {
    fn new(total_exposures: Arc<AtomicU32>) -> Self {
        Self {
            inner: NullDeviceOps,
            current_filter: Mutex::new(None),
            exposures_by_filter: Mutex::new(HashMap::new()),
            total_exposures,
            timeline: Mutex::new(Vec::new()),
            guider_absent: false,
            next_target_on_dither: None,
            dither_pixels: Mutex::new(Vec::new()),
        }
    }

    fn without_guider(mut self) -> Self {
        self.guider_absent = true;
        self
    }

    fn timeline(&self) -> String {
        self.timeline.lock().unwrap().join(" ")
    }

    fn exposures(&self, filter: &str) -> u32 {
        self.exposures_by_filter
            .lock()
            .unwrap()
            .get(filter)
            .copied()
            .unwrap_or(0)
    }
}

#[async_trait]
impl CameraOps for RecordingOps {
    async fn camera_start_exposure(
        &self,
        request: ExposureRequest<'_>,
    ) -> DeviceResult<crate::device_ops::ImageData> {
        let filter = self
            .current_filter
            .lock()
            .unwrap()
            .clone()
            .unwrap_or_else(|| "<none>".to_string());
        self.timeline.lock().unwrap().push(filter.clone());
        *self
            .exposures_by_filter
            .lock()
            .unwrap()
            .entry(filter)
            .or_insert(0) += 1;
        self.total_exposures.fetch_add(1, Ordering::SeqCst);
        self.inner.camera_start_exposure(request).await
    }

    async fn camera_abort_exposure(&self, camera_id: &str) -> DeviceResult<()> {
        self.inner.camera_abort_exposure(camera_id).await
    }

    async fn camera_set_cooler(
        &self,
        camera_id: &str,
        enabled: bool,
        target_temp: f64,
    ) -> DeviceResult<()> {
        self.inner
            .camera_set_cooler(camera_id, enabled, target_temp)
            .await
    }

    async fn camera_get_temperature(&self, camera_id: &str) -> DeviceResult<f64> {
        self.inner.camera_get_temperature(camera_id).await
    }

    async fn camera_get_cooler_power(&self, camera_id: &str) -> DeviceResult<f64> {
        self.inner.camera_get_cooler_power(camera_id).await
    }
}

#[async_trait]
impl FilterWheelOps for RecordingOps {
    async fn filterwheel_set_position(&self, _fw_id: &str, _position: i32) -> DeviceResult<()> {
        Ok(())
    }

    async fn filterwheel_set_filter_by_name(&self, _fw_id: &str, name: &str) -> DeviceResult<i32> {
        *self.current_filter.lock().unwrap() = Some(name.to_string());
        Ok(1)
    }

    async fn filterwheel_get_names(&self, _fw_id: &str) -> DeviceResult<Vec<String>> {
        Ok(vec!["L".into(), "R".into()])
    }

    async fn filterwheel_get_position(&self, fw_id: &str) -> DeviceResult<i32> {
        self.inner.filterwheel_get_position(fw_id).await
    }
}

#[async_trait]
impl GuiderOps for RecordingOps {
    async fn guider_dither(
        &self,
        pixels: f64,
        settle_pixels: f64,
        settle_time: f64,
        settle_timeout: f64,
        ra_only: bool,
    ) -> DeviceResult<()> {
        self.timeline.lock().unwrap().push("dither".to_string());
        self.dither_pixels.lock().unwrap().push(pixels);
        if let Some(next_target) = &self.next_target_on_dither {
            next_target.store(true, Ordering::SeqCst);
        }
        if self.guider_absent {
            return Err(crate::device_ops::DeviceError::NO_GUIDER);
        }
        self.inner
            .guider_dither(pixels, settle_pixels, settle_time, settle_timeout, ra_only)
            .await
    }

    async fn guider_get_status(&self) -> DeviceResult<GuidingStatus> {
        self.inner.guider_get_status().await
    }

    async fn guider_start(
        &self,
        settle_pixels: f64,
        settle_time: f64,
        settle_timeout: f64,
    ) -> DeviceResult<crate::GuiderStart> {
        self.inner
            .guider_start(settle_pixels, settle_time, settle_timeout)
            .await
    }

    async fn guider_stop(&self) -> DeviceResult<()> {
        self.inner.guider_stop().await
    }
}

crate::forward_device_ops!(RecordingOps => inner: MountOps, FocuserOps, RotatorOps, DomeOps, CoverCalibratorOps, SafetyOps, PlateSolveOps, FrameStoreOps, OperatorNotifyOps, ConnectionOps, SiteOps);

/// Answers `Achieved` for one goal id + revision once the shared exposure
/// counter reaches `achieve_after`; `Continue` before that; `Unavailable`
/// for any other goal.
struct ScriptedDepthOps {
    goal_id: String,
    revision: u64,
    achieve_after: u32,
    total_exposures: Arc<AtomicU32>,
    /// The completion's own goal id / revision — normally the binding's, but
    /// a test can make them disagree to model a confused store.
    answer_revision: u64,
    asked: AtomicU32,
}

impl DepthGoalOps for ScriptedDepthOps {
    fn verdict(&self, binding: &DepthGoalBinding) -> DepthGoalVerdict {
        self.asked.fetch_add(1, Ordering::SeqCst);
        if binding.goal_id != self.goal_id || binding.revision != self.revision {
            return DepthGoalVerdict::Unavailable {
                reason: format!(
                    "goal {} is at revision {}, not {}",
                    binding.goal_id, self.revision, binding.revision
                ),
            };
        }
        if self.total_exposures.load(Ordering::SeqCst) < self.achieve_after {
            return DepthGoalVerdict::Continue {
                reason: "still collecting".to_string(),
            };
        }
        DepthGoalVerdict::Achieved(DepthGoalCompletion {
            goal_id: self.goal_id.clone(),
            revision: self.answer_revision,
            evidence_frames: 48,
            confirmation_frames: 16,
            score: 7.3,
            threshold: 5.0,
        })
    }
}

fn two_filter_sequence(
    l_count: u32,
    r_count: u32,
    binding: Option<DepthGoalBinding>,
    rotate_filters: bool,
) -> SequenceDefinition {
    let mut sequence = SequenceDefinition::new("DepthLock probe".to_string());
    sequence.nodes.push(crate::NodeDefinition {
        id: "root".to_string(),
        name: "Target".to_string(),
        node_type: NodeType::TargetHeader(crate::TargetHeaderConfig {
            target_name: "Faint Nebula".to_string(),
            ra_hours: 5.5,
            dec_degrees: 22.0,
            ..Default::default()
        }),
        enabled: true,
        children: vec!["smart".to_string()],
    });
    sequence.nodes.push(crate::NodeDefinition {
        id: "smart".to_string(),
        name: "Smart Exposure".to_string(),
        node_type: NodeType::SmartExposure(SmartExposureConfig {
            plans: vec![
                FilterPlan {
                    filter_name: "L".to_string(),
                    count: l_count,
                    duration_secs: 0.01,
                    depth_goal: binding,
                    ..Default::default()
                },
                FilterPlan {
                    filter_name: "R".to_string(),
                    count: r_count,
                    duration_secs: 0.01,
                    ..Default::default()
                },
            ],
            rotate_filters,
            batch_size: 1,
            ..Default::default()
        }),
        enabled: true,
        children: vec![],
    });
    sequence.root_node_id = Some("root".to_string());
    sequence
}

struct RunOutcome {
    state: ExecutorState,
    completions: Vec<(String, DepthGoalCompletion)>,
    warnings: Vec<String>,
    /// `DitherPerformed` events, by the node each named ("" for a trigger).
    dithers_reported: Vec<String>,
    /// Every file the run wrote, relative to its save path, sorted.
    files: Vec<String>,
}

async fn run(
    sequence: SequenceDefinition,
    ops: Arc<RecordingOps>,
    depth_ops: Option<Arc<ScriptedDepthOps>>,
) -> RunOutcome {
    let dir = std::env::temp_dir().join(format!("sk-depthlock-{}", uuid::Uuid::new_v4()));
    // The run keeps its shipped triggers, the Dither Interval trigger
    // (every 5 frames) among them.
    let mut executor = SequenceExecutor::new();
    executor.set_device_ops(ops);
    executor.set_depth_goal_ops(depth_ops.map(|d| d as crate::depth_goal::SharedDepthGoalOps));
    executor.load_sequence(sequence).expect("sequence loads");
    executor.set_save_path(Some(dir.clone()));
    executor.set_devices(crate::executor::AssignedDevices {
        camera_id: Some("cam-1".to_string()),
        filterwheel_id: Some("fw-1".to_string()),
        ..Default::default()
    });
    let mut events = executor.handle().subscribe();

    executor.start().await.expect("run starts");
    let mut state = executor.get_state().await;
    for _ in 0..2_000 {
        state = executor.get_state().await;
        if matches!(
            state,
            ExecutorState::Completed | ExecutorState::Failed | ExecutorState::Cancelled
        ) {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    executor.stop().await.ok();
    let files = files_under(&dir);
    let _ = std::fs::remove_dir_all(&dir);

    let mut completions = Vec::new();
    let mut warnings = Vec::new();
    let mut dithers_reported = Vec::new();
    while let Ok(event) = events.try_recv() {
        match event {
            ExecutorEvent::DitherPerformed { node_id } => {
                dithers_reported.push(node_id.unwrap_or_default())
            }
            ExecutorEvent::DepthGoalCompleted {
                filter_name,
                completion,
                ..
            } => completions.push((filter_name, completion)),
            ExecutorEvent::Warning { message } | ExecutorEvent::NoticedWarning { message, .. }
                if message.contains("DepthLock") =>
            {
                warnings.push(message)
            }
            _ => {}
        }
    }
    RunOutcome {
        state,
        completions,
        warnings,
        dithers_reported,
        files,
    }
}

fn files_under(root: &std::path::Path) -> Vec<String> {
    fn walk(root: &std::path::Path, dir: &std::path::Path, out: &mut Vec<String>) {
        let Ok(entries) = std::fs::read_dir(dir) else {
            return;
        };
        for entry in entries.flatten() {
            let path = entry.path();
            if path.is_dir() {
                walk(root, &path, out);
            } else if let Ok(relative) = path.strip_prefix(root) {
                out.push(relative.to_string_lossy().replace('\\', "/"));
            }
        }
    }
    let mut out = Vec::new();
    walk(root, root, &mut out);
    out.sort();
    out
}

fn binding() -> DepthGoalBinding {
    DepthGoalBinding {
        goal_id: "goal-l".to_string(),
        revision: 3,
    }
}

fn scripted(achieve_after: u32, counter: &Arc<AtomicU32>) -> Arc<ScriptedDepthOps> {
    Arc::new(ScriptedDepthOps {
        goal_id: "goal-l".to_string(),
        revision: 3,
        achieve_after,
        total_exposures: counter.clone(),
        answer_revision: 3,
        asked: AtomicU32::new(0),
    })
}

/// Acceptance scenario 1: the achieved filter completes early, the other
/// filter continues through the same node to its count, and the transition
/// is explained once.
#[tokio::test]
async fn an_achieved_goal_completes_its_filter_and_the_other_runs_to_count() {
    let counter = Arc::new(AtomicU32::new(0));
    let ops = Arc::new(RecordingOps::new(counter.clone()));
    // Rotation L,R,L,R,… : the verdict flips after the 4th exposure, so L is
    // retired at the boundary before its third frame.
    let depth = scripted(4, &counter);
    let outcome = run(
        two_filter_sequence(6, 3, Some(binding()), true),
        ops.clone(),
        Some(depth),
    )
    .await;

    assert_eq!(outcome.state, ExecutorState::Completed);
    assert_eq!(
        ops.exposures("L"),
        2,
        "L stops at the boundary after the verdict"
    );
    assert_eq!(
        ops.exposures("R"),
        3,
        "R is unaffected and runs to its count"
    );
    assert_eq!(outcome.completions.len(), 1, "exactly one completion event");
    let (filter, completion) = &outcome.completions[0];
    assert_eq!(filter, "L");
    assert_eq!(completion.goal_id, "goal-l");
    assert_eq!(completion.revision, 3);
    assert_eq!(completion.evidence_frames, 48);
    assert!(
        outcome.warnings.is_empty(),
        "no DepthLock warnings: {:?}",
        outcome.warnings
    );
}

/// Drain mode (`rotate_filters = false`) would normally take L's whole count
/// in one burst; a bound plan is stepped at `batch_size` so the verdict is
/// still honored mid-plan.
#[tokio::test]
async fn a_bound_plan_in_drain_mode_still_completes_between_exposures() {
    let counter = Arc::new(AtomicU32::new(0));
    let ops = Arc::new(RecordingOps::new(counter.clone()));
    let depth = scripted(2, &counter);
    let outcome = run(
        two_filter_sequence(5, 2, Some(binding()), false),
        ops.clone(),
        Some(depth),
    )
    .await;

    assert_eq!(outcome.state, ExecutorState::Completed);
    assert_eq!(ops.exposures("L"), 2);
    assert_eq!(ops.exposures("R"), 2);
    assert_eq!(outcome.completions.len(), 1);
}

/// Acceptance scenario 7: the count limit arriving first ends the plan as
/// authored and does NOT produce a completion — the goal stays open.
#[tokio::test]
async fn a_still_collecting_goal_leaves_the_bounded_plan_unchanged() {
    let counter = Arc::new(AtomicU32::new(0));
    let ops = Arc::new(RecordingOps::new(counter.clone()));
    let depth = scripted(u32::MAX, &counter);
    let outcome = run(
        two_filter_sequence(3, 2, Some(binding()), true),
        ops.clone(),
        Some(depth.clone()),
    )
    .await;

    assert_eq!(outcome.state, ExecutorState::Completed);
    assert_eq!(ops.exposures("L"), 3);
    assert_eq!(ops.exposures("R"), 2);
    assert!(outcome.completions.is_empty());
    assert!(outcome.warnings.is_empty());
    assert!(
        depth.asked.load(Ordering::SeqCst) >= 3,
        "the store is consulted at each boundary"
    );
}

/// Acceptance scenario 6: a binding to a revision the store has moved past
/// cannot complete the plan; the operator is warned exactly once.
#[tokio::test]
async fn a_stale_revision_binding_is_warned_once_and_runs_to_count() {
    let counter = Arc::new(AtomicU32::new(0));
    let ops = Arc::new(RecordingOps::new(counter.clone()));
    let stale = DepthGoalBinding {
        goal_id: "goal-l".to_string(),
        revision: 2,
    };
    let depth = scripted(0, &counter);
    let outcome = run(
        two_filter_sequence(3, 2, Some(stale), true),
        ops.clone(),
        Some(depth),
    )
    .await;

    assert_eq!(outcome.state, ExecutorState::Completed);
    assert_eq!(ops.exposures("L"), 3);
    assert_eq!(ops.exposures("R"), 2);
    assert!(outcome.completions.is_empty());
    assert_eq!(outcome.warnings.len(), 1, "{:?}", outcome.warnings);
    assert!(outcome.warnings[0].contains("goal-l revision 2"));
    assert!(outcome.warnings[0].contains("authored count"));
}

/// A store that answers for the wrong revision (a confused or late worker)
/// is treated as unavailable, never as an authorization.
#[tokio::test]
async fn an_achieved_answer_for_another_revision_does_not_complete_the_plan() {
    let counter = Arc::new(AtomicU32::new(0));
    let ops = Arc::new(RecordingOps::new(counter.clone()));
    let depth = Arc::new(ScriptedDepthOps {
        goal_id: "goal-l".to_string(),
        revision: 3,
        achieve_after: 0,
        total_exposures: counter.clone(),
        answer_revision: 4,
        asked: AtomicU32::new(0),
    });
    let outcome = run(
        two_filter_sequence(3, 1, Some(binding()), true),
        ops.clone(),
        Some(depth),
    )
    .await;

    assert_eq!(outcome.state, ExecutorState::Completed);
    assert_eq!(ops.exposures("L"), 3);
    assert!(outcome.completions.is_empty());
    assert_eq!(outcome.warnings.len(), 1);
    assert!(outcome.warnings[0].contains("revision 4 instead of goal-l revision 3"));
}

/// Without a verdict source (a host with no goal store) a bound plan is an
/// ordinary count-bounded plan plus one warning.
#[tokio::test]
async fn no_verdict_source_keeps_the_bounded_plan_with_one_warning() {
    let counter = Arc::new(AtomicU32::new(0));
    let ops = Arc::new(RecordingOps::new(counter.clone()));
    let outcome = run(
        two_filter_sequence(3, 2, Some(binding()), true),
        ops.clone(),
        None,
    )
    .await;

    assert_eq!(outcome.state, ExecutorState::Completed);
    assert_eq!(ops.exposures("L"), 3);
    assert_eq!(ops.exposures("R"), 2);
    assert!(outcome.completions.is_empty());
    assert_eq!(outcome.warnings.len(), 1, "{:?}", outcome.warnings);
    assert!(outcome.warnings[0].contains("no DepthLock goal store"));
}

/// Acceptance scenario 8 (prior behaviour): an unbound sequence never
/// touches the verdict source.
#[tokio::test]
async fn an_unbound_sequence_never_consults_the_store() {
    let counter = Arc::new(AtomicU32::new(0));
    let ops = Arc::new(RecordingOps::new(counter.clone()));
    let depth = scripted(0, &counter);
    let outcome = run(
        two_filter_sequence(2, 2, None, true),
        ops.clone(),
        Some(depth.clone()),
    )
    .await;

    assert_eq!(outcome.state, ExecutorState::Completed);
    assert_eq!(ops.exposures("L"), 2);
    assert_eq!(ops.exposures("R"), 2);
    assert!(outcome.completions.is_empty());
    assert_eq!(depth.asked.load(Ordering::SeqCst), 0);
}

/// A pre-feature checkpoint has no `depth_completed`; a resumed one carrying
/// a completion is honored without re-announcing it.
#[test]
fn checkpoint_depth_completed_is_optional_on_the_wire() {
    let legacy = r#"{"per_filter_completed":{"L":2},"current_plan_index":1,"completed_integration_secs":120.0}"#;
    let restored: crate::SmartExposureCheckpoint =
        serde_json::from_str(legacy).expect("legacy loads");
    assert!(restored.depth_completed.is_empty());

    let mut with_completion = restored.clone();
    with_completion
        .depth_completed
        .insert("goal-l".to_string(), 3);
    let json = serde_json::to_string(&with_completion).unwrap();
    let round: crate::SmartExposureCheckpoint = serde_json::from_str(&json).unwrap();
    assert_eq!(round.depth_completed.get("goal-l"), Some(&3));
}

/// The binding is optional in the sequence document: pre-feature plans
/// deserialize with `depth_goal: None`, and a bound plan round-trips.
#[test]
fn filter_plan_binding_is_optional_on_the_wire() {
    let legacy = r#"{"filter_name":"L","count":10,"duration_secs":60.0}"#;
    let plan: FilterPlan = serde_json::from_str(legacy).expect("legacy plan loads");
    assert!(plan.depth_goal.is_none());
    let serialized = serde_json::to_value(&plan).unwrap();
    assert!(
        serialized.get("depth_goal").is_none(),
        "unbound plans do not grow a field"
    );

    let bound = FilterPlan {
        depth_goal: Some(binding()),
        ..plan
    };
    let json = serde_json::to_string(&bound).unwrap();
    assert!(json.contains(r#""depth_goal":{"goal_id":"goal-l","revision":3}"#));
    let round: FilterPlan = serde_json::from_str(&json).unwrap();
    assert_eq!(round.depth_goal, Some(binding()));
}

/// Both filters dither every 3 frames, as every automatic plan writes it.
fn dithering_sequence(l_count: u32, r_count: u32, rotate_filters: bool) -> SequenceDefinition {
    let mut sequence = two_filter_sequence(l_count, r_count, None, rotate_filters);
    for node in &mut sequence.nodes {
        if let NodeType::SmartExposure(config) = &mut node.node_type {
            for plan in &mut config.plans {
                plan.dither_every = Some(3);
            }
        }
    }
    sequence
}

/// Sub-lengths long enough that the trigger monitor (one tick a second)
/// evaluates between every two frames.
fn with_sub_length(mut sequence: SequenceDefinition, secs: f64) -> SequenceDefinition {
    for node in &mut sequence.nodes {
        if let NodeType::SmartExposure(config) = &mut node.node_type {
            for plan in &mut config.plans {
                plan.duration_secs = secs;
            }
        }
    }
    sequence
}

/// "Dither every 3" counts the node's frames across its filters. Counted per
/// filter, a rotation through L, R, G and B dithered on four frames in a row
/// and then not for eight. The dither that falls due on the
/// third frame runs at the next visit, after the filter move, and the node's
/// last frame leaves no dither behind.
#[tokio::test]
async fn rotation_dithers_every_n_frames_across_filters() {
    let ops = Arc::new(RecordingOps::new(Arc::new(AtomicU32::new(0))));
    let outcome = run(dithering_sequence(4, 4, true), ops.clone(), None).await;

    assert_eq!(outcome.state, ExecutorState::Completed);
    assert_eq!(ops.timeline(), "L R L dither R L R dither L R");
}

/// A plan left at "off" dithers after none of its own frames, but its frames
/// still count toward the node's cadence.
#[tokio::test]
async fn a_plan_without_a_cadence_counts_toward_the_nodes() {
    let mut sequence = two_filter_sequence(6, 2, None, true);
    for node in &mut sequence.nodes {
        if let NodeType::SmartExposure(config) = &mut node.node_type {
            config.plans[0].dither_every = Some(3);
        }
    }
    let ops = Arc::new(RecordingOps::new(Arc::new(AtomicU32::new(0))));
    let outcome = run(sequence, ops.clone(), None).await;

    assert_eq!(outcome.state, ExecutorState::Completed);
    assert_eq!(ops.timeline(), "L R L dither R L L dither L L");
}

/// Rotation is what keeps a night cut short balanced: whenever the target's
/// window closes, every filter has as many frames as the others, give or
/// take the one in turn.
#[tokio::test]
async fn a_rotation_ended_early_leaves_every_filter_balanced() {
    let ops = Arc::new(RecordingOps::new(Arc::new(AtomicU32::new(0))));
    let mut sequence = two_filter_sequence(16, 16, None, true);
    let ends_at = chrono::Utc::now().timestamp() + 3;
    for node in &mut sequence.nodes {
        match &mut node.node_type {
            NodeType::TargetHeader(config) => {
                config.end_when = Some(crate::scheduling::TargetTrigger::TimeAfter(ends_at));
            }
            NodeType::SmartExposure(config) => {
                for plan in &mut config.plans {
                    plan.duration_secs = 0.4;
                }
            }
            _ => {}
        }
    }
    let outcome = run(sequence, ops.clone(), None).await;

    assert_eq!(outcome.state, ExecutorState::Completed);
    let (l, r) = (ops.exposures("L"), ops.exposures("R"));
    assert!(
        l + r < 32,
        "the window ended the node early: {}",
        ops.timeline()
    );
    assert!(l.abs_diff(r) <= 1, "L {l}, R {r}: {}", ops.timeline());
}

/// A rotating node's filter moves raise no filter-change edge, so a Filter
/// Change trigger set to autofocus does not refocus before every frame; a
/// draining node's do, once per filter.
#[tokio::test]
async fn only_a_draining_node_raises_the_filter_change_edge() {
    for (rotate, edge) in [(true, false), (false, true)] {
        let ops = Arc::new(RecordingOps::new(Arc::new(AtomicU32::new(0))));
        let mut context = crate::node::ExecutionContext::new("smart".to_string(), ops.clone());
        context.run.rig.camera_id = Some("cam-1".to_string());
        context.run.rig.filterwheel_id = Some("fw-1".to_string());
        let dir = std::env::temp_dir().join(format!("sk-rotation-{}", uuid::Uuid::new_v4()));
        context.run.rig.save_path = Some(dir.clone());
        let state = Arc::new(tokio::sync::RwLock::new(
            crate::triggers::TriggerState::new(),
        ));
        context.run.trigger_state = Some(state.clone());
        let NodeType::SmartExposure(config) = two_filter_sequence(2, 2, None, rotate)
            .nodes
            .remove(1)
            .node_type
        else {
            unreachable!("the second node is the Smart Exposure");
        };

        let status = crate::node::runtime::run_instruction(
            "smart",
            &NodeType::SmartExposure(config),
            &mut context,
        )
        .await;

        let _ = std::fs::remove_dir_all(&dir);
        assert_eq!(status, crate::NodeStatus::Success, "{}", ops.timeline());
        let state = state.read().await;
        assert_eq!(state.latches.filter_changed, edge, "rotate {rotate}");
        assert_eq!(state.latches.current_filter.as_deref(), Some("R"));
        assert_eq!(state.latches.filter_rotation_owners, 0);
    }
}

/// A resumed Smart Exposure reports each filter's restored count before its
/// first new frame, the filter it resumes at last.
#[tokio::test]
async fn a_resumed_smart_exposure_reports_every_restored_filter_first() {
    let ops = Arc::new(RecordingOps::new(Arc::new(AtomicU32::new(0))));
    let mut context = crate::node::ExecutionContext::new("smart".to_string(), ops.clone());
    context.run.rig.camera_id = Some("cam-1".to_string());
    context.run.rig.filterwheel_id = Some("fw-1".to_string());
    let dir = std::env::temp_dir().join(format!("sk-resume-counts-{}", uuid::Uuid::new_v4()));
    context.run.rig.save_path = Some(dir.clone());
    context.nodes.smart_exposure.write().await.insert(
        "smart".to_string(),
        crate::SmartExposureCheckpoint {
            per_filter_completed: HashMap::from([("L".to_string(), 3), ("R".to_string(), 2)]),
            current_plan_index: 0,
            completed_integration_secs: 0.05,
            depth_completed: HashMap::new(),
        },
    );
    let reports = Arc::new(Mutex::new(Vec::new()));
    let sink = reports.clone();
    context.progress_callback = Some(Arc::new(move |update: crate::node::ProgressUpdate| {
        if let Some(crate::node::ProgressDetail::SmartExposure {
            current_filter,
            frame_in_plan,
            ..
        }) = update.detail
        {
            sink.lock().unwrap().push((current_filter, frame_in_plan));
        }
    }));
    let NodeType::SmartExposure(config) = two_filter_sequence(4, 4, None, false)
        .nodes
        .remove(1)
        .node_type
    else {
        unreachable!("the second node is the Smart Exposure");
    };

    let status = crate::node::runtime::run_instruction(
        "smart",
        &NodeType::SmartExposure(config),
        &mut context,
    )
    .await;

    let _ = std::fs::remove_dir_all(&dir);
    assert_eq!(status, crate::NodeStatus::Success, "{}", ops.timeline());
    let reports = reports.lock().unwrap().clone();
    assert_eq!(
        reports[..2],
        [("R".to_string(), 2), ("L".to_string(), 3)],
        "{reports:?}"
    );
}

/// Draining a plan in one burst still dithers between its frames, and not
/// after the plan's last one.
#[tokio::test]
async fn a_drained_plan_dithers_inside_the_burst() {
    let ops = Arc::new(RecordingOps::new(Arc::new(AtomicU32::new(0))));
    let outcome = run(dithering_sequence(7, 2, false), ops.clone(), None).await;

    assert_eq!(outcome.state, ExecutorState::Completed);
    assert_eq!(ops.timeline(), "L L L dither L L L dither L R R");
}

/// The node's cadence and the run's Dither Interval trigger (every 5 frames)
/// counted the same frames, so a plan dithering every 3 got a second dither
/// from the trigger after the run's 5th frame. While the node owns the
/// cadence the trigger stands down: exactly the node's dithers happen, with
/// the trigger watching between every two frames.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn the_dither_interval_trigger_stands_down_while_the_node_owns_the_cadence() {
    let ops = Arc::new(RecordingOps::new(Arc::new(AtomicU32::new(0))));
    let sequence = with_sub_length(dithering_sequence(4, 4, true), 1.2);
    let outcome = run(sequence, ops.clone(), None).await;

    assert_eq!(outcome.state, ExecutorState::Completed);
    assert_eq!(ops.timeline(), "L R L dither R L R dither L R");
    assert_eq!(outcome.dithers_reported, vec!["smart".to_string(); 2]);
}

/// A node that sets no cadence leaves dithering to the trigger, which still
/// dithers once after the run's 5th frame.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_node_without_a_cadence_leaves_dithering_to_the_trigger() {
    let ops = Arc::new(RecordingOps::new(Arc::new(AtomicU32::new(0))));
    let sequence = with_sub_length(two_filter_sequence(4, 3, None, true), 1.2);
    let outcome = run(sequence, ops.clone(), None).await;

    assert_eq!(outcome.state, ExecutorState::Completed);
    let timeline = ops.timeline();
    assert_eq!(timeline.matches("dither").count(), 1, "{timeline}");
    let frames_before_dither = timeline
        .split(" dither")
        .next()
        .unwrap()
        .split_whitespace()
        .count();
    assert!(frames_before_dither >= 5, "{timeline}");
    // The trigger's dither is reported for the run's count like a node's.
    assert_eq!(outcome.dithers_reported, vec![String::new()]);
}

/// A rig with no guider at all (a dark run, say) keeps the shipped Dither
/// Interval trigger. Each time it falls due the dither is refused as not
/// configured, and the interval restarts as if it had run: one attempt per
/// interval, never one per frame, and no dither counted.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn without_a_guider_the_dither_interval_restarts_instead_of_firing_every_frame() {
    let ops = Arc::new(RecordingOps::new(Arc::new(AtomicU32::new(0))).without_guider());
    let sequence = with_sub_length(two_filter_sequence(6, 6, None, true), 1.2);
    let outcome = run(sequence, ops.clone(), None).await;

    assert_eq!(outcome.state, ExecutorState::Completed);
    let timeline = ops.timeline();
    assert_eq!(
        timeline
            .split_whitespace()
            .filter(|step| *step != "dither")
            .count(),
        12,
        "{timeline}"
    );
    assert_eq!(timeline.matches("dither").count(), 2, "{timeline}");
    assert!(outcome.dithers_reported.is_empty());
}

fn exposure_node(id: &str, count: u32, dither_every: Option<u32>) -> crate::NodeDefinition {
    crate::NodeDefinition {
        id: id.to_string(),
        name: id.to_string(),
        node_type: NodeType::TakeExposure(crate::ExposureConfig {
            duration_secs: 1.2,
            count,
            dither_every,
            ..Default::default()
        }),
        enabled: true,
        children: vec![],
    }
}

/// A burst's own dithers restart the Dither Interval trigger's count. Left
/// unmarked, the trigger counted a 7-frame burst that dithered after frames
/// 3 and 6 as 7 undithered frames and dithered again as soon as it ended.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_bursts_own_dithers_restart_the_trigger_count() {
    let mut sequence = SequenceDefinition::new("Burst dithers".to_string());
    sequence.nodes.push(crate::NodeDefinition {
        id: "root".to_string(),
        name: "Target".to_string(),
        node_type: NodeType::TargetHeader(crate::TargetHeaderConfig {
            target_name: "Faint Nebula".to_string(),
            ra_hours: 5.5,
            dec_degrees: 22.0,
            ..Default::default()
        }),
        enabled: true,
        children: vec!["burst".to_string(), "tail".to_string()],
    });
    sequence.nodes.push(exposure_node("burst", 7, Some(3)));
    sequence.nodes.push(exposure_node("tail", 2, None));
    sequence.root_node_id = Some("root".to_string());

    let ops = Arc::new(RecordingOps::new(Arc::new(AtomicU32::new(0))));
    let outcome = run(sequence, ops.clone(), None).await;

    assert_eq!(outcome.state, ExecutorState::Completed);
    let timeline = ops.timeline().replace("<none>", "F");
    assert_eq!(timeline, "F F F dither F F F dither F F F");
    assert_eq!(outcome.dithers_reported, vec!["burst".to_string(); 2]);
}

/// A checkpoint from an interrupted run of the two-filter sequence: three L
/// frames taken, and a temperature baseline of 5 °C; or of the photometry
/// sequence: three of its frames taken.
fn interrupted_checkpoint(sequence: &SequenceDefinition) -> crate::checkpoint::SessionCheckpoint {
    let mut checkpoint = crate::checkpoint::SessionCheckpoint::new(sequence.clone());
    checkpoint.is_active = true;
    checkpoint.executor_state = ExecutorState::Running;
    // Keyed by node id, as the streaming checkpoint writes it.
    checkpoint.smart_exposure_states.insert(
        "smart".to_string(),
        crate::SmartExposureCheckpoint {
            per_filter_completed: HashMap::from([("L".to_string(), 3)]),
            current_plan_index: 0,
            completed_integration_secs: 0.03,
            depth_completed: HashMap::new(),
        },
    );
    checkpoint.science_photometry_states.insert(
        "photometry".to_string(),
        crate::PhotometryCheckpoint {
            last_frame_start_unix_secs: None,
            frames_captured: 3,
            cadence_breaks: 0,
        },
    );
    let mut trigger_state = crate::triggers::TriggerState::new();
    trigger_state.latches.baseline_temperature = Some(5.0);
    trigger_state.latches.current_temperature = Some(5.0);
    checkpoint.set_trigger_state(crate::checkpoint::TriggerStateSnapshot::from_state(
        &trigger_state,
        crate::SafetyFailMode::default(),
        HashMap::new(),
    ));
    checkpoint
}

/// Prepare a resume from `checkpoint`, then either start it or load and start
/// a fresh copy of the sequence. Returns the run's end state and the
/// temperature baseline the run's trigger state held when it ended.
async fn resume_or_fresh(
    sequence: SequenceDefinition,
    ops: Arc<RecordingOps>,
    fresh_after_resume: bool,
) -> (ExecutorState, Option<f64>) {
    let dir = std::env::temp_dir().join(format!("sk-fresh-start-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&dir).unwrap();
    let mut executor = SequenceExecutor::new();
    executor.set_checkpoint_dir(dir.join("checkpoint"));
    crate::checkpoint::CheckpointManager::new(dir.join("checkpoint"))
        .save(&interrupted_checkpoint(&sequence))
        .expect("checkpoint saves");
    executor.set_device_ops(ops);
    executor
        .resume_from_checkpoint()
        .await
        .expect("resume prepares");
    if fresh_after_resume {
        executor.load_sequence(sequence).expect("sequence loads");
    }
    executor.set_save_path(Some(dir.clone()));
    executor.set_devices(crate::executor::AssignedDevices {
        camera_id: Some("cam-1".to_string()),
        filterwheel_id: Some("fw-1".to_string()),
        ..Default::default()
    });

    executor.start().await.expect("run starts");
    let mut state = executor.get_state().await;
    for _ in 0..2_000 {
        state = executor.get_state().await;
        if matches!(
            state,
            ExecutorState::Completed | ExecutorState::Failed | ExecutorState::Cancelled
        ) {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    let baseline = executor
        .handle()
        .trigger_manager()
        .read()
        .await
        .state()
        .read()
        .await
        .latches
        .baseline_temperature;
    executor.stop().await.ok();
    let _ = std::fs::remove_dir_all(&dir);
    (state, baseline)
}

/// A fresh start of a sequence after a resume was prepared (the rig's
/// load-and-start) is a new run: it takes all of its frames and
/// does not measure temperature against the old run's baseline.
#[tokio::test]
async fn a_fresh_start_does_not_inherit_a_prepared_resume() {
    let ops = Arc::new(RecordingOps::new(Arc::new(AtomicU32::new(0))));
    let (state, baseline) =
        resume_or_fresh(two_filter_sequence(4, 0, None, false), ops.clone(), true).await;

    assert_eq!(state, ExecutorState::Completed);
    assert_eq!(
        ops.exposures("L"),
        4,
        "the old run's three L frames are not this run's"
    );
    assert_eq!(
        baseline, None,
        "the old run's 5 °C baseline is not this run's"
    );
}

/// A deliberate resume keeps what the checkpoint says was done, and still
/// measures the temperature baseline again.
#[tokio::test]
async fn a_resume_keeps_its_progress_and_remeasures_the_temperature_baseline() {
    let ops = Arc::new(RecordingOps::new(Arc::new(AtomicU32::new(0))));
    let (state, baseline) =
        resume_or_fresh(two_filter_sequence(4, 0, None, false), ops.clone(), false).await;

    assert_eq!(state, ExecutorState::Completed);
    assert_eq!(
        ops.exposures("L"),
        1,
        "three of the four L frames were already taken"
    );
    assert_eq!(baseline, None);
}

/// A Science Photometry burst of `count` frames on a target.
fn photometry_sequence(count: u32) -> SequenceDefinition {
    let mut sequence = SequenceDefinition::new("Photometry probe".to_string());
    sequence.nodes.push(crate::NodeDefinition {
        id: "root".to_string(),
        name: "Target".to_string(),
        node_type: NodeType::TargetHeader(crate::TargetHeaderConfig {
            target_name: "V0376 Per".to_string(),
            ra_hours: 5.5,
            dec_degrees: 22.0,
            ..Default::default()
        }),
        enabled: true,
        children: vec!["photometry".to_string()],
    });
    sequence.nodes.push(crate::NodeDefinition {
        id: "photometry".to_string(),
        name: "Science Photometry".to_string(),
        node_type: NodeType::SciencePhotometry(crate::SciencePhotometryConfig {
            target_designation: "V0376 Per".to_string(),
            reference_stars: Vec::new(),
            max_cadence_gap_secs: 0.0,
            filter: "Clear".to_string(),
            exposure_secs: 0.01,
            count,
            reduce_live: false,
            apply_differential: false,
            quality: crate::PhotometryQualityGates::default(),
            gain: None,
            offset: None,
            binning: crate::Binning::One,
        }),
        enabled: true,
        children: vec![],
    });
    sequence.root_node_id = Some("root".to_string());
    sequence
}

/// A resumed Science Photometry burst takes only the frames its checkpoint
/// says are left.
#[tokio::test]
async fn a_resumed_photometry_burst_takes_only_its_remaining_frames() {
    let ops = Arc::new(RecordingOps::new(Arc::new(AtomicU32::new(0))));
    let (state, _) = resume_or_fresh(photometry_sequence(4), ops.clone(), false).await;

    assert_eq!(state, ExecutorState::Completed);
    assert_eq!(
        ops.exposures("Clear"),
        1,
        "three of the four frames were already taken"
    );
}

/// Frames go in a folder for their target, and each filter's numbers
/// continue across the Smart Exposure's one-frame visits.
#[tokio::test]
async fn smart_exposure_visits_number_their_files_in_sequence() {
    let ops = Arc::new(RecordingOps::new(Arc::new(AtomicU32::new(0))));
    let outcome = run(two_filter_sequence(3, 2, None, true), ops, None).await;

    assert_eq!(outcome.state, ExecutorState::Completed);
    let fits: Vec<&str> = outcome
        .files
        .iter()
        .map(String::as_str)
        .filter(|f| f.ends_with(".fits"))
        .collect();
    assert_eq!(
        fits,
        [
            "Faint Nebula/Faint Nebula_L_0001.fits",
            "Faint Nebula/Faint Nebula_L_0002.fits",
            "Faint Nebula/Faint Nebula_L_0003.fits",
            "Faint Nebula/Faint Nebula_R_0001.fits",
            "Faint Nebula/Faint Nebula_R_0002.fits",
        ]
    );
}

/// A target's end time ends its Smart Exposure between frames. The node
/// images every filter in one child of the target, and the target only
/// checked its end time between children, so NGC0925 kept imaging past its
/// "End Before" until all of its frames were taken.
#[tokio::test]
async fn a_targets_end_time_ends_its_smart_exposure() {
    let ops = Arc::new(RecordingOps::new(Arc::new(AtomicU32::new(0))));
    let mut sequence = two_filter_sequence(16, 0, None, false);
    let ends_at = chrono::Utc::now().timestamp() + 3;
    for node in &mut sequence.nodes {
        match &mut node.node_type {
            NodeType::TargetHeader(config) => {
                config.end_when = Some(crate::scheduling::TargetTrigger::TimeAfter(ends_at));
            }
            NodeType::SmartExposure(config) => {
                for plan in &mut config.plans {
                    plan.duration_secs = 0.5;
                }
            }
            _ => {}
        }
    }
    let outcome = run(sequence, ops.clone(), None).await;

    assert_eq!(outcome.state, ExecutorState::Completed);
    let taken = ops.exposures("L");
    assert!(
        (3..=9).contains(&taken),
        "{taken} of 16 frames taken; the end time was 3 s in"
    );
}

/// The Altitude Limit trigger asked for the
/// next target while the Smart Exposure dithered, and the node still started
/// another 30 s frame of the target that had dropped below the floor.
#[tokio::test]
async fn a_next_target_request_during_a_dither_starts_no_frame() {
    let total = Arc::new(AtomicU32::new(0));
    let next_target = Arc::new(std::sync::atomic::AtomicBool::new(false));
    let mut ops = RecordingOps::new(total.clone());
    ops.next_target_on_dither = Some(next_target.clone());
    let ops = Arc::new(ops);
    let mut context = crate::node::ExecutionContext::new("smart".to_string(), ops.clone());
    context.skip_to_next_target = next_target;
    context.run.rig.camera_id = Some("cam-1".to_string());
    context.run.rig.filterwheel_id = Some("fw-1".to_string());
    let dir = std::env::temp_dir().join(format!("sk-next-target-{}", uuid::Uuid::new_v4()));
    context.run.rig.save_path = Some(dir.clone());
    let config = SmartExposureConfig {
        plans: vec![FilterPlan {
            filter_name: "L".to_string(),
            count: 3,
            duration_secs: 0.01,
            ..Default::default()
        }],
        dither_on_filter_change: true,
        ..Default::default()
    };

    let status = crate::node::runtime::run_instruction(
        "smart",
        &NodeType::SmartExposure(config),
        &mut context,
    )
    .await;

    let _ = std::fs::remove_dir_all(&dir);
    assert_eq!(status, crate::NodeStatus::Skipped, "{}", ops.timeline());
    assert_eq!(total.load(Ordering::SeqCst), 0, "{}", ops.timeline());
}

/// A Smart Exposure dithers with the operator's dither settings as they stand
/// when each dither starts, as the Dither Interval trigger does.
#[tokio::test]
async fn a_smart_exposure_dithers_with_the_operators_settings_as_they_stand() {
    let ops = Arc::new(RecordingOps::new(Arc::new(AtomicU32::new(0))));
    let executor = crate::executor::SequenceExecutor::new();
    executor
        .handle()
        .update_run_config(|config| {
            config.dither.pixels = 7.0;
            config.dither.settle_pixels = 1.0;
        })
        .await
        .expect("the settings apply");
    let mut context = crate::node::ExecutionContext::new("smart".to_string(), ops.clone());
    context.run.settings = Some(executor.run_config_store());
    context.run.rig.camera_id = Some("cam-1".to_string());
    context.run.rig.filterwheel_id = Some("fw-1".to_string());
    let dir = std::env::temp_dir().join(format!("sk-smart-dither-{}", uuid::Uuid::new_v4()));
    context.run.rig.save_path = Some(dir.clone());
    let plan = |name: &str| FilterPlan {
        filter_name: name.to_string(),
        count: 1,
        duration_secs: 0.01,
        ..Default::default()
    };
    let config = SmartExposureConfig {
        plans: vec![plan("L"), plan("R")],
        rotate_filters: true,
        dither_on_filter_change: true,
        ..Default::default()
    };

    let status = crate::node::runtime::run_instruction(
        "smart",
        &NodeType::SmartExposure(config),
        &mut context,
    )
    .await;

    let _ = std::fs::remove_dir_all(&dir);
    assert_eq!(status, crate::NodeStatus::Success, "{}", ops.timeline());
    let pixels = ops.dither_pixels.lock().unwrap().clone();
    assert!(!pixels.is_empty(), "{}", ops.timeline());
    assert!(pixels.iter().all(|p| *p == 7.0), "{pixels:?}");
}
