//! RuntimeNode — the live behaviour-tree node built from a NodeDefinition.
//!
//! Container variants are routed to `node::logic::*` (which need
//! `&mut self.children` access); every other variant runs its instruction
//! ([`execute_instruction`]) and the result is settled here, once.

use crate::expressions::{interpolate, EvaluationFrame};
use crate::instructions::{CapturedFrame, InstructionResult, Setback};
use crate::node::context::ExecutionContext;
use crate::node::logic;
use crate::node::progress::ProgressUpdate;
use crate::node::registry::execute_instruction;
use crate::{NodeDefinition, NodeId, NodeStatus, NodeType};
use async_trait::async_trait;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

/// render a node's display name through the interpolation engine.
///
/// Display strings are non-load-bearing: when interpolation fails we log
/// at debug! (a user-visible label that won't render is annoying but not
/// dangerous) and return the raw template. Errors that are load-bearing
/// (script arguments, save paths, notification text) use a fail-closed
/// path elsewhere — this helper exists specifically for the cosmetic
/// label channel.
fn render_node_display_name(raw: &str, context: &ExecutionContext) -> String {
    // Fast path: no `${` anywhere → skip the parser entirely.
    if !raw.contains("${") {
        return raw.to_string();
    }
    let frame = EvaluationFrame::empty();
    match interpolate(raw, context, &frame) {
        Ok(rendered) => rendered,
        Err(e) => {
            tracing::debug!("Node display name `{raw}` interpolation failed (non-fatal): {e}");
            raw.to_string()
        }
    }
}

/// Maximum number of device-disconnect retry cycles for a single instruction
/// before giving up. Each cycle waits for one full recovery-driver loop, so a
/// small bound prevents an instruction that disconnects on every retry from
/// looping forever while still surviving a handful of independent USB blips.
const MAX_DISCONNECT_RETRIES: u32 = 5;

/// How long to wait for the recovery driver to engage (`is_paused == true`)
/// after an instruction promotes a device-disconnect to recovery. The
/// instruction sends the recovery request synchronously before returning, but
/// the driver task flips `is_paused` asynchronously, so we poll for a short
/// window. If the driver never engages (no recovery channel / closed channel)
/// we fail closed rather than hang.
const RECOVERY_ENGAGE_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(10);
const RECOVERY_POLL_INTERVAL: std::time::Duration = std::time::Duration::from_millis(200);

/// Run one instruction so the operator's Skip step can end it. The
/// instruction runs under a cancellation flag of its own, raised by the run's
/// Stop or by a skip request; a skip ends only this step, as Skipped, and the
/// run goes on with the next one.
async fn execute_skippable_step(
    node_id: &NodeId,
    node_type: &NodeType,
    context: &mut ExecutionContext,
) -> NodeStatus {
    if context.take_skip_current_step_request() {
        tracing::info!("Step '{}' skipped at the operator's request", node_id);
        return NodeStatus::Skipped;
    }
    let run_cancel = context.is_cancelled.clone();
    let skip = context.skip_current_step.clone();
    let step_cancel = Arc::new(AtomicBool::new(false));
    context.is_cancelled = step_cancel.clone();
    let watch = async {
        loop {
            if run_cancel.load(Ordering::Relaxed) || skip.load(Ordering::Relaxed) {
                step_cancel.store(true, Ordering::Relaxed);
            }
            tokio::time::sleep(std::time::Duration::from_millis(100)).await;
        }
    };
    let result = tokio::select! {
        result = execute_instruction_with_disconnect_retry(node_id, node_type, context) => result,
        () = watch => NodeStatus::Cancelled,
    };
    context.is_cancelled = run_cancel;
    if !context.is_cancelled.load(Ordering::Relaxed) && context.take_skip_current_step_request() {
        tracing::info!("Step '{}' skipped at the operator's request", node_id);
        return NodeStatus::Skipped;
    }
    result
}

/// One run of a leaf, settled.
struct Settled {
    status: NodeStatus,
    /// The step failed because a device it needs is not connected; the run
    /// was asked to recover it.
    lost_a_device: bool,
    /// The frames the step saved.
    frames: Vec<CapturedFrame>,
}

/// Run the leaf `node_type` once and settle its result under the node's
/// display name: the run's policy over setbacks, the failure report (on
/// `report_failure`) and a lost device's recovery request.
async fn run_once(
    node_id: &str,
    node_type: &NodeType,
    context: &mut ExecutionContext,
    report_failure: bool,
) -> Settled {
    let Some(mut result) = Box::pin(execute_instruction(node_id, node_type, context)).await else {
        tracing::error!(
            "{} is a container, not an instruction; sequence cannot proceed",
            node_type.wire_name()
        );
        return Settled {
            status: NodeStatus::Failure,
            lost_a_device: false,
            frames: Vec::new(),
        };
    };
    if let Some(change) = result.cursor.take() {
        context.apply_cursor_move(&change).await;
    }
    let lost_a_device = result.lost_a_device();
    let frames = std::mem::take(&mut result.frames);
    let ctx = context.to_instruction_context(node_id).await;
    let status = result
        .settle_reporting(node_type.display_name(), &ctx, report_failure)
        .await;
    Settled {
        status,
        lost_a_device,
        frames,
    }
}

/// Run the leaf `node_type` once, settled; see [`run_sub_step`].
#[cfg(test)]
pub(crate) async fn run_instruction(
    node_id: &str,
    node_type: &NodeType,
    context: &mut ExecutionContext,
) -> NodeStatus {
    run_sub_step(node_id, node_type, context).await.status
}

/// Run `node_type` as a step inside another node (a Smart Exposure's filter
/// change, a photometry frame), settled under its own name and reported
/// unless the node around it is a run again after a recovery. The
/// result is the settled one: it carries no message of its own to report
/// again, says whether the step lost a device, so the node around it is
/// retried after the recovery, and keeps the frames the step saved.
pub(crate) async fn run_sub_step(
    node_id: &str,
    node_type: &NodeType,
    context: &mut ExecutionContext,
) -> InstructionResult {
    let report_failure = !context.retrying_after_recovery;
    let settled = run_once(node_id, node_type, context, report_failure).await;
    InstructionResult {
        setback: settled.lost_a_device.then_some(Setback::Disconnected),
        frames: settled.frames,
        ..InstructionResult::status_only(settled.status)
    }
}

/// Execute an instruction node, retrying it if it fails because a device
/// disconnected.
///
/// The recovery driver runs in a parallel task. A step that lost a device
/// asks it to recover (see [`InstructionResult::settle`]); the node then
/// waits for the driver to engage and finish (it pauses the tree, reconnects
/// unavailable devices, then clears `is_paused` on success or sets
/// `is_cancelled` on give-up) and runs the instruction again. Its failure is
/// reported once, on the first attempt.
///
/// Fails closed: if no recovery driver engages within `RECOVERY_ENGAGE_TIMEOUT`,
/// if recovery gives up (`is_cancelled`), or if retries are exhausted, the
/// original `Failure` propagates and the normal unwind/park-on-give-up logic
/// runs.
async fn execute_instruction_with_disconnect_retry(
    node_id: &NodeId,
    node_type: &NodeType,
    context: &mut ExecutionContext,
) -> NodeStatus {
    let outer = context.retrying_after_recovery;
    let status = retry_after_disconnects(node_id, node_type, context).await;
    context.retrying_after_recovery = outer;
    status
}

async fn retry_after_disconnects(
    node_id: &NodeId,
    node_type: &NodeType,
    context: &mut ExecutionContext,
) -> NodeStatus {
    let mut attempt: u32 = 0;
    loop {
        // Snapshot BEFORE executing: any recovery cycle that completes from here
        // on advances the counter past this value, including one that finishes
        // before we start watching for it.
        let recovery_generation_before = context
            .recovery_generation
            .load(std::sync::atomic::Ordering::Acquire);

        context.retrying_after_recovery = attempt > 0;
        let settled = run_once(node_id, node_type, context, attempt == 0).await;
        if settled.status != NodeStatus::Failure || !settled.lost_a_device {
            return settled.status;
        }

        if context.is_cancelled().await {
            // A cancel arrived concurrently with the disconnect; unwind.
            return NodeStatus::Cancelled;
        }

        if attempt >= MAX_DISCONNECT_RETRIES {
            tracing::error!(
                "[RECOVERY] Instruction '{}' still failing after {} device-disconnect \
                 recovery retries; giving up",
                node_id,
                attempt
            );
            return NodeStatus::Failure;
        }
        attempt += 1;

        tracing::warn!(
            "[RECOVERY] Instruction '{}' failed on device disconnect; waiting for recovery \
             driver to reconnect before retry {}/{}",
            node_id,
            attempt,
            MAX_DISCONNECT_RETRIES
        );

        match wait_for_disconnect_recovery(context, recovery_generation_before).await {
            DisconnectRecoveryOutcome::Recovered => {
                tracing::info!(
                    "[RECOVERY] Device reconnected; retrying instruction '{}' (retry {}/{})",
                    node_id,
                    attempt,
                    MAX_DISCONNECT_RETRIES
                );
                // Loop around and re-run the instruction.
            }
            DisconnectRecoveryOutcome::Cancelled => {
                tracing::warn!(
                    "[RECOVERY] Recovery for instruction '{}' ended without reconnect; \
                     propagating failure",
                    node_id
                );
                return NodeStatus::Cancelled;
            }
            DisconnectRecoveryOutcome::NoDriver => {
                tracing::error!(
                    "[RECOVERY] No recovery driver engaged within {:?} for instruction '{}'; \
                     cannot resume — failing closed",
                    RECOVERY_ENGAGE_TIMEOUT,
                    node_id
                );
                return NodeStatus::Failure;
            }
        }
    }
}

/// Outcome of waiting for the recovery driver after a device disconnect.
enum DisconnectRecoveryOutcome {
    /// Recovery succeeded — the device is reconnected and the tree is unpaused.
    Recovered,
    /// Recovery gave up or the sequence was cancelled — unwind.
    Cancelled,
    /// No recovery driver engaged (no channel / closed) within the window.
    NoDriver,
}

/// Block until the recovery driver finishes the recovery cycle it engages in
/// response to a device-disconnect request.
///
/// State contract with the executor's recovery driver task:
/// * on entry it sets `is_paused = true`,
/// * on success it clears `is_paused` (and leaves `is_cancelled` false),
/// * on give-up it sets `is_cancelled = true`.
async fn wait_for_disconnect_recovery(
    context: &ExecutionContext,
    generation_before: u64,
) -> DisconnectRecoveryOutcome {
    // Phase 1: wait for the driver to engage (is_paused true). Bounded so a
    // missing/closed recovery channel does not hang the night.
    let engage_deadline = tokio::time::Instant::now() + RECOVERY_ENGAGE_TIMEOUT;
    loop {
        if context.is_cancelled().await {
            return DisconnectRecoveryOutcome::Cancelled;
        }
        if context.is_paused() {
            break;
        }
        // A recovery cycle that ran to completion while we were getting here
        // never leaves `is_paused` set for us to see. Without this the run died
        // on a SUCCESSFUL recovery ("No recovery driver engaged within 10s"
        // logged right after "Loop succeeded ... resuming sequence"). Checked
        // after `is_paused` so an in-flight recovery still takes Phase 2.
        if context
            .recovery_generation
            .load(std::sync::atomic::Ordering::Acquire)
            > generation_before
        {
            return DisconnectRecoveryOutcome::Recovered;
        }
        if tokio::time::Instant::now() >= engage_deadline {
            return DisconnectRecoveryOutcome::NoDriver;
        }
        tokio::time::sleep(RECOVERY_POLL_INTERVAL).await;
    }

    // Phase 2: wait for the recovery cycle to finish. `wait_while_paused`
    // blocks until `is_paused` clears or `is_cancelled` is set, returning
    // `false` on cancel. A cleared pause with no cancel means the driver
    // reconnected successfully and resumed the tree.
    if context.wait_while_paused().await {
        DisconnectRecoveryOutcome::Recovered
    } else {
        DisconnectRecoveryOutcome::Cancelled
    }
}

/// The nodes of `root`'s subtree a run executes, in tree order. A disabled
/// node is skipped with everything under it: [`RuntimeNode::execute`] returns
/// `Skipped` before it descends. The tree twin of
/// [`crate::SequenceDefinition::enabled_nodes`].
pub fn enabled_nodes(root: &dyn Node) -> Vec<&dyn Node> {
    let mut out = Vec::new();
    let mut stack = vec![root];
    while let Some(node) = stack.pop() {
        if !node.is_enabled() {
            continue;
        }
        out.push(node);
        stack.extend(node.children().iter().rev().map(|child| &**child));
    }
    out
}

/// Base trait for all behaviour-tree nodes.
#[async_trait]
pub trait Node: Send + Sync {
    fn id(&self) -> &NodeId;
    fn name(&self) -> &str;
    fn node_type(&self) -> &NodeType;
    fn is_enabled(&self) -> bool;
    async fn execute(&mut self, context: &mut ExecutionContext) -> NodeStatus;
    fn reset(&mut self);
    async fn abort(&mut self);
    fn children(&self) -> &[Box<dyn Node>];
    fn children_mut(&mut self) -> &mut Vec<Box<dyn Node>>;
    fn mark_completed(&mut self, node_id: &NodeId);

    /// record the live `current_iteration` of every Loop node in this
    /// subtree into `out` (keyed by node id), for checkpointing. Default is a
    /// no-op recursion is supplied by [`RuntimeNode`]; leaf mocks don't loop.
    fn snapshot_loop_iterations(&self, _out: &mut std::collections::HashMap<NodeId, u32>) {}

    /// restore the persisted `current_iteration` of Loop nodes in this
    /// subtree from `map`, so a resumed Count loop continues from where it
    /// stopped instead of restarting at iteration 1.
    fn restore_loop_iterations(&mut self, _map: &std::collections::HashMap<NodeId, u32>) {}

    /// Does this subtree contain `node_id`?
    fn contains_node(&self, node_id: &NodeId) -> bool {
        if self.id() == node_id {
            return true;
        }
        for child in self.children() {
            if child.contains_node(node_id) {
                return true;
            }
        }
        false
    }
}

/// A runtime node instance built from a NodeDefinition.
pub struct RuntimeNode {
    pub definition: NodeDefinition,
    pub children: Vec<Box<dyn Node>>,
    pub status: NodeStatus,
    pub current_iteration: u32,
    /// Set on a Loop by a checkpoint resume: its next pass is the one the run
    /// stopped in, and continues it rather than starting the body over.
    pub resumed: bool,
}

impl RuntimeNode {
    pub fn from_definition(def: NodeDefinition) -> Self {
        Self {
            definition: def,
            children: Vec::new(),
            status: NodeStatus::Pending,
            current_iteration: 0,
            resumed: false,
        }
    }

    pub fn add_child(&mut self, child: Box<dyn Node>) {
        self.children.push(child);
    }
}

#[async_trait]
impl Node for RuntimeNode {
    fn id(&self) -> &NodeId {
        &self.definition.id
    }

    fn name(&self) -> &str {
        &self.definition.name
    }

    fn node_type(&self) -> &NodeType {
        &self.definition.node_type
    }

    fn is_enabled(&self) -> bool {
        self.definition.enabled
    }

    async fn execute(&mut self, context: &mut ExecutionContext) -> NodeStatus {
        context.resume.node_started(self.id());
        if !self.definition.enabled {
            self.status = NodeStatus::Skipped;
            return NodeStatus::Skipped;
        }

        // Resume short-circuit. On resume, `resume_from_checkpoint` walks the
        // freshly-built tree and calls `mark_completed` on every already-Success
        // node, then the executor re-walks the whole tree; a completed node is
        // skipped here so finished steps are not run again. Loops call
        // `child.reset()` (→ Pending) before each iteration, so a repeating
        // child is never wrongly skipped.
        if self.status == NodeStatus::Success {
            tracing::debug!(
                "Resume short-circuit: node '{}' already Success, skipping re-execution",
                self.id()
            );
            return NodeStatus::Success;
        }

        self.status = NodeStatus::Running;
        context.run.take_settings();
        // render the node display name through the interpolation
        // engine so user-authored templates like
        // "Image ${target.name} with ${filter}" become live labels in the
        // Run Dashboard. Resolution failure is non-fatal here (a display
        // string is not load-bearing); we log and fall back to the raw
        // template so the operator still sees something.
        let display_name = render_node_display_name(self.name(), context);
        context.send_progress(ProgressUpdate::node_entry(self.id().clone(), display_name));

        // Cloning is cheap on serde-derived configs; this avoids a mutable
        // borrow of self.definition while we also need &mut self for the
        // container variants.
        let node_type = self.definition.node_type.clone();
        let node_id = self.definition.id.clone();

        let result = match &node_type {
            // Container / logic variants. They take `&mut self` so they can
            // walk self.children; the trait-registry dispatch does NOT cover
            // them.
            NodeType::TargetHeader(config) | NodeType::TargetGroup(config) => {
                logic::target_header::execute_target_header(self, config.clone(), context).await
            }
            NodeType::Loop(config) => {
                logic::loop_node::execute_loop_node(self, config.clone(), context).await
            }
            NodeType::Parallel(config) => {
                logic::parallel::execute_parallel(self, config.clone(), context).await
            }
            NodeType::Conditional(config) => {
                logic::conditional::execute_conditional(self, config.clone(), context).await
            }
            NodeType::Recovery(config) => {
                logic::recovery::execute_recovery(self, config.clone(), context).await
            }
            // TargetScheduler — dynamic target picker. Container
            // variant: needs &mut self to walk + reset children, so it lives
            // here alongside the other logic nodes rather than in the
            // instruction registry.
            NodeType::TargetScheduler(config) => {
                logic::target_scheduler::execute_target_scheduler(self, config.clone(), context)
                    .await
            }
            // A leaf: its instruction, retried after a device-disconnect
            // recovery (see `execute_instruction_with_disconnect_retry`).
            _ => execute_skippable_step(&node_id, &node_type, context).await,
        };

        self.status = result;
        // Re-render in case interpolation values changed between Running
        // and Completed events (e.g. a target swap between events).
        let display_name = render_node_display_name(self.name(), context);
        // The verb must follow `result`. It is
        // the last progress message a run emits (the root container is the last
        // node to reach a terminal status), and it lands in
        // `SequenceProgress.message`, which `/api/sequencer/status` returns
        // alongside the authoritative `state`.
        let verb = match result {
            NodeStatus::Success => "Completed",
            NodeStatus::Failure => "Failed",
            NodeStatus::Cancelled => "Cancelled",
            NodeStatus::Skipped => "Skipped",
            // Not reachable: `result` is the terminal status of the node body.
            // Kept exhaustive so a new NodeStatus variant fails to compile here
            // rather than silently reporting the wrong verb.
            NodeStatus::Pending | NodeStatus::Running => "Finished",
        };
        context.send_progress(ProgressUpdate::lifecycle(
            self.id().clone(),
            result,
            format!("{}: {}", verb, display_name),
        ));

        result
    }

    fn reset(&mut self) {
        self.status = NodeStatus::Pending;
        self.current_iteration = 0;
        self.resumed = false;
        for child in &mut self.children {
            child.reset();
        }
    }

    async fn abort(&mut self) {
        self.status = NodeStatus::Cancelled;
        for child in &mut self.children {
            child.abort().await;
        }
    }

    fn children(&self) -> &[Box<dyn Node>] {
        &self.children
    }

    fn children_mut(&mut self) -> &mut Vec<Box<dyn Node>> {
        &mut self.children
    }

    fn mark_completed(&mut self, node_id: &NodeId) {
        if self.id() == node_id {
            self.status = NodeStatus::Success;
        } else {
            for child in &mut self.children {
                child.mark_completed(node_id);
            }
        }
    }

    fn snapshot_loop_iterations(&self, out: &mut std::collections::HashMap<NodeId, u32>) {
        if matches!(self.definition.node_type, NodeType::Loop(_)) && self.current_iteration > 0 {
            out.insert(self.id().clone(), self.current_iteration);
        }
        for child in &self.children {
            child.snapshot_loop_iterations(out);
        }
    }

    fn restore_loop_iterations(&mut self, map: &std::collections::HashMap<NodeId, u32>) {
        if matches!(self.definition.node_type, NodeType::Loop(_)) {
            if let Some(&iter) = map.get(self.id()) {
                self.current_iteration = iter;
            }
            self.resumed = true;
        }
        for child in &mut self.children {
            child.restore_loop_iterations(map);
        }
    }
}

#[cfg(test)]
mod disconnect_recovery_tests {
    use super::*;
    use crate::node::context::ExecutionContext;

    /// When the recovery driver engages (is_paused) and then resumes the tree
    /// (clears is_paused without cancelling), the wait resolves to Recovered so
    /// the node retries the failed instruction.
    #[tokio::test]
    async fn wait_resolves_recovered_when_driver_pauses_then_resumes() {
        let ctx = ExecutionContext::new_for_test("n".to_string());
        let is_paused = ctx.is_paused.clone();
        let resume_notify = ctx.resume_notify.clone();

        // Simulate the recovery driver: engage shortly after the wait starts,
        // hold the paused state well past the wait's poll interval so the
        // engage phase reliably observes is_paused == true, then resume.
        tokio::spawn(async move {
            is_paused.store(true, Ordering::Relaxed);
            tokio::time::sleep(std::time::Duration::from_millis(600)).await;
            is_paused.store(false, Ordering::Relaxed);
            resume_notify.notify_waiters();
        });

        let outcome =
            wait_for_disconnect_recovery(&ctx, ctx.recovery_generation.load(Ordering::Acquire))
                .await;
        assert!(
            matches!(outcome, DisconnectRecoveryOutcome::Recovered),
            "driver pause->resume must resolve as Recovered so the node retries"
        );
    }

    /// When the recovery driver engages then gives up (sets is_cancelled), the
    /// wait resolves to Cancelled so the node unwinds.
    #[tokio::test]
    async fn wait_resolves_cancelled_when_driver_gives_up() {
        let ctx = ExecutionContext::new_for_test("n".to_string());
        let is_paused = ctx.is_paused.clone();
        let is_cancelled = ctx.is_cancelled.clone();
        let resume_notify = ctx.resume_notify.clone();

        tokio::spawn(async move {
            is_paused.store(true, Ordering::Relaxed);
            tokio::time::sleep(std::time::Duration::from_millis(600)).await;
            // Give-up contract: set is_cancelled (the driver also leaves
            // is_paused set, but wait_while_paused checks is_cancelled first).
            is_cancelled.store(true, Ordering::Relaxed);
            resume_notify.notify_waiters();
        });

        let outcome =
            wait_for_disconnect_recovery(&ctx, ctx.recovery_generation.load(Ordering::Acquire))
                .await;
        assert!(
            matches!(outcome, DisconnectRecoveryOutcome::Cancelled),
            "driver give-up must resolve as Cancelled so the node unwinds"
        );
    }

    /// If a cancel is already pending when the wait begins, it resolves to
    /// Cancelled immediately without waiting for a driver to engage.
    #[tokio::test]
    async fn wait_resolves_cancelled_when_already_cancelled() {
        let ctx = ExecutionContext::new_for_test("n".to_string());
        ctx.is_cancelled.store(true, Ordering::Relaxed);
        let outcome =
            wait_for_disconnect_recovery(&ctx, ctx.recovery_generation.load(Ordering::Acquire))
                .await;
        assert!(matches!(outcome, DisconnectRecoveryOutcome::Cancelled));
    }
}

/// A Parallel branch's step that loses a device asks the run to recover it;
/// a step on another branch that fails for its own reason meanwhile is not
/// retried on that recovery.
#[cfg(all(test, target_os = "linux"))]
mod branch_disconnect_tests {
    use super::*;
    use crate::instructions::{InstructionResult, Setback};
    use crate::{NodeDefinition, ScriptConfig};
    use std::time::Duration;

    #[tokio::test]
    async fn another_branchs_lost_device_does_not_retry_this_branchs_failure() {
        let dir =
            std::env::temp_dir().join(format!("skotiq_branch_disconnect_{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&dir).unwrap();
        let runs = dir.join("runs");

        let mut context = ExecutionContext::new_for_test("root".to_string());
        let (recovery_tx, mut recovery_rx) = tokio::sync::mpsc::channel(4);
        context.run.recovery_request_tx = Some(recovery_tx);
        // The recovery driver: each request is one recovery cycle that
        // reconnects the device and finishes.
        let generation = context.recovery_generation.clone();
        tokio::spawn(async move {
            while recovery_rx.recv().await.is_some() {
                generation.fetch_add(1, Ordering::AcqRel);
            }
        });
        // Branch A: a Smart Exposure's dither loses the mount while branch
        // B's step runs.
        let branch_a = context.clone();
        tokio::spawn(async move {
            tokio::time::sleep(Duration::from_millis(200)).await;
            let ctx = branch_a.to_instruction_context("a").await;
            InstructionResult::failure_because("No mount connected", Setback::Disconnected)
                .settle("Dither", &ctx)
                .await;
        });

        let mut branch_b = RuntimeNode::from_definition(NodeDefinition {
            id: "b".to_string(),
            name: "b".to_string(),
            node_type: NodeType::RunScript(ScriptConfig {
                script_path: "/bin/sh".to_string(),
                arguments: vec![
                    "-c".to_string(),
                    format!("echo run >> {}; sleep 0.6; exit 3", runs.display()),
                ],
                timeout_secs: Some(30),
            }),
            enabled: true,
            children: Vec::new(),
        });
        let status = branch_b.execute(&mut context).await;
        let ran = std::fs::read_to_string(&runs).expect("the script ran");
        std::fs::remove_dir_all(&dir).unwrap();

        assert_eq!(status, NodeStatus::Failure);
        assert_eq!(
            ran.lines().count(),
            1,
            "the script failed on its own; branch A's lost mount is not its retry"
        );
    }
}

#[cfg(test)]
mod resume_short_circuit_tests {
    use super::*;
    use crate::node::context::ExecutionContext;
    use crate::node::logic::loop_node::execute_loop;
    use crate::node::Node;
    use crate::{DelayConfig, LoopCondition, LoopConfig, NodeStatus, ParallelConfig};
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Arc;
    use std::time::Duration;

    /// Leaf spy that records how many times `execute` was entered. Used to prove
    /// a Loop re-runs its body the correct number of iterations on resume.
    struct ExecSpy {
        id: NodeId,
        node_type: NodeType,
        executed: Arc<AtomicUsize>,
        no_children: Vec<Box<dyn Node>>,
    }

    impl ExecSpy {
        fn new(id: &str, executed: Arc<AtomicUsize>) -> Self {
            Self {
                id: id.to_string(),
                node_type: NodeType::Park,
                executed,
                no_children: Vec::new(),
            }
        }
    }

    #[async_trait]
    impl Node for ExecSpy {
        fn id(&self) -> &NodeId {
            &self.id
        }
        fn name(&self) -> &str {
            "exec-spy"
        }
        fn node_type(&self) -> &NodeType {
            &self.node_type
        }
        fn is_enabled(&self) -> bool {
            true
        }
        async fn execute(&mut self, _context: &mut ExecutionContext) -> NodeStatus {
            self.executed.fetch_add(1, Ordering::SeqCst);
            NodeStatus::Success
        }
        fn reset(&mut self) {}
        async fn abort(&mut self) {}
        fn children(&self) -> &[Box<dyn Node>] {
            &self.no_children
        }
        fn children_mut(&mut self) -> &mut Vec<Box<dyn Node>> {
            &mut self.no_children
        }
        fn mark_completed(&mut self, _node_id: &NodeId) {}
    }

    fn delay_node(id: &str, seconds: f64) -> RuntimeNode {
        RuntimeNode::from_definition(crate::NodeDefinition {
            id: id.to_string(),
            name: id.to_string(),
            node_type: NodeType::Delay(DelayConfig { seconds }),
            enabled: true,
            children: Vec::new(),
        })
    }

    /// A setting changed during a run reaches the plan's next step: each node
    /// takes the run's settings as it starts (an Autofocus node then reads its
    /// filter offsets, a target its site), and the step before it ran with
    /// what it started with.
    #[tokio::test]
    async fn the_next_step_takes_settings_changed_during_the_run() {
        let executor = crate::executor::SequenceExecutor::new();
        let ops = Arc::new(crate::executor::scenario_sim_tests::ScriptedDeviceOps::new());
        *ops.observer_location.lock().unwrap() = Some((41.0, -74.0));
        let mut ctx = ExecutionContext::new_for_test("root".to_string());
        ctx.run.settings = Some(executor.run_config_store());
        ctx.run.site = Some(crate::executor::RunSite::new(ops.clone()));

        let mut first = delay_node("first", 0.0);
        first.execute(&mut ctx).await;
        let during_first = ctx.run.rig.clone();

        executor
            .handle()
            .update_run_config(|config| {
                config.filter_focus_offsets =
                    std::collections::HashMap::from([("Ha".to_string(), 120)]);
            })
            .await
            .expect("the settings apply");
        *ops.observer_location.lock().unwrap() = Some((46.0, 7.0));
        assert!(during_first.filter_focus_offsets.is_empty());
        assert_eq!(
            (during_first.latitude, during_first.longitude),
            (Some(41.0), Some(-74.0))
        );

        let mut next = delay_node("next", 0.0);
        next.execute(&mut ctx).await;
        assert_eq!(ctx.run.rig.filter_focus_offsets.get("Ha"), Some(&120));
        assert_eq!(
            (ctx.run.rig.latitude, ctx.run.rig.longitude),
            (Some(46.0), Some(7.0))
        );
    }

    /// A node whose status was restored to `Success` on resume must
    /// short-circuit out of `execute` WITHOUT dispatching its instruction. We
    /// prove "did not dispatch" by giving the node a 9999s Delay: if the
    /// short-circuit holds, `execute` returns immediately; if the restored
    /// Success were overwritten with Running and dispatched, the Delay would
    /// run for ~9999s and the tight timeout would elapse.
    #[tokio::test]
    async fn resume_skips_already_success_node() {
        let mut node = delay_node("done-step", 9999.0);
        // Simulate `resume_from_checkpoint` marking this node completed.
        node.mark_completed(&"done-step".to_string());
        assert_eq!(node.status, NodeStatus::Success);

        let mut ctx = ExecutionContext::new_for_test("done-step".to_string());

        let status = tokio::time::timeout(Duration::from_secs(2), node.execute(&mut ctx))
            .await
            .expect("resume short-circuit must return immediately, not run the 9999s delay");

        assert_eq!(
            status,
            NodeStatus::Success,
            "an already-Success node must report Success on resume"
        );
        assert_eq!(
            node.status,
            NodeStatus::Success,
            "the restored Success must NOT be overwritten with Running"
        );
    }

    /// Negative control: a fresh (Pending) node of the same kind DOES dispatch.
    /// This guards against a short-circuit that fires unconditionally and would
    /// silently skip real work. A 0s Delay dispatches and completes instantly.
    #[tokio::test]
    async fn fresh_node_still_executes() {
        let mut node = delay_node("fresh-step", 0.0);
        assert_eq!(node.status, NodeStatus::Pending);

        let mut ctx = ExecutionContext::new_for_test("fresh-step".to_string());
        let status = node.execute(&mut ctx).await;
        assert_eq!(status, NodeStatus::Success);
    }

    /// (parallel): the resume short-circuit applies to container nodes too.
    /// A Parallel node restored to Success must NOT re-spawn its branches. The
    /// child here is a 9999s Delay; if the container re-executed, it would block
    /// on that delay and the tight timeout would elapse.
    #[tokio::test]
    async fn resume_skips_already_success_parallel_container() {
        let mut node = RuntimeNode::from_definition(crate::NodeDefinition {
            id: "par".to_string(),
            name: "par".to_string(),
            node_type: NodeType::Parallel(ParallelConfig {
                required_successes: None,
            }),
            enabled: true,
            children: Vec::new(),
        });
        node.children.push(Box::new(delay_node("branch", 9999.0)));
        node.mark_completed(&"par".to_string());
        assert_eq!(node.status, NodeStatus::Success);

        let mut ctx = ExecutionContext::new_for_test("par".to_string());
        let status = tokio::time::timeout(Duration::from_secs(2), node.execute(&mut ctx))
            .await
            .expect("a resumed Success container must not re-spawn its branches");
        assert_eq!(status, NodeStatus::Success);
    }

    /// A Count loop resumed mid-run (current_iteration restored from a
    /// checkpoint) continues from where it stopped rather than restarting at 0 and
    /// re-imaging every completed iteration. Loop(count=3) restored to iteration 2
    /// runs exactly ONE more iteration (the 3rd), so the child executes exactly
    /// once.
    #[tokio::test]
    async fn resume_loop_continues_from_restored_iteration() {
        let executed = Arc::new(AtomicUsize::new(0));
        let mut node = RuntimeNode::from_definition(crate::NodeDefinition {
            id: "loop".to_string(),
            name: "loop".to_string(),
            node_type: NodeType::Loop(LoopConfig {
                iterations: Some(3),
                condition: LoopCondition::Count,
                condition_value: None,
                horizon_profile: None,
            }),
            enabled: true,
            children: Vec::new(),
        });
        node.children
            .push(Box::new(ExecSpy::new("body", executed.clone())));

        // Simulate `resume_from_checkpoint` -> restore_loop_iterations setting
        // the live iteration count to 2 (two iterations already completed).
        let mut restored = std::collections::HashMap::new();
        restored.insert("loop".to_string(), 2u32);
        node.restore_loop_iterations(&restored);
        assert_eq!(node.current_iteration, 2, "iteration must be restored to 2");

        let cfg = LoopConfig {
            iterations: Some(3),
            condition: LoopCondition::Count,
            condition_value: None,
            horizon_profile: None,
        };
        let mut ctx = ExecutionContext::new_for_test("loop".to_string());
        let status = execute_loop(&mut node, cfg, &mut ctx).await;

        assert_eq!(status, NodeStatus::Success);
        assert_eq!(
            executed.load(Ordering::SeqCst),
            1,
            "a Loop(3) resumed at iteration 2 must run only the final iteration"
        );
        assert_eq!(node.current_iteration, 3, "loop must finish at iteration 3");
    }

    /// Negative control for a FRESH Count loop (iteration 0) runs the full
    /// count. Guards against a resume fix that wrongly skips iterations on a
    /// normal (non-resumed) run.
    #[tokio::test]
    async fn fresh_loop_runs_full_count() {
        let executed = Arc::new(AtomicUsize::new(0));
        let mut node = RuntimeNode::from_definition(crate::NodeDefinition {
            id: "loop".to_string(),
            name: "loop".to_string(),
            node_type: NodeType::Loop(LoopConfig {
                iterations: Some(3),
                condition: LoopCondition::Count,
                condition_value: None,
                horizon_profile: None,
            }),
            enabled: true,
            children: Vec::new(),
        });
        node.children
            .push(Box::new(ExecSpy::new("body", executed.clone())));

        let cfg = LoopConfig {
            iterations: Some(3),
            condition: LoopCondition::Count,
            condition_value: None,
            horizon_profile: None,
        };
        let mut ctx = ExecutionContext::new_for_test("loop".to_string());
        let status = execute_loop(&mut node, cfg, &mut ctx).await;

        assert_eq!(status, NodeStatus::Success);
        assert_eq!(
            executed.load(Ordering::SeqCst),
            3,
            "a fresh Loop(3) must run all three iterations"
        );
    }
}

#[cfg(test)]
mod disconnect_recovery_race_tests {
    use super::*;
    use std::sync::atomic::Ordering as AtomicOrdering;

    fn ctx() -> ExecutionContext {
        ExecutionContext::new_for_test("node-under-test".to_string())
    }

    /// A recovery that COMPLETES before the failed instruction starts watching
    /// leaves `is_paused` already cleared, so a level-triggered check waits out
    /// its 10 s and returns `NoDriver`, killing the run on a SUCCESSFUL recovery.
    /// The generation counter makes completion observable after the fact.
    #[tokio::test]
    async fn already_completed_recovery_reads_as_recovered() {
        let context = ctx();
        let before = context.recovery_generation.load(AtomicOrdering::Acquire);

        // Driver engaged and finished entirely before we look: pause raised and
        // cleared again, generation advanced. `is_paused` is false right now.
        context
            .recovery_generation
            .fetch_add(1, AtomicOrdering::AcqRel);
        assert!(!context.is_paused());

        let outcome = wait_for_disconnect_recovery(&context, before).await;
        assert!(
            matches!(outcome, DisconnectRecoveryOutcome::Recovered),
            "a completed recovery must read as Recovered, not NoDriver"
        );
    }

    /// The fail-closed direction that must NOT regress: with no driver at all the
    /// generation never advances, so the wait still gives up rather than letting
    /// the instruction retry against hardware that was never reconnected.
    #[tokio::test(start_paused = true)]
    async fn genuinely_absent_driver_still_reports_no_driver() {
        let context = ctx();
        let before = context.recovery_generation.load(AtomicOrdering::Acquire);

        let outcome = wait_for_disconnect_recovery(&context, before).await;
        assert!(
            matches!(outcome, DisconnectRecoveryOutcome::NoDriver),
            "no driver must still fail closed"
        );
    }

    /// A cancel during the wait still unwinds rather than being mistaken for a
    /// recovery.
    #[tokio::test]
    async fn cancellation_during_wait_unwinds() {
        let context = ctx();
        let before = context.recovery_generation.load(AtomicOrdering::Acquire);
        context.is_cancelled.store(true, AtomicOrdering::Relaxed);

        let outcome = wait_for_disconnect_recovery(&context, before).await;
        assert!(matches!(outcome, DisconnectRecoveryOutcome::Cancelled));
    }
}
