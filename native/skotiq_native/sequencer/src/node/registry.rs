//! Which code runs a leaf node: one exhaustive match from `NodeType` to its
//! instruction.
//!
//! Container nodes (TargetHeader, Loop, Parallel, Conditional, Recovery,
//! TargetScheduler) walk `&mut self.children` and are run by
//! [`crate::node::runtime::RuntimeNode`] itself; every other variant has an
//! instruction here. Adding a `NodeType` variant fails to compile until it is
//! placed in this match and in [`NodeType::wire_name`] and
//! [`NodeType::display_name`].
//!
//! An instruction returns its [`InstructionResult`]; the runtime settles it
//! (the run's policy over setbacks, the failure report, the disconnect
//! retry) once, under the node's display name.

use crate::instructions::{self as run, InstructionResult};
use crate::node::context::ExecutionContext;
use crate::node::instructions as node;
use crate::node::progress::step_progress;
use crate::NodeType;

/// Run the instruction `node_type` names against `context`, or `None` for a
/// container.
pub(crate) async fn execute_instruction(
    node_id: &str,
    node_type: &NodeType,
    context: &mut ExecutionContext,
) -> Option<InstructionResult> {
    let progress = context.progress_callback.clone();
    let progress = progress.as_ref();
    Some(match node_type {
        NodeType::TargetHeader(_)
        | NodeType::TargetGroup(_)
        | NodeType::Loop(_)
        | NodeType::Parallel(_)
        | NodeType::Conditional(_)
        | NodeType::Recovery(_)
        | NodeType::TargetScheduler(_) => return None,

        NodeType::SlewToTarget(config) => {
            let ctx = context.to_instruction_context(node_id).await;
            let report = step_progress::<String>(progress, node_id, "Slew");
            run::execute_slew(config, &ctx, Some(&report)).await
        }
        NodeType::CenterTarget(config) => node::center::execute(node_id, config, context).await,
        NodeType::TakeExposure(config) => node::expose::execute(node_id, config, context).await,
        NodeType::Autofocus(config) => node::autofocus::execute(node_id, config, context).await,
        NodeType::TemperatureCompensation(config) => {
            let ctx = context.to_instruction_context(node_id).await;
            let report = step_progress::<String>(progress, node_id, "Temperature Compensation");
            crate::temperature_compensation::execute_temperature_compensation(
                config,
                &ctx,
                Some(&report),
            )
            .await
        }
        NodeType::Dither(config) => {
            let ctx = context.to_instruction_context(node_id).await;
            let report = step_progress::<String>(progress, node_id, "Dither");
            run::execute_dither(config, &ctx, Some(&report)).await
        }
        NodeType::StartGuiding(config) => {
            let ctx = context.to_instruction_context(node_id).await;
            let report = step_progress::<String>(progress, node_id, "Start Guiding");
            run::execute_start_guiding(config, &ctx, Some(&report)).await
        }
        NodeType::StopGuiding => {
            let ctx = context.to_instruction_context(node_id).await;
            let report = step_progress::<String>(progress, node_id, "Stop Guiding");
            run::execute_stop_guiding(&ctx, Some(&report)).await
        }
        NodeType::ChangeFilter(config) => {
            node::change_filter::execute(node_id, config, context).await
        }
        NodeType::CoolCamera(config) => {
            let ctx = context.to_instruction_context(node_id).await;
            let report = step_progress::<run::ThermalReading>(progress, node_id, "Cool Camera");
            run::execute_cool_camera(config, &ctx, Some(&report)).await
        }
        NodeType::WarmCamera(config) => {
            let ctx = context.to_instruction_context(node_id).await;
            let report = step_progress::<run::ThermalReading>(progress, node_id, "Warm Camera");
            run::execute_warm_camera(config, &ctx, Some(&report)).await
        }
        NodeType::MoveRotator(config) => {
            let ctx = context.to_instruction_context(node_id).await;
            let report = step_progress::<String>(progress, node_id, "Move Rotator");
            run::execute_rotator_move(config, &ctx, Some(&report)).await
        }
        NodeType::Park => run::execute_park(&context.to_instruction_context(node_id).await).await,
        NodeType::Unpark => {
            run::execute_unpark(&context.to_instruction_context(node_id).await).await
        }
        NodeType::HomeMount => {
            run::execute_home_mount(&context.to_instruction_context(node_id).await).await
        }
        NodeType::WaitForTime(config) => {
            let ctx = context.to_instruction_context(node_id).await;
            let report = step_progress::<String>(progress, node_id, "Wait");
            run::execute_wait_time(config, &ctx, Some(&report)).await
        }
        NodeType::Delay(config) => {
            let report = step_progress::<String>(progress, node_id, "Delay");
            run::execute_delay(config, context, Some(&report)).await
        }
        NodeType::Notification(config) => {
            node::notification::execute(node_id, config, context).await
        }
        NodeType::RunScript(config) => node::run_script::execute(node_id, config, context).await,
        NodeType::PolarAlignment(config) => {
            node::polar_alignment::execute(node_id, config, context).await
        }
        NodeType::MeridianFlip(config) => {
            let ctx = context.to_instruction_context(node_id).await;
            let report = step_progress::<String>(progress, node_id, "Meridian Flip");
            run::execute_meridian_flip(config, &ctx, Some(&report)).await
        }
        NodeType::OpenDome(config) => {
            let ctx = context.to_instruction_context(node_id).await;
            let report = step_progress::<String>(progress, node_id, "Open Dome");
            run::execute_open_dome(config, &ctx, Some(&report)).await
        }
        NodeType::CloseDome(config) => {
            let ctx = context.to_instruction_context(node_id).await;
            let report = step_progress::<String>(progress, node_id, "Close Dome");
            run::execute_close_dome(config, &ctx, Some(&report)).await
        }
        NodeType::ParkDome(config) => {
            let ctx = context.to_instruction_context(node_id).await;
            let report = step_progress::<String>(progress, node_id, "Park Dome");
            run::execute_park_dome(config, &ctx, Some(&report)).await
        }
        NodeType::FlatWizard(config) => {
            let ctx = context.to_instruction_context(node_id).await;
            let report = step_progress::<String>(progress, node_id, "Flat Wizard");
            crate::flat_wizard::execute_flat_wizard(config, &ctx, Some(&report)).await
        }
        NodeType::OpenCover(config) => {
            let ctx = context.to_instruction_context(node_id).await;
            let report = step_progress::<String>(progress, node_id, "Open Cover");
            run::execute_open_cover(config, &ctx, Some(&report)).await
        }
        NodeType::CloseCover(config) => {
            let ctx = context.to_instruction_context(node_id).await;
            let report = step_progress::<String>(progress, node_id, "Close Cover");
            run::execute_close_cover(config, &ctx, Some(&report)).await
        }
        NodeType::CalibratorOn(config) => {
            let ctx = context.to_instruction_context(node_id).await;
            let report = step_progress::<String>(progress, node_id, "Calibrator On");
            run::execute_calibrator_on(config, &ctx, Some(&report)).await
        }
        NodeType::CalibratorOff(config) => {
            let ctx = context.to_instruction_context(node_id).await;
            let report = step_progress::<String>(progress, node_id, "Calibrator Off");
            run::execute_calibrator_off(config, &ctx, Some(&report)).await
        }
        NodeType::SmartExposure(config) => {
            node::smart_exposure::execute(node_id, config, context).await
        }
        NodeType::PluginNode {
            plugin_id,
            node_type_id,
            config_json,
            display_name,
            timeout_secs,
        } => {
            let call = node::plugin_node::PluginCall {
                plugin_id,
                node_type_id,
                config_json,
                display_name,
                timeout_secs,
                step: node_type.display_name(),
            };
            node::plugin_node::execute(node_id, call, context).await
        }
        NodeType::LiveStacking(config) => {
            node::live_stacking::execute(node_id, config, context).await
        }
        NodeType::SciencePhotometry(config) => {
            node::science_photometry::execute(node_id, config, context).await
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Saved sequences and the app's JSON carry these tags; they must not
    /// change, and `wire_name` must say what serde writes.
    #[test]
    fn wire_names_are_the_serialized_type_tags() {
        for node_type in crate::node_type_facts::every_kind() {
            let wire = node_type.wire_name();
            let json = serde_json::to_value(&node_type).expect("node type serializes");
            assert_eq!(json["type"], wire, "{wire}");
            let back: NodeType = serde_json::from_value(json).expect("node type deserializes");
            assert_eq!(back.wire_name(), wire);
        }
    }

    /// A container runs no instruction; every leaf variant has one, which
    /// the exhaustive match enforces.
    #[tokio::test]
    async fn a_container_runs_no_instruction() {
        for node_type in crate::node_type_facts::every_kind() {
            if node_type.accepts_children() {
                let mut context = ExecutionContext::new_for_test("n".to_string());
                assert!(
                    execute_instruction("n", &node_type, &mut context)
                        .await
                        .is_none(),
                    "{}",
                    node_type.wire_name()
                );
            }
        }
    }
}
