//! Shared fixtures for the `instructions` unit tests. The child modules see
//! these private helpers because they are their ancestors' items.

use super::*;

// Post-start calibration quality validation

fn _cfg() -> StartGuidingConfig {
    StartGuidingConfig::default()
}

// DOME / ROTATOR MOVE-AND-VERIFY GUARDS (cluster: dome-rotator)
//
// These prove that the dome park/open/close and rotator move
// instructions are MOVE-AND-VERIFY (they poll the device for actual
// arrival before reporting success) and that a park failing to close
// the shutter surfaces a hard error rather than reporting "parked".
// A failed roof MUST return Failure, never Success.

// `DeviceOps`, `DeviceResult`, `GuidingStatus`, `NullDeviceOps`, `ImageData`
// are already in scope via the module-level `use crate::*`
// (lib.rs re-exports `device_ops::*`).
use async_trait::async_trait;

use std::sync::atomic::{AtomicBool, AtomicI32, AtomicU32, AtomicUsize};
use std::sync::Mutex;

/// The frame a camera returns with the focuser at a given position.
type FrameAtFocus = Box<dyn Fn(i32) -> ImageData + Send + Sync>;

/// Scriptable DeviceOps for the dome/rotator verify tests. Only the
/// dome and rotator methods are interesting; everything else delegates
/// to `NullDeviceOps`. Counters let the tests assert that the
/// instruction actually polled for arrival (move-and-verify) rather
/// than fire-and-forgetting.
struct ScriptedDomeRotatorOps {
    inner: Arc<NullDeviceOps>,
    // Rotator
    /// Sequence of angles `rotator_get_angle` returns, one per poll. The
    /// last entry repeats once the script is exhausted.
    rotator_angles: Mutex<Vec<f64>>,
    rotator_get_angle_calls: AtomicU32,
    rotator_move_to_calls: AtomicU32,
    // Dome
    /// Sequence of shutter statuses `dome_get_shutter_status` returns,
    /// one per poll; the last entry repeats once exhausted.
    dome_shutter_states: Mutex<Vec<String>>,
    dome_shutter_status_calls: AtomicU32,
    dome_close_calls: AtomicU32,
    dome_park_calls: AtomicU32,
    /// When `Some`, `dome_close` fails with this message.
    dome_close_error: Option<String>,
    /// Device ids `dome_open` / `cover_calibrator_open_cover` were called
    /// with, so the role-resolution tests can prove the instruction
    /// commanded the device the ops layer resolved.
    dome_open_ids: Mutex<Vec<String>>,
    cover_open_ids: Mutex<Vec<String>>,
    /// Answers for the `active_*_id` role-resolution hooks — the ops
    /// layer's "here is the connected device" reply.
    active_dome_id: Option<String>,
    active_cover_calibrator_id: Option<String>,
    /// How many times the dome role was resolved. The dome instruction
    /// asks exactly once per execution, so this counts EXECUTIONS of the
    /// node — which is what a retry-collapse test has to pin down before
    /// its "one error entry" assertion means anything.
    active_dome_id_calls: AtomicU32,
    // Centering
    mount_slewing_states: Mutex<Vec<bool>>,
    mount_slew_state_calls: AtomicU32,
    /// How many times the mount was actually commanded to move. A gate that
    /// only changes the returned message while still driving the mount is
    /// indistinguishable from a real gate without this.
    mount_slew_calls: AtomicU32,
    /// Every slew target, in the order sent.
    mount_slew_targets: Mutex<Vec<(f64, f64)>>,
    mount_sync_calls: AtomicUsize,
    /// The (RA degrees, Dec) hint of every plate solve.
    plate_solve_hints: Mutex<Vec<(Option<f64>, Option<f64>)>>,
    camera_exposure_calls: AtomicU32,
    /// A flat panel lit at this many ADU a second: every frame reads
    /// `rate * duration` (at most 65535), and each duration is recorded.
    linear_flat_panel: Option<f64>,
    /// A flat panel lit at this many ADU a second per unit of the brightness
    /// it was last turned on at (dark until it is turned on).
    flat_panel_adu_per_brightness: Option<f64>,
    /// Every brightness `cover_calibrator_calibrator_on` was given, in order.
    calibrator_brightness: Mutex<Vec<i32>>,
    /// That panel's lamp is off and its cover closed: it reports what it
    /// was last told (ASCOM state 1 for both, 3 for on and open).
    dimmable_panel_lamp_off: AtomicBool,
    dimmable_panel_cover_closed: AtomicBool,
    camera_exposure_durations: Mutex<Vec<f64>>,
    /// The focuser position at each of those frames, with a focus model.
    camera_exposure_focus: Mutex<Vec<i32>>,
    /// For each `guider_dither`, how many exposures had been started when it
    /// was issued, so a test can tell which frames a dither followed.
    dithers_after_frame: Mutex<Vec<u32>>,
    camera_abort_calls: AtomicU32,
    hang_camera_exposure: bool,
    /// Every `(enabled, target)` the instruction handed the cooler.
    cooler_commands: Mutex<Vec<(bool, f64)>>,
    /// When `Some`, a `camera_set_cooler(_, false, _)` fails with this
    /// message — the shape the reference rig produced when its cooler
    /// could not be switched off.
    cooler_off_error: Option<String>,
    /// Raised by the first exposure only; see
    /// [`ScriptedDomeRotatorOps::pausing_after_first_exposure`].
    pause_flag_after_first_exposure: Option<Arc<AtomicBool>>,
    // Autofocus cleanup
    focuser_moves: Mutex<Vec<i32>>,
    focuser_halt_calls: AtomicU32,
    filter_position: AtomicI32,
    filter_names: Vec<String>,
    filter_moves: Mutex<Vec<i32>>,
    guiding: AtomicBool,
    /// Every `mount_set_tracking` the run commanded, in order.
    tracking_commands: Mutex<Vec<bool>>,
    guider_stop_calls: AtomicU32,
    /// `guider_stop_calls` at each `mount_park`, so a test can tell whether
    /// the guider was stopped before the mount was parked.
    guider_stops_at_park: Mutex<Vec<u32>>,
    guider_start_calls: AtomicU32,
    /// The settle bar of every start of guiding: pixels, time, timeout.
    guider_start_settles: Mutex<Vec<(f64, f64, f64)>>,
    /// Every reason the run gave for stopping the guider, in order.
    guider_stop_reasons: Mutex<Vec<Option<crate::GuidingStopReason>>>,
    /// The reason the guider has recorded, as the device layer keeps it.
    guider_stop_reason: Mutex<Option<crate::GuidingStopReason>>,
    /// When `Some`, someone else stops the guider for this reason while a
    /// dither settles, and the dither fails.
    stop_during_dither: Option<crate::GuidingStopReason>,
    /// The guider lost its star and is searching for it (PHD2's LostLock):
    /// not guiding, but it guides again the moment it finds the star.
    guider_lost_lock: AtomicBool,
    /// Camera exposures and slews commanded while the guider could move the
    /// mount.
    exposures_while_guider_active: AtomicU32,
    slews_while_guider_active: AtomicU32,
    /// Plate solves still to come that find the mount 0.01° off target in
    /// Dec, so a Center has to correct.
    off_target_solves: AtomicU32,
    /// Every solve lands this far north of where the mount points, as a
    /// mount whose slews land a few arcseconds off does.
    solve_dec_offset_arcsec: f64,
    /// For each `guider_select_fresh_star`, how many `guider_start` calls had
    /// been made when it was issued, so a test can tell it came first.
    fresh_star_selections: Mutex<Vec<u32>>,
    /// The floor each `guider_select_fresh_star_above` was given.
    fresh_star_floors: Mutex<Vec<crate::GuideStarFloor>>,
    /// When true, `guider_select_fresh_star` finds no star.
    no_guide_star: bool,
    /// When true, `guider_start` returns Ok but the guider never reports
    /// guiding — PHD2's behavior on the owner's 2026-09-14 run, and the
    /// failure the autofocus cleanup calls CRITICAL.
    guider_resume_never_guides: bool,
    /// Status polls after a `guider_start` that still report not guiding, as
    /// PHD2 does while it loops, selects a star and starts guiding.
    guider_polls_before_lock: AtomicU32,
    /// Every `guider_get_status` call.
    guider_status_reads: AtomicU32,
    /// What `detected_stars` answers for every frame.
    detected_stars: Option<Arc<Vec<crate::device_ops::DetectedStar>>>,
    /// The guider's reported RMS, in guide-camera pixels.
    guider_rms_total: Mutex<f64>,
    /// The total RMS the guider shows, in arcseconds.
    guider_pixel_scale: Option<f64>,
    guider_shown_rms: Option<crate::GuideRmsPx>,
    guider_calibration: Option<GuidingCalibration>,
    /// What `mount_is_tracking` answers; `None` defers to the null mount.
    mount_tracking: Mutex<Option<bool>>,
    /// When `Some`, every `guider_dither` fails with this message.
    dither_error: Option<crate::device_ops::DeviceError>,
    guider_stop_error: Option<crate::device_ops::DeviceError>,
    guider_absent: bool,
    /// When true, every plate solve finds no solution (a clouded frame).
    plate_solve_fails: bool,
    no_plate_solver: bool,
    /// Daylight gate — value returned by `mount_is_parked`. Defaults to
    /// `false` (matching NullDeviceOps); the parked-rig gate test sets it
    /// `true` to prove a parked exposure is never daylight-gated.
    mount_parked: AtomicBool,
    /// When `Some`, `mount_is_parked` fails with this message instead of
    /// answering `mount_parked`.
    mount_is_parked_error: Option<String>,
    mount_unpark_calls: AtomicU32,
    mount_find_home_calls: AtomicU32,
    mount_abort_calls: AtomicU32,
    /// What `mount_is_at_home` answers; `Err` stands in for a driver that
    /// does not report AtHome.
    scripted_at_home: DeviceResult<bool>,
    // per-frame capture truth
    /// Every `FrameContext` this ops layer was handed by `save_fits`, in
    /// order. This is the FITS writer's own input — recording it is the
    /// only way to assert the frame EVENT was stamped from the same struct
    /// rather than from a second reconstruction of the same exposure.
    saved_frame_contexts: Mutex<Vec<crate::device_ops::FrameContext>>,
    /// The full path each frame was written to, in the same order. The
    /// filename is rendered from a DIFFERENT source than the header, so
    /// recording both is what lets a test prove the two agree.
    saved_frame_paths: Mutex<Vec<String>>,
    /// Distinctive live telemetry so a `FrameContext::default()` cannot
    /// masquerade as a real read. `None` keeps NullDeviceOps' answer.
    scripted_mount_coordinates: Option<(f64, f64)>,
    /// Where the mount reports it stopped after each slew, in order; the last
    /// entry repeats. Overrides `scripted_mount_coordinates` once a slew ran.
    coordinates_per_slew: Vec<(f64, f64)>,
    /// `mount_set_tracking` calls the mount accepts but ignores, as the
    /// NYX-101 does while parked past its meridian limit.
    ignored_tracking_commands: AtomicU32,
    /// When true, an accepted tracking command changes `mount_is_tracking`.
    tracking_follows_commands: bool,
    /// Every notification sent, as (level, title, message).
    notifications: Mutex<Vec<(String, String, String)>>,
    /// When `Some`, what `mount_readback_frame` answers instead of the
    /// identity default, so a test can stand in for a real mount whose
    /// read-back is of date while the target is J2000.
    scripted_readback_frame: Option<DeviceResult<(f64, f64)>>,
    /// Added to a read-back to express it in J2000, standing in for precession.
    scripted_readback_to_j2000_offset: Option<(f64, f64)>,
    /// When `Some((hfr, stars, eccentricity))`, what the per-frame star
    /// analysis measures on every frame, so grading sees real numbers.
    scripted_frame_metrics: Option<(f64, usize, f64)>,
    /// The SNR the per-frame star analysis measures with
    /// `scripted_frame_metrics`.
    scripted_frame_snr: Option<f64>,
    scripted_pier_side: Option<crate::meridian::PierSide>,
    scripted_cooler_power: Option<f64>,
    /// What `camera_get_cooler_on` reports. `None`: the driver gives no reading.
    scripted_cooler_on: Option<bool>,
    /// Sensor temperatures `camera_get_temperature` reports, one per read; the
    /// last one repeats. Empty: the inner ops answer.
    scripted_camera_temps: Mutex<std::collections::VecDeque<f64>>,
    scripted_focuser_position: Option<i32>,
    /// How long the pointing keeps swinging after each slew command, and
    /// when the last command was sent.
    swing_after_slew: Option<Duration>,
    last_slew_at: Mutex<Option<tokio::time::Instant>>,
    /// A focuser that moves where it is told, and a camera whose frames are
    /// drawn for the focuser position the exposure starts at.
    focus_model: Option<(Mutex<i32>, FrameAtFocus)>,
    scripted_focuser_temperature: Option<f64>,
    /// What the camera claims it exposed for, independent of what was
    /// commanded — a driver that misreports is the whole point of the
    /// exposure-duration reconciliation.
    scripted_reported_exposure_secs: Option<f64>,
    scripted_gain: Option<i32>,
    scripted_offset: Option<i32>,
    scripted_sensor_temp_c: Option<f64>,
    /// The camera's own file every frame arrives with, as a DSLR delivers it.
    pub(super) scripted_camera_file: Option<skotiq_device::CameraFile>,
    /// Unbinned pixel pitch the camera reports, in microns. `None` stands
    /// in for a driver that will not answer.
    scripted_pixel_size_um: Option<(f64, f64)>,
    /// What `focuser_travel` reports; `None` is a focuser that does not say.
    scripted_focuser_travel: Option<crate::device_ops::FocuserTravel>,
    /// `None` stands in for a rig whose site has not been configured.
    scripted_observer_location: Option<(f64, f64)>,
    /// While set, every exposure fails with this error and only
    /// `reopen_camera_after` clears it: a camera whose session broke, which
    /// still answers status reads.
    broken_camera_session: Mutex<Option<String>>,
    /// How many times the camera was reopened.
    camera_reopens: AtomicU32,
    /// Reopens that leave the session broken before one fixes it: a link
    /// that keeps flapping.
    camera_session_flaps: AtomicU32,
    /// Errors the next exposures fail with, one per exposure, oldest first.
    camera_failures: Mutex<std::collections::VecDeque<crate::device_ops::DeviceError>>,
    /// Errors the next `filterwheel_set_position` calls fail with, one each.
    filter_set_failures: Mutex<std::collections::VecDeque<crate::device_ops::DeviceError>>,
    /// The next this-many `filterwheel_set_position` calls are accepted and
    /// never carried out: a stalled wheel.
    filter_stalled_moves: AtomicU32,
    /// Errors the next `focuser_move_to` calls fail with, one each.
    focuser_move_failures: Mutex<std::collections::VecDeque<crate::device_ops::DeviceError>>,
    /// When `Some`, `cover_calibrator_open_cover` fails with this error.
    cover_open_error: Option<crate::device_ops::DeviceError>,
    /// When `Some`, the ASCOM `CalibratorStatus` number every state read
    /// answers.
    calibrator_state: Option<i32>,
}

impl ScriptedDomeRotatorOps {
    fn new() -> Self {
        Self {
            inner: Arc::new(NullDeviceOps),
            rotator_angles: Mutex::new(vec![0.0]),
            rotator_get_angle_calls: AtomicU32::new(0),
            rotator_move_to_calls: AtomicU32::new(0),
            dome_shutter_states: Mutex::new(vec!["Closed".to_string()]),
            dome_shutter_status_calls: AtomicU32::new(0),
            dome_close_calls: AtomicU32::new(0),
            dome_park_calls: AtomicU32::new(0),
            dome_close_error: None,
            dome_open_ids: Mutex::new(Vec::new()),
            cover_open_ids: Mutex::new(Vec::new()),
            active_dome_id: None,
            active_cover_calibrator_id: None,
            active_dome_id_calls: AtomicU32::new(0),
            mount_slewing_states: Mutex::new(vec![false]),
            mount_slew_state_calls: AtomicU32::new(0),
            mount_slew_calls: AtomicU32::new(0),
            mount_slew_targets: Mutex::new(Vec::new()),
            mount_sync_calls: AtomicUsize::new(0),
            plate_solve_hints: Mutex::new(Vec::new()),
            camera_exposure_calls: AtomicU32::new(0),
            linear_flat_panel: None,
            flat_panel_adu_per_brightness: None,
            calibrator_brightness: Mutex::new(Vec::new()),
            dimmable_panel_lamp_off: AtomicBool::new(false),
            dimmable_panel_cover_closed: AtomicBool::new(false),
            camera_exposure_durations: Mutex::new(Vec::new()),
            camera_exposure_focus: Mutex::new(Vec::new()),
            dithers_after_frame: Mutex::new(Vec::new()),
            camera_abort_calls: AtomicU32::new(0),
            hang_camera_exposure: false,
            cooler_commands: Mutex::new(Vec::new()),
            cooler_off_error: None,
            pause_flag_after_first_exposure: None,
            mount_parked: AtomicBool::new(false),
            mount_is_parked_error: None,
            mount_unpark_calls: AtomicU32::new(0),
            mount_find_home_calls: AtomicU32::new(0),
            mount_abort_calls: AtomicU32::new(0),
            scripted_at_home: Ok(true),
            focuser_moves: Mutex::new(Vec::new()),
            focuser_halt_calls: AtomicU32::new(0),
            filter_position: AtomicI32::new(1),
            filter_names: vec!["L".to_string(), "R".to_string()],
            filter_moves: Mutex::new(Vec::new()),
            guiding: AtomicBool::new(false),
            tracking_commands: Mutex::new(Vec::new()),
            guider_stop_calls: AtomicU32::new(0),
            guider_stops_at_park: Mutex::new(Vec::new()),
            guider_lost_lock: AtomicBool::new(false),
            exposures_while_guider_active: AtomicU32::new(0),
            slews_while_guider_active: AtomicU32::new(0),
            off_target_solves: AtomicU32::new(0),
            solve_dec_offset_arcsec: 0.0,
            guider_start_calls: AtomicU32::new(0),
            guider_start_settles: Mutex::new(Vec::new()),
            guider_stop_reasons: Mutex::new(Vec::new()),
            guider_stop_reason: Mutex::new(None),
            stop_during_dither: None,
            fresh_star_selections: Mutex::new(Vec::new()),
            fresh_star_floors: Mutex::new(Vec::new()),
            no_guide_star: false,
            guider_resume_never_guides: false,
            guider_polls_before_lock: AtomicU32::new(0),
            guider_status_reads: AtomicU32::new(0),
            detected_stars: None,
            guider_rms_total: Mutex::new(0.7),
            guider_pixel_scale: None,
            guider_shown_rms: None,
            guider_calibration: None,
            mount_tracking: Mutex::new(None),
            dither_error: None,
            guider_stop_error: None,
            guider_absent: false,
            plate_solve_fails: false,
            no_plate_solver: false,
            saved_frame_contexts: Mutex::new(Vec::new()),
            saved_frame_paths: Mutex::new(Vec::new()),
            scripted_mount_coordinates: None,
            coordinates_per_slew: Vec::new(),
            ignored_tracking_commands: AtomicU32::new(0),
            tracking_follows_commands: false,
            notifications: Mutex::new(Vec::new()),
            scripted_readback_frame: None,
            scripted_readback_to_j2000_offset: None,
            scripted_frame_metrics: None,
            scripted_frame_snr: None,
            scripted_pier_side: None,
            scripted_cooler_power: None,
            scripted_cooler_on: None,
            scripted_camera_temps: Mutex::new(std::collections::VecDeque::new()),
            scripted_focuser_position: None,
            swing_after_slew: None,
            last_slew_at: Mutex::new(None),
            focus_model: None,
            scripted_focuser_temperature: None,
            scripted_reported_exposure_secs: None,
            scripted_gain: None,
            scripted_offset: None,
            scripted_sensor_temp_c: None,
            scripted_camera_file: None,
            scripted_pixel_size_um: None,
            scripted_focuser_travel: None,
            scripted_observer_location: None,
            broken_camera_session: Mutex::new(None),
            camera_reopens: AtomicU32::new(0),
            camera_session_flaps: AtomicU32::new(0),
            camera_failures: Mutex::new(std::collections::VecDeque::new()),
            filter_set_failures: Mutex::new(std::collections::VecDeque::new()),
            filter_stalled_moves: AtomicU32::new(0),
            focuser_move_failures: Mutex::new(std::collections::VecDeque::new()),
            cover_open_error: None,
            calibrator_state: None,
        }
    }

    /// Fail the next focuser moves with these errors, one each.
    fn failing_focuser_moves(self, errors: &[crate::device_ops::DeviceError]) -> Self {
        self.focuser_move_failures
            .lock()
            .unwrap()
            .extend(errors.iter().cloned());
        self
    }

    /// Fail every cover open with `error`.
    fn with_calibrator_state(mut self, state: i32) -> Self {
        self.calibrator_state = Some(state);
        self
    }

    fn failing_cover_open(mut self, error: crate::device_ops::DeviceError) -> Self {
        self.cover_open_error = Some(error);
        self
    }

    /// The first `times` reopens leave the session broken.
    fn flapping_camera_session(self, times: u32) -> Self {
        self.camera_session_flaps.store(times, Ordering::SeqCst);
        self
    }

    /// Every exposure fails with `message` until the camera is reopened.
    fn with_broken_camera_session(self, message: &str) -> Self {
        *self.broken_camera_session.lock().unwrap() = Some(message.to_string());
        self
    }

    /// Fail the next exposures with these errors, one each.
    fn failing_exposures<E: Clone + Into<crate::device_ops::DeviceError>>(
        self,
        errors: &[E],
    ) -> Self {
        self.camera_failures
            .lock()
            .unwrap()
            .extend(errors.iter().cloned().map(Into::into));
        self
    }

    /// Fail the next filter-wheel moves with these errors, one each.
    fn failing_filter_moves<E: Clone + Into<crate::device_ops::DeviceError>>(
        self,
        errors: &[E],
    ) -> Self {
        self.filter_set_failures
            .lock()
            .unwrap()
            .extend(errors.iter().cloned().map(Into::into));
        self
    }

    /// Accept the next `moves` filter-wheel moves and never arrive.
    fn stalling_filter_moves(self, moves: u32) -> Self {
        self.filter_stalled_moves.store(moves, Ordering::SeqCst);
        self
    }

    fn with_observer_location(mut self, latitude: f64, longitude: f64) -> Self {
        self.scripted_observer_location = Some((latitude, longitude));
        self
    }

    /// Stand in for a fully-instrumented rig: every per-frame telemetry
    /// read answers with a distinctive value, so a frame event stamped
    /// from anything other than this rig's own readings is visible.
    fn with_capture_telemetry(mut self) -> Self {
        self.scripted_mount_coordinates = Some((5.5, -5.25));
        self.scripted_pier_side = Some(crate::meridian::PierSide::West);
        self.scripted_cooler_power = Some(63.5);
        self.scripted_focuser_position = Some(31_705);
        self.scripted_focuser_temperature = Some(4.25);
        self.scripted_gain = Some(139);
        self.scripted_offset = Some(21);
        self.scripted_sensor_temp_c = Some(-9.5);
        self.scripted_pixel_size_um = Some((3.76, 3.76));
        self
    }

    /// Park the mount at these coordinates so a completed slew passes
    /// `validate_slew_position` instead of tripping over NullDeviceOps'
    /// fixed answer.
    fn with_linear_flat_panel(mut self, adu_per_second: f64) -> Self {
        self.linear_flat_panel = Some(adu_per_second);
        self
    }

    fn with_dimmable_flat_panel(mut self, adu_per_second_per_brightness: f64) -> Self {
        self.flat_panel_adu_per_brightness = Some(adu_per_second_per_brightness);
        self
    }

    /// After each slew command the pointing drifts 0.01° a second in
    /// declination for `swing`, as a mount still swinging in after it
    /// reports the slew done.
    fn with_swing_after_slew(mut self, swing: Duration) -> Self {
        self.swing_after_slew = Some(swing);
        self
    }

    fn with_scripted_mount_coordinates(mut self, ra_hours: f64, dec_degrees: f64) -> Self {
        self.scripted_mount_coordinates = Some((ra_hours, dec_degrees));
        self
    }

    /// Make every frame measure as `hfr` px with `stars` stars of
    /// `eccentricity`.
    fn with_scripted_frame_metrics(mut self, hfr: f64, stars: usize, eccentricity: f64) -> Self {
        self.scripted_frame_metrics = Some((hfr, stars, eccentricity));
        self
    }

    /// The camera's pixels are `um` micrometers square.
    fn with_pixel_size_um(mut self, um: f64) -> Self {
        self.scripted_pixel_size_um = Some((um, um));
        self
    }

    /// Make every frame with scripted metrics measure an SNR of `snr`.
    fn with_scripted_frame_snr(mut self, snr: f64) -> Self {
        self.scripted_frame_snr = Some(snr);
        self
    }

    /// Make `mount_readback_frame` answer `frame` for every target.
    fn with_readback_to_j2000_offset(mut self, ra_hours: f64, dec_degrees: f64) -> Self {
        self.scripted_readback_to_j2000_offset = Some((ra_hours, dec_degrees));
        self
    }

    fn with_scripted_readback_frame(mut self, frame: DeviceResult<(f64, f64)>) -> Self {
        self.scripted_readback_frame = Some(frame);
        self
    }

    /// Make the camera report an exposure length of its own choosing.
    fn with_reported_exposure_secs(mut self, secs: f64) -> Self {
        self.scripted_reported_exposure_secs = Some(secs);
        self
    }

    /// The `FrameContext`s handed to `save_fits`, in call order.
    fn saved_frame_contexts(&self) -> Vec<crate::device_ops::FrameContext> {
        self.saved_frame_contexts.lock().unwrap().clone()
    }

    /// The paths `save_fits` was asked to write, in call order.
    fn saved_frame_paths(&self) -> Vec<String> {
        self.saved_frame_paths.lock().unwrap().clone()
    }

    fn with_focuser_travel(mut self, max_position: i32, step_size_um: Option<f64>) -> Self {
        self.scripted_focuser_travel = Some(crate::device_ops::FocuserTravel {
            max_position,
            step_size_um,
        });
        self
    }

    /// A focuser starting at `position` and a camera whose frame depends on
    /// where the focuser is.
    fn with_focus_model(mut self, position: i32, frame: FrameAtFocus) -> Self {
        self.focus_model = Some((Mutex::new(position), frame));
        self
    }

    /// Fail the next camera exposures with these errors, one each.
    fn failing_next_exposures<E: Clone + Into<crate::device_ops::DeviceError>>(
        self,
        errors: &[E],
    ) -> Self {
        self.camera_failures
            .lock()
            .unwrap()
            .extend(errors.iter().cloned().map(Into::into));
        self
    }

    fn with_pier_side(mut self, side: crate::meridian::PierSide) -> Self {
        self.scripted_pier_side = Some(side);
        self
    }

    fn with_mount_parked(mut self, parked: bool) -> Self {
        self.mount_parked = AtomicBool::new(parked);
        self
    }

    fn with_mount_is_parked_error(mut self, msg: &str) -> Self {
        self.mount_is_parked_error = Some(msg.to_string());
        self
    }

    fn with_at_home(mut self, at_home: DeviceResult<bool>) -> Self {
        self.scripted_at_home = at_home;
        self
    }

    fn with_rotator_angles(mut self, angles: Vec<f64>) -> Self {
        self.rotator_angles = Mutex::new(angles);
        self
    }

    fn with_dome_shutter_states(mut self, states: &[&str]) -> Self {
        self.dome_shutter_states = Mutex::new(states.iter().map(|s| (*s).to_string()).collect());
        self
    }

    fn with_dome_close_error(mut self, msg: &str) -> Self {
        self.dome_close_error = Some(msg.to_string());
        self
    }

    /// Stand in for a rig with this dome connected but no dome role in the
    /// sequence context.
    fn with_active_dome_id(mut self, id: &str) -> Self {
        self.active_dome_id = Some(id.to_string());
        self
    }

    fn with_active_cover_calibrator_id(mut self, id: &str) -> Self {
        self.active_cover_calibrator_id = Some(id.to_string());
        self
    }

    /// A guider that accepts `guider_start` and then never reports guiding.
    /// Measured on the owner's rig: PHD2 kept emitting GuideStep frames (so
    /// `is_guiding` answered true for the run's other pollers) while the
    /// offsets sat at RA -56.8 px / Dec -54.4 px and SNR fell 126.7 -> 11.8.
    fn with_guider_resume_that_never_guides(mut self) -> Self {
        self.guider_resume_never_guides = true;
        self
    }

    /// A guider whose `guider_start` returns before it is guiding: the next
    /// `polls` status reads say not guiding, then it locks. PHD2's `guide`
    /// RPC answers at once and the app state only reaches Guiding once a star
    /// is selected and the first guide frames are in.
    fn with_guider_that_locks_after_polls(self, polls: u32) -> Self {
        self.guider_polls_before_lock.store(polls, Ordering::SeqCst);
        self
    }

    /// A solver that finds no solution in any frame.
    fn with_plate_solve_failing(mut self) -> Self {
        self.plate_solve_fails = true;
        self
    }

    /// A computer with no plate solver installed.
    fn without_plate_solver(mut self) -> Self {
        self.no_plate_solver = true;
        self
    }

    /// A guider whose every dither fails with `message`.
    fn with_dither_failing(mut self, error: impl Into<crate::device_ops::DeviceError>) -> Self {
        self.dither_error = Some(error.into());
        self
    }

    /// A guider someone else stops for `reason` while each dither settles.
    fn with_guider_stopped_during_dither(mut self, reason: crate::GuidingStopReason) -> Self {
        self.stop_during_dither = Some(reason);
        self
    }

    /// A guider whose every stop fails with `message`.
    fn with_guider_stop_failing(
        mut self,
        error: impl Into<crate::device_ops::DeviceError>,
    ) -> Self {
        self.guider_stop_error = Some(error.into());
        self
    }

    /// No guider connected: every guider call answers that none is configured.
    fn with_guider_absent(mut self) -> Self {
        self.guider_absent = true;
        self.guider_stop_error = Some(crate::device_ops::DeviceError::NO_GUIDER);
        self
    }

    /// A guider reporting `rms_total` px of guide error.
    fn with_no_guide_star(mut self) -> Self {
        self.no_guide_star = true;
        self
    }

    fn with_coordinates_per_slew(mut self, coordinates: Vec<(f64, f64)>) -> Self {
        self.coordinates_per_slew = coordinates;
        self
    }

    /// The first `count` tracking commands are accepted and ignored; later
    /// ones change what `mount_is_tracking` answers.
    fn with_ignored_tracking_commands(mut self, count: u32) -> Self {
        self.ignored_tracking_commands
            .store(count, Ordering::SeqCst);
        self.tracking_follows_commands = true;
        self
    }

    fn with_mount_tracking(self, tracking: bool) -> Self {
        *self.mount_tracking.lock().unwrap() = Some(tracking);
        self
    }

    fn with_detected_stars(mut self, stars: Arc<Vec<crate::device_ops::DetectedStar>>) -> Self {
        self.detected_stars = Some(stars);
        self
    }

    fn with_guider_rms(self, rms_total: f64) -> Self {
        *self.guider_rms_total.lock().unwrap() = rms_total;
        self
    }

    fn with_guider_shown_rms(mut self, shown: crate::GuideRmsPx, pixel_scale: f64) -> Self {
        self.guider_shown_rms = Some(shown);
        self.guider_pixel_scale = Some(pixel_scale);
        self
    }

    fn with_guiding(self, guiding: bool) -> Self {
        self.guiding.store(guiding, Ordering::SeqCst);
        self
    }

    fn with_every_solve_off_by_arcsec(mut self, arcsec: f64) -> Self {
        self.solve_dec_offset_arcsec = arcsec;
        self
    }

    fn with_off_target_solves(self, solves: u32) -> Self {
        self.off_target_solves.store(solves, Ordering::SeqCst);
        self
    }

    fn with_guider_lost_lock(self) -> Self {
        self.guider_lost_lock.store(true, Ordering::SeqCst);
        self
    }

    fn guider_active(&self) -> bool {
        self.guiding.load(Ordering::SeqCst) || self.guider_lost_lock.load(Ordering::SeqCst)
    }

    fn with_mount_slewing_states(mut self, states: Vec<bool>) -> Self {
        self.mount_slewing_states = Mutex::new(states);
        self
    }

    fn with_hanging_camera(mut self) -> Self {
        self.hang_camera_exposure = true;
        self
    }

    /// A sensor that reads `temps` in turn, then stays at the last one.
    fn with_camera_temperatures(self, temps: &[f64]) -> Self {
        self.scripted_camera_temps
            .lock()
            .unwrap()
            .extend(temps.iter().copied());
        self
    }

    /// A cooler the driver reports as switched `on` (or off), drawing `power` %.
    fn with_cooler(mut self, on: Option<bool>, power: f64) -> Self {
        self.scripted_cooler_on = on;
        self.scripted_cooler_power = Some(power);
        self
    }

    /// Stand in for the reference rig on 2026-08-09: the cooler-off
    /// command comes back as an error.
    fn with_failing_cooler_off(mut self, message: &str) -> Self {
        self.cooler_off_error = Some(message.to_string());
        self
    }

    /// Stand in for the operator pressing Pause while frame 1 of a burst
    /// is integrating: the FIRST exposure raises `flag`, later ones don't.
    fn pausing_after_first_exposure(mut self, flag: Arc<AtomicBool>) -> Self {
        self.pause_flag_after_first_exposure = Some(flag);
        self
    }

    fn with_guider_calibration(mut self, calibration: GuidingCalibration) -> Self {
        self.guider_calibration = Some(calibration);
        self
    }

    /// Pop the next scripted value, repeating the final entry forever
    /// once the script runs out (so a "never arrives" script can drive
    /// the timeout path).
    fn next_scripted<T: Clone>(script: &Mutex<Vec<T>>) -> T {
        let mut v = script.lock().unwrap();
        if v.len() > 1 {
            v.remove(0)
        } else {
            v[0].clone()
        }
    }
}

#[async_trait]
impl MountOps for ScriptedDomeRotatorOps {
    // Delegating methods
    async fn mount_slew_to_coordinates(&self, id: &str, ra: f64, dec: f64) -> DeviceResult<()> {
        self.mount_slew_calls.fetch_add(1, Ordering::SeqCst);
        self.mount_slew_targets.lock().unwrap().push((ra, dec));
        *self.last_slew_at.lock().unwrap() = Some(tokio::time::Instant::now());
        if self.guider_active() {
            self.slews_while_guider_active
                .fetch_add(1, Ordering::SeqCst);
        }
        self.inner.mount_slew_to_coordinates(id, ra, dec).await
    }
    async fn mount_abort_slew(&self, id: &str) -> DeviceResult<()> {
        self.mount_abort_calls.fetch_add(1, Ordering::SeqCst);
        self.inner.mount_abort_slew(id).await
    }
    async fn mount_find_home(&self, id: &str) -> DeviceResult<()> {
        self.mount_find_home_calls.fetch_add(1, Ordering::SeqCst);
        self.inner.mount_find_home(id).await
    }
    async fn mount_is_at_home(&self, _id: &str) -> DeviceResult<bool> {
        self.scripted_at_home.clone()
    }
    async fn mount_get_coordinates(&self, id: &str) -> DeviceResult<(f64, f64)> {
        let swinging = match (self.swing_after_slew, *self.last_slew_at.lock().unwrap()) {
            (Some(swing), Some(at)) if at.elapsed() < swing => Some(at.elapsed()),
            _ => None,
        };
        if let Some(swung) = swinging {
            let (ra, dec) = self.scripted_mount_coordinates.unwrap_or((12.0, 45.0));
            return Ok((ra, dec + 0.01 * swung.as_secs_f64()));
        }
        let slews = self.mount_slew_calls.load(Ordering::SeqCst) as usize;
        if slews > 0 && !self.coordinates_per_slew.is_empty() {
            let index = (slews - 1).min(self.coordinates_per_slew.len() - 1);
            return Ok(self.coordinates_per_slew[index]);
        }
        match self.scripted_mount_coordinates {
            Some(coords) => Ok(coords),
            None => self.inner.mount_get_coordinates(id).await,
        }
    }
    async fn mount_readback_frame(
        &self,
        id: &str,
        ra_hours: f64,
        dec_degrees: f64,
    ) -> DeviceResult<(f64, f64)> {
        match &self.scripted_readback_frame {
            Some(frame) => frame.clone(),
            None => {
                self.inner
                    .mount_readback_frame(id, ra_hours, dec_degrees)
                    .await
            }
        }
    }
    async fn mount_readback_to_j2000(
        &self,
        id: &str,
        ra_hours: f64,
        dec_degrees: f64,
    ) -> DeviceResult<(f64, f64)> {
        match self.scripted_readback_to_j2000_offset {
            Some((dra, ddec)) => Ok((ra_hours + dra, dec_degrees + ddec)),
            None => {
                self.inner
                    .mount_readback_to_j2000(id, ra_hours, dec_degrees)
                    .await
            }
        }
    }
    async fn mount_sync(&self, id: &str, ra: f64, dec: f64) -> DeviceResult<()> {
        self.mount_sync_calls.fetch_add(1, Ordering::SeqCst);
        self.inner.mount_sync(id, ra, dec).await
    }
    async fn mount_park(&self, id: &str) -> DeviceResult<()> {
        self.guider_stops_at_park
            .lock()
            .unwrap()
            .push(self.guider_stop_calls.load(Ordering::SeqCst));
        self.mount_parked.store(true, Ordering::SeqCst);
        self.inner.mount_park(id).await
    }
    async fn mount_unpark(&self, id: &str) -> DeviceResult<()> {
        self.mount_unpark_calls.fetch_add(1, Ordering::SeqCst);
        self.mount_parked.store(false, Ordering::SeqCst);
        self.inner.mount_unpark(id).await
    }
    async fn mount_is_slewing(&self, id: &str) -> DeviceResult<bool> {
        let _ = id;
        self.mount_slew_state_calls.fetch_add(1, Ordering::SeqCst);
        Ok(Self::next_scripted(&self.mount_slewing_states))
    }
    async fn mount_is_parked(&self, _id: &str) -> DeviceResult<bool> {
        if let Some(err) = &self.mount_is_parked_error {
            return Err(err.clone().into());
        }
        Ok(self.mount_parked.load(Ordering::SeqCst))
    }
    async fn mount_can_flip(&self, id: &str) -> DeviceResult<bool> {
        self.inner.mount_can_flip(id).await
    }
    async fn mount_side_of_pier(&self, id: &str) -> DeviceResult<crate::meridian::PierSide> {
        if let Some(side) = self.scripted_pier_side {
            return Ok(side);
        }
        self.inner.mount_side_of_pier(id).await
    }
    async fn mount_is_tracking(&self, id: &str) -> DeviceResult<bool> {
        if let Some(tracking) = *self.mount_tracking.lock().unwrap() {
            return Ok(tracking);
        }
        self.inner.mount_is_tracking(id).await
    }
    async fn mount_set_tracking(&self, id: &str, enabled: bool) -> DeviceResult<()> {
        self.tracking_commands.lock().unwrap().push(enabled);
        let ignored = self.ignored_tracking_commands.load(Ordering::SeqCst);
        if ignored > 0 {
            self.ignored_tracking_commands
                .store(ignored - 1, Ordering::SeqCst);
            return Ok(());
        }
        if self.tracking_follows_commands {
            *self.mount_tracking.lock().unwrap() = Some(enabled);
        }
        self.inner.mount_set_tracking(id, enabled).await
    }
}

#[async_trait]
impl CameraOps for ScriptedDomeRotatorOps {
    async fn camera_start_exposure(&self, request: ExposureRequest<'_>) -> DeviceResult<ImageData> {
        let ExposureRequest {
            camera_id: id,
            duration_secs: d,
            gain: g,
            offset: o,
            bin_x: bx,
            bin_y: by,
            ..
        } = request;
        let call = self.camera_exposure_calls.fetch_add(1, Ordering::SeqCst) + 1;
        if self.guider_active() {
            self.exposures_while_guider_active
                .fetch_add(1, Ordering::SeqCst);
        }
        if call == 1 {
            if let Some(flag) = &self.pause_flag_after_first_exposure {
                flag.store(true, Ordering::SeqCst);
            }
        }
        if self.hang_camera_exposure {
            return std::future::pending::<DeviceResult<ImageData>>().await;
        }
        if let Some(message) = self.broken_camera_session.lock().unwrap().clone() {
            return Err(crate::device_ops::DeviceError::Failed(message));
        }
        if let Some(error) = self.camera_failures.lock().unwrap().pop_front() {
            return Err(error);
        }
        let lamp = self.flat_panel_adu_per_brightness.map(|per_unit| {
            let brightness = self.calibrator_brightness.lock().unwrap().last().copied();
            per_unit * f64::from(brightness.unwrap_or(0))
        });
        if let Some(rate) = self.linear_flat_panel.or(lamp) {
            self.camera_exposure_durations.lock().unwrap().push(d);
            if let Some((position, _)) = &self.focus_model {
                self.camera_exposure_focus
                    .lock()
                    .unwrap()
                    .push(*position.lock().unwrap());
            }
            return Ok(ImageData {
                width: 16,
                height: 16,
                data: vec![(rate * d).clamp(0.0, 65535.0) as u16; 16 * 16],
                bits_per_pixel: 16,
                ..Default::default()
            });
        }
        if let Some((position, frame)) = &self.focus_model {
            let at = *position.lock().unwrap();
            return Ok(frame(at));
        }
        // A scripted report decouples what the driver CLAIMS from what was
        // commanded — that split is the whole point — so the double also
        // drops NullDeviceOps' simulated integration sleep. Waiting the
        // commanded minutes in real time would only slow the suite; nothing
        // under test reads the wall clock.
        let simulated_integration = match self.scripted_reported_exposure_secs {
            Some(_) => 0.0,
            None => d,
        };
        let mut image = self
            .inner
            .camera_start_exposure(
                ExposureRequest::new(id, simulated_integration)
                    .gain(g)
                    .offset(o)
                    .binning(bx, by),
            )
            .await?;
        // The camera's own report of the frame, which is a DIFFERENT source
        // from what was commanded. Overriding it here is what lets a test
        // tell the two apart.
        if let Some(secs) = self.scripted_reported_exposure_secs {
            image.metadata.exposure_time = secs;
        }
        if self.scripted_gain.is_some() {
            image.metadata.gain = self.scripted_gain;
        }
        if self.scripted_offset.is_some() {
            image.metadata.offset = self.scripted_offset;
        }
        if self.scripted_sensor_temp_c.is_some() {
            image.metadata.temperature = self.scripted_sensor_temp_c;
        }
        if self.scripted_camera_file.is_some() {
            image.metadata.camera_file = self.scripted_camera_file.clone();
        }
        Ok(image)
    }
    async fn camera_abort_exposure(&self, id: &str) -> DeviceResult<()> {
        self.camera_abort_calls.fetch_add(1, Ordering::SeqCst);
        self.inner.camera_abort_exposure(id).await
    }
    async fn camera_set_cooler(&self, id: &str, e: bool, t: f64) -> DeviceResult<()> {
        self.cooler_commands.lock().unwrap().push((e, t));
        if !e {
            if let Some(err) = &self.cooler_off_error {
                return Err(err.clone().into());
            }
        }
        self.inner.camera_set_cooler(id, e, t).await
    }
    async fn camera_get_temperature(&self, id: &str) -> DeviceResult<f64> {
        {
            let mut temps = self.scripted_camera_temps.lock().unwrap();
            match temps.len() {
                0 => {}
                1 => return Ok(temps[0]),
                _ => return Ok(temps.pop_front().unwrap()),
            }
        }
        self.inner.camera_get_temperature(id).await
    }
    async fn camera_get_cooler_power(&self, id: &str) -> DeviceResult<f64> {
        match self.scripted_cooler_power {
            Some(power) => Ok(power),
            None => self.inner.camera_get_cooler_power(id).await,
        }
    }
    async fn camera_get_cooler_on(&self, _id: &str) -> DeviceResult<Option<bool>> {
        Ok(self.scripted_cooler_on)
    }
    async fn camera_get_pixel_size_um(&self, id: &str) -> DeviceResult<Option<(f64, f64)>> {
        match self.scripted_pixel_size_um {
            Some(pitch) => Ok(Some(pitch)),
            None => self.inner.camera_get_pixel_size_um(id).await,
        }
    }
    /// What the bridge impls return: the driver's name for the connected
    /// camera, with the serial that tells two of the same model apart.
    async fn camera_get_model(&self, _id: &str) -> DeviceResult<Option<String>> {
        Ok(Some("ZWO ASI1600MM-Cool (1600-A1B2)".to_string()))
    }
}

#[async_trait]
impl FocuserOps for ScriptedDomeRotatorOps {
    async fn focuser_move_to(&self, _id: &str, p: i32) -> DeviceResult<()> {
        self.focuser_moves.lock().unwrap().push(p);
        if let Some(error) = self.focuser_move_failures.lock().unwrap().pop_front() {
            return Err(error);
        }
        if let Some((position, _)) = &self.focus_model {
            *position.lock().unwrap() = p;
        }
        Ok(())
    }
    async fn focuser_get_position(&self, id: &str) -> DeviceResult<i32> {
        if let Some((position, _)) = &self.focus_model {
            return Ok(*position.lock().unwrap());
        }
        match self.scripted_focuser_position {
            Some(pos) => Ok(pos),
            None => self.inner.focuser_get_position(id).await,
        }
    }
    async fn focuser_is_moving(&self, _id: &str) -> DeviceResult<bool> {
        Ok(false)
    }
    async fn focuser_get_temperature(&self, id: &str) -> DeviceResult<Option<f64>> {
        if self.scripted_focuser_temperature.is_some() {
            return Ok(self.scripted_focuser_temperature);
        }
        self.inner.focuser_get_temperature(id).await
    }
    async fn focuser_halt(&self, _id: &str) -> DeviceResult<()> {
        self.focuser_halt_calls.fetch_add(1, Ordering::SeqCst);
        Ok(())
    }
    async fn focuser_travel(
        &self,
        _id: &str,
    ) -> DeviceResult<Option<crate::device_ops::FocuserTravel>> {
        Ok(self.scripted_focuser_travel)
    }
}

#[async_trait]
impl FilterWheelOps for ScriptedDomeRotatorOps {
    async fn filterwheel_set_position(&self, _id: &str, p: i32) -> DeviceResult<()> {
        self.filter_moves.lock().unwrap().push(p);
        if let Some(error) = self.filter_set_failures.lock().unwrap().pop_front() {
            return Err(error);
        }
        let stalled = self
            .filter_stalled_moves
            .try_update(Ordering::SeqCst, Ordering::SeqCst, |n| n.checked_sub(1))
            .is_ok();
        if !stalled {
            self.filter_position.store(p, Ordering::SeqCst);
        }
        Ok(())
    }
    async fn filterwheel_get_position(&self, _id: &str) -> DeviceResult<i32> {
        Ok(self.filter_position.load(Ordering::SeqCst))
    }
    async fn filterwheel_get_names(&self, _id: &str) -> DeviceResult<Vec<String>> {
        Ok(self.filter_names.clone())
    }
    async fn filterwheel_set_filter_by_name(&self, id: &str, n: &str) -> DeviceResult<i32> {
        self.inner.filterwheel_set_filter_by_name(id, n).await
    }
}

#[async_trait]
impl RotatorOps for ScriptedDomeRotatorOps {
    // Rotator (verified-move surface)
    async fn rotator_move_to(&self, _id: &str, _angle: f64) -> DeviceResult<()> {
        self.rotator_move_to_calls.fetch_add(1, Ordering::SeqCst);
        Ok(())
    }
    async fn rotator_get_angle(&self, _id: &str) -> DeviceResult<f64> {
        self.rotator_get_angle_calls.fetch_add(1, Ordering::SeqCst);
        Ok(Self::next_scripted(&self.rotator_angles))
    }
    async fn rotator_move_relative(&self, id: &str, d: f64) -> DeviceResult<()> {
        self.inner.rotator_move_relative(id, d).await
    }
    async fn rotator_halt(&self, id: &str) -> DeviceResult<()> {
        self.inner.rotator_halt(id).await
    }
}

#[async_trait]
impl GuiderOps for ScriptedDomeRotatorOps {
    async fn guider_dither(
        &self,
        p: f64,
        sp: f64,
        st: f64,
        sto: f64,
        ra: bool,
    ) -> DeviceResult<()> {
        self.dithers_after_frame
            .lock()
            .unwrap()
            .push(self.camera_exposure_calls.load(Ordering::SeqCst));
        if self.guider_absent {
            return Err(crate::device_ops::DeviceError::NO_GUIDER);
        }
        if let Some(error) = &self.dither_error {
            return Err(error.clone());
        }
        if let Some(reason) = self.stop_during_dither {
            *self.guider_stop_reason.lock().unwrap() = Some(reason);
            self.guiding.store(false, Ordering::SeqCst);
            return Err("guiding stopped before settle completed".into());
        }
        self.inner.guider_dither(p, sp, st, sto, ra).await
    }
    async fn guider_get_status(&self) -> DeviceResult<GuidingStatus> {
        self.guider_status_reads.fetch_add(1, Ordering::SeqCst);
        let pending = self.guider_polls_before_lock.load(Ordering::SeqCst);
        if pending > 0 {
            self.guider_polls_before_lock
                .store(pending - 1, Ordering::SeqCst);
            if pending == 1 && !self.guider_resume_never_guides {
                self.guiding.store(true, Ordering::SeqCst);
            }
        }
        let rms_total = *self.guider_rms_total.lock().unwrap();
        Ok(GuidingStatus {
            is_guiding: pending == 0 && self.guiding.load(Ordering::SeqCst),
            stop_reason: *self.guider_stop_reason.lock().unwrap(),
            rms_ra: rms_total / std::f64::consts::SQRT_2,
            rms_dec: rms_total / std::f64::consts::SQRT_2,
            rms_total,
            pixel_scale: self.guider_pixel_scale,
            shown_rms: self.guider_shown_rms,
        })
    }
    async fn guider_get_calibration(&self) -> DeviceResult<GuidingCalibration> {
        match &self.guider_calibration {
            Some(calibration) => Ok(calibration.clone()),
            None => self.inner.guider_get_calibration().await,
        }
    }
    async fn guider_start(&self, sp: f64, st: f64, sto: f64) -> DeviceResult<crate::GuiderStart> {
        self.guider_start_calls.fetch_add(1, Ordering::SeqCst);
        self.guider_start_settles
            .lock()
            .unwrap()
            .push((sp, st, sto));
        if !self.guider_resume_never_guides
            && self.guider_polls_before_lock.load(Ordering::SeqCst) == 0
        {
            self.guiding.store(true, Ordering::SeqCst);
        }
        // A guider answers settled only when it guides inside the bar it was
        // asked for; otherwise it answers that it holds the star unsettled.
        let rms = *self.guider_rms_total.lock().unwrap();
        if self.guiding.load(Ordering::SeqCst) && rms > 0.0 && rms <= sp {
            Ok(crate::GuiderStart::Settled)
        } else {
            Ok(crate::GuiderStart::HeldWithoutSettling {
                rms_pixels: (rms > 0.0).then_some(rms),
            })
        }
    }
    async fn guider_select_fresh_star(&self) -> DeviceResult<()> {
        self.fresh_star_selections
            .lock()
            .unwrap()
            .push(self.guider_start_calls.load(Ordering::SeqCst));
        if self.guider_absent {
            return Err(crate::device_ops::DeviceError::NO_GUIDER);
        }
        if self.no_guide_star {
            return Err("no star found in the guide frame".into());
        }
        Ok(())
    }
    async fn guider_select_fresh_star_above(
        &self,
        floor: crate::GuideStarFloor,
    ) -> DeviceResult<()> {
        self.fresh_star_floors.lock().unwrap().push(floor);
        self.guider_select_fresh_star().await
    }
    async fn guider_stop(&self) -> DeviceResult<()> {
        self.guider_stop_calls.fetch_add(1, Ordering::SeqCst);
        if let Some(message) = &self.guider_stop_error {
            return Err(message.clone());
        }
        self.guiding.store(false, Ordering::SeqCst);
        self.guider_lost_lock.store(false, Ordering::SeqCst);
        Ok(())
    }
    async fn guider_is_active(&self) -> DeviceResult<bool> {
        if self.guider_absent {
            return Err(crate::device_ops::DeviceError::NO_GUIDER);
        }
        Ok(self.guider_active())
    }
    async fn guider_note_stop_reason(&self, reason: Option<crate::GuidingStopReason>) {
        self.guider_stop_reasons.lock().unwrap().push(reason);
        *self.guider_stop_reason.lock().unwrap() = reason;
    }
    async fn guider_withdraw_stop_reason(&self, reason: crate::GuidingStopReason) {
        let mut current = self.guider_stop_reason.lock().unwrap();
        if *current == Some(reason) {
            *current = None;
        }
    }
}

#[async_trait]
impl DomeOps for ScriptedDomeRotatorOps {
    // Dome (verified-close surface)
    async fn dome_close(&self, id: &str) -> DeviceResult<()> {
        self.dome_close_calls.fetch_add(1, Ordering::SeqCst);
        if let Some(err) = &self.dome_close_error {
            return Err(err.clone().into());
        }
        self.inner.dome_close(id).await
    }
    async fn dome_park(&self, _id: &str) -> DeviceResult<()> {
        self.dome_park_calls.fetch_add(1, Ordering::SeqCst);
        Ok(())
    }
    async fn dome_get_shutter_status(&self, _id: &str) -> DeviceResult<String> {
        self.dome_shutter_status_calls
            .fetch_add(1, Ordering::SeqCst);
        Ok(Self::next_scripted(&self.dome_shutter_states))
    }
    async fn dome_open(&self, id: &str) -> DeviceResult<()> {
        self.dome_open_ids.lock().unwrap().push(id.to_string());
        self.inner.dome_open(id).await
    }
    async fn active_dome_id(&self) -> Option<String> {
        self.active_dome_id_calls.fetch_add(1, Ordering::SeqCst);
        self.active_dome_id.clone()
    }
}

#[async_trait]
impl CoverCalibratorOps for ScriptedDomeRotatorOps {
    async fn active_cover_calibrator_id(&self) -> Option<String> {
        self.active_cover_calibrator_id.clone()
    }
    async fn cover_calibrator_open_cover(&self, id: &str) -> DeviceResult<()> {
        self.cover_open_ids.lock().unwrap().push(id.to_string());
        self.dimmable_panel_cover_closed
            .store(false, Ordering::SeqCst);
        if let Some(error) = &self.cover_open_error {
            return Err(error.clone());
        }
        self.inner.cover_calibrator_open_cover(id).await
    }
    async fn cover_calibrator_close_cover(&self, id: &str) -> DeviceResult<()> {
        self.dimmable_panel_cover_closed
            .store(true, Ordering::SeqCst);
        self.inner.cover_calibrator_close_cover(id).await
    }
    async fn cover_calibrator_halt_cover(&self, id: &str) -> DeviceResult<()> {
        self.inner.cover_calibrator_halt_cover(id).await
    }
    async fn cover_calibrator_calibrator_on(&self, id: &str, b: i32) -> DeviceResult<()> {
        self.calibrator_brightness.lock().unwrap().push(b);
        self.dimmable_panel_lamp_off.store(false, Ordering::SeqCst);
        self.inner.cover_calibrator_calibrator_on(id, b).await
    }
    async fn cover_calibrator_calibrator_off(&self, id: &str) -> DeviceResult<()> {
        self.dimmable_panel_lamp_off.store(true, Ordering::SeqCst);
        self.inner.cover_calibrator_calibrator_off(id).await
    }
    async fn cover_calibrator_get_cover_state(&self, id: &str) -> DeviceResult<i32> {
        if self.flat_panel_adu_per_brightness.is_some() {
            return Ok(state_of(
                self.dimmable_panel_cover_closed.load(Ordering::SeqCst),
            ));
        }
        self.inner.cover_calibrator_get_cover_state(id).await
    }
    async fn cover_calibrator_get_calibrator_state(&self, id: &str) -> DeviceResult<i32> {
        if self.flat_panel_adu_per_brightness.is_some() {
            return Ok(state_of(
                self.dimmable_panel_lamp_off.load(Ordering::SeqCst),
            ));
        }
        match self.calibrator_state {
            Some(state) => Ok(state),
            None => self.inner.cover_calibrator_get_calibrator_state(id).await,
        }
    }
    async fn cover_calibrator_get_brightness(&self, id: &str) -> DeviceResult<i32> {
        self.inner.cover_calibrator_get_brightness(id).await
    }
    async fn cover_calibrator_get_max_brightness(&self, id: &str) -> DeviceResult<i32> {
        self.inner.cover_calibrator_get_max_brightness(id).await
    }
}

#[async_trait]
impl PlateSolveOps for ScriptedDomeRotatorOps {
    fn solver_installed(&self) -> bool {
        !self.no_plate_solver
    }

    fn astap_catalog_found(&self) -> bool {
        !self.no_plate_solver
    }

    async fn plate_solve(
        &self,
        d: &ImageData,
        ra: Option<f64>,
        dec: Option<f64>,
        s: Option<f64>,
    ) -> DeviceResult<crate::device_ops::PlateSolveResult> {
        self.plate_solve_hints.lock().unwrap().push((ra, dec));
        if self.no_plate_solver {
            return Err(crate::device_ops::DeviceError::NO_PLATE_SOLVER);
        }
        if self.plate_solve_fails {
            return Err("no solution: too few stars".into());
        }
        let mut result = self.inner.plate_solve(d, ra, dec, s).await?;
        if self
            .off_target_solves
            .try_update(Ordering::SeqCst, Ordering::SeqCst, |n| n.checked_sub(1))
            .is_ok()
        {
            result.dec_degrees += 0.01;
        }
        result.dec_degrees += self.solve_dec_offset_arcsec / 3600.0;
        Ok(result)
    }
}

#[async_trait]
impl FrameStoreOps for ScriptedDomeRotatorOps {
    async fn save_fits(
        &self,
        d: &ImageData,
        f: &str,
        ctx: &crate::device_ops::FrameContext,
    ) -> DeviceResult<()> {
        self.saved_frame_contexts.lock().unwrap().push(ctx.clone());
        self.saved_frame_paths.lock().unwrap().push(f.to_string());
        self.inner.save_fits(d, f, ctx).await
    }
    async fn measure_light_frame(
        &self,
        d: &ImageData,
    ) -> DeviceResult<crate::device_ops::LightFrameMeasurement> {
        match self.scripted_frame_metrics {
            Some((hfr, stars, eccentricity)) => Ok(crate::device_ops::LightFrameMeasurement {
                hfr: Some(hfr),
                star_count: Some(stars as u32),
                star_shape: Some(crate::device_ops::FrameStarShape {
                    eccentricity,
                    elongation: None,
                }),
                trail: None,
                snr: self.scripted_frame_snr,
            }),
            None => self.inner.measure_light_frame(d).await,
        }
    }
    async fn detected_stars(
        &self,
        _: &ImageData,
    ) -> Option<Arc<Vec<crate::device_ops::DetectedStar>>> {
        self.detected_stars.clone()
    }
}

#[async_trait]
impl OperatorNotifyOps for ScriptedDomeRotatorOps {
    async fn send_notification(
        &self,
        l: &str,
        t: &str,
        m: &str,
        x: Option<&[String]>,
    ) -> DeviceResult<()> {
        self.notifications
            .lock()
            .unwrap()
            .push((l.to_string(), t.to_string(), m.to_string()));
        self.inner.send_notification(l, t, m, x).await
    }
    async fn polar_align_update(
        &self,
        r: &crate::polar_align::PolarAlignResult,
    ) -> DeviceResult<()> {
        self.inner.polar_align_update(r).await
    }
}

impl SiteOps for ScriptedDomeRotatorOps {
    fn get_observer_location(&self) -> Option<(f64, f64)> {
        self.scripted_observer_location
    }
}

crate::forward_device_ops!(ScriptedDomeRotatorOps => inner: SafetyOps);

#[async_trait]
impl ConnectionOps for ScriptedDomeRotatorOps {
    async fn device_answers(&self, device_id: &str) -> DeviceResult<bool> {
        self.inner.device_answers(device_id).await
    }

    async fn connect_device(&self, device_id: &str) -> DeviceResult<()> {
        self.inner.connect_device(device_id).await
    }

    /// A broken session is reopened when the failure is its own error.
    async fn reopen_camera_after(
        &self,
        _camera_id: &str,
        error: &crate::device_ops::DeviceError,
    ) -> DeviceResult<bool> {
        let mut broken = self.broken_camera_session.lock().unwrap();
        if broken.as_deref() != Some(error.to_string().as_str()) {
            return Ok(false);
        }
        self.camera_reopens.fetch_add(1, Ordering::SeqCst);
        let flaps = self.camera_session_flaps.load(Ordering::SeqCst);
        if flaps > 0 {
            self.camera_session_flaps.store(flaps - 1, Ordering::SeqCst);
        } else {
            *broken = None;
        }
        Ok(true)
    }
}

/// Build an InstructionContext wired to the given scripted ops with a
/// dome + rotator attached.
async fn ctx_with_ops(ops: Arc<ScriptedDomeRotatorOps>) -> InstructionContext {
    let mut ec = crate::node::context::ExecutionContext::new_for_test("test-node".to_string());
    ec.run.device_ops = ops;
    ec.run.rig.camera_id = Some("camera-1".to_string());
    ec.run.rig.focuser_id = Some("focuser-1".to_string());
    ec.run.rig.filterwheel_id = Some("filterwheel-1".to_string());
    ec.run.rig.dome_id = Some("dome-1".to_string());
    ec.run.rig.rotator_id = Some("rotator-1".to_string());
    ec.to_instruction_context("test-node").await
}

// Native daylight gate
//
// The "no daylight imaging" invariant is enforced structurally in
// execute_slew / execute_exposure, not only in scheduler_engine.dart: a raw
// sequence started via api_sequencer_start (a mosaic included) would
// otherwise slew and expose LIGHT frames in full daylight. These tests pin
// the native gate.
//
// Determinism: the Sun's real altitude depends on wall-clock + location,
// which cannot be pinned here without a MockClock on the instruction layer.
// Instead these compute the live Sun altitude for a fixed observer and then
// drive the CONFIGURED threshold relative to it — `sun_alt - delta` is
// guaranteed "Sun up" (above max) and `sun_alt + delta` is guaranteed
// "Sun down" (below max), regardless of the date/time the test runs.

/// Fixed observer for the gate tests — a mid-northern-latitude site so the
/// Sun-altitude math is well-conditioned (away from the polar edge cases).
const TEST_LAT: f64 = 40.0;

const TEST_LON: f64 = -74.0;

fn live_sun_alt() -> f64 {
    crate::node::context::current_sun_altitude_degrees(TEST_LAT, TEST_LON, chrono::Utc::now())
}

fn is_daylight_block(result: &InstructionResult) -> bool {
    result.status == NodeStatus::Failure
        && result
            .message
            .as_deref()
            .is_some_and(|m| m.contains("Daylight gate"))
}

// execute_slew gate

async fn slew_ctx(max_sun_alt: f64) -> InstructionContext {
    let mut ec = crate::node::context::ExecutionContext::new_for_test("test-node".to_string());
    ec.run.device_ops = Arc::new(NullDeviceOps);
    ec.run.rig.mount_id = Some("mount-1".to_string());
    ec.run.rig.latitude = Some(TEST_LAT);
    ec.run.rig.longitude = Some(TEST_LON);
    ec.target_ra = Some(5.5);
    ec.target_dec = Some(22.0);
    // The gate reads the configured max through the InstructionContext's
    // trigger-state handle (exactly as the live executor seeds it). Install
    // a trigger state so the test exercises that same resolution path.
    let mut ts = crate::triggers::TriggerState::new();
    ts.set_max_sun_altitude_degrees(max_sun_alt);
    ec.run.trigger_state = Some(std::sync::Arc::new(tokio::sync::RwLock::new(ts)));
    ec.to_instruction_context("test-node").await
}

// unset-target pointing gate
//
// A TargetHeader dragged in from the palette carries RA 0h / Dec +0° until
// the operator picks a target. Dart's TargetCoordinatesUnsetRule blocks
// that on the GUI start path only; the headless REST start, a raw
// sequencer_load_json and every checkpoint resume reach the executor
// without it. These tests pin the gate at the two nodes that command the
// mount, which is what makes it hold for all of those entry points.

/// Context whose pointing comes from a TargetHeader with `target`
/// coordinates, wired to `ops` so the tests can prove whether the mount was
/// commanded. The Sun threshold is set above the live Sun so the daylight
/// gate cannot be what produced a rejection.
async fn pointing_ctx(
    ops: Arc<ScriptedDomeRotatorOps>,
    target_name: &str,
    target: (f64, f64),
) -> InstructionContext {
    let max_sun_alt = live_sun_alt() + 5.0;
    let mut ec = crate::node::context::ExecutionContext::new_for_test("test-node".to_string());
    ec.run.device_ops = ops;
    ec.run.rig.mount_id = Some("mount-1".to_string());
    ec.run.rig.camera_id = Some("cam-1".to_string());
    ec.run.rig.latitude = Some(TEST_LAT);
    ec.run.rig.longitude = Some(TEST_LON);
    ec.target_name = Some(target_name.to_string());
    ec.target_ra = Some(target.0);
    ec.target_dec = Some(target.1);
    let mut ts = crate::triggers::TriggerState::new();
    ts.set_max_sun_altitude_degrees(max_sun_alt);
    ec.run.trigger_state = Some(std::sync::Arc::new(tokio::sync::RwLock::new(ts)));
    ec.to_instruction_context("test-node").await
}

// execute_exposure gate

async fn expose_ctx(
    ops: Arc<dyn DeviceOps>,
    target: Option<(f64, f64)>,
    max_sun_alt: f64,
) -> InstructionContext {
    let mut ec = crate::node::context::ExecutionContext::new_for_test("test-node".to_string());
    ec.run.device_ops = ops;
    ec.run.rig.camera_id = Some("cam-1".to_string());
    ec.run.rig.mount_id = Some("mount-1".to_string());
    ec.run.rig.latitude = Some(TEST_LAT);
    ec.run.rig.longitude = Some(TEST_LON);
    if let Some((ra, dec)) = target {
        ec.target_ra = Some(ra);
        ec.target_dec = Some(dec);
    }
    let mut ts = crate::triggers::TriggerState::new();
    ts.set_max_sun_altitude_degrees(max_sun_alt);
    ec.run.trigger_state = Some(std::sync::Arc::new(tokio::sync::RwLock::new(ts)));
    ec.to_instruction_context("test-node").await
}

fn one_light() -> ExposureConfig {
    ExposureConfig {
        duration_secs: 0.01,
        count: 1,
        ..ExposureConfig::default()
    }
}

/// A scratch capture folder that removes itself even when a test panics.
struct ScratchDir(std::path::PathBuf);

impl Drop for ScratchDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn scratch_dir(tag: &str) -> ScratchDir {
    let dir = std::env::temp_dir().join(format!("sk-{}-{}", tag, uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&dir).expect("scratch dir");
    ScratchDir(dir)
}

/// The production namer for a burst of `config` on `ctx`: the run's save
/// path (a fresh temp folder when `ctx` names none), the step's `save_to`,
/// and the target and filter `ctx` carries.
fn frame_namer_for(
    ctx: &InstructionContext,
    config: &ExposureConfig,
) -> crate::frame_naming::FrameSavePathRenderer {
    let mut ec = ctx.to_template_context();
    if ec.run.rig.save_path.is_none() {
        ec.run.rig.save_path =
            Some(std::env::temp_dir().join(format!("sk-test-frames-{}", uuid::Uuid::new_v4())));
    }
    crate::frame_naming::frame_namer(
        &ec,
        crate::frame_naming::BurstNaming::of(config, config.duration_secs),
    )
    .expect("a save folder names every frame")
}

/// Files in every `Reject` folder under `root`, wherever the naming template
/// put the frame's own folder.
fn files_in_reject_folders(root: &std::path::Path) -> usize {
    let Ok(entries) = std::fs::read_dir(root) else {
        return 0;
    };
    entries
        .flatten()
        .map(|entry| entry.path())
        .filter(|path| path.is_dir())
        .map(|dir| {
            if dir.file_name().is_some_and(|name| name == "Reject") {
                std::fs::read_dir(&dir)
                    .map(|files| files.count())
                    .unwrap_or(0)
            } else {
                files_in_reject_folders(&dir)
            }
        })
        .sum()
}

/// A burst of `config` on `ctx` with nothing to pause it, named by the
/// production namer.
async fn expose_burst(
    config: &ExposureConfig,
    ctx: &InstructionContext,
    progress_callback: impl Fn(u32, u32, f64),
) -> InstructionResult {
    execute_exposure(
        config,
        ctx,
        frame_namer_for(ctx, config),
        &BurstControl::default(),
        progress_callback,
    )
    .await
    .result
}

/// An `InstructionContext` wired the way a real burst is: a resolvable save
/// folder plus every device id, so `build_frame_context_for_save` actually
/// performs its telemetry reads instead of skipping them.
async fn saving_expose_ctx(
    ops: Arc<dyn DeviceOps>,
    save_path: std::path::PathBuf,
    event_tx: tokio::sync::broadcast::Sender<crate::executor::ExecutorEvent>,
) -> InstructionContext {
    let mut ec = crate::node::context::ExecutionContext::new_for_test("expose-node".to_string());
    ec.run.device_ops = ops;
    ec.run.rig.camera_id = Some("cam-1".to_string());
    ec.run.rig.mount_id = Some("mount-1".to_string());
    ec.run.rig.focuser_id = Some("foc-1".to_string());
    ec.run.rig.rotator_id = Some("rot-1".to_string());
    ec.run.rig.save_path = Some(save_path);
    ec.run.rig.latitude = Some(TEST_LAT);
    ec.run.rig.longitude = Some(TEST_LON);
    ec.run.event_tx = Some(event_tx);
    ec.to_instruction_context("expose-node").await
}

/// The same rig as [`saving_expose_ctx`] but returned as the
/// `ExecutionContext` the node runtime actually hands an instruction, plus
/// a connected filter wheel. Tests that need to prove the NODE (not just
/// `execute_exposure`) does something start here: the node builds its own
/// save-path renderer from the step and the run context.
async fn expose_node_execution_ctx(
    ops: Arc<dyn DeviceOps>,
    save_path: std::path::PathBuf,
) -> crate::node::context::ExecutionContext {
    let mut ec = crate::node::context::ExecutionContext::new_for_test("expose-node".to_string());
    ec.run.device_ops = ops;
    ec.run.rig.camera_id = Some("cam-1".to_string());
    ec.run.rig.focuser_id = Some("foc-1".to_string());
    ec.run.rig.rotator_id = Some("rot-1".to_string());
    ec.run.rig.filterwheel_id = Some("fw-1".to_string());
    ec.run.rig.save_path = Some(save_path);
    ec.run.rig.latitude = Some(TEST_LAT);
    ec.run.rig.longitude = Some(TEST_LON);
    ec
}

/// Run a Take Exposures node exactly the way `RuntimeNode` does.
async fn run_expose_node(
    config: ExposureConfig,
    ec: &mut crate::node::context::ExecutionContext,
) -> NodeStatus {
    let node_type = NodeType::TakeExposure(config);
    crate::node::runtime::run_instruction("expose-node", &node_type, ec).await
}

/// A Take Exposures node with no filter of its own — the shape that
/// produced `untargeted_nofilter_0001.fits` with no FILTER card on a rig
/// whose wheel was sitting on a known, named slot.
fn one_dark_no_filter() -> ExposureConfig {
    ExposureConfig {
        duration_secs: 0.01,
        count: 1,
        frame_type: crate::FrameType::Dark,
        filter: None,
        filter_index: None,
        ..ExposureConfig::default()
    }
}

/// The rig of [`expose_node_execution_ctx`] collapsed to the
/// `InstructionContext` that the callers who never build a node hand
/// `execute_exposure` — the Flat Wizard and the bridge one-shots.
async fn direct_capture_ctx(
    ops: Arc<dyn DeviceOps>,
    save_path: std::path::PathBuf,
) -> InstructionContext {
    let mut ec = crate::node::context::ExecutionContext::new_for_test("direct".to_string());
    ec.run.device_ops = ops;
    ec.run.rig.camera_id = Some("cam-1".to_string());
    ec.run.rig.focuser_id = Some("foc-1".to_string());
    ec.run.rig.rotator_id = Some("rot-1".to_string());
    ec.run.rig.filterwheel_id = Some("fw-1".to_string());
    ec.run.rig.save_path = Some(save_path);
    ec.run.rig.latitude = Some(TEST_LAT);
    ec.run.rig.longitude = Some(TEST_LON);
    ec.to_instruction_context("direct").await
}

/// A calibration burst: the daylight gate never applies, so the test runs
/// at any wall-clock hour, and no grader touches the frame.
fn one_dark(count: u32) -> ExposureConfig {
    ExposureConfig {
        duration_secs: 0.01,
        count,
        frame_type: crate::FrameType::Dark,
        gain: Some(1),
        offset: Some(2),
        binning: Binning::Two,
        ..ExposureConfig::default()
    }
}

/// Drain the frame events a burst emitted, newest last.
fn drain_frame_captures(
    rx: &mut tokio::sync::broadcast::Receiver<crate::executor::ExecutorEvent>,
) -> Vec<crate::device_ops::FrameCaptureMetadata> {
    let mut out = Vec::new();
    while let Ok(event) = rx.try_recv() {
        if let crate::executor::ExecutorEvent::NodeProgress { detail, .. } = event {
            match *detail {
                crate::node::ProgressDetail::FrameAccepted { capture, .. }
                | crate::node::ProgressDetail::FrameRejected { capture, .. } => out.push(capture),
                _ => {}
            }
        }
    }
    out
}

// A script that outruns its timeout must (a) return the
// exact "Script timed out ..." failure and (b) leave no live child
// process behind (the process group is killed).

#[cfg(target_os = "linux")]
async fn script_ctx() -> InstructionContext {
    crate::node::context::ExecutionContext::new_for_test("test-node".to_string())
        .to_instruction_context("test-node")
        .await
}

#[cfg(target_os = "linux")]
fn empty_frame() -> crate::expressions::EvaluationFrame {
    crate::expressions::EvaluationFrame::empty()
}

/// True while `pid` is a live, schedulable process. A child that has
/// been killed and reaped is gone (no `/proc/<pid>`); one that was
/// killed but not yet reaped shows up as a zombie (`State: Z`), which
/// for our purposes is "not running". Linux-only because it reads
/// `/proc`; that matches where this crate's process tests run.
#[cfg(target_os = "linux")]
fn pid_is_running(pid: u32) -> bool {
    match std::fs::read_to_string(format!("/proc/{pid}/stat")) {
        // /proc/<pid>/stat is "pid (comm) state ...". The state char
        // after the closing paren is 'Z' for a reaped-pending zombie.
        Ok(stat) => match stat.rsplit_once(") ") {
            Some((_, rest)) => !rest.starts_with('Z'),
            None => true,
        },
        Err(_) => false,
    }
}

/// ASCOM cover and calibrator states: 1 closed or off, 3 open or ready.
fn state_of(closed_or_off: bool) -> i32 {
    if closed_or_off {
        1
    } else {
        3
    }
}

mod autofocus;
mod calibration_set_point;
mod center;
mod coarse_focus;
mod cooling;
mod daylight_gate;
mod device_retry;
mod disconnect;
mod dome;
mod expose;
mod filter_identity;
mod flat_search;
mod focuser_backlash;
mod frame_capture;
mod frame_metadata;
mod grading;
mod guiding;
mod light_filter;
mod meridian_gate;
mod outcome;
mod park;
mod photometry;
mod pointing_gate;
mod pre_meridian_hold;
mod rotator;
mod save_path;
// Every test in `script` spawns a real /bin/sh, so the whole file is
// Linux-only; without this the module's `use super::*` is an unused import on
// Windows and `-D warnings` fails the build there.
#[cfg(target_os = "linux")]
mod script;
mod slew;
mod slew_wait;
mod slew_watch_sites;
mod step_lines;
mod temperature_compensation;
mod wait_time;
