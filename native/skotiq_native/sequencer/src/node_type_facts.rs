//! What each kind of step is, beside the kind: whether it takes frames, the
//! devices it uses, and its place in a calibration-only run. The start check,
//! the resume record, the trigger monitor and the app's pre-flight read these
//! instead of keeping their own lists. The app reads them through the pinned
//! `test_fixtures/node_facts/*.json`.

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
pub(crate) enum CalibrationRole {
    /// Takes calibration frames.
    Frames,
    /// Neither points at the sky nor takes frames: cooling, parking, waits,
    /// covers and the containers that hold them.
    Neutral,
    /// Points at the sky or takes light frames.
    Sky,
}

impl NodeType {
    /// Whether a step of this kind takes frames itself. Live Stacking stacks
    /// the frames other steps take, and a Plugin node's frames are the
    /// plugin's, unknown to the run; neither counts.
    pub fn takes_frames(&self) -> bool {
        matches!(
            self,
            NodeType::TakeExposure(_)
                | NodeType::SmartExposure(_)
                | NodeType::SciencePhotometry(_)
                | NodeType::FlatWizard(_)
        )
    }

    /// The devices this step uses, given its settings. Each entry is a device
    /// whose absence fails the step; the run's start check refuses a plan
    /// whose steps need a device the run was not given.
    ///
    /// A Flat Wizard changes filters only when a wheel is there, so it does
    /// not need one. A filter named on an Autofocus step needs the wheel; its
    /// per-filter settings alone do not (without a wheel they go unapplied).
    /// A Smart Exposure moves the wheel for every plan, named or not, and a
    /// photometry step moves it to its filter before its first frame: the
    /// run starts with no current filter.
    pub fn required_devices(&self) -> Vec<StepDevice> {
        use StepDevice::*;
        fn names_a_filter(filter: Option<&str>, filter_index: Option<i32>) -> bool {
            filter_index.is_some() || filter.map(str::trim).is_some_and(|name| !name.is_empty())
        }
        match self {
            NodeType::TakeExposure(config) => {
                if names_a_filter(config.filter.as_deref(), config.filter_index) {
                    vec![Camera, FilterWheel]
                } else {
                    vec![Camera]
                }
            }
            NodeType::SmartExposure(config) => {
                if config.plans.is_empty() {
                    vec![Camera]
                } else {
                    vec![Camera, FilterWheel]
                }
            }
            NodeType::FlatWizard(_) => vec![Camera],
            NodeType::SciencePhotometry(_) => vec![Camera, FilterWheel],
            NodeType::CenterTarget(_) | NodeType::PolarAlignment(_) => vec![Camera, Mount],
            NodeType::SlewToTarget(_)
            | NodeType::Park
            | NodeType::Unpark
            | NodeType::HomeMount
            | NodeType::MeridianFlip(_) => vec![Mount],
            NodeType::Autofocus(config) => {
                if config
                    .filter
                    .as_deref()
                    .is_some_and(|name| !name.trim().is_empty())
                {
                    vec![Camera, Focuser, FilterWheel]
                } else {
                    vec![Camera, Focuser]
                }
            }
            NodeType::TemperatureCompensation(_) => vec![Focuser],
            NodeType::CoolCamera(_) | NodeType::WarmCamera(_) => vec![Camera],
            NodeType::ChangeFilter(_) => vec![FilterWheel],
            NodeType::MoveRotator(_) => vec![Rotator],
            NodeType::Dither(_) | NodeType::StartGuiding(_) | NodeType::StopGuiding => {
                vec![Guider]
            }
            NodeType::OpenDome(_) | NodeType::CloseDome(_) | NodeType::ParkDome(_) => vec![Dome],
            NodeType::OpenCover(_)
            | NodeType::CloseCover(_)
            | NodeType::CalibratorOn(_)
            | NodeType::CalibratorOff(_) => vec![CoverCalibrator],
            NodeType::TargetHeader(_)
            | NodeType::TargetGroup(_)
            | NodeType::Loop(_)
            | NodeType::Parallel(_)
            | NodeType::Conditional(_)
            | NodeType::Recovery(_)
            | NodeType::TargetScheduler(_)
            | NodeType::WaitForTime(_)
            | NodeType::Delay(_)
            | NodeType::Notification(_)
            | NodeType::RunScript(_)
            | NodeType::PluginNode { .. }
            | NodeType::LiveStacking(_) => vec![],
        }
    }

    pub(crate) fn calibration_role(&self) -> CalibrationRole {
        match self {
            NodeType::TakeExposure(config) => {
                if config.frame_type.is_calibration() {
                    CalibrationRole::Frames
                } else {
                    CalibrationRole::Sky
                }
            }
            NodeType::FlatWizard(_) => CalibrationRole::Frames,
            NodeType::Loop(_)
            | NodeType::Parallel(_)
            | NodeType::Recovery(_)
            | NodeType::StopGuiding
            | NodeType::ChangeFilter(_)
            | NodeType::CoolCamera(_)
            | NodeType::WarmCamera(_)
            | NodeType::Park
            | NodeType::HomeMount
            | NodeType::WaitForTime(_)
            | NodeType::Delay(_)
            | NodeType::Notification(_)
            | NodeType::CloseDome(_)
            | NodeType::ParkDome(_)
            | NodeType::CloseCover(_)
            | NodeType::OpenCover(_)
            | NodeType::CalibratorOn(_)
            | NodeType::CalibratorOff(_) => CalibrationRole::Neutral,
            NodeType::TargetHeader(_)
            | NodeType::TargetGroup(_)
            | NodeType::Conditional(_)
            | NodeType::TargetScheduler(_)
            | NodeType::SlewToTarget(_)
            | NodeType::CenterTarget(_)
            | NodeType::Autofocus(_)
            | NodeType::TemperatureCompensation(_)
            | NodeType::Dither(_)
            | NodeType::StartGuiding(_)
            | NodeType::MoveRotator(_)
            | NodeType::Unpark
            | NodeType::RunScript(_)
            | NodeType::PolarAlignment(_)
            | NodeType::MeridianFlip(_)
            | NodeType::OpenDome(_)
            | NodeType::SmartExposure(_)
            | NodeType::PluginNode { .. }
            | NodeType::LiveStacking(_)
            | NodeType::SciencePhotometry(_) => CalibrationRole::Sky,
        }
    }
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
