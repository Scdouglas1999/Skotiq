//! The device-id grammar against the app's copy.
//!
//! `test_fixtures/device_id/cases.json` records, for each id, what the app's
//! `DeviceId` makes of it (`device_id_fixture_test.dart`) and what
//! [`ParsedDeviceId::parse`] makes of it. The two parsers do not agree on
//! every id (the app tolerates forms the bridge refuses); the fixture states
//! each side's answer so a change on either side is a decision, not a drift.
//! Regenerate the bridge's answers after a deliberate change with
//! `SKOTIQ_WRITE_FIXTURES=1 cargo test -p skotiq_bridge --lib device_id::fixture_tests`.

use super::ParsedDeviceId;
use serde_json::{json, Value};

const FIXTURE: &str = "device_id/cases.json";

fn bridge_answer(id: &str) -> Value {
    match ParsedDeviceId::parse(id) {
        Ok(parsed) => {
            let mut value = serde_json::to_value(parsed).expect("serialize");
            if let Some(object) = value.as_object_mut() {
                object.remove("raw_id");
            }
            value
        }
        Err(_) => json!({ "refused": true }),
    }
}

#[test]
fn the_bridge_parses_every_fixture_id_as_recorded() {
    let mut cases: Vec<Value> = skotiq_wire_fixtures::fixture_json(FIXTURE);
    assert!(!cases.is_empty());
    if skotiq_wire_fixtures::writing_fixtures() {
        for case in &mut cases {
            let id = case["id"].as_str().expect("id").to_string();
            case["bridge"] = bridge_answer(&id);
        }
        let mut out = serde_json::to_string_pretty(&cases).expect("serialize");
        out.push('\n');
        std::fs::write(skotiq_wire_fixtures::fixture_path(FIXTURE), out).expect("write fixture");
        return;
    }
    for case in &cases {
        let id = case["id"].as_str().expect("id");
        assert_eq!(bridge_answer(id), case["bridge"], "{id:?}");
    }
}

/// `test_fixtures/device_id/simulator_names.json`: the name discovery gives
/// each simulator, which the app shows for a simulator id it has no record
/// for (`friendlyNameFromDeviceId`). The camera is listed by its body names:
/// in DSLR mode it is named by the record, which the app then has.
/// Regenerate with
/// `SKOTIQ_WRITE_FIXTURES=1 cargo test -p skotiq_bridge --lib simulator_names_fixture`.
#[test]
fn simulator_names_fixture() {
    use crate::device::DeviceKind;
    use crate::simulator::camera::{
        SIM_CAMERA_NAME, SIM_GUIDE_CAMERA_ID, SIM_GUIDE_CAMERA_NAME, SIM_IMAGING_CAMERA_ID,
    };
    let mut names = serde_json::Map::new();
    names.insert(SIM_IMAGING_CAMERA_ID.into(), SIM_CAMERA_NAME.into());
    names.insert(SIM_GUIDE_CAMERA_ID.into(), SIM_GUIDE_CAMERA_NAME.into());
    for device_type in DeviceKind::ALL {
        if device_type == DeviceKind::Camera {
            continue;
        }
        if let Some((id, name)) = crate::simulator::listed_simulator(device_type) {
            names.insert(id.into(), name.into());
        }
    }
    skotiq_wire_fixtures::pin_json(
        "device_id/simulator_names.json",
        &Value::Object(names),
        "a simulator's name changed; regenerate the fixture and the app follows it",
    );
}

/// `test_fixtures/device_id/simulator_camera_names.json`: the imaging
/// simulator's id and the names its record and its `Connecting`/`Connected`
/// events carry as an astro camera and in DSLR mode. Regenerate with
/// `SKOTIQ_WRITE_FIXTURES=1 cargo test -p skotiq_bridge --lib simulator_camera_names_fixture`.
#[test]
fn simulator_camera_names_fixture() {
    use crate::simulator::camera::{SIM_CAMERA_NAME, SIM_DSLR_NAME, SIM_IMAGING_CAMERA_ID};
    skotiq_wire_fixtures::pin_json(
        "device_id/simulator_camera_names.json",
        &json!({
            "id": SIM_IMAGING_CAMERA_ID,
            "camera": SIM_CAMERA_NAME,
            "dslr": SIM_DSLR_NAME,
        }),
        "the imaging simulator's names changed; regenerate the fixture",
    );
}
