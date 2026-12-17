//! PHD2's event server protocol (JSON-RPC over TCP, port 4400 by default),
//! and finding, launching and probing the PHD2 process.
//!
//! Reference: https://github.com/OpenPHDGuiding/phd2/wiki/EventMonitoring

mod graph_rms;
mod guide_trace;

pub use graph_rms::{GraphRms, GuideRmsWindow, PHD2_DEFAULT_GRAPH_LENGTH};
pub use guide_trace::{GuideTrace, GuideTraceStep, GUIDE_TRACE_CAPACITY};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::io::{BufRead, BufReader, Write};
use std::net::TcpStream;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

/// Why a request to PHD2 failed. Each kind displays its message as is.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Phd2Error {
    /// There is no link to PHD2's event server and none is to be made.
    NotConnected(String),
    /// Connecting to PHD2's server, sending to it or reading from it failed.
    Link(String),
    /// PHD2 did not answer in time.
    Timeout(String),
    /// PHD2 answered the request with an error.
    Refused(String),
    /// PHD2's answer was not what the request expects.
    Protocol(String),
    /// Guiding did not settle after a guide or dither.
    Settle(String),
    /// PHD2 answered `get_lock_position` without a numeric x and y: it has no
    /// lock position.
    NoLockPosition(String),
}

impl Phd2Error {
    pub fn message(&self) -> &str {
        match self {
            Self::NotConnected(message)
            | Self::Link(message)
            | Self::Timeout(message)
            | Self::Refused(message)
            | Self::Protocol(message)
            | Self::Settle(message)
            | Self::NoLockPosition(message) => message,
        }
    }

    /// The same kind of failure in other words.
    fn reworded(self, words: impl FnOnce(String) -> String) -> Self {
        match self {
            Self::NotConnected(message) => Self::NotConnected(words(message)),
            Self::Link(message) => Self::Link(words(message)),
            Self::Timeout(message) => Self::Timeout(words(message)),
            Self::Refused(message) => Self::Refused(words(message)),
            Self::Protocol(message) => Self::Protocol(words(message)),
            Self::Settle(message) => Self::Settle(words(message)),
            Self::NoLockPosition(message) => Self::NoLockPosition(words(message)),
        }
    }
}

impl std::fmt::Display for Phd2Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.message())
    }
}

impl std::error::Error for Phd2Error {}

/// An answer helper's own words: an answer it could not read.
impl From<String> for Phd2Error {
    fn from(message: String) -> Self {
        Self::Protocol(message)
    }
}

impl From<Phd2Error> for String {
    fn from(error: Phd2Error) -> Self {
        error.to_string()
    }
}

/// The port PHD2's event server listens on unless the user changed it.
pub const PHD2_DEFAULT_PORT: u16 = 4400;

/// Normalize a PHD2 TCP host for reliable local connections.
///
/// On Windows, `localhost` often resolves to `::1` while PHD2 listens on IPv4
/// `127.0.0.1`, which makes port probes fail and triggers duplicate launches.
pub fn normalize_phd2_tcp_host(host: &str) -> String {
    match host.trim().to_lowercase().as_str() {
        "" | "localhost" | "::1" => "127.0.0.1".to_string(),
        other => other.to_string(),
    }
}

/// Returns true when PHD2's event server accepts TCP connections on [host]:[port].
fn is_phd2_server_listening(host: &str, port: u16) -> bool {
    let host = normalize_phd2_tcp_host(host);
    let Ok(addr) = format!("{host}:{port}").parse() else {
        return false;
    };
    TcpStream::connect_timeout(&addr, Duration::from_millis(500)).is_ok()
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Phd2State {
    Disconnected,
    /// Connected but not guiding
    Connected,
    Calibrating,
    Guiding,
    /// Looping (exposures without guiding)
    Looping,
    Paused,
    /// Settling after dither
    Settling,
    /// Lost lock on guide star
    LostLock,
    /// PHD2 reported a state name we do not recognize. Preserves the raw
    /// string so callers can log or surface it instead of being lied to with
    /// a synthesized `Connected`.
    ///
    /// Why: PHD2 adds states over time (e.g. `GuidingPaused`, `StarFound`),
    /// and mapping an unknown one to `Connected` hides a guiding regression
    /// until the session-end review.
    Unknown(String),
}

#[derive(Debug, Clone, Default)]
pub struct GuideStats {
    /// Root mean square of `RADistanceRaw` over the guiding session's last
    /// steps, guide-camera pixels: how far the star sits from the lock
    /// position, which settle and recovery judgments need. Not the RMS PHD2
    /// shows; that is [`Phd2Client::graph_rms`].
    pub rms_ra: f64,
    /// The same for `DECDistanceRaw`, pixels.
    pub rms_dec: f64,
    /// `hypot(rms_ra, rms_dec)`, pixels.
    pub rms_total: f64,
    /// Peak RA error, pixels.
    pub peak_ra: f64,
    /// Peak Dec error, pixels.
    pub peak_dec: f64,
    pub frame_count: u32,
    pub snr: f64,
    /// Guide star mass (brightness)
    pub star_mass: f64,
    /// PHD2's latest AvgDist: its smoothed guide-star distance from the lock
    /// position, in pixels. 0 until a guide step carries one.
    pub avg_dist: f64,
}

/// Star image data from PHD2
#[derive(Debug, Clone)]
pub struct StarImageData {
    pub frame: u32,
    pub width: u32,
    pub height: u32,
    /// Star centroid X position within the subframe
    pub star_x: f64,
    /// Star centroid Y position within the subframe
    pub star_y: f64,
    /// Raw pixel data (16-bit grayscale, row-major)
    pub pixels: Vec<u8>,
}

/// PHD2 Brain algorithm parameter
#[derive(Debug, Clone)]
pub struct AlgoParam {
    pub name: String,
    pub value: f64,
}

/// Rolling statistics calculator for guide frames
/// Uses Welford's online algorithm for numerically stable variance calculation
#[derive(Debug, Clone)]
pub struct RollingGuideStats {
    max_samples: usize,
    ra_samples: Vec<f64>,
    dec_samples: Vec<f64>,
    snr_samples: Vec<f64>,
    mass_samples: Vec<f64>,
    last_avg_dist: f64,
    /// Running count of all frames
    total_frame_count: u32,
    peak_ra: f64,
    peak_dec: f64,
    cached_stats: GuideStats,
    cache_valid: bool,
}

impl Default for RollingGuideStats {
    fn default() -> Self {
        Self::new(100) // Default to 100 sample window
    }
}

impl RollingGuideStats {
    pub fn new(max_samples: usize) -> Self {
        Self {
            max_samples,
            ra_samples: Vec::with_capacity(max_samples),
            dec_samples: Vec::with_capacity(max_samples),
            snr_samples: Vec::with_capacity(max_samples),
            mass_samples: Vec::with_capacity(max_samples),
            last_avg_dist: 0.0,
            total_frame_count: 0,
            peak_ra: 0.0,
            peak_dec: 0.0,
            cached_stats: GuideStats::default(),
            cache_valid: false,
        }
    }

    pub fn add_frame(&mut self, frame: &GuideFrame) {
        self.total_frame_count += 1;
        self.cache_valid = false;

        if self.ra_samples.len() >= self.max_samples {
            self.ra_samples.remove(0);
            self.dec_samples.remove(0);
            self.snr_samples.remove(0);
            self.mass_samples.remove(0);
        }

        self.ra_samples.push(frame.ra_distance);
        self.dec_samples.push(frame.dec_distance);
        self.snr_samples.push(frame.snr);
        self.mass_samples.push(frame.star_mass);
        if let Some(avg_dist) = frame.avg_dist {
            self.last_avg_dist = avg_dist;
        }

        let ra_abs = frame.ra_distance.abs();
        let dec_abs = frame.dec_distance.abs();
        if ra_abs > self.peak_ra {
            self.peak_ra = ra_abs;
        }
        if dec_abs > self.peak_dec {
            self.peak_dec = dec_abs;
        }
    }

    pub fn get_stats(&mut self) -> GuideStats {
        if self.cache_valid {
            return self.cached_stats.clone();
        }

        let n = self.ra_samples.len();
        if n == 0 {
            return GuideStats::default();
        }

        let ra_sum_sq: f64 = self.ra_samples.iter().map(|x| x * x).sum();
        let rms_ra = (ra_sum_sq / n as f64).sqrt();

        let dec_sum_sq: f64 = self.dec_samples.iter().map(|x| x * x).sum();
        let rms_dec = (dec_sum_sq / n as f64).sqrt();

        // Total RMS (pythagorean)
        let rms_total = (rms_ra * rms_ra + rms_dec * rms_dec).sqrt();

        let snr = self.snr_samples.iter().sum::<f64>() / n as f64;
        let star_mass = self.mass_samples.iter().sum::<f64>() / n as f64;

        self.cached_stats = GuideStats {
            rms_ra,
            rms_dec,
            rms_total,
            peak_ra: self.peak_ra,
            peak_dec: self.peak_dec,
            frame_count: self.total_frame_count,
            snr,
            star_mass,
            avg_dist: self.last_avg_dist,
        };
        self.cache_valid = true;

        self.cached_stats.clone()
    }

    pub fn reset(&mut self) {
        self.ra_samples.clear();
        self.dec_samples.clear();
        self.snr_samples.clear();
        self.mass_samples.clear();
        self.last_avg_dist = 0.0;
        self.total_frame_count = 0;
        self.peak_ra = 0.0;
        self.peak_dec = 0.0;
        self.cache_valid = false;
    }

    pub fn sample_count(&self) -> usize {
        self.ra_samples.len()
    }
}

/// The two statistics the reader thread keeps from PHD2's guide steps.
#[derive(Clone, Default)]
struct GuideStatSinks {
    /// Distance from the lock position over the current guiding session, for
    /// settle and recovery judgments.
    rolling: Arc<Mutex<RollingGuideStats>>,
    /// The RMS PHD2 shows, for display and frame records.
    graph: Arc<Mutex<GuideRmsWindow>>,
    /// Every step with the time it arrived, for the error during one
    /// exposure.
    trace: Arc<Mutex<GuideTrace>>,
}

/// Connection configuration for auto-reconnect
#[derive(Debug, Clone)]
pub struct Phd2ConnectionConfig {
    pub max_reconnect_attempts: u32,
    /// Initial delay between reconnection attempts (ms)
    pub initial_reconnect_delay_ms: u64,
    /// Maximum delay between reconnection attempts (ms)
    pub max_reconnect_delay_ms: u64,
    pub auto_reconnect: bool,
}

impl Default for Phd2ConnectionConfig {
    fn default() -> Self {
        Self {
            max_reconnect_attempts: 5,
            initial_reconnect_delay_ms: 1000,
            max_reconnect_delay_ms: 30000,
            auto_reconnect: true,
        }
    }
}

#[derive(Debug, Clone)]
pub struct GuideFrame {
    pub frame: u32,
    pub timestamp: f64,
    /// RA offset in arcseconds
    pub ra_distance: f64,
    /// Dec offset in arcseconds
    pub dec_distance: f64,
    /// RA guide pulse duration (ms)
    pub ra_duration: i32,
    /// Dec guide pulse duration (ms)
    pub dec_duration: i32,
    /// RA guide direction ("East" or "West")
    pub ra_direction: String,
    /// Dec guide direction ("North" or "South")
    pub dec_direction: String,
    pub snr: f64,
    /// Guide star mass (brightness)
    pub star_mass: f64,
    pub star_x: f64,
    pub star_y: f64,
    /// PHD2's AvgDist: its smoothed guide-star distance from the lock
    /// position, in pixels. `None` when the step did not carry one.
    pub avg_dist: Option<f64>,
}

#[derive(Debug, Clone)]
pub enum Phd2Event {
    StateChanged(Phd2State),
    GuideStep(GuideFrame),
    SettleBegin,
    SettleDone {
        /// PHD2 settle status: 0 = success, non-zero = settle failed.
        status: i32,
        /// Human-readable error string when `status != 0` (empty on success).
        error: String,
        total_frames: u32,
        dropped_frames: u32,
    },
    StarLost,
    StarSelected {
        x: f64,
        y: f64,
    },
    /// PHD2 moved its lock position for a dither, whoever asked for it
    /// (`GuidingDithered`): the offset in guide-camera pixels.
    Dithered {
        dx: f64,
        dy: f64,
    },
    CalibrationComplete,
    Alert {
        message: String,
        alert_type: String,
    },
    /// Connection lost
    Disconnected,
    Error(String),
}

/// PHD2 JSON-RPC messages
#[derive(Serialize)]
struct JsonRpcRequest {
    method: String,
    /// PHD2 rejects `"params": null` (-32600). Omit the field when there are
    /// no parameters (matches PHD2 wiki examples: `{"method":"…","id":N}`).
    #[serde(skip_serializing_if = "Option::is_none")]
    params: Option<serde_json::Value>,
    id: u32,
}

#[derive(Deserialize, Debug)]
struct JsonRpcResponse {
    result: Option<serde_json::Value>,
    error: Option<JsonRpcError>,
}

#[derive(Deserialize, Debug)]
struct JsonRpcError {
    #[allow(dead_code)]
    code: i32,
    message: String,
}

#[derive(Deserialize, Debug)]
#[allow(dead_code)]
struct Phd2EventMessage {
    #[serde(rename = "Event")]
    event: String,
    #[serde(rename = "Timestamp")]
    timestamp: Option<f64>,
    #[serde(rename = "Host")]
    host: Option<String>,
    #[serde(rename = "Inst")]
    inst: Option<u32>,
    // Event-specific fields stored in remaining
    #[serde(flatten)]
    extra: serde_json::Value,
}

type Phd2EventCallback = Arc<Mutex<dyn Fn(Phd2Event) + Send>>;

/// Outcome of a PHD2 settle (after `guide` or `dither`), populated by the
/// reader thread when a `SettleDone` event arrives.
#[derive(Debug, Clone)]
pub struct SettleOutcome {
    /// PHD2 settle status: 0 = success, non-zero = failed.
    pub status: i32,
    /// Error string when the settle failed (empty on success).
    pub error: String,
    pub total_frames: u32,
    pub dropped_frames: u32,
}

/// Why a settle did not succeed.
#[derive(Debug, Clone, PartialEq)]
pub enum SettleError {
    /// PHD2 ended the settle with a non-zero status: the guider did not settle
    /// inside its time limit, in PHD2's own words.
    Failed { status: i32, error: String },
    /// PHD2 sent no `SettleDone` within the time the caller waited.
    NotReported { waited: Duration },
    /// A newer guide or dither replaced this settle.
    Superseded { expected: u64, found: u64 },
    /// PHD2 disconnected during the settle.
    Disconnected,
}

impl SettleError {
    /// Whether the guider ran out of time to settle, as opposed to the settle
    /// being replaced or PHD2 going away.
    pub fn ran_out_of_time(&self) -> bool {
        matches!(self, Self::Failed { .. } | Self::NotReported { .. })
    }
}

impl std::fmt::Display for SettleError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Failed { status, error } => write!(
                f,
                "PHD2 settle failed (status {status}): {}",
                if error.is_empty() {
                    "no error detail"
                } else {
                    error
                }
            ),
            Self::NotReported { waited } => write!(
                f,
                "PHD2 settle did not complete within {:.1}s",
                waited.as_secs_f64()
            ),
            Self::Superseded { expected, found } => write!(
                f,
                "PHD2 settle wait superseded (expected generation {expected}, found {found})"
            ),
            Self::Disconnected => f.write_str("PHD2 disconnected while waiting for settle"),
        }
    }
}

impl std::error::Error for SettleError {}

/// A detached handle that can wait for the current settle to complete WITHOUT
/// borrowing the `Phd2Client`.
///
/// Why: the bridge's dither holds a global async write-lock over the
/// PHD2 client storage. Blocking on the multi-second settle while holding that
/// lock would stall every other PHD2 operation (status polls, stop, etc.). The
/// bridge instead issues the dither RPC under the lock, takes one of these
/// handles (which only clones the shared `Arc`s), releases the storage lock,
/// and polls the handle on a blocking task.
#[derive(Clone)]
pub struct SettleWaiter {
    settle_tracker: Arc<Mutex<SettleTracker>>,
    generation: u64,
}

impl SettleWaiter {
    /// The settle's result if it is decided: PHD2 reported `SettleDone`, the
    /// settle was superseded, or PHD2 disconnected. `None` while it runs.
    ///
    /// Same fail-closed contract as [`Self::wait`]: a non-zero PHD2 status,
    /// a disconnect or a superseding settle are `Err`.
    pub fn check(&self) -> Option<Result<SettleOutcome, SettleError>> {
        {
            let mut tracker = match self.settle_tracker.lock() {
                Ok(t) => t,
                Err(poison) => poison.into_inner(),
            };
            if tracker.generation != self.generation {
                return Some(Err(SettleError::Superseded {
                    expected: self.generation,
                    found: tracker.generation,
                }));
            }
            if let Some(outcome) = tracker.outcome.take() {
                tracker.awaiting = false;
                if outcome.status == 0 {
                    return Some(Ok(outcome));
                }
                return Some(Err(SettleError::Failed {
                    status: outcome.status,
                    error: outcome.error,
                }));
            }
        }
        let tracker = self
            .settle_tracker
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        if !tracker.recovering
            && !tracker
                .connection
                .as_ref()
                .is_some_and(|c| c.running.load(Ordering::SeqCst))
        {
            return Some(Err(SettleError::Disconnected));
        }
        None
    }

    /// PHD2 starts the settle clock only after calibration finishes.
    pub fn is_calibrating(&self) -> bool {
        let tracker = self
            .settle_tracker
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        tracker.connection.as_ref().is_some_and(|connection| {
            let state = connection.state.lock().unwrap_or_else(|p| p.into_inner());
            matches!(*state, Phd2State::Calibrating)
        })
    }

    /// Block until the armed settle completes or [timeout] elapses.
    ///
    /// Fail closed: non-zero PHD2 status, timeout, disconnect, or a
    /// superseding settle all return `Err`.
    pub fn wait(&self, timeout: Duration) -> Result<SettleOutcome, SettleError> {
        let deadline = Instant::now() + timeout;
        loop {
            if let Some(result) = self.check() {
                return result;
            }
            if Instant::now() >= deadline {
                return Err(SettleError::NotReported { waited: timeout });
            }
            thread::sleep(Duration::from_millis(100));
        }
    }
}

/// Tracks the in-flight settle so a caller (e.g. `dither`) can block until
/// PHD2 asynchronously reports completion via `SettleDone`.
///
/// Why: PHD2's `dither`/`guide` RPCs return immediately; the actual settle
/// completes seconds later and is announced ONLY by the `SettleDone` event on
/// the event channel. Without correlating the RPC with that event, the
/// sequencer resumed exposing mid-settle and trailed every sub after a dither.
#[derive(Debug, Default)]
struct SettleTracker {
    /// Monotonic generation incremented each time a settle is armed. The
    /// reader thread only records an outcome whose generation matches, so a
    /// stale `SettleDone` from a previous/aborted settle cannot satisfy a new
    /// wait.
    generation: u64,
    /// Whether a settle is currently armed and awaiting `SettleDone`.
    awaiting: bool,
    /// The outcome of the most recent settle for the armed generation.
    outcome: Option<SettleOutcome>,
    /// A read-only RPC may replace the transport without replacing the
    /// acknowledged guide/dither operation running inside PHD2.
    recovering: bool,
    connection: Option<SettleConnection>,
}

#[derive(Debug)]
struct SettleConnection {
    running: Arc<AtomicBool>,
    state: Arc<Mutex<Phd2State>>,
}

/// The star PHD2 measured in a looping frame once a star is selected.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct LoopingStar {
    /// This connection's count of looping frames when the star was measured
    /// (see [`Phd2Client::looping_frame_count`]).
    pub frame: u64,
    pub snr: f64,
    pub star_mass: f64,
}

/// Looping frames received on a connection, and the star the latest one
/// measured.
#[derive(Debug, Default)]
struct LoopingFrames {
    count: std::sync::atomic::AtomicU64,
    star: Mutex<Option<LoopingStar>>,
}

impl LoopingFrames {
    /// Count a `LoopingExposures` event. PHD2 adds `SNR` and `StarMass` only
    /// when a star is selected; a frame without them clears the last star.
    fn record(&self, extra: &serde_json::Value) {
        let frame = self.count.fetch_add(1, Ordering::SeqCst) + 1;
        let field = |name: &str| extra.get(name).and_then(|v| v.as_f64());
        let star = match (field("SNR"), field("StarMass")) {
            (Some(snr), Some(star_mass)) => Some(LoopingStar {
                frame,
                snr,
                star_mass,
            }),
            _ => None,
        };
        match self.star.lock() {
            Ok(mut last) => *last = star,
            Err(poison) => *poison.into_inner() = star,
        }
    }
}

/// PHD2 client for real guiding control.
///
/// Uses a single reader thread for the TCP socket to avoid race conditions
/// between event monitoring and RPC request/response handling.
/// The reader thread routes:
///   - JSON-RPC responses (messages with "id") to pending request waiters
///   - PHD2 events (messages with "Event") to the event callback
pub struct Phd2Client {
    /// Write half of the TCP stream for sending commands
    write_stream: Option<TcpStream>,
    /// Explicit disconnect disables automatic transport recovery.
    connection_wanted: bool,
    received_lines: Arc<std::sync::atomic::AtomicU64>,
    host: String,
    port: u16,
    request_id: u32,
    running: Arc<AtomicBool>,
    event_callback: Option<Phd2EventCallback>,
    stats: GuideStatSinks,
    config: Phd2ConnectionConfig,
    state: Arc<Mutex<Phd2State>>,
    reconnect_attempts: Arc<std::sync::atomic::AtomicU32>,
    /// Registry of pending RPC response senders, keyed by request ID.
    /// The reader thread sends response lines to the matching sender.
    response_registry: Arc<Mutex<HashMap<u32, mpsc::Sender<String>>>>,
    /// Suppress `Phd2Event::Disconnected` while we intentionally tear down the socket.
    suppress_disconnect_events: Arc<AtomicBool>,
    /// Tracks the in-flight settle so `dither`/`wait_for_settle` can block on
    /// PHD2's asynchronous `SettleDone` event and fail closed on failure.
    settle_tracker: Arc<Mutex<SettleTracker>>,
    looping: Arc<LoopingFrames>,
}

impl Phd2Client {
    pub fn new(host: &str, port: u16) -> Self {
        Self {
            write_stream: None,
            connection_wanted: false,
            received_lines: Arc::new(std::sync::atomic::AtomicU64::new(0)),
            host: normalize_phd2_tcp_host(host),
            port,
            request_id: 0,
            running: Arc::new(AtomicBool::new(false)),
            event_callback: None,
            stats: GuideStatSinks::default(),
            config: Phd2ConnectionConfig::default(),
            state: Arc::new(Mutex::new(Phd2State::Disconnected)),
            reconnect_attempts: Arc::new(std::sync::atomic::AtomicU32::new(0)),
            response_registry: Arc::new(Mutex::new(HashMap::new())),
            suppress_disconnect_events: Arc::new(AtomicBool::new(false)),
            settle_tracker: Arc::new(Mutex::new(SettleTracker::default())),
            looping: Arc::new(LoopingFrames::default()),
        }
    }

    pub fn with_config(host: &str, port: u16, config: Phd2ConnectionConfig) -> Self {
        Self {
            write_stream: None,
            connection_wanted: false,
            received_lines: Arc::new(std::sync::atomic::AtomicU64::new(0)),
            host: normalize_phd2_tcp_host(host),
            port,
            request_id: 0,
            running: Arc::new(AtomicBool::new(false)),
            event_callback: None,
            stats: GuideStatSinks::default(),
            config,
            state: Arc::new(Mutex::new(Phd2State::Disconnected)),
            reconnect_attempts: Arc::new(std::sync::atomic::AtomicU32::new(0)),
            response_registry: Arc::new(Mutex::new(HashMap::new())),
            suppress_disconnect_events: Arc::new(AtomicBool::new(false)),
            settle_tracker: Arc::new(Mutex::new(SettleTracker::default())),
            looping: Arc::new(LoopingFrames::default()),
        }
    }

    /// Connect to PHD2 on localhost with default port
    pub fn localhost() -> Self {
        Self::new("127.0.0.1", PHD2_DEFAULT_PORT)
    }

    pub fn get_rolling_stats(&self) -> GuideStats {
        // Why: `std::sync::Mutex::lock()` only fails on
        // *poison* (a previous holder panicked while the guard was live).
        // The lock holders here (`add_frame`, `get_stats`, `reset`) are pure
        // arithmetic — none can panic in production. If poison ever does
        // occur the runtime is already in an unrecoverable state; returning
        // default zeroed stats keeps the UI from crashing while the warning
        // emitted at the poison site (reader thread) surfaces the cause.
        match self.stats.rolling.lock() {
            Ok(mut s) => s.get_stats(),
            Err(poison) => {
                tracing::error!(
                    "PHD2: rolling_stats mutex poisoned: {} — returning zeroed GuideStats",
                    poison
                );
                GuideStats::default()
            }
        }
    }

    /// The guide RMS as PHD2's graph shows it (see [`GuideRmsWindow`]).
    pub fn graph_rms(&self) -> GraphRms {
        match self.stats.graph.lock() {
            Ok(window) => window.rms(),
            Err(poison) => poison.into_inner().rms(),
        }
    }

    /// The guide steps that arrived from `from_unix_ms` to `to_unix_ms`.
    pub fn guide_trace_between(&self, from_unix_ms: i64, to_unix_ms: i64) -> Vec<GuideTraceStep> {
        match self.stats.trace.lock() {
            Ok(trace) => trace.between(from_unix_ms, to_unix_ms),
            Err(poison) => poison.into_inner().between(from_unix_ms, to_unix_ms),
        }
    }

    pub fn reset_stats(&self) {
        if let Ok(mut stats) = self.stats.rolling.lock() {
            stats.reset();
        }
    }

    pub fn get_state(&self) -> Phd2State {
        // Why: Mutex poison here would mean the reader
        // thread crashed mid-update. The TCP connection is therefore
        // effectively dead from our side regardless of the device's view;
        // reporting `Disconnected` matches reality. We log so the operator
        // can correlate the poison with whatever caused the reader panic.
        match self.state.lock() {
            Ok(s) => s.clone(),
            Err(poison) => {
                tracing::error!(
                    "PHD2: state mutex poisoned: {} — reporting Disconnected",
                    poison
                );
                Phd2State::Disconnected
            }
        }
    }

    pub fn set_event_callback<F>(&mut self, callback: F)
    where
        F: Fn(Phd2Event) + Send + 'static,
    {
        self.event_callback = Some(Arc::new(Mutex::new(callback)));
    }

    /// Attempt to reconnect with exponential backoff
    pub fn reconnect(&mut self) -> Result<(), Phd2Error> {
        if !self.config.auto_reconnect {
            return Err(Phd2Error::NotConnected(
                "Auto-reconnect is disabled".to_string(),
            ));
        }

        let max_attempts = self.config.max_reconnect_attempts;
        let mut delay = self.config.initial_reconnect_delay_ms;

        for attempt in 1..=max_attempts {
            self.reconnect_attempts
                .store(attempt, std::sync::atomic::Ordering::SeqCst);
            tracing::info!("PHD2 reconnection attempt {}/{}", attempt, max_attempts);

            match self.connect() {
                Ok(()) => {
                    self.reconnect_attempts
                        .store(0, std::sync::atomic::Ordering::SeqCst);
                    tracing::info!("PHD2 reconnection successful");
                    return Ok(());
                }
                Err(e) => {
                    tracing::warn!("PHD2 reconnection failed: {}", e);
                    if attempt < max_attempts {
                        std::thread::sleep(Duration::from_millis(delay));
                        delay = (delay * 2).min(self.config.max_reconnect_delay_ms);
                    }
                }
            }
        }

        Err(Phd2Error::Link(format!(
            "Failed to reconnect after {} attempts",
            max_attempts
        )))
    }

    /// Wait until PHD2 responds to RPC after the TCP connection is established.
    ///
    /// PHD2 sends initial event messages on connect; the server may not answer
    /// RPC until that burst completes. Retries avoid racing `get_app_state`.
    pub fn wait_until_ready(&mut self, timeout: Duration) -> Result<(), Phd2Error> {
        let deadline = Instant::now() + timeout;
        let mut last_error = Phd2Error::Timeout("PHD2 did not respond".to_string());

        while Instant::now() < deadline {
            match self.get_app_state() {
                Ok(_) => return Ok(()),
                Err(e) => {
                    last_error = e;
                    std::thread::sleep(Duration::from_millis(200));
                }
            }
        }

        Err(Phd2Error::Timeout(format!(
            "PHD2 did not become ready within {}s: {}",
            timeout.as_secs(),
            last_error
        )))
    }

    pub fn connect(&mut self) -> Result<(), Phd2Error> {
        self.connect_with_settle(None)
    }

    fn connect_with_settle(
        &mut self,
        settle: Option<Arc<Mutex<SettleTracker>>>,
    ) -> Result<(), Phd2Error> {
        self.close_transport();
        self.connection_wanted = true;

        let addr = format!("{}:{}", self.host, self.port);
        tracing::info!("Connecting to PHD2 at {}", addr);

        let stream = TcpStream::connect_timeout(
            &addr
                .parse()
                .map_err(|e| Phd2Error::Link(format!("Invalid address: {}", e)))?,
            Duration::from_secs(5),
        )
        .map_err(|e| Phd2Error::Link(format!("Failed to connect to PHD2: {}", e)))?;

        stream
            .set_write_timeout(Some(Duration::from_secs(5)))
            .map_err(|e| Phd2Error::Link(format!("Failed to set write timeout: {e}")))?;

        // Clone the stream: one for reading (event listener), one for writing (commands)
        let read_stream = stream
            .try_clone()
            .map_err(|e| Phd2Error::Link(format!("Failed to clone stream for reader: {}", e)))?;
        read_stream
            .set_read_timeout(Some(Duration::from_millis(100)))
            .map_err(|e| Phd2Error::Link(format!("Failed to set read timeout: {}", e)))?;

        // Reader state is transport-local. An acknowledged settle may follow
        // read-only recovery, but explicit reconnect starts a new operation.
        self.running = Arc::new(AtomicBool::new(true));
        self.suppress_disconnect_events = Arc::new(AtomicBool::new(false));
        self.state = Arc::new(Mutex::new(Phd2State::Connected));
        self.response_registry = Arc::new(Mutex::new(HashMap::new()));
        self.settle_tracker =
            settle.unwrap_or_else(|| Arc::new(Mutex::new(SettleTracker::default())));
        {
            let mut tracker = self
                .settle_tracker
                .lock()
                .unwrap_or_else(|p| p.into_inner());
            tracker.connection = Some(SettleConnection {
                running: Arc::clone(&self.running),
                state: Arc::clone(&self.state),
            });
            tracker.recovering = false;
        }
        self.looping = Arc::new(LoopingFrames::default());
        self.stats = GuideStatSinks::default();
        self.received_lines = Arc::new(std::sync::atomic::AtomicU64::new(0));
        self.write_stream = Some(stream);

        self.start_event_listener(read_stream);

        tracing::info!("Connected to PHD2");
        Ok(())
    }

    pub fn disconnect(&mut self) {
        self.connection_wanted = false;
        self.close_transport();
    }

    /// Retire this connection without changing the operator's connect intent.
    fn close_transport(&mut self) {
        self.suppress_disconnect_events
            .store(true, std::sync::atomic::Ordering::SeqCst);
        self.running.store(false, Ordering::SeqCst);
        if let Some(stream) = self.write_stream.take() {
            let _ = stream.shutdown(std::net::Shutdown::Both);
        }

        // Clear any pending response waiters so they don't hang
        if let Ok(mut registry) = self.response_registry.lock() {
            registry.clear();
        }

        if let Ok(mut state) = self.state.lock() {
            *state = Phd2State::Disconnected;
        }

        tracing::info!("Disconnected from PHD2");
    }

    pub fn is_connected(&self) -> bool {
        self.write_stream.is_some() && self.running.load(Ordering::SeqCst)
    }

    /// Start the event listener thread.
    ///
    /// This single thread owns the read side of the TCP stream and routes
    /// all incoming lines:
    ///   - JSON-RPC responses (lines containing "id") -> pending request waiter
    ///   - PHD2 events (lines containing "Event") -> event callback
    ///
    /// Uses manual line reading instead of BufReader::lines() to avoid data
    /// loss when read timeouts occur mid-line. A persistent line buffer
    /// accumulates bytes across read calls until a complete newline-terminated
    /// line is available.
    fn start_event_listener(&self, read_stream: TcpStream) {
        let running = Arc::clone(&self.running);
        let callback = self.event_callback.clone();
        let stats = self.stats.clone();
        let state = Arc::clone(&self.state);
        let response_registry = Arc::clone(&self.response_registry);
        let suppress_disconnect_events = Arc::clone(&self.suppress_disconnect_events);
        let settle_tracker = Arc::clone(&self.settle_tracker);
        let looping = Arc::clone(&self.looping);
        let received_lines = Arc::clone(&self.received_lines);

        thread::spawn(move || {
            tracing::info!("PHD2: Reader thread started");
            let mut reader = BufReader::new(read_stream);
            // Persistent line buffer: survives across read timeouts so partial
            // lines are not lost when the 100ms read timeout fires mid-line.
            // read_line() appends to this buffer; we only clear it after
            // successfully processing a complete line.
            let mut line_buf = String::new();

            loop {
                if !running.load(Ordering::SeqCst) {
                    tracing::info!("PHD2: Reader thread stopping (running=false)");
                    break;
                }

                let result = reader.read_line(&mut line_buf);
                if !running.load(Ordering::SeqCst) {
                    break;
                }
                match result {
                    Ok(0) => {
                        tracing::info!("PHD2: Reader thread got EOF, connection closed");
                        running.store(false, Ordering::SeqCst);
                        let request_waiting = response_registry
                            .lock()
                            .map(|mut registry| {
                                let waiting = !registry.is_empty();
                                registry.clear();
                                waiting
                            })
                            .unwrap_or(false);
                        if let Ok(mut s) = state.lock() {
                            *s = Phd2State::Disconnected;
                        }
                        // A waiting RPC owns its bounded recovery. Emitting a
                        // disconnect now would make the UI tear down its replacement.
                        if !request_waiting && !suppress_disconnect_events.load(Ordering::SeqCst) {
                            if let Some(ref cb) = callback {
                                if let Ok(cb) = cb.lock() {
                                    cb(Phd2Event::Disconnected);
                                }
                            }
                        }
                        break;
                    }
                    Ok(_n) => {
                        // read_line returns Ok(n) where n includes the \n.
                        // Only process if we have a complete line (ends with \n).
                        if !line_buf.ends_with('\n') {
                            // Partial line in buffer - keep accumulating
                            continue;
                        }

                        // Got a complete line (terminated by \n)
                        let json = line_buf.trim();
                        if json.is_empty() {
                            line_buf.clear();
                            continue;
                        }

                        received_lines.fetch_add(1, Ordering::Relaxed);
                        Self::process_line(
                            json,
                            &response_registry,
                            &stats,
                            &state,
                            &callback,
                            &settle_tracker,
                            &looping,
                        );

                        line_buf.clear();
                    }
                    Err(e) => {
                        if e.kind() == std::io::ErrorKind::WouldBlock
                            || e.kind() == std::io::ErrorKind::TimedOut
                        {
                            // Read timeout - normal polling interval.
                            // IMPORTANT: Do NOT clear line_buf here. If read_line()
                            // already moved bytes from BufReader's internal buffer
                            // into line_buf before the timeout, those bytes are
                            // preserved. On the next read_line() call, it will
                            // continue appending to line_buf.
                            continue;
                        }

                        tracing::warn!("PHD2: Read error (kind={:?}): {}", e.kind(), e);

                        running.store(false, Ordering::SeqCst);
                        let request_waiting = response_registry
                            .lock()
                            .map(|mut registry| {
                                let waiting = !registry.is_empty();
                                registry.clear();
                                waiting
                            })
                            .unwrap_or(false);
                        if let Ok(mut s) = state.lock() {
                            *s = Phd2State::Disconnected;
                        }

                        // A waiting RPC owns its bounded recovery. Emitting a
                        // disconnect now would make the UI tear down its replacement.
                        if !request_waiting && !suppress_disconnect_events.load(Ordering::SeqCst) {
                            if let Some(ref cb) = callback {
                                if let Ok(cb) = cb.lock() {
                                    cb(Phd2Event::Disconnected);
                                }
                            }
                        }
                        break;
                    }
                }
            }

            tracing::info!("PHD2: Reader thread exited");
        });
    }

    /// Process a single complete JSON line from the PHD2 TCP stream.
    ///
    /// Routes the line to either the response registry (for JSON-RPC responses)
    /// or the event callback (for PHD2 events).
    fn process_line(
        json: &str,
        response_registry: &Arc<Mutex<HashMap<u32, mpsc::Sender<String>>>>,
        stats: &GuideStatSinks,
        state: &Arc<Mutex<Phd2State>>,
        callback: &Option<Phd2EventCallback>,
        settle_tracker: &Arc<Mutex<SettleTracker>>,
        looping: &LoopingFrames,
    ) {
        let parsed: serde_json::Value = match serde_json::from_str(json) {
            Ok(v) => v,
            Err(e) => {
                tracing::warn!("PHD2: Failed to parse JSON line: {} (line: {})", e, json);
                return;
            }
        };

        // JSON-RPC response (numeric id) — includes success and error bodies.
        if let Some(id_val) = parsed.get("id") {
            if let Some(id) = id_val.as_u64() {
                let id = id as u32;
                if let Ok(mut registry) = response_registry.lock() {
                    if let Some(sender) = registry.remove(&id) {
                        if let Err(e) = sender.send(json.to_string()) {
                            tracing::warn!("PHD2: Failed to send response for id {}: {}", id, e);
                        }
                    } else {
                        tracing::debug!("PHD2: Received response for unknown id {}", id);
                    }
                }
                return;
            }
            // PHD2 may return parse/validation errors with `"id": null`; not an event.
            if id_val.is_null() && parsed.get("error").is_some() {
                tracing::debug!("PHD2: Ignoring JSON-RPC error with null id: {}", json);
                return;
            }
        }

        // Otherwise treat as event message
        match serde_json::from_str::<Phd2EventMessage>(json) {
            Ok(event_msg) => {
                if event_msg.event == "LoopingExposures"
                    && event_msg
                        .extra
                        .get("Frame")
                        .and_then(|v| v.as_u64())
                        .is_some()
                {
                    looping.record(&event_msg.extra);
                }
                // Every looping/guide frame is an event (~1 Hz); trace, don't info.
                tracing::debug!("PHD2: Received event: {}", event_msg.event);
                // A new guiding session starts a new RMS window. Samples from
                // before the guider was stopped and started again describe
                // guiding that has ended, and left in place they kept a
                // re-acquired guider over the recovery settle bound for the
                // next hundred frames.
                if event_msg.event == "StartGuiding" {
                    if let Ok(mut rolling) = stats.rolling.lock() {
                        rolling.reset();
                    }
                }
                if let Ok(mut graph) = stats.graph.lock() {
                    match event_msg.event.as_str() {
                        "GuidingDithered" => graph.dithered(),
                        "SettleBegin" => graph.settle_began(),
                        "SettleDone" => graph.settle_done(),
                        _ => {}
                    }
                }
                if let Some(event) = parse_phd2_event(&event_msg) {
                    if let Phd2Event::GuideStep(ref frame) = event {
                        if let Ok(mut rolling) = stats.rolling.lock() {
                            rolling.add_frame(frame);
                        }
                        if let Ok(mut graph) = stats.graph.lock() {
                            graph.guide_step(frame.ra_distance, frame.dec_distance);
                        }
                        if let Ok(mut trace) = stats.trace.lock() {
                            trace.record_now(frame.ra_distance, frame.dec_distance);
                        }
                    }

                    if let Phd2Event::StateChanged(ref new_state) = event {
                        if let Ok(mut s) = state.lock() {
                            *s = new_state.clone();
                        }
                    }

                    // Record settle completion so a blocking `wait_for_settle`
                    // (called by `dither`) can observe the outcome and fail
                    // closed on a non-zero PHD2 settle status. Only record while
                    // a settle is armed so a stray/duplicate SettleDone cannot
                    // prematurely release a future wait.
                    if let Phd2Event::SettleDone {
                        status,
                        ref error,
                        total_frames,
                        dropped_frames,
                    } = event
                    {
                        if let Ok(mut tracker) = settle_tracker.lock() {
                            if tracker.awaiting
                                && tracker
                                    .connection
                                    .as_ref()
                                    .is_some_and(|connection| Arc::ptr_eq(&connection.state, state))
                            {
                                tracker.awaiting = false;
                                tracker.outcome = Some(SettleOutcome {
                                    status,
                                    error: error.clone(),
                                    total_frames,
                                    dropped_frames,
                                });
                            } else {
                                tracing::debug!(
                                    "PHD2: SettleDone received with no settle armed (status={})",
                                    status
                                );
                            }
                        }
                    }

                    if let Some(ref cb) = callback {
                        tracing::debug!("PHD2: Dispatching event to callback: {:?}", event);
                        match cb.lock() {
                            Ok(cb) => {
                                cb(event);
                                tracing::debug!("PHD2: Event callback completed successfully");
                            }
                            Err(e) => {
                                tracing::error!("PHD2: Event callback mutex poisoned: {}", e);
                            }
                        }
                    } else {
                        tracing::warn!("PHD2: No event callback registered, dropping event");
                    }
                } else {
                    tracing::debug!("PHD2: Unhandled event type: {}", event_msg.event);
                }
            }
            Err(e) => {
                tracing::warn!(
                    "PHD2: Failed to parse event message: {} (line: {})",
                    e,
                    json
                );
            }
        }
    }

    /// Send a JSON-RPC request and wait for the response.
    ///
    /// The write half of the stream is used to send the request.
    /// A one-shot channel is registered in the response registry so the
    /// reader thread can route the matching response back to us.
    fn send_request(
        &mut self,
        method: &str,
        params: Option<serde_json::Value>,
    ) -> Result<serde_json::Value, Phd2Error> {
        self.ensure_connected()?;
        self.send_request_connected(method, params)
    }

    fn ensure_connected(&mut self) -> Result<(), Phd2Error> {
        if !self.is_connected() {
            if !self.connection_wanted || !self.config.auto_reconnect {
                return Err(Phd2Error::NotConnected("Not connected to PHD2".to_string()));
            }
            self.connect()?;
        }
        Ok(())
    }

    fn send_request_connected(
        &mut self,
        method: &str,
        params: Option<serde_json::Value>,
    ) -> Result<serde_json::Value, Phd2Error> {
        // Reads and stopping capture are idempotent. A timed-out dither or
        // guide may already have executed, so never replay those implicitly.
        let can_retry = method.starts_with("get_") || method == "stop_capture";
        let response = self.request_response(method, params.clone());
        let response_line = match response {
            Ok(line) => line,
            Err(first) => {
                tracing::warn!("PHD2 transport failed: {first}; retiring socket");
                let pending_settle = if method.starts_with("get_") && self.config.auto_reconnect {
                    let mut tracker = self
                        .settle_tracker
                        .lock()
                        .unwrap_or_else(|p| p.into_inner());
                    if tracker.awaiting || tracker.outcome.is_some() {
                        tracker.recovering = true;
                        Some(Arc::clone(&self.settle_tracker))
                    } else {
                        None
                    }
                } else {
                    None
                };
                self.close_transport();
                if !can_retry || !self.config.auto_reconnect {
                    self.report_disconnect();
                    return Err(first);
                }
                if let Err(error) = self.connect_with_settle(pending_settle.clone()) {
                    if let Some(tracker) = pending_settle {
                        tracker.lock().unwrap_or_else(|p| p.into_inner()).recovering = false;
                    }
                    self.report_disconnect();
                    return Err(
                        first.reworded(|first| format!("{first}; reconnect failed: {error}"))
                    );
                }
                match self.request_response(method, params) {
                    Ok(line) => {
                        tracing::info!("PHD2 RPC recovered on a new connection: {method}");
                        line
                    }
                    Err(error) => {
                        self.close_transport();
                        self.report_disconnect();
                        return Err(first.reworded(|first| {
                            format!("{first}; fresh connection also failed: {error}")
                        }));
                    }
                }
            }
        };

        let resp: JsonRpcResponse = serde_json::from_str(&response_line)
            .map_err(|e| Phd2Error::Protocol(format!("Failed to parse response: {}", e)))?;

        if let Some(error) = resp.error {
            return Err(Phd2Error::Refused(format!("PHD2 error: {}", error.message)));
        }

        // Why: per JSON-RPC 2.0, a response with no `error`
        // is REQUIRED to contain `result`, but PHD2 RPC methods that semantically
        // return void (`set_connected`, `loop`, `stop_capture`, etc.) ship
        // `{"jsonrpc":"2.0","result":0,"id":N}` — or, on older builds, just
        // omit `result`. Substituting `Null` here is the documented contract:
        // void-returning callers ignore the value, value-returning callers
        // immediately downcast (`.as_str()`/`.as_array()` etc.) and would
        // already fail on `Null` with a clear "expected …" error rather than
        // bubbling a confusing "missing result" message.
        Ok(resp.result.unwrap_or(serde_json::Value::Null))
    }

    fn report_disconnect(&self) {
        if let Some(callback) = &self.event_callback {
            if let Ok(callback) = callback.lock() {
                callback(Phd2Event::Disconnected);
            }
        }
    }

    /// Send once, returning only transport errors here. JSON-RPC application
    /// errors are handled by the caller and never cause a reconnect/replay.
    fn request_response(
        &mut self,
        method: &str,
        params: Option<serde_json::Value>,
    ) -> Result<String, Phd2Error> {
        self.request_id = self.request_id.wrapping_add(1);
        let request_id = self.request_id;
        let request = JsonRpcRequest {
            method: method.to_string(),
            params,
            id: request_id,
        };
        let mut json = serde_json::to_string(&request)
            .map_err(|e| Phd2Error::Protocol(format!("Failed to serialize request: {e}")))?;
        json.push_str("\r\n");
        let (tx, rx) = mpsc::channel::<String>();
        self.response_registry
            .lock()
            .map_err(|e| Phd2Error::Link(format!("Failed to lock response registry: {e}")))?
            .insert(request_id, tx);
        let lines_before = self.received_lines.load(Ordering::Relaxed);
        let stream = self
            .write_stream
            .as_mut()
            .ok_or_else(|| Phd2Error::NotConnected("Not connected to PHD2".to_string()))?;
        // Submit the JSON and its delimiter together, with a bounded write.
        stream.write_all(json.as_bytes()).map_err(|e| {
            Phd2Error::Link(format!("Failed to send '{method}' (id={request_id}): {e}"))
        })?;
        tracing::debug!("PHD2 sent {method} (id={request_id}, bytes={})", json.len());
        rx.recv_timeout(Duration::from_secs(10)).map_err(|e| {
            let received = self.received_lines.load(Ordering::Relaxed) - lines_before;
            match e {
                mpsc::RecvTimeoutError::Timeout => Phd2Error::Timeout(format!(
                    "Request '{method}' timed out (id={request_id}, {} bytes written, {received} incoming lines while waiting)",
                    json.len()
                )),
                mpsc::RecvTimeoutError::Disconnected => Phd2Error::Link(format!(
                    "PHD2 connection closed waiting for '{method}' (id={request_id})"
                )),
            }
        })
    }

    pub fn get_app_state(&mut self) -> Result<Phd2State, Phd2Error> {
        let result = self.send_request("get_app_state", None)?;
        let state_str = result
            .as_str()
            .ok_or_else(|| format!("get_app_state: expected string, got {}", result))?;
        Ok(parse_phd2_app_state(state_str))
    }

    pub fn get_connected(&mut self) -> Result<bool, Phd2Error> {
        let result = self.send_request("get_connected", None)?;
        // A non-bool here is protocol corruption or schema drift, not "not
        // connected": propagate the type mismatch.
        result
            .as_bool()
            .ok_or_else(|| format!("get_connected: expected bool, got {}", result))
            .map_err(Phd2Error::Protocol)
    }

    /// Connect PHD2 to equipment
    pub fn set_connected(&mut self, connected: bool) -> Result<(), Phd2Error> {
        self.send_request("set_connected", Some(serde_json::json!(connected)))?;
        Ok(())
    }

    /// Start guiding
    pub fn guide(
        &mut self,
        settle_pixels: f64,
        settle_time: f64,
        settle_timeout: f64,
    ) -> Result<(), Phd2Error> {
        let params = serde_json::json!({
            "settle": {
                "pixels": settle_pixels,
                "time": settle_time,
                "timeout": settle_timeout
            }
        });
        self.send_request("guide", Some(params))?;
        Ok(())
    }

    /// Start guiding and track the asynchronous settle result.
    pub fn guide_arm(
        &mut self,
        pixels: f64,
        time: f64,
        timeout: f64,
    ) -> Result<SettleWaiter, Phd2Error> {
        self.ensure_connected()?;
        let waiter = self.arm_settle();
        self.send_request_connected(
            "guide",
            Some(serde_json::json!({
                "settle": { "pixels": pixels, "time": time, "timeout": timeout }
            })),
        )?;
        Ok(waiter)
    }

    /// Number of completed looping frames received on this connection.
    /// Unlike PHD2's frame IDs, this does not reset when capture restarts.
    pub fn looping_frame_count(&self) -> u64 {
        self.looping.count.load(Ordering::SeqCst)
    }

    /// The star the latest looping frame measured, if PHD2 reported one.
    pub fn looping_star(&self) -> Option<LoopingStar> {
        match self.looping.star.lock() {
            Ok(star) => *star,
            Err(poison) => *poison.into_inner(),
        }
    }

    /// Whether a `guide` or `dither` this client issued is still waiting for
    /// PHD2's `SettleDone`. PHD2 refuses a new `guide` while one is.
    pub fn settle_pending(&self) -> bool {
        match self.settle_tracker.lock() {
            Ok(tracker) => tracker.awaiting,
            Err(poison) => poison.into_inner().awaiting,
        }
    }

    /// PHD2's application state exactly as it names it. "Stopped" is the only
    /// state with no capture in progress; "Selected" still has one.
    pub fn get_app_state_name(&mut self) -> Result<String, Phd2Error> {
        let result = self.send_request("get_app_state", None)?;
        result
            .as_str()
            .map(str::to_string)
            .ok_or_else(|| format!("get_app_state: expected string, got {}", result))
            .map_err(Phd2Error::Protocol)
    }

    /// Stop guiding
    pub fn stop_capture(&mut self) -> Result<(), Phd2Error> {
        self.send_request("stop_capture", None)?;
        Ok(())
    }

    /// Pause guiding
    pub fn set_paused(&mut self, paused: bool) -> Result<(), Phd2Error> {
        self.send_request("set_paused", Some(serde_json::json!([paused, "full"])))?;
        Ok(())
    }

    /// Arm settle tracking and return a [`SettleWaiter`] for the armed settle.
    ///
    /// Must be called *before* the `dither`/`guide` RPC is sent so the reader
    /// thread cannot miss an early `SettleDone` (no race window).
    fn arm_settle(&self) -> SettleWaiter {
        // Why: settle tracking is load-bearing for dither
        // correctness. A poisoned mutex means the reader thread panicked; in
        // that case the connection is already dead and the subsequent settle
        // wait will fail closed (disconnect or timeout), which is correct. We
        // still arm so the waiter has a coherent generation to poll.
        let mut tracker = match self.settle_tracker.lock() {
            Ok(t) => t,
            Err(poison) => poison.into_inner(),
        };
        tracker.generation = tracker.generation.wrapping_add(1);
        tracker.awaiting = true;
        tracker.outcome = None;
        SettleWaiter {
            settle_tracker: Arc::clone(&self.settle_tracker),
            generation: tracker.generation,
        }
    }

    /// Recommended bound for a settle wait given the requested PHD2 settle
    /// parameters. Includes a grace margin because PHD2 only starts its own
    /// settle clock after it processes the dither and begins moving.
    pub fn settle_wait_duration(settle_time: f64, settle_timeout: f64) -> Duration {
        let secs = (settle_timeout.max(settle_time + 1.0) + 5.0).max(1.0);
        Duration::from_secs_f64(secs)
    }

    /// Issue the `dither` RPC and return a [`SettleWaiter`] WITHOUT blocking.
    ///
    /// The caller is responsible for invoking [`SettleWaiter::wait`] to block
    /// until PHD2 settles and to fail closed on settle failure/timeout. This
    /// split lets the bridge release its global PHD2 storage lock before the
    /// multi-second settle wait.
    pub fn dither_arm(
        &mut self,
        amount: f64,
        ra_only: bool,
        settle_pixels: f64,
        settle_time: f64,
        settle_timeout: f64,
    ) -> Result<SettleWaiter, Phd2Error> {
        let params = serde_json::json!({
            "amount": amount,
            "raOnly": ra_only,
            "settle": {
                "pixels": settle_pixels,
                "time": settle_time,
                "timeout": settle_timeout
            }
        });

        // Arm settle tracking BEFORE sending the RPC so the reader thread
        // cannot miss an early SettleDone (no race window).
        self.ensure_connected()?;
        let waiter = self.arm_settle();
        self.send_request_connected("dither", Some(params))?;
        Ok(waiter)
    }

    /// Dither the guide star and BLOCK until PHD2 settles.
    ///
    /// PHD2's `dither` RPC returns immediately; the settle completes
    /// asynchronously and is announced only by the `SettleDone` event. This
    /// method arms settle tracking, issues the RPC, then waits for completion
    /// and fails closed on settle failure or timeout — so callers (the
    /// sequencer dither step) never resume exposing mid-settle.
    pub fn dither(
        &mut self,
        amount: f64,
        ra_only: bool,
        settle_pixels: f64,
        settle_time: f64,
        settle_timeout: f64,
    ) -> Result<(), Phd2Error> {
        let waiter =
            self.dither_arm(amount, ra_only, settle_pixels, settle_time, settle_timeout)?;
        waiter
            .wait(Self::settle_wait_duration(settle_time, settle_timeout))
            .map_err(|e| Phd2Error::Settle(e.to_string()))?;
        Ok(())
    }

    /// Set lock position (guide star position)
    pub fn set_lock_position(&mut self, x: f64, y: f64, exact: bool) -> Result<(), Phd2Error> {
        self.send_request("set_lock_position", Some(serde_json::json!([x, y, exact])))?;
        Ok(())
    }

    pub fn clear_calibration(&mut self, which: &str) -> Result<(), Phd2Error> {
        // PHD2's positional JSON-RPC contract requires an array here.
        // Sending the bare string makes PHD2 2.6.14 execute the clear but omit
        // the response, leaving the caller blocked until its 10-second timeout.
        self.send_request("clear_calibration", Some(serde_json::json!([which])))?;
        Ok(())
    }

    /// Flip calibration (after meridian flip)
    pub fn flip_calibration(&mut self) -> Result<(), Phd2Error> {
        self.send_request("flip_calibration", None)?;
        Ok(())
    }

    /// Get current guide star position
    pub fn get_lock_position(&mut self) -> Result<(f64, f64), Phd2Error> {
        let result = self.send_request("get_lock_position", None)?;
        let words = format!("get_lock_position: expected array, got {}", result);
        let arr = match result.as_array() {
            Some(arr) => arr,
            None if result.is_null() => return Err(Phd2Error::NoLockPosition(words)),
            None => return Err(Phd2Error::Protocol(words)),
        };

        // PHD2 contract: `[x, y]` floats. A missing element
        // or non-numeric value means schema drift or no star locked; surface
        // it instead of silently reporting "guide star at origin (0, 0)".
        let x = arr.first().and_then(|v| v.as_f64()).ok_or_else(|| {
            Phd2Error::NoLockPosition("get_lock_position: missing or non-numeric X".into())
        })?;
        let y = arr.get(1).and_then(|v| v.as_f64()).ok_or_else(|| {
            Phd2Error::NoLockPosition("get_lock_position: missing or non-numeric Y".into())
        })?;

        Ok((x, y))
    }

    pub fn get_exposure(&mut self) -> Result<u32, Phd2Error> {
        let result = self.send_request("get_exposure", None)?;
        // PHD2 always returns the exposure as an unsigned
        // integer (milliseconds). A non-integer or negative value is a
        // protocol violation; surface it rather than silently reporting 0ms
        // which the caller would interpret as "no exposure set".
        let exposure = result
            .as_u64()
            .ok_or_else(|| format!("get_exposure: expected unsigned integer, got {}", result))?;
        u32::try_from(exposure)
            .map_err(|_| format!("get_exposure: value {} exceeds u32::MAX", exposure))
            .map_err(Phd2Error::Protocol)
    }

    /// Set exposure time (milliseconds)
    pub fn set_exposure(&mut self, exposure_ms: u32) -> Result<(), Phd2Error> {
        self.send_request("set_exposure", Some(serde_json::json!(exposure_ms)))?;
        Ok(())
    }

    /// Get pixel scale (arcsec/pixel)
    pub fn get_pixel_scale(&mut self) -> Result<f64, Phd2Error> {
        let result = self.send_request("get_pixel_scale", None)?;
        // pixel scale of 0 is physically meaningless and
        // would silently break every downstream RA/Dec-to-pixel conversion.
        // Propagate the parse failure so the caller knows the value is
        // unavailable (e.g. PHD2 has no profile loaded).
        result
            .as_f64()
            .ok_or_else(|| format!("get_pixel_scale: expected number, got {}", result))
            .map_err(Phd2Error::Protocol)
    }

    /// Get current star image (raw bytes only - deprecated, use get_star_image_data instead)
    pub fn get_star_image(&mut self) -> Result<Vec<u8>, Phd2Error> {
        let data = self.get_star_image_data(32)?;
        Ok(data.pixels)
    }

    /// Get current star image with full metadata
    /// size: requested size of the subframe (minimum 15, default 32)
    pub fn get_star_image_data(&mut self, size: u32) -> Result<StarImageData, Phd2Error> {
        let params = serde_json::json!({ "size": size });
        let result = self.send_request("get_star_image", Some(params))?;

        // `frame`, `width` and `height` are required by the PHD2
        // `get_star_image` schema, so a missing or non-integer value is a
        // malformed response. Yielding a 0x0 image with frame=0 instead would
        // feed downstream star analysis data it happily reports on.
        let frame = result
            .get("frame")
            .and_then(|v| v.as_u64())
            .ok_or_else(|| "get_star_image: missing or non-integer 'frame'".to_string())?
            as u32;

        let width = result
            .get("width")
            .and_then(|v| v.as_u64())
            .ok_or_else(|| "get_star_image: missing or non-integer 'width'".to_string())?
            as u32;

        let height = result
            .get("height")
            .and_then(|v| v.as_u64())
            .ok_or_else(|| "get_star_image: missing or non-integer 'height'".to_string())?
            as u32;

        // star_pos is [x, y] array. PHD2 documents the field as optional
        // when no star is locked (returned `null` / absent), so treating
        // "no star_pos" as `(0.0, 0.0)` is the documented fallback. A
        // present-but-malformed array, however, is a protocol violation
        // and must surface.
        let star_pos = result.get("star_pos").and_then(|v| v.as_array());
        let (star_x, star_y) = match star_pos {
            Some(arr) => {
                let x = arr.first().and_then(|v| v.as_f64()).ok_or_else(|| {
                    "get_star_image: 'star_pos' present but X missing/non-numeric".to_string()
                })?;
                let y = arr.get(1).and_then(|v| v.as_f64()).ok_or_else(|| {
                    "get_star_image: 'star_pos' present but Y missing/non-numeric".to_string()
                })?;
                (x, y)
            }
            // Why: per PHD2 protocol, absent `star_pos` indicates no star is
            // currently locked. The subframe pixels are still valid; (0, 0)
            // is the canonical "unset" marker that callers already check for.
            None => (0.0, 0.0),
        };

        let pixels_b64 = result
            .get("pixels")
            .and_then(|v| v.as_str())
            .ok_or_else(|| "No pixel data in response".to_string())?;
        let pixels = decode_star_pixels(pixels_b64)?;

        Ok(StarImageData {
            frame,
            width,
            height,
            star_x,
            star_y,
            pixels,
        })
    }

    /// Loop exposures (without guiding)
    pub fn loop_exposures(&mut self) -> Result<(), Phd2Error> {
        self.send_request("loop", None)?;
        Ok(())
    }

    /// Find a guide star automatically
    pub fn find_star(&mut self) -> Result<(f64, f64), Phd2Error> {
        let result = self.send_request("find_star", None)?;
        let arr = result
            .as_array()
            .ok_or_else(|| format!("find_star: expected array, got {}", result))?;

        // PHD2 contract: `[x, y]` floats of the chosen star.
        // (0, 0) was indistinguishable from "no star found"; surface the parse
        // failure so callers can fall back instead of slewing to the origin.
        let x = arr
            .first()
            .and_then(|v| v.as_f64())
            .ok_or_else(|| "find_star: missing or non-numeric X".to_string())?;
        let y = arr
            .get(1)
            .and_then(|v| v.as_f64())
            .ok_or_else(|| "find_star: missing or non-numeric Y".to_string())?;

        Ok((x, y))
    }

    // PHD2 Brain API - algorithm parameters

    /// Get available algorithm parameter names for an axis
    /// axis: "ra" or "dec" (also accepts "x" or "y")
    pub fn get_algo_param_names(&mut self, axis: &str) -> Result<Vec<String>, Phd2Error> {
        let params = serde_json::json!({ "axis": axis });
        let result = self.send_request("get_algo_param_names", Some(params))?;

        let arr = result
            .as_array()
            .ok_or_else(|| "Invalid response: expected array".to_string())?;

        let names: Vec<String> = arr
            .iter()
            .filter_map(|v| v.as_str().map(|s| s.to_string()))
            // `algorithmName` is PHD2's STRING parameter naming the active guide
            // algorithm (e.g. "hysteresis"), NOT a numeric tunable. Every consumer
            // of this list fetches each name's value as a number
            // (`get_algo_param` -> f64), so leaving it in makes that call fail with
            // "Invalid response for parameter algorithmName: expected number",
            // which aborts the ENTIRE brain-settings load. Exclude it here so only
            // numeric parameters are enumerated (this list also drives the UI
            // sliders, which algorithmName is not). The algorithm name, if needed,
            // must be queried separately as a string.
            .filter(|s| s != "algorithmName")
            .collect();

        Ok(names)
    }

    /// Get the value of an algorithm parameter
    /// axis: "ra" or "dec" (also accepts "x" or "y")
    /// name: parameter name (from get_algo_param_names)
    pub fn get_algo_param(&mut self, axis: &str, name: &str) -> Result<f64, Phd2Error> {
        let params = serde_json::json!({
            "axis": axis,
            "name": name
        });
        let result = self.send_request("get_algo_param", Some(params))?;

        result
            .as_f64()
            .ok_or_else(|| format!("Invalid response for parameter {}: expected number", name))
            .map_err(Phd2Error::Protocol)
    }

    /// Set the value of an algorithm parameter
    /// axis: "ra" or "dec" (also accepts "x" or "y")
    /// name: parameter name (from get_algo_param_names)
    /// value: new parameter value
    pub fn set_algo_param(&mut self, axis: &str, name: &str, value: f64) -> Result<(), Phd2Error> {
        let params = serde_json::json!({
            "axis": axis,
            "name": name,
            "value": value
        });
        let result = self.send_request("set_algo_param", Some(params))?;

        // Result should be 0 on success
        // Why: `-1` is a deliberate sentinel meaning "couldn't
        // even parse a status code". PHD2 returns `0` on success and a positive
        // error code otherwise, so any non-zero value (including the sentinel)
        // correctly triggers the error branch below. Replacing with `?` would
        // strip the helpful "Failed to set parameter X" prefix.
        let code = result.as_i64().unwrap_or(-1);
        if code != 0 {
            return Err(Phd2Error::Refused(format!(
                "Failed to set parameter {}: error code {}",
                name, code
            )));
        }

        Ok(())
    }

    /// Get all algorithm parameters for an axis
    pub fn get_all_algo_params(&mut self, axis: &str) -> Result<Vec<AlgoParam>, Phd2Error> {
        let names = self.get_algo_param_names(axis)?;
        let mut params = Vec::with_capacity(names.len());

        for name in names {
            let value = self.get_algo_param(axis, &name)?;
            params.push(AlgoParam { name, value });
        }

        Ok(params)
    }

    pub fn get_calibration_data(&mut self, which: &str) -> Result<serde_json::Value, Phd2Error> {
        let params = serde_json::json!({ "which": which });
        self.send_request("get_calibration_data", Some(params))
    }

    pub fn deselect_star(&mut self) -> Result<(), Phd2Error> {
        self.send_request("deselect_star", None)?;
        Ok(())
    }

    pub fn get_camera_frame_size(&mut self) -> Result<(u32, u32), Phd2Error> {
        let result = self.send_request("get_camera_frame_size", None)?;
        let arr = result
            .as_array()
            .ok_or_else(|| format!("get_camera_frame_size: expected array, got {}", result))?;

        // width/height of 0 silently produced division-by-zero
        // downstream in pixel-scale and binning logic. Surface the parse error.
        let width = arr
            .first()
            .and_then(|v| v.as_u64())
            .ok_or_else(|| "get_camera_frame_size: missing or non-integer width".to_string())?
            as u32;
        let height = arr
            .get(1)
            .and_then(|v| v.as_u64())
            .ok_or_else(|| "get_camera_frame_size: missing or non-integer height".to_string())?
            as u32;

        Ok((width, height))
    }

    pub fn get_guide_output_enabled(&mut self) -> Result<bool, Phd2Error> {
        let result = self.send_request("get_guide_output_enabled", None)?;
        // see `get_connected`. A non-bool means protocol
        // corruption; "guide output disabled" is the wrong default to assume
        // because callers may rely on this to gate dither/pulse commands.
        result
            .as_bool()
            .ok_or_else(|| format!("get_guide_output_enabled: expected bool, got {}", result))
            .map_err(Phd2Error::Protocol)
    }

    pub fn set_guide_output_enabled(&mut self, enabled: bool) -> Result<(), Phd2Error> {
        self.send_request("set_guide_output_enabled", Some(serde_json::json!(enabled)))?;
        Ok(())
    }

    pub fn get_profile(&mut self) -> Result<String, Phd2Error> {
        let result = self.send_request("get_profile", None)?;
        // Surface the absence rather than displaying "Unknown": the field is
        // `name` today and new PHD2 builds may rename it, which is schema drift
        // worth noticing.
        let profile = result
            .get("name")
            .and_then(|v| v.as_str())
            .ok_or_else(|| format!("get_profile: missing 'name' field in {}", result))?;
        Ok(profile.to_string())
    }
}

impl Drop for Phd2Client {
    fn drop(&mut self) {
        self.disconnect();
    }
}

/// Parse a PHD2 event message.
///
/// Returns `None` only when the event name is unknown OR a *critical* field
/// is missing (e.g. `GuideStep` without `RADistanceRaw`/`DECDistanceRaw`).
/// Critical-field absence is logged at `warn` level so schema drift surfaces
/// in operator logs instead of producing zeroed-out guide frames that would
/// silently degrade tracking accuracy.
fn parse_phd2_event(msg: &Phd2EventMessage) -> Option<Phd2Event> {
    match msg.event.as_str() {
        "GuideStep" => {
            let extra = &msg.extra;

            // Why: RA/Dec distance are the load-bearing values of every guide
            // frame, and a 0.0 default reads as perfect guiding and poisons the
            // rolling RMS. If either is missing or non-numeric, drop the whole
            // frame and log it.
            let ra_distance = match extra.get("RADistanceRaw").and_then(|v| v.as_f64()) {
                Some(v) => v,
                None => {
                    tracing::warn!(
                        "PHD2: GuideStep missing RADistanceRaw — dropping frame ({})",
                        msg.extra
                    );
                    return None;
                }
            };
            let dec_distance = match extra.get("DECDistanceRaw").and_then(|v| v.as_f64()) {
                Some(v) => v,
                None => {
                    tracing::warn!(
                        "PHD2: GuideStep missing DECDistanceRaw — dropping frame ({})",
                        msg.extra
                    );
                    return None;
                }
            };

            // Why: `Frame` (sequence number) and
            // `timestamp` may legitimately be absent in older PHD2 builds
            // that predate Event-monitoring schema v1.7; the rolling-stats
            // window keeps its own counter, so 0 here is a recoverable
            // default rather than a silent error.
            let frame = extra.get("Frame").and_then(|v| v.as_u64()).unwrap_or(0) as u32;
            let timestamp = msg.timestamp.unwrap_or(0.0);

            // Why: pulse durations and directions ARE
            // absent in real PHD2 traffic when no correction was issued
            // for the axis (zero-duration step). Defaulting to 0 ms and
            // "" matches PHD2's own "no pulse" semantics; the UI checks
            // duration > 0 before drawing the direction arrow.
            let ra_duration = extra
                .get("RADuration")
                .and_then(|v| v.as_i64())
                .unwrap_or(0) as i32;
            let dec_duration = extra
                .get("DECDuration")
                .and_then(|v| v.as_i64())
                .unwrap_or(0) as i32;
            let ra_direction = extra
                .get("RADirection")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .to_string();
            let dec_direction = extra
                .get("DECDirection")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .to_string();

            // Why: SNR, StarMass, StarX, StarY, AvgDist
            // are PHD2 "optional" fields per the EventMonitoring wiki:
            // they may be absent during calibration steps, settling, or
            // very early frames before the rolling stats stabilize. 0.0
            // is the documented "not yet measured" sentinel and the
            // dashboard already filters frame_count < 5 before display.
            let snr = extra.get("SNR").and_then(|v| v.as_f64()).unwrap_or(0.0);
            let star_mass = extra
                .get("StarMass")
                .and_then(|v| v.as_f64())
                .unwrap_or(0.0);
            let star_x = extra.get("StarX").and_then(|v| v.as_f64()).unwrap_or(0.0);
            let star_y = extra.get("StarY").and_then(|v| v.as_f64()).unwrap_or(0.0);
            let avg_dist = extra.get("AvgDist").and_then(|v| v.as_f64());

            Some(Phd2Event::GuideStep(GuideFrame {
                frame,
                timestamp,
                ra_distance,
                dec_distance,
                ra_duration,
                dec_duration,
                ra_direction,
                dec_direction,
                snr,
                star_mass,
                star_x,
                star_y,
                avg_dist,
            }))
        }
        "AppState" => {
            // Why: an `AppState` event with no `State`
            // field is malformed; routing it through `parse_phd2_app_state`
            // would yield `Phd2State::Unknown("")` and spam the warn log.
            // Drop the event instead and log once with the offending blob.
            let Some(state_str) = msg.extra.get("State").and_then(|v| v.as_str()) else {
                tracing::warn!(
                    "PHD2: AppState event missing 'State' field — dropping ({})",
                    msg.extra
                );
                return None;
            };
            Some(Phd2Event::StateChanged(parse_phd2_app_state(state_str)))
        }
        "StartCalibration" => Some(Phd2Event::StateChanged(Phd2State::Calibrating)),
        "CalibrationComplete" => Some(Phd2Event::CalibrationComplete),
        "StartGuiding" => Some(Phd2Event::StateChanged(Phd2State::Guiding)),
        "GuidingStopped" => Some(Phd2Event::StateChanged(Phd2State::Connected)),
        "Paused" => Some(Phd2Event::StateChanged(Phd2State::Paused)),
        "LoopingExposures" => Some(Phd2Event::StateChanged(Phd2State::Looping)),
        "LoopingExposuresStopped" => Some(Phd2Event::StateChanged(Phd2State::Connected)),
        "StarLost" => Some(Phd2Event::StarLost),
        "StarSelected" => {
            // Why: `X` and `Y` are REQUIRED by the
            // PHD2 protocol for `StarSelected`. (0,0) was indistinguishable
            // from a valid lock at the origin; drop the malformed event.
            let Some(x) = msg.extra.get("X").and_then(|v| v.as_f64()) else {
                tracing::warn!(
                    "PHD2: StarSelected event missing X — dropping ({})",
                    msg.extra
                );
                return None;
            };
            let Some(y) = msg.extra.get("Y").and_then(|v| v.as_f64()) else {
                tracing::warn!(
                    "PHD2: StarSelected event missing Y — dropping ({})",
                    msg.extra
                );
                return None;
            };
            Some(Phd2Event::StarSelected { x, y })
        }
        "SettleBegin" => Some(Phd2Event::SettleBegin),
        "GuidingDithered" => {
            let offset = |key| msg.extra.get(key).and_then(|v| v.as_f64());
            let (Some(dx), Some(dy)) = (offset("dx"), offset("dy")) else {
                tracing::warn!(
                    "PHD2: GuidingDithered event missing dx/dy — dropping ({})",
                    msg.extra
                );
                return None;
            };
            Some(Phd2Event::Dithered { dx, dy })
        }
        "Settling" => Some(Phd2Event::StateChanged(Phd2State::Settling)),
        "SettleDone" => {
            // Why: the `Status` field is LOAD-BEARING for unattended dithering.
            // PHD2 reports settle completion asynchronously: `Status == 0` means
            // the mount settled within the requested pixel/time window;
            // non-zero means the settle FAILED (e.g. star lost, never settled
            // within timeout). The dither caller MUST wait for this event and
            // fail closed on a non-zero status, otherwise the sequencer resumes
            // exposing mid-settle and trails the sub. Per the PHD2
            // EventMonitoring wiki, `Status` is a required field on SettleDone;
            // if it is somehow absent we treat that as a failure (non-zero) so
            // we never silently report a settle as successful.
            let status = msg
                .extra
                .get("Status")
                .and_then(|v| v.as_i64())
                .map(|v| v as i32)
                .unwrap_or_else(|| {
                    tracing::warn!(
                        "PHD2: SettleDone missing 'Status' — treating as settle FAILURE ({})",
                        msg.extra
                    );
                    -1
                });
            // `Error` is only present when Status != 0; default to a synthesized
            // message so a failed settle always carries an explanation.
            let error = msg
                .extra
                .get("Error")
                .and_then(|v| v.as_str())
                .map(|s| s.to_string())
                .unwrap_or_else(|| {
                    if status == 0 {
                        String::new()
                    } else {
                        format!("PHD2 settle failed (status {})", status)
                    }
                });
            // Why: `TotalFrames`/`DroppedFrames` may
            // legitimately be 0 when settling completes on the first
            // frame; absence (`None`) is also documented as "no frames
            // tracked", so 0 is the protocol-defined fallback rather than
            // a swallowed parse error. Both branches collapse to identical
            // UI semantics ("no drops").
            let total = msg
                .extra
                .get("TotalFrames")
                .and_then(|v| v.as_u64())
                .unwrap_or(0) as u32;
            let dropped = msg
                .extra
                .get("DroppedFrames")
                .and_then(|v| v.as_u64())
                .unwrap_or(0) as u32;
            Some(Phd2Event::SettleDone {
                status,
                error,
                total_frames: total,
                dropped_frames: dropped,
            })
        }
        "Alert" => {
            // Why: an Alert with no `Msg`/`Type` is
            // useless to the operator; surface the malformed event in the
            // log and drop it rather than synthesizing an empty alert that
            // would mask whatever PHD2 actually wanted to warn us about.
            let Some(message) = msg.extra.get("Msg").and_then(|v| v.as_str()) else {
                tracing::warn!(
                    "PHD2: Alert event missing 'Msg' field — dropping ({})",
                    msg.extra
                );
                return None;
            };
            let Some(alert_type) = msg.extra.get("Type").and_then(|v| v.as_str()) else {
                tracing::warn!(
                    "PHD2: Alert event missing 'Type' field — dropping ({})",
                    msg.extra
                );
                return None;
            };
            Some(Phd2Event::Alert {
                message: message.to_string(),
                alert_type: alert_type.to_string(),
            })
        }
        _ => None,
    }
}

/// Map a PHD2 application-state string to a `Phd2State`.
///
/// PHD2's documented states are `Stopped`, `Selected`, `Calibrating`,
/// `Guiding`, `Looping`, `Paused`, and `LostLock`; the `Settling` state shows
/// up via dedicated events. Newer PHD2 builds occasionally introduce
/// additional state names (e.g. `GuidingPaused`, `StarFound`). When we see an
/// unrecognized value, we **must not** silently coerce it to `Connected` —
/// that masked guiding regressions for the duration of an entire imaging
/// session. Instead, surface it as `Phd2State::Unknown(raw)` and emit a
/// warn-level log so the operator (and our diagnostics) can react.
fn parse_phd2_app_state(state_str: &str) -> Phd2State {
    match state_str {
        "Stopped" => Phd2State::Connected,
        "Selected" => Phd2State::Connected,
        "Calibrating" => Phd2State::Calibrating,
        "Guiding" => Phd2State::Guiding,
        "Looping" => Phd2State::Looping,
        "Paused" => Phd2State::Paused,
        "LostLock" => Phd2State::LostLock,
        other => {
            tracing::warn!(
                "PHD2: unrecognized app-state {:?} — preserving as Phd2State::Unknown",
                other
            );
            Phd2State::Unknown(other.to_string())
        }
    }
}

/// The pixels of PHD2's star image: standard base64, which PHD2 may break
/// across lines; the padding may be missing.
fn decode_star_pixels(input: &str) -> Result<Vec<u8>, String> {
    use base64::engine::{general_purpose, DecodePaddingMode, GeneralPurpose};
    use base64::Engine as _;
    const PHD2_BASE64: GeneralPurpose = GeneralPurpose::new(
        &base64::alphabet::STANDARD,
        general_purpose::NO_PAD
            .with_decode_padding_mode(DecodePaddingMode::Indifferent)
            .with_decode_allow_trailing_bits(true),
    );
    let text: String = input
        .trim()
        .chars()
        .filter(|c| !matches!(c, '\n' | '\r'))
        .collect();
    PHD2_BASE64
        .decode(text)
        .map_err(|e| format!("Invalid base64 in PHD2's star image: {e}"))
}

/// Check if PHD2's event server is listening on the default port.
pub fn is_phd2_running() -> bool {
    is_phd2_server_listening("127.0.0.1", PHD2_DEFAULT_PORT)
}

/// How the PHD2 program on this computer is started.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Phd2Program {
    /// The program file.
    File(PathBuf),
    /// The macOS application bundle, started with `open -a PHD2`.
    MacApp,
}

/// Where the PHD2 installer puts the program, by platform.
#[cfg(not(target_os = "windows"))]
const PHD2_CANDIDATES: [&str; 4] = [
    "/usr/bin/phd2",
    "/usr/local/bin/phd2",
    "/snap/bin/phd2",
    "/opt/homebrew/bin/phd2",
];

/// The PHD2 to start: the `configured` program when the operator set one
/// (which must exist), otherwise the installed one.
pub fn find_phd2(configured: Option<&Path>) -> Result<Phd2Program, String> {
    match configured.filter(|path| !path.as_os_str().is_empty()) {
        Some(path) if path.is_file() => Ok(Phd2Program::File(path.to_path_buf())),
        Some(path) => Err(format!(
            "PHD2 executable not found at {}. Update Settings > PHD2 guiding > PHD2 \
             executable path or clear it to use automatic discovery.",
            path.display()
        )),
        None => installed_phd2(),
    }
}

/// Whether PHD2 is installed where this computer keeps it.
pub fn is_phd2_installed() -> bool {
    installed_phd2().is_ok()
}

/// Start PHD2: the `configured` program, or the installed one.
pub fn launch_phd2(configured: Option<&Path>) -> Result<(), String> {
    match find_phd2(configured)? {
        Phd2Program::File(path) => {
            tracing::info!("Launching PHD2 from {}", path.display());
            skotiq_process::Program::new(&path)
                .and_then(skotiq_process::Program::launch)
                .map_err(|e| format!("Failed to launch PHD2 from {}: {e}", path.display()))
        }
        Phd2Program::MacApp => {
            // The exit status is what answers, so `open` runs through
            // skotiq_process: the host's own reaper would otherwise collect it
            // first and a good launch would read as failed.
            let mut open = skotiq_process::Program::new("open")
                .map_err(|e| format!("Failed to launch PHD2 via open: {e}"))?;
            open.args(["-a", "PHD2"]);
            let output = open
                .output()
                .map_err(|e| format!("Failed to launch PHD2 via open: {e}"))?;
            if output.status.success() {
                Ok(())
            } else {
                Err(format!(
                    "Failed to launch PHD2 via open: {}",
                    String::from_utf8_lossy(&output.stderr).trim()
                ))
            }
        }
    }
}

#[cfg(target_os = "windows")]
fn installed_phd2() -> Result<Phd2Program, String> {
    let mut reg = skotiq_process::Program::new("reg")
        .map_err(|e| format!("Failed to query registry: {e}"))?;
    reg.args([
        "query",
        "HKLM\\SOFTWARE\\WOW6432Node\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\PHD 2_is1",
        "/v",
        "InstallLocation",
    ]);
    let output = reg
        .output()
        .map_err(|e| format!("Failed to query registry: {e}"))?;
    if !output.status.success() {
        return Err("PHD2 not found in registry".to_string());
    }
    let stdout = String::from_utf8_lossy(&output.stdout);
    let path_line = stdout
        .lines()
        .find(|l| l.contains("InstallLocation"))
        .ok_or("InstallLocation not found")?;
    let path_part = path_line
        .split("REG_SZ")
        .nth(1)
        .ok_or("Invalid registry output")?
        .trim();
    Ok(Phd2Program::File(Path::new(path_part).join("phd2.exe")))
}

#[cfg(not(target_os = "windows"))]
fn installed_phd2() -> Result<Phd2Program, String> {
    #[cfg(target_os = "macos")]
    {
        if Path::new("/Applications/PHD2.app").exists() {
            return Ok(Phd2Program::MacApp);
        }
    }
    if let Some(found) = PHD2_CANDIDATES.iter().map(Path::new).find(|p| p.exists()) {
        return Ok(Phd2Program::File(found.to_path_buf()));
    }
    phd2_on_login_path()
        .map(Phd2Program::File)
        .ok_or_else(|| "PHD2 is not installed".to_string())
}

/// `phd2` as a login shell finds it on its PATH. The shell runs through
/// skotiq_process: its exit status answers, and the host's own reaper would
/// otherwise collect it first.
#[cfg(not(target_os = "windows"))]
fn phd2_on_login_path() -> Option<PathBuf> {
    let mut shell = skotiq_process::Program::new("sh").ok()?;
    shell.args(["-lc", "command -v phd2"]);
    let output = shell.output().ok()?;
    if !output.status.success() {
        return None;
    }
    let found = String::from_utf8_lossy(&output.stdout).trim().to_string();
    (!found.is_empty()).then(|| PathBuf::from(found))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::TcpListener;

    /// Feed PHD2 event lines through the reader's own line handler and
    /// return the rolling stats it keeps.
    fn feed_lines(lines: &[String]) -> GuideStats {
        let result = feed_sinks(lines).rolling.lock().unwrap().get_stats();
        result
    }

    fn feed_sinks(lines: &[String]) -> GuideStatSinks {
        let registry = Arc::new(Mutex::new(HashMap::new()));
        let stats = GuideStatSinks::default();
        let state = Arc::new(Mutex::new(Phd2State::Connected));
        let settle = Arc::new(Mutex::new(SettleTracker::default()));
        for line in lines {
            Phd2Client::process_line(
                line,
                &registry,
                &stats,
                &state,
                &None,
                &settle,
                &LoopingFrames::default(),
            );
        }
        stats
    }

    /// The RMS Skotiq shows is the one PHD2 shows under its graph for the
    /// same event stream: per-axis population standard deviation over the
    /// last 100 steps, the dither step and settling steps left out, kept
    /// across a stop and restart.
    #[test]
    fn graph_rms_matches_phd2s_graph_for_the_shared_cases() {
        let doc: serde_json::Value =
            skotiq_wire_fixtures::fixture_json("guide_rms/phd2_graph_window.json");
        for case in doc["cases"].as_array().expect("cases") {
            let name = case["name"].as_str().unwrap();
            let lines: Vec<String> = case["lines"]
                .as_array()
                .unwrap()
                .iter()
                .map(|line| line.to_string())
                .collect();
            let rms = feed_sinks(&lines).graph.lock().unwrap().rms();
            let expected = &case["expected"];
            for (got, key) in [
                (rms.ra_px, "raPx"),
                (rms.dec_px, "decPx"),
                (rms.total_px, "totalPx"),
            ] {
                let want = expected[key].as_f64().unwrap();
                assert!(
                    (got - want).abs() < 1e-5,
                    "{name}: {key} {got:.6} px, PHD2 shows {want:.6} px"
                );
            }
            assert_eq!(
                rms.samples as u64,
                expected["samples"].as_u64().unwrap(),
                "{name}"
            );
        }
    }

    /// The guide-star distance PHD2 reports with each step is the one the
    /// stats carry, and none is reported before the first step.
    #[test]
    fn the_stats_carry_phd2s_latest_avg_dist() {
        assert_eq!(feed_lines(&[]).avg_dist, 0.0);
        let stats = feed_lines(&[
            r#"{"Event":"GuideStep","Frame":1,"RADistanceRaw":0.3,"DECDistanceRaw":0.1,"AvgDist":0.42}"#
                .to_string(),
            r#"{"Event":"GuideStep","Frame":2,"RADistanceRaw":0.2,"DECDistanceRaw":0.1,"AvgDist":0.37}"#
                .to_string(),
        ]);
        assert_eq!(stats.avg_dist, 0.37);
    }

    fn guide_step(frame: u32, ra: f64, dec: f64) -> String {
        format!(
            r#"{{"Event":"GuideStep","Frame":{frame},"RADistanceRaw":{ra},"DECDistanceRaw":{dec},"SNR":20.0}}"#
        )
    }

    /// The RMS the recovery settle gate reads must describe the guiding that
    /// is happening now. Samples from before the guider was stopped and
    /// started again (a lost star chased at 57 px, an autofocus interlude)
    /// kept a re-acquired guider over its 2 px bound for the next hundred
    /// frames, several minutes at usual guide exposures, so a recovery that
    /// worked was judged as failed.
    #[test]
    fn a_new_guiding_session_starts_a_new_rms_window() {
        let mut lines: Vec<String> = (0..100).map(|i| guide_step(i, 57.0, 54.0)).collect();
        lines.push(r#"{"Event":"GuidingStopped"}"#.to_string());
        lines.push(r#"{"Event":"StartGuiding"}"#.to_string());
        lines.extend((0..30).map(|i| guide_step(i, 0.3, 0.3)));

        let stats = feed_lines(&lines);
        assert!(
            stats.rms_total <= 2.0,
            "RMS after a fresh start still carries the old session: {:.2} px",
            stats.rms_total
        );
    }

    #[test]
    fn normalizes_localhost_for_tcp() {
        assert_eq!(normalize_phd2_tcp_host("localhost"), "127.0.0.1");
        assert_eq!(normalize_phd2_tcp_host("LOCALHOST"), "127.0.0.1");
        assert_eq!(normalize_phd2_tcp_host("::1"), "127.0.0.1");
        assert_eq!(normalize_phd2_tcp_host("  "), "127.0.0.1");
        assert_eq!(normalize_phd2_tcp_host("192.168.1.5"), "192.168.1.5");
    }

    /// Documented PHD2 app states map deterministically and
    /// unambiguously. Two of them (`Stopped`, `Selected`) collapse to
    /// `Connected` per PHD2's protocol semantics; the rest are 1:1.
    #[test]
    fn parses_known_phd2_app_states() {
        assert_eq!(parse_phd2_app_state("Stopped"), Phd2State::Connected);
        assert_eq!(parse_phd2_app_state("Selected"), Phd2State::Connected);
        assert_eq!(parse_phd2_app_state("Calibrating"), Phd2State::Calibrating);
        assert_eq!(parse_phd2_app_state("Guiding"), Phd2State::Guiding);
        assert_eq!(parse_phd2_app_state("Looping"), Phd2State::Looping);
        assert_eq!(parse_phd2_app_state("Paused"), Phd2State::Paused);
        assert_eq!(parse_phd2_app_state("LostLock"), Phd2State::LostLock);
    }

    /// Unknown PHD2 state names must surface as `Unknown(raw)` so the raw
    /// string is preserved end-to-end (logs, telemetry, UI).
    #[test]
    fn unknown_phd2_state_preserves_raw_string() {
        for sample in &["GuidingPaused", "StarFound", "", "TotallyMadeUpState"] {
            match parse_phd2_app_state(sample) {
                Phd2State::Unknown(raw) => assert_eq!(raw, *sample, "raw string must round-trip"),
                other => panic!("expected Phd2State::Unknown({:?}), got {:?}", sample, other),
            }
        }
    }

    /// SettleDone with `Status: 0` parses as a successful settle.
    #[test]
    fn settle_done_success_parses_status_zero() {
        let json = r#"{"Event":"SettleDone","Status":0,"TotalFrames":7,"DroppedFrames":1}"#;
        let msg: Phd2EventMessage = serde_json::from_str(json).unwrap();
        match parse_phd2_event(&msg) {
            Some(Phd2Event::SettleDone {
                status,
                error,
                total_frames,
                dropped_frames,
            }) => {
                assert_eq!(status, 0);
                assert!(error.is_empty());
                assert_eq!(total_frames, 7);
                assert_eq!(dropped_frames, 1);
            }
            other => panic!("expected SettleDone, got {:?}", other),
        }
    }

    /// SettleDone with a non-zero `Status` carries the failure + error string.
    #[test]
    fn settle_done_failure_parses_status_and_error() {
        let json = r#"{"Event":"SettleDone","Status":1,"Error":"timed-out","TotalFrames":3,"DroppedFrames":0}"#;
        let msg: Phd2EventMessage = serde_json::from_str(json).unwrap();
        match parse_phd2_event(&msg) {
            Some(Phd2Event::SettleDone { status, error, .. }) => {
                assert_eq!(status, 1);
                assert_eq!(error, "timed-out");
            }
            other => panic!("expected SettleDone, got {:?}", other),
        }
    }

    /// A SettleDone missing `Status` must be treated as a FAILURE (non-zero),
    /// never silently reported as a successful settle.
    #[test]
    fn settle_done_missing_status_is_failure() {
        let json = r#"{"Event":"SettleDone","TotalFrames":1,"DroppedFrames":0}"#;
        let msg: Phd2EventMessage = serde_json::from_str(json).unwrap();
        match parse_phd2_event(&msg) {
            Some(Phd2Event::SettleDone { status, error, .. }) => {
                assert_ne!(status, 0, "missing Status must not be treated as success");
                assert!(!error.is_empty(), "failure must carry an explanation");
            }
            other => panic!("expected SettleDone, got {:?}", other),
        }
    }

    /// The settle waiter fails closed on a non-zero PHD2 status, surfacing the
    /// PHD2 error string.
    #[test]
    fn settle_waiter_fails_closed_on_nonzero_status() {
        let tracker = Arc::new(Mutex::new(SettleTracker {
            generation: 1,
            awaiting: true,
            outcome: Some(SettleOutcome {
                status: 2,
                error: "star lost".to_string(),
                total_frames: 0,
                dropped_frames: 0,
            }),
            recovering: false,
            connection: Some(SettleConnection {
                running: Arc::new(AtomicBool::new(true)),
                state: Arc::new(Mutex::new(Phd2State::Guiding)),
            }),
        }));
        let waiter = SettleWaiter {
            settle_tracker: tracker,
            generation: 1,
        };
        let err = waiter
            .wait(Duration::from_millis(100))
            .expect_err("non-zero status must error");
        assert_eq!(
            err,
            SettleError::Failed {
                status: 2,
                error: "star lost".to_string()
            }
        );
        assert!(err.ran_out_of_time());
        assert!(
            err.to_string().contains("star lost"),
            "error string surfaced: {err}"
        );
    }

    /// The settle waiter returns the outcome on a status-0 settle.
    #[test]
    fn settle_waiter_succeeds_on_status_zero() {
        let tracker = Arc::new(Mutex::new(SettleTracker {
            generation: 5,
            awaiting: true,
            outcome: Some(SettleOutcome {
                status: 0,
                error: String::new(),
                total_frames: 4,
                dropped_frames: 0,
            }),
            recovering: false,
            connection: Some(SettleConnection {
                running: Arc::new(AtomicBool::new(true)),
                state: Arc::new(Mutex::new(Phd2State::Guiding)),
            }),
        }));
        let waiter = SettleWaiter {
            settle_tracker: tracker,
            generation: 5,
        };
        let outcome = waiter
            .wait(Duration::from_millis(100))
            .expect("status 0 settles");
        assert_eq!(outcome.total_frames, 4);
    }

    /// The settle waiter times out (fails closed) when SettleDone never arrives.
    #[test]
    fn settle_waiter_times_out_when_no_settle_done() {
        let tracker = Arc::new(Mutex::new(SettleTracker {
            generation: 1,
            awaiting: true,
            outcome: None,
            recovering: false,
            connection: Some(SettleConnection {
                running: Arc::new(AtomicBool::new(true)),
                state: Arc::new(Mutex::new(Phd2State::Guiding)),
            }),
        }));
        let waiter = SettleWaiter {
            settle_tracker: tracker,
            generation: 1,
        };
        let err = waiter
            .wait(Duration::from_millis(250))
            .expect_err("must time out");
        assert!(matches!(err, SettleError::NotReported { .. }), "got: {err}");
        assert!(err.ran_out_of_time());
    }

    /// The settle waiter fails closed if the connection drops mid-settle.
    #[test]
    fn settle_waiter_fails_closed_on_disconnect() {
        let tracker = Arc::new(Mutex::new(SettleTracker {
            generation: 1,
            awaiting: true,
            outcome: None,
            recovering: false,
            connection: Some(SettleConnection {
                running: Arc::new(AtomicBool::new(false)),
                state: Arc::new(Mutex::new(Phd2State::Guiding)),
            }),
        }));
        let waiter = SettleWaiter {
            settle_tracker: tracker,
            generation: 1,
        };
        let err = waiter
            .wait(Duration::from_secs(30))
            .expect_err("disconnect must error");
        assert_eq!(err, SettleError::Disconnected);
        assert!(!err.ran_out_of_time(), "a disconnect is not a slow settle");
    }

    /// PHD2 returns -32600 when `params` is JSON null; omit the field instead.
    #[test]
    fn json_rpc_request_omits_null_params() {
        let request = JsonRpcRequest {
            method: "get_app_state".to_string(),
            params: None,
            id: 1,
        };
        let json = serde_json::to_string(&request).unwrap();
        assert!(!json.contains("params"));
        assert!(json.contains("\"method\":\"get_app_state\""));
        assert!(json.contains("\"id\":1"));
    }

    /// Replay the overnight failure: TCP stays open, but that connection no
    /// longer services commands. A new connection to the same PHD2 is healthy.
    #[test]
    fn stalled_rpc_connection_is_replaced_for_a_safe_retry() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let server = thread::spawn(move || {
            let (stalled, _) = listener.accept().unwrap();
            let mut old_reader = BufReader::new(stalled.try_clone().unwrap());
            let mut request = String::new();
            old_reader.read_line(&mut request).unwrap();
            assert!(request.contains("get_app_state"));
            listener.set_nonblocking(true).unwrap();
            let deadline = Instant::now() + Duration::from_secs(25);
            while Instant::now() < deadline {
                match listener.accept() {
                    Ok((mut stream, _)) => {
                        // On Windows an accepted socket inherits the listener's
                        // non-blocking mode, and a read timeout does not undo it.
                        stream.set_nonblocking(false).unwrap();
                        stream
                            .set_read_timeout(Some(Duration::from_secs(3)))
                            .unwrap();
                        let mut reader = BufReader::new(stream.try_clone().unwrap());
                        let mut line = String::new();
                        reader.read_line(&mut line).unwrap();
                        let request: serde_json::Value = serde_json::from_str(&line).unwrap();
                        assert_eq!(request["method"], "get_app_state");
                        writeln!(
                            stream,
                            "{}",
                            serde_json::json!({
                                "jsonrpc": "2.0", "result": "Guiding", "id": request["id"]
                            })
                        )
                        .unwrap();
                        return;
                    }
                    Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                        thread::sleep(Duration::from_millis(10))
                    }
                    Err(e) => panic!("accept: {e}"),
                }
            }
            panic!("client never replaced the stalled socket");
        });
        let mut client = Phd2Client::new("127.0.0.1", port);
        client.connect().unwrap();
        let reply = client.get_app_state();
        client.disconnect();
        assert_eq!(reply.unwrap(), Phd2State::Guiding);
        server.join().unwrap();
    }

    #[test]
    fn acknowledged_dither_settle_survives_status_connection_recovery() {
        let outcome = settle_after_read_recovery(Some(0));
        assert_eq!(
            outcome
                .expect("acknowledged settle must survive read-only recovery")
                .total_frames,
            12
        );
    }

    #[test]
    fn retired_reader_cannot_complete_a_recovered_settle() {
        let client = Phd2Client::new("127.0.0.1", 4400);
        let waiter = client.arm_settle();
        let old_state = Arc::new(Mutex::new(Phd2State::Guiding));
        client.settle_tracker.lock().unwrap().connection = Some(SettleConnection {
            running: Arc::new(AtomicBool::new(true)),
            state: Arc::clone(&client.state),
        });
        let event = r#"{"Event":"SettleDone","Status":0}"#;
        for (state, should_complete) in [(&old_state, false), (&client.state, true)] {
            Phd2Client::process_line(
                event,
                &client.response_registry,
                &client.stats,
                state,
                &None,
                &client.settle_tracker,
                &client.looping,
            );
            assert_eq!(waiter.check().is_some(), should_complete);
        }
    }

    #[test]
    fn recovered_connection_still_requires_a_successful_settle_event() {
        let error = settle_after_read_recovery(Some(1)).unwrap_err();
        assert!(
            matches!(error, SettleError::Failed { status: 1, .. }),
            "{error}"
        );
    }

    #[test]
    fn recovered_guiding_state_without_settle_done_is_not_success() {
        let error = settle_after_read_recovery(None).unwrap_err();
        assert!(matches!(error, SettleError::NotReported { .. }), "{error}");
    }

    fn settle_after_read_recovery(status: Option<i32>) -> Result<SettleOutcome, SettleError> {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let server = thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            stream
                .set_read_timeout(Some(Duration::from_secs(15)))
                .unwrap();
            let mut reader = BufReader::new(stream.try_clone().unwrap());
            let request = read_rpc(&mut reader);
            assert_eq!(request["method"], "dither");
            writeln!(
                stream,
                "{}",
                serde_json::json!({"result": 0, "id": request["id"]})
            )
            .unwrap();
            assert_eq!(read_rpc(&mut reader)["method"], "get_app_state");
            // Keep the old socket open but stop answering RPC, as overnight.
            let mut line = String::new();
            assert_eq!(reader.read_line(&mut line).unwrap(), 0);
            let (mut stream, _) = listener.accept().unwrap();
            stream
                .set_read_timeout(Some(Duration::from_secs(3)))
                .unwrap();
            let mut reader = BufReader::new(stream.try_clone().unwrap());
            let request = read_rpc(&mut reader);
            assert_eq!(
                request["method"], "get_app_state",
                "never replay the dither"
            );
            writeln!(
                stream,
                "{}",
                serde_json::json!({"result": "Guiding", "id": request["id"]})
            )
            .unwrap();
            thread::sleep(Duration::from_millis(100));
            if let Some(status) = status {
                let _ = writeln!(
                    stream,
                    "{}",
                    serde_json::json!({"Event":"SettleDone","Status":status,"TotalFrames":12})
                );
            }
            let mut end = String::new();
            let _ = reader.read_line(&mut end);
        });
        let mut client = Phd2Client::new("127.0.0.1", port);
        client.connect().unwrap();
        let waiter = client.dither_arm(5.0, false, 1.5, 30.0, 120.0).unwrap();
        let waiting = thread::spawn(move || waiter.wait(Duration::from_secs(12)));
        assert_eq!(client.get_app_state().unwrap(), Phd2State::Guiding);
        let outcome = waiting.join().unwrap();
        client.disconnect();
        server.join().unwrap();
        outcome
    }

    #[test]
    fn recovery_is_bounded_and_respects_auto_reconnect_disabled() {
        for auto_reconnect in [false, true] {
            let listener = TcpListener::bind("127.0.0.1:0").unwrap();
            let port = listener.local_addr().unwrap().port();
            let server = thread::spawn(move || {
                for _ in 0..if auto_reconnect { 2 } else { 1 } {
                    let (stream, _) = listener.accept().unwrap();
                    stream
                        .set_read_timeout(Some(Duration::from_secs(3)))
                        .unwrap();
                    let mut reader = BufReader::new(stream);
                    assert_eq!(read_rpc(&mut reader)["method"], "get_app_state");
                    // Neither connection can service the request.
                }
            });
            let mut client = Phd2Client::with_config(
                "127.0.0.1",
                port,
                Phd2ConnectionConfig {
                    auto_reconnect,
                    ..Default::default()
                },
            );
            client.connect().unwrap();
            let error = client.get_app_state().unwrap_err();
            assert_eq!(
                error.message().contains("fresh connection also failed"),
                auto_reconnect
            );
            assert!(!client.is_connected());
            client.disconnect();
            server.join().unwrap();
        }
    }

    fn read_rpc(reader: &mut BufReader<TcpStream>) -> serde_json::Value {
        let mut line = String::new();
        reader.read_line(&mut line).unwrap();
        serde_json::from_str(&line).unwrap()
    }

    #[test]
    fn stop_capture_recovers_a_stalled_connection_and_confirms_stopped() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let server = thread::spawn(move || {
            let (stalled, _) = listener.accept().unwrap();
            stalled
                .set_read_timeout(Some(Duration::from_secs(15)))
                .unwrap();
            let mut reader = BufReader::new(stalled);
            assert_eq!(read_rpc(&mut reader)["method"], "stop_capture");
            // The client must close the stale socket, not send another stop on it.
            let mut line = String::new();
            assert_eq!(reader.read_line(&mut line).unwrap(), 0);
            let (mut stream, _) = listener.accept().unwrap();
            stream
                .set_read_timeout(Some(Duration::from_secs(3)))
                .unwrap();
            let mut reader = BufReader::new(stream.try_clone().unwrap());
            for (method, result) in [
                ("stop_capture", serde_json::json!(0)),
                ("get_app_state", serde_json::json!("Stopped")),
            ] {
                let request = read_rpc(&mut reader);
                assert_eq!(request["method"], method);
                writeln!(
                    stream,
                    "{}",
                    serde_json::json!({
                        "jsonrpc": "2.0", "result": result, "id": request["id"]
                    })
                )
                .unwrap();
            }
        });
        let mut client = Phd2Client::new("127.0.0.1", port);
        client.connect().unwrap();
        client.stop_capture().unwrap();
        assert_eq!(client.get_app_state_name().unwrap(), "Stopped");
        client.disconnect();
        server.join().unwrap();
    }

    #[test]
    fn uncertain_dither_is_not_replayed_and_old_settle_cannot_complete_after_reconnect() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let server = thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let mut reader = BufReader::new(stream);
            assert_eq!(read_rpc(&mut reader)["method"], "dither");
            // The dither may have run; lose the reply and the connection.
            drop(reader);
            let (mut stream, _) = listener.accept().unwrap();
            stream
                .set_read_timeout(Some(Duration::from_secs(3)))
                .unwrap();
            let mut reader = BufReader::new(stream.try_clone().unwrap());
            let request = read_rpc(&mut reader);
            assert_eq!(request["method"], "get_app_state", "must not replay dither");
            writeln!(
                stream,
                "{}",
                serde_json::json!({
                    "jsonrpc": "2.0", "result": "Guiding", "id": request["id"]
                })
            )
            .unwrap();
            let request = read_rpc(&mut reader);
            assert_eq!(request["method"], "guide");
            writeln!(
                stream,
                "{}",
                serde_json::json!({
                    "jsonrpc": "2.0", "result": 0, "id": request["id"]
                })
            )
            .unwrap();
            writeln!(stream, "{{\"Event\":\"SettleDone\",\"Status\":0}}").unwrap();
            // Keep the connection alive until the client finishes checking settle.
            let mut end = String::new();
            assert_eq!(reader.read_line(&mut end).unwrap(), 0);
        });
        let mut client = Phd2Client::new("127.0.0.1", port);
        client.connect().unwrap();
        let old_waiter = client.arm_settle();
        let start = Instant::now();
        assert!(client.dither_arm(2.0, false, 1.0, 1.0, 5.0).is_err());
        assert!(
            start.elapsed() < Duration::from_secs(3),
            "EOF must wake the waiter"
        );
        assert_eq!(client.get_app_state().unwrap(), Phd2State::Guiding);
        let waiter = client.guide_arm(1.0, 1.0, 5.0).unwrap();
        waiter.wait(Duration::from_secs(2)).unwrap();
        assert!(old_waiter.wait(Duration::from_millis(50)).is_err());
        client.disconnect();
        let gone = client.get_app_state().unwrap_err();
        assert!(matches!(gone, Phd2Error::NotConnected(_)), "{gone:?}");
        assert!(gone.message().contains("Not connected"));
        server.join().unwrap();
    }

    #[test]
    fn rpc_error_and_fragmented_response_do_not_reconnect() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let server = thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            stream
                .set_read_timeout(Some(Duration::from_secs(3)))
                .unwrap();
            let mut reader = BufReader::new(stream.try_clone().unwrap());
            let request = read_rpc(&mut reader);
            writeln!(stream, "{}", serde_json::json!({
                "jsonrpc": "2.0", "error": {"code": 1, "message": "no star"}, "id": request["id"]
            })).unwrap();
            let request = read_rpc(&mut reader);
            let response = format!(
                "{}\r\n",
                serde_json::json!({
                    "jsonrpc": "2.0", "result": "Guiding", "id": request["id"]
                })
            );
            let split = response.len() / 2;
            stream.write_all(&response.as_bytes()[..split]).unwrap();
            thread::sleep(Duration::from_millis(200));
            stream.write_all(&response.as_bytes()[split..]).unwrap();
        });
        let mut client = Phd2Client::new("127.0.0.1", port);
        client.connect().unwrap();
        let refused = client.find_star().unwrap_err();
        assert!(matches!(refused, Phd2Error::Refused(_)), "{refused:?}");
        assert!(refused.message().contains("no star"));
        assert_eq!(client.get_app_state().unwrap(), Phd2State::Guiding);
        client.disconnect();
        server.join().unwrap();
    }

    /// PHD2 answering `get_lock_position` with null or without a numeric x
    /// and y has no lock position; any other answer that is not an array is
    /// a protocol fault. The words are the ones the operator has always read.
    #[test]
    fn lock_position_answers_without_a_position_are_no_lock_position() {
        let answers = [
            (
                serde_json::Value::Null,
                "get_lock_position: expected array, got null",
                true,
            ),
            (
                serde_json::json!([]),
                "get_lock_position: missing or non-numeric X",
                true,
            ),
            (
                serde_json::json!([1.5]),
                "get_lock_position: missing or non-numeric Y",
                true,
            ),
            (
                serde_json::json!(5),
                "get_lock_position: expected array, got 5",
                false,
            ),
        ];
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let replies: Vec<serde_json::Value> = answers.iter().map(|a| a.0.clone()).collect();
        let server = thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            stream
                .set_read_timeout(Some(Duration::from_secs(3)))
                .unwrap();
            let mut reader = BufReader::new(stream.try_clone().unwrap());
            for result in replies {
                let request = read_rpc(&mut reader);
                writeln!(
                    stream,
                    "{}",
                    serde_json::json!({"jsonrpc": "2.0", "result": result, "id": request["id"]})
                )
                .unwrap();
            }
        });
        let mut client = Phd2Client::new("127.0.0.1", port);
        client.connect().unwrap();
        for (_, words, no_lock) in answers {
            let error = client.get_lock_position().unwrap_err();
            assert_eq!(error.to_string(), words);
            assert_eq!(
                matches!(error, Phd2Error::NoLockPosition(_)),
                no_lock,
                "{error:?}"
            );
        }
        client.disconnect();
        server.join().unwrap();
    }

    #[test]
    fn clear_calibration_uses_phd2_positional_parameter_array() {
        let listener = TcpListener::bind("127.0.0.1:0").expect("bind mock PHD2");
        let port = listener.local_addr().unwrap().port();
        let server = thread::spawn(move || {
            let (stream, _) = listener.accept().expect("accept client");
            let mut reader = BufReader::new(stream.try_clone().unwrap());
            let mut line = String::new();
            reader.read_line(&mut line).expect("read request");
            let request: serde_json::Value =
                serde_json::from_str(line.trim()).expect("valid request JSON");
            assert_eq!(request["method"], "clear_calibration");
            assert_eq!(request["params"], serde_json::json!(["both"]));

            let id = request["id"].as_u64().expect("numeric request id");
            let mut writer = stream;
            writeln!(
                writer,
                "{}",
                serde_json::json!({"jsonrpc": "2.0", "result": 0, "id": id})
            )
            .expect("write response");
            writer.flush().expect("flush response");
        });

        let mut client = Phd2Client::new("127.0.0.1", port);
        client.connect().expect("connect mock PHD2");
        client
            .clear_calibration("both")
            .expect("clear calibration response");
        client.disconnect();
        server.join().expect("mock server completed");
    }

    /// PHD2 measures the selected star in every looping frame. A recovery
    /// compares that against the star the run guided on, so the measurement
    /// must be the one from the newest frame, and a frame with no star
    /// selected must not leave an older star standing in for it.
    #[test]
    fn looping_frames_carry_the_selected_star_and_forget_it_when_gone() {
        let looping = LoopingFrames::default();
        looping.record(&serde_json::json!({"Frame": 7, "SNR": 59.4, "StarMass": 21763.0}));
        let star = *looping.star.lock().unwrap();
        assert_eq!(
            star,
            Some(LoopingStar {
                frame: 1,
                snr: 59.4,
                star_mass: 21763.0
            })
        );
        looping.record(&serde_json::json!({"Frame": 8}));
        assert_eq!(*looping.star.lock().unwrap(), None);
        assert_eq!(looping.count.load(Ordering::SeqCst), 2);
    }

    /// Guide steps carry the star's mass; the rolling statistics report it so
    /// a later star can be compared with the one the run guided on.
    #[test]
    fn rolling_stats_report_the_guide_star_mass() {
        let lines: Vec<String> = (0..4)
            .map(|i| {
                format!(
                    r#"{{"Event":"GuideStep","Frame":{i},"RADistanceRaw":0.2,"DECDistanceRaw":0.1,"SNR":230.0,"StarMass":750000}}"#
                )
            })
            .collect();
        let stats = feed_lines(&lines);
        assert!((stats.star_mass - 750_000.0).abs() < 1e-6, "{stats:?}");
        assert!((stats.snr - 230.0).abs() < 1e-6, "{stats:?}");
    }

    /// PHD2's star image arrives as standard base64, padded, possibly broken
    /// across lines; the pixels decode whether or not the padding is there.
    #[test]
    fn star_image_pixels_decode_from_phd2s_base64() {
        let pixels: Vec<u8> = (0u8..=255).collect();
        for (encoded, expected) in [
            ("AAEC", &pixels[..3]),
            ("AAECAw==", &pixels[..4]),
            ("AAECAw", &pixels[..4]),
            ("AAECAwQ=", &pixels[..5]),
            ("  AAEC\r\nAwQ=\n", &pixels[..5]),
            ("", &pixels[..0]),
        ] {
            assert_eq!(
                decode_star_pixels(encoded).as_deref(),
                Ok(expected),
                "{encoded:?}"
            );
        }
        let long = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8gISIjJCUmJygpKissLS4vMDEyMzQ1Njc4OTo7PD0+P0BBQkNERUZHSElKS0xNTk9QUVJTVFVWV1hZWltcXV5fYGFiY2RlZmdoaWprbG1ub3BxcnN0dXZ3eHl6e3x9fn+AgYKDhIWGh4iJiouMjY6PkJGSk5SVlpeYmZqbnJ2en6ChoqOkpaanqKmqq6ytrq+wsbKztLW2t7i5uru8vb6/wMHCw8TFxsfIycrLzM3Oz9DR0tPU1dbX2Nna29zd3t/g4eLj5OXm5+jp6uvs7e7v8PHy8/T19vf4+fr7/P3+/w==";
        assert_eq!(decode_star_pixels(long).as_deref(), Ok(&pixels[..]));
        assert!(decode_star_pixels("AA*C").is_err());
    }

    /// The operator's configured PHD2 is the one started; one that is not
    /// there is refused with the setting to fix, never swapped for another.
    #[test]
    fn a_configured_phd2_is_the_one_found() {
        let dir = std::env::temp_dir().join(format!("skotiq-phd2-find-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let program = dir.join("phd2-custom");
        std::fs::write(&program, b"").unwrap();

        assert_eq!(
            find_phd2(Some(&program)),
            Ok(Phd2Program::File(program.clone()))
        );
        let missing = dir.join("not-there");
        let refused = find_phd2(Some(&missing)).unwrap_err();
        assert!(refused.contains("not-there"), "{refused}");
        assert!(refused.contains("PHD2 executable path"), "{refused}");
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
