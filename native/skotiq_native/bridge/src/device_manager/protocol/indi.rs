//! INDI: the shared server connections, device discovery, the connect path
//! and the health check of a device that has no handle.

use crate::device::{DeviceInfo, DeviceKind, DriverType};
use crate::device_manager::handle::DeviceHandle;
use crate::device_manager::DeviceManager;
use std::sync::Arc;
use std::time::Duration;
use tokio::sync::RwLock;

/// Whether Skotiq drives INDI devices of `kind`. It guides through the
/// built-in guider or PHD2, so a device that is only a guide port (an ST4
/// box) is not offered.
fn drives(kind: DeviceKind) -> bool {
    kind != DeviceKind::Guider
}

/// How every INDI discovery path lists a device: id, names and the kind the
/// INDI crate's classifier gave it; `None` for a kind Skotiq does not drive.
pub(crate) fn indi_device_info(
    host: &str,
    port: u16,
    device: skotiq_indi::IndiDeviceInfo,
    serial_number: Option<String>,
) -> Option<DeviceInfo> {
    if !drives(device.kind) {
        tracing::debug!(
            "Not listing INDI device '{}' on {}:{}: Skotiq does not drive an INDI {:?}",
            device.name,
            host,
            port,
            device.kind
        );
        return None;
    }
    Some(DeviceInfo {
        id: format!("indi:{}:{}:{}", host, port, device.name),
        name: device.name.clone(),
        device_type: device.kind,
        driver_type: DriverType::Indi,
        description: format!("INDI device on {}:{}", host, port),
        driver_version: "INDI".to_string(),
        unique_id: serial_number.clone(),
        serial_number,
        display_name: device.name,
    })
}

/// The handle for an INDI device of a kind Skotiq [`drives`].
fn handle(
    info: &DeviceInfo,
    client: Arc<RwLock<skotiq_indi::IndiClient>>,
    device_name: &str,
) -> Option<DeviceHandle> {
    use crate::device_manager::rig::camera::driver::DriverCamera;
    use crate::device_manager::rig::filter_wheel::DriverFilterWheel;
    use crate::device_manager::rig::focuser::DriverFocuser;
    use crate::device_manager::rig::mount::driver::DriverMount;
    use skotiq_indi::{
        IndiCoverCalibrator, IndiDome, IndiRotator, IndiSafetyMonitor, IndiSwitchDevice,
        IndiWeather,
    };
    Some(match info.device_type {
        DeviceKind::Camera => {
            DeviceHandle::Camera(Arc::new(DriverCamera::indi(&info.id, client, device_name)))
        }
        DeviceKind::Mount => {
            DeviceHandle::Mount(Arc::new(DriverMount::indi(&info.id, client, device_name)))
        }
        DeviceKind::Focuser => {
            DeviceHandle::Focuser(Arc::new(DriverFocuser::indi(&info.id, client, device_name)))
        }
        DeviceKind::FilterWheel => DeviceHandle::FilterWheel(Arc::new(DriverFilterWheel::indi(
            &info.id,
            client,
            device_name,
        ))),
        DeviceKind::Dome => DeviceHandle::Dome(Arc::new(IndiDome::new(client, device_name))),
        DeviceKind::Rotator => {
            DeviceHandle::Rotator(Arc::new(IndiRotator::new(client, device_name)))
        }
        DeviceKind::Switch => {
            DeviceHandle::Switch(Arc::new(IndiSwitchDevice::new(client, device_name)))
        }
        DeviceKind::Weather => {
            DeviceHandle::Weather(Arc::new(IndiWeather::new(client, device_name)))
        }
        DeviceKind::SafetyMonitor => {
            DeviceHandle::SafetyMonitor(Arc::new(IndiSafetyMonitor::new(client, device_name)))
        }
        DeviceKind::CoverCalibrator => {
            DeviceHandle::CoverCalibrator(Arc::new(IndiCoverCalibrator::new(client, device_name)))
        }
        DeviceKind::Guider => return None,
    })
}

impl DeviceManager {
    pub(crate) fn parse_indi_device_id(device_id: &str) -> Result<(String, u16, String), String> {
        let parsed = crate::device_id::ParsedDeviceId::parse(device_id)
            .map_err(|e| format!("Invalid INDI device ID format: {}", e))?;
        match parsed.connection_info {
            crate::device_id::ConnectionInfo::Indi {
                host,
                port,
                device_name,
            } => Ok((host, port, device_name)),
            _ => Err(format!("Invalid INDI device ID format: {}", device_id)),
        }
    }

    pub(crate) async fn connect_indi(&self, info: &DeviceInfo) -> Result<(), String> {
        // Parse INDI device ID: indi:host:port:device_name
        let (host, port, device_name) = Self::parse_indi_device_id(&info.id)?;
        let server_key = format!("{host}:{port}");
        let client = self
            .indi_server(&host, port)
            .await
            .map_err(|e| e.to_string())?;

        // Use the client to connect the device
        let mut locked_client = client.write().await;

        // Enable BLOB for cameras
        if info.device_type == DeviceKind::Camera {
            if let Err(e) = locked_client.enable_blob(&device_name).await {
                tracing::warn!("Failed to enable BLOB for {}: {}", device_name, e);
            }
        }

        locked_client
            .connect_and_confirm(&device_name)
            .await
            .map_err(|e| e.to_string())?;

        drop(locked_client);
        if let Some(handle) = handle(info, client, &device_name) {
            self.handles.insert(&info.id, handle);
        }

        tracing::info!(
            "Connected to INDI device: {} at {}",
            device_name,
            server_key
        );
        Ok(())
    }

    /// The shared connection to the INDI server at `host:port`, opened on
    /// first use and again when it was lost. Every device on one server goes
    /// through one connection.
    pub(crate) async fn indi_server(
        &self,
        host: &str,
        port: u16,
    ) -> Result<Arc<RwLock<skotiq_indi::IndiClient>>, skotiq_indi::IndiError> {
        let server_key = format!("{host}:{port}");
        let mut clients = self.indi_clients.write().await;
        if let Some(client) = clients.get(&server_key) {
            // A client whose server went away tries to get it back a few
            // times and then stops. It is connected again here, in place,
            // so the devices that still hold it are reached again too.
            let mut pooled = client.write().await;
            if !pooled.is_connected().await {
                pooled.disconnect().await?;
                pooled.connect().await?;
            }
            drop(pooled);
            return Ok(client.clone());
        }
        let mut client = skotiq_indi::IndiClient::new(host, Some(port));
        client.connect().await?;
        let client = Arc::new(RwLock::new(client));
        clients.insert(server_key, client.clone());
        Ok(client)
    }

    /// Every device the INDI server at `host:port` lists.
    pub async fn discover_indi_devices(
        &self,
        host: &str,
        port: u16,
    ) -> Result<Vec<DeviceInfo>, String> {
        let client = self
            .indi_server(host, port)
            .await
            .map_err(|e| e.to_string())?;
        skotiq_indi::wait_for_definitions(&client, Duration::from_secs(5)).await;
        let devices = skotiq_indi::list_devices(&*client.read().await).await;
        Ok(devices
            .into_iter()
            .filter_map(|device| indi_device_info(host, port, device, None))
            .collect())
    }

    /// Every device on the INDI servers already connected, without waiting
    /// for more definitions.
    pub async fn get_all_indi_devices(&self) -> Vec<DeviceInfo> {
        let clients: Vec<_> = self.indi_clients.read().await.values().cloned().collect();
        let mut all_devices = Vec::new();
        for client in clients {
            let client = client.read().await;
            let devices = skotiq_indi::list_devices(&client).await;
            all_devices.extend(
                devices.into_iter().filter_map(|device| {
                    indi_device_info(client.host(), client.port(), device, None)
                }),
            );
        }
        all_devices
    }

    /// The shared server connection an INDI device id names, and the device's
    /// name on that server.
    async fn indi_device(
        &self,
        device_id: &str,
    ) -> Result<(Arc<RwLock<skotiq_indi::IndiClient>>, String), String> {
        let (host, port, device_name) = Self::parse_indi_device_id(device_id)?;
        let server_key = format!("{}:{}", host, port);
        let client = self
            .indi_clients
            .read()
            .await
            .get(&server_key)
            .cloned()
            .ok_or_else(|| format!("INDI client for {} not found", server_key))?;
        Ok((client, device_name))
    }

    pub(crate) async fn perform_indi_health_check(&self, device_id: &str) -> Result<bool, String> {
        let (client, device_name) = self.indi_device(device_id).await?;
        let healthy = client
            .write()
            .await
            .check_device(&device_name)
            .await
            .map_err(|e| e.to_string())?;
        Ok(healthy)
    }

    /// Disconnects an INDI device and
    /// waits for the driver to confirm it.
    pub(crate) async fn release_indi_device(&self, device_id: &str) -> Result<(), String> {
        let (client, device_name) = self.indi_device(device_id).await?;
        let released = client
            .write()
            .await
            .disconnect_and_confirm(&device_name)
            .await;
        released.map_err(|e| format!("Failed to disconnect INDI device {}: {}", device_name, e))
    }
}
