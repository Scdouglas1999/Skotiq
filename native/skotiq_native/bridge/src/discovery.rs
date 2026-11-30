//! Device discovery: one scan per (device type, driver) pair, and [`Bus`],
//! the one owner of what the scans last found.

use crate::device::{DeviceInfo, DeviceKind, DriverType};
use crate::device_manager::get_device_manager;
use crate::error::SkotiqError;
use skotiq_native::{DiscoveryScope, NativeDeviceInfo};
use std::collections::HashMap;
use std::future::Future;
use std::sync::OnceLock;
use std::time::{Duration, Instant};
use tokio::sync::Mutex;

pub(crate) const CACHE_TTL: Duration = Duration::from_secs(60);

/// Outcome of one (device type, driver) scan.
struct Scan {
    result: Result<Vec<DeviceInfo>, String>,
    at: Instant,
}

/// One Alpaca broadcast answers for every device type: when it ran and what
/// answered, with the kind each device maps to.
type AlpacaSweep = Option<(Instant, Vec<(DeviceKind, DeviceInfo)>)>;

/// A native enumeration and the scope it was found in.
struct NativeEnumeration {
    scope: DiscoveryScope,
    devices: Vec<NativeDeviceInfo>,
    at: Instant,
}

/// What discovery last found on the bus, each answer reused for `ttl`, and
/// the one way to forget it all.
pub(crate) struct Bus {
    ttl: Duration,
    /// Held across a whole [`discover_devices`], so a second caller asking at
    /// the same moment reads what the first one found instead of probing
    /// every backend again.
    in_progress: Mutex<()>,
    /// A failed scan is remembered as well, so a broken backend is asked
    /// again only after `ttl` and never hides what another driver found for
    /// the same type.
    scans: Mutex<HashMap<(DeviceKind, DriverType), Scan>>,
    /// Discovery asks one type at a time; without this one user scan would
    /// broadcast once per type.
    alpaca_sweep: Mutex<AlpacaSweep>,
    /// Held across an enumeration, so asking once per device type enumerates
    /// once.
    native: Mutex<Option<NativeEnumeration>>,
}

pub(crate) fn bus() -> &'static Bus {
    static BUS: OnceLock<Bus> = OnceLock::new();
    BUS.get_or_init(|| Bus::new(CACHE_TTL))
}

impl Bus {
    fn new(ttl: Duration) -> Self {
        Self {
            ttl,
            in_progress: Mutex::new(()),
            scans: Mutex::new(HashMap::new()),
            alpaca_sweep: Mutex::new(None),
            native: Mutex::new(None),
        }
    }

    /// Forgets every answer, so the next discovery asks every backend again.
    async fn forget(&self) {
        self.scans.lock().await.clear();
        *self.alpaca_sweep.lock().await = None;
        *self.native.lock().await = None;
    }

    /// The devices of `device_type` each of `drivers` supplies, and the
    /// drivers that failed. A pair is scanned with `scan` when its answer is
    /// missing or older than `ttl`.
    async fn devices_of<S, Fut>(
        &self,
        device_type: DeviceKind,
        drivers: &[DriverType],
        scan: S,
    ) -> (Vec<DeviceInfo>, Vec<(DriverType, String)>)
    where
        S: Fn(DeviceKind, DriverType) -> Fut,
        Fut: Future<Output = Result<Vec<DeviceInfo>, String>>,
    {
        let _in_progress = self.in_progress.lock().await;
        let mut found = Vec::new();
        let mut errors = Vec::new();
        for &driver in drivers {
            let key = (device_type, driver);
            let remembered = self.scans.lock().await.get(&key).and_then(|scan| {
                (scan.at.elapsed() < self.ttl).then(|| (scan.result.clone(), scan.at.elapsed()))
            });
            let result = match remembered {
                Some((result, age)) => {
                    tracing::debug!(
                        "Reusing the {:.1}s old ({:?}, {:?}) scan",
                        age.as_secs_f32(),
                        device_type,
                        driver
                    );
                    result
                }
                None => {
                    let result = scan(device_type, driver).await;
                    match &result {
                        Ok(devices) => tracing::debug!(
                            "Scan complete for ({:?}, {:?}): {} devices",
                            device_type,
                            driver,
                            devices.len()
                        ),
                        Err(err) => tracing::warn!(
                            "Scan failed for ({:?}, {:?}): {}",
                            device_type,
                            driver,
                            err
                        ),
                    }
                    self.scans.lock().await.insert(
                        key,
                        Scan {
                            result: result.clone(),
                            at: Instant::now(),
                        },
                    );
                    result
                }
            };
            match result {
                Ok(devices) => found.extend(devices),
                Err(err) => errors.push((driver, err)),
            }
        }
        (found, errors)
    }

    /// The devices of `device_type` in the Alpaca sweep, running `sweep`
    /// first when there is none or it is older than `ttl`.
    async fn alpaca_devices<F, Fut>(&self, device_type: DeviceKind, sweep: F) -> Vec<DeviceInfo>
    where
        F: FnOnce() -> Fut,
        Fut: Future<Output = Vec<(DeviceKind, DeviceInfo)>>,
    {
        let mut cached = self.alpaca_sweep.lock().await;
        let fresh = cached
            .as_ref()
            .is_some_and(|(at, _)| at.elapsed() < self.ttl);
        if !fresh {
            *cached = Some((Instant::now(), sweep().await));
        }
        let (_, devices) = cached
            .as_ref()
            .expect("the sweep is cached above when missing or stale");
        devices
            .iter()
            .filter(|(dt, _)| *dt == device_type)
            .map(|(_, info)| info.clone())
            .collect()
    }

    /// The native devices within `scope`, from an enumeration of that scope
    /// at most `max_age` old, else from `enumerate`.
    async fn native_devices<F, Fut>(
        &self,
        scope: &DiscoveryScope,
        max_age: Duration,
        enumerate: F,
    ) -> Result<Vec<NativeDeviceInfo>, skotiq_device::DriverError>
    where
        F: FnOnce(DiscoveryScope) -> Fut,
        Fut: Future<Output = Result<Vec<NativeDeviceInfo>, skotiq_device::DriverError>>,
    {
        let mut cached = self.native.lock().await;
        if let Some(found) = cached
            .as_ref()
            .filter(|found| found.scope == *scope && found.at.elapsed() < max_age)
        {
            return Ok(found.devices.clone());
        }
        let devices = enumerate(scope.clone()).await?;
        *cached = Some(NativeEnumeration {
            scope: scope.clone(),
            devices: devices.clone(),
            at: Instant::now(),
        });
        Ok(devices)
    }
}

/// Forgets every discovery result, so the next discovery asks every backend
/// again: on a rescan the user asked for, on a hot-plug arrival or removal,
/// and when a device is not where the last enumeration put it.
pub(crate) async fn forget() {
    bus().forget().await;
    tracing::info!("Discovery cache invalidated");
}

// Device discovery for ASCOM and Alpaca

/// Discover Alpaca devices at a specific server address
pub(crate) async fn alpaca_at_address(
    host: String,
    port: u16,
) -> Result<Vec<DeviceInfo>, SkotiqError> {
    use skotiq_alpaca::get_configured_devices;

    tracing::debug!("Discovering Alpaca devices at {}:{}", host, port);

    let alpaca_devices = get_configured_devices(&host, port).await.map_err(|e| {
        SkotiqError::connection_failed(
            format!("{}:{}", host, port),
            format!("Failed to connect to Alpaca server: {}", e),
        )
    })?;

    let mut devices = Vec::new();
    for alpaca_dev in alpaca_devices {
        let device_type = alpaca_dev.device_type.kind();

        // Generate display name using unique_id for disambiguation
        let unique_id = if alpaca_dev.unique_id.is_empty() {
            None
        } else {
            Some(alpaca_dev.unique_id.clone())
        };
        let display_name = DeviceInfo::generate_display_name(
            &alpaca_dev.device_name,
            None,
            unique_id.as_deref(),
            None,
        );

        devices.push(DeviceInfo {
            id: alpaca_dev.id(),
            name: alpaca_dev.device_name.clone(),
            device_type,
            driver_type: DriverType::Alpaca,
            description: format!("Alpaca device at {}", alpaca_dev.base_url),
            driver_version: "Alpaca".to_string(),
            serial_number: None,
            unique_id,
            display_name,
        });
    }

    Ok(devices)
}

/// Discover INDI devices at a specific server address
pub(crate) async fn indi_at_address(
    host: String,
    port: u16,
) -> Result<Vec<DeviceInfo>, SkotiqError> {
    tracing::debug!("Discovering INDI devices at {}:{}", host, port);

    get_device_manager()
        .discover_indi_devices(&host, port)
        .await
        .map_err(|e| {
            SkotiqError::connection_failed(
                format!("{}:{}", host, port),
                format!("Failed to connect to INDI server: {}", e),
            )
        })
}

pub(crate) async fn query_indi_device_serial_from_client(
    client: &skotiq_indi::IndiClient,
    device_name: &str,
) -> Option<String> {
    const SERIAL_CANDIDATES: [(&str, &str); 8] = [
        ("DEVICE_INFO", "DEVICE_SERIAL"),
        ("DEVICE_INFO", "SERIAL"),
        ("EQUIPMENT_INFO", "SERIAL"),
        ("DRIVER_INFO", "SERIAL"),
        ("INFO", "SERIAL"),
        ("DEVICE", "SERIAL"),
        ("DEVICE_INFO", "SN"),
        ("INFO", "SN"),
    ];

    for (property, element) in SERIAL_CANDIDATES {
        if let Some(value) = client
            .get_property_value(device_name, property, element)
            .await
        {
            let trimmed = value.trim();
            if !trimmed.is_empty() {
                return Some(trimmed.to_string());
            }
        }
    }

    let properties = client.get_properties(device_name).await;
    for property in properties {
        let property_upper = property.name.to_uppercase();
        if !(property_upper.contains("INFO") || property_upper.contains("DEVICE")) {
            continue;
        }

        for element in property.elements {
            let element_upper = element.to_uppercase();
            if element_upper.contains("SERIAL") || element_upper == "SN" {
                if let Some(value) = client
                    .get_property_value(device_name, &property.name, &element)
                    .await
                {
                    let trimmed = value.trim();
                    if !trimmed.is_empty() {
                        return Some(trimmed.to_string());
                    }
                }
            }
        }
    }

    None
}

pub(crate) async fn query_indi_serials_for_server(
    host: &str,
    port: u16,
    device_names: &[String],
) -> HashMap<String, String> {
    let mut serials = HashMap::new();
    let mut client = skotiq_indi::IndiClient::new(host, Some(port));

    let mut timeout_config = client.timeout_config().clone();
    timeout_config.connection_timeout_secs = 3;
    timeout_config.property_timeout_secs = 2;
    timeout_config.message_timeout_secs = 5;
    client.set_timeout_config(timeout_config);

    if let Err(e) = client.connect().await {
        tracing::debug!(
            "Unable to query INDI serials from {}:{} ({}). Continuing without serial metadata.",
            host,
            port,
            e
        );
        return serials;
    }

    tokio::time::sleep(Duration::from_millis(500)).await;

    for device_name in device_names {
        if let Some(serial) = query_indi_device_serial_from_client(&client, device_name).await {
            serials.insert(device_name.clone(), serial);
        }
    }

    if let Err(e) = client.disconnect().await {
        tracing::debug!(
            "INDI serial query disconnect warning for {}:{}: {}",
            host,
            port,
            e
        );
    }

    serials
}

/// Every device on `servers` as Skotiq lists it, with the serial numbers the
/// devices publish.
async fn indi_server_devices(servers: Vec<skotiq_indi::IndiServer>) -> Vec<DeviceInfo> {
    let mut all_devices = Vec::new();
    for server in servers {
        tracing::debug!(
            "Found INDI server at {}:{} with {} devices",
            server.host,
            server.port,
            server.devices.len()
        );
        let device_names = server
            .devices
            .iter()
            .map(|d| d.name.clone())
            .collect::<Vec<_>>();
        let serials = query_indi_serials_for_server(&server.host, server.port, &device_names).await;
        for device in server.devices {
            let serial_number = serials.get(&device.name).cloned();
            all_devices.push(crate::device_manager::protocol::indi::indi_device_info(
                &server.host,
                server.port,
                device,
                serial_number,
            ));
        }
    }
    all_devices
}

/// Auto-discover INDI servers on localhost
pub(crate) async fn indi_localhost() -> Result<Vec<DeviceInfo>, SkotiqError> {
    let servers = skotiq_indi::discover_localhost()
        .await
        .into_iter()
        .collect();
    Ok(indi_server_devices(servers).await)
}

/// Auto-discover INDI servers on common hostnames (localhost, raspberrypi, stellarmate, etc.)
pub(crate) async fn indi_common_hosts() -> Result<Vec<DeviceInfo>, SkotiqError> {
    Ok(indi_server_devices(skotiq_indi::discover_common_hosts().await).await)
}

/// Auto-discover INDI servers on the local network (scans subnet)
pub(crate) async fn indi_network() -> Result<Vec<DeviceInfo>, SkotiqError> {
    let servers = skotiq_indi::discover_local_network(Duration::from_millis(200)).await;
    Ok(indi_server_devices(servers).await)
}

/// The backends asked for devices of most types.
const EVERY_BACKEND: [DriverType; 5] = [
    DriverType::Ascom,
    DriverType::Alpaca,
    DriverType::Native,
    DriverType::Indi,
    DriverType::Simulator,
];

/// The backends that can supply devices of `device_type`. Only these
/// (type, driver) pairs are probed when the user asks for `device_type`:
/// asking for cameras does not trigger a mount SDK scan.
pub(crate) fn drivers_for_device_type(device_type: DeviceKind) -> Vec<DriverType> {
    match device_type {
        // No native driver serves these.
        DeviceKind::Dome | DeviceKind::Weather | DeviceKind::SafetyMonitor => EVERY_BACKEND
            .into_iter()
            .filter(|driver| *driver != DriverType::Native)
            .collect(),
        // The built-in guider and PHD2 are listed under Native.
        DeviceKind::Guider => vec![DriverType::Native, DriverType::Indi],
        _ => EVERY_BACKEND.to_vec(),
    }
}

/// Probe a single (device_type, driver_type) pair. Returns the discovered
/// devices on success or a backend-specific error string on failure. Each
/// branch only scans the backend identified by `driver_type`, so e.g. asking
/// for (Camera, Ascom) never touches the Alpaca network or the INDI clients.
pub(crate) async fn scan_devices_for_pair(
    device_type: DeviceKind,
    driver_type: DriverType,
) -> Result<Vec<DeviceInfo>, String> {
    match driver_type {
        DriverType::Ascom => scan_ascom_for_type(device_type).await,
        DriverType::Alpaca => scan_alpaca_for_type(device_type).await,
        DriverType::Native => scan_native_for_type(device_type).await,
        DriverType::Indi => scan_indi_for_type(device_type).await,
        DriverType::Simulator => Ok(scan_simulator_for_type(device_type)),
    }
}

/// Whether an ASCOM driver should be omitted from discovery results.
///
/// Both arguments must already be lowercased. Simulators are hidden because the
/// equipment list is meant to show hardware the operator actually owns.
///
/// Hub drivers are deliberately NOT hidden. An earlier `is_diagnostic` rule
/// dropped any ProgID containing `"hub."`, which silently removed ASCOM Device
/// Hub (`ASCOM.DeviceHub.Telescope`) and JustAHub (`ASCOM.JustAHub.Camera`)
/// from every equipment list. Those are not diagnostic tools: Device Hub is the
/// ASCOM Platform's own recommended way to share a single mount/focuser/dome
/// between several applications at once (Skotiq sequencing while PHD2
/// guides, say), and an operator who installed a hub chose it deliberately.
/// That rule was also provably inconsistent — `ASCOM.JustAHub64.*` slipped
/// through only because `"hub64."` does not contain `"hub."`, so the 64-bit
/// build of one product was listed while the 32-bit build of the same product
/// vanished. On the Windows rig `ASCOM.DeviceHub.Telescope` connects and
/// reports state normally, so hiding it merely made a working device
/// unreachable through the UI and the API's own device list.
///
/// Kept free of `#[cfg(windows)]` on purpose: a Windows-only helper is silently
/// skipped by `cargo test` on Linux, which is where this logic is gated in CI.
// Only `scan_ascom_for_type` (Windows-only) calls this outside of tests.
#[cfg_attr(not(windows), allow(dead_code))]
fn ascom_device_is_hidden(prog_id_lower: &str, name_lower: &str) -> bool {
    prog_id_lower.contains("simulator")
        || name_lower.contains("simulator")
        || prog_id_lower.contains("sim.")
        || prog_id_lower.ends_with("sim")
        || prog_id_lower.starts_with("ccdsim")
        || prog_id_lower.starts_with("scopesim")
        || prog_id_lower.starts_with("focussim")
        || prog_id_lower.starts_with("domesim")
        || prog_id_lower.starts_with("filterwheelsim")
        || name_lower == "simulator"
}

#[cfg(windows)]
pub(crate) async fn scan_ascom_for_type(
    device_type: DeviceKind,
) -> Result<Vec<DeviceInfo>, String> {
    use skotiq_ascom::discover_devices as ascom_discover;
    use skotiq_device::ascom::AscomDeviceType;

    // ASCOM has no guider interface; the built-in guider and PHD2 are
    // native devices.
    let Some(ascom_type) = AscomDeviceType::of_kind(device_type.into()) else {
        return Ok(Vec::new());
    };

    let ascom_devs = ascom_discover(ascom_type);
    let mut out = Vec::new();
    for ascom_dev in ascom_devs {
        let prog_id_lower = ascom_dev.prog_id.to_lowercase();
        let name_lower = ascom_dev.name.to_lowercase();

        if ascom_device_is_hidden(&prog_id_lower, &name_lower) {
            tracing::trace!(
                "Filtering out ASCOM device: {} ({})",
                ascom_dev.name,
                ascom_dev.prog_id
            );
            continue;
        }
        out.push(DeviceInfo {
            id: format!("ascom:{}", ascom_dev.prog_id),
            name: ascom_dev.name.clone(),
            device_type,
            driver_type: DriverType::Ascom,
            description: ascom_dev.description,
            driver_version: "ASCOM".to_string(),
            serial_number: None,
            unique_id: None,
            display_name: ascom_dev.name.clone(),
        });
    }
    Ok(out)
}

#[cfg(not(windows))]
async fn scan_ascom_for_type(_device_type: DeviceKind) -> Result<Vec<DeviceInfo>, String> {
    // ASCOM is Windows-only.
    Ok(Vec::new())
}

/// Build a `DeviceInfo` from an Alpaca discovery record (shared by the full
/// sweep so every type maps identically).
fn alpaca_device_info(
    alpaca_dev: &skotiq_alpaca::AlpacaDevice,
    device_type: DeviceKind,
) -> DeviceInfo {
    let unique_id = if alpaca_dev.unique_id.is_empty() {
        None
    } else {
        Some(alpaca_dev.unique_id.clone())
    };
    let display_name = DeviceInfo::generate_display_name(
        &alpaca_dev.device_name,
        None,
        unique_id.as_deref(),
        None,
    );

    DeviceInfo {
        id: alpaca_dev.id(),
        name: alpaca_dev.device_name.clone(),
        device_type,
        driver_type: DriverType::Alpaca,
        description: format!("Alpaca device at {}", alpaca_dev.base_url),
        driver_version: "Alpaca".to_string(),
        serial_number: None,
        unique_id,
        display_name,
    }
}

/// Run the Alpaca UDP broadcast once and map every returned device into the
/// canonical `(DeviceKind, DeviceInfo)` list.
async fn run_alpaca_sweep() -> Vec<(DeviceKind, DeviceInfo)> {
    alpaca_broadcast()
        .await
        .iter()
        .map(|dev| {
            let dt = dev.device_type.kind();
            (dt, alpaca_device_info(dev, dt))
        })
        .collect()
}

#[cfg(not(test))]
async fn alpaca_broadcast() -> Vec<skotiq_alpaca::AlpacaDevice> {
    skotiq_alpaca::discover_all_devices(Duration::from_secs(2)).await
}

/// Tests never broadcast: real devices answer on the LAN this runs on.
#[cfg(test)]
async fn alpaca_broadcast() -> Vec<skotiq_alpaca::AlpacaDevice> {
    Vec::new()
}

async fn scan_alpaca_for_type(device_type: DeviceKind) -> Result<Vec<DeviceInfo>, String> {
    Ok(bus().alpaca_devices(device_type, run_alpaca_sweep).await)
}

/// Who started a discovery, which decides what it may touch.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Asker {
    /// The user: a Scan or Rescan, a profile connect, the identity check of a
    /// device being connected.
    User,
    /// Nobody: a device-change event from the operating system.
    Background,
}

/// What a native discovery `asker` started may touch while `connected` are
/// connected.
///
/// No discovery opens a serial port a connected device holds: a probe writes
/// another protocol's bytes into it. A mount connected through ASCOM, Alpaca
/// or INDI does not say which port it holds, so while one is connected no
/// port is opened. A discovery nobody asked for opens no serial port at all,
/// since whatever answers there gets mount commands, and does not ask the SDK
/// of a vendor with a connected device, since an enumerate while that device
/// exposes can fail the frame.
pub(crate) fn native_scope(
    asker: Asker,
    connected: &[DeviceInfo],
) -> skotiq_native::DiscoveryScope {
    use skotiq_native::SerialPorts;
    let native: Vec<&DeviceInfo> = connected
        .iter()
        .filter(|d| d.driver_type == DriverType::Native)
        .collect();
    let mount_port_unknown = connected.iter().any(|d| {
        d.device_type == DeviceKind::Mount
            && !matches!(d.driver_type, DriverType::Native | DriverType::Simulator)
    });
    let serial = if asker == Asker::Background || mount_port_unknown {
        SerialPorts::None
    } else {
        SerialPorts::AllBut(
            native
                .iter()
                .filter_map(|d| skotiq_native::serial_port_of_id(&d.id))
                .collect(),
        )
    };
    let mut vendors_left_alone = Vec::new();
    if asker == Asker::Background {
        for device in &native {
            if let Some((family, _)) = skotiq_native::catalog::family_of_id(&device.id) {
                let vendor = (family.vendor)();
                if !vendors_left_alone.contains(&vendor) {
                    vendors_left_alone.push(vendor);
                }
            }
        }
    }
    // The identity scans send no mount command, so a mount of unknown port
    // does not stop them; they still skip what connected devices hold.
    let identity_serial = if asker == Asker::Background {
        SerialPorts::None
    } else {
        SerialPorts::AllBut(
            native
                .iter()
                .filter_map(|d| skotiq_native::serial_port_of_id(&d.id))
                .collect(),
        )
    };
    skotiq_native::DiscoveryScope {
        serial,
        identity_serial,
        vendors_left_alone,
    }
}

async fn scan_native_for_type(device_type: DeviceKind) -> Result<Vec<DeviceInfo>, String> {
    let connected = get_device_manager().get_connected_device_infos().await;
    scan_native_for_type_with(device_type, &native_scope(Asker::User, &connected)).await
}

#[cfg(not(test))]
async fn enumerate_native(
    scope: DiscoveryScope,
) -> Result<Vec<NativeDeviceInfo>, skotiq_device::DriverError> {
    skotiq_native::discover_native_devices(&scope).await
}

/// Tests never enumerate: a vendor SDK or serial port on the machine that
/// runs them is real hardware. Each scope asked for is recorded instead.
#[cfg(test)]
async fn enumerate_native(
    scope: DiscoveryScope,
) -> Result<Vec<NativeDeviceInfo>, skotiq_device::DriverError> {
    tests::NATIVE_SCOPES_ASKED.with(|asked| asked.borrow_mut().push(scope));
    Ok(Vec::new())
}

/// What is on the bus within `scope` now, not what an enumeration a few
/// seconds ago found.
pub(crate) async fn enumerate_native_now(
    scope: &DiscoveryScope,
) -> Result<Vec<NativeDeviceInfo>, skotiq_device::DriverError> {
    bus()
        .native_devices(scope, Duration::ZERO, enumerate_native)
        .await
}

/// The native devices of `device_type` found within `scope`.
async fn scan_native_for_type_with(
    device_type: DeviceKind,
    scope: &DiscoveryScope,
) -> Result<Vec<DeviceInfo>, String> {
    // Guider is reported under DriverType::Native but it's the built-in
    // software guider + PHD2, not a vendor SDK.
    if device_type == DeviceKind::Guider {
        let mut out = Vec::new();

        // Built-in guider (always available).
        out.push(DeviceInfo {
            id: crate::builtin_guider::control::device_id().to_string(),
            name: "Built-in Multi-Star Guider".to_string(),
            device_type: DeviceKind::Guider,
            driver_type: DriverType::Native,
            description: "Software guider using Skotiq star tracking and mount pulse guide"
                .to_string(),
            driver_version: "Skotiq".to_string(),
            serial_number: None,
            unique_id: Some("builtin_multi_star_guider".to_string()),
            display_name: "Built-in Multi-Star Guider".to_string(),
        });

        let is_running = skotiq_phd2::is_phd2_running();
        let is_installed = skotiq_phd2::is_phd2_installed();
        if is_running || is_installed {
            tracing::debug!(
                "Found PHD2 Guiding (Running: {}, Installed: {})",
                is_running,
                is_installed
            );
            out.push(DeviceInfo {
                id: crate::guider::phd2::DEVICE_ID.to_string(),
                name: "PHD2 Guiding".to_string(),
                device_type: DeviceKind::Guider,
                driver_type: DriverType::Native,
                description: if is_running {
                    "PHD2 Guiding (Running)"
                } else {
                    "PHD2 Guiding (Installed)"
                }
                .to_string(),
                driver_version: "PHD2".to_string(),
                serial_number: None,
                unique_id: None,
                display_name: "PHD2 Guiding".to_string(),
            });
        }

        return Ok(out);
    }

    let found = bus()
        .native_devices(scope, bus().ttl, enumerate_native)
        .await
        .map_err(|e| format!("Native SDK discovery failed: {}", e))?;
    Ok(native_listing(device_type, &found))
}

/// The devices of `device_type` among the native devices `found`, as
/// discovery lists them.
pub(crate) fn native_listing(
    device_type: DeviceKind,
    found: &[NativeDeviceInfo],
) -> Vec<DeviceInfo> {
    found
        .iter()
        .filter(|native_dev| native_dev.device_type == device_type)
        .map(|native_dev| {
            tracing::debug!(
                "Found native device: {} ({})",
                native_dev.display_name,
                native_dev.vendor.as_str()
            );
            DeviceInfo {
                id: native_dev.id.clone(),
                name: native_dev.name.clone(),
                device_type,
                driver_type: DriverType::Native,
                description: format!("{} native driver", native_dev.vendor.as_str()),
                driver_version: native_dev
                    .sdk_version
                    .clone()
                    .unwrap_or_else(|| "Native".to_string()),
                serial_number: native_dev.serial_number.clone(),
                unique_id: None,
                display_name: native_dev.display_name.clone(),
            }
        })
        .collect()
}

async fn scan_indi_for_type(device_type: DeviceKind) -> Result<Vec<DeviceInfo>, String> {
    // INDI discovery here only enumerates devices on already-connected INDI
    // clients owned by the device manager — no network probing happens here.
    // Filtering by device_type keeps this entry's cache scoped to one type.
    let indi_devices = get_device_manager().get_all_indi_devices().await;
    let mut out = Vec::new();
    for dev in indi_devices {
        if dev.device_type == device_type {
            tracing::debug!("Found INDI device: {} ({:?})", dev.name, dev.device_type);
            out.push(dev);
        }
    }
    Ok(out)
}

/// The name discovery gives the simulator with [device_id], so a device
/// reads the same in discovery, the connected list and on a linked client.
pub(crate) fn simulator_display_name(device_id: &str, device_type: DeviceKind) -> Option<String> {
    if device_type == DeviceKind::Camera && crate::simulator::camera::is_sim_guide_camera(device_id)
    {
        return Some(crate::simulator::camera::SIM_GUIDE_CAMERA_NAME.to_string());
    }
    if device_type == DeviceKind::Camera
        && device_id == crate::simulator::camera::SIM_GUIDE_CAMERA_ID
    {
        // The imaging camera, re-enumerated at the guide camera's id.
        return crate::simulator::listed_simulator(device_type).map(|(_, name)| name.to_string());
    }
    let (id, name) = crate::simulator::listed_simulator(device_type)?;
    (id == device_id).then(|| name.to_string())
}

fn scan_simulator_for_type(device_type: DeviceKind) -> Vec<DeviceInfo> {
    let Some((id, name)) = crate::simulator::listed_simulator(device_type) else {
        return Vec::new();
    };

    // The `sim_` prefix is the simulator id convention the native device layer
    // keys off. Only advertise device types backed by simulator singletons;
    // a type listed here without one would connect "successfully" and then fail
    // every op, which is worse than not being discovered.
    let simulator = |id: &str, name: &str, serial: String| DeviceInfo {
        id: id.to_string(),
        name: name.to_string(),
        device_type,
        driver_type: DriverType::Simulator,
        description: "Internal Simulator".to_string(),
        driver_version: "1.0.0".to_string(),
        serial_number: Some(serial),
        unique_id: Some(id.to_string()),
        display_name: name.to_string(),
    };
    // A second camera, so the built-in guider has a guide camera of its own.
    // Each camera's name and serial follow the body, not the id: the bus can
    // re-enumerate them in the other order (see `unplug_sim_camera`).
    if device_type == DeviceKind::Camera {
        use crate::simulator::camera::{
            is_sim_guide_camera, SIM_GUIDE_CAMERA_ID, SIM_GUIDE_CAMERA_NAME,
        };
        return [id, SIM_GUIDE_CAMERA_ID]
            .into_iter()
            .map(|camera_id| {
                if is_sim_guide_camera(camera_id) {
                    simulator(
                        camera_id,
                        SIM_GUIDE_CAMERA_NAME,
                        "SIM-guide-camera".to_string(),
                    )
                } else {
                    simulator(camera_id, name, format!("SIM-{}", device_type.as_str()))
                }
            })
            .collect();
    }
    vec![simulator(id, name, format!("SIM-{}", device_type.as_str()))]
}

/// The devices of `device_type` every driver that can supply it finds,
/// each (type, driver) pair answered from [`Bus`] while its answer is fresh.
/// Asking for cameras never scans for mounts, and one backend's error never
/// hides what another found.
pub(crate) async fn discover_devices(
    device_type: DeviceKind,
) -> Result<Vec<DeviceInfo>, SkotiqError> {
    tracing::debug!("Discovering {} devices", device_type.as_str());
    let (aggregated, errors) = bus()
        .devices_of(
            device_type,
            &drivers_for_device_type(device_type),
            scan_devices_for_pair,
        )
        .await;

    tracing::info!(
        "Discovery complete for {}: {} devices, {} backend errors",
        device_type.as_str(),
        aggregated.len(),
        errors.len()
    );

    // If every driver failed there is nothing to return, so surface a
    // structured error rather than an empty list a caller would read as
    // "no devices present".
    if aggregated.is_empty() && !errors.is_empty() {
        let combined = errors
            .iter()
            .map(|(d, e)| format!("{:?}: {}", d, e))
            .collect::<Vec<_>>()
            .join("; ");
        return Err(SkotiqError::connection_failed(
            device_type.as_str(),
            format!("All discovery backends failed: {}", combined),
        ));
    }

    Ok(aggregated)
}

#[cfg(test)]
pub(crate) mod tests {
    //! Discovery tests never reach a backend: the Alpaca broadcast and the
    //! native enumeration are stubbed under `cfg(test)`, and [`Bus`] is
    //! tested with its own instances and counting scanners.

    use super::*;
    use skotiq_device::Vendor;
    use skotiq_native::SerialPorts;
    use std::sync::atomic::{AtomicU64, Ordering};

    thread_local! {
        /// The native scopes this thread's discoveries asked for.
        pub(crate) static NATIVE_SCOPES_ASKED: std::cell::RefCell<Vec<skotiq_native::DiscoveryScope>> =
            const { std::cell::RefCell::new(Vec::new()) };
    }

    fn connected(id: &str, device_type: DeviceKind, driver_type: DriverType) -> DeviceInfo {
        make_device(id, id, device_type, driver_type)
    }

    /// A discovery nobody asked for, while the ZWO camera exposes: no serial
    /// port, no ZWO SDK. Other vendors are still asked.
    #[test]
    fn a_background_discovery_leaves_a_connected_vendor_and_every_serial_port_alone() {
        let scope = native_scope(
            Asker::Background,
            &[
                connected("native:zwo:1", DeviceKind::Camera, DriverType::Native),
                connected(
                    "native:zwo_efw:0",
                    DeviceKind::FilterWheel,
                    DriverType::Native,
                ),
            ],
        );
        assert_eq!(scope.serial, SerialPorts::None);
        assert_eq!(scope.vendors_left_alone, vec![Vendor::Zwo]);

        let idle = native_scope(Asker::Background, &[]);
        assert_eq!(idle.serial, SerialPorts::None);
        assert!(idle.vendors_left_alone.is_empty());
    }

    #[test]
    fn a_user_scan_opens_every_serial_port_but_a_connected_mounts() {
        let scope = native_scope(
            Asker::User,
            &[
                connected(
                    "native:ioptron:COM5:115200",
                    DeviceKind::Mount,
                    DriverType::Native,
                ),
                connected("native:zwo:1", DeviceKind::Camera, DriverType::Native),
            ],
        );
        assert_eq!(scope.serial, SerialPorts::AllBut(vec!["COM5".to_string()]));
        assert!(scope.vendors_left_alone.is_empty());
    }

    /// An ASCOM mount does not say which port it holds.
    #[test]
    fn a_user_scan_opens_no_serial_port_while_a_mount_of_unknown_port_is_connected() {
        let scope = native_scope(
            Asker::User,
            &[connected(
                "ascom:ASCOM.PegasusAstroNYX101.Telescope",
                DeviceKind::Mount,
                DriverType::Ascom,
            )],
        );
        assert_eq!(scope.serial, SerialPorts::None);
    }

    /// The identity scans write no mount command, so they still run while a
    /// mount of unknown port is connected, leaving connected devices' ports
    /// alone; a discovery nobody asked for runs none.
    #[test]
    fn the_identity_scans_run_while_a_mount_of_unknown_port_is_connected() {
        let connected_devices = [
            connected("indi:Pegasus NYX-101", DeviceKind::Mount, DriverType::Indi),
            connected(
                "native:gemini_panel:_dev_ttyUSB2:9600",
                DeviceKind::CoverCalibrator,
                DriverType::Native,
            ),
        ];
        let scope = native_scope(Asker::User, &connected_devices);
        assert_eq!(scope.serial, SerialPorts::None);
        assert_eq!(
            scope.identity_serial,
            SerialPorts::AllBut(vec!["_dev_ttyUSB2".to_string()])
        );
        let background = native_scope(Asker::Background, &connected_devices);
        assert_eq!(background.identity_serial, SerialPorts::None);
    }

    /// Convenience wrapper matching how `scan_ascom_for_type` calls the filter:
    /// it lowercases the ProgID and display name before testing them.
    fn hidden(prog_id: &str, name: &str) -> bool {
        ascom_device_is_hidden(&prog_id.to_lowercase(), &name.to_lowercase())
    }

    #[test]
    fn ascom_hub_drivers_are_discoverable() {
        // An `is_diagnostic` rule matching `contains("hub.")` hides ASCOM
        // Device Hub and 32-bit JustAHub from every equipment list while
        // letting `JustAHub64` through, because "hub64." does not contain
        // "hub.". All four connect on the Windows rig, so none of them may be
        // filtered.
        for (prog_id, name) in [
            ("ASCOM.DeviceHub.Telescope", "Device Hub Telescope"),
            ("ASCOM.DeviceHub.Focuser", "Device Hub Focuser"),
            ("ASCOM.DeviceHub.Dome", "Device Hub Dome"),
            (
                "ASCOM.JustAHub.Camera",
                "JustAHub Camera (for 32bit drivers)",
            ),
            (
                "ASCOM.JustAHub64.Camera",
                "JustAHub Camera (for 64bit drivers)",
            ),
            ("ASCOM.JustAHub.FilterWheel", "JustAHub Filter Wheel"),
            ("Pipe.Telescope", "Pipe hub"),
            ("POTH.Telescope", "POTH hub"),
        ] {
            assert!(
                !hidden(prog_id, name),
                "{prog_id} is a user-selectable hub and must stay discoverable"
            );
        }
    }

    #[test]
    fn ascom_simulators_stay_hidden() {
        // The simulator filter is deliberate product behaviour and must not
        // regress while un-hiding hubs.
        for (prog_id, name) in [
            ("ASCOM.Simulator.Camera", "Camera V3 simulator"),
            ("ASCOM.OmniSim.Camera", "ASCOM OmniSim Camera"),
            ("CCDSimulator.Camera", "Simulator"),
            ("ScopeSim.Telescope", "Simulator"),
            ("FocusSim.Focuser", "Simulator"),
            ("DomeSim.Dome", "Simulator"),
            ("FilterWheelSim.FilterWheel", "Simulator"),
            ("ASCOM.Simulator.Focuser", "ASCOM Simulator Focuser Driver"),
        ] {
            assert!(hidden(prog_id, name), "{prog_id} should be hidden");
        }
    }

    #[test]
    fn ascom_real_vendor_drivers_are_discoverable() {
        // Guards the simulator substrings against catching real hardware.
        for (prog_id, name) in [
            ("ASCOM.ASICamera2.Camera", "ASI Camera (1)"),
            ("ASCOM.PegasusAstroNYX101.Telescope", "PegasusAstro NYX101"),
            ("ASCOM.EAF.Focuser", "ZWO Focuser (1)"),
            ("ASCOM.EFW2.FilterWheel", "ZWO FilterWheel (1)"),
            ("ASCOM.ASICAA.Rotator", "ZWO CAA"),
            (
                "ASCOM.OCH.ObservingConditions",
                "ASCOM Observing Conditions Hub (OCH)",
            ),
        ] {
            assert!(
                !hidden(prog_id, name),
                "{prog_id} is real hardware and must stay discoverable"
            );
        }
    }

    fn make_device(id: &str, name: &str, dt: DeviceKind, drv: DriverType) -> DeviceInfo {
        DeviceInfo {
            id: id.to_string(),
            name: name.to_string(),
            device_type: dt,
            driver_type: drv,
            description: "test fixture".to_string(),
            driver_version: "test".to_string(),
            serial_number: None,
            unique_id: None,
            display_name: name.to_string(),
        }
    }

    /// drivers_for_device_type must never return a driver list that requests
    /// scanning *other* device-type-specific backends. Concretely: asking for
    /// cameras yields {Ascom, Alpaca, Native, Indi, Simulator} — and crucially
    /// the list does not branch into "scan all mount drivers too". This is the
    /// invariant that prevents the original bug (one type triggers a full
    /// ASCOM+Alpaca+Native+INDI scan across every type).
    #[test]
    fn cameras_dont_trigger_mount_driver_scan() {
        let camera_drivers = drivers_for_device_type(DeviceKind::Camera);
        let mount_drivers = drivers_for_device_type(DeviceKind::Mount);
        let guider_drivers = drivers_for_device_type(DeviceKind::Guider);

        // Cameras: ASCOM + Alpaca + Native + INDI + Simulator. No more, no less.
        assert!(camera_drivers.contains(&DriverType::Ascom));
        assert!(camera_drivers.contains(&DriverType::Alpaca));
        assert!(camera_drivers.contains(&DriverType::Native));
        assert!(camera_drivers.contains(&DriverType::Indi));
        assert!(camera_drivers.contains(&DriverType::Simulator));

        // Cameras must NOT include any pseudo-driver only meaningful to
        // guiders or any other type. Drive list is purely about which
        // backends to probe for the requested type.
        assert_eq!(camera_drivers.len(), 5);

        // Hardware-like simulator singletons are discoverable for the device
        // types the simulator implements.
        assert!(mount_drivers.contains(&DriverType::Simulator));
        assert!(drivers_for_device_type(DeviceKind::Focuser).contains(&DriverType::Simulator));
        assert!(drivers_for_device_type(DeviceKind::FilterWheel).contains(&DriverType::Simulator));
        assert!(drivers_for_device_type(DeviceKind::Rotator).contains(&DriverType::Simulator));

        assert!(drivers_for_device_type(DeviceKind::Dome).contains(&DriverType::Simulator));
        assert!(drivers_for_device_type(DeviceKind::SafetyMonitor).contains(&DriverType::Simulator));
        assert!(drivers_for_device_type(DeviceKind::Weather).contains(&DriverType::Simulator));

        // Guider has its own focused driver set (Native covers the built-in
        // guider + PHD2; INDI covers INDI guiders). It must not request
        // ASCOM/Alpaca scans.
        assert!(!guider_drivers.contains(&DriverType::Ascom));
        assert!(!guider_drivers.contains(&DriverType::Alpaca));
    }

    #[test]
    fn every_type_asks_every_backend_but_the_three_exceptions() {
        use DriverType::*;
        for kind in DeviceKind::ALL {
            let expected = match kind {
                DeviceKind::Dome | DeviceKind::Weather | DeviceKind::SafetyMonitor => {
                    vec![Ascom, Alpaca, Indi, Simulator]
                }
                DeviceKind::Guider => vec![Native, Indi],
                _ => vec![Ascom, Alpaca, Native, Indi, Simulator],
            };
            assert_eq!(drivers_for_device_type(kind), expected, "{kind:?}");
        }
    }

    #[test]
    fn simulator_discovery_offers_an_imaging_and_a_guide_camera() {
        let cameras = scan_simulator_for_type(DeviceKind::Camera);
        let ids: Vec<&str> = cameras.iter().map(|c| c.id.as_str()).collect();
        assert_eq!(ids, vec!["sim_camera_1", "sim_camera_2"]);
        assert_eq!(cameras[1].name, "Simulated Guide Camera");
    }

    #[test]
    fn simulator_discovery_only_advertises_implemented_singletons() {
        let filter_wheels = scan_simulator_for_type(DeviceKind::FilterWheel);
        assert_eq!(filter_wheels.len(), 1);
        assert_eq!(filter_wheels[0].id, "sim_filterwheel_1");
        assert_eq!(filter_wheels[0].driver_type, DriverType::Simulator);

        let rotators = scan_simulator_for_type(DeviceKind::Rotator);
        assert_eq!(rotators.len(), 1);
        assert_eq!(rotators[0].id, "sim_rotator_1");
        assert_eq!(rotators[0].driver_type, DriverType::Simulator);

        let dome = scan_simulator_for_type(DeviceKind::Dome);
        assert_eq!(dome[0].id, "sim_dome_1");

        let weather = scan_simulator_for_type(DeviceKind::Weather);
        assert_eq!(weather[0].id, "sim_weather_1");

        let safety = scan_simulator_for_type(DeviceKind::SafetyMonitor);
        assert_eq!(safety[0].id, "sim_safety_monitor_1");

        // Advertising the device is only half of it: a type whose driver list
        // omits `Simulator` never runs the simulator scan, which is why the app
        // logged "Discovery complete for Switch: 0 devices" while this function
        // was perfectly willing to return one.
        for device_type in [DeviceKind::Switch, DeviceKind::CoverCalibrator] {
            let scanned = scan_simulator_for_type(device_type);
            assert_eq!(scanned.len(), 1, "{:?} has no simulator", device_type);
            assert!(
                drivers_for_device_type(device_type).contains(&DriverType::Simulator),
                "{:?} advertises a simulator that discovery never asks for",
                device_type
            );
        }
    }

    fn native(id: &str, device_type: DeviceKind) -> NativeDeviceInfo {
        NativeDeviceInfo {
            id: id.to_string(),
            name: id.to_string(),
            vendor: Vendor::Zwo,
            device_type,
            serial_number: None,
            sdk_version: None,
            display_name: id.to_string(),
        }
    }

    /// A scanner that counts the scans it runs and answers each pair with
    /// one device named after it, or an error for the drivers in `failing`.
    fn counting_scanner<'a>(
        scans: &'a AtomicU64,
        failing: &'static [DriverType],
    ) -> impl Fn(DeviceKind, DriverType) -> std::future::Ready<Result<Vec<DeviceInfo>, String>> + 'a
    {
        move |device_type, driver| {
            scans.fetch_add(1, Ordering::Relaxed);
            std::future::ready(if failing.contains(&driver) {
                Err(format!("{driver:?} is broken"))
            } else {
                let id = format!("{driver:?}:{device_type:?}");
                Ok(vec![make_device(&id, &id, device_type, driver)])
            })
        }
    }

    fn ids(devices: &[DeviceInfo]) -> Vec<&str> {
        devices.iter().map(|d| d.id.as_str()).collect()
    }

    #[tokio::test]
    async fn a_fresh_answer_is_reused_and_a_stale_one_scanned_again() {
        let drivers = [DriverType::Ascom, DriverType::Alpaca];
        let scans = AtomicU64::new(0);
        let fresh = Bus::new(CACHE_TTL);
        for _ in 0..2 {
            let (found, errors) = fresh
                .devices_of(DeviceKind::Camera, &drivers, counting_scanner(&scans, &[]))
                .await;
            assert_eq!(ids(&found), ["Ascom:Camera", "Alpaca:Camera"]);
            assert!(errors.is_empty());
        }
        assert_eq!(scans.load(Ordering::Relaxed), 2, "one scan per pair");

        let scans = AtomicU64::new(0);
        let stale = Bus::new(Duration::ZERO);
        for _ in 0..2 {
            stale
                .devices_of(DeviceKind::Camera, &drivers, counting_scanner(&scans, &[]))
                .await;
        }
        assert_eq!(scans.load(Ordering::Relaxed), 4);
    }

    /// A broken backend is not asked again within the TTL, and what another
    /// driver found for the same type is still listed.
    #[tokio::test]
    async fn a_failed_scan_is_remembered_and_hides_no_other_drivers_devices() {
        let bus = Bus::new(CACHE_TTL);
        let scans = AtomicU64::new(0);
        let drivers = [DriverType::Ascom, DriverType::Alpaca];
        for _ in 0..2 {
            let (found, errors) = bus
                .devices_of(
                    DeviceKind::Rotator,
                    &drivers,
                    counting_scanner(&scans, &[DriverType::Ascom]),
                )
                .await;
            assert_eq!(ids(&found), ["Alpaca:Rotator"]);
            assert_eq!(errors, [(DriverType::Ascom, "Ascom is broken".to_string())]);
        }
        assert_eq!(scans.load(Ordering::Relaxed), 2);
    }

    #[tokio::test]
    async fn each_type_is_answered_by_its_own_scan() {
        let bus = Bus::new(CACHE_TTL);
        let scans = AtomicU64::new(0);
        let (cameras, _) = bus
            .devices_of(
                DeviceKind::Camera,
                &[DriverType::Native],
                counting_scanner(&scans, &[]),
            )
            .await;
        let (mounts, _) = bus
            .devices_of(
                DeviceKind::Mount,
                &[DriverType::Native],
                counting_scanner(&scans, &[]),
            )
            .await;
        assert_eq!(ids(&cameras), ["Native:Camera"]);
        assert_eq!(ids(&mounts), ["Native:Mount"]);
        assert_eq!(scans.load(Ordering::Relaxed), 2);
    }

    fn sweep_of(devices: &[(&str, DeviceKind)]) -> Vec<(DeviceKind, DeviceInfo)> {
        devices
            .iter()
            .map(|&(id, kind)| (kind, make_device(id, id, kind, DriverType::Alpaca)))
            .collect()
    }

    /// One Alpaca broadcast serves every device type within the TTL, each
    /// type getting only its own devices.
    #[tokio::test]
    async fn one_alpaca_sweep_serves_every_type() {
        let bus = Bus::new(CACHE_TTL);
        let broadcasts = AtomicU64::new(0);
        let sweep = || async {
            broadcasts.fetch_add(1, Ordering::Relaxed);
            sweep_of(&[
                ("alpaca:camera", DeviceKind::Camera),
                ("alpaca:mount", DeviceKind::Mount),
            ])
        };
        let cameras = bus.alpaca_devices(DeviceKind::Camera, sweep).await;
        let mounts = bus.alpaca_devices(DeviceKind::Mount, sweep).await;
        let rotators = bus.alpaca_devices(DeviceKind::Rotator, sweep).await;
        assert_eq!(ids(&cameras), ["alpaca:camera"]);
        assert_eq!(ids(&mounts), ["alpaca:mount"]);
        assert!(rotators.is_empty());
        assert_eq!(broadcasts.load(Ordering::Relaxed), 1);
    }

    #[tokio::test]
    async fn a_stale_alpaca_sweep_broadcasts_again() {
        let bus = Bus::new(Duration::ZERO);
        bus.alpaca_devices(DeviceKind::Camera, || async {
            sweep_of(&[("alpaca:gone", DeviceKind::Camera)])
        })
        .await;
        let cameras = bus
            .alpaca_devices(DeviceKind::Camera, || async {
                sweep_of(&[("alpaca:new", DeviceKind::Camera)])
            })
            .await;
        assert_eq!(ids(&cameras), ["alpaca:new"]);
    }

    fn counting_enumeration<'a>(
        enumerations: &'a AtomicU64,
    ) -> impl FnOnce(
        DiscoveryScope,
    )
        -> std::future::Ready<Result<Vec<NativeDeviceInfo>, skotiq_device::DriverError>>
           + 'a {
        move |_| {
            let n = enumerations.fetch_add(1, Ordering::Relaxed);
            std::future::ready(Ok(vec![native(
                &format!("native:zwo:{n}"),
                DeviceKind::Camera,
            )]))
        }
    }

    /// An enumeration serves every type of one scope within the TTL; another
    /// scope, or a caller that wants the bus as it is now, enumerates again.
    #[tokio::test]
    async fn a_native_enumeration_is_reused_only_for_its_scope_and_age() {
        let bus = Bus::new(CACHE_TTL);
        let enumerations = AtomicU64::new(0);
        let user = DiscoveryScope::default();
        let background = native_scope(Asker::Background, &[]);
        for _ in 0..2 {
            bus.native_devices(&user, CACHE_TTL, counting_enumeration(&enumerations))
                .await
                .unwrap();
        }
        assert_eq!(enumerations.load(Ordering::Relaxed), 1);
        bus.native_devices(&background, CACHE_TTL, counting_enumeration(&enumerations))
            .await
            .unwrap();
        assert_eq!(enumerations.load(Ordering::Relaxed), 2);
        let now = bus
            .native_devices(
                &background,
                Duration::ZERO,
                counting_enumeration(&enumerations),
            )
            .await
            .unwrap();
        assert_eq!(enumerations.load(Ordering::Relaxed), 3);
        assert_eq!(
            native_listing(DeviceKind::Camera, &now)[0].id,
            "native:zwo:2"
        );
        assert!(native_listing(DeviceKind::Mount, &now).is_empty());
    }

    /// Rescan forgets every answer: an Alpaca server started or a camera
    /// plugged in just before Rescan is found by it, not after the TTL.
    #[tokio::test]
    async fn forgetting_discovery_forgets_every_answer() {
        let bus = Bus::new(CACHE_TTL);
        let scans = AtomicU64::new(0);
        let broadcasts = AtomicU64::new(0);
        let enumerations = AtomicU64::new(0);
        let sweep = || async {
            broadcasts.fetch_add(1, Ordering::Relaxed);
            Vec::new()
        };
        let scope = DiscoveryScope::default();
        for _ in 0..2 {
            bus.devices_of(
                DeviceKind::Camera,
                &[DriverType::Ascom],
                counting_scanner(&scans, &[]),
            )
            .await;
            bus.alpaca_devices(DeviceKind::Camera, sweep).await;
            bus.native_devices(&scope, CACHE_TTL, counting_enumeration(&enumerations))
                .await
                .unwrap();
            bus.forget().await;
        }
        assert_eq!(scans.load(Ordering::Relaxed), 2);
        assert_eq!(broadcasts.load(Ordering::Relaxed), 2);
        assert_eq!(enumerations.load(Ordering::Relaxed), 2);
    }
}
