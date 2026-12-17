//! The context an instruction runs against and the result it returns.

use super::*;

/// Why an instruction fell short, where that changes what the run does next.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Setback {
    /// A device the instruction needs is not connected. The run reconnects
    /// it and runs the instruction again.
    Disconnected,
    /// The mount is parked and did not unpark for the slew.
    MountParked,
    /// The mount took the slew and stayed where it was, as one stopped at an
    /// axis limit does.
    DidNotMove,
    /// The slew finished, but outside the tolerance around the target.
    OffTarget,
    /// The slew finished, but the mount's position could not be read back.
    PositionUnverified,
    /// Centering ran out of attempts without solving or converging.
    CenterNotConverged,
    /// The Flat Wizard never reached the target level.
    FlatsNotConverged,
    /// The autofocus sweep did not find focus and put the focuser back.
    /// `focuser_before` is where the focuser was when the sweep started.
    FocusNotFound { focuser_before: Option<i32> },
    /// The guider found no guide star.
    NoGuideStar,
    /// The meridian flip failed.
    FlipFailed,
    /// The Sun is above the run's limit for light frames.
    SunUp,
    /// The target has no coordinates.
    TargetUnset,
    /// The step was stopped on request before it finished.
    Canceled,
}

/// Result of an instruction execution
#[derive(Debug)]
pub struct InstructionResult {
    pub status: NodeStatus,
    pub message: Option<String>,
    pub data: Option<Box<serde_json::Value>>,
    /// HFR values from exposures (for trigger monitoring)
    pub hfr_values: Vec<f64>,
    /// The frames an exposure burst saved, in order.
    pub frames: Vec<crate::instructions::CapturedFrame>,
    /// Set by the instruction when it knows why it fell short; see
    /// [`Self::setback`].
    pub setback: Option<Setback>,
    /// What the step moved, for the node tree's cursor.
    pub cursor: Option<Box<CursorMove>>,
}

impl InstructionResult {
    pub fn success() -> Self {
        Self {
            status: NodeStatus::Success,
            message: None,
            data: None,
            hfr_values: Vec::new(),
            frames: Vec::new(),
            setback: None,
            cursor: None,
        }
    }

    /// This result, carrying what the step moved when it succeeded.
    pub fn moved(self, change: CursorMove) -> Self {
        if self.status != NodeStatus::Success {
            return self;
        }
        Self {
            cursor: Some(Box::new(change)),
            ..self
        }
    }

    /// A result that says only how the step ended; its failure has no
    /// message for the run to report.
    pub fn status_only(status: NodeStatus) -> Self {
        Self {
            status,
            ..Self::success()
        }
    }

    pub fn success_with_message(message: impl Into<String>) -> Self {
        Self {
            message: Some(message.into()),
            ..Self::success()
        }
    }

    pub fn failure(message: impl Into<String>) -> Self {
        Self {
            status: NodeStatus::Failure,
            message: Some(message.into()),
            ..Self::success()
        }
    }

    pub fn failure_because(message: impl Into<String>, setback: Setback) -> Self {
        Self {
            setback: Some(setback),
            ..Self::failure(message)
        }
    }

    /// This failure came from `error`. A device that is not connected makes
    /// it a disconnect whatever the instruction was doing: a device that
    /// dropped is reconnected before anything else is judged. An operation
    /// stopped on request makes a failure with no other setback a
    /// cancellation.
    pub fn caused_by(self, error: &crate::device_ops::DeviceError) -> Self {
        let setback = match error {
            crate::device_ops::DeviceError::NotConnected { .. } => Setback::Disconnected,
            crate::device_ops::DeviceError::Canceled(_) if self.setback.is_none() => {
                Setback::Canceled
            }
            _ => return self,
        };
        Self {
            setback: Some(setback),
            ..self
        }
    }

    /// The step could not do its job and the run goes on; `message` says why.
    pub fn skipped(message: impl Into<String>) -> Self {
        Self {
            status: NodeStatus::Skipped,
            message: Some(message.into()),
            ..Self::success()
        }
    }

    pub fn canceled(message: impl Into<String>) -> Self {
        Self {
            status: NodeStatus::Canceled,
            message: Some(message.into()),
            ..Self::success()
        }
    }

    /// Why this result fell short.
    pub fn setback(&self) -> Option<Setback> {
        if self.status != NodeStatus::Failure {
            return None;
        }
        self.setback
    }

    /// The step failed because a device it needs is not connected.
    pub fn lost_a_device(&self) -> bool {
        self.setback() == Some(Setback::Disconnected)
    }

    /// The node's status for this result under the run's policy, telling the
    /// operator what happened. Quality problems never stop the run (owner
    /// decision 2026-10-06): an off-target slew and a centering that did not
    /// converge carry on unless the operator chose to stop on quality
    /// problems; flats that did not converge and a missed focus always carry
    /// on. Each reports Skipped, which its container steps past; Failure
    /// would end the target and, through it, the night.
    pub async fn settle(self, node_name: &str, ctx: &InstructionContext) -> NodeStatus {
        self.settle_reporting(node_name, ctx, true).await
    }

    /// [`Self::settle`], publishing a failure to the run only on
    /// `report_failure`: a step run again after its device was recovered has
    /// already reported the failure once.
    pub(crate) async fn settle_reporting(
        self,
        node_name: &str,
        ctx: &InstructionContext,
        report_failure: bool,
    ) -> NodeStatus {
        match self.setback() {
            Some(Setback::OffTarget) if !ctx.stops_on_quality_problems().await => {
                let problem = format!(
                    "{} Skotiq slewed twice and goes on from here.",
                    self.message
                        .as_deref()
                        .unwrap_or("The slew landed off target.")
                );
                ctx.notify_quality_problem_continuing("Slew", &problem);
                NodeStatus::Skipped
            }
            Some(Setback::CenterNotConverged) if !ctx.stops_on_quality_problems().await => {
                let target = ctx.target_name.as_deref().unwrap_or("the target");
                let problem = format!(
                    "{} on {target}. The mount stays where the last correction put it.",
                    self.message
                        .as_deref()
                        .unwrap_or("Centering did not converge")
                );
                ctx.notify_quality_problem_continuing("Center", &problem);
                NodeStatus::Skipped
            }
            Some(Setback::FlatsNotConverged) => {
                let reason = self.message.as_deref().unwrap_or("flats did not converge");
                let message = format!("Flats skipped, the run continues: {reason}");
                tracing::warn!("{}", message);
                if let Some(event_tx) = &ctx.run.event_tx {
                    let _ = event_tx.send(crate::executor::ExecutorEvent::Warning { message });
                }
                NodeStatus::Skipped
            }
            Some(Setback::FocusNotFound { focuser_before }) => {
                notify_autofocus_failed_continuing(ctx, node_name, &self, focuser_before).await;
                NodeStatus::Skipped
            }
            _ => self.log_and_get_status_with_context(node_name, ctx, report_failure),
        }
    }

    /// Get the status, logging any failure or cancellation message.
    /// This ensures error messages are not silently discarded.
    pub fn log_and_get_status(self, node_name: &str) -> NodeStatus {
        self.log_and_get_status_with_recovery(node_name, None)
    }

    /// Get the status, logging failures and promoting disconnected-device
    /// failures to the executor recovery loop when the live context exposes
    /// a recovery request channel.
    fn log_and_get_status_with_context(
        self,
        node_name: &str,
        ctx: &InstructionContext,
        report_failure: bool,
    ) -> NodeStatus {
        // The run's record of why the step failed: the node tree hands the
        // executor a bare `NodeStatus`, so without it the run's terminal
        // event, toast and persisted `errorMessages` read "Sequence failed".
        if report_failure && matches!(self.status, NodeStatus::Failure) {
            if let (Some(message), Some(event_tx)) =
                (self.message.as_deref(), ctx.run.event_tx.as_ref())
            {
                let _ = event_tx.send(crate::executor::ExecutorEvent::InstructionFailed {
                    node_name: node_name.to_string(),
                    message: message.to_string(),
                    canceled: self.setback() == Some(Setback::Canceled),
                });
            }
        }
        self.log_and_get_status_with_recovery(node_name, ctx.run.recovery_request_tx.as_ref())
    }

    pub(crate) fn log_and_get_status_with_recovery(
        self,
        node_name: &str,
        recovery_request_tx: Option<&mpsc::Sender<crate::recovery::RecoveryCause>>,
    ) -> NodeStatus {
        match self.status {
            NodeStatus::Failure => {
                if let Some(msg) = &self.message {
                    tracing::error!("{} failed: {}", node_name, msg);
                    if self.lost_a_device() {
                        request_device_disconnected_recovery(node_name, msg, recovery_request_tx);
                    }
                } else {
                    tracing::error!("{} failed (no details)", node_name);
                }
            }
            NodeStatus::Canceled => {
                if let Some(msg) = &self.message {
                    tracing::warn!("{} canceled: {}", node_name, msg);
                }
            }
            _ => {}
        }
        self.status
    }
}

/// The devices the host assigned to the executor's runs, by role: the
/// canonical `driver:vendor:id` strings device dispatch uses. The executor and
/// its handle share them, so a reader outside a run (the motion guard's
/// recovery frame) never waits for the executor.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct AssignedDevices {
    pub camera_id: Option<String>,
    pub mount_id: Option<String>,
    pub focuser_id: Option<String>,
    pub filterwheel_id: Option<String>,
    pub rotator_id: Option<String>,
    pub dome_id: Option<String>,
    pub cover_calibrator_id: Option<String>,
}

/// The devices a run drives by role, where its frames go, the observing site,
/// and the focus offset of each filter (steps, positive is outward).
#[derive(Debug, Clone, Default)]
pub struct RunRig {
    pub camera_id: Option<String>,
    pub mount_id: Option<String>,
    pub focuser_id: Option<String>,
    pub filterwheel_id: Option<String>,
    pub rotator_id: Option<String>,
    pub dome_id: Option<String>,
    pub cover_calibrator_id: Option<String>,
    pub save_path: Option<PathBuf>,
    /// Degrees.
    pub latitude: Option<f64>,
    /// Degrees.
    pub longitude: Option<f64>,
    pub filter_focus_offsets: std::collections::HashMap<String, i32>,
    /// The filter [`Self::filter_focus_offsets`] are measured from. Offset 0.
    pub filter_focus_reference: Option<String>,
}

impl RunRig {
    /// A rig of `devices` and nothing else.
    pub fn with_devices(devices: AssignedDevices) -> Self {
        let AssignedDevices {
            camera_id,
            mount_id,
            focuser_id,
            filterwheel_id,
            rotator_id,
            dome_id,
            cover_calibrator_id,
        } = devices;
        Self {
            camera_id,
            mount_id,
            focuser_id,
            filterwheel_id,
            rotator_id,
            dome_id,
            cover_calibrator_id,
            ..Self::default()
        }
    }

    /// The devices this rig drives, by role.
    pub fn devices(&self) -> AssignedDevices {
        AssignedDevices {
            camera_id: self.camera_id.clone(),
            mount_id: self.mount_id.clone(),
            focuser_id: self.focuser_id.clone(),
            filterwheel_id: self.filterwheel_id.clone(),
            rotator_id: self.rotator_id.clone(),
            dome_id: self.dome_id.clone(),
            cover_calibrator_id: self.cover_calibrator_id.clone(),
        }
    }

    pub fn connected_device_ids(&self) -> Vec<String> {
        self.devices().ids()
    }
}

impl AssignedDevices {
    /// The ids of every assigned role.
    pub fn ids(self) -> Vec<String> {
        [
            self.camera_id,
            self.mount_id,
            self.focuser_id,
            self.filterwheel_id,
            self.rotator_id,
            self.dome_id,
            self.cover_calibrator_id,
        ]
        .into_iter()
        .flatten()
        .collect()
    }
}

/// The dome a run drives: the one assigned to it, else the one the device
/// layer has connected. Nothing in the app assigns a dome to the run, so on a
/// real rig it is always the connected one.
pub(crate) async fn run_dome_id(
    assigned: Option<&str>,
    device_ops: &SharedDeviceOps,
) -> Option<String> {
    match assigned {
        Some(id) => Some(id.to_string()),
        None => device_ops.active_dome_id().await,
    }
}

/// What a run writes into the header of every frame it saves: `SK-SESID`,
/// `OBSERVER`, `SITEELEV`, `INSTRUME` ("<make> <model>"), `TELESCOP`,
/// `FOCALLEN` and `APTDIA`. Empty outside a run.
#[derive(Debug, Clone, Default)]
pub struct FrameIdentity {
    /// One id per run start, linking its frames to one imaging session.
    pub session_id: String,
    pub observer_name: Option<String>,
    pub site_elevation_m: Option<f64>,
    pub camera_make: Option<String>,
    pub camera_model: Option<String>,
    pub telescope_name: Option<String>,
    pub telescope_focal_length_mm: Option<f64>,
    pub telescope_aperture_mm: Option<f64>,
}

/// The operator's settings one frame is taken with; see
/// [`RunShared::frame_settings`].
#[derive(Debug, Clone)]
pub struct FrameSettings {
    pub default_quality_check: Option<crate::quality::ImageQualityCheck>,
    pub reject_folder_path: Option<String>,
    pub camera_file_saving: crate::CameraFileSaving,
}

/// How a run grades its frames and what grading has learned so far. Every
/// exposure of the run shares one set, so baselines and totals are the run's.
#[derive(Clone)]
pub struct GradingState {
    /// The thresholds a Take Exposures node without its own `quality_check`
    /// grades against. `None` grades nothing.
    pub default_quality_check: Option<crate::quality::ImageQualityCheck>,
    /// Where rejected frames go, relative to the save folder or absolute.
    /// `None` is a `Reject/` folder beside the frames.
    pub reject_folder_path: Option<String>,
    /// The HFR of the run's first accepted frames of each filter.
    pub first_frames_hfr: Arc<parking_lot::Mutex<crate::quality::FirstFramesHfrByFilter>>,
    /// Star-count (and HFR) baselines, one per target and filter.
    pub star_count_baselines: crate::quality::StarCountBaselines,
    /// Rejected frames in a row; reset by every accepted frame.
    pub consecutive_rejects: Arc<std::sync::atomic::AtomicU32>,
    pub frames_accepted: Arc<std::sync::atomic::AtomicU32>,
    pub frames_rejected: Arc<std::sync::atomic::AtomicU32>,
    /// The last [`crate::quality::FORENSIC_HISTORY_LEN`] frames with the
    /// conditions they were taken in, for classifying a rejection.
    pub forensics_history:
        Arc<tokio::sync::RwLock<std::collections::VecDeque<crate::quality::RecentFrameSample>>>,
}

impl Default for GradingState {
    fn default() -> Self {
        Self {
            default_quality_check: None,
            reject_folder_path: None,
            first_frames_hfr: Arc::default(),
            star_count_baselines: Default::default(),
            consecutive_rejects: Arc::default(),
            frames_accepted: Arc::default(),
            frames_rejected: Arc::default(),
            forensics_history: Arc::new(tokio::sync::RwLock::new(
                std::collections::VecDeque::with_capacity(crate::quality::FORENSIC_HISTORY_LEN),
            )),
        }
    }
}

/// Readings of the night taken while a run images, recorded with each frame
/// so a rejection can be classified against them.
#[derive(Clone, Default)]
pub struct LiveConditions {
    /// mag/arcsec² (bigger is darker), pushed by the app's sky-brightness
    /// tracker; also what adaptive exposure adapts to.
    pub sky_brightness_mag: Arc<tokio::sync::RwLock<Option<f64>>>,
    pub cloud_motion: Arc<tokio::sync::RwLock<crate::node::context::CloudMotionSnapshot>>,
    /// km/h.
    pub wind_kph: Arc<tokio::sync::RwLock<Option<f64>>>,
    pub sensor_temp_c: Arc<tokio::sync::RwLock<Option<f64>>>,
}

/// What every instruction of one run shares: the rig and its device layer,
/// the run's trigger state and channels, the identity its frames carry, and
/// its grading state. Cloning shares the run's state, it does not copy it.
#[derive(Clone)]
pub struct RunShared {
    pub device_ops: SharedDeviceOps,
    pub rig: RunRig,
    pub trigger_state: Option<Arc<tokio::sync::RwLock<crate::triggers::TriggerState>>>,
    /// The run's event feed (UI, logging). Sends ignore "no subscriber".
    pub event_tx: Option<tokio::sync::broadcast::Sender<crate::executor::ExecutorEvent>>,
    /// Where an instruction asks the run to recover from a failure.
    pub recovery_request_tx: Option<mpsc::Sender<crate::recovery::RecoveryCause>>,
    /// The run's decision log. `None` records nothing.
    pub decision_tx: Option<crate::decision::DecisionSender>,
    /// `sequence_runs.id` of the run, stamped on every decision.
    pub active_sequence_run_id: Arc<parking_lot::RwLock<Option<i64>>>,
    pub identity: FrameIdentity,
    pub grading: GradingState,
    pub conditions: LiveConditions,
    /// The last plate solve of the current target, stamped into the headers
    /// of the frames after it.
    pub last_plate_solve: Arc<tokio::sync::RwLock<Option<crate::device_ops::PlateSolveResult>>>,
    /// The defect map each saved frame is corrected with; `None` corrects
    /// nothing. Read per frame, so a toggle mid-burst takes effect.
    pub defect_map_apply: Arc<tokio::sync::RwLock<Option<crate::executor::DefectMapApplyState>>>,
    /// Holds a barrier while a secondary camera piggybacks: every dither
    /// waits for it to finish its exposure (see
    /// [`crate::dual_rig::DitherBarrier`]). Read at each dither, so a
    /// secondary rig armed mid-run is waited for from the next one.
    pub dither_barrier: crate::dual_rig::DitherBarrierSlot,
    /// Where a LiveStacking step arms the run's broadcast.
    pub broadcast: crate::broadcast::BroadcastSlot,
    /// How often a failed camera exposure or filter-wheel move is retried.
    pub device_retry: super::DeviceRetryHandle,
    /// What a frame from a camera that delivers its own file is saved as.
    pub camera_file_saving: crate::CameraFileSaving,
    /// The run's operator settings. The filter offsets, the frame identity,
    /// the grading defaults and the camera-file choice above are taken from
    /// it as each step starts ([`Self::take_settings`]); `None` for work
    /// outside a run, whose values are set where its context is built.
    pub settings: Option<crate::executor::RunConfigStore>,
    /// The run's observing site, read into [`RunRig::latitude`] and
    /// [`RunRig::longitude`] as each step starts; `None` for work outside a
    /// run, whose site is the device layer's when its context is built.
    pub site: Option<crate::executor::RunSite>,
    /// The run's clock, taken from its site as each step starts.
    pub clock: crate::scheduling::RunClock,
    /// Which operations may start now: the executor's record in a run and
    /// in a one-shot operation, so the two never overlap.
    pub admissions: crate::admission::AdmissionRecord,
}

impl RunShared {
    /// Take the operator's settings as they stand now, in one read. Done as
    /// each step of a run starts (a node of the plan, a trigger's action, a
    /// recovery's recenter), so a change made during the run reaches its next
    /// step and a step in progress keeps the values it started with.
    pub fn take_settings(&mut self) {
        if let Some(site) = &self.site {
            (self.rig.latitude, self.rig.longitude) = site.read().unzip();
            self.clock = site.clock();
        }
        let Some(store) = &self.settings else {
            return;
        };
        let config = store.read();
        self.rig.filter_focus_offsets = config.filter_focus_offsets.clone();
        self.rig.filter_focus_reference = config.filter_focus_reference.clone();
        let profile = &config.observer_profile;
        self.identity.observer_name = profile.observer_name.clone();
        self.identity.site_elevation_m = profile.site_elevation_m;
        self.identity.camera_make = profile.camera_make.clone();
        self.identity.camera_model = profile.camera_model.clone();
        self.identity.telescope_name = profile.telescope_name.clone();
        self.identity.telescope_focal_length_mm = profile.telescope_focal_length_mm;
        self.identity.telescope_aperture_mm = profile.telescope_aperture_mm;
        self.grading.default_quality_check = config.default_quality_check.clone();
        self.grading.reject_folder_path = config.reject_folder_path.clone();
        self.camera_file_saving = config.camera_file_saving;
    }

    /// The grading defaults, reject folder and camera-file choice a frame
    /// starting now is taken with. A long step's frames are its units, so a
    /// change the operator saves during a burst or a Smart Exposure reaches
    /// its next frame (owner, 2026-11-12). Outside a run these are the
    /// step's own values.
    pub fn frame_settings(&self) -> FrameSettings {
        match &self.settings {
            Some(store) => {
                let config = store.read();
                FrameSettings {
                    default_quality_check: config.default_quality_check.clone(),
                    reject_folder_path: config.reject_folder_path.clone(),
                    camera_file_saving: config.camera_file_saving,
                }
            }
            None => FrameSettings {
                default_quality_check: self.grading.default_quality_check.clone(),
                reject_folder_path: self.grading.reject_folder_path.clone(),
                camera_file_saving: self.camera_file_saving,
            },
        }
    }

    /// How close to the target counts as centered, in arcseconds, as the
    /// operator's settings hold it now: every centering of a run reads it
    /// when it starts. Outside a run (no settings), the default.
    pub fn centering_tolerance_arcsec(&self) -> f64 {
        self.settings.as_ref().map_or(
            crate::executor::DEFAULT_CENTERING_TOLERANCE_ARCSEC,
            |store| store.read().centering_tolerance_arcsec,
        )
    }

    /// How many times the tolerance a centering whose solves stop closing in
    /// accepts (see [`crate::executor::RunConfig::centering_close_enough_multiple`]).
    pub fn centering_close_enough_multiple(&self) -> f64 {
        self.settings.as_ref().map_or(
            crate::executor::DEFAULT_CENTERING_CLOSE_ENOUGH_MULTIPLE,
            |store| store.read().centering_close_enough_multiple,
        )
    }

    /// How the run centers its target again by itself (mount fault, weather
    /// hold, drift, after a flip). Outside a run every correction syncs.
    pub fn recenter_config(&self) -> crate::CenterConfig {
        crate::CenterConfig::run_recenter(
            self.settings
                .as_ref()
                .is_none_or(crate::executor::RunConfigStore::recenter_syncs_mount),
        )
    }

    /// The observing site as it stands now: the host's store for a run (see
    /// [`crate::executor::RunSite`]), otherwise the site this context was
    /// built with.
    pub fn observer_site(&self) -> Option<(f64, f64)> {
        match &self.site {
            Some(site) => site.read(),
            None => self.rig.latitude.zip(self.rig.longitude),
        }
    }

    /// This run's shared state for a step starting now; see
    /// [`Self::take_settings`].
    pub fn for_step(&self) -> Self {
        let mut shared = self.clone();
        shared.take_settings();
        shared
    }

    /// The shared state of work that runs outside a sequence run (an
    /// Imaging-tab capture, polar alignment, a test): no trigger state, no
    /// channels, one attempt per device call, nothing graded yet. The site is
    /// the device layer's; a run reads it again at each step.
    pub fn new(device_ops: SharedDeviceOps) -> Self {
        let site = device_ops.get_observer_location();
        Self {
            device_ops,
            rig: RunRig {
                latitude: site.map(|(latitude, _)| latitude),
                longitude: site.map(|(_, longitude)| longitude),
                ..RunRig::default()
            },
            trigger_state: None,
            event_tx: None,
            recovery_request_tx: None,
            decision_tx: None,
            active_sequence_run_id: Arc::default(),
            identity: FrameIdentity::default(),
            grading: GradingState::default(),
            conditions: LiveConditions::default(),
            last_plate_solve: Arc::default(),
            defect_map_apply: Arc::default(),
            dither_barrier: crate::dual_rig::DitherBarrierSlot::default(),
            broadcast: crate::broadcast::BroadcastSlot::default(),
            device_retry: super::DeviceRetryHandle::single_attempt(),
            camera_file_saving: crate::CameraFileSaving::default(),
            settings: None,
            site: None,
            clock: crate::scheduling::RunClock::default(),
            admissions: crate::admission::AdmissionRecord::default(),
        }
    }

    /// Record a decision in the run's log, stamped with the run's id.
    pub fn emit_decision(&self, mut event: crate::decision::DecisionEvent) {
        let Some(tx) = self.decision_tx.as_ref() else {
            return;
        };
        if event.sequence_run_id.is_none() {
            event.sequence_run_id = *self.active_sequence_run_id.read();
        }
        let _ = tx.send(event);
    }
}

/// One instruction's view of the run: the run's shared state plus what this
/// call is about (its node, the run's cursor and cancellation). Its cursor's
/// fields read as its own.
pub struct InstructionContext {
    pub run: RunShared,
    /// The sequence node this instruction runs for. The app files each frame
    /// event under this node (target, exposure length) and drops a frame
    /// with an empty id, so empty is right only for work that is not a
    /// sequence node (wizards, Imaging-tab captures, trigger actions).
    pub node_id: String,
    pub cursor: RunCursor,
    pub cancellation_token: Arc<AtomicBool>,
}

impl std::ops::Deref for InstructionContext {
    type Target = RunCursor;

    fn deref(&self) -> &RunCursor {
        &self.cursor
    }
}

impl std::ops::DerefMut for InstructionContext {
    fn deref_mut(&mut self) -> &mut RunCursor {
        &mut self.cursor
    }
}

impl InstructionContext {
    /// An instruction against `run` with no node, target or filter.
    pub fn new(run: RunShared, cancellation_token: Arc<AtomicBool>) -> Self {
        Self {
            run,
            node_id: String::new(),
            cursor: RunCursor::default(),
            cancellation_token,
        }
    }

    /// How close to the cooler's set-point the sensor must be for a frame
    /// matched to lights by temperature: the operator's dark-library
    /// tolerance, else the set-point's read jitter.
    pub fn calibration_temperature_tolerance_c(&self) -> f64 {
        self.run
            .settings
            .as_ref()
            .and_then(|settings| settings.read().calibration_temperature_tolerance_c)
            .unwrap_or(super::SETPOINT_TOLERANCE_C)
    }

    pub fn check_canceled(&self) -> Option<InstructionResult> {
        if self.cancellation_token.load(Ordering::Relaxed) {
            Some(InstructionResult::canceled("Operation canceled"))
        } else {
            None
        }
    }

    /// The [`ExecutionContext`] a save-path template resolves against, for
    /// callers that hold only an `InstructionContext` (the Flat Wizard):
    /// this run and this call's cursor.
    ///
    /// [`ExecutionContext`]: crate::node::context::ExecutionContext
    pub(crate) fn to_template_context(&self) -> crate::node::context::ExecutionContext {
        let mut ctx = crate::node::context::ExecutionContext::new(
            self.node_id.clone(),
            self.run.device_ops.clone(),
        );
        ctx.run = self.run.clone();
        ctx.cursor = self.cursor.clone();
        ctx
    }

    pub fn camera_id(&self) -> Result<&str, InstructionResult> {
        self.run.rig.camera_id.as_deref().ok_or_else(|| {
            InstructionResult::failure_because("No camera connected", Setback::Disconnected)
        })
    }

    pub fn mount_id(&self) -> Result<&str, InstructionResult> {
        self.run.rig.mount_id.as_deref().ok_or_else(|| {
            InstructionResult::failure_because("No mount connected", Setback::Disconnected)
        })
    }

    pub fn focuser_id(&self) -> Result<&str, InstructionResult> {
        self.run.rig.focuser_id.as_deref().ok_or_else(|| {
            InstructionResult::failure_because("No focuser connected", Setback::Disconnected)
        })
    }

    pub fn filterwheel_id(&self) -> Result<&str, InstructionResult> {
        self.run.rig.filterwheel_id.as_deref().ok_or_else(|| {
            InstructionResult::failure_because("No filter wheel connected", Setback::Disconnected)
        })
    }

    pub fn rotator_id(&self) -> Result<&str, InstructionResult> {
        self.run.rig.rotator_id.as_deref().ok_or_else(|| {
            InstructionResult::failure_because("No rotator connected", Setback::Disconnected)
        })
    }

    /// Get dome ID or error.
    ///
    /// Unlike the other role accessors this one falls back to
    /// [`DeviceOps::active_dome_id`] when the context carries no assignment:
    /// nothing in the Dart→FFI runtime-config path fills the dome slot of
    /// `SequenceExecutor::set_devices`, so the assigned dome is `None` on every
    /// real run. The device layer knows what is connected; ask it before
    /// declaring failure.
    pub async fn dome_id(&self) -> Result<String, InstructionResult> {
        run_dome_id(self.run.rig.dome_id.as_deref(), &self.run.device_ops)
            .await
            .ok_or_else(|| {
                InstructionResult::failure_because("No dome connected", Setback::Disconnected)
            })
    }

    /// Get cover calibrator ID or error. Falls back to
    /// [`DeviceOps::active_cover_calibrator_id`] for the same reason as
    /// [`Self::dome_id`].
    pub async fn cover_calibrator_id(&self) -> Result<String, InstructionResult> {
        if let Some(id) = self.run.rig.cover_calibrator_id.as_deref() {
            return Ok(id.to_string());
        }
        match self.run.device_ops.active_cover_calibrator_id().await {
            Some(id) => {
                tracing::debug!(
                    "No cover calibrator in the sequence context; using connected panel '{id}'"
                );
                Ok(id)
            }
            None => Err(InstructionResult::failure_because(
                "No cover calibrator (flat panel) connected",
                Setback::Disconnected,
            )),
        }
    }

    /// See [`crate::triggers::stops_on_quality_problems`].
    pub async fn stops_on_quality_problems(&self) -> bool {
        crate::triggers::stops_on_quality_problems(self.run.trigger_state.as_ref()).await
    }

    /// Whether the run is imaging unguided because the guide-star recovery ran
    /// out. See [`crate::triggers::GuidingState::is_unguided`].
    pub async fn imaging_unguided(&self) -> bool {
        match &self.run.trigger_state {
            Some(state) => state.read().await.guiding.is_unguided(),
            None => false,
        }
    }

    /// The bar a planned restart of guiding settles at in this run (see
    /// [`crate::GuiderSettle::restart_bar`]), or `fallback` outside a run.
    pub async fn restart_settle_or(&self, fallback: crate::GuiderSettle) -> crate::GuiderSettle {
        match &self.run.trigger_state {
            Some(state) => state.read().await.restart_settle(),
            None => fallback,
        }
    }

    /// Why the run itself holds the guider stopped right now, if it does: a
    /// tracking-limit or pre-meridian hold, a mount move in progress, or a
    /// move whose stopped guiding has not been started again yet.
    pub async fn run_holds_guider_stopped(&self) -> Option<&'static str> {
        let state = self.run.trigger_state.as_ref()?.read().await;
        if let Some(hold) = state.run.hold() {
            return Some(match hold {
                crate::triggers::RunHold::TrackingLimit => {
                    "the run is holding at the mount's tracking limit until the flip"
                }
                crate::triggers::RunHold::PreMeridian => {
                    "the run is holding at the meridian until the flip"
                }
                crate::triggers::RunHold::RecoveryTracking => "a recovery has stopped tracking",
            });
        }
        if state.guiding.in_motion() {
            return Some("the mount is moving");
        }
        if state.latches.autofocus_under_way {
            return Some("guiding is paused for autofocus");
        }
        if state.guiding.resume_pending() {
            return Some(
                "guiding was stopped for a mount move and starts again before the next frame",
            );
        }
        None
    }

    /// Tell the operator about a quality problem the run carries on through:
    /// the decision row the app's "Problem noticed — the run continues"
    /// notification is raised from, and a Warning in the run's feed. A Warning,
    /// not an Error: every sequencer Error is reported as a failed sequence.
    /// Tell the operator a run imaging unguided is guided again: told once
    /// from its decision row, and never as a problem or a warning.
    pub fn notify_guiding_resumed(&self) {
        let message = "Guiding is running again; dithers and guiding checks resume.";
        tracing::info!("[GUIDING] {message}");
        self.run.emit_decision(
            crate::decision::DecisionEvent::new(
                crate::decision::DecisionCategory::SystemEvent,
                "Guiding resumed",
                serde_json::json!({
                    "source": "Resume guiding",
                    "message": message,
                    "node_id": self.node_id,
                }),
            )
            .with_notice(crate::decision::RunNotice::GuidingResumed),
        );
    }

    pub fn notify_quality_problem_continuing(&self, source: &str, problem: &str) {
        let continuation = crate::executor::quality_problem_continuation(
            source,
            problem,
            serde_json::json!({ "node_id": self.node_id }),
        );
        tracing::warn!("{}", continuation.operator_message);
        let (decision, line) = continuation.split();
        self.run.emit_decision(decision);
        if let Some(event_tx) = &self.run.event_tx {
            let _ = event_tx.send(line.into_event());
        }
    }
}

/// Holds the imaging-train claim (main camera + filter wheel) for one
/// instruction-side operation.
///
/// Every operation that drives the camera or the filter wheel — a burst's
/// filter change, each frame, a ChangeFilter node, an autofocus's own filter
/// move — takes this before touching either device, so the sequence's node tree
/// and the trigger monitor's recovery actions cannot interleave on them. The
/// trigger side takes the same claim through `TriggerCameraClaim`.
///
/// Release is explicit rather than `Drop`-based because releasing needs the
/// async lock; every call site is written so the operation has one exit that
/// reaches [`Self::release`]. A guard that is dropped without releasing is not
/// a wedged run — the claim lapses on its own expiry — but it does cost the
/// waiter that long, so the single-exit shape is the contract.
///
/// A context with no `trigger_state` (bridge one-shots, wizards, tests) has no
/// run to arbitrate with, so the guard is unheld and every method is a no-op.
#[must_use = "an imaging-train claim must be released, or waiters wait out its expiry"]
pub(crate) struct ImagingTrainClaimGuard {
    token: Option<u64>,
}

impl ImagingTrainClaimGuard {
    /// Take the imaging train, waiting for whoever holds it.
    ///
    /// The wait is bounded by the current holder's claim expiry, which is
    /// derived from the operation actually in flight rather than from a fixed
    /// number — see `IMAGING_TRAIN_CLAIM_OVERRUN_GRACE_SECS`. Returns the
    /// instruction's cancellation result if the run is canceled while waiting,
    /// so an operator Stop is never made to sit behind a 180 s frame.
    pub(crate) async fn acquire(
        ctx: &InstructionContext,
        holder: &'static str,
        expected_secs: f64,
    ) -> Result<Self, InstructionResult> {
        let Some(trigger_state) = &ctx.run.trigger_state else {
            return Ok(Self { token: None });
        };
        let mut announced = false;
        loop {
            if let Some(result) = ctx.check_canceled() {
                return Err(result);
            }
            let (token, hold) = {
                let mut state = trigger_state.write().await;
                match state
                    .imaging_train
                    .try_claim_after_triggers(holder, expected_secs)
                {
                    Some(token) => (Some(token), None),
                    None => (None, state.imaging_train.hold()),
                }
            };
            if let Some(token) = token {
                if announced {
                    tracing::info!("Imaging train free; {} proceeding", holder);
                }
                return Ok(Self { token: Some(token) });
            }
            if let Some(hold) = hold {
                if !announced {
                    announced = true;
                    tracing::info!(
                        "Holding {} for ~{:.0}s: {} is using the camera and filter wheel ({})",
                        holder,
                        hold.expected_remaining_secs,
                        hold.holder,
                        hold.bound()
                    );
                }
            }
            tokio::time::sleep(Duration::from_millis(200)).await;
        }
    }

    /// Hand the imaging train back. Consumes the guard so it cannot be released
    /// twice; the release is identity-checked on the token as well, so a stale
    /// release can never free a claim that has since been taken by someone
    /// else — which would destroy exactly the frame the claim protects.
    pub(crate) async fn release(self, ctx: &InstructionContext) {
        let (Some(token), Some(trigger_state)) = (self.token, &ctx.run.trigger_state) else {
            return;
        };
        trigger_state.write().await.imaging_train.release(token);
    }
}

#[cfg(test)]
mod settings_tests {
    use super::*;

    /// A step's snapshot keeps the grading, reject folder, frame identity
    /// and camera-file choice it started with and the next step takes what
    /// the operator saved meanwhile. (A burst's frames read the grading and
    /// camera-file choice per frame through [`RunShared::frame_settings`].)
    #[tokio::test]
    async fn a_step_in_progress_keeps_the_settings_it_started_with() {
        let executor = crate::executor::SequenceExecutor::new();
        let mut shared = RunShared::new(Arc::new(crate::device_ops::NullDeviceOps));
        shared.settings = Some(executor.run_config_store());
        let exposing = InstructionContext::new(shared.for_step(), Arc::new(AtomicBool::new(false)));

        executor
            .handle()
            .update_run_config(|config| {
                config.reject_folder_path = Some("/rejects".to_string());
                config.observer_profile.observer_name = Some("Grace".to_string());
                config.camera_file_saving = crate::CameraFileSaving::Both;
            })
            .await
            .expect("the settings apply");

        assert_eq!(exposing.run.grading.reject_folder_path, None);
        assert_eq!(exposing.run.identity.observer_name, None);
        assert_eq!(
            exposing.run.camera_file_saving,
            crate::CameraFileSaving::Converted
        );

        let next = shared.for_step();
        assert_eq!(next.grading.reject_folder_path.as_deref(), Some("/rejects"));
        assert_eq!(next.identity.observer_name.as_deref(), Some("Grace"));
        assert_eq!(next.camera_file_saving, crate::CameraFileSaving::Both);
    }

    /// Work outside a run keeps the values its context was built with.
    #[test]
    fn without_run_settings_a_step_keeps_its_own_values() {
        let mut shared = RunShared::new(Arc::new(crate::device_ops::NullDeviceOps));
        shared.rig.latitude = Some(12.0);
        assert_eq!(shared.for_step().rig.latitude, Some(12.0));
    }
}
