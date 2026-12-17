//! PHD2, reached over its JSON-RPC event socket. The PHD2 half of
//! [`super::Guider`], plus what only PHD2 has: its guide algorithm settings,
//! its calibration store, its exposure and its profile.

use super::{stop_reason, GuideStarImage, GuiderCalibration, GuiderStatus};
use crate::device::{DeviceInfo, DeviceKind, DriverType};
use crate::device_manager::get_device_manager;
use crate::error::{ErrorKind, SkotiqError};
use crate::event::equipment::EventSeverity;
use crate::event::guiding::GuidingEvent;
use crate::guider::GuiderActivity;
use crate::state::get_state;
use skotiq_sequencer::guide_insights::GuideTrends;
use std::sync::Arc;
use std::time::Duration;
use tokio::sync::RwLock;

mod link;
mod watch;

use link::LINK;

/// The event for PHD2's SettleDone. A failed settle (non-zero status) must
/// not masquerade as a clean "Settled" event, and it is not a lost star
/// either: PHD2 reports a settle that ran out of time while it still holds
/// the star. PHD2's SettleDone carries no RMS, so the event states none
/// (it read "Guiding settled · RMS 0.00" right after guiding started).
fn settle_done_event(status: i32, error: &str) -> GuidingEvent {
    if status == 0 {
        return GuidingEvent::Settled { rms: None };
    }
    GuidingEvent::SettleTimedOut {
        error: if error.is_empty() {
            "the guider did not settle in time".to_string()
        } else {
            error.to_string()
        },
    }
}

/// Tell the operator about PHD2's guiding through the notification channel.
fn publish_guiding_notice(message: String) {
    get_state().publish_event(crate::event::bus::SkotiqEvent::new(
        EventSeverity::Warning,
        crate::event::equipment::EventCategory::System,
        crate::event::bus::EventPayload::System(crate::event::system::SystemEvent::Notification {
            title: "Guiding".to_string(),
            message,
            level: "warning".to_string(),
            explicit_transports: None,
        }),
    ));
}

/// Whether a PHD2 alert says its camera or mount dropped.
fn alert_says_equipment_dropped(message: &str) -> bool {
    let message = message.to_ascii_lowercase();
    message.contains("disconnect")
}

/// [`reconnect_equipment`] on the bridge runtime, for PHD2's event thread.
fn reconnect_equipment_in_background(reason: &'static str) {
    match crate::ensure_runtime() {
        Ok(runtime) => {
            runtime.spawn(async move {
                if let Err(e) = reconnect_equipment(reason).await {
                    tracing::warn!("[GUIDING] Reconnecting PHD2's equipment failed: {e}");
                }
            });
        }
        Err(e) => tracing::warn!("[GUIDING] Could not reconnect PHD2's equipment: {e}"),
    }
}

/// Disconnect and reconnect PHD2's camera and mount, the way the operator
/// does in PHD2's Connect Equipment dialog. PHD2 keeps a link that went
/// stale when the hub or power box behind it dropped (every guide pulse
/// failed until the equipment was reconnected). Guiding
/// stops for it; a run that was guiding sees its guiding stop and its
/// guide-star recovery starts guiding again on a fresh star and settles
/// before the next frame. One reconnect runs at a time.
pub(crate) async fn reconnect_equipment(reason: &str) -> Result<(), SkotiqError> {
    if !LINK.begin_equipment_reconnect() {
        return Ok(());
    }
    let result = async {
        tracing::warn!("[GUIDING] Reconnecting PHD2's camera and mount: {reason}");
        stop_guiding().await?;
        {
            let mut client = phd2_client().await?;
            client.set_connected(false).map_err(|e| {
                SkotiqError::operation_failed(format!("PHD2 did not disconnect its equipment: {e}"))
            })?;
            client.set_connected(true).map_err(|e| {
                SkotiqError::operation_failed(format!("PHD2 did not reconnect its equipment: {e}"))
            })?;
        }
        let connected = phd2_client()
            .await?
            .get_connected()
            .map_err(|e| SkotiqError::operation_failed(e.into()))?;
        if !connected {
            return Err(SkotiqError::operation_failed(
                "PHD2 says its equipment is still not connected".to_string(),
            ));
        }
        publish_guiding_notice(format!(
            "PHD2's camera and mount were reconnected because {reason}."
        ));
        Ok(())
    }
    .await;
    LINK.end_equipment_reconnect();
    result
}

/// After a device came or went on the bus: when PHD2 is connected and says
/// its equipment is not, reconnect it.
pub(crate) async fn check_equipment_after_bus_change() {
    let connected = match phd2_client().await {
        Ok(mut client) => client.get_connected(),
        Err(_) => return,
    };
    if connected == Ok(false) {
        if let Err(e) = reconnect_equipment("its equipment dropped off the bus").await {
            tracing::warn!("[GUIDING] Reconnecting PHD2's equipment failed: {e}");
        }
    }
}

/// Turn PHD2's `get_pixel_scale` answer into a scale the UI can convert with.
///
/// PHD2 answers JSON null when its profile has no focal length or pixel size,
/// which the client reports as an error; a zero or negative number is no scale
/// either. Both read as unknown.
fn known_pixel_scale(reply: Result<f64, skotiq_phd2::Phd2Error>) -> Option<f64> {
    reply.ok().filter(|scale| scale.is_finite() && *scale > 0.0)
}

/// PHD2's device id. PHD2 is listed in two registries that join on it: the
/// client slot below ("can an RPC be sent now") and the device registries
/// ("is a guider connected"). The Dart side spells the same value
/// `kPhd2CanonicalId` (`packages/skotiq_core/lib/src/utils/device_id.dart`).
pub(crate) const DEVICE_ID: &str = "phd2_guider";

/// Whether `device_id` names PHD2, in any spelling a saved profile may hold.
pub(crate) fn is_device_id(device_id: &str) -> bool {
    device_id == DEVICE_ID
        || device_id == "phd2"
        || device_id.starts_with("phd2:")
        || device_id.starts_with("phd2://")
}

/// The state [`status`] reports for a connected PHD2 that did not
/// answer in time.
pub(crate) const PHD2_NOT_RESPONDING: &str = "NotResponding";

fn client_slot() -> &'static Arc<RwLock<Option<skotiq_phd2::Phd2Client>>> {
    LINK.client()
}

/// Whether a PHD2 client is held and its socket is open.
pub(crate) async fn is_connected() -> bool {
    client_slot()
        .read()
        .await
        .as_ref()
        .is_some_and(|client| client.is_connected())
}

/// The live client under the slot's write lock, or `NotConnected("PHD2")`.
/// The guard holds the lock while it lives; drop it before a long wait so
/// status reads and a stop are not stalled (see [`dither`]).
async fn phd2_client(
) -> Result<tokio::sync::RwLockMappedWriteGuard<'static, skotiq_phd2::Phd2Client>, SkotiqError> {
    let storage = client_slot().write().await;
    tokio::sync::RwLockWriteGuard::try_map(storage, |slot| slot.as_mut())
        .map_err(|_| SkotiqError::not_connected("PHD2".to_string()))
}

/// Waits between attempts to reach a PHD2 whose socket closed. Short first
/// (PHD2 restarting), then once a minute for as long as it takes: a PHD2
/// someone restarts by hand, or one waiting on its own equipment, can be
/// minutes away, and nobody may be watching.
const RECONNECT_DELAYS: [Duration; 6] = [
    Duration::from_secs(2),
    Duration::from_secs(5),
    Duration::from_secs(10),
    Duration::from_secs(20),
    Duration::from_secs(30),
    Duration::from_secs(60),
];

fn reconnect_delay(attempt: usize) -> Duration {
    RECONNECT_DELAYS[attempt.min(RECONNECT_DELAYS.len() - 1)]
}

/// [`reconnect_server`] on the bridge runtime, for PHD2's reader thread.
fn reconnect_server_in_background(client_epoch: u64) {
    match crate::ensure_runtime() {
        Ok(runtime) => {
            runtime.spawn(reconnect_server(client_epoch));
        }
        Err(e) => tracing::warn!("[GUIDING] Could not reconnect to PHD2: {e}"),
    }
}

/// PHD2's socket closed without the app asking (PHD2 quit, crashed or was
/// restarted): stop listing it as the connected guider, then connect to it
/// again, with backoff, until it answers or the app connects or disconnects
/// PHD2 itself. This is the guider's share of the rule every device follows
/// (`device_manager::device_reopen`): it comes back without anyone touching
/// it. During a run a local PHD2 that is no longer running is started again
/// ([`reconnect_launch`]). A run that was guiding sees guiding stop, and its
/// guide-star recovery starts guiding again once PHD2 answers.
async fn reconnect_server(client_epoch: u64) {
    // Only the current client's loss, and only once.
    if !LINK.claim_recovery(client_epoch) {
        return;
    }
    let link_generation = LINK.generation();
    let endpoint = LINK.endpoint();
    let Some((host, port)) = endpoint else {
        return;
    };
    tracing::warn!("[GUIDING] PHD2 at {host}:{port} closed its connection; connecting to it again");
    {
        let mut storage = client_slot().write().await;
        // The app connected or disconnected PHD2 since the loss: that is
        // the link now, and nothing here may touch it.
        if !LINK.unchanged(client_epoch, link_generation) {
            return;
        }
        if let Some(mut dead) = storage.take() {
            dead.disconnect();
        }
    }
    get_device_manager().unregister_device(DEVICE_ID).await;

    let mut attempt = 0;
    loop {
        tokio::time::sleep(reconnect_delay(attempt)).await;
        if LINK.generation() != link_generation {
            break;
        }
        attempt += 1;
        let launch = reconnect_launch(crate::sequence_run::run_is_active(), &host);
        match bring_back(launch, Some((host.clone(), port))).await {
            Ok(()) => {
                tracing::info!("[GUIDING] Reconnected to PHD2 after {attempt} attempt(s)");
                publish_guiding_notice(
                    "PHD2 closed its connection and was connected again.".to_string(),
                );
                break;
            }
            Err(e) => {
                tracing::debug!("[GUIDING] PHD2 reconnect attempt {attempt} failed: {e}");
                if attempt == RECONNECT_DELAYS.len() {
                    tracing::warn!(
                        "[GUIDING] PHD2 still does not answer at {host}:{port}; trying again \
                         every {} s",
                        reconnect_delay(attempt).as_secs()
                    );
                }
            }
        }
    }
}

/// Whether the reconnect after PHD2's socket closed may start PHD2 again:
/// only while a run is active, so a PHD2 that crashed mid-night comes back
/// and the run's guide-star recovery can guide again, and only when PHD2 runs
/// on this computer. Outside a run a PHD2 the operator closed stays closed.
fn reconnect_launch(run_active: bool, host: &str) -> Launch {
    let local = matches!(
        skotiq_phd2::normalize_phd2_tcp_host(host).as_str(),
        "127.0.0.1"
    );
    if run_active && local {
        Launch::IfNotRunning
    } else {
        Launch::Never
    }
}

/// Whether bringing PHD2 back may start the PHD2 program.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Launch {
    IfNotRunning,
    Never,
}

/// The PHD2 program the operator configured; `None` starts the installed
/// one.
static PROGRAM: std::sync::Mutex<Option<std::path::PathBuf>> = std::sync::Mutex::new(None);

/// PHD2's guide steps since the socket opened, reduced to the trends a run
/// judges (`skotiq_sequencer::guide_insights`).
static TRENDS: std::sync::Mutex<Option<GuideTrends>> = std::sync::Mutex::new(None);

fn with_trends<R>(f: impl FnOnce(&mut GuideTrends) -> R) -> R {
    let mut trends = TRENDS
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    f(trends.get_or_insert_with(GuideTrends::new))
}

/// Count one of PHD2's events in the guide trends.
fn feed_trends(event: &skotiq_phd2::Phd2Event, at_secs: f64) {
    use skotiq_phd2::Phd2Event;
    use skotiq_sequencer::guide_insights::{GuidePulse, GuideStepSample};
    match event {
        Phd2Event::GuideStep(frame) => with_trends(|t| {
            t.guide_step(GuideStepSample {
                at_secs,
                ra_px: frame.ra_distance,
                dec_px: frame.dec_distance,
                ra_pulse: GuidePulse::from_phd2(frame.ra_duration.into(), &frame.ra_direction),
                dec_pulse: GuidePulse::from_phd2(frame.dec_duration.into(), &frame.dec_direction),
            })
        }),
        Phd2Event::Dithered { .. } => with_trends(GuideTrends::dithered),
        Phd2Event::SettleBegin => with_trends(GuideTrends::settle_began),
        Phd2Event::SettleDone { .. } => with_trends(GuideTrends::settle_done),
        _ => {}
    }
}

/// What PHD2's guide steps show; `None` before the first event.
pub(crate) fn guide_trends() -> Option<skotiq_sequencer::guide_insights::GuideTrendsSnapshot> {
    TRENDS
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .as_ref()
        .map(GuideTrends::snapshot)
}

/// Record the PHD2 program the operator configured, for every later start of
/// PHD2 (the app's connect and the reconnect during a run).
pub(crate) fn use_program(program: Option<String>) {
    let program = program
        .map(|path| path.trim().to_string())
        .filter(|path| !path.is_empty())
        .map(std::path::PathBuf::from);
    *PROGRAM
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner()) = program;
}

/// Start PHD2: the configured program, or the installed one.
pub(crate) fn start_program() -> Result<(), String> {
    let program = PROGRAM
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .clone();
    skotiq_phd2::launch_phd2(program.as_deref())
}

/// Bring PHD2 back: start the program when `launch` allows it and it is not
/// running, wait up to 10 s for it to start, then, given an endpoint,
/// connect to it and list it as the connected guider. The app's connect
/// launches; the reconnect after a lost socket launches only during a run
/// ([`reconnect_launch`]).
pub(crate) async fn bring_back(
    launch: Launch,
    endpoint: Option<(String, u16)>,
) -> Result<(), String> {
    if launch == Launch::IfNotRunning && !skotiq_phd2::is_phd2_running() {
        tracing::info!("PHD2 not running, attempting to launch...");
        if let Err(e) = start_program() {
            tracing::error!("Failed to launch PHD2: {}", e);
            return Err(format!("Failed to launch PHD2: {}", e));
        }

        tracing::info!("Waiting for PHD2 to start...");
        let mut started = false;
        for _ in 0..20 {
            tokio::time::sleep(Duration::from_millis(500)).await;
            if skotiq_phd2::is_phd2_running() {
                started = true;
                break;
            }
        }
        if !started {
            return Err("Timed out waiting for PHD2 to start".to_string());
        }
    }
    match endpoint {
        Some((host, port)) => connect_endpoint(host, port)
            .await
            .map_err(|e| e.to_string()),
        None => Ok(()),
    }
}

/// Connect to PHD2 and list it as the connected guider.
pub(crate) async fn connect(host: Option<String>, port: Option<u16>) -> Result<(), SkotiqError> {
    // Why: localhost + PHD2 default port 4400 are the
    // documented PHD2 defaults from the PHD2 EventMonitoring wiki and the
    // Skotiq PHD2-settings UI placeholder values.
    let host =
        skotiq_phd2::normalize_phd2_tcp_host(&host.unwrap_or_else(|| "127.0.0.1".to_string()));
    let port = port.unwrap_or(skotiq_phd2::PHD2_DEFAULT_PORT);

    LINK.new_generation();
    connect_endpoint(host, port).await
}

/// Open the socket to PHD2 at `host`:`port` and list it as the connected
/// guider. A loss of the socket this opens starts [`reconnect_server`].
async fn connect_endpoint(host: String, port: u16) -> Result<(), SkotiqError> {
    tracing::info!("Connecting to PHD2 at {}:{}", host, port);
    let client_epoch = LINK.open_client(&host, port);

    {
        let mut storage = client_slot().write().await;
        if let Some(mut existing) = storage.take() {
            existing.disconnect();
        }
    }

    let mut client = skotiq_phd2::Phd2Client::new(&host, port);
    *TRENDS
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner()) = None;

    // Set up event callback to forward PHD2 events to the main event stream.
    // This callback runs on the PHD2 reader std::thread, NOT on the tokio runtime.
    // It publishes to the broadcast channel which is picked up by api_event_stream.
    let watch = std::sync::Mutex::new(watch::Phd2Watch::default());
    client.set_event_callback(move |event| {
        let mut watch = watch
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let subscriber_count = get_state().event_bus.subscriber_count();
        // Per-event plumbing trace — fires on every looping frame (~1 Hz), so
        // keep it at debug to avoid flooding the log during normal guiding.
        tracing::debug!(
            "PHD2 event callback received: {:?} (event bus subscribers: {})",
            std::mem::discriminant(&event),
            subscriber_count
        );
        let event_at = match &event {
            skotiq_phd2::Phd2Event::GuideStep(frame) if frame.timestamp > 0.0 => frame.timestamp,
            _ => chrono::Utc::now().timestamp_millis() as f64 / 1000.0,
        };
        feed_trends(&event, event_at);

        let guiding_event = match event {
            skotiq_phd2::Phd2Event::GuideStep(ref frame) => {
                tracing::debug!(
                    "PHD2 GuideStep: RA={:.3}, Dec={:.3}, SNR={:.1}",
                    frame.ra_distance,
                    frame.dec_distance,
                    frame.snr
                );
                let event_id = get_state().publish_guiding_event(
                    GuidingEvent::Correction {
                        ra: frame.ra_distance,
                        dec: frame.dec_distance,
                        ra_raw: frame.ra_distance,
                        dec_raw: frame.dec_distance,
                    },
                    EventSeverity::Info,
                );
                tracing::debug!("PHD2: Published Correction event (id={})", event_id);
                // Also forward guide stats (SNR and star mass)
                let stats_id = get_state().publish_guiding_event(
                    GuidingEvent::GuideStats {
                        snr: frame.snr,
                        star_mass: frame.star_mass,
                    },
                    EventSeverity::Info,
                );
                tracing::debug!("PHD2: Published GuideStats event (id={})", stats_id);
                let at = if frame.timestamp > 0.0 {
                    frame.timestamp
                } else {
                    chrono::Utc::now().timestamp_millis() as f64 / 1000.0
                };
                if let Some(message) = watch.observe_step(frame, at) {
                    tracing::warn!("[GUIDING] {}", message);
                    publish_guiding_notice(message);
                    reconnect_equipment_in_background(
                        "its guide pulses were not reaching the mount",
                    );
                }
                return;
            }
            skotiq_phd2::Phd2Event::StateChanged(state) => {
                // PHD2 re-emits its state on every looping frame, so this would
                // log "Looping" once a second. The meaningful transitions are
                // surfaced to the UI as GuidingEvents; keep the raw log at debug.
                tracing::debug!("PHD2 state changed: {:?}", state);
                watch.observe_state(&state);
                match state {
                    skotiq_phd2::Phd2State::Guiding => GuidingEvent::GuidingStarted,
                    skotiq_phd2::Phd2State::Connected => GuidingEvent::GuidingStopped,
                    skotiq_phd2::Phd2State::Disconnected => GuidingEvent::Disconnected,
                    skotiq_phd2::Phd2State::Paused => GuidingEvent::Paused,
                    skotiq_phd2::Phd2State::LostLock => GuidingEvent::LostStar,
                    skotiq_phd2::Phd2State::Looping => GuidingEvent::Looping,
                    skotiq_phd2::Phd2State::Calibrating => GuidingEvent::Calibrating,
                    skotiq_phd2::Phd2State::Settling => GuidingEvent::Settling,
                    // Why: PHD2 occasionally introduces new app-states; we
                    // forward the raw name as a generic `Disconnected` event
                    // (the safest superset for sequencer logic) but the
                    // warning is already emitted upstream in
                    // `parse_phd2_app_state`. Surfacing the literal string in
                    // the GuidingEvent stream would require extending the
                    // FFI enum, which is out of scope here.
                    skotiq_phd2::Phd2State::Unknown(raw) => {
                        tracing::warn!(
                            "PHD2: unrecognized state {:?} bubbled into bridge — \
                             treating as Disconnected for guiding-event mapping",
                            raw
                        );
                        GuidingEvent::Disconnected
                    }
                }
            }
            skotiq_phd2::Phd2Event::StarLost if watch.holds_guide_star() => GuidingEvent::LostStar,
            skotiq_phd2::Phd2Event::StarLost => {
                tracing::debug!(
                    "PHD2 reported a lost star while not guiding; no guide star was lost"
                );
                return;
            }
            skotiq_phd2::Phd2Event::StarSelected { x, y } => GuidingEvent::StarSelected { x, y },
            skotiq_phd2::Phd2Event::SettleBegin => GuidingEvent::Settling,
            skotiq_phd2::Phd2Event::Dithered { dx, dy } => GuidingEvent::DitherStarted {
                pixels: dx.hypot(dy),
            },
            skotiq_phd2::Phd2Event::SettleDone {
                status,
                ref error,
                total_frames: _,
                dropped_frames: _,
            } => {
                // The dither path waits on SettleDone explicitly (see
                // `dither`); this stream mapping is for UI/telemetry.
                if status != 0 {
                    tracing::warn!(
                        "PHD2: settle failed (status {}): {}",
                        status,
                        if error.is_empty() { "no detail" } else { error }
                    );
                }
                settle_done_event(status, error)
            }
            skotiq_phd2::Phd2Event::CalibrationComplete => {
                tracing::info!("PHD2: Calibration complete");
                GuidingEvent::CalibrationComplete
            }
            skotiq_phd2::Phd2Event::Disconnected => {
                watch.observe_state(&skotiq_phd2::Phd2State::Disconnected);
                reconnect_server_in_background(client_epoch);
                GuidingEvent::Disconnected
            }
            skotiq_phd2::Phd2Event::Alert {
                message,
                alert_type,
            } => {
                tracing::warn!("PHD2 Alert [{}]: {}", alert_type, message);
                if alert_says_equipment_dropped(&message) {
                    reconnect_equipment_in_background("it reported its equipment disconnected");
                }
                return; // Alerts are not forwarded as GuidingEvent
            }
            skotiq_phd2::Phd2Event::Error(msg) => {
                tracing::error!("PHD2 Error: {}", msg);
                return; // Errors are not forwarded as GuidingEvent
            }
        };

        let severity = match &guiding_event {
            GuidingEvent::LostStar
            | GuidingEvent::Disconnected
            | GuidingEvent::SettleTimedOut { .. } => EventSeverity::Warning,
            _ => EventSeverity::Info,
        };

        let event_id = get_state().publish_guiding_event(guiding_event.clone(), severity);
        tracing::debug!(
            "PHD2: Published {:?} to event bus (event_id={}, subscribers={})",
            guiding_event,
            event_id,
            subscriber_count
        );
    });

    client
        .connect()
        .map_err(|e| SkotiqError::connection_failed(DEVICE_ID, format!("PHD2: {}", e)))?;

    client
        .wait_until_ready(Duration::from_secs(10))
        .map_err(|e| {
            client.disconnect();
            SkotiqError::connection_failed(DEVICE_ID, format!("PHD2: {}", e))
        })?;

    let mut storage = client_slot().write().await;
    *storage = Some(client);

    // PHD2 owns its own socket (opened above), so it registers as
    // already-connected rather than going through `connect_device`.
    let phd2_device_info = DeviceInfo {
        id: DEVICE_ID.to_string(),
        name: "PHD2".to_string(),
        device_type: DeviceKind::Guider,
        driver_type: DriverType::Native,
        description: format!("PHD2 Guiding at {}:{}", host, port),
        driver_version: String::new(),
        serial_number: None,
        unique_id: None,
        display_name: "PHD2 Guiding".to_string(),
    };
    get_device_manager()
        .register_connected_guider(phd2_device_info, super::Guider::Phd2)
        .await;

    get_state().publish_guiding_event(GuidingEvent::Connected, EventSeverity::Info);

    Ok(())
}

pub(crate) async fn disconnect() -> Result<(), SkotiqError> {
    LINK.new_generation();
    LINK.stop();
    let mut storage = client_slot().write().await;
    if let Some(mut client) = storage.take() {
        client.disconnect();
    }

    // `unregister_device` (a plain map removal), never `disconnect_device`,
    // which routes PHD2 ids back here and would recurse.
    get_device_manager().unregister_device(DEVICE_ID).await;

    get_state().publish_guiding_event(GuidingEvent::Disconnected, EventSeverity::Info);

    Ok(())
}

/// How long a start waits for calibration on top of its settle. PHD2 starts
/// the settle clock only after calibration, and a calibration of both axes
/// with backlash clearing takes several minutes on a long-focal-length rig.
const CALIBRATION_ALLOWANCE: Duration = Duration::from_secs(600);

/// The guide exposure assumed when PHD2 does not answer `get_exposure`. It
/// only sizes timeouts, so it errs long.
const FALLBACK_GUIDE_EXPOSURE: Duration = Duration::from_secs(5);

/// How long past one guide exposure PHD2 may take to end a capture it was
/// asked to stop: the download and a guide pulse of up to a few seconds.
const STOP_GRACE: Duration = Duration::from_secs(15);

/// PHD2's guide exposure, or [`FALLBACK_GUIDE_EXPOSURE`] when it does not
/// answer. A slow PHD2 is not a reason to give up on guiding.
async fn guide_exposure() -> Result<Duration, SkotiqError> {
    let reply = phd2_client().await?.get_exposure();
    Ok(match reply {
        Ok(ms) if ms > 0 => Duration::from_millis(u64::from(ms)),
        Ok(_) => FALLBACK_GUIDE_EXPOSURE,
        Err(e) => {
            tracing::warn!(
                "PHD2 did not report its guide exposure ({e}); assuming {} s",
                FALLBACK_GUIDE_EXPOSURE.as_secs()
            );
            FALLBACK_GUIDE_EXPOSURE
        }
    })
}

/// Stop PHD2's capture and wait until PHD2 reports "Stopped". Ok(false)
/// when it was still capturing after one exposure and [`STOP_GRACE`].
///
/// `stop_capture` returns as soon as PHD2 has the request, while its worker
/// is still inside a guide pulse or an exposure. Until that ends PHD2 keeps
/// the earlier guide's settle open and refuses a new `guide`, and a looping
/// frame from the old capture can still arrive.
async fn stop_capture_and_wait(exposure: Duration) -> Result<bool, SkotiqError> {
    phd2_client()
        .await?
        .stop_capture()
        .map_err(|e| SkotiqError::operation_failed(format!("Failed to stop PHD2 capture: {e}")))?;
    let deadline = tokio::time::Instant::now() + exposure + STOP_GRACE;
    loop {
        let state = {
            let mut client = phd2_client().await?;
            if !client.is_connected() {
                return Err(SkotiqError::not_connected("PHD2".into()));
            }
            client.get_app_state_name()
        };
        if matches!(state.as_deref(), Ok("Stopped")) {
            return Ok(true);
        }
        if tokio::time::Instant::now() >= deadline {
            tracing::warn!(
                "[GUIDING] PHD2 was still capturing {} s after it was asked to stop ({})",
                (exposure + STOP_GRACE).as_secs(),
                state.unwrap_or_else(String::from)
            );
            return Ok(false);
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
}

/// [`stop_capture_and_wait`] for a caller that must not go on while PHD2 is
/// still capturing.
async fn stop_capture_completely(exposure: Duration) -> Result<(), SkotiqError> {
    if stop_capture_and_wait(exposure).await? {
        Ok(())
    } else {
        Err(SkotiqError::operation_failed(
            "PHD2 did not stop its capture".to_string(),
        ))
    }
}

/// Wait for the settle `waiter` tracks without blocking a thread, so the
/// wait ends when its future is dropped, when guiding is stopped, or when
/// PHD2 reports the settle. Time PHD2 spends calibrating does not count
/// against `settle_wait`, up to [`CALIBRATION_ALLOWANCE`].
async fn await_settle(
    waiter: skotiq_phd2::SettleWaiter,
    settle_wait: Duration,
    stop_generation: u64,
) -> Result<(), SettleEnd> {
    let started = tokio::time::Instant::now();
    let cap = started + settle_wait + CALIBRATION_ALLOWANCE;
    let mut deadline = started + settle_wait;
    loop {
        if let Some(result) = waiter.check() {
            return result.map(|_| ()).map_err(SettleEnd::Phd2);
        }
        if LINK.stop_generation() != stop_generation {
            return Err(SettleEnd::Stopped);
        }
        let now = tokio::time::Instant::now();
        if waiter.is_calibrating() {
            deadline = deadline.max(now + settle_wait).min(cap);
        }
        if now >= deadline {
            return Err(SettleEnd::Phd2(skotiq_phd2::SettleError::NotReported {
                waited: deadline - started,
            }));
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
}

/// How a settle this bridge waited on ended without succeeding.
#[derive(Debug)]
enum SettleEnd {
    Phd2(skotiq_phd2::SettleError),
    /// Guiding was stopped while it settled.
    Stopped,
}

impl SettleEnd {
    /// The guider's failure, `what` saying what did not settle. A guider that
    /// ran out of time is a timeout, so the run can tell a slow settle with the
    /// star still held from a guider that stopped or went away.
    fn into_error(self, what: &str) -> SkotiqError {
        let text = format!("{what}: {self}");
        match self {
            Self::Phd2(error) if error.ran_out_of_time() => SkotiqError::timeout(text),
            _ => SkotiqError::operation_failed(text),
        }
    }
}

impl std::fmt::Display for SettleEnd {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Phd2(error) => error.fmt(f),
            Self::Stopped => f.write_str("guiding was stopped while it settled"),
        }
    }
}

/// End a settle this client is still waiting on before a new guide or dither.
async fn finish_pending_settle() -> Result<(), SkotiqError> {
    if !phd2_client().await?.settle_pending() {
        return Ok(());
    }
    tracing::warn!(
        "[GUIDING] PHD2 is still settling an earlier guide or dither; stopping its capture first"
    );
    stop_capture_completely(guide_exposure().await?).await
}

/// Start guiding in PHD2 and wait for it to settle.
///
/// A settle that runs out while PHD2 is still guiding leaves it guiding:
/// the star is held, only not yet inside the settle bound, and the caller
/// judges it from the guide error this answers with. Stopping it there left
/// the rest of the night unguided. Any other failure is an error, and a PHD2
/// that is not guiding is stopped so it does not keep looking for a star.
pub(crate) async fn start_guiding(
    settle_pixels: f64,
    settle_time: f64,
    settle_timeout: f64,
) -> Result<skotiq_sequencer::GuiderStart, SkotiqError> {
    let _ops = LINK.guide_ops.lock().await;
    finish_pending_settle().await?;
    let stop_generation = LINK.stop_generation();
    let waiter = phd2_client()
        .await?
        .guide_arm(settle_pixels, settle_time, settle_timeout)
        .map_err(|e| SkotiqError::operation_failed(format!("Failed to start guiding: {}", e)))?;
    let settle_wait = skotiq_phd2::Phd2Client::settle_wait_duration(settle_time, settle_timeout);
    if let Err(error) = await_settle(waiter, settle_wait, stop_generation).await {
        if LINK.stop_generation() != stop_generation {
            return Err(error.into_error("Guiding did not settle"));
        }
        let mut client = phd2_client().await?;
        if matches!(client.get_app_state_name().as_deref(), Ok("Guiding")) {
            tracing::warn!(
                "[GUIDING] Guiding did not settle within {settle_pixels:.1} px ({error}); \
                 PHD2 is still guiding, so it is left guiding"
            );
            let rms = client.get_rolling_stats().rms_total;
            drop(client);
            stop_reason::set(None);
            get_state().publish_guiding_event(GuidingEvent::GuidingStarted, EventSeverity::Info);
            return Ok(skotiq_sequencer::GuiderStart::HeldWithoutSettling {
                rms_pixels: (rms > 0.0).then_some(rms),
            });
        }
        client.stop_capture().map_err(|stop| {
            SkotiqError::operation_failed(format!(
                "Guiding did not settle: {error}; stopping guiding also failed: {stop}"
            ))
        })?;
        return Err(error.into_error("Guiding did not settle"));
    }

    stop_reason::set(None);
    get_state().publish_guiding_event(GuidingEvent::GuidingStarted, EventSeverity::Info);

    Ok(skotiq_sequencer::GuiderStart::Settled)
}

/// Stop guiding in PHD2 and wait until its capture has ended, so the mount
/// is not moved under a guide pulse and the next start is not refused. A
/// settle another call is waiting on ends at once.
pub(crate) async fn stop_guiding() -> Result<(), SkotiqError> {
    LINK.stop();
    // Acknowledging stop_capture is not enough: callers may move the mount
    // once this returns, so capture must actually have ended.
    stop_capture_completely(guide_exposure().await?)
        .await
        .map_err(|e| match e {
            SkotiqError {
                kind: crate::error::ErrorKind::OperationFailed,
                message,
                ..
            } => SkotiqError::operation_failed(format!("Failed to stop guiding: {message}")),
            other => other,
        })?;

    get_state().publish_guiding_event(GuidingEvent::GuidingStopped, EventSeverity::Info);

    Ok(())
}

pub(crate) async fn dither(
    amount: f64,
    ra_only: bool,
    settle_pixels: f64,
    settle_time: f64,
    settle_timeout: f64,
) -> Result<(), SkotiqError> {
    let _ops = LINK.guide_ops.lock().await;
    finish_pending_settle().await?;
    let stop_generation = LINK.stop_generation();

    // Issue the dither RPC and arm settle tracking under the client lock, then
    // release it for the settle wait so status polls and stop are not stalled.
    let waiter = phd2_client()
        .await?
        .dither_arm(amount, ra_only, settle_pixels, settle_time, settle_timeout)
        .map_err(|e| SkotiqError::operation_failed(format!("Failed to dither: {}", e)))?;

    // Fail closed: a non-zero PHD2 settle status, a settle timeout, a stop or
    // a disconnect all surface as an error so the sequencer never resumes
    // exposing mid-settle (which trailed every dithered sub).
    let wait = skotiq_phd2::Phd2Client::settle_wait_duration(settle_time, settle_timeout);
    await_settle(waiter, wait, stop_generation)
        .await
        .map_err(|e| e.into_error("Dither did not settle"))?;

    get_state().publish_guiding_event(GuidingEvent::Settled { rms: None }, EventSeverity::Info);

    Ok(())
}

/// PHD2's state and its rolling guide statistics. The stop reason is the
/// guider service's to fill in.
pub(crate) async fn status() -> Result<GuiderStatus, SkotiqError> {
    let mut client = phd2_client().await?;

    // The client retries a stalled status request on a fresh connection.
    // If an RPC error arrives on a live socket, report it as unknown state;
    // exhausted transport recovery is a connection failure.
    let state = match client.get_app_state() {
        Ok(state) => state,
        Err(e) if client.is_connected() => {
            tracing::warn!("PHD2 did not answer get_app_state: {}", e);
            skotiq_phd2::Phd2State::Unknown(PHD2_NOT_RESPONDING.to_string())
        }
        Err(e) => {
            return Err(SkotiqError::operation_failed(format!(
                "Failed to get PHD2 state: {}",
                e
            )))
        }
    };

    let pixel_scale = known_pixel_scale(client.get_pixel_scale());

    // A state PHD2 names that this build does not know is forwarded as PHD2
    // spells it, so the app can show it rather than pretend all is well.
    let activity = match state {
        skotiq_phd2::Phd2State::Disconnected => GuiderActivity::Disconnected,
        skotiq_phd2::Phd2State::Connected => GuiderActivity::Connected,
        skotiq_phd2::Phd2State::Calibrating => GuiderActivity::Calibrating,
        skotiq_phd2::Phd2State::Guiding => GuiderActivity::Guiding,
        skotiq_phd2::Phd2State::Looping => GuiderActivity::Looping,
        skotiq_phd2::Phd2State::Paused => GuiderActivity::Paused,
        skotiq_phd2::Phd2State::Settling => GuiderActivity::Settling,
        skotiq_phd2::Phd2State::LostLock => GuiderActivity::LostLock,
        skotiq_phd2::Phd2State::Unknown(raw) => GuiderActivity::Unknown(raw),
    };

    // Report the real rolling guide statistics accumulated from the PHD2
    // GuideStep event stream. Returning hardcoded 0.0 here is a silent
    // fallback that disables the sequencer's GuidingFailed safety trigger
    // (it fires only when sustained RMS exceeds a threshold, and 0.0 can
    // never exceed it) and blinds the per-exposure guiding-quality gate.
    // The Phd2Client already computes rms_total = sqrt(rms_ra^2 + rms_dec^2)
    // per guide frame; surface it.
    let stats = client.get_rolling_stats();

    Ok(GuiderStatus {
        device_id: DEVICE_ID.to_string(),
        connected: client.is_connected(),
        state: activity,
        rms_ra: stats.rms_ra,
        rms_dec: stats.rms_dec,
        rms_total: stats.rms_total,
        snr: stats.snr,
        star_mass: stats.star_mass,
        avg_distance: stats.avg_dist,
        pixel_scale,
        stop_reason: None,
        tracked_stars: Vec::new(),
    })
}

/// The guide RMS PHD2 shows under its graph, in pixels; `None` without a
/// PHD2 link.
pub(crate) async fn graph_rms() -> Option<skotiq_phd2::GraphRms> {
    client_slot()
        .read()
        .await
        .as_ref()
        .map(skotiq_phd2::Phd2Client::graph_rms)
}

/// The guide steps PHD2 sent from `from_unix_ms` to `to_unix_ms`; empty
/// without a PHD2 link.
pub(crate) async fn guide_trace_between(
    from_unix_ms: i64,
    to_unix_ms: i64,
) -> Vec<skotiq_phd2::GuideTraceStep> {
    client_slot()
        .read()
        .await
        .as_ref()
        .map(|client| client.guide_trace_between(from_unix_ms, to_unix_ms))
        .unwrap_or_default()
}

pub(crate) async fn star_image(size: u32) -> Result<GuideStarImage, SkotiqError> {
    let mut client = phd2_client().await?;

    let image_data = client.get_star_image_data(size).map_err(|e| {
        refused_in_phd2_words(
            &e,
            "no star selected",
            ErrorKind::NoStarSelected,
            format!("Failed to get star image: {e}"),
        )
    })?;

    Ok(GuideStarImage {
        frame: image_data.frame,
        width: image_data.width,
        height: image_data.height,
        star_x: image_data.star_x,
        star_y: image_data.star_y,
        pixels: image_data.pixels,
    })
}

pub(crate) async fn algo_param_names(axis: &str) -> Result<Vec<String>, SkotiqError> {
    let mut client = phd2_client().await?;

    client.get_algo_param_names(axis).map_err(|e| {
        SkotiqError::operation_failed(format!("Failed to get algo param names: {}", e))
    })
}

pub(crate) async fn algo_param(axis: &str, name: &str) -> Result<f64, SkotiqError> {
    let mut client = phd2_client().await?;

    client
        .get_algo_param(axis, name)
        .map_err(|e| SkotiqError::operation_failed(format!("Failed to get algo param: {}", e)))
}

pub(crate) async fn set_algo_param(axis: &str, name: &str, value: f64) -> Result<(), SkotiqError> {
    let mut client = phd2_client().await?;

    client
        .set_algo_param(axis, name, value)
        .map_err(|e| SkotiqError::operation_failed(format!("Failed to set algo param: {}", e)))
}

pub(crate) async fn set_paused(paused: bool) -> Result<(), SkotiqError> {
    let mut client = phd2_client().await?;

    client
        .set_paused(paused)
        .map_err(|e| SkotiqError::operation_failed(format!("Failed to set paused: {}", e)))?;

    get_state().publish_guiding_event(
        if paused {
            GuidingEvent::Paused
        } else {
            GuidingEvent::Resumed
        },
        EventSeverity::Info,
    );

    Ok(())
}

pub(crate) async fn clear_calibration(which: &str) -> Result<(), SkotiqError> {
    let mut client = phd2_client().await?;

    client
        .clear_calibration(which)
        .map_err(|e| SkotiqError::operation_failed(format!("Failed to clear calibration: {}", e)))
}

pub(crate) async fn flip_calibration() -> Result<(), SkotiqError> {
    let mut client = phd2_client().await?;

    client
        .flip_calibration()
        .map_err(|e| SkotiqError::operation_failed(format!("Failed to flip calibration: {}", e)))
}

pub(crate) async fn calibration() -> Result<GuiderCalibration, SkotiqError> {
    let mut client = phd2_client().await?;

    // PHD2's get_calibration_data `which` param only accepts "Mount" or "AO"
    // (default "Mount") — there is no "both", and passing it makes PHD2 reject
    // the request with `invalid 'which' param`, spamming the log with calibration
    // fetch errors. Query the mount calibration (the guide-scope axes); AO is
    // only relevant to adaptive-optics rigs, which report through a separate
    // device.
    let result = client.get_calibration_data("Mount").map_err(|e| {
        SkotiqError::operation_failed(format!("Failed to get calibration data: {}", e))
    })?;

    // PHD2's get_calibration_data returns a JSON object with a `calibrated`
    // boolean (and, when true, the xAngle/yAngle/xRate/yRate details). It does
    // NOT return null when the mount is uncalibrated — it returns
    // {"calibrated": false}. A `!result.is_null()` test is therefore ALWAYS
    // true on any successful RPC, which reports the mount as calibrated when
    // it is not. Read the actual flag.
    let is_calibrated = result
        .get("calibrated")
        .and_then(|v| v.as_bool())
        .unwrap_or(false);

    let (ra_angle, dec_angle, ra_rate, dec_rate) = if is_calibrated {
        let xangle = result.get("xAngle").and_then(|v| v.as_f64());
        let yangle = result.get("yAngle").and_then(|v| v.as_f64());
        let xrate = result.get("xRate").and_then(|v| v.as_f64());
        let yrate = result.get("yRate").and_then(|v| v.as_f64());
        (xangle, yangle, xrate, yrate)
    } else {
        (None, None, None, None)
    };

    Ok(GuiderCalibration {
        is_calibrated,
        ra_angle,
        dec_angle,
        ra_rate,
        dec_rate,
    })
}

pub(crate) async fn find_star() -> Result<(f64, f64), SkotiqError> {
    let mut client = phd2_client().await?;

    client.find_star().map_err(|e| {
        refused_in_phd2_words(
            &e,
            "no guide star found",
            ErrorKind::NoGuideStarFound,
            format!("Failed to find star: {e}"),
        )
    })
}

fn lock_position_failed(e: skotiq_phd2::Phd2Error) -> SkotiqError {
    let message = format!("Failed to get lock position: {e}");
    match e {
        skotiq_phd2::Phd2Error::NoLockPosition(_) => {
            SkotiqError::refused(ErrorKind::NoLockPosition, message)
        }
        _ => SkotiqError::operation_failed(message),
    }
}

/// PHD2 states some refusals only in the words of its reply: `message` is
/// refused as `kind` when PHD2's words contain `words` (any case), and is an
/// `OperationFailed` otherwise.
fn refused_in_phd2_words(
    error: &skotiq_phd2::Phd2Error,
    words: &str,
    kind: ErrorKind,
    message: String,
) -> SkotiqError {
    if error.message().to_lowercase().contains(words) {
        SkotiqError::refused(kind, message)
    } else {
        SkotiqError::operation_failed(message)
    }
}

pub(crate) async fn set_lock_position(x: f64, y: f64, exact: bool) -> Result<(), SkotiqError> {
    let mut client = phd2_client().await?;

    client
        .set_lock_position(x, y, exact)
        .map_err(|e| SkotiqError::operation_failed(format!("Failed to set lock position: {}", e)))
}

pub(crate) async fn lock_position() -> Result<(f64, f64), SkotiqError> {
    let mut client = phd2_client().await?;

    client.get_lock_position().map_err(lock_position_failed)
}

pub(crate) async fn loop_exposures() -> Result<(), SkotiqError> {
    let mut client = phd2_client().await?;

    client
        .loop_exposures()
        .map_err(|e| SkotiqError::operation_failed(format!("Failed to start looping: {}", e)))
}

pub(crate) async fn deselect_star() -> Result<(), SkotiqError> {
    let mut client = phd2_client().await?;

    client
        .deselect_star()
        .map_err(|e| SkotiqError::operation_failed(format!("Failed to deselect star: {}", e)))
}

pub(crate) async fn exposure_ms() -> Result<u32, SkotiqError> {
    let mut client = phd2_client().await?;

    client
        .get_exposure()
        .map_err(|e| SkotiqError::operation_failed(format!("Failed to get exposure: {}", e)))
}

pub(crate) async fn set_exposure_ms(exposure_ms: u32) -> Result<(), SkotiqError> {
    let mut client = phd2_client().await?;

    client
        .set_exposure(exposure_ms)
        .map_err(|e| SkotiqError::operation_failed(format!("Failed to set exposure: {}", e)))
}

pub(crate) async fn profile() -> Result<String, SkotiqError> {
    let mut client = phd2_client().await?;

    client
        .get_profile()
        .map_err(|e| SkotiqError::operation_failed(format!("Failed to get profile: {}", e)))
}

/// How many guide frames a fresh star selection waits for before giving up.
const FRESH_STAR_ATTEMPTS: u32 = 3;

/// Wait for a looping frame counted after `after`, and return its count.
/// The exposure length sets the timeout, never proof that a frame arrived.
async fn wait_for_looping_frame(after: u64, exposure: Duration) -> Result<u64, SkotiqError> {
    // Exposure time does not include the download. Waiting for PHD2's frame
    // event is what keeps find_star off the image taken before the move.
    let deadline = tokio::time::Instant::now() + exposure + STOP_GRACE;
    loop {
        let frame = {
            let client = phd2_client().await?;
            if !client.is_connected() {
                return Err(SkotiqError::not_connected("PHD2".into()));
            }
            client.looping_frame_count()
        };
        if frame > after {
            return Ok(frame);
        }
        if tokio::time::Instant::now() >= deadline {
            return Err(SkotiqError::operation_failed(
                "PHD2 did not deliver a fresh guide frame".into(),
            ));
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
}

/// Make PHD2 pick a guide star afresh before the sequencer (re)starts guiding:
/// stop capture and wait until it has stopped, loop, wait for a frame taken
/// after that, then auto-select a star.
///
/// PHD2's `guide` RPC keeps the star it has selected. After a slew or a target
/// change that is the lock position from the previous field, and PHD2 then
/// guides on empty sky.
///
/// With a `floor`, the selected star is measured on the next frame and one
/// below the floor is refused; the search goes on in the following frames.
/// A PHD2 that does not report the star's measurements is taken at its word.
pub(crate) async fn select_fresh_star(
    floor: Option<skotiq_sequencer::GuideStarFloor>,
) -> Result<(f64, f64), SkotiqError> {
    let _ops = LINK.guide_ops.lock().await;
    let exposure = guide_exposure().await?;
    tracing::info!(
        "[GUIDING] Selecting a fresh guide star: stopping PHD2's capture, then looping \
         {:.1} s frames",
        exposure.as_secs_f64()
    );
    stop_capture_completely(exposure).await?;
    let selected = find_fresh_star(exposure, floor).await;
    if selected.is_err() {
        // PHD2 found nothing to guide on; left looping it exposes the guide
        // camera until someone stops it.
        let stopped = phd2_client().await.and_then(|mut client| {
            client
                .stop_capture()
                .map_err(|e| SkotiqError::operation_failed(e.to_string()))
        });
        if let Err(error) = stopped {
            tracing::warn!(
                "[GUIDING] Could not stop PHD2's looping after the star search: {error}"
            );
        }
    }
    selected
}

/// Loop PHD2 and auto-select a star in a frame taken after the capture
/// [`select_fresh_star`] stopped.
async fn find_fresh_star(
    exposure: Duration,
    floor: Option<skotiq_sequencer::GuideStarFloor>,
) -> Result<(f64, f64), SkotiqError> {
    // Counted only once PHD2 has stopped, so every later frame was exposed
    // after this request.
    let mut last_frame = {
        let mut client = phd2_client().await?;
        let frame = client.looping_frame_count();
        client.loop_exposures().map_err(|e| {
            SkotiqError::operation_failed(format!("Failed to start PHD2 looping: {}", e))
        })?;
        frame
    };
    let mut last_error = String::new();
    for attempt in 1..=FRESH_STAR_ATTEMPTS {
        last_frame = wait_for_looping_frame(last_frame, exposure).await?;
        let (x, y) = match phd2_client().await?.find_star() {
            Ok(found) => found,
            Err(e) => {
                tracing::warn!(
                    "[GUIDING] No guide star found in frame {attempt}/{FRESH_STAR_ATTEMPTS}: {e}"
                );
                last_error = e.into();
                continue;
            }
        };
        if let Some(floor) = floor {
            // PHD2 measures the selected star in the frames that follow.
            last_frame = wait_for_looping_frame(last_frame, exposure).await?;
            let star = phd2_client()
                .await?
                .looping_star()
                .filter(|star| star.frame >= last_frame);
            match star {
                Some(star)
                    if !floor.accepts(&skotiq_sequencer::GuideStarQuality {
                        snr: star.snr,
                        star_mass: star.star_mass,
                    }) =>
                {
                    let refused = format!(
                        "the star at ({x:.1}, {y:.1}) px measures SNR {:.1}, mass {:.0}, \
                         below the floor of SNR {:.1}, mass {:.0}",
                        star.snr, star.star_mass, floor.min_snr, floor.min_star_mass
                    );
                    tracing::warn!(
                        "[GUIDING] Refused a guide star in frame {attempt}/{FRESH_STAR_ATTEMPTS}: \
                         {refused}"
                    );
                    last_error = refused;
                    continue;
                }
                Some(_) => {}
                None => tracing::info!(
                    "[GUIDING] PHD2 did not report the selected star's SNR; it is used unchecked"
                ),
            }
        }
        tracing::info!(
            "[GUIDING] Fresh guide star selected at ({x:.1}, {y:.1}) px \
             (attempt {attempt}/{FRESH_STAR_ATTEMPTS})"
        );
        return Ok((x, y));
    }
    Err(SkotiqError::operation_failed(format!(
        "PHD2 found no guide star in {FRESH_STAR_ATTEMPTS} fresh frames ({last_error})"
    )))
}

#[cfg(test)]
mod refusal_tests {
    use super::*;
    use skotiq_phd2::Phd2Error;

    #[test]
    fn phd2_words_name_the_refusal_in_any_case_and_any_kind() {
        let message = || "Failed to get star image: PHD2 error: No Star Selected".to_string();
        for error in [
            Phd2Error::Refused("PHD2 error: No Star Selected".into()),
            Phd2Error::Protocol("no star selected".into()),
        ] {
            match refused_in_phd2_words(
                &error,
                "no star selected",
                ErrorKind::NoStarSelected,
                message(),
            ) {
                SkotiqError {
                    kind: ErrorKind::NoStarSelected,
                    message: words,
                    ..
                } => assert_eq!(words, message()),
                other => panic!("{other:?}"),
            }
        }
        let other = refused_in_phd2_words(
            &Phd2Error::Refused("PHD2 error: camera not connected".into()),
            "no star selected",
            ErrorKind::NoStarSelected,
            message(),
        );
        assert!(
            matches!(other, SkotiqError { kind: crate::error::ErrorKind::OperationFailed, message: m, .. } if m == message())
        );
    }

    #[test]
    fn only_a_missing_lock_position_is_refused_as_one() {
        let words = "Failed to get lock position: get_lock_position: expected array, got null";
        match lock_position_failed(Phd2Error::NoLockPosition(
            "get_lock_position: expected array, got null".into(),
        )) {
            SkotiqError {
                kind: ErrorKind::NoLockPosition,
                message,
                ..
            } => assert_eq!(message, words),
            other => panic!("{other:?}"),
        }
        let other = lock_position_failed(Phd2Error::Protocol(
            "get_lock_position: expected array, got 5".into(),
        ));
        assert!(
            matches!(other, SkotiqError { kind: crate::error::ErrorKind::OperationFailed, message: m, .. }
            if m == "Failed to get lock position: get_lock_position: expected array, got 5")
        );
    }
}

#[cfg(test)]
use crate::simulator::sim_singleton_test_lock;

#[cfg(test)]
mod client_slot_tests {
    use super::*;

    /// The reconnect after PHD2's socket closed starts PHD2 again
    /// only during a run and only on this computer.
    #[test]
    fn the_reconnect_starts_a_local_phd2_again_only_during_a_run() {
        for host in ["127.0.0.1", "localhost", "", "::1"] {
            assert_eq!(
                reconnect_launch(true, host),
                Launch::IfNotRunning,
                "{host:?}"
            );
            assert_eq!(reconnect_launch(false, host), Launch::Never, "{host:?}");
        }
        assert_eq!(reconnect_launch(true, "192.168.1.32"), Launch::Never);
        assert_eq!(reconnect_launch(false, "192.168.1.32"), Launch::Never);
    }

    /// Every start of PHD2, the reconnect during a run among them, starts the
    /// program the operator configured.
    #[cfg(unix)]
    #[test]
    fn a_start_of_phd2_runs_the_configured_program() {
        let dir = std::env::temp_dir().join(format!("skotiq-phd2-program-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let marker = dir.join("started");
        let program = dir.join("phd2-here");
        std::fs::write(
            &program,
            format!("#!/bin/sh\ntouch '{}'\n", marker.display()),
        )
        .unwrap();
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&program, std::fs::Permissions::from_mode(0o755)).unwrap();

        use_program(Some(program.display().to_string()));
        let launched = start_program();
        use_program(None);
        assert_eq!(launched, Ok(()));
        let deadline = std::time::Instant::now() + Duration::from_secs(5);
        while !marker.exists() && std::time::Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(50));
        }
        assert!(marker.exists(), "the configured PHD2 was not started");
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn the_device_id_is_the_one_dart_holds() {
        // `kPhd2CanonicalId` on the Dart side; both registries join on it.
        assert_eq!(DEVICE_ID, "phd2_guider");
        assert!(is_device_id(DEVICE_ID));
    }

    #[tokio::test]
    async fn no_client_is_not_connected_phd2() {
        let _slot = sim_singleton_test_lock().lock().await;
        assert!(client_slot().read().await.is_none());
        match phd2_client().await {
            Ok(_) => panic!("expected NotConnected with no PHD2 client stored"),
            Err(SkotiqError {
                kind: crate::error::ErrorKind::NotConnected,
                message: who,
                ..
            }) => assert_eq!(who, "PHD2"),
            Err(other) => panic!("unexpected error variant: {:?}", other),
        }
    }

    #[tokio::test]
    async fn a_failed_client_read_releases_the_slot() {
        // `try_map` hands the guard back inside its Err, which is dropped with
        // the error. If it leaked, this second acquisition would deadlock.
        let _slot = sim_singleton_test_lock().lock().await;
        let _ = phd2_client().await;
        let guard = tokio::time::timeout(std::time::Duration::from_secs(2), client_slot().write())
            .await
            .expect("write lock must be free after a failed phd2_client()");
        assert!(guard.is_none());
    }
}

// A PHD2 connect must be visible to the connected-devices API: PHD2 owns its
// socket, so nothing registers it unless `connect` does, and every surface
// would report "no guider connected" while the sequencer guided through it all
// night.
//
// These tests drive the real `connect` against a mock PHD2 socket, so they
// exercise the production connect path end to end rather than a helper.
#[cfg(test)]
mod connected_devices_registry_tests {
    use super::*;
    use std::io::{BufRead, BufReader, Write};
    use std::net::TcpListener;

    /// A PHD2 stand-in that answers `get_app_state` (all `wait_until_ready`
    /// needs) and hangs up when the client disconnects.
    fn spawn_mock_phd2() -> (u16, std::thread::JoinHandle<()>) {
        let listener = TcpListener::bind("127.0.0.1:0").expect("bind mock PHD2");
        let port = listener.local_addr().expect("mock PHD2 addr").port();
        let handle = std::thread::spawn(move || {
            let (stream, _) = listener.accept().expect("accept the PHD2 client");
            let mut reader = BufReader::new(stream.try_clone().expect("clone mock stream"));
            let mut writer = stream;
            let mut line = String::new();
            loop {
                line.clear();
                match reader.read_line(&mut line) {
                    Ok(0) | Err(_) => break,
                    Ok(_) => {}
                }
                let Ok(request) = serde_json::from_str::<serde_json::Value>(line.trim()) else {
                    continue;
                };
                let response = serde_json::json!({
                    "jsonrpc": "2.0",
                    "result": "Stopped",
                    "id": request["id"],
                });
                if writeln!(writer, "{}", response).is_err() || writer.flush().is_err() {
                    break;
                }
            }
        });
        (port, handle)
    }

    async fn phd2_in_connected_devices() -> bool {
        crate::api::connection::api_get_connected_devices()
            .await
            .iter()
            .any(|d| d.id == DEVICE_ID && d.device_type == DeviceKind::Guider)
    }

    #[tokio::test]
    async fn a_connected_phd2_is_visible_to_the_connected_devices_api() {
        let _slot = sim_singleton_test_lock().lock().await;
        let (port, server) = spawn_mock_phd2();

        connect(Some("127.0.0.1".to_string()), Some(port))
            .await
            .expect("mock PHD2 must accept the connect");

        // Sample every answer BEFORE asserting, then always disconnect: an
        // assertion that unwound here would leave a live client in the process-
        // global slot and fail the client-registry tests instead of this one.
        let listed = phd2_in_connected_devices().await;
        let listed_ids = crate::api::connection::api_get_connected_devices()
            .await
            .iter()
            .map(|d| d.id.clone())
            .collect::<Vec<_>>();
        let is_connected = crate::device_manager::get_device_manager()
            .is_device_connected(DeviceKind::Guider, DEVICE_ID)
            .await;

        disconnect().await.expect("disconnect PHD2");

        let listed_after = phd2_in_connected_devices().await;
        let is_connected_after = crate::device_manager::get_device_manager()
            .is_device_connected(DeviceKind::Guider, DEVICE_ID)
            .await;

        server.join().expect("mock PHD2 server thread finished");

        assert!(
            listed,
            "api_get_connected_devices must list the connected PHD2 guider; it listed {:?}",
            listed_ids
        );
        assert!(
            is_connected,
            "the device manager must agree that PHD2 is connected"
        );

        assert!(
            !listed_after,
            "a disconnected PHD2 must leave the connected-devices list"
        );
        assert!(
            !is_connected_after,
            "the device manager must report a disconnected PHD2 as gone"
        );
    }

    /// The generic disconnect route special-cases PHD2 ids so it tears the
    /// PHD2 socket down. PHD2 is not in the DeviceManager registry, so a
    /// registry lookup answers "Device not found" and must not come first.
    /// This test drives the route.
    #[tokio::test]
    async fn the_generic_disconnect_route_reaches_a_connected_phd2() {
        let _slot = sim_singleton_test_lock().lock().await;
        let (port, server) = spawn_mock_phd2();

        connect(Some("127.0.0.1".to_string()), Some(port))
            .await
            .expect("mock PHD2 must accept the connect");

        let result = get_device_manager().disconnect_device(DEVICE_ID).await;

        // The client slot proves the socket was actually torn down, not just
        // the bookkeeping cleared.
        let client_slot_empty = client_slot().read().await.is_none();
        let still_listed = phd2_in_connected_devices().await;

        // Belt and braces: leave no client behind for the next test even if the
        // route failed to disconnect.
        let _ = disconnect().await;
        server.join().expect("mock PHD2 server thread finished");

        assert_eq!(
            result,
            Ok(()),
            "disconnect_device must find the registered PHD2 guider"
        );
        assert!(
            client_slot_empty,
            "the generic route must run the PHD2 disconnect and drop the client"
        );
        assert!(!still_listed, "PHD2 must leave the connected-devices list");
    }
}

#[cfg(test)]
mod fresh_guide_star_tests {
    use super::*;
    use std::io::{BufRead, BufReader, Write};
    use std::net::TcpListener;
    use std::sync::{Arc, Mutex};

    type RecordedMethods = Arc<Mutex<Vec<String>>>;

    /// A PHD2 stand-in that records every method it is asked for. Its first
    /// `find_star` fails, as PHD2's does before a frame has arrived; with
    /// `no_star` every one fails.
    fn spawn_recording_phd2(no_star: bool) -> (u16, RecordedMethods, std::thread::JoinHandle<()>) {
        let listener = TcpListener::bind("127.0.0.1:0").expect("bind mock PHD2");
        let port = listener.local_addr().expect("mock PHD2 addr").port();
        let methods = RecordedMethods::default();
        let recorded = methods.clone();
        let handle = std::thread::spawn(move || {
            let (stream, _) = listener.accept().expect("accept the PHD2 client");
            let mut reader = BufReader::new(stream.try_clone().expect("clone mock stream"));
            let mut writer = stream;
            let mut line = String::new();
            let mut find_star_calls = 0;
            loop {
                line.clear();
                match reader.read_line(&mut line) {
                    Ok(0) | Err(_) => break,
                    Ok(_) => {}
                }
                let Ok(request) = serde_json::from_str::<serde_json::Value>(line.trim()) else {
                    continue;
                };
                let method = request["method"].as_str().unwrap_or_default().to_string();
                recorded.lock().unwrap().push(method.clone());
                let response = match method.as_str() {
                    "get_exposure" => serde_json::json!({
                        "jsonrpc": "2.0", "result": 10, "id": request["id"],
                    }),
                    "find_star" => {
                        find_star_calls += 1;
                        if find_star_calls == 1 || no_star {
                            serde_json::json!({
                                "jsonrpc": "2.0",
                                "error": {"code": 1, "message": "no star found"},
                                "id": request["id"],
                            })
                        } else {
                            serde_json::json!({
                                "jsonrpc": "2.0", "result": [12.5, 34.0], "id": request["id"],
                            })
                        }
                    }
                    _ => serde_json::json!({
                        "jsonrpc": "2.0", "result": "Stopped", "id": request["id"],
                    }),
                };
                if method == "loop" {
                    let mut events = writer.try_clone().unwrap();
                    std::thread::spawn(move || {
                        for frame in 1..=50 {
                            std::thread::sleep(Duration::from_millis(100));
                            if writeln!(
                                events,
                                "{}",
                                serde_json::json!({"Event":"LoopingExposures", "Frame":frame})
                            )
                            .is_err()
                            {
                                break;
                            }
                        }
                    });
                }
                if writeln!(writer, "{}", response).is_err() || writer.flush().is_err() {
                    break;
                }
            }
        });
        (port, methods, handle)
    }

    /// On the rig a StartGuiding after slew and center guided on the previous
    /// field's lock position. A fresh selection stops capture, loops, and asks
    /// PHD2 to find a star in a new frame, retrying until one has arrived.
    #[tokio::test]
    async fn a_fresh_star_is_found_in_a_new_frame_after_capture_restarts() {
        let _slot = sim_singleton_test_lock().lock().await;
        let (port, methods, server) = spawn_recording_phd2(false);
        connect(Some("127.0.0.1".to_string()), Some(port))
            .await
            .expect("mock PHD2 must accept the connect");
        methods.lock().unwrap().clear();

        let selected = select_fresh_star(None).await;

        let _ = disconnect().await;
        server.join().expect("mock PHD2 server thread finished");
        let methods = methods.lock().unwrap().clone();
        let star = selected.expect("the second frame has a star");
        assert_eq!(star, (12.5, 34.0));
        let position = |name: &str| methods.iter().position(|m| m == name);
        let (stop, looping, find) = (
            position("stop_capture"),
            position("loop"),
            position("find_star"),
        );
        assert!(
            stop.is_some() && stop < looping && looping < find,
            "stop_capture, then loop, then find_star: {methods:?}"
        );
        assert_eq!(
            methods.iter().filter(|m| *m == "find_star").count(),
            2,
            "{methods:?}"
        );
        assert!(
            !methods.iter().any(|m| m == "guide"),
            "selecting a star must not start guiding: {methods:?}"
        );
        assert_eq!(
            methods.iter().filter(|m| *m == "stop_capture").count(),
            1,
            "a star was found, so PHD2 is left looping on it: {methods:?}"
        );
    }

    /// A search that found no star left PHD2 looping,
    /// and it was still looping after the run had parked.
    #[tokio::test]
    async fn a_search_that_finds_no_star_stops_the_looping() {
        let _slot = sim_singleton_test_lock().lock().await;
        let (port, methods, server) = spawn_recording_phd2(true);
        connect(Some("127.0.0.1".to_string()), Some(port))
            .await
            .expect("mock PHD2 must accept the connect");
        methods.lock().unwrap().clear();

        let selected = select_fresh_star(None).await;

        let _ = disconnect().await;
        server.join().expect("mock PHD2 server thread finished");
        let methods = methods.lock().unwrap().clone();
        assert!(selected.is_err(), "no frame had a star");
        let last_find = methods.iter().rposition(|m| m == "find_star");
        let last_stop = methods.iter().rposition(|m| m == "stop_capture");
        assert!(
            last_find.is_some() && last_stop > last_find,
            "the looping is stopped after the last search: {methods:?}"
        );
    }
}

#[cfg(test)]
mod tests {
    mod sim;
    mod transport;
}

#[cfg(test)]
mod post_flip_protocol_tests {
    use super::*;
    use std::io::{BufRead, BufReader, Write};
    use std::net::TcpListener;
    use std::sync::atomic::{AtomicBool, Ordering};

    fn server(settle_status: i32, deliver_frame: bool) -> (u16, std::thread::JoinHandle<()>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let task = std::thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let reader = BufReader::new(stream.try_clone().unwrap());
            let writer = Arc::new(std::sync::Mutex::new(stream));
            let fresh = Arc::new(AtomicBool::new(false));
            for line in reader.lines() {
                let Ok(line) = line else { break };
                let request: serde_json::Value = serde_json::from_str(&line).unwrap();
                let method = request["method"].as_str().unwrap();
                let result = match method {
                    "get_app_state" => serde_json::json!("Stopped"),
                    "get_exposure" => serde_json::json!(10),
                    "find_star" if fresh.load(Ordering::SeqCst) => serde_json::json!([12.5, 34.0]),
                    "find_star" => serde_json::json!([315.5, 1201.9]),
                    _ => serde_json::json!(0),
                };
                writeln!(
                    writer.lock().unwrap(),
                    "{}",
                    serde_json::json!({"result": result, "id": request["id"]})
                )
                .unwrap();
                if method == "loop" && deliver_frame {
                    let writer = writer.clone();
                    let fresh = fresh.clone();
                    std::thread::spawn(move || {
                        // The old image remains selectable throughout the download.
                        std::thread::sleep(Duration::from_millis(1200));
                        fresh.store(true, Ordering::SeqCst);
                        let _ = writeln!(
                            writer.lock().unwrap(),
                            "{}",
                            serde_json::json!({"Event":"LoopingExposures", "Frame":1})
                        );
                    });
                }
                if method == "loop" && !deliver_frame {
                    break;
                }
                if method == "guide" {
                    writeln!(
                        writer.lock().unwrap(),
                        "{}",
                        serde_json::json!({"Event":"SettleDone", "Status":settle_status,"Error":"timed out"})
                    )
                    .unwrap();
                }
            }
        });
        (port, task)
    }

    #[tokio::test]
    async fn post_flip_selection_waits_for_download_even_when_old_star_is_selectable() {
        let _slot = sim_singleton_test_lock().lock().await;
        let (port, task) = server(1, true);
        connect(Some("127.0.0.1".into()), Some(port)).await.unwrap();
        let selected = select_fresh_star(None).await;
        disconnect().await.unwrap();
        task.join().unwrap();
        assert_eq!(
            selected.unwrap(),
            (12.5, 34.0),
            "must not select the pre-flip star"
        );
    }

    #[tokio::test]
    async fn guide_rpc_accepted_but_settle_failed_is_not_success() {
        let _slot = sim_singleton_test_lock().lock().await;
        let (port, task) = server(1, true);
        connect(Some("127.0.0.1".into()), Some(port)).await.unwrap();
        let result = start_guiding(0.5, 0.1, 1.0).await;
        disconnect().await.unwrap();
        task.join().unwrap();
        assert!(
            result.is_err(),
            "an accepted guide command is not a settled guider"
        );
    }
    #[tokio::test]
    async fn successful_settle_allows_guiding_to_start() {
        let _slot = sim_singleton_test_lock().lock().await;
        let (port, task) = server(0, true);
        connect(Some("127.0.0.1".into()), Some(port)).await.unwrap();
        let result = start_guiding(0.5, 0.1, 1.0).await;
        disconnect().await.unwrap();
        task.join().unwrap();
        assert!(result.is_ok(), "{result:?}");
    }

    #[tokio::test]
    async fn disconnect_before_new_frame_cannot_select_the_old_star() {
        let _slot = sim_singleton_test_lock().lock().await;
        let (port, task) = server(0, false);
        connect(Some("127.0.0.1".into()), Some(port)).await.unwrap();
        let result = select_fresh_star(None).await;
        disconnect().await.unwrap();
        task.join().unwrap();
        assert!(result.is_err());
    }
}

#[cfg(test)]
mod settle_event_tests {
    use super::*;

    /// PHD2's "timed-out waiting for guider to settle" is not a lost star:
    /// read as one it raised "Guide star lost" while the star stayed locked.
    #[test]
    fn a_failed_settle_is_a_settle_timeout_not_a_lost_star() {
        match settle_done_event(1, "timed-out waiting for guider to settle") {
            GuidingEvent::SettleTimedOut { error } => {
                assert_eq!(error, "timed-out waiting for guider to settle")
            }
            other => panic!("expected SettleTimedOut, got {other:?}"),
        }
        assert!(matches!(
            settle_done_event(0, ""),
            GuidingEvent::Settled { .. }
        ));
    }

    /// PHD2's SettleDone carries no RMS. Tonight's log read "Guiding settled
    /// · RMS 0.00" right after guiding started.
    #[test]
    fn a_phd2_settle_states_no_rms() {
        assert!(matches!(
            settle_done_event(0, ""),
            GuidingEvent::Settled { rms: None }
        ));
    }
}
