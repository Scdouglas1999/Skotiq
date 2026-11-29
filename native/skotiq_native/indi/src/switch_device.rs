//! An INDI device as a Skotiq switch device: power boxes, dew controllers,
//! relay boards.
//!
//! Skotiq addresses switches by index, like ASCOM. INDI groups them into
//! named properties instead, so the device's properties are read into a list
//! of channels, in this order:
//!
//! 1. The outputs of libindi's power interface (`POWER_CHANNELS`,
//!    `DEW_CHANNELS`, `USB_PORTS`, `VARIABLE_CHANNELS`), named by the labels
//!    the user gave them in the driver (`POWER_LABELS`, ...). A dew or
//!    variable channel's value is its duty cycle or voltage.
//! 2. Every other switch property a user would set, ordered by property
//!    name, each element a switch.
//! 3. Every read-only number (input voltage, current, temperatures), as a
//!    read-only switch whose value is the reading.

use crate::client::IndiClient;
use crate::error::IndiResult;
use crate::protocol::names::*;
use crate::{IndiPermission, IndiPropertyType};
use std::sync::Arc;
use tokio::sync::RwLock;

/// One output group of libindi's power interface: the switch property, the
/// text property holding the user's names for its elements, and the number
/// property holding each element's level, all keyed by the same element
/// names.
struct PowerGroup {
    switches: &'static str,
    labels: &'static str,
    levels: Option<&'static str>,
}

const POWER_GROUPS: [PowerGroup; 4] = [
    PowerGroup {
        switches: POWER_CHANNELS,
        labels: POWER_LABELS,
        levels: None,
    },
    PowerGroup {
        switches: DEW_CHANNELS,
        labels: DEW_LABELS,
        levels: Some(DEW_DUTY_CYCLES),
    },
    PowerGroup {
        switches: USB_PORTS,
        labels: USB_LABELS,
        levels: None,
    },
    PowerGroup {
        switches: VARIABLE_CHANNELS,
        labels: VARIABLE_LABELS,
        levels: Some(VARIABLE_VOLTAGES),
    },
];

/// An element of a property: `(property, element)`.
type Element = (String, String);

/// One switch as Skotiq offers it.
#[derive(Debug, Clone)]
struct Channel {
    name: String,
    description: String,
    /// The switch element that turns the channel on and off; none for a
    /// reading.
    toggle: Option<Element>,
    /// The number element holding the channel's level, for a channel with
    /// more than on and off.
    level: Option<Element>,
    writable: bool,
}

pub struct IndiSwitchDevice {
    client: Arc<RwLock<IndiClient>>,
    device_name: String,
}

impl IndiSwitchDevice {
    pub fn new(client: Arc<RwLock<IndiClient>>, device_name: &str) -> Self {
        Self {
            client,
            device_name: device_name.to_string(),
        }
    }

    /// The device's channels as they stand now; see the module header.
    async fn channels(&self) -> Vec<Channel> {
        let client = self.client.read().await;
        let mut properties = client.get_properties(&self.device_name).await;
        properties.sort_by(|a, b| a.name.cmp(&b.name));
        let find = |name: &str| properties.iter().find(|p| p.name == name);
        let mut channels = Vec::new();

        for group in &POWER_GROUPS {
            let Some(switches) = find(group.switches) else {
                continue;
            };
            let levels = group.levels.and_then(find);
            for (element, label) in switches.elements.iter().zip(&switches.element_labels) {
                let name = client
                    .get_property_value(&self.device_name, group.labels, element)
                    .await
                    .map(|text| text.trim().to_string())
                    .filter(|text| !text.is_empty())
                    .unwrap_or_else(|| label.clone());
                let level = levels
                    .filter(|levels| levels.elements.contains(element))
                    .map(|levels| (levels.name.clone(), element.clone()));
                channels.push(Channel {
                    name,
                    description: format!("{} / {}", switches.name, switches.label),
                    toggle: Some((switches.name.clone(), element.clone())),
                    level,
                    writable: switches.perm != IndiPermission::ReadOnly,
                });
            }
        }

        for property in properties.iter().filter(|p| {
            p.property_type == IndiPropertyType::Switch
                && !is_internal_switch_property(&p.name)
                && !POWER_GROUPS.iter().any(|g| g.switches == p.name)
        }) {
            for (element, label) in property.elements.iter().zip(&property.element_labels) {
                channels.push(Channel {
                    name: format!("{}: {}", property.label, label),
                    description: format!("{} / {}", property.name, property.label),
                    toggle: Some((property.name.clone(), element.clone())),
                    level: None,
                    writable: property.perm != IndiPermission::ReadOnly,
                });
            }
        }

        for property in properties.iter().filter(|p| {
            p.property_type == IndiPropertyType::Number && p.perm == IndiPermission::ReadOnly
        }) {
            for (element, label) in property.elements.iter().zip(&property.element_labels) {
                channels.push(Channel {
                    name: format!("{}: {}", property.label, label),
                    description: format!("{} / {}", property.name, property.label),
                    toggle: None,
                    level: Some((property.name.clone(), element.clone())),
                    writable: false,
                });
            }
        }

        channels
    }

    /// The `index`th channel.
    async fn channel(&self, index: i32) -> Result<Channel, skotiq_device::DriverError> {
        let channels = self.channels().await;
        let count = channels.len();
        usize::try_from(index)
            .ok()
            .and_then(|i| channels.into_iter().nth(i))
            .ok_or_else(|| {
                skotiq_device::DriverError::InvalidParameter(format!(
                    "Switch index {} out of range (device has {} switches)",
                    index, count
                ))
            })
    }

    async fn writable_channel(&self, index: i32) -> Result<Channel, skotiq_device::DriverError> {
        let channel = self.channel(index).await?;
        if !channel.writable {
            return Err(crate::IndiError::PermissionDenied(format!(
                "INDI switch '{}' ({}) is read-only",
                channel.name, channel.description
            ))
            .into());
        }
        Ok(channel)
    }

    async fn switch_on(
        &self,
        (property, element): &Element,
    ) -> Result<bool, skotiq_device::DriverError> {
        self.client
            .read()
            .await
            .get_switch(&self.device_name, property, element)
            .await
            .ok_or_else(|| self.no_value(property, element))
    }

    fn no_value(&self, property: &str, element: &str) -> skotiq_device::DriverError {
        skotiq_device::DriverError::InvalidParameter(format!(
            "INDI device '{}' has no value for {property}.{element}",
            self.device_name
        ))
    }

    async fn set_switch(&self, (property, element): &Element, on: bool) -> IndiResult<()> {
        self.client
            .write()
            .await
            .set_switch(&self.device_name, property, element, on)
            .await
    }

    /// The channel's level, `None` for a channel that has none.
    async fn level(&self, channel: &Channel) -> Result<Option<f64>, skotiq_device::DriverError> {
        let Some((property, element)) = channel.level.as_ref() else {
            return Ok(None);
        };
        self.client
            .read()
            .await
            .get_number(&self.device_name, property, element)
            .await
            .map(Some)
            .ok_or_else(|| self.no_value(property, element))
    }

    /// `(min, max, step)` of a channel's value. A number INDI gives no
    /// range (equal limits) is offered as 0 to 100; one with step 0, which
    /// takes any value, as step 1; one defined without its limits answers
    /// `NotSupported`.
    async fn range(
        &self,
        channel: &Channel,
    ) -> Result<(f64, f64, f64), skotiq_device::DriverError> {
        let Some((property, element)) = &channel.level else {
            return Ok((0.0, 1.0, 1.0));
        };
        let limits = self
            .client
            .read()
            .await
            .get_number_limits(&self.device_name, property, element)
            .await;
        let Some((min, max, step)) = limits.and_then(|l| Some((l.min?, l.max?, l.step?))) else {
            // A number defined without its limits has no range to offer;
            // callers take the switch defaults, as for any driver that does
            // not say.
            return Err(skotiq_device::DriverError::NotSupported);
        };
        let (min, max) = if max > min { (min, max) } else { (0.0, 100.0) };
        let step = if step > 0.0 { step } else { 1.0 };
        Ok((min, max, step))
    }
}

/// Check if a switch property is an internal INDI property that should be hidden
/// from the user-facing switch list. The `DEVICE_` properties and the
/// connection modes are how the driver reaches its device (port, baud rate,
/// port search): setting one of those from a switch list cuts the link.
/// `USEJOYSTICK` hands the device to a joystick driver.
fn is_internal_switch_property(name: &str) -> bool {
    matches!(
        name,
        CONNECTION
            | DEBUG
            | DEBUG_LEVEL
            | SIMULATION
            | CONFIG_PROCESS
            | DEVICE_PORT_SCAN
            | ACTIVE_DEVICES
            | UPLOAD_MODE
            | LOG_OUTPUT
            | LOG_LEVEL
            | CONNECTION_MODE
            | CONNECTION_TYPE
            | USEJOYSTICK
    ) || name.starts_with("DEVICE_")
        || name.starts_with("TELESCOPE_")
        || name.starts_with("CCD_")
        || name.starts_with("FILTER_")
        || name.starts_with("FOCUS_")
        || name.starts_with("DOME_")
        || name.starts_with("CAP_")
        || name.starts_with("ROTATOR_")
    // These prefixes belong to other device type interfaces, not switch-specific functionality
}

indi_accessory!(IndiSwitchDevice);

#[async_trait::async_trait]
impl skotiq_device::SwitchDriver for IndiSwitchDevice {
    async fn count(&self) -> Result<i32, skotiq_device::DriverError> {
        Ok(i32::try_from(self.channels().await.len()).unwrap_or(i32::MAX))
    }

    async fn switch_name(&self, index: i32) -> Result<String, skotiq_device::DriverError> {
        Ok(self.channel(index).await?.name)
    }

    async fn switch_description(&self, index: i32) -> Result<String, skotiq_device::DriverError> {
        Ok(self.channel(index).await?.description)
    }

    async fn can_write(&self, index: i32) -> Result<bool, skotiq_device::DriverError> {
        Ok(self.channel(index).await?.writable)
    }

    /// A reading is on when it is above its minimum.
    async fn state(&self, index: i32) -> Result<bool, skotiq_device::DriverError> {
        let channel = self.channel(index).await?;
        match &channel.toggle {
            Some(toggle) => self.switch_on(toggle).await,
            None => {
                let level = self.level(&channel).await?;
                let min = self.range(&channel).await?.0;
                Ok(level.is_some_and(|level| level > min))
            }
        }
    }

    async fn set_state(&self, index: i32, on: bool) -> Result<(), skotiq_device::DriverError> {
        let channel = self.writable_channel(index).await?;
        let toggle = channel.toggle.as_ref().ok_or_else(|| {
            skotiq_device::DriverError::InvalidParameter(format!(
                "INDI switch '{}' has no on/off switch",
                channel.name
            ))
        })?;
        Ok(self.set_switch(toggle, on).await?)
    }

    /// A channel without a level reads 1.0 when on and 0.0 when off.
    async fn value(&self, index: i32) -> Result<f64, skotiq_device::DriverError> {
        let channel = self.channel(index).await?;
        if let Some(level) = self.level(&channel).await? {
            return Ok(level);
        }
        let on = match &channel.toggle {
            Some(toggle) => self.switch_on(toggle).await?,
            None => false,
        };
        Ok(if on { 1.0 } else { 0.0 })
    }

    /// A channel with a level gets the level written; one without is turned
    /// on by any value from 0.5 up and off below it.
    async fn set_value(&self, index: i32, value: f64) -> Result<(), skotiq_device::DriverError> {
        let channel = self.writable_channel(index).await?;
        match &channel.level {
            Some((property, element)) => Ok(self
                .client
                .write()
                .await
                .set_number(&self.device_name, property, element, value)
                .await?),
            None => match &channel.toggle {
                Some(toggle) => Ok(self.set_switch(toggle, value >= 0.5).await?),
                None => Err(skotiq_device::DriverError::InvalidParameter(format!(
                    "INDI switch '{}' takes no value",
                    channel.name
                ))),
            },
        }
    }

    async fn min_value(&self, index: i32) -> Result<f64, skotiq_device::DriverError> {
        let channel = self.channel(index).await?;
        Ok(self.range(&channel).await?.0)
    }

    async fn max_value(&self, index: i32) -> Result<f64, skotiq_device::DriverError> {
        let channel = self.channel(index).await?;
        Ok(self.range(&channel).await?.1)
    }

    async fn step(&self, index: i32) -> Result<f64, skotiq_device::DriverError> {
        let channel = self.channel(index).await?;
        Ok(self.range(&channel).await?.2)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn connection_settings_and_other_interfaces_are_not_switches() {
        for name in [
            CONNECTION,
            CONNECTION_MODE,
            "DEVICE_BAUD_RATE",
            "DEVICE_AUTO_SEARCH",
            "TELESCOPE_PARK",
            "CAP_PARK",
        ] {
            assert!(is_internal_switch_property(name), "{name}");
        }
        for name in [POWER_CHANNELS, USB_PORTS, "DEW_1_MODE", "RELAY_1"] {
            assert!(!is_internal_switch_property(name), "{name}");
        }
    }

    #[test]
    fn every_power_group_names_its_own_properties() {
        let mut seen = Vec::new();
        for group in &POWER_GROUPS {
            for name in std::iter::once(group.switches)
                .chain(std::iter::once(group.labels))
                .chain(group.levels)
            {
                assert!(!seen.contains(&name), "{name} in two groups");
                seen.push(name);
            }
        }
    }
}
