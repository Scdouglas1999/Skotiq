//! The INDI client: one connection to an INDI server, shared by every
//! device on it. A heartbeat recovers the connection (`check_device`).

use crate::error::{IndiError, IndiResult};
use crate::protocol::names::*;
use crate::{
    IndiDevice, IndiDeviceDescription, IndiPermission, IndiProperty, IndiPropertyState,
    IndiPropertyType, IndiSwitchRule, IndiTimeoutConfig, IndiTimeoutError, INDI_DEFAULT_PORT,
};
use base64::{engine::general_purpose::STANDARD as BASE64, Engine as _};
use quick_xml::events::Event;
use std::collections::HashMap;
use std::hash::{Hash, Hasher};
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::{Arc, Mutex as StdMutex};
use std::time::Duration;
use tokio::io::{AsyncRead, AsyncWrite, AsyncWriteExt};
use tokio::net::TcpStream;
use tokio::sync::{broadcast, mpsc, oneshot, RwLock};
use tokio::time::{sleep, timeout, Instant};

mod config;
mod event;
mod health;
mod jitter;
mod properties;
mod reader;
#[cfg(test)]
mod tests;
mod xml;

pub use config::*;
pub use event::*;
use jitter::*;
pub(crate) use xml::*;

pub const DEFAULT_PROTOCOL_VERSION: &str = "1.7";

const EVENT_CHANNEL_CAPACITY: usize = 1024;

/// Whether a property update time read after a command is from a newer
/// update than the one read before it.
fn is_newer_update(before_ms: Option<u64>, after_ms: Option<u64>) -> bool {
    match (before_ms, after_ms) {
        (None, Some(_)) => true,
        (Some(before), Some(after)) => after > before,
        _ => false,
    }
}

/// How long a driver gets to read a device back as connected. A libindi
/// driver runs its handshake before it answers CONNECT, and some take more
/// than ten seconds: the Gemini flat panel driver gives an older firmware's
/// ping 10 s before it tries the current one, MyFocuserPro2 makes three
/// attempts a second apart with a 5 s read each.
const DEVICE_CONNECT_TIMEOUT: Duration = Duration::from_secs(30);

/// How long a driver gets to read a device back as disconnected.
const DEVICE_DISCONNECT_TIMEOUT: Duration = Duration::from_secs(5);

/// Number element limits (min, max, step)
#[derive(Debug, Clone, Default)]
pub struct NumberLimits {
    pub min: Option<f64>,
    pub max: Option<f64>,
    pub step: Option<f64>,
    pub format: Option<String>,
}

type PropertyValueMap = HashMap<(String, String, String), String>;

type NumberLimitsMap = HashMap<(String, String, String), NumberLimits>;

type BlobMap = HashMap<(String, String, String), Vec<u8>>;

/// Milliseconds since UNIX epoch when a property last received a `set*Vector` update.
type PropertyUpdateMap = HashMap<(String, String), u64>;

pub struct IndiClient {
    host: String,
    port: u16,
    connected: Arc<AtomicBool>,
    /// Monotonically incremented on every connect/disconnect so orphaned reader
    /// or writer tasks from a previous connection cannot clobber a newer one.
    connection_epoch: Arc<AtomicU64>,
    devices: Arc<RwLock<HashMap<String, IndiDevice>>>,
    properties: Arc<RwLock<HashMap<(String, String), IndiProperty>>>,
    property_values: Arc<RwLock<PropertyValueMap>>,
    /// Per-property last server update time.
    property_updated_ms: Arc<RwLock<PropertyUpdateMap>>,
    number_limits: Arc<RwLock<NumberLimitsMap>>,
    latest_blobs: Arc<RwLock<BlobMap>>,
    tx: Option<mpsc::Sender<String>>,
    event_tx: broadcast::Sender<IndiEvent>,
    timeout_config: IndiTimeoutConfig,
    /// Atomic timestamp for last keepalive sent (milliseconds since UNIX epoch)
    last_keepalive_ms: Arc<AtomicU64>,
    /// Atomic timestamp for last keepalive response received (milliseconds since UNIX epoch)
    last_keepalive_response_ms: Arc<AtomicU64>,
    /// Atomic flag to prevent overlapping keepalive checks
    keepalive_in_progress: Arc<AtomicBool>,
    reconnecting: Arc<AtomicBool>,
    reconnect_attempts: Arc<AtomicU32>,
    reader_status: Arc<RwLock<ReaderStatus>>,
    shutdown_tx: Option<oneshot::Sender<()>>,
    protocol_config: ProtocolConfig,
    server_version: Arc<RwLock<Option<String>>>,
    reconnection_config: ReconnectionConfig,
    /// Per-instance jitter PRNG used for reconnect/restart backoff. See
    /// [`make_jitter_rng`] for the seeding rationale.
    jitter_rng: JitterRng,
}

impl IndiClient {
    pub fn new(host: &str, port: Option<u16>) -> Self {
        Self::with_timeout_config(host, port, IndiTimeoutConfig::default())
    }

    pub fn with_timeout_config(
        host: &str,
        port: Option<u16>,
        timeout_config: IndiTimeoutConfig,
    ) -> Self {
        Self::with_full_config(
            host,
            port,
            timeout_config,
            ProtocolConfig::default(),
            ReconnectionConfig::default(),
        )
    }

    pub fn with_full_config(
        host: &str,
        port: Option<u16>,
        timeout_config: IndiTimeoutConfig,
        protocol_config: ProtocolConfig,
        reconnection_config: ReconnectionConfig,
    ) -> Self {
        let (event_tx, _) = broadcast::channel(EVENT_CHANNEL_CAPACITY);
        let now = current_time_ms();
        // `None` is the INDI default port (7624).
        let resolved_port = port.unwrap_or(INDI_DEFAULT_PORT);
        let jitter_rng = make_jitter_rng(host, resolved_port);
        Self {
            host: host.to_string(),
            port: resolved_port,
            connected: Arc::new(AtomicBool::new(false)),
            connection_epoch: Arc::new(AtomicU64::new(0)),
            devices: Arc::new(RwLock::new(HashMap::new())),
            properties: Arc::new(RwLock::new(HashMap::new())),
            property_values: Arc::new(RwLock::new(HashMap::new())),
            property_updated_ms: Arc::new(RwLock::new(HashMap::new())),
            number_limits: Arc::new(RwLock::new(HashMap::new())),
            latest_blobs: Arc::new(RwLock::new(HashMap::new())),
            tx: None,
            event_tx,
            timeout_config,
            last_keepalive_ms: Arc::new(AtomicU64::new(now)),
            last_keepalive_response_ms: Arc::new(AtomicU64::new(now)),
            keepalive_in_progress: Arc::new(AtomicBool::new(false)),
            reconnecting: Arc::new(AtomicBool::new(false)),
            reconnect_attempts: Arc::new(AtomicU32::new(0)),
            reader_status: Arc::new(RwLock::new(ReaderStatus::Stopped)),
            shutdown_tx: None,
            protocol_config,
            server_version: Arc::new(RwLock::new(None)),
            reconnection_config,
            jitter_rng,
        }
    }

    pub fn host(&self) -> &str {
        &self.host
    }

    pub fn port(&self) -> u16 {
        self.port
    }

    pub fn timeout_config(&self) -> &IndiTimeoutConfig {
        &self.timeout_config
    }

    pub fn set_timeout_config(&mut self, config: IndiTimeoutConfig) {
        self.timeout_config = config;
    }

    pub fn protocol_config(&self) -> &ProtocolConfig {
        &self.protocol_config
    }

    pub fn reconnection_config(&self) -> &ReconnectionConfig {
        &self.reconnection_config
    }

    pub fn set_reconnection_config(&mut self, config: ReconnectionConfig) {
        self.reconnection_config = config;
    }

    pub async fn server_version(&self) -> Option<String> {
        self.server_version.read().await.clone()
    }

    /// Get the detected server protocol version as a Result
    /// Returns Ok with the version string if available, or Err if not detected
    pub async fn get_server_version(&self) -> IndiResult<String> {
        self.server_version
            .read()
            .await
            .clone()
            .ok_or_else(|| IndiError::ProtocolError("Server version not detected".to_string()))
    }

    pub fn subscribe(&self) -> broadcast::Receiver<IndiEvent> {
        self.event_tx.subscribe()
    }

    pub async fn clear_blob(&self, device: &str, property: &str, element: &str) {
        self.latest_blobs.write().await.remove(&(
            device.to_string(),
            property.to_string(),
            element.to_string(),
        ));
    }

    pub async fn take_blob(&self, device: &str, property: &str, element: &str) -> Option<Vec<u8>> {
        self.latest_blobs.write().await.remove(&(
            device.to_string(),
            property.to_string(),
            element.to_string(),
        ))
    }

    pub async fn connect(&mut self) -> IndiResult<()> {
        let addr = format!("{}:{}", self.host, self.port);
        let connection_timeout = self.timeout_config.connection_timeout();

        let stream = match timeout(connection_timeout, TcpStream::connect(&addr)).await {
            Ok(Ok(stream)) => stream,
            Ok(Err(e)) => {
                return Err(IndiError::ConnectionFailed(format!(
                    "Failed to connect to INDI server at {}: {}. Check that the server is running and the address is correct.",
                    addr, e
                )));
            }
            Err(_) => {
                return Err(IndiError::ConnectionTimeout {
                    host: self.host.clone(),
                    port: self.port,
                    duration: connection_timeout,
                });
            }
        };

        let (read_half, write_half) = stream.into_split();

        let (tx, rx) = mpsc::channel::<String>(100);
        self.tx = Some(tx);

        // Advance the connection epoch before replacing shutdown_tx so any
        // previous reader/writer task exiting on drop sees a superseded epoch
        // and cannot overwrite this connection's status or connected flag.
        let epoch = self.connection_epoch.fetch_add(1, Ordering::SeqCst) + 1;
        let connection_epoch = self.connection_epoch.clone();

        let (shutdown_tx, shutdown_rx) = oneshot::channel();
        self.shutdown_tx = Some(shutdown_tx);

        tokio::spawn(Self::writer_task(
            write_half,
            rx,
            self.connected.clone(),
            epoch,
            connection_epoch.clone(),
        ));

        // Reset keepalive state before spawning reader task
        // This prevents stale keepalive data from causing false disconnections
        let now = current_time_ms();
        self.last_keepalive_ms.store(now, Ordering::SeqCst);
        self.last_keepalive_response_ms.store(now, Ordering::SeqCst);
        self.keepalive_in_progress.store(false, Ordering::SeqCst);

        let devices = self.devices.clone();
        let properties = self.properties.clone();
        let property_values = self.property_values.clone();
        let property_updated_ms = self.property_updated_ms.clone();
        let number_limits = self.number_limits.clone();
        let latest_blobs = self.latest_blobs.clone();
        let connected = self.connected.clone();
        let event_tx = self.event_tx.clone();
        let reader_status = self.reader_status.clone();
        let server_version = self.server_version.clone();
        let last_keepalive_response_ms = self.last_keepalive_response_ms.clone();
        let timeout_config = self.timeout_config.clone();

        *self.reader_status.write().await = ReaderStatus::Running;

        tokio::spawn(async move {
            Self::supervised_reader_task(
                read_half,
                devices,
                properties,
                property_values,
                property_updated_ms,
                number_limits,
                latest_blobs,
                connected,
                event_tx,
                reader_status,
                server_version,
                last_keepalive_response_ms,
                timeout_config,
                shutdown_rx,
                epoch,
                connection_epoch,
            )
            .await;
        });

        self.connected.store(true, Ordering::SeqCst);

        // Request device list with configured protocol version
        let version = &self.protocol_config.preferred_version;
        self.send_command(&format!("<getProperties version=\"{}\"/>", version))
            .await?;

        Ok(())
    }

    /// Disconnect from the INDI server
    ///
    /// This performs a graceful shutdown:
    /// 1. Sends shutdown signal to reader task
    /// 2. Closes the writer channel
    /// 3. Clears all cached device/property state
    /// 4. Resets the keepalive and reconnect state
    pub async fn disconnect(&mut self) -> IndiResult<()> {
        tracing::info!("Disconnecting from INDI server {}:{}", self.host, self.port);

        self.connection_epoch.fetch_add(1, Ordering::SeqCst);
        if let Some(tx) = self.shutdown_tx.take() {
            let _ = tx.send(());
        }

        self.tx = None; // Drop sender, which will close the writer task
        self.connected.store(false, Ordering::SeqCst);

        // Clear cached state. `latest_blobs` holds a whole decoded frame and
        // `property_updated_ms` feeds staleness checks that would otherwise read
        // pre-disconnect timestamps as fresh after a reconnect.
        self.devices.write().await.clear();
        self.properties.write().await.clear();
        self.property_values.write().await.clear();
        self.property_updated_ms.write().await.clear();
        self.number_limits.write().await.clear();
        self.latest_blobs.write().await.clear();

        // Reset keepalive state to clean up any in-flight keepalive checks
        self.keepalive_in_progress.store(false, Ordering::SeqCst);
        self.reconnecting.store(false, Ordering::SeqCst);
        self.reconnect_attempts.store(0, Ordering::SeqCst);

        *self.reader_status.write().await = ReaderStatus::Stopped;

        Ok(())
    }

    pub async fn is_connected(&self) -> bool {
        self.connected.load(Ordering::SeqCst)
    }

    pub async fn reader_status(&self) -> ReaderStatus {
        *self.reader_status.read().await
    }

    /// Send a raw INDI command
    pub async fn send_command(&mut self, command: &str) -> IndiResult<()> {
        if let Some(tx) = &self.tx {
            tx.send(command.to_string()).await.map_err(|e| {
                IndiError::ChannelClosed(format!(
                    "Failed to send INDI command to {}:{}: {}. The connection may have been lost.",
                    self.host, self.port, e
                ))
            })
        } else {
            Err(IndiError::NotConnected)
        }
    }
}

impl Default for IndiClient {
    fn default() -> Self {
        Self::new("localhost", None)
    }
}
