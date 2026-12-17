//! The guider the rig guides with: PHD2 (an outside program reached over its
//! event socket) or the built-in multi-star guider. Both answer the same
//! operations here, and which one answers is the profile's choice
//! ([`Guider::active`]). The sequencer, the simulator and the FFI all go
//! through this one door; what only PHD2 has (its algorithm settings, its
//! calibration store) stays in [`phd2`].

pub(crate) mod phd2;
pub(crate) mod stop_reason;

use crate::device::DeviceKind;
use crate::device_manager::get_device_manager;
use crate::error::SkotiqError;
use crate::state::get_state;
use skotiq_sequencer::{GuideRmsPx, GuiderStart};

/// What the guider is doing and how well it guides.
#[derive(Debug, Clone)]
pub struct GuiderStatus {
    /// The guider that answered (`phd2_guider` or the built-in guider's id).
    pub device_id: String,
    pub connected: bool,
    /// What the guider is doing. The app spells it as a word for the
    /// headless API: `test_fixtures/guider_state/words.json`.
    pub state: GuiderActivity,
    /// Root mean square distance of the guide star from its lock position,
    /// in guide-camera pixels: PHD2's over the guiding session's last 100
    /// steps, the built-in guider's over its recent window. The RMS PHD2
    /// itself shows is [`Guider::shown_rms`].
    pub rms_ra: f64,
    pub rms_dec: f64,
    pub rms_total: f64,
    pub snr: f64,
    pub star_mass: f64,
    /// How far the guide star sits from its lock position, smoothed, in
    /// pixels: PHD2's latest AvgDist, or the built-in guider's mean of its
    /// recent frame offsets. 0 before the first guide frame.
    pub avg_distance: f64,
    /// Guide camera pixel scale in arcseconds per pixel. `None` when the
    /// guider has no scale to give (PHD2 without focal length and pixel size
    /// in its profile, or a failed read). Never a placeholder 0.
    pub pixel_scale: Option<f64>,
    /// Why the guider is stopped or held, as the wire name of a
    /// `GuidingStopReason` (`GuidingStopReason::as_wire`). `None` while
    /// guiding runs or when nothing recorded a reason.
    pub stop_reason: Option<String>,
    /// The reference stars the built-in multi-star guider tracks. PHD2
    /// guides on one star and reports none here.
    pub tracked_stars: Vec<TrackedGuideStar>,
}

/// One reference star the built-in multi-star guider tracks.
#[derive(Debug, Clone)]
pub struct TrackedGuideStar {
    /// Index within the tracked list, the star's identity in the UI.
    pub id: u32,
    /// Centroid in guide-camera pixels.
    pub x: f64,
    pub y: f64,
    pub flux: f64,
    pub snr: f64,
    /// The star the corrections key off.
    pub is_lock: bool,
    /// Distance in pixels from where the star was expected on the last
    /// matched frame; `None` before it was matched once.
    pub residual: Option<f64>,
    /// Weight the star carries in the guide offset (from flux and SNR).
    pub weight: f64,
}

/// A crop of the guide frame around the guide star.
#[derive(Debug, Clone)]
pub struct GuideStarImage {
    pub frame: u32,
    pub width: u32,
    pub height: u32,
    /// Star centroid inside the crop.
    pub star_x: f64,
    pub star_y: f64,
    /// 16-bit grayscale pixels, little endian.
    pub pixels: Vec<u8>,
}

/// The guider's calibration of the mount.
#[derive(Debug, Clone)]
pub struct GuiderCalibration {
    pub is_calibrated: bool,
    /// Axis angles in degrees.
    pub ra_angle: Option<f64>,
    pub dec_angle: Option<f64>,
    /// Guide rates in pixels per second.
    pub ra_rate: Option<f64>,
    pub dec_rate: Option<f64>,
}

/// Why a start of guiding is refused on a parked mount.
pub(crate) const PARKED_MOUNT_REFUSAL: &str =
    "The mount is parked. Unpark it and start tracking before guiding: guiding \
     calibrates and corrects by moving the mount.";

/// Why a start of guiding is refused on a mount that is not tracking.
pub(crate) const UNTRACKED_MOUNT_REFUSAL: &str =
    "The mount is not tracking. Start tracking before guiding: guiding corrects \
     a tracking mount, and on one that does not track it only chases the \
     drifting stars.";

/// A guider calibrates and guides by moving a tracking mount: a parked mount
/// neither tracks nor should move, and on a mount that does not track the
/// guider chases the drifting stars. Only a connected mount that reports
/// parked or not tracking refuses the start: with no mount, or one whose
/// state cannot be read, the start is left to the guider.
async fn refuse_unless_the_mount_tracks() -> Result<(), SkotiqError> {
    let manager = get_device_manager();
    let connected: Vec<String> = manager
        .get_connected_device_infos()
        .await
        .into_iter()
        .filter(|device| device.device_type == DeviceKind::Mount)
        .map(|device| device.id)
        .collect();
    let profile_mount = get_state().get_profile_device_id(DeviceKind::Mount).await;
    let Some(mount) = profile_mount
        .filter(|id| connected.contains(id))
        .or_else(|| connected.into_iter().next())
    else {
        return Ok(());
    };
    match manager.mount_get_status(&mount).await {
        Ok(status) if status.parked => {
            tracing::warn!("[GUIDING] Start refused: mount {mount} is parked");
            Err(SkotiqError::invalid_state(PARKED_MOUNT_REFUSAL.to_string()))
        }
        Ok(status) if !status.tracking => {
            tracing::warn!("[GUIDING] Start refused: mount {mount} is not tracking");
            Err(SkotiqError::invalid_state(
                UNTRACKED_MOUNT_REFUSAL.to_string(),
            ))
        }
        _ => Ok(()),
    }
}

/// One of the guiders this build can guide with.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Guider {
    Phd2,
    Builtin,
}

impl Guider {
    /// The guider a device id names. PHD2 has several spellings in saved
    /// profiles ([`phd2::is_device_id`]); the built-in guider has one id.
    pub(crate) fn for_device(device_id: &str) -> Result<Self, SkotiqError> {
        if phd2::is_device_id(device_id) {
            return Ok(Self::Phd2);
        }
        if device_id == crate::builtin_guider::control::device_id() {
            return Ok(Self::Builtin);
        }
        Err(SkotiqError::operation_failed(format!(
            "Unsupported guider device: {}",
            device_id
        )))
    }

    pub(crate) fn device_id(self) -> &'static str {
        match self {
            Self::Phd2 => phd2::DEVICE_ID,
            Self::Builtin => crate::builtin_guider::control::device_id(),
        }
    }

    fn name(self) -> &'static str {
        match self {
            Self::Phd2 => "PHD2",
            Self::Builtin => "built-in",
        }
    }

    /// How a failed release of this guider is named.
    pub(crate) fn label(self) -> &'static str {
        match self {
            Self::Phd2 => "PHD2",
            Self::Builtin => "Built-in guider",
        }
    }

    /// Release the guider: PHD2's socket is closed, the built-in guider
    /// stops and forgets its session.
    pub(crate) async fn disconnect(self) -> Result<(), SkotiqError> {
        match self {
            Self::Phd2 => phd2::disconnect().await,
            Self::Builtin => crate::builtin_guider::control::disconnect().await,
        }
    }

    /// Whether the guider's session is up, for its heartbeat.
    pub(crate) async fn is_connected(self) -> bool {
        match self {
            Self::Phd2 => phd2::is_connected().await,
            Self::Builtin => crate::builtin_guider::control::is_connected().await,
        }
    }

    /// The guider the rig guides with: the profile's guider when it is
    /// connected, otherwise the guider that is connected, otherwise the
    /// profile's guider (whose operations then say it is not connected).
    /// `None` when the profile names no guider and none is connected.
    pub(crate) async fn active() -> Result<Option<Self>, SkotiqError> {
        let connected: Vec<String> = get_device_manager()
            .get_connected_device_infos()
            .await
            .into_iter()
            .filter(|device| device.device_type == DeviceKind::Guider)
            .map(|device| device.id)
            .collect();
        let profile_guider = get_state().get_profile_device_id(DeviceKind::Guider).await;
        Self::choose(profile_guider.as_deref(), &connected)
    }

    fn choose(
        profile_guider: Option<&str>,
        connected: &[String],
    ) -> Result<Option<Self>, SkotiqError> {
        let profile_guider = profile_guider.map(Self::for_device).transpose()?;
        let is_connected = |guider: &Self| connected.iter().any(|id| id == guider.device_id());
        if profile_guider.as_ref().is_some_and(is_connected) {
            return Ok(profile_guider);
        }
        Ok([Self::Builtin, Self::Phd2]
            .into_iter()
            .find(is_connected)
            .or(profile_guider))
    }

    /// Start guiding and wait for it to settle. A settle that runs out while
    /// the guider still holds the star leaves it guiding and says so; the
    /// caller judges it.
    pub(crate) async fn start(
        self,
        settle_pixels: f64,
        settle_time: f64,
        settle_timeout: f64,
    ) -> Result<GuiderStart, SkotiqError> {
        refuse_unless_the_mount_tracks().await?;
        match self {
            Self::Phd2 => phd2::start_guiding(settle_pixels, settle_time, settle_timeout).await,
            Self::Builtin => {
                let started = crate::builtin_guider::control::start_guiding(
                    settle_pixels,
                    settle_time,
                    settle_timeout,
                )
                .await?;
                stop_reason::set(None);
                Ok(started)
            }
        }
    }

    /// Stop guiding and return once the guider sends no more corrections, so
    /// the mount can be moved. The run states its reason first
    /// ([`stop_reason::set`]).
    pub(crate) async fn stop(self) -> Result<(), SkotiqError> {
        match self {
            Self::Phd2 => phd2::stop_guiding().await,
            Self::Builtin => crate::builtin_guider::control::stop().await,
        }
    }

    /// [`Self::stop`] from the guider controls: an operator's stop unless the
    /// run already gave a reason. The reason is recorded before the guider
    /// stops, so the run never sees the stop without it, and withdrawn when
    /// the stop fails.
    pub(crate) async fn stop_by_operator(self) -> Result<(), SkotiqError> {
        let noted = stop_reason::note_operator_stop();
        let stopped = self.stop().await;
        if stopped.is_err() && noted {
            stop_reason::set(None);
        }
        stopped
    }

    /// Move the guide star by up to `amount` guide-camera pixels and wait for
    /// the guider to settle. A settle that fails is an error, so a run never
    /// exposes while the guider is still moving.
    pub(crate) async fn dither(
        self,
        amount: f64,
        ra_only: bool,
        settle_pixels: f64,
        settle_time: f64,
        settle_timeout: f64,
    ) -> Result<(), SkotiqError> {
        match self {
            Self::Phd2 => {
                phd2::dither(amount, ra_only, settle_pixels, settle_time, settle_timeout).await
            }
            Self::Builtin => {
                crate::builtin_guider::dither::dither(
                    amount,
                    ra_only,
                    settle_pixels,
                    settle_time,
                    settle_timeout,
                )
                .await
            }
        }
    }

    /// Take guide frames without guiding.
    pub(crate) async fn loop_exposures(self) -> Result<(), SkotiqError> {
        match self {
            Self::Phd2 => phd2::loop_exposures().await,
            Self::Builtin => crate::builtin_guider::control::loop_exposures().await,
        }
    }

    /// Hold guide corrections while the guider keeps its star, or resume them.
    pub(crate) async fn set_paused(self, paused: bool) -> Result<(), SkotiqError> {
        match self {
            Self::Phd2 => phd2::set_paused(paused).await,
            Self::Builtin => crate::builtin_guider::control::set_paused(paused).await,
        }
    }

    /// Pick a guide star in the current frame, in frame pixels.
    pub(crate) async fn find_star(self) -> Result<(f64, f64), SkotiqError> {
        tracing::info!(
            "Auto Select: asking the {} guider to pick a guide star",
            self.name()
        );
        let result = match self {
            Self::Phd2 => phd2::find_star().await,
            Self::Builtin => crate::builtin_guider::control::find_star().await,
        };
        match &result {
            Ok((x, y)) => tracing::info!("Auto Select: locked guide star at ({x:.1}, {y:.1}) px"),
            Err(e) => tracing::warn!("Auto Select: no guide star selected ({e})"),
        }
        result
    }

    /// Drop the star the guider had and pick one from a frame taken after
    /// this call, before the run (re)starts guiding: after a slew the old
    /// lock position is empty sky. With a `floor`, a star that measures below
    /// it is refused and the search goes on. The built-in guider selects its
    /// star inside every start, so it has nothing to do here.
    pub(crate) async fn select_fresh_star(
        self,
        floor: Option<skotiq_sequencer::GuideStarFloor>,
    ) -> Result<(), SkotiqError> {
        match self {
            Self::Phd2 => phd2::select_fresh_star(floor).await.map(|_| ()),
            Self::Builtin => Ok(()),
        }
    }

    /// Lock on the star nearest (`x`, `y`); PHD2 takes the position as given
    /// when `exact`.
    pub(crate) async fn set_lock_position(
        self,
        x: f64,
        y: f64,
        exact: bool,
    ) -> Result<(), SkotiqError> {
        match self {
            Self::Phd2 => phd2::set_lock_position(x, y, exact).await,
            Self::Builtin => crate::builtin_guider::control::set_lock_position(x, y).await,
        }
    }

    pub(crate) async fn lock_position(self) -> Result<(f64, f64), SkotiqError> {
        match self {
            Self::Phd2 => phd2::lock_position().await,
            Self::Builtin => crate::builtin_guider::control::get_lock_position().await,
        }
    }

    pub(crate) async fn deselect_star(self) -> Result<(), SkotiqError> {
        match self {
            Self::Phd2 => phd2::deselect_star().await,
            Self::Builtin => crate::builtin_guider::control::deselect_star().await,
        }
    }

    pub(crate) async fn star_image(self, size: u32) -> Result<GuideStarImage, SkotiqError> {
        match self {
            Self::Phd2 => phd2::star_image(size).await,
            Self::Builtin => crate::builtin_guider::control::get_star_image(size).await,
        }
    }

    pub(crate) async fn status(self) -> Result<GuiderStatus, SkotiqError> {
        let mut status = match self {
            Self::Phd2 => phd2::status().await?,
            Self::Builtin => crate::builtin_guider::control::get_status().await,
        };
        status.stop_reason = stop_reason::reported(&status.state);
        Ok(status)
    }

    /// The guide steps from `from_unix_ms` to `to_unix_ms`, oldest first.
    pub(crate) async fn trace_between(
        self,
        from_unix_ms: i64,
        to_unix_ms: i64,
    ) -> Vec<skotiq_phd2::GuideTraceStep> {
        match self {
            Self::Phd2 => phd2::guide_trace_between(from_unix_ms, to_unix_ms).await,
            Self::Builtin => crate::builtin_guider::state::state()
                .read()
                .await
                .guide_trace
                .between(from_unix_ms, to_unix_ms),
        }
    }

    /// The guide RMS as the guider shows it, in pixels, for frame records:
    /// PHD2's graph RMS, or the built-in guider's offsets by PHD2's graph
    /// rule. `None` before the first counted step.
    pub(crate) async fn shown_rms(self) -> Option<GuideRmsPx> {
        let shown = match self {
            Self::Phd2 => {
                let graph = phd2::graph_rms().await?;
                GuideRmsPx {
                    ra: graph.ra_px,
                    dec: graph.dec_px,
                    total: graph.total_px,
                }
            }
            Self::Builtin => {
                let graph = crate::builtin_guider::state::state()
                    .read()
                    .await
                    .graph_rms
                    .rms();
                GuideRmsPx {
                    ra: graph.ra_px,
                    dec: graph.dec_px,
                    total: graph.total_px,
                }
            }
        };
        (shown.total.is_finite() && shown.total > 0.0).then_some(shown)
    }

    /// What the guider's recent steps show; `None` from the built-in guider,
    /// which keeps no step trends, and from PHD2 before its first event.
    pub(crate) fn guide_trends(
        self,
    ) -> Option<skotiq_sequencer::guide_insights::GuideTrendsSnapshot> {
        match self {
            Self::Phd2 => phd2::guide_trends(),
            Self::Builtin => None,
        }
    }

    pub(crate) async fn calibration(self) -> Result<GuiderCalibration, SkotiqError> {
        match self {
            Self::Phd2 => phd2::calibration().await,
            Self::Builtin => Ok(crate::builtin_guider::control::get_calibration_data().await),
        }
    }
}

/// What a guider is doing, as both guiders state it. An idle PHD2 says
/// `Connected` and an idle built-in guider `Stopped`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum GuiderActivity {
    Disconnected,
    Connected,
    Stopped,
    Calibrating,
    Guiding,
    Looping,
    /// Looping without frames: the built-in guider's camera stopped giving
    /// them, and looping keeps trying until they are back.
    LoopingCameraLost,
    Paused,
    Settling,
    LostLock,
    /// A state PHD2 names that this build does not know, as PHD2 spells it.
    Unknown(String),
}

impl GuiderActivity {
    /// Whether a guider in this state may move the mount: anything but idle,
    /// looping (with or without its camera) or paused. PHD2 in LostLock keeps searching and guides again
    /// the moment it finds the star; settling and calibrating move the mount;
    /// a state this build does not know is treated as moving it.
    pub(crate) fn may_move_mount(&self) -> bool {
        !matches!(
            self,
            Self::Disconnected
                | Self::Connected
                | Self::Stopped
                | Self::Looping
                | Self::LoopingCameraLost
                | Self::Paused
        )
    }
}

#[cfg(test)]
mod tests {

    use super::*;

    /// Start guiding with the simulated mount connected, parked and tracking
    /// as given.
    async fn start_on_the_sim_mount(parked: bool, tracking: bool) -> Result<(), SkotiqError> {
        use crate::device::{DeviceInfo, DriverType};
        let _sims = crate::simulator::sim_singleton_test_lock().lock().await;
        let manager = get_device_manager();
        manager
            .register_device(
                DeviceInfo {
                    id: "sim_mount_1".to_string(),
                    name: "sim_mount_1".to_string(),
                    device_type: DeviceKind::Mount,
                    driver_type: DriverType::Simulator,
                    description: String::new(),
                    driver_version: String::new(),
                    serial_number: None,
                    unique_id: None,
                    display_name: "sim_mount_1".to_string(),
                },
                false,
            )
            .await;
        manager
            .connect_device("sim_mount_1")
            .await
            .expect("connect simulator");
        {
            let mut mount = crate::simulator::mount::get_sim_mount().write().await;
            mount.status.parked = parked;
            mount.status.tracking = tracking;
        }

        let started = Guider::Builtin.start(1.5, 2.0, 10.0).await;
        manager
            .disconnect_device("sim_mount_1")
            .await
            .expect("disconnect simulator");
        started.map(|_| ())
    }

    /// The phone check started the built-in guider on a parked simulated
    /// mount: it calibrated at the pole and guided. A parked mount refuses
    /// the start, and the guider is never asked.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_parked_mount_refuses_the_start_of_guiding() {
        match start_on_the_sim_mount(true, false).await {
            Err(SkotiqError {
                kind: crate::error::ErrorKind::InvalidState,
                message,
                ..
            }) => {
                assert_eq!(message, PARKED_MOUNT_REFUSAL)
            }
            other => panic!("a start on a parked mount was not refused: {other:?}"),
        }
    }

    /// The phone check: Start unparked the mount and left it not tracking,
    /// then the run's Start Guiding "confirmed" guiding on it. A mount that
    /// reports it is not tracking refuses the start, like a parked one.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_mount_that_is_not_tracking_refuses_the_start_of_guiding() {
        match start_on_the_sim_mount(false, false).await {
            Err(SkotiqError {
                kind: crate::error::ErrorKind::InvalidState,
                message,
                ..
            }) => {
                assert_eq!(message, UNTRACKED_MOUNT_REFUSAL)
            }
            other => panic!("a start on an untracked mount was not refused: {other:?}"),
        }
    }

    fn backend_name(device_id: &str) -> Result<&'static str, String> {
        match Guider::for_device(device_id) {
            Ok(guider) => Ok(guider.name()),
            Err(SkotiqError {
                kind: crate::error::ErrorKind::OperationFailed,
                message: msg,
                ..
            }) => Err(msg),
            Err(other) => panic!("unexpected error variant: {:?}", other),
        }
    }

    #[test]
    fn every_phd2_id_spelling_names_phd2() {
        for id in [
            "phd2_guider",
            "phd2",
            "phd2:localhost:4400",
            "phd2://host",
            "phd2:",
        ] {
            assert_eq!(backend_name(id), Ok("PHD2"), "id {id} must route to PHD2");
        }
    }

    #[test]
    fn the_builtin_guider_id_names_the_builtin_guider() {
        assert_eq!(
            backend_name(crate::builtin_guider::control::device_id()),
            Ok("built-in")
        );
    }

    #[test]
    fn any_other_id_is_an_unsupported_guider() {
        assert_eq!(
            backend_name(""),
            Err("Unsupported guider device: ".to_string())
        );
        assert_eq!(
            backend_name("phd2x-not-really-phd2"),
            Err("Unsupported guider device: phd2x-not-really-phd2".to_string())
        );
        assert_eq!(
            backend_name("ascom:ASCOM.Simulator.Camera"),
            Err("Unsupported guider device: ascom:ASCOM.Simulator.Camera".to_string())
        );
        assert_eq!(
            backend_name("PHD2_GUIDER"),
            Err("Unsupported guider device: PHD2_GUIDER".to_string())
        );
    }

    #[test]
    fn the_active_guider_is_the_profiles_when_connected_else_the_connected_one() {
        let builtin = crate::builtin_guider::control::device_id();
        let connected = |ids: &[&str]| ids.iter().map(|id| id.to_string()).collect::<Vec<_>>();

        let both = connected(&[builtin, phd2::DEVICE_ID]);
        assert_eq!(
            Guider::choose(Some("phd2:localhost:4400"), &both).unwrap(),
            Some(Guider::Phd2),
            "any PHD2 spelling in the profile names the connected PHD2"
        );
        assert_eq!(
            Guider::choose(Some(phd2::DEVICE_ID), &both).unwrap(),
            Some(Guider::Phd2),
            "the profile's guider wins when both are connected"
        );
        assert_eq!(
            Guider::choose(Some(builtin), &connected(&[phd2::DEVICE_ID])).unwrap(),
            Some(Guider::Phd2),
            "a connected guider answers when the profile's is not connected"
        );
        assert_eq!(
            Guider::choose(Some(builtin), &[]).unwrap(),
            Some(Guider::Builtin),
            "with nothing connected the profile's guider answers, as not connected"
        );
        assert_eq!(Guider::choose(None, &[]).unwrap(), None);
        assert!(
            Guider::choose(Some("alpaca:guider"), &connected(&[builtin])).is_err(),
            "a profile guider this build cannot drive is an error, not a silent fallback"
        );
    }

    const GUIDER_STATE_WORDS: &str = "guider_state/words.json";

    /// The word the app gives each state on the headless API and decodes
    /// again (the words the status carried as a string before the field was
    /// typed). An unknown state keeps PHD2's own spelling.
    fn word(state: &GuiderActivity) -> &str {
        match state {
            GuiderActivity::Disconnected => "Disconnected",
            GuiderActivity::Connected => "Connected",
            GuiderActivity::Stopped => "Stopped",
            GuiderActivity::Calibrating => "Calibrating",
            GuiderActivity::Guiding => "Guiding",
            GuiderActivity::Looping => "Looping",
            GuiderActivity::LoopingCameraLost => "LoopingCameraLost",
            GuiderActivity::Paused => "Paused",
            GuiderActivity::Settling => "Settling",
            GuiderActivity::LostLock => "LostLock",
            GuiderActivity::Unknown(raw) => raw,
        }
    }

    fn words_contract() -> serde_json::Value {
        let states = [
            GuiderActivity::Disconnected,
            GuiderActivity::Connected,
            GuiderActivity::Stopped,
            GuiderActivity::Calibrating,
            GuiderActivity::Guiding,
            GuiderActivity::Looping,
            GuiderActivity::LoopingCameraLost,
            GuiderActivity::Paused,
            GuiderActivity::Settling,
            GuiderActivity::LostLock,
            GuiderActivity::Unknown("GuidingPaused".to_string()),
        ];
        let rows: Vec<serde_json::Value> = states
            .iter()
            .map(|state| {
                let variant = format!("{state:?}");
                let variant = variant.split('(').next().expect("variant").to_string();
                serde_json::json!({
                    "variant": variant,
                    "word": word(state),
                    "mayMoveMount": state.may_move_mount(),
                })
            })
            .collect();
        serde_json::json!({ "states": rows })
    }

    /// `test_fixtures/guider_state/words.json` lists every state the FFI
    /// carries with its word; the app's word table is held to it.
    #[test]
    fn the_guider_state_fixture_matches_the_states() {
        skotiq_wire_fixtures::pin_json(
            GUIDER_STATE_WORDS,
            &words_contract(),
            "the guider states changed; regenerate the fixture and update the app's word table",
        );
    }

    #[test]
    fn a_guider_that_may_move_the_mount_is_any_but_idle_looping_or_paused() {
        for state in [
            GuiderActivity::Guiding,
            GuiderActivity::Calibrating,
            GuiderActivity::Settling,
            GuiderActivity::LostLock,
            GuiderActivity::Unknown("GuidingPaused".to_string()),
        ] {
            assert!(state.may_move_mount(), "{state:?}");
        }
        for state in [
            GuiderActivity::Disconnected,
            GuiderActivity::Connected,
            GuiderActivity::Stopped,
            GuiderActivity::Looping,
            GuiderActivity::LoopingCameraLost,
            GuiderActivity::Paused,
        ] {
            assert!(!state.may_move_mount(), "{state:?}");
        }
    }
}
