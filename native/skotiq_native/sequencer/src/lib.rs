//! Skotiq Sequencer Engine
//!
//! Implements a behavior tree-based sequencer for automated imaging.

pub mod admission;
pub mod all_sky_polar;
#[cfg(test)]
mod app_matched_ids_tests;
pub mod autofocus;
#[cfg(test)]
mod autofocus_config_fixture_tests;
#[cfg(test)]
mod autofocus_screen_tests;
pub mod broadcast;
pub mod checkpoint;
pub mod decision;
pub mod depth_goal;
pub mod device_ops;
pub mod dual_rig;
mod executor;
pub mod expressions;
pub mod flat_wizard;
pub mod focuser_calibration;
mod frame_naming;
#[cfg(test)]
mod frame_naming_fixture_tests;
pub mod frame_watch;
pub mod guide_insights;
pub mod guiding_stop;
pub mod instructions;
pub(crate) mod limit_backoff;
pub mod meridian;
pub mod meridian_events;
pub mod meridian_flip_executor;
mod node;
mod node_type_facts;
mod polar_align;
pub mod quality;
pub mod recovery;
pub mod scheduling;
pub mod shared_slot;
pub mod slew_arrival;
pub mod solar;
pub mod temperature_compensation;
mod tracking_check;
mod triggers;
pub mod wire_check;
pub mod wizard;

pub use admission::{Admission, AdmissionClass, AdmissionRecord};
pub use all_sky_polar::*;
pub use checkpoint::*;
pub use decision::{
    emit_decision, DecisionCategory, DecisionEvent, DecisionReceiver, DecisionSender, RunNotice,
    RunStop, DEFAULT_DECISION_CHANNEL_CAPACITY,
};
pub use depth_goal::{
    DepthGoalBinding, DepthGoalCompletion, DepthGoalOps, DepthGoalVerdict, SharedDepthGoalOps,
};
pub use device_ops::*;
pub use dual_rig::{
    DitherBarrier, InFlightDitherPolicy, SecondaryFrameMeta, SecondaryRig, SecondaryRigConfig,
    SecondaryRigState, SecondaryRigStatus, DEFAULT_DITHER_MAX_WAIT_SECS,
};
pub use executor::*;
pub use expressions::{
    interpolate, interpolate_optional, EvaluationFrame, InterpolationError, TemplatePart,
    VariableEntry, VariableGroup, VariableValue,
};
pub use focuser_calibration::{
    derive_backlash_calibration, resolution_limit_steps, ApproachDirection,
    BacklashAnalysisThresholds, CalibrationConfidence, CalibrationRefusal, DirectionalScan,
    FocuserBacklashCalibration, MeasurementContext,
};
pub use frame_naming::{FrameSavePathRenderer, FrameToName};
pub use guiding_stop::{
    stop_guider_for_move, stop_guider_for_park, GuiderForMove, GuidingStopReason, GUIDER_STOP_BOUND,
};
pub use instructions::*;
pub use meridian_events::*;
pub use meridian_flip_executor::*;
pub use node::*;
pub use node_type_facts::StepDevice;
pub use polar_align::*;
pub use recovery::{
    compute_max_attempts, AttemptOutcome, RecoveryCause, RecoveryContext, RecoveryHistoryEntry,
    RecoveryPhase, RecoveryRuntimeConfig, RecoverySignals,
};
pub use triggers::*;

pub use autofocus::{
    AutofocusMethod as AfMethod, AutofocusResult, BacklashCompensation,
    FocusDataPoint as AfDataPoint, VCurveAutofocus,
};

pub use temperature_compensation::{CompensationMode, TemperatureCompensationConfig};

pub(crate) use node::instructions::autofocus::wire::{
    default_af_failure_hfr_tolerance_ratio, default_af_focuser_settle_time_ms,
    default_af_min_star_count, default_af_outer_crop_ratio, default_af_outlier_rejection_sigma,
    default_af_use_brightest_n_stars,
};
pub use node::instructions::autofocus::wire::{
    AutofocusConfig, AutofocusFilterConfig, AutofocusMethod,
};
pub use node::instructions::calibrator_on::wire::CalibratorOnConfig;
pub use node::instructions::center::wire::CenterConfig;
pub use node::instructions::change_filter::wire::FilterConfig;
pub use node::instructions::cool_camera::wire::CoolConfig;
pub use node::instructions::delay::wire::DelayConfig;
pub use node::instructions::dither::wire::{DitherConfig, DitherPattern};
pub use node::instructions::expose::wire::{
    Binning, ExposureConfig, ExposureTrigger, TriggerAction, TriggerCondition,
};
pub use node::instructions::flat_wizard::wire::{
    FlatWizardConfig, PanelLocation, DEFAULT_FLAT_CALIBRATION_ATTEMPTS,
    MAX_FLAT_CALIBRATION_ATTEMPTS,
};
pub use node::instructions::live_stacking::wire::{
    LiveStackingConfig, LiveStackingMode, StackMethod,
};
pub use node::instructions::meridian_flip::wire::{
    FlipFailureAction, MeridianFlipConfig, MeridianTriggerMethod, TrackingLimitPolicy,
};
pub use node::instructions::move_rotator::wire::RotatorConfig;
pub use node::instructions::notification::wire::{NotificationConfig, NotificationLevel};
pub use node::instructions::open_cover::wire::CoverCalibratorConfig;
pub use node::instructions::open_dome::wire::DomeConfig;
pub use node::instructions::run_script::wire::ScriptConfig;
pub use node::instructions::science_photometry::wire::{
    PhotometryCheckpoint, PhotometryFrameVerdict, PhotometryQualityGates, SciencePhotometryConfig,
    PHOTOMETRIC_FILTER_BANDS,
};
pub use node::instructions::slew::wire::SlewConfig;
pub use node::instructions::smart_exposure::wire::{
    FilterPlan, SmartExposureCheckpoint, SmartExposureConfig,
};
pub use node::instructions::start_guiding::wire::{GuiderSettle, StartGuidingConfig};
pub use node::instructions::wait_for_time::wire::{TwilightType, WaitTimeConfig};
pub use node::instructions::warm_camera::wire::WarmConfig;
pub use node::logic::conditional::wire::{ConditionalCheck, ConditionalConfig};
pub use node::logic::loop_node::wire::{LoopCondition, LoopConfig};
pub use node::logic::parallel::wire::ParallelConfig;
pub use node::logic::recovery::wire::RecoveryConfig;
pub use node::logic::target_header::wire::{
    FilterBudgetEntry, IntegrationBudget, MosaicPanelInfo, TargetGroupConfig, TargetHeaderConfig,
};
pub use node::logic::target_scheduler::wire::{FilterCycleMode, TargetSchedulerConfig};
pub use skotiq_frame::FrameType;
pub use triggers::wire::{
    default_autofocus_interval_frames, default_focus_drift_min_increasing_count,
    default_focus_drift_min_total_increase, default_focus_drift_window_size,
    default_guiding_rms_retention_secs, RecoveryAction, TriggerType,
};

use serde::{Deserialize, Serialize};
use std::collections::HashMap;

/// Unique identifier for a sequence node
pub type NodeId = String;

/// Defines how the safety system behaves when weather/safety devices fail or are unavailable.
/// This mirrors the Dart-side SafetyFailMode enum in app_settings.dart.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
pub enum SafetyFailMode {
    /// Treat unavailable safety data as unsafe.
    #[default]
    FailClosed,
    /// Treat unavailable safety data as safe and continue operations.
    FailOpen,
    /// Preserve prior safety state and emit an operator-visible warning.
    WarnOnly,
}

/// Status of a node execution
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum NodeStatus {
    Pending,
    Running,
    Success,
    Failure,
    Skipped,
    /// Checkpoints written before 9.7 spell it `Cancelled`.
    #[serde(alias = "Cancelled")]
    Canceled,
}

impl NodeStatus {
    pub fn is_terminal(&self) -> bool {
        matches!(
            self,
            NodeStatus::Success | NodeStatus::Failure | NodeStatus::Skipped | NodeStatus::Canceled
        )
    }
}

/// A sequence definition that can be saved/loaded
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SequenceDefinition {
    pub id: String,
    pub name: String,
    #[serde(default)]
    pub description: Option<String>,
    pub root_node_id: Option<NodeId>,
    pub nodes: Vec<NodeDefinition>,
    #[serde(default)]
    pub metadata: HashMap<String, String>,
}

impl SequenceDefinition {
    pub fn new(name: String) -> Self {
        Self {
            id: uuid::Uuid::new_v4().to_string(),
            name,
            description: None,
            root_node_id: None,
            nodes: Vec::new(),
            metadata: HashMap::new(),
        }
    }

    /// The nodes a run of this plan executes, in tree order: those reached
    /// from the root through enabled nodes only. A disabled node is skipped
    /// with everything under it, as the run skips it (`RuntimeNode::execute`
    /// returns before it descends), so nothing under it may block, check or
    /// shape the run.
    pub fn enabled_nodes(&self) -> Vec<&NodeDefinition> {
        let by_id: HashMap<&str, &NodeDefinition> =
            self.nodes.iter().map(|n| (n.id.as_str(), n)).collect();
        let mut out = Vec::new();
        let mut seen = std::collections::HashSet::new();
        let mut stack: Vec<&str> = self.root_node_id.iter().map(String::as_str).collect();
        while let Some(id) = stack.pop() {
            let Some(node) = by_id.get(id) else {
                continue;
            };
            if !node.enabled || !seen.insert(id) {
                continue;
            }
            out.push(*node);
            stack.extend(node.children.iter().rev().map(String::as_str));
        }
        out
    }
}

/// Definition of a node that can be serialized
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct NodeDefinition {
    pub id: NodeId,
    #[serde(default)]
    pub name: String,
    pub node_type: NodeType,
    #[serde(default = "default_enabled")]
    pub enabled: bool,
    #[serde(default)]
    pub children: Vec<NodeId>,
}

fn default_enabled() -> bool {
    true
}

/// Types of nodes in the sequencer
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "type")]
pub enum NodeType {
    // Container/Logic nodes
    TargetHeader(TargetHeaderConfig),
    /// Legacy alias - deserializes to TargetHeader
    #[serde(alias = "TargetGroup")]
    TargetGroup(TargetHeaderConfig),
    Loop(LoopConfig),
    Parallel(ParallelConfig),
    Conditional(ConditionalConfig),
    Recovery(RecoveryConfig),

    // Instruction nodes
    SlewToTarget(SlewConfig),
    CenterTarget(CenterConfig),
    TakeExposure(ExposureConfig),
    Autofocus(AutofocusConfig),
    TemperatureCompensation(TemperatureCompensationConfig),
    Dither(DitherConfig),
    StartGuiding(StartGuidingConfig),
    StopGuiding,
    ChangeFilter(FilterConfig),
    CoolCamera(CoolConfig),
    WarmCamera(WarmConfig),
    MoveRotator(RotatorConfig),
    Park,
    Unpark,
    /// Send the mount to its mechanical home position. Never parks it and
    /// never unparks it; a parked mount fails the node instead.
    HomeMount,
    WaitForTime(WaitTimeConfig),
    Delay(DelayConfig),
    Notification(NotificationConfig),
    RunScript(ScriptConfig),
    PolarAlignment(PolarAlignConfig),
    MeridianFlip(MeridianFlipConfig),
    OpenDome(DomeConfig),
    CloseDome(DomeConfig),
    ParkDome(DomeConfig),
    FlatWizard(FlatWizardConfig),
    // Cover Calibrator / Flat Panel instructions
    OpenCover(CoverCalibratorConfig),
    CloseCover(CoverCalibratorConfig),
    CalibratorOn(CalibratorOnConfig),
    CalibratorOff(CoverCalibratorConfig),

    // TargetScheduler — dynamic target picker. Container
    // node whose children MUST be `TargetHeader` variants; at each scheduling
    // decision point the highest-scoring runnable child is executed.
    TargetScheduler(TargetSchedulerConfig),

    // SmartExposure — one row per filter, container-style
    // instruction. Internally runs the ChangeFilter and TakeExposure
    // instruction nodes; per-filter completed counts and the current
    // plan index are persisted to `SessionCheckpoint::wizard_states` so a
    // sequence killed mid-rotation resumes on the right filter at the
    // right frame index.
    SmartExposure(SmartExposureConfig),

    // PluginNode — a plugin-contributed instruction whose
    // execution is dispatched into the Dart side via a request/response
    // protocol. The Rust executor knows only the identifiers
    // (`plugin_id`/`node_type_id`) and the opaque `config_json` blob; the
    // Dart `PluginNodeExecutor` is the one that resolves the registration
    // and runs `PluginSequenceNode.execute`.
    //
    // The runtime contract is:
    //   1. The executor emits `ExecutorEvent::PluginNodeRequested {…}`.
    //   2. Dart picks the event up via the typed sequencer-event stream,
    //      runs the plugin, and sends
    //      `ExecutorCommand::PluginNodeFinished {…}` back through the
    //      bridge.
    //   3. The Rust instruction node blocks on a oneshot keyed by node id
    //      and returns Success/Failure based on the reply.
    //
    // A timeout (default 10 minutes; overridable via `timeout_secs`) fails
    // the node loudly when no reply arrives.
    PluginNode {
        plugin_id: String,
        node_type_id: String,
        /// Opaque JSON payload that the plugin author authored on the Dart
        /// side. Rust never deserializes this — it only forwards the
        /// string verbatim. Defaults to empty string.
        #[serde(default)]
        config_json: String,
        /// Optional human-readable label surfaced in logs. The display
        /// name on `NodeDefinition` still wins for UI; this is only used
        /// when log lines need a friendlier label than the raw type id.
        #[serde(default)]
        display_name: Option<String>,
        /// Optional per-node timeout in seconds. None falls back to the
        /// executor default (600 s). `Some(0)` is treated the same as
        /// `None` (use default) rather than zero-second-fail-now, because
        /// a zero-second timeout would be a configuration bug.
        #[serde(default)]
        timeout_secs: Option<u32>,
    },

    // LiveStacking — EAA / outreach broadcast node.
    // When entered, this node arms a frame-level subscription that pipes
    // each newly-captured sub into the live-stacking engine (sigma-clipped
    // average / median rejection / pure average depending on
    // `stack_method`). The latest stacked JPEG + telemetry is published
    // to the broadcast service so a phone client on the LAN (or a public
    // outreach URL) can watch the image build up frame-by-frame.
    //
    // The node itself is asynchronous: it does NOT block the sequence.
    // The sequencer enters the node, registers the broadcast intent with
    // `BroadcastService`, and returns Success once the listener is
    // installed. The listener keeps stacking on every successful exposure
    // until the parent target/loop exits — at which point the node's
    // sibling exposures naturally stop producing frames and the stacker
    // is reset on the next start.
    LiveStacking(LiveStackingConfig),

    // Science: SciencePhotometryNode — cadence-enforced photometric
    // capture for variable-star / exoplanet timing. Inherits the standard
    // expose pipeline (camera + grading + FITS save) and layers in:
    //   * Per-frame instrumental + (optionally) differential magnitude
    //     extraction from `target_designation` + `reference_stars`.
    //   * A photometry-specific `PhotometryQualityGates` step that re-uses
    //     Image Grading's reject path for frames that fail SNR /
    //     FWHM / airmass / reference-visibility thresholds.
    //   * Cadence enforcement: if the gap between consecutive exposure
    //     starts exceeds `max_cadence_gap_secs`, the executor emits a
    //     `ProgressDetail::PhotometryCadenceBroken` warning (does NOT
    //     abort — partial cadence-broken data is still useful for offline
    //     re-analysis).
    //   * Photometric FITS keywords: `OBJCAT`, `REFSTARS`, `AIRMASS`,
    //     `MJD-OBS`, `INSTRMAG`, `DIFFMAG`, `FWHM`, `SNR`.
    //
    // See `node/instructions/science_photometry.rs` for the execution
    // flow. Its `ProgressDetail::Photometry*` reports reach the event log.
    SciencePhotometry(SciencePhotometryConfig),
}

impl NodeType {
    /// The `type` tag this node carries in a saved sequence and in the JSON
    /// the app sends.
    pub fn wire_name(&self) -> &'static str {
        match self {
            NodeType::TargetHeader(_) => "TargetHeader",
            NodeType::TargetGroup(_) => "TargetGroup",
            NodeType::Loop(_) => "Loop",
            NodeType::Parallel(_) => "Parallel",
            NodeType::Conditional(_) => "Conditional",
            NodeType::Recovery(_) => "Recovery",
            NodeType::SlewToTarget(_) => "SlewToTarget",
            NodeType::CenterTarget(_) => "CenterTarget",
            NodeType::TakeExposure(_) => "TakeExposure",
            NodeType::Autofocus(_) => "Autofocus",
            NodeType::TemperatureCompensation(_) => "TemperatureCompensation",
            NodeType::Dither(_) => "Dither",
            NodeType::StartGuiding(_) => "StartGuiding",
            NodeType::StopGuiding => "StopGuiding",
            NodeType::ChangeFilter(_) => "ChangeFilter",
            NodeType::CoolCamera(_) => "CoolCamera",
            NodeType::WarmCamera(_) => "WarmCamera",
            NodeType::MoveRotator(_) => "MoveRotator",
            NodeType::Park => "Park",
            NodeType::Unpark => "Unpark",
            NodeType::HomeMount => "HomeMount",
            NodeType::WaitForTime(_) => "WaitForTime",
            NodeType::Delay(_) => "Delay",
            NodeType::Notification(_) => "Notification",
            NodeType::RunScript(_) => "RunScript",
            NodeType::PolarAlignment(_) => "PolarAlignment",
            NodeType::MeridianFlip(_) => meridian_flip_executor::MERIDIAN_FLIP_INSTRUCTION,
            NodeType::OpenDome(_) => "OpenDome",
            NodeType::CloseDome(_) => "CloseDome",
            NodeType::ParkDome(_) => "ParkDome",
            NodeType::FlatWizard(_) => "FlatWizard",
            NodeType::OpenCover(_) => "OpenCover",
            NodeType::CloseCover(_) => "CloseCover",
            NodeType::CalibratorOn(_) => "CalibratorOn",
            NodeType::CalibratorOff(_) => "CalibratorOff",
            NodeType::TargetScheduler(_) => "TargetScheduler",
            NodeType::SmartExposure(_) => "SmartExposure",
            NodeType::PluginNode { .. } => "PluginNode",
            NodeType::LiveStacking(_) => "LiveStacking",
            NodeType::SciencePhotometry(_) => "SciencePhotometry",
        }
    }

    /// What progress events, failures and logs call this kind of step.
    pub fn display_name(&self) -> &'static str {
        match self {
            NodeType::TargetHeader(_) => "Target",
            NodeType::TargetGroup(_) => "Target",
            NodeType::Loop(_) => "Loop",
            NodeType::Parallel(_) => "Parallel",
            NodeType::Conditional(_) => "Conditional",
            NodeType::Recovery(_) => "Recovery",
            NodeType::SlewToTarget(_) => "Slew",
            NodeType::CenterTarget(_) => "Center Target",
            NodeType::TakeExposure(_) => "Exposure",
            NodeType::Autofocus(_) => "Autofocus",
            NodeType::TemperatureCompensation(_) => "Temperature Compensation",
            NodeType::Dither(_) => "Dither",
            NodeType::StartGuiding(_) => "Start Guiding",
            NodeType::StopGuiding => "Stop Guiding",
            NodeType::ChangeFilter(_) => "Change Filter",
            NodeType::CoolCamera(_) => "Cool Camera",
            NodeType::WarmCamera(_) => "Warm Camera",
            NodeType::MoveRotator(_) => "Move Rotator",
            NodeType::Park => "Park",
            NodeType::Unpark => "Unpark",
            NodeType::HomeMount => "Home Mount",
            NodeType::WaitForTime(_) => "Wait For Time",
            NodeType::Delay(_) => "Delay",
            NodeType::Notification(_) => "Notification",
            NodeType::RunScript(_) => "Run Script",
            NodeType::PolarAlignment(_) => "Polar Alignment",
            NodeType::MeridianFlip(_) => "Meridian Flip",
            NodeType::OpenDome(_) => "Open Dome",
            NodeType::CloseDome(_) => "Close Dome",
            NodeType::ParkDome(_) => "Park Dome",
            NodeType::FlatWizard(_) => "Flat Wizard",
            NodeType::OpenCover(_) => "Open Cover",
            NodeType::CloseCover(_) => "Close Cover",
            NodeType::CalibratorOn(_) => "Calibrator On",
            NodeType::CalibratorOff(_) => "Calibrator Off",
            NodeType::TargetScheduler(_) => "Target Scheduler",
            NodeType::SmartExposure(_) => "Smart Exposure",
            NodeType::PluginNode { .. } => "Plugin Node",
            NodeType::LiveStacking(_) => "Live Stacking",
            NodeType::SciencePhotometry(_) => "Science Photometry",
        }
    }

    /// True for the variants whose executor actually descends into children.
    ///
    /// Every other variant is a leaf: its instruction runs, returns a status,
    /// and the node tree never looks at `children`, so anything parented under
    /// a leaf never runs.
    pub fn accepts_children(&self) -> bool {
        matches!(
            self,
            NodeType::TargetHeader(_)
                | NodeType::TargetGroup(_)
                | NodeType::Loop(_)
                | NodeType::Parallel(_)
                | NodeType::Conditional(_)
                | NodeType::Recovery(_)
                | NodeType::TargetScheduler(_)
        )
    }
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
        use crate::StepDevice::*;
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

    pub(crate) fn calibration_role(&self) -> node_type_facts::CalibrationRole {
        match self {
            NodeType::TakeExposure(config) => {
                if config.frame_type.is_calibration() {
                    node_type_facts::CalibrationRole::Frames
                } else {
                    node_type_facts::CalibrationRole::Sky
                }
            }
            NodeType::FlatWizard(_) => node_type_facts::CalibrationRole::Frames,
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
            | NodeType::CalibratorOff(_) => node_type_facts::CalibrationRole::Neutral,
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
            | NodeType::SciencePhotometry(_) => node_type_facts::CalibrationRole::Sky,
        }
    }
}
