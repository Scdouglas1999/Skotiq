//! Loop logic node.

pub(crate) mod wire;

use crate::node::context::ExecutionContext;
use crate::node::logic::sequential::execute_children_sequential;
use crate::node::progress::ProgressUpdate;
use crate::node::runtime::RuntimeNode;
use crate::node::Node;
use crate::scheduling::HorizonProfile;
use crate::{LoopCondition, LoopConfig, NodeStatus};

/// Effective altitude floor for an altitude loop condition.
///
/// With no horizon profile this is just the flat `condition_value` floor
/// (the prior behaviour). With a profile, the obstruction altitude at the
/// target's current azimuth is folded in: the floor becomes the higher of
/// the user's flat floor and the local horizon, so the loop only releases
/// once the target has cleared BOTH the configured minimum AND the physical
/// obstruction (tree / roofline) at that azimuth.
fn effective_altitude_floor(
    flat_floor: f64,
    horizon: Option<&HorizonProfile>,
    azimuth_deg: f64,
) -> f64 {
    match horizon {
        Some(profile) => flat_floor.max(profile.min_altitude_at(azimuth_deg)),
        None => flat_floor,
    }
}

/// [`execute_loop`] with an integration-time loop's id on the context for
/// its subtree, so the steps inside credit it.
pub async fn execute_loop_node(
    node: &mut RuntimeNode,
    config: LoopConfig,
    context: &mut ExecutionContext,
) -> NodeStatus {
    if config.condition != LoopCondition::IntegrationTime {
        return execute_loop(node, config, context).await;
    }
    context.integration_loops.push(node.id().clone());
    let status = execute_loop(node, config, context).await;
    context.integration_loops.pop();
    if status != NodeStatus::Cancelled {
        context.resume.loop_ended(node.id());
    }
    status
}

pub async fn execute_loop(
    node: &mut RuntimeNode,
    config: LoopConfig,
    context: &mut ExecutionContext,
) -> NodeStatus {
    // do NOT reset current_iteration here. A fresh run already has it at
    // 0 (from_definition / reset), and a nested re-run is preceded by the
    // parent's reset() — so the only time it's non-zero on entry is a RESUME,
    // where `resume_from_checkpoint` restored it via restore_loop_iterations.
    // Unconditionally zeroing it made a resumed Count loop restart at iteration
    // 1 and re-image every already-captured iteration.

    // Count-based loops have an explicit upper bound; condition-based loops
    // (UntilTime, AltitudeBelow, WhileDark, etc.) terminate via runtime
    // checks inside the loop body, so the bound stays effectively infinite.
    let max_iterations = match config.condition {
        // `iterations: Option<u32>` — semantically REQUIRED when condition
        // == Count, optional otherwise. UI builder enforces this; `unwrap_or(1)`
        // is a safety floor for a legacy/corrupt sequence file where Count
        // was selected without iterations. A single execution is the safest
        // interpretation of "Count with no count".
        LoopCondition::Count => config.iterations.unwrap_or(1),
        _ => u32::MAX,
    };

    // Iterations THIS execution ran. `node.current_iteration` cannot answer
    // that question: a resumed run restores it from the checkpoint before the
    // body has run once here.
    let mut iterations_run_here: u32 = 0;

    loop {
        if context.is_cancelled().await {
            return NodeStatus::Cancelled;
        }
        // A skip-to-next-target request stops the loop starting another
        // iteration. What it must not do is turn the work the loop already did
        // into a skip — the loop reports what IT did, and leaves the request
        // set for the TargetHeader that owns it. Reporting Skipped whatever had
        // happened is what put `message: "Skipped: Night root"` on the terminal
        // status of a night that captured every frame it planned and answered
        // `state: "completed"` on the same request.
        if context.is_skip_to_next_target_requested() {
            return if iterations_run_here == 0 {
                NodeStatus::Skipped
            } else {
                NodeStatus::Success
            };
        }
        // The surrounding target's end time ends the loop between iterations;
        // the target only checks it between its own children.
        if context.active_target_end_trigger_satisfied() == Some(true) {
            tracing::info!(
                "Loop '{}' ends: its target's end time has come",
                node.name()
            );
            return NodeStatus::Success;
        }

        let should_continue = match config.condition {
            LoopCondition::Count => node.current_iteration < max_iterations,
            LoopCondition::UntilTime => {
                if let Some(until) = config.condition_value {
                    // condition_value is f64 carrying a Unix timestamp; year
                    // 2038 is ~2.1e9 (< 2^31), still 1000x below f64 precision
                    // limit. f64 -> i64 saturates per Rust 1.45 spec.
                    context.run.clock.now_utc().timestamp() < (until as i64)
                } else {
                    false
                }
            }
            LoopCondition::AltitudeBelow => {
                // A bound exists when either a flat floor OR a horizon mask is
                // configured. Without either the condition can never fire, so
                // looping would be unbounded — fail closed (return false →
                // loop exits immediately) rather than spin forever.
                if config.condition_value.is_none() && config.horizon_profile.is_none() {
                    false
                } else {
                    let Some((current_alt, current_az)) = context.target_alt_az() else {
                        tracing::error!(
                            "Loop condition AltitudeBelow requires target coordinates and observer location"
                        );
                        return NodeStatus::Failure;
                    };
                    let floor = effective_altitude_floor(
                        config.condition_value.unwrap_or(0.0),
                        config.horizon_profile.as_ref(),
                        current_az,
                    );
                    // Continue while the target is still up and clear of the
                    // (flat + local-horizon) floor; stop once it drops below.
                    current_alt >= floor
                }
            }
            LoopCondition::AltitudeAbove => {
                if config.condition_value.is_none() && config.horizon_profile.is_none() {
                    false
                } else {
                    let Some((current_alt, current_az)) = context.target_alt_az() else {
                        tracing::error!(
                            "Loop condition AltitudeAbove requires target coordinates and observer location"
                        );
                        return NodeStatus::Failure;
                    };
                    let floor = effective_altitude_floor(
                        config.condition_value.unwrap_or(0.0),
                        config.horizon_profile.as_ref(),
                        current_az,
                    );
                    // Continue while the target is still below the
                    // (flat + local-horizon) floor; stop once it rises above —
                    // i.e. once it clears the tree/roofline at its azimuth.
                    current_alt <= floor
                }
            }
            LoopCondition::IntegrationTime => {
                if let Some(target_secs) = config.condition_value {
                    context
                        .resume
                        .loop_integration(node.id())
                        .is_none_or(|secs| secs < target_secs)
                } else {
                    false
                }
            }
            LoopCondition::Forever => true,
            LoopCondition::WhileDark => {
                let Some(is_dark) = context.is_dark() else {
                    tracing::error!(
                        "Loop condition WhileDark requires observer latitude/longitude"
                    );
                    return NodeStatus::Failure;
                };
                is_dark
            }
        };

        if !should_continue {
            break;
        }

        // The pass a resume continues keeps what its body had done when the
        // run stopped; every other pass starts its body over.
        let continues_stopped_pass = std::mem::take(&mut node.resumed);
        if !continues_stopped_pass {
            let mut body = Vec::new();
            for child in &node.children {
                collect_node_ids(child.as_ref(), &mut body);
            }
            context
                .resume
                .begin_pass(node.id(), node.current_iteration, body);
        }
        node.current_iteration += 1;
        iterations_run_here += 1;
        tracing::info!("=== LOOP ITERATION {} STARTING ===", node.current_iteration);
        tracing::info!("Loop has {} children", node.children.len());
        for (i, child) in node.children.iter().enumerate() {
            tracing::info!("  Child {}: '{}' (id={})", i, child.name(), child.id());
        }

        let total_children = match config.condition {
            // max_iterations is u32 -> usize widening (lossless on >=32-bit platforms).
            LoopCondition::Count => Some(max_iterations as usize),
            _ => None,
        };

        let mut update = ProgressUpdate::lifecycle(
            node.id().clone(),
            NodeStatus::Running,
            format!("Loop iteration {}", node.current_iteration),
        );
        // current_iteration is u32 -> usize widening (lossless).
        update.current_child = Some(node.current_iteration as usize);
        update.total_children = total_children;
        context.send_progress(update);

        // Children keep their status from the previous pass and would
        // short-circuit on this one; resetting them is what makes a Loop run
        // its body again.
        if !continues_stopped_pass {
            for child in &mut node.children {
                child.reset();
            }
        }

        tracing::info!(
            "Starting execute_children_sequential for iteration {}",
            node.current_iteration
        );
        let result = execute_children_sequential(node, context).await;
        tracing::info!(
            "execute_children_sequential completed with result: {:?}",
            result
        );
        if result == NodeStatus::Skipped && context.is_skip_to_next_target_requested() {
            return NodeStatus::Skipped;
        }
        if result == NodeStatus::Failure || result == NodeStatus::Cancelled {
            return result;
        }
        context
            .resume
            .finish_pass(node.id(), node.current_iteration);
    }

    NodeStatus::Success
}

fn collect_node_ids(node: &dyn Node, out: &mut Vec<crate::NodeId>) {
    out.push(node.id().clone());
    for child in node.children() {
        collect_node_ids(child.as_ref(), out);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::node::context::ExecutionContext;
    use crate::scheduling::HorizonSample;
    use crate::{LoopCondition, LoopConfig};

    fn ctx_with_target(ra_hours: f64, dec_deg: f64, lat: f64, lon: f64) -> ExecutionContext {
        let mut ctx = ExecutionContext::new_for_test("root".to_string());
        ctx.target_ra = Some(ra_hours);
        ctx.target_dec = Some(dec_deg);
        ctx.run.rig.latitude = Some(lat);
        ctx.run.rig.longitude = Some(lon);
        ctx
    }

    #[test]
    fn effective_floor_without_horizon_is_flat_floor() {
        // No profile => the flat condition_value floor is used unchanged.
        assert_eq!(effective_altitude_floor(20.0, None, 137.0), 20.0);
        assert_eq!(effective_altitude_floor(0.0, None, 0.0), 0.0);
    }

    #[test]
    fn effective_floor_takes_max_of_flat_and_horizon() {
        // Tree at 45 deg in the east; flat floor 10 deg. East target must clear
        // the tree (45), not just the flat floor.
        let h = HorizonProfile::new(vec![
            HorizonSample::new(0.0, 10.0),
            HorizonSample::new(90.0, 45.0),
        ])
        .unwrap();
        // At az 90 the horizon is 45 > flat 10 => 45 wins.
        assert!((effective_altitude_floor(10.0, Some(&h), 90.0) - 45.0).abs() < 1e-9);
        // At az 0 the horizon is 10 == flat 10 => 10.
        assert!((effective_altitude_floor(10.0, Some(&h), 0.0) - 10.0).abs() < 1e-9);
        // Flat floor higher than the horizon at this az wins.
        assert!((effective_altitude_floor(60.0, Some(&h), 90.0) - 60.0).abs() < 1e-9);
    }

    #[test]
    fn effective_floor_is_per_azimuth_not_flat() {
        // The whole point: the floor must vary with azimuth. A flat reading of
        // the profile (e.g. always using sample[0]) would make these equal.
        let h = HorizonProfile::new(vec![
            HorizonSample::new(0.0, 5.0),
            HorizonSample::new(180.0, 35.0),
        ])
        .unwrap();
        let north = effective_altitude_floor(0.0, Some(&h), 0.0);
        let south = effective_altitude_floor(0.0, Some(&h), 180.0);
        let east = effective_altitude_floor(0.0, Some(&h), 90.0);
        assert!((north - 5.0).abs() < 1e-9, "north {north}");
        assert!((south - 35.0).abs() < 1e-9, "south {south}");
        // East is the linear midpoint of the two samples (5 -> 35).
        assert!((east - 20.0).abs() < 1e-9, "east {east}");
        assert!(north < east && east < south);
    }

    #[test]
    fn current_alt_az_none_without_coords() {
        let ctx = ExecutionContext::new_for_test("root".to_string());
        assert!(ctx.target_alt_az().is_none());

        // Missing observer location alone is still None.
        let mut partial = ExecutionContext::new_for_test("root".to_string());
        partial.target_ra = Some(5.59);
        partial.target_dec = Some(-5.39);
        assert!(partial.target_alt_az().is_none());
    }

    #[test]
    fn current_alt_az_returns_finite_pair_with_coords() {
        let ctx = ctx_with_target(5.59, -5.39, 40.7, -74.0);
        let (alt, az) = ctx.target_alt_az().expect("coords present");
        assert!(alt.is_finite() && (-90.0..=90.0).contains(&alt));
        assert!(az.is_finite() && (0.0..360.0).contains(&az));
    }

    #[test]
    fn current_alt_az_matches_context_altitude() {
        // The new alt/az path must agree with the existing flat-floor altitude
        // (ExecutionContext::calculate_altitude) so behaviour is unchanged when
        // no horizon profile is configured. They use the same sin(alt) formula;
        // any LST-source drift must stay sub-degree.
        let ctx = ctx_with_target(5.59, -5.39, 40.7, -74.0);
        let (alt, _az) = ctx.target_alt_az().unwrap();
        let ctx_alt = ctx.calculate_altitude().unwrap();
        assert!(
            (alt - ctx_alt).abs() < 0.1,
            "alt {alt} vs ctx_alt {ctx_alt}"
        );
    }

    #[test]
    fn loop_config_deserializes_without_horizon_field_legacy() {
        // Legacy sequence JSON (no horizon_profile key) must still load, with
        // the field defaulting to None — preserving flat-floor-only behaviour.
        let json = r#"{"iterations":null,"condition":"AltitudeAbove","condition_value":20.0}"#;
        let cfg: LoopConfig = serde_json::from_str(json).expect("legacy config loads");
        assert!(cfg.horizon_profile.is_none());
        assert_eq!(cfg.condition_value, Some(20.0));
        assert!(matches!(cfg.condition, LoopCondition::AltitudeAbove));
    }

    #[test]
    fn loop_config_horizon_profile_round_trips() {
        let cfg = LoopConfig {
            iterations: None,
            condition: LoopCondition::AltitudeAbove,
            condition_value: Some(10.0),
            horizon_profile: HorizonProfile::new(vec![
                HorizonSample::new(0.0, 10.0),
                HorizonSample::new(90.0, 45.0),
            ]),
        };
        let json = serde_json::to_string(&cfg).unwrap();
        // Samples serialize with the Dart-compatible {"az","alt"} shape.
        assert!(json.contains("\"az\""));
        assert!(json.contains("\"alt\""));
        let back: LoopConfig = serde_json::from_str(&json).unwrap();
        let profile = back.horizon_profile.expect("profile round-trips");
        assert!((profile.min_altitude_at(90.0) - 45.0).abs() < 1e-9);
    }

    #[tokio::test]
    async fn altitude_above_unbounded_without_floor_or_horizon_exits_immediately() {
        // No condition_value and no horizon => no bound. Fail closed: the loop
        // body must not execute (should_continue == false on entry).
        let mut node = RuntimeNode::from_definition(crate::NodeDefinition {
            id: "loop".to_string(),
            name: "loop".to_string(),
            node_type: crate::NodeType::Loop(LoopConfig {
                iterations: None,
                condition: LoopCondition::AltitudeAbove,
                condition_value: None,
                horizon_profile: None,
            }),
            enabled: true,
            children: vec![],
        });
        let mut ctx = ctx_with_target(5.59, -5.39, 40.7, -74.0);
        let cfg = LoopConfig {
            iterations: None,
            condition: LoopCondition::AltitudeAbove,
            condition_value: None,
            horizon_profile: None,
        };
        let status = execute_loop(&mut node, cfg, &mut ctx).await;
        assert_eq!(status, NodeStatus::Success);
        assert_eq!(node.current_iteration, 0, "body must not run");
    }

    /// A loop whose body ran and then met a skip-to-next-target request reports
    /// what it did, not the request.
    ///
    /// Returning Skipped for a loop that had already executed its body is what
    /// put `message: "Skipped: Night root"` on the terminal status of a night
    /// that captured all 8 frames it planned and answered `state: "completed"`
    /// — the run's own verdict and the sentence describing it disagreed. The
    /// request stays set: the TargetHeader that owns it consumes it at its own
    /// boundary.
    #[tokio::test]
    async fn skip_request_after_an_executed_iteration_reports_the_work_done() {
        let mut node = RuntimeNode::from_definition(crate::NodeDefinition {
            id: "loop".to_string(),
            name: "Night root".to_string(),
            node_type: crate::NodeType::Loop(LoopConfig {
                iterations: None,
                condition: LoopCondition::Forever,
                condition_value: None,
                horizon_profile: None,
            }),
            enabled: true,
            children: vec![],
        });
        node.add_child(Box::new(SkipRequestingChild::new("expose")));

        let mut ctx = ExecutionContext::new_for_test("root".to_string());
        let cfg = LoopConfig {
            iterations: None,
            condition: LoopCondition::Forever,
            condition_value: None,
            horizon_profile: None,
        };
        let status = execute_loop(&mut node, cfg, &mut ctx).await;

        assert_eq!(
            status,
            NodeStatus::Success,
            "the loop ran its body once and then yielded to the request"
        );
        assert_eq!(node.current_iteration, 1, "exactly one iteration ran");
        assert!(
            ctx.is_skip_to_next_target_requested(),
            "the loop leaves the request for the TargetHeader that owns it"
        );
    }

    /// A request that arrives before the body has run once is a skip: the loop
    /// did nothing.
    #[tokio::test]
    async fn skip_request_before_the_first_iteration_reports_skipped() {
        let mut node = RuntimeNode::from_definition(crate::NodeDefinition {
            id: "loop".to_string(),
            name: "Night root".to_string(),
            node_type: crate::NodeType::Loop(LoopConfig {
                iterations: Some(1),
                condition: LoopCondition::Count,
                condition_value: None,
                horizon_profile: None,
            }),
            enabled: true,
            children: vec![],
        });
        node.add_child(Box::new(SkipRequestingChild::new("expose")));

        let mut ctx = ExecutionContext::new_for_test("root".to_string());
        ctx.request_skip_to_next_target();
        let cfg = LoopConfig {
            iterations: Some(1),
            condition: LoopCondition::Count,
            condition_value: None,
            horizon_profile: None,
        };
        let status = execute_loop(&mut node, cfg, &mut ctx).await;

        assert_eq!(status, NodeStatus::Skipped);
        assert_eq!(node.current_iteration, 0, "the body never ran");
    }

    /// An until-time loop reads the run's clock: on a clock pinned in 2001 it
    /// runs passes until that clock reaches the end time, whatever the
    /// computer's own clock says.
    #[tokio::test]
    async fn until_time_loop_ends_when_the_run_clock_reaches_the_end_time() {
        let config = LoopConfig {
            iterations: None,
            condition: LoopCondition::UntilTime,
            // 2001-09-09T01:46:40Z plus 150 s.
            condition_value: Some(1_000_000_150.0),
            horizon_profile: None,
        };
        let mut node = RuntimeNode::from_definition(crate::NodeDefinition {
            id: "loop".to_string(),
            name: "Until dawn".to_string(),
            node_type: crate::NodeType::Loop(config.clone()),
            enabled: true,
            children: vec![],
        });
        let clock = crate::scheduling::MockClock::at("2001-09-09T01:46:40Z");
        node.add_child(Box::new(ClockAdvancingChild {
            id: "wait".to_string(),
            node_type: crate::NodeType::Delay(crate::DelayConfig { seconds: 0.0 }),
            clock: clock.clone(),
            step: std::time::Duration::from_secs(60),
            children: Vec::new(),
        }));
        let mut ctx = ExecutionContext::new_for_test("root".to_string()).with_clock(clock);

        let status = execute_loop(&mut node, config, &mut ctx).await;

        assert_eq!(status, NodeStatus::Success);
        assert_eq!(
            node.current_iteration, 3,
            "passes start at +0 s, +60 s and +120 s; at +180 s the end time has passed"
        );
    }

    /// A child that moves the run's clock on by `step` each time it runs.
    struct ClockAdvancingChild {
        id: crate::NodeId,
        node_type: crate::NodeType,
        clock: std::sync::Arc<crate::scheduling::MockClock>,
        step: std::time::Duration,
        children: Vec<Box<dyn Node>>,
    }

    #[async_trait::async_trait]
    impl Node for ClockAdvancingChild {
        fn id(&self) -> &crate::NodeId {
            &self.id
        }

        fn name(&self) -> &str {
            &self.id
        }

        fn node_type(&self) -> &crate::NodeType {
            &self.node_type
        }

        fn is_enabled(&self) -> bool {
            true
        }

        async fn execute(&mut self, _context: &mut ExecutionContext) -> NodeStatus {
            self.clock.advance(self.step);
            NodeStatus::Success
        }

        fn reset(&mut self) {}

        async fn abort(&mut self) {}

        fn children(&self) -> &[Box<dyn Node>] {
            &self.children
        }

        fn children_mut(&mut self) -> &mut Vec<Box<dyn Node>> {
            &mut self.children
        }

        fn mark_completed(&mut self, _node_id: &crate::NodeId) {}
    }

    /// A child that asks to move on to the next target while it runs, and then
    /// finishes its own work — the exposure-burst shape.
    struct SkipRequestingChild {
        id: crate::NodeId,
        name: String,
        node_type: crate::NodeType,
        children: Vec<Box<dyn Node>>,
    }

    impl SkipRequestingChild {
        fn new(id: &str) -> Self {
            Self {
                id: id.to_string(),
                name: id.to_string(),
                node_type: crate::NodeType::Delay(crate::DelayConfig { seconds: 0.0 }),
                children: Vec::new(),
            }
        }
    }

    #[async_trait::async_trait]
    impl Node for SkipRequestingChild {
        fn id(&self) -> &crate::NodeId {
            &self.id
        }

        fn name(&self) -> &str {
            &self.name
        }

        fn node_type(&self) -> &crate::NodeType {
            &self.node_type
        }

        fn is_enabled(&self) -> bool {
            true
        }

        async fn execute(&mut self, context: &mut ExecutionContext) -> NodeStatus {
            context.request_skip_to_next_target();
            NodeStatus::Success
        }

        fn reset(&mut self) {}

        async fn abort(&mut self) {}

        fn children(&self) -> &[Box<dyn Node>] {
            &self.children
        }

        fn children_mut(&mut self) -> &mut Vec<Box<dyn Node>> {
            &mut self.children
        }

        fn mark_completed(&mut self, _node_id: &crate::NodeId) {}
    }
}
