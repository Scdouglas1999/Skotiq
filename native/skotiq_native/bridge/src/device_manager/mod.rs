//! The device registry and the per-device state that goes with it.
//!
//! `DeviceManager` is split over sibling modules: `connection` (register,
//! connect, disconnect, reconnect), `protocol/*` (each protocol's connect
//! path), `heartbeat`, and `ops/*` (one module per device type).

/// One `pub(crate) const NAME: &str` per word, and (in tests) `ALL`, every
/// `(NAME, word)` pair in declaration order, so the fixture the app's tests
/// read is built from the same list and cannot leave a word out.
macro_rules! word_consts {
    ($($(#[$meta:meta])* $name:ident = $word:literal;)+) => {
        $($(#[$meta])* pub(crate) const $name: &str = $word;)+
        #[cfg(test)]
        pub(crate) const ALL: &[(&str, &str)] = &[$((stringify!($name), $word)),+];
    };
}

pub(crate) mod accessory;
pub(crate) mod busy;
pub(crate) mod capture;
pub(crate) mod connect_check;
pub(crate) mod connection;
pub(crate) mod device_reopen;
pub(crate) mod epoch;
pub(crate) mod error;
pub(crate) mod failure;
pub(crate) mod follow;
pub(crate) mod handle;
pub(crate) mod heartbeat;
pub mod identity;
pub(crate) mod keep_state;
pub(crate) mod motion_guard;
pub(crate) mod ops;
pub(crate) mod policy;
pub(crate) mod protocol;
pub(crate) mod read_health;
pub(crate) mod rig;
pub(crate) mod type_hooks;

use crate::device::{ConnectionState, DeviceInfo, DeviceKind};
use crate::state::SharedAppState;
use std::collections::HashMap;
use std::sync::{Arc, OnceLock};
use tokio::sync::RwLock;

static DEVICE_MANAGER: OnceLock<Arc<DeviceManager>> = OnceLock::new();

/// The process's one device manager.
pub(crate) fn get_device_manager() -> &'static Arc<DeviceManager> {
    DEVICE_MANAGER.get_or_init(|| DeviceManager::new(crate::state::get_state().clone()))
}

#[derive(Debug, Clone)]
pub struct ReconnectConfig {
    /// Whether auto-reconnection is enabled
    pub enabled: bool,
    /// Maximum number of reconnection attempts (0 = unlimited)
    pub max_attempts: u32,
    /// Initial delay between reconnection attempts
    pub initial_delay_secs: u64,
    /// Maximum delay between reconnection attempts
    pub max_delay_secs: u64,
    /// Backoff multiplier for exponential backoff
    pub backoff_multiplier: f64,
}

/// How a device's heartbeat is run; one value per device type in
/// [`policy::policy`].
#[derive(Debug, Clone, Copy)]
pub struct HeartbeatConfig {
    /// Seconds between heartbeats while the device answers.
    pub base_interval_secs: u64,
    /// Longest interval the backoff grows to, in seconds.
    pub max_interval_secs: u64,
    /// Consecutive failed heartbeats before the device counts as lost.
    pub failure_threshold: u32,
    /// Interval growth per failed heartbeat; 1.0 keeps a fixed cadence.
    pub backoff_multiplier: f64,
    /// Whether a lost device is handed to the reconnection loop.
    pub auto_reconnect: bool,
    /// Whether crossing `failure_threshold` tears the device down (disconnect
    /// and reconnection loop) or only latches a `Degraded` "stale" status
    /// while the device stays connected and monitored.
    pub escalate_to_disconnect: bool,
}

impl Default for ReconnectConfig {
    fn default() -> Self {
        Self {
            enabled: true,
            max_attempts: 10,
            initial_delay_secs: 2,
            max_delay_secs: 60,
            backoff_multiplier: 1.5,
        }
    }
}

/// The tracking a mount held, for a reconnect to keep.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct HeldTracking {
    pub tracking: bool,
    /// The rate it tracked at, when known.
    pub rate: Option<crate::device::TrackingRate>,
    /// Whether it read at home, when it says.
    pub at_home: Option<bool>,
}

/// The camera state a reopen restores, from the camera's last good status
/// read and the gain and offset last set on it.
#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct HeldCameraState {
    pub cooler_on: Option<bool>,
    pub target_temp: Option<f64>,
    /// Shown in the restore's log line only: a reopen restores the
    /// set-point, and the camera's own loop sets the power.
    pub cooler_power: Option<f64>,
    pub gain: Option<i32>,
    pub offset: Option<i32>,
    /// When the cooler was last switched off, and the cooler it ran before:
    /// a disconnect that follows within moments switched it off for the
    /// disconnect, and the camera's next connect restores the cooler it ran.
    pub cooler_off: Option<(std::time::Instant, (bool, Option<f64>))>,
}

/// What a camera's reopen restores.
#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct HeldCamera {
    /// Last commanded cooler `(enabled, target_temp_c)`, recorded whenever
    /// `camera_set_cooler` succeeds. A reopen restores it ahead of what the
    /// last status read said (see `DeviceManager::restore_camera_state`).
    /// `None` until the cooler has been commanded at least once.
    pub desired_cooler: Option<(bool, Option<f64>)>,
    /// What the camera read back at its last good status read and the gain
    /// and offset last set on it.
    pub state: Option<HeldCameraState>,
}

/// What a mount's reconnect keeps.
#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct HeldMount {
    /// The tracking as it last read or was last commanded (see
    /// [`HeldTracking`]): what a reconnect keeps
    /// ([`DeviceManager::keep_mount_tracking`]). `None` until the mount has
    /// been read or commanded once.
    pub tracking: Option<HeldTracking>,
    /// The equatorial frame the driver declared at its last connect (ASCOM
    /// `EquatorialSystem`). `None` when it declared none Skotiq can use;
    /// [`DeviceManager::mount_frame`] then falls back to the driver type's
    /// frame.
    pub(crate) declared_frame: Option<epoch::MountFrame>,
}

/// The state a device holds across a reconnect, in the record of its kind.
/// Nothing is held until the first record for the device is written.
#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct HeldState {
    pub(crate) camera: Option<HeldCamera>,
    pub(crate) mount: Option<HeldMount>,
}

impl HeldState {
    pub fn camera(&self) -> Option<&HeldCamera> {
        self.camera.as_ref()
    }

    pub fn mount(&self) -> Option<&HeldMount> {
        self.mount.as_ref()
    }

    /// The camera record, started empty if this device holds none yet.
    pub fn camera_mut(&mut self) -> &mut HeldCamera {
        self.camera.get_or_insert_with(HeldCamera::default)
    }

    /// The mount record, started empty if this device holds none yet.
    pub fn mount_mut(&mut self) -> &mut HeldMount {
        self.mount.get_or_insert_with(HeldMount::default)
    }

    /// What a device followed to a new id takes over from its old id: each
    /// record the new id has not written yet. The mount's declared frame is
    /// the new connect's own.
    pub(crate) fn carry_from(&mut self, old: &Self) {
        if let Some(old) = old.camera {
            let camera = self.camera_mut();
            camera.desired_cooler = camera.desired_cooler.or(old.desired_cooler);
            camera.state = camera.state.or(old.state);
        }
        if let Some(old) = old.mount {
            let mount = self.mount_mut();
            mount.tracking = mount.tracking.or(old.tracking);
        }
    }
}

/// State of a managed device
#[derive(Debug, Clone)]
pub struct ManagedDevice {
    pub info: DeviceInfo,
    pub connection_state: ConnectionState,
    pub last_error: Option<String>,
    pub reconnect_attempts: u32,
    pub auto_reconnect: bool,
    /// Last successful communication timestamp (milliseconds since epoch)
    pub last_successful_comm: Option<i64>,
    /// When the heartbeat last held off its poll (a camera download on a
    /// shared USB bus, or an operation in flight) while the device was
    /// healthy at its last poll (milliseconds since epoch). A held-off poll
    /// is neither a success nor a failure; cleared by the next failure.
    pub heartbeat_deferred_at: Option<i64>,
    /// Whether heartbeat monitoring is active
    pub heartbeat_active: bool,
    /// What a reconnect of this device keeps: a camera's cooler, gain and
    /// offset, or a mount's tracking and declared frame.
    pub held: HeldState,
}

/// The Device Manager handles all device connections
pub struct DeviceManager {
    /// This manager, for the tasks it spawns (a device's heartbeat).
    me: std::sync::Weak<DeviceManager>,

    /// Application state for publishing events
    pub(crate) app_state: SharedAppState,

    /// Managed devices by their ID
    pub(crate) devices: RwLock<HashMap<String, ManagedDevice>>,

    /// Identity last OBSERVED from a live driver, keyed by device id.
    ///
    /// Written only after a successful connect, from what the driver itself
    /// reported — never from `device_info_from_id`, whose name is derived from
    /// the id string and would happily "confirm" a swapped camera. This is the
    /// baseline the next connect for the same id is checked against; see
    /// [`identity`].
    pub(crate) observed_identities: RwLock<HashMap<String, identity::DeviceIdentity>>,

    /// The model the caller that connects an id expects to find there, keyed
    /// by device id (a profile's saved camera name, or the device the user
    /// picked). Takes precedence over [`Self::observed_identities`], whose
    /// entry for an id describes whatever answered it last: after the bus
    /// re-enumerates, that is the device that moved away.
    pub(crate) expected_models: std::sync::Mutex<HashMap<String, String>>,

    reconnect_config: ReconnectConfig,

    /// The connected devices' handles.
    pub(crate) handles: handle::Handles,
    /// Each camera's exposure aborts, kept across its reopens.
    pub(crate) exposure_aborts: rig::camera::ExposureAbortRecords,

    /// Active INDI clients (key: "host:port")
    pub(crate) indi_clients: RwLock<HashMap<String, Arc<RwLock<skotiq_indi::IndiClient>>>>,

    /// Active heartbeat monitoring tasks (device_id -> join handle)
    heartbeat_tasks: RwLock<HashMap<String, tokio::task::JoinHandle<()>>>,

    /// Per-device cancellation tokens for in-flight reconnect attempts.
    ///
    /// The `reconnection_loop` (see `device_manager::connection`) sleeps for
    /// backoff and then issues a `connect_device_internal` call OUTSIDE the
    /// `devices` lock. If a user manually disconnects the device during that
    /// window, `disconnect_device` flips the token to `true` so the reconnect
    /// path bails before publishing a spurious `Connected` event.
    ///
    /// Lock ordering:
    ///   1. `devices`           (read or write)
    ///   2. `reconnect_cancel_tokens`  (read or write)
    ///
    /// Never hold `devices` while awaiting on a token; never hold a token-map
    /// lock across a sleep or a driver dispatch call.
    ///
    /// `disconnect_device` trips the token AFTER releasing the `devices` write
    /// lock (so the reconnect path can acquire it to bail), and the reconnect
    /// loop checks the token both during backoff and immediately after the
    /// driver dispatch returns so a late-arriving `Connected` event from a
    /// just-canceled attempt never reaches subscribers.
    pub(crate) reconnect_cancel_tokens: RwLock<HashMap<String, tokio::sync::watch::Sender<bool>>>,

    /// Device ids that currently have a long-running blocking operation in
    /// flight (e.g. a focuser move). While a device is in this set the
    /// heartbeat loop skips its poll, because a status read contended with the
    /// operation can block, queue behind the move on the single ASCOM STA
    /// thread, or be rejected by the driver — and must not be miscounted as a
    /// heartbeat failure that escalates to a spurious disconnect.
    ///
    /// A plain `std::sync::Mutex` (not a tokio lock) so the RAII
    /// [`OperationGuard`] can clear its entry from `Drop`, which cannot await.
    /// It is only ever held for the duration of a single insert/remove/contains
    /// and never across an `.await`, so it cannot deadlock with the async
    /// device locks.
    pub(crate) active_operations: Arc<std::sync::Mutex<std::collections::HashSet<String>>>,

    /// Number of camera exposure/download windows currently in flight across
    /// the whole rig.
    ///
    /// On shared-USB rigs (a ZWO EAF/EFW behind an ASI camera) the real cause
    /// of transient auxiliary read failures is the camera saturating the USB
    /// bus during frame download. While this counter is non-zero the heartbeat
    /// loop SKIPS polls for the device types that yield to camera USB
    /// ([`policy::DevicePolicy::yields_to_camera_usb`]) — the same skip path as a per-device
    /// active operation — so a status read that merely lost a race with the
    /// download is never miscounted as a heartbeat failure.
    ///
    /// A counter (not a bool) so concurrent/overlapping exposures across
    /// multiple cameras nest correctly: contention is "active" until the LAST
    /// exposure window closes. An [`AtomicUsize`] (not a mutex) because the
    /// RAII [`UsbContentionGuard`] decrements it from `Drop`, which cannot
    /// await, and the heartbeat loop only ever reads it.
    pub(crate) usb_contention: Arc<std::sync::atomic::AtomicUsize>,

    /// Commands in flight per device, and how many have started or ended; the
    /// backstop poll skips a device while one runs and does not report the
    /// change a command made (the command published it). See
    /// [`ops::backstop`].
    pub(crate) command_activity: ops::backstop::CommandActivity,

    /// The last sensor temperature and cooler power published per camera, so
    /// `CameraTemperatureChanged` goes out only when the reading changes.
    pub(crate) published_temperatures: ops::backstop::PublishedTemperatures,

    /// Whether each device's status reads are still succeeding; the heartbeat
    /// counts a run of failures as a failed poll. See [`read_health`].
    pub(crate) status_reads: read_health::StatusReadHealth,

    /// Cameras already told about a pixel size they do not report; the notice
    /// goes out once per camera per run. See `publish_unknown_pixel_size_notice`.
    pub(crate) pixel_size_notices: std::sync::Mutex<std::collections::HashSet<String>>,

    /// Cameras whose last light or flat frame had almost no signal, so the
    /// notice goes out when that starts and not again with every frame. See
    /// `note_frame_signal`.
    pub(crate) dim_frame_cameras: std::sync::Mutex<std::collections::HashSet<String>>,

    /// Captures still on a camera because their download failed. See
    /// `ops::camera::retained`.
    pub(crate) retained_captures:
        std::sync::Mutex<Vec<ops::camera::retained::RetainedCaptureRecord>>,

    /// The gain, offset and read mode stated for each camera (its profile's
    /// defaults). See `camera_state_frame_defaults`.
    pub(crate) stated_frame_defaults:
        std::sync::Mutex<HashMap<String, ops::camera::CameraFrameDefaults>>,

    /// (camera, read mode) pairs already told about as not listed.
    pub(crate) unlisted_read_mode_notices:
        std::sync::Mutex<std::collections::HashSet<(String, String)>>,

    /// What is kept of each device across its connections.
    pub(crate) sessions: device_reopen::DeviceSessions,
    /// Devices followed to another id: where each old id's device is now.
    pub(crate) moved: follow::MovedDevices,
    /// The last position of each focuser, wheel and rotator, for the
    /// connect check.
    pub(crate) positions: connect_check::positions::Positions,
}

/// RAII marker that keeps a device id in [`DeviceManager::active_operations`]
/// for as long as it is alive, clearing it on drop — including on early
/// return, error, or panic — so a marker can never leak and permanently
/// silence a device's heartbeat. Created via [`DeviceManager::begin_operation`].
pub(crate) struct OperationGuard {
    active: Arc<std::sync::Mutex<std::collections::HashSet<String>>>,
    device_id: String,
}

impl Drop for OperationGuard {
    fn drop(&mut self) {
        // Clearing past a poisoned lock: an entry left behind would hold the
        // device's heartbeat off forever.
        let mut set = match self.active.lock() {
            Ok(guard) => guard,
            Err(poisoned) => poisoned.into_inner(),
        };
        set.remove(&self.device_id);
    }
}

/// RAII marker that keeps the rig in a "USB contention" state (a camera is
/// exposing/downloading) for as long as it is alive, decrementing the
/// [`DeviceManager::usb_contention`] counter on drop — including on early
/// return, error, or panic — so the marker can never leak and permanently
/// silence the auxiliary heartbeats. Created via
/// [`DeviceManager::begin_usb_contention`].
pub(crate) struct UsbContentionGuard {
    counter: Arc<std::sync::atomic::AtomicUsize>,
}

impl Drop for UsbContentionGuard {
    fn drop(&mut self) {
        // `fetch_sub` wraps on underflow; that would only happen if a guard were
        // dropped twice, which the type system prevents (it is moved, not
        // cloned). Relaxed is sufficient: the heartbeat loop tolerates reading a
        // momentarily-stale value (it just polls one tick later or skips one
        // tick early), and there is no other memory we publish through this.
        self.counter
            .fetch_sub(1, std::sync::atomic::Ordering::Relaxed);
    }
}

impl DeviceManager {
    /// Mark the rig as being in a camera exposure/download window until the
    /// returned [`UsbContentionGuard`] is dropped. While the window is open the
    /// heartbeat loop skips polls for the device types that yield to camera USB
    /// ([`policy::DevicePolicy::yields_to_camera_usb`]) — see [`Self::is_usb_contended`]
    /// and `run_heartbeat_loop` — so a status read that merely lost a race with
    /// the frame download on a shared USB bus is not miscounted as a heartbeat
    /// failure. Hold the guard for the full exposure+download window via
    /// `let _contention = mgr.begin_usb_contention();`.
    pub(crate) fn begin_usb_contention(&self) -> UsbContentionGuard {
        self.usb_contention
            .fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        UsbContentionGuard {
            counter: self.usb_contention.clone(),
        }
    }

    /// Whether at least one camera exposure/download window is currently open
    /// (the rig is contending for shared USB bandwidth). The heartbeat loop
    /// consults this for the auxiliary device types so a contended status read
    /// is not counted as a failure.
    pub(crate) fn is_usb_contended(&self) -> bool {
        self.usb_contention
            .load(std::sync::atomic::Ordering::Relaxed)
            > 0
    }

    /// Mark `device_id` as having a blocking operation in flight until the
    /// returned [`OperationGuard`] is dropped. The heartbeat loop skips its
    /// poll for a device with an active operation (see `run_heartbeat_loop`),
    /// so a status read merely contended with the operation is not counted as a
    /// heartbeat failure. Hold the returned guard for the full duration of the
    /// operation (e.g. a focuser move) via `let _op = self.begin_operation(id);`.
    pub(crate) fn begin_operation(&self, device_id: &str) -> OperationGuard {
        let mut set = match self.active_operations.lock() {
            Ok(guard) => guard,
            Err(poisoned) => poisoned.into_inner(),
        };
        set.insert(device_id.to_string());
        drop(set);
        OperationGuard {
            active: self.active_operations.clone(),
            device_id: device_id.to_string(),
        }
    }

    /// Whether a blocking operation (e.g. a focuser move) is currently in
    /// flight for `device_id`. A poisoned lock is treated as "no active
    /// operation" so a panic elsewhere can never wedge the heartbeat into
    /// skipping forever.
    pub(crate) fn is_operation_active(&self, device_id: &str) -> bool {
        self.active_operations
            .lock()
            .map(|set| set.contains(device_id))
            .unwrap_or(false)
    }
}

impl DeviceManager {
    pub fn new(app_state: SharedAppState) -> Arc<Self> {
        let manager = Self::without_reconnection(app_state);
        // A test process shares one data root across its tests; their
        // managers keep positions in memory.
        if cfg!(not(test)) {
            manager.positions.keep_under_data_root();
        }

        let manager_clone = Arc::clone(&manager);
        if let Ok(runtime) = crate::ensure_runtime() {
            runtime.handle().spawn(async move {
                manager_clone.reconnection_loop().await;
            });
        } else {
            tracing::error!("Cannot start reconnection loop: runtime initialization failed");
        }

        manager
    }

    /// A manager with no reconnection task running.
    pub(crate) fn without_reconnection(app_state: SharedAppState) -> Arc<Self> {
        Arc::new_cyclic(|me| Self {
            me: me.clone(),
            app_state,
            devices: RwLock::new(HashMap::new()),
            observed_identities: RwLock::new(HashMap::new()),
            expected_models: Default::default(),
            reconnect_config: ReconnectConfig::default(),
            handles: Default::default(),
            exposure_aborts: Default::default(),
            indi_clients: RwLock::new(HashMap::new()),
            heartbeat_tasks: RwLock::new(HashMap::new()),
            reconnect_cancel_tokens: RwLock::new(HashMap::new()),
            active_operations: Arc::new(std::sync::Mutex::new(std::collections::HashSet::new())),
            usb_contention: Arc::new(std::sync::atomic::AtomicUsize::new(0)),
            command_activity: Default::default(),
            published_temperatures: Default::default(),
            status_reads: Default::default(),
            pixel_size_notices: Default::default(),
            dim_frame_cameras: Default::default(),
            retained_captures: Default::default(),
            stated_frame_defaults: Default::default(),
            unlisted_read_mode_notices: Default::default(),
            sessions: Default::default(),
            moved: Default::default(),
            positions: Default::default(),
        })
    }

    /// Get devices by type, in [`listing_order`].
    pub async fn get_devices_by_type(&self, device_type: DeviceKind) -> Vec<ManagedDevice> {
        let devices = self.devices.read().await;
        let mut of_type: Vec<ManagedDevice> = devices
            .values()
            .filter(|d| d.info.device_type == device_type)
            .cloned()
            .collect();
        of_type.sort_by(|a, b| listing_order(&a.info, &b.info));
        of_type
    }

    pub async fn get_device(&self, device_id: &str) -> Option<ManagedDevice> {
        let devices = self.devices.read().await;
        devices.get(device_id).cloned()
    }

    /// The frame a registered mount takes and reports equatorial coordinates
    /// in; `None` for an id that is not registered.
    pub(crate) async fn mount_frame(&self, device_id: &str) -> Option<epoch::MountFrame> {
        let devices = self.devices.read().await;
        devices.get(device_id).map(|device| {
            device
                .held
                .mount()
                .and_then(|mount| mount.declared_frame)
                .unwrap_or_else(|| epoch::MountFrame::for_driver(device.info.driver_type))
        })
    }

    /// Records the frame a mount's driver declared at connect, from its ASCOM
    /// `EquatorialSystem` read.
    pub(crate) async fn record_declared_mount_frame<E: std::fmt::Display>(
        &self,
        device_id: &str,
        equatorial_system: Result<i32, E>,
    ) {
        let declared = match equatorial_system {
            Ok(value) => {
                let frame = epoch::MountFrame::from_equatorial_system(value);
                match frame {
                    Some(frame) => tracing::info!(
                        "Mount {device_id} takes and reports {frame} (EquatorialSystem {value})"
                    ),
                    None => tracing::warn!(
                        "Mount {device_id} reports EquatorialSystem {value}, which names no \
                         frame Skotiq converts to; sending it coordinates of date"
                    ),
                }
                frame
            }
            Err(error) => {
                tracing::info!(
                    "Mount {device_id} did not report its EquatorialSystem ({error}); \
                     sending it coordinates of date"
                );
                None
            }
        };
        if let Some(device) = self.devices.write().await.get_mut(device_id) {
            device.held.mount_mut().declared_frame = declared;
        }
    }

    /// Whether a device is connected. An id that is not registered is not
    /// connected: a third answer would only be mapped back to "not connected"
    /// by every caller.
    pub async fn is_connected(&self, device_id: &str) -> bool {
        let devices = self.devices.read().await;
        devices
            .get(device_id)
            .map(|d| d.connection_state == ConnectionState::Connected)
            .unwrap_or(false)
    }

    /// Whether a device of the given type and id is in the `Connected` state.
    pub async fn is_device_connected(&self, device_type: DeviceKind, device_id: &str) -> bool {
        let devices = self.devices.read().await;
        devices
            .get(device_id)
            .map(|d| {
                d.info.device_type == device_type
                    && d.connection_state == ConnectionState::Connected
            })
            .unwrap_or(false)
    }

    /// The connected device of a type that comes first in [`listing_order`]
    /// (live `DeviceManager` registry). A device a reopen is closing and
    /// opening counts: for that moment its state reads disconnected, and a
    /// role must not pass to another device (a second safety monitor, the
    /// guide camera) for it.
    pub async fn first_connected_device_id(&self, device_type: DeviceKind) -> Option<String> {
        let devices = self.devices.read().await;
        devices
            .values()
            .filter(|d| {
                d.info.device_type == device_type
                    && (d.connection_state == ConnectionState::Connected
                        || self.is_reopening(&d.info.id))
            })
            .map(|d| d.info.id.clone())
            .min()
    }

    /// Connected devices for FFI / Dart (`api_get_connected_devices` source of
    /// truth), in [`listing_order`].
    pub async fn get_connected_device_infos(&self) -> Vec<DeviceInfo> {
        let devices = self.devices.read().await;
        let mut connected: Vec<DeviceInfo> = devices
            .values()
            .filter(|d| d.connection_state == ConnectionState::Connected)
            .map(|d| d.info.clone())
            .collect();
        connected.sort_by(listing_order);
        connected
    }
}

/// The order devices are listed in: by kind, in [`DeviceKind`] declaration
/// order, then by id.
///
/// The registry is a hash map, so its own iteration order differs from one
/// process to the next. Without this the same rig lists its devices in a
/// different order after every restart, and "the first connected camera" is
/// whichever of two the hasher happened to put first.
fn listing_order(a: &DeviceInfo, b: &DeviceInfo) -> std::cmp::Ordering {
    (a.device_type as u8)
        .cmp(&(b.device_type as u8))
        .then_with(|| a.id.cmp(&b.id))
}

#[cfg(test)]
mod tests;
