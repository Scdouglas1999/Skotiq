//! The vocabulary of the step-kind facts on [`crate::NodeType`] (whether a
//! step takes frames, the devices it uses, its place in a calibration-only
//! run), the list of every kind, and the fixtures the app reads them from
//! (`test_fixtures/node_facts/*.json`).

#[cfg(test)]
use crate::NodeType;
use serde::Serialize;

/// A device a step uses.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum StepDevice {
    Camera,
    Mount,
    FilterWheel,
    Focuser,
    Rotator,
    Guider,
    Dome,
    CoverCalibrator,
}

/// How a step counts toward a calibration-only run (darks, bias, flats).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CalibrationRole {
    /// Takes calibration frames.
    Frames,
    /// Neither points at the sky nor takes frames: cooling, parking, waits,
    /// covers and the containers that hold them.
    Neutral,
    /// Points at the sky or takes light frames.
    Sky,
}

/// One step of every kind, each with its default settings.
#[cfg(test)]
pub(crate) fn every_kind() -> Vec<NodeType> {
    vec![
        NodeType::TargetHeader(Default::default()),
        NodeType::TargetGroup(Default::default()),
        NodeType::Loop(Default::default()),
        NodeType::Parallel(Default::default()),
        NodeType::Conditional(Default::default()),
        NodeType::Recovery(Default::default()),
        NodeType::SlewToTarget(Default::default()),
        NodeType::CenterTarget(Default::default()),
        NodeType::TakeExposure(Default::default()),
        NodeType::Autofocus(Default::default()),
        NodeType::TemperatureCompensation(Default::default()),
        NodeType::Dither(Default::default()),
        NodeType::StartGuiding(Default::default()),
        NodeType::StopGuiding,
        NodeType::ChangeFilter(Default::default()),
        NodeType::CoolCamera(Default::default()),
        NodeType::WarmCamera(Default::default()),
        NodeType::MoveRotator(Default::default()),
        NodeType::Park,
        NodeType::Unpark,
        NodeType::HomeMount,
        NodeType::WaitForTime(Default::default()),
        NodeType::Delay(Default::default()),
        NodeType::Notification(Default::default()),
        NodeType::RunScript(Default::default()),
        NodeType::PolarAlignment(Default::default()),
        NodeType::MeridianFlip(Default::default()),
        NodeType::OpenDome(Default::default()),
        NodeType::CloseDome(Default::default()),
        NodeType::ParkDome(Default::default()),
        NodeType::FlatWizard(Default::default()),
        NodeType::OpenCover(Default::default()),
        NodeType::CloseCover(Default::default()),
        NodeType::CalibratorOn(Default::default()),
        NodeType::CalibratorOff(Default::default()),
        NodeType::TargetScheduler(Default::default()),
        NodeType::SmartExposure(Default::default()),
        NodeType::PluginNode {
            plugin_id: "com.example.test".to_string(),
            node_type_id: "noop".to_string(),
            config_json: String::new(),
            display_name: None,
            timeout_secs: None,
        },
        NodeType::LiveStacking(Default::default()),
        NodeType::SciencePhotometry(Default::default()),
    ]
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeSet;

    /// Does not compile when a kind is added: add it to [every_kind].
    #[allow(dead_code)]
    fn every_kind_is_listed(node: &NodeType) {
        use NodeType as N;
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
    fn every_kind_is_listed_once() {
        let kinds = every_kind();
        let names: BTreeSet<_> = kinds.iter().map(NodeType::wire_name).collect();
        assert_eq!(names.len(), kinds.len());
    }

    /// `test_fixtures/node_facts/node_types.json`: each kind's tag, the name
    /// the run reports it under, whether it holds steps or takes frames, and
    /// the timeouts a step left unset runs with. The app's node table and its
    /// editors read this. Regenerate with
    /// `SKOTIQ_WRITE_FIXTURES=1 cargo test -p skotiq_sequencer --lib node_type_facts`.
    #[test]
    fn node_types_fixture() {
        let kinds: Vec<_> = every_kind()
            .iter()
            .map(|kind| {
                serde_json::json!({
                    "wireName": kind.wire_name(),
                    "displayName": kind.display_name(),
                    "container": kind.accepts_children(),
                    "takesFrames": kind.takes_frames(),
                })
            })
            .collect();
        skotiq_wire_fixtures::pin_json(
            "node_facts/node_types.json",
            &serde_json::json!({
                "kinds": kinds,
                "defaults": {
                    "scriptTimeoutSecs": crate::instructions::DEFAULT_SCRIPT_TIMEOUT_SECS,
                    "pluginTimeoutSecs":
                        crate::node::instructions::plugin_node::DEFAULT_PLUGIN_NODE_TIMEOUT_SECS,
                },
            }),
            "a step kind's facts changed; regenerate the fixture and the app's table \
             (packages/skotiq_core: dart run tool/generate_node_facts.dart)",
        );
    }

    /// The steps whose devices depend on their settings, each way.
    fn settings_cases() -> Vec<NodeType> {
        vec![
            NodeType::TakeExposure(crate::ExposureConfig {
                filter: Some("Ha".into()),
                ..Default::default()
            }),
            NodeType::TakeExposure(crate::ExposureConfig {
                filter_index: Some(2),
                ..Default::default()
            }),
            NodeType::TakeExposure(crate::ExposureConfig {
                filter: Some("  ".into()),
                ..Default::default()
            }),
            NodeType::SmartExposure(crate::SmartExposureConfig {
                plans: vec![Default::default()],
                ..Default::default()
            }),
            NodeType::Autofocus(crate::AutofocusConfig {
                filter: Some("L".into()),
                ..Default::default()
            }),
            NodeType::SciencePhotometry(crate::SciencePhotometryConfig {
                filter: "V".into(),
                ..Default::default()
            }),
        ]
    }

    /// `test_fixtures/node_facts/required_devices.json`: the devices a step
    /// needs, for one step of every kind and for the settings that change
    /// the answer. The app's pre-flight reads each step through its native
    /// plan reader and must name the same devices.
    #[test]
    fn required_devices_fixture() {
        let cases: Vec<_> = every_kind()
            .into_iter()
            .chain(settings_cases())
            .map(|kind| {
                serde_json::json!({
                    "node": serde_json::to_value(&kind).expect("a step serializes"),
                    "devices": kind.required_devices(),
                })
            })
            .collect();
        skotiq_wire_fixtures::pin_json(
            "node_facts/required_devices.json",
            &serde_json::json!(cases),
            "the devices a step needs changed; regenerate the fixture and check the app's \
             NodeKind.requiredDevicesOf",
        );
    }

    #[test]
    fn a_photometry_step_needs_the_wheel_it_moves() {
        let step = NodeType::SciencePhotometry(Default::default());
        assert!(step.required_devices().contains(&StepDevice::FilterWheel));
    }

    #[test]
    fn a_frame_taking_step_needs_a_camera() {
        for kind in every_kind().into_iter().chain(settings_cases()) {
            if kind.takes_frames() {
                assert!(
                    kind.required_devices().contains(&StepDevice::Camera),
                    "{}",
                    kind.wire_name()
                );
            }
        }
    }
}
