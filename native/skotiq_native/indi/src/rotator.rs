//! INDI Rotator wrapper
//!
//! Provides high-level rotator control via INDI protocol.

use crate::client::IndiClient;
use crate::error::{IndiError, IndiResult};
use crate::protocol::names::*;
use std::sync::Arc;
use std::time::Duration;
use tokio::sync::RwLock;

pub struct IndiRotator {
    client: Arc<RwLock<IndiClient>>,
    device_name: String,
}

impl IndiRotator {
    pub fn new(client: Arc<RwLock<IndiClient>>, device_name: &str) -> Self {
        Self {
            client,
            device_name: device_name.to_string(),
        }
    }

    pub async fn move_to(&self, angle: f64) -> IndiResult<()> {
        let mut client = self.client.write().await;
        client
            .set_number(&self.device_name, ABS_ROTATOR_ANGLE, ANGLE, angle)
            .await
    }

    pub async fn move_to_with_timeout(
        &self,
        angle: f64,
        timeout: Option<Duration>,
    ) -> IndiResult<()> {
        let timeout_duration = if let Some(t) = timeout {
            t
        } else {
            let client = self.client.read().await;
            Duration::from_secs(client.timeout_config().rotator_move_timeout_secs)
        };

        {
            let mut client = self.client.write().await;
            client
                .set_number(&self.device_name, ABS_ROTATOR_ANGLE, ANGLE, angle)
                .await?;
        }

        let client = self.client.read().await;
        client
            .wait_for_property_not_busy(&self.device_name, ABS_ROTATOR_ANGLE, timeout_duration)
            .await
            .map_err(|e| IndiError::Failed {
                what: format!("Rotator move to angle {:.1} degrees", angle),
                cause: Box::new(e),
            })
    }

    pub async fn get_angle(&self) -> IndiResult<f64> {
        let client = self.client.read().await;
        let property = angle_property(&client, &self.device_name).await;
        client
            .require_number(&self.device_name, property, ANGLE, "Angle not available")
            .await
    }

    pub async fn abort_motion(&self) -> IndiResult<()> {
        let mut client = self.client.write().await;
        client
            .set_switch(&self.device_name, ROTATOR_ABORT_MOTION, ABORT, true)
            .await
    }

    pub async fn is_moving(&self) -> bool {
        let client = self.client.read().await;
        let property = angle_property(&client, &self.device_name).await;
        client.is_property_busy(&self.device_name, property).await
    }

    /// Sync reported sky angle to `angle` without moving (INDI `SYNC_ROTATOR_ANGLE`).
    pub async fn sync(&self, angle: f64) -> IndiResult<()> {
        let mut client = self.client.write().await;
        client
            .set_number(&self.device_name, SYNC_ROTATOR_ANGLE, ANGLE, angle)
            .await
    }

    /// Mechanical / encoder angle when the driver publishes it.
    pub async fn get_mechanical_position(&self) -> IndiResult<f64> {
        let client = self.client.read().await;
        for (property, element) in [
            (ROTATOR_RAW_ANGLE, ANGLE),
            (ROTATOR_POSITION, POSITION),
            (MECHANICAL_POSITION, POSITION),
        ] {
            if let Some(angle) = client
                .get_number(&self.device_name, property, element)
                .await
            {
                return Ok(angle);
            }
        }
        Err(client
            .missing(&self.device_name, "Mechanical position not available")
            .await)
    }

    pub async fn set_reverse(&self, reverse: bool) -> IndiResult<()> {
        let mut client = self.client.write().await;
        if reverse {
            client
                .set_switch(&self.device_name, ROTATOR_REVERSE, INDI_ENABLED, true)
                .await
        } else {
            client
                .set_switch(&self.device_name, ROTATOR_REVERSE, INDI_DISABLED, true)
                .await
        }
    }
}

/// The angle an INDI rotator publishes and its range, from the property
/// `angle_property` picks.
#[derive(Debug, Clone, Default)]
pub struct IndiRotatorReading {
    pub angle: Option<f64>,
    pub limits: Option<crate::NumberLimits>,
}

impl IndiRotator {
    pub async fn reading(&self) -> IndiRotatorReading {
        let client = self.client.read().await;
        let property = angle_property(&client, &self.device_name).await;
        if !client.has_property(&self.device_name, property).await {
            return IndiRotatorReading::default();
        }
        IndiRotatorReading {
            angle: client.get_number(&self.device_name, property, ANGLE).await,
            limits: client
                .get_number_limits(&self.device_name, property, ANGLE)
                .await,
        }
    }
}

/// Which rotator operations the driver offers, each the presence of the
/// standard property that drives it, and the angle range it publishes.
#[derive(Debug, Clone, Default)]
pub struct IndiRotatorAbilities {
    pub can_reverse: bool,
    pub can_move_absolute: bool,
    pub can_halt: bool,
    pub can_sync: bool,
    pub limits: Option<crate::NumberLimits>,
}

impl IndiRotator {
    pub async fn abilities(&self) -> IndiRotatorAbilities {
        let limits = self.reading().await.limits;
        let client = self.client.read().await;
        let has = |property| client.has_property(&self.device_name, property);
        IndiRotatorAbilities {
            can_reverse: has(ROTATOR_REVERSE).await,
            can_move_absolute: has(ABS_ROTATOR_ANGLE).await,
            can_halt: has(ROTATOR_ABORT_MOTION).await,
            can_sync: has(SYNC_ROTATOR_ANGLE).await,
            limits,
        }
    }
}

/// The property the rotator's angle is read from: the standard
/// `ABS_ROTATOR_ANGLE` unless the driver defines only the legacy
/// `ROTATOR_ANGLE`. Moves always write the standard one.
async fn angle_property(client: &IndiClient, device: &str) -> &'static str {
    if !client.has_property(device, ABS_ROTATOR_ANGLE).await
        && client.has_property(device, ROTATOR_ANGLE).await
    {
        ROTATOR_ANGLE
    } else {
        ABS_ROTATOR_ANGLE
    }
}

indi_accessory!(IndiRotator);

#[async_trait::async_trait]
impl skotiq_device::RotatorDriver for IndiRotator {
    async fn move_absolute(&self, position_deg: f64) -> Result<(), skotiq_device::DriverError> {
        Ok(self.move_to(position_deg).await?)
    }

    /// A rotator that has not published its angle answers as not connected.
    async fn position(&self) -> Result<f64, skotiq_device::DriverError> {
        let client = self.client.read().await;
        let property = angle_property(&client, &self.device_name).await;
        client
            .get_number(&self.device_name, property, ANGLE)
            .await
            .ok_or(skotiq_device::DriverError::NotConnected)
    }

    async fn is_moving(&self) -> Result<bool, skotiq_device::DriverError> {
        Ok(IndiRotator::is_moving(self).await)
    }

    async fn halt(&self) -> Result<(), skotiq_device::DriverError> {
        Ok(self.abort_motion().await?)
    }

    async fn sync(&self, position_deg: f64) -> Result<(), skotiq_device::DriverError> {
        Ok(IndiRotator::sync(self, position_deg).await?)
    }

    async fn set_reverse(&self, reverse: bool) -> Result<(), skotiq_device::DriverError> {
        Ok(IndiRotator::set_reverse(self, reverse).await?)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::IndiClient;

    #[tokio::test]
    async fn test_rotator_creation() {
        let client = Arc::new(RwLock::new(IndiClient::new("localhost", Some(7624))));
        let rotator = IndiRotator::new(client, "TestRotator");
        assert_eq!(rotator.device_name(), "TestRotator");
    }

    #[tokio::test]
    async fn test_move_to_with_timeout_error_message() {
        let client = Arc::new(RwLock::new(IndiClient::new("localhost", Some(7624))));
        let rotator = IndiRotator::new(client, "TestRotator");

        // This will fail since we're not connected
        let result = rotator
            .move_to_with_timeout(90.0, Some(Duration::from_millis(100)))
            .await;

        assert!(result.is_err());
        if let Err(e) = result {
            // Error should mention the angle or that we're not connected
            assert!(
                e.to_string().contains("90")
                    || e.to_string().to_lowercase().contains("not connected")
            );
        }
    }

    #[tokio::test]
    async fn test_rotator_timeout_uses_config() {
        let config = crate::IndiTimeoutConfig {
            rotator_move_timeout_secs: 240, // Custom timeout
            ..Default::default()
        };

        let client = Arc::new(RwLock::new(IndiClient::with_timeout_config(
            "localhost",
            Some(7624),
            config,
        )));
        let _rotator = IndiRotator::new(client.clone(), "TestRotator");

        let timeout_secs = {
            let c = client.read().await;
            c.timeout_config().rotator_move_timeout_secs
        };
        assert_eq!(timeout_secs, 240);
    }
}
