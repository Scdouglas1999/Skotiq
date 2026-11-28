//! `test_fixtures/wire_words/run_ids.json`: ids the run publishes that the
//! app compares against by value. Regenerate with
//! `SKOTIQ_WRITE_FIXTURES=1 cargo test -p skotiq_sequencer run_ids_fixture`.

use crate::meridian_flip_executor::MERIDIAN_FLIP_INSTRUCTION;
use crate::node::logic::target_header::{
    TARGET_BELOW_FLOOR_TRIGGER_ID, TARGET_END_WHEN_TRIGGER_ID,
};
use crate::triggers::StandardTrigger;

#[test]
fn run_ids_fixture() {
    let value = serde_json::json!({
        "meridianFlipInstruction": MERIDIAN_FLIP_INSTRUCTION,
        "targetBelowFloorTrigger": TARGET_BELOW_FLOOR_TRIGGER_ID,
        "targetEndWhenTrigger": TARGET_END_WHEN_TRIGGER_ID,
        "weatherUnsafeTrigger": StandardTrigger::WeatherUnsafe.spec().id,
    });
    skotiq_wire_fixtures::pin_json(
        "wire_words/run_ids.json",
        &value,
        "an id the app matches changed; regenerate the fixture and update the app",
    );
}

#[test]
fn the_flip_instruction_is_the_meridian_flip_node_name() {
    assert_eq!(
        crate::NodeType::MeridianFlip(Default::default()).wire_name(),
        MERIDIAN_FLIP_INSTRUCTION
    );
}

/// Every step type a native plan can name, in `wire_name` spelling. The app
/// reads a plan loaded over the API back into its own nodes and must know
/// each of these.
const NODE_TYPE_TAGS: [&str; 40] = [
    "TargetHeader",
    "TargetGroup",
    "Loop",
    "Parallel",
    "Conditional",
    "Recovery",
    "SlewToTarget",
    "CenterTarget",
    "TakeExposure",
    "Autofocus",
    "TemperatureCompensation",
    "Dither",
    "StartGuiding",
    "StopGuiding",
    "ChangeFilter",
    "CoolCamera",
    "WarmCamera",
    "MoveRotator",
    "Park",
    "Unpark",
    "HomeMount",
    "WaitForTime",
    "Delay",
    "Notification",
    "RunScript",
    "PolarAlignment",
    "MeridianFlip",
    "OpenDome",
    "CloseDome",
    "ParkDome",
    "FlatWizard",
    "OpenCover",
    "CloseCover",
    "CalibratorOn",
    "CalibratorOff",
    "TargetScheduler",
    "SmartExposure",
    "PluginNode",
    "LiveStacking",
    "SciencePhotometry",
];

/// Does not compile when a step type is added: add it to [NODE_TYPE_TAGS]
/// and the fixture with it.
#[allow(dead_code)]
fn every_step_type_is_listed(node: &crate::NodeType) {
    use crate::NodeType as N;
    match node {
        N::TargetHeader(_)
        | N::TargetGroup(_)
        | N::Loop(_)
        | N::Parallel(_)
        | N::Conditional(_)
        | N::Recovery(_)
        | N::SlewToTarget(_)
        | N::CenterTarget(_)
        | N::TakeExposure(_)
        | N::Autofocus(_)
        | N::TemperatureCompensation(_)
        | N::Dither(_)
        | N::StartGuiding(_)
        | N::StopGuiding
        | N::ChangeFilter(_)
        | N::CoolCamera(_)
        | N::WarmCamera(_)
        | N::MoveRotator(_)
        | N::Park
        | N::Unpark
        | N::HomeMount
        | N::WaitForTime(_)
        | N::Delay(_)
        | N::Notification(_)
        | N::RunScript(_)
        | N::PolarAlignment(_)
        | N::MeridianFlip(_)
        | N::OpenDome(_)
        | N::CloseDome(_)
        | N::ParkDome(_)
        | N::FlatWizard(_)
        | N::OpenCover(_)
        | N::CloseCover(_)
        | N::CalibratorOn(_)
        | N::CalibratorOff(_)
        | N::TargetScheduler(_)
        | N::SmartExposure(_)
        | N::PluginNode { .. }
        | N::LiveStacking(_)
        | N::SciencePhotometry(_) => {}
    }
}

#[test]
fn node_type_tags_fixture() {
    for tag in NODE_TYPE_TAGS {
        let read = serde_json::from_value::<crate::NodeType>(serde_json::json!({ "type": tag }));
        if let Err(e) = read {
            assert!(
                !e.to_string().contains("unknown variant"),
                "{tag} is not a native step type: {e}"
            );
        }
    }
    skotiq_wire_fixtures::pin_json(
        "wire_words/node_type_tags.json",
        &serde_json::json!(NODE_TYPE_TAGS.to_vec()),
        "a native step type changed; regenerate the fixture and teach the app's NativePlanReader",
    );
}
