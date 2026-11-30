//! `test_fixtures/wire_words/run_ids.json`: ids the run publishes that the
//! app compares against by value. Regenerate with
//! `SKOTIQ_WRITE_FIXTURES=1 cargo test -p skotiq_sequencer --lib app_matched_ids_tests`.

use crate::meridian_flip_executor::{
    MERIDIAN_FLIP_INSTRUCTION, MERIDIAN_FLIP_RUN_PROGRESS_NODE_ID,
};
use crate::node::logic::target_header::{
    TARGET_BELOW_FLOOR_TRIGGER_ID, TARGET_END_WHEN_TRIGGER_ID,
};
use crate::triggers::{StandardTrigger, TRIGGER_NODE_ID_PREFIX};

#[test]
fn run_ids_fixture() {
    let value = serde_json::json!({
        "meridianFlipInstruction": MERIDIAN_FLIP_INSTRUCTION,
        "meridianFlipProgressNode": MERIDIAN_FLIP_RUN_PROGRESS_NODE_ID,
        "triggerNodePrefix": TRIGGER_NODE_ID_PREFIX,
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
fn the_flip_progress_node_is_a_trigger_node() {
    assert!(MERIDIAN_FLIP_RUN_PROGRESS_NODE_ID.starts_with(TRIGGER_NODE_ID_PREFIX));
}

/// `test_fixtures/wire_words/run_defaults.json`: the darkness limit a run
/// uses when its config sets none, which the app's scheduler defaults to as
/// well (`SchedulerConfig.maxSunAltitudeDegrees`).
#[test]
fn run_defaults_fixture() {
    skotiq_wire_fixtures::pin_json(
        "wire_words/run_defaults.json",
        &serde_json::json!({
            "maxSunAltitudeDegrees": crate::instructions::DEFAULT_MAX_SUN_ALTITUDE_DEGREES,
        }),
        "a run default the app shares changed; regenerate the fixture and update the app",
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
#[test]
fn node_type_tags_fixture() {
    let tags: Vec<_> = crate::node_type_facts::every_kind()
        .iter()
        .map(crate::NodeType::wire_name)
        .collect();
    skotiq_wire_fixtures::pin_json(
        "wire_words/node_type_tags.json",
        &serde_json::json!(tags),
        "a native step type changed; regenerate the fixture and teach the app's NativePlanReader",
    );
}
