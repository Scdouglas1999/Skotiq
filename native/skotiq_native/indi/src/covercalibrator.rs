//! INDI Cover Calibrator wrapper
//!
//! Provides high-level flat panel / dust cover control via INDI protocol.
//! Supports various INDI flat panel implementations including:
//! - Dust cap control (CAP_PARK, DUST_CAP, DUSTCAP_CONTROL)
//! - Flat light control (FLAT_LIGHT_CONTROL)
//! - Flat cover state readback (FLAT_COVER_STATE)
//! - Brightness control (FLAT_LIGHT_INTENSITY, LIGHTBOX_BRIGHTNESS)
//!
//! # `unwrap_or(false)` policy
//!
//! `IndiClient::get_switch` returns `Result<Option<bool>, IndiError>`; an
//! `Err`/`None` means the INDI background reader has not yet streamed the
//! property/element pair, the driver does not implement that alternative
//! (e.g. `DUSTCAP_CONTROL` on a panel that only supports `CAP_PARK`), or the
//! pair has not been defined by the device. The probe loop tries every known
//! INDI cover/calibrator vocabulary in turn and falls back to
//! `CoverStatus::Unknown` / `CalibratorStatus::Unknown` when nothing
//! resolves — `unwrap_or(false)` here is the semantically-correct
//! "skip-this-alternative" signal, matching the precedent in
//! `bridge/src/dispatch/indi.rs:148`.

use crate::client::IndiClient;
use crate::error::{IndiError, IndiResult};
use crate::protocol::names::*;
use skotiq_device::ascom::{CalibratorStatus, CoverStatus};
use std::sync::Arc;
use tokio::sync::RwLock;

pub struct IndiCoverCalibrator {
    client: Arc<RwLock<IndiClient>>,
    device_name: String,
}

impl IndiCoverCalibrator {
    pub fn new(client: Arc<RwLock<IndiClient>>, device_name: &str) -> Self {
        Self {
            client,
            device_name: device_name.to_string(),
        }
    }

    pub async fn open_cover(&self) -> IndiResult<()> {
        self.move_cover(|row| row.open).await
    }

    pub async fn close_cover(&self) -> IndiResult<()> {
        self.move_cover(|row| row.closed).await
    }

    /// Turns on, in the first written cover row the driver defines, the
    /// first of `elements(row)` the driver advertises.
    async fn move_cover(
        &self,
        elements: impl Fn(&CoverRow) -> &'static [&'static str],
    ) -> IndiResult<()> {
        let mut client = self.client.write().await;
        for row in COVER_ROWS.iter().filter(|row| row.written) {
            let Some(property) = client.get_property(&self.device_name, row.property).await else {
                continue;
            };
            let advertised = elements(row)
                .iter()
                .find(|element| property.elements.iter().any(|name| name == *element));
            if let Some(element) = advertised {
                return client
                    .set_switch(&self.device_name, row.property, element, true)
                    .await;
            }
        }
        Err(IndiError::Unavailable(
            "No compatible cover control property found".to_string(),
        ))
    }

    /// Halt cover movement (abort)
    pub async fn halt_cover(&self) -> IndiResult<()> {
        let mut client = self.client.write().await;

        // Try standard abort property
        if set_switch_when_defined(&mut client, &self.device_name, CAP_ABORT, ABORT).await? {
            return Ok(());
        }

        // Some devices use generic abort
        if set_switch_when_defined(&mut client, &self.device_name, ABORT, ABORT).await? {
            return Ok(());
        }

        if set_switch_when_defined(&mut client, &self.device_name, DUST_CAP, ABORT).await? {
            return Ok(());
        }

        Err(IndiError::Unavailable(
            "No compatible cover abort property found".to_string(),
        ))
    }

    pub async fn get_cover_state(&self) -> CoverStatus {
        let client = self.client.read().await;
        let mut has_cover = false;
        for row in COVER_ROWS {
            if !client.has_property(&self.device_name, row.property).await {
                continue;
            }
            has_cover = true;
            if let Some(status) = row.read(&client, &self.device_name).await {
                return status;
            }
        }
        if has_cover {
            CoverStatus::Unknown
        } else {
            CoverStatus::NotPresent
        }
    }

    /// Turn on the calibrator light at specified brightness
    pub async fn calibrator_on(&self, brightness: i32) -> IndiResult<()> {
        let mut client = self.client.write().await;

        // Set brightness first if supported
        if brightness > 0 {
            // Try FLAT_LIGHT_INTENSITY
            let _ = set_number_when_defined(
                &mut client,
                &self.device_name,
                FLAT_LIGHT_INTENSITY,
                FLAT_LIGHT_INTENSITY_VALUE,
                f64::from(brightness),
            )
            .await?;

            // Try LIGHTBOX_BRIGHTNESS alternative
            let _ = set_number_when_defined(
                &mut client,
                &self.device_name,
                LIGHTBOX_BRIGHTNESS,
                BRIGHTNESS,
                f64::from(brightness),
            )
            .await?;
        }

        // Turn on the light
        // Try FLAT_LIGHT_CONTROL first
        if set_switch_when_defined(
            &mut client,
            &self.device_name,
            FLAT_LIGHT_CONTROL,
            FLAT_LIGHT_ON,
        )
        .await?
        {
            return Ok(());
        }

        // Try LIGHTBOX_BRIGHTNESS (setting to non-zero turns it on)
        if set_number_when_defined(
            &mut client,
            &self.device_name,
            LIGHTBOX_BRIGHTNESS,
            BRIGHTNESS,
            f64::from(brightness.max(1)),
        )
        .await?
        {
            return Ok(());
        }

        Err(IndiError::Unavailable(
            "No compatible calibrator control property found".to_string(),
        ))
    }

    pub async fn calibrator_off(&self) -> IndiResult<()> {
        let mut client = self.client.write().await;

        // Try FLAT_LIGHT_CONTROL first
        if set_switch_when_defined(
            &mut client,
            &self.device_name,
            FLAT_LIGHT_CONTROL,
            FLAT_LIGHT_OFF,
        )
        .await?
        {
            return Ok(());
        }

        // Try setting brightness to 0
        if set_number_when_defined(
            &mut client,
            &self.device_name,
            FLAT_LIGHT_INTENSITY,
            FLAT_LIGHT_INTENSITY_VALUE,
            0.0,
        )
        .await?
        {
            return Ok(());
        }

        // Try LIGHTBOX_BRIGHTNESS alternative
        if set_number_when_defined(
            &mut client,
            &self.device_name,
            LIGHTBOX_BRIGHTNESS,
            BRIGHTNESS,
            0.0,
        )
        .await?
        {
            return Ok(());
        }

        Err(IndiError::Unavailable(
            "No compatible calibrator control property found".to_string(),
        ))
    }

    pub async fn get_calibrator_state(&self) -> CalibratorStatus {
        let client = self.client.read().await;

        let is_on = client
            .get_switch(&self.device_name, FLAT_LIGHT_CONTROL, FLAT_LIGHT_ON)
            .await
            // Why: see the module's `unwrap_or(false)` policy — INDI switch absent → try next vocabulary.
            .unwrap_or(false);
        let is_off = client
            .get_switch(&self.device_name, FLAT_LIGHT_CONTROL, FLAT_LIGHT_OFF)
            .await
            // Why: see the module's `unwrap_or(false)` policy — INDI switch absent → try next vocabulary.
            .unwrap_or(false);

        // Check if property is busy (stabilizing)
        if client
            .is_property_busy(&self.device_name, FLAT_LIGHT_CONTROL)
            .await
        {
            return CalibratorStatus::NotReady;
        }

        if is_on && !is_off {
            return CalibratorStatus::Ready;
        }
        if is_off && !is_on {
            return CalibratorStatus::Off;
        }

        // Check brightness-based control
        if let Some(brightness) = client
            .get_number(
                &self.device_name,
                FLAT_LIGHT_INTENSITY,
                FLAT_LIGHT_INTENSITY_VALUE,
            )
            .await
        {
            if brightness > 0.0 {
                return CalibratorStatus::Ready;
            } else {
                return CalibratorStatus::Off;
            }
        }

        // Check LIGHTBOX_BRIGHTNESS alternative
        if let Some(brightness) = client
            .get_number(&self.device_name, LIGHTBOX_BRIGHTNESS, BRIGHTNESS)
            .await
        {
            if brightness > 0.0 {
                return CalibratorStatus::Ready;
            } else {
                return CalibratorStatus::Off;
            }
        }

        let properties = client.get_properties(&self.device_name).await;
        let has_calibrator = properties.iter().any(|p| {
            p.name == FLAT_LIGHT_CONTROL
                || p.name == FLAT_LIGHT_INTENSITY
                || p.name == LIGHTBOX_BRIGHTNESS
        });

        if has_calibrator {
            CalibratorStatus::Unknown
        } else {
            CalibratorStatus::NotPresent
        }
    }

    /// Get current brightness (0-max)
    pub async fn get_brightness(&self) -> IndiResult<i32> {
        let client = self.client.read().await;

        // Try FLAT_LIGHT_INTENSITY
        if let Some(brightness) = client
            .get_number(
                &self.device_name,
                FLAT_LIGHT_INTENSITY,
                FLAT_LIGHT_INTENSITY_VALUE,
            )
            .await
        {
            // Why: INDI wire f64 -> i32 brightness. Real brightness values are
            // 0..255 typical; f64 -> i32 saturates per Rust 1.45 spec.
            return Ok(brightness as i32);
        }

        // Try LIGHTBOX_BRIGHTNESS alternative
        if let Some(brightness) = client
            .get_number(&self.device_name, LIGHTBOX_BRIGHTNESS, BRIGHTNESS)
            .await
        {
            // Why: INDI wire f64 -> i32 brightness. Real brightness values are
            // 0..255 typical; f64 -> i32 saturates per Rust 1.45 spec.
            return Ok(brightness as i32);
        }

        Err(IndiError::Unavailable(
            "Brightness property not available".to_string(),
        ))
    }

    /// Set brightness (0-max)
    pub async fn set_brightness(&self, brightness: i32) -> IndiResult<()> {
        let mut client = self.client.write().await;

        // Try FLAT_LIGHT_INTENSITY
        if set_number_when_defined(
            &mut client,
            &self.device_name,
            FLAT_LIGHT_INTENSITY,
            FLAT_LIGHT_INTENSITY_VALUE,
            f64::from(brightness),
        )
        .await?
        {
            return Ok(());
        }

        // Try LIGHTBOX_BRIGHTNESS alternative
        if set_number_when_defined(
            &mut client,
            &self.device_name,
            LIGHTBOX_BRIGHTNESS,
            BRIGHTNESS,
            f64::from(brightness),
        )
        .await?
        {
            return Ok(());
        }

        Err(IndiError::Unavailable(
            "Brightness property not available".to_string(),
        ))
    }

    pub async fn get_max_brightness(&self) -> IndiResult<i32> {
        let client = self.client.read().await;

        if let Some(limits) = client
            .get_number_limits(
                &self.device_name,
                FLAT_LIGHT_INTENSITY,
                FLAT_LIGHT_INTENSITY_VALUE,
            )
            .await
        {
            if let Some(max) = limits.max {
                // Why: INDI wire f64 -> i32 max brightness; f64 -> i32 saturates per Rust 1.45.
                return Ok(max.round() as i32);
            }
        }

        if let Some(limits) = client
            .get_number_limits(&self.device_name, LIGHTBOX_BRIGHTNESS, BRIGHTNESS)
            .await
        {
            if let Some(max) = limits.max {
                // Why: INDI wire f64 -> i32 max brightness; f64 -> i32 saturates per Rust 1.45.
                return Ok(max.round() as i32);
            }
        }

        Err(IndiError::Unavailable(
            "Brightness property limits not available".to_string(),
        ))
    }
}

/// One switch vector a driver may report its cover through, with the
/// elements that say closed, open, moving or in error. Open and close write
/// the first open or closed element the driver advertises in a written row.
struct CoverRow {
    property: &'static str,
    closed: &'static [&'static str],
    open: &'static [&'static str],
    moving: &'static [&'static str],
    error: &'static [&'static str],
    /// Closed and open count only when the other is off.
    exclusive: bool,
    written: bool,
}

const DUST_CAP_CLOSED_ELEMENTS: &[&str] = &[
    CAP_PARK,
    PARK,
    CLOSE,
    CLOSED,
    DUST_CAP_CLOSE,
    DUST_CAP_CLOSED,
];
const DUST_CAP_OPEN_ELEMENTS: &[&str] = &[CAP_UNPARK, UNPARK, OPEN, DUST_CAP_OPEN];

/// The cover rows in the order they are tried.
const COVER_ROWS: &[CoverRow] = &[
    CoverRow {
        property: CAP_PARK,
        closed: &[PARK],
        open: &[UNPARK],
        moving: &[],
        error: &[],
        exclusive: true,
        written: true,
    },
    CoverRow {
        property: DUST_CAP,
        closed: DUST_CAP_CLOSED_ELEMENTS,
        open: DUST_CAP_OPEN_ELEMENTS,
        moving: &[],
        error: &[],
        exclusive: false,
        written: true,
    },
    CoverRow {
        property: DUSTCAP_CONTROL,
        closed: DUST_CAP_CLOSED_ELEMENTS,
        open: DUST_CAP_OPEN_ELEMENTS,
        moving: &[],
        error: &[],
        exclusive: false,
        written: true,
    },
    CoverRow {
        property: FLAT_COVER_STATE,
        closed: &[FLAT_COVER_CLOSED, COVER_CLOSED, CLOSED, PARKED],
        open: &[FLAT_COVER_OPEN, COVER_OPEN, OPEN, UNPARKED],
        moving: &[FLAT_COVER_MOVING, COVER_MOVING, MOVING],
        error: &[FLAT_COVER_ERROR, COVER_ERROR, ERROR],
        exclusive: false,
        written: false,
    },
    CoverRow {
        property: LIGHTBOX_CONTROL,
        closed: &[CLOSE],
        open: &[OPEN],
        moving: &[],
        error: &[],
        exclusive: true,
        written: true,
    },
];

impl CoverRow {
    /// What this row says about the cover; `None` when it does not say.
    async fn read(&self, client: &IndiClient, device: &str) -> Option<CoverStatus> {
        if client.is_property_busy(device, self.property).await {
            return Some(CoverStatus::Moving);
        }
        let on = |elements| async move {
            switch_any_on(client, device, self.property, elements)
                .await
                .unwrap_or(false)
        };
        let closed = on(self.closed).await;
        let open = on(self.open).await;
        if closed && !(self.exclusive && open) {
            return Some(CoverStatus::Closed);
        }
        if open && !(self.exclusive && closed) {
            return Some(CoverStatus::Open);
        }
        if on(self.moving).await {
            return Some(CoverStatus::Moving);
        }
        if on(self.error).await {
            return Some(CoverStatus::Error);
        }
        None
    }
}

async fn switch_any_on(
    client: &IndiClient,
    device_name: &str,
    property: &str,
    elements: &[&str],
) -> Option<bool> {
    let mut saw_element = false;
    for element in elements {
        if let Some(is_on) = client.get_switch(device_name, property, element).await {
            saw_element = true;
            if is_on {
                return Some(true);
            }
        }
    }
    saw_element.then_some(false)
}

async fn set_switch_when_defined(
    client: &mut IndiClient,
    device_name: &str,
    property: &str,
    element: &str,
) -> IndiResult<bool> {
    if !client.has_property(device_name, property).await {
        return Ok(false);
    }
    client
        .set_switch(device_name, property, element, true)
        .await
        .map(|_| true)
}

async fn set_number_when_defined(
    client: &mut IndiClient,
    device_name: &str,
    property: &str,
    element: &str,
    value: f64,
) -> IndiResult<bool> {
    if !client.has_property(device_name, property).await {
        return Ok(false);
    }
    client
        .set_number(device_name, property, element, value)
        .await
        .map(|_| true)
}

indi_accessory!(IndiCoverCalibrator);

#[async_trait::async_trait]
impl skotiq_device::CoverCalibratorDriver for IndiCoverCalibrator {
    async fn open_cover(&self) -> Result<(), skotiq_device::DriverError> {
        Ok(IndiCoverCalibrator::open_cover(self).await?)
    }

    async fn close_cover(&self) -> Result<(), skotiq_device::DriverError> {
        Ok(IndiCoverCalibrator::close_cover(self).await?)
    }

    async fn halt_cover(&self) -> Result<(), skotiq_device::DriverError> {
        Ok(IndiCoverCalibrator::halt_cover(self).await?)
    }

    async fn cover_status(
        &self,
    ) -> Result<skotiq_device::ascom::CoverStatus, skotiq_device::DriverError> {
        Ok(self.get_cover_state().await)
    }

    async fn calibrator_on(&self, brightness: i32) -> Result<(), skotiq_device::DriverError> {
        Ok(IndiCoverCalibrator::calibrator_on(self, brightness).await?)
    }

    async fn calibrator_off(&self) -> Result<(), skotiq_device::DriverError> {
        Ok(IndiCoverCalibrator::calibrator_off(self).await?)
    }

    async fn calibrator_status(
        &self,
    ) -> Result<skotiq_device::ascom::CalibratorStatus, skotiq_device::DriverError> {
        Ok(self.get_calibrator_state().await)
    }

    async fn brightness(&self) -> Result<i32, skotiq_device::DriverError> {
        Ok(self.get_brightness().await?)
    }

    async fn max_brightness(&self) -> Result<i32, skotiq_device::DriverError> {
        Ok(self.get_max_brightness().await?)
    }

    /// A brightness that cannot be read is 0, a maximum that cannot be read
    /// is 255, each with a warning.
    async fn status(
        &self,
    ) -> Result<skotiq_device::CoverCalibratorState, skotiq_device::DriverError> {
        let brightness = self.get_brightness().await.unwrap_or_else(|e| {
            tracing::warn!(
                "Failed to read cover calibrator brightness for {}: {}. Using default 0.",
                self.device_name,
                e
            );
            0
        });
        let max_brightness = self.get_max_brightness().await.unwrap_or_else(|e| {
            tracing::warn!(
                "Failed to read cover calibrator max_brightness for {}: {}. Using default 255.",
                self.device_name,
                e
            );
            255
        });
        Ok(skotiq_device::CoverCalibratorState {
            cover: self.get_cover_state().await,
            calibrator: self.get_calibrator_state().await,
            brightness,
            max_brightness,
        })
    }
}
