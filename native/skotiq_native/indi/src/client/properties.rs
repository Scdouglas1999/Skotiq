//! Property read/write API and high-level device control.

use super::*;

impl IndiClient {
    pub async fn get_devices(&self) -> Vec<IndiDevice> {
        self.devices.read().await.values().cloned().collect()
    }

    pub async fn get_properties(&self, device_name: &str) -> Vec<IndiProperty> {
        self.properties
            .read()
            .await
            .iter()
            .filter(|((device, _), _)| device == device_name)
            .map(|(_, prop)| prop.clone())
            .collect()
    }

    /// What `device` has published so far that tells its kind.
    pub async fn describe_device(&self, device: &str) -> IndiDeviceDescription {
        IndiDeviceDescription {
            name: device.to_string(),
            interface: self
                .get_property_value(device, DRIVER_INFO, DRIVER_INTERFACE)
                .await
                .and_then(|value| value.trim().parse().ok()),
            properties: self.get_properties(device).await,
        }
    }

    pub async fn get_property(&self, device: &str, property: &str) -> Option<IndiProperty> {
        let props = self.properties.read().await;
        map_get_2(&props, device, property).cloned()
    }

    pub async fn get_property_value(
        &self,
        device: &str,
        property: &str,
        element: &str,
    ) -> Option<String> {
        let vals = self.property_values.read().await;
        map_get_3(&vals, device, property, element).cloned()
    }

    pub async fn get_number_limits(
        &self,
        device: &str,
        property: &str,
        element: &str,
    ) -> Option<NumberLimits> {
        let limits = self.number_limits.read().await;
        map_get_3(&limits, device, property, element).cloned()
    }

    /// Why `device` has no value for what was asked, in `sentence`:
    /// [`IndiError::Gone`] when the server link is down or the device has no
    /// property left (it vanished with a server outage), and
    /// [`IndiError::Unavailable`] when the device is there and does not
    /// offer it, so a property it never had never reads as a lost device.
    pub async fn missing(&self, device: &str, sentence: impl Into<String>) -> IndiError {
        let sentence = sentence.into();
        let has_properties = self
            .properties
            .read()
            .await
            .keys()
            .any(|(owner, _)| owner == device);
        if !self.is_connected().await || !has_properties {
            IndiError::Gone(sentence)
        } else {
            IndiError::Unavailable(sentence)
        }
    }

    /// [`Self::get_number`], or why it is missing ([`Self::missing`]).
    pub async fn require_number(
        &self,
        device: &str,
        property: &str,
        element: &str,
        sentence: impl Into<String>,
    ) -> IndiResult<f64> {
        match self.get_number(device, property, element).await {
            Some(value) => Ok(value),
            None => Err(self.missing(device, sentence).await),
        }
    }

    pub async fn get_number(&self, device: &str, property: &str, element: &str) -> Option<f64> {
        self.get_property_value(device, property, element)
            .await
            .and_then(|v| parse_indi_number_value(device, property, element, &v))
    }

    pub async fn get_switch(&self, device: &str, property: &str, element: &str) -> Option<bool> {
        self.get_property_value(device, property, element)
            .await
            .map(|v| v.eq_ignore_ascii_case("on"))
    }

    pub async fn get_property_state(
        &self,
        device: &str,
        property: &str,
    ) -> Option<IndiPropertyState> {
        let props = self.properties.read().await;
        map_get_2(&props, device, property).map(|p| p.state)
    }

    pub async fn get_property_permission(
        &self,
        device: &str,
        property: &str,
    ) -> Option<IndiPermission> {
        let props = self.properties.read().await;
        map_get_2(&props, device, property).map(|p| p.perm)
    }

    pub async fn is_property_busy(&self, device: &str, property: &str) -> bool {
        self.get_property_state(device, property)
            .await
            .map(|s| s == IndiPropertyState::Busy)
            // Why: `get_property_state` returns Option<IndiPropertyState>;
            // None means the property has not yet been defined on the device. An undefined
            // property cannot be busy — `false` is the correct sentinel.
            .unwrap_or(false)
    }

    pub async fn has_property(&self, device: &str, property: &str) -> bool {
        let props = self.properties.read().await;
        map_contains_2(&props, device, property)
    }

    /// Get a light property state value (0=Idle, 1=Ok, 2=Busy, 3=Alert)
    pub async fn get_light_state(
        &self,
        device: &str,
        property: &str,
        element: &str,
    ) -> Option<i32> {
        self.get_property_value(device, property, element)
            .await
            .and_then(|v| match v.as_str() {
                "Idle" => Some(0),
                "Ok" => Some(1),
                "Busy" => Some(2),
                "Alert" => Some(3),
                _ => parse_indi_light_state_value(device, property, element, &v),
            })
    }

    pub async fn enable_blob(&mut self, device: &str) -> IndiResult<()> {
        let cmd = format!(
            "<enableBLOB device=\"{}\" name=\"\">Also</enableBLOB>",
            device
        );
        self.send_command(&cmd).await
    }

    pub(super) fn check_write_permission(
        &self,
        perm: IndiPermission,
        property: &str,
    ) -> IndiResult<()> {
        match perm {
            IndiPermission::ReadOnly => Err(IndiError::PermissionDenied(format!(
                "Property '{}' is read-only",
                property
            ))),
            IndiPermission::WriteOnly | IndiPermission::ReadWrite => Ok(()),
        }
    }

    pub(super) async fn validate_number_limits(
        &self,
        device: &str,
        property: &str,
        element: &str,
        value: f64,
    ) -> IndiResult<()> {
        if let Some(limits) = self.get_number_limits(device, property, element).await {
            if let (Some(min), Some(max)) = (limits.min, limits.max) {
                // Equal limits mean the number has no range (INDI protocol,
                // defNumber: "ignore if min == max").
                if min != max && (value < min || value > max) {
                    return Err(IndiError::ValueOutOfRange {
                        device: device.to_string(),
                        property: property.to_string(),
                        element: element.to_string(),
                        value,
                        min,
                        max,
                    });
                }
            }
        }
        Ok(())
    }

    /// Milliseconds since UNIX epoch when the driver last sent a `set*Vector` for this property.
    pub async fn get_property_last_update_ms(&self, device: &str, property: &str) -> Option<u64> {
        let updated = self.property_updated_ms.read().await;
        map_get_2(&updated, device, property).copied()
    }

    /// Switch rule advertised by the driver for this property.
    pub async fn get_switch_rule(&self, device: &str, property: &str) -> Option<IndiSwitchRule> {
        self.get_property(device, property)
            .await
            .and_then(|p| p.switch_rule)
    }

    /// Set a switch property with permission check.
    ///
    /// For `OneOfMany` / `AtMostOne` rules, turning a switch **on** sends a full vector with
    /// sibling switches forced off.
    pub async fn set_switch(
        &mut self,
        device: &str,
        property: &str,
        element: &str,
        state: bool,
    ) -> IndiResult<()> {
        if state
            && switch_rule_requires_exclusive_vector(self.get_switch_rule(device, property).await)
        {
            return self.set_switch_exclusive(device, property, element).await;
        }

        if let Some(perm) = self.get_property_permission(device, property).await {
            self.check_write_permission(perm, property)?;
        }

        let state_str = if state { "On" } else { "Off" };
        let cmd = format!(
            "<newSwitchVector device=\"{}\" name=\"{}\">\
             <oneSwitch name=\"{}\">{}</oneSwitch>\
             </newSwitchVector>",
            device, property, element, state_str
        );
        self.send_command(&cmd).await
    }

    /// Set exactly one switch on within a vector; all other elements are forced off.
    pub async fn set_switch_exclusive(
        &mut self,
        device: &str,
        property: &str,
        active_element: &str,
    ) -> IndiResult<()> {
        if let Some(perm) = self.get_property_permission(device, property).await {
            self.check_write_permission(perm, property)?;
        }

        let elements = self
            .get_property(device, property)
            .await
            .map(|p| p.elements)
            .unwrap_or_default();

        if elements.is_empty() {
            return Err(IndiError::PropertyNotFound {
                device: device.to_string(),
                property: property.to_string(),
            });
        }
        if !elements.iter().any(|name| name == active_element) {
            return Err(IndiError::ProtocolError(format!(
                "Switch element '{}.{}' not found on device '{}'",
                property, active_element, device
            )));
        }

        let switches: String = elements
            .iter()
            .map(|name| {
                let state = if name == active_element { "On" } else { "Off" };
                format!("<oneSwitch name=\"{name}\">{state}</oneSwitch>")
            })
            .collect();

        let cmd = format!(
            "<newSwitchVector device=\"{device}\" name=\"{property}\">{switches}</newSwitchVector>"
        );
        self.send_command(&cmd).await
    }

    /// Set a number property with permission and limits check
    pub async fn set_number(
        &mut self,
        device: &str,
        property: &str,
        element: &str,
        value: f64,
    ) -> IndiResult<()> {
        if let Some(perm) = self.get_property_permission(device, property).await {
            self.check_write_permission(perm, property)?;
        }

        self.validate_number_limits(device, property, element, value)
            .await?;

        let cmd = format!(
            "<newNumberVector device=\"{}\" name=\"{}\">\
             <oneNumber name=\"{}\">{}</oneNumber>\
             </newNumberVector>",
            device, property, element, value
        );
        self.send_command(&cmd).await
    }

    /// Set multiple number properties at once with validation
    pub async fn set_numbers(
        &mut self,
        device: &str,
        property: &str,
        values: &[(&str, f64)],
    ) -> IndiResult<()> {
        if let Some(perm) = self.get_property_permission(device, property).await {
            self.check_write_permission(perm, property)?;
        }

        for (element, value) in values {
            self.validate_number_limits(device, property, element, *value)
                .await?;
        }

        let elements: String = values
            .iter()
            .map(|(name, value)| format!("<oneNumber name=\"{}\">{}</oneNumber>", name, value))
            .collect();
        let cmd = format!(
            "<newNumberVector device=\"{}\" name=\"{}\">{}</newNumberVector>",
            device, property, elements
        );
        self.send_command(&cmd).await
    }

    /// Set a text property with permission check
    pub async fn set_text(
        &mut self,
        device: &str,
        property: &str,
        element: &str,
        value: &str,
    ) -> IndiResult<()> {
        if let Some(perm) = self.get_property_permission(device, property).await {
            self.check_write_permission(perm, property)?;
        }

        let cmd = format!(
            "<newTextVector device=\"{}\" name=\"{}\">\
             <oneText name=\"{}\">{}</oneText>\
             </newTextVector>",
            device, property, element, value
        );
        self.send_command(&cmd).await
    }

    /// Set several elements of one text property in one message, with a
    /// permission check. A driver that reads a vector's elements together
    /// (`TIME_UTC`: the time and its offset) needs them in one message.
    pub async fn set_texts(
        &mut self,
        device: &str,
        property: &str,
        values: &[(&str, &str)],
    ) -> IndiResult<()> {
        if let Some(perm) = self.get_property_permission(device, property).await {
            self.check_write_permission(perm, property)?;
        }

        let elements: String = values
            .iter()
            .map(|(name, value)| format!("<oneText name=\"{}\">{}</oneText>", name, value))
            .collect();
        let cmd = format!(
            "<newTextVector device=\"{}\" name=\"{}\">{}</newTextVector>",
            device, property, elements
        );
        self.send_command(&cmd).await
    }

    /// Sends CONNECT without waiting for the driver; see
    /// [`Self::connect_and_confirm`].
    pub async fn connect_device(&mut self, device: &str) -> IndiResult<()> {
        self.set_switch(device, CONNECTION, CONNECT, true).await
    }

    async fn disconnect_device(&mut self, device: &str) -> IndiResult<()> {
        self.set_switch(device, CONNECTION, DISCONNECT, true).await
    }

    /// Connects `device` and returns once the driver confirms it.
    ///
    /// A switch write only means the XML reached the socket, so this waits for
    /// a CONNECTION update with CONNECT=On that is newer than the command.
    /// CONNECT=On already in the cache is not enough: during a hand-over from
    /// another client (an Alpaca bridge on the same server, say) it can belong
    /// to that client, whose pending disconnect may arrive a moment later and
    /// undo this connection. CONNECT is sent again every 250 ms while waiting,
    /// because some Alpaca bridges acknowledge their own disconnect before the
    /// shared driver's Off arrives, and a later CONNECT then wins that race.
    /// A newer update in Alert with the device still disconnected is the
    /// driver's own failed handshake and ends the wait: another CONNECT would
    /// only start the handshake again.
    pub async fn connect_and_confirm(&mut self, device: &str) -> IndiResult<()> {
        let before = self.get_property_last_update_ms(device, CONNECTION).await;
        self.connect_device(device).await?;
        let deadline = tokio::time::Instant::now() + DEVICE_CONNECT_TIMEOUT;
        let mut last_write = tokio::time::Instant::now();
        loop {
            let after = self.get_property_last_update_ms(device, CONNECTION).await;
            if is_newer_update(before, after) {
                if self.is_device_connected(device).await {
                    return Ok(());
                }
                if self.get_property_state(device, CONNECTION).await
                    == Some(IndiPropertyState::Alert)
                {
                    return Err(IndiError::DeviceAlert(format!(
                        "INDI driver for {} could not connect to the device",
                        device
                    )));
                }
            }
            if tokio::time::Instant::now() >= deadline {
                return Err(IndiError::Incomplete(format!(
                    "Timed out waiting for INDI device {} to confirm a fresh connection readback",
                    device
                )));
            }
            if last_write.elapsed() >= Duration::from_millis(250) {
                self.connect_device(device).await?;
                last_write = tokio::time::Instant::now();
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
    }

    /// Disconnects `device` and returns once the driver reads it back as
    /// disconnected. A client that claims the same hardware before that
    /// readback can have its connect undone by the pending disconnect.
    pub async fn disconnect_and_confirm(&mut self, device: &str) -> IndiResult<()> {
        self.disconnect_device(device).await?;
        self.wait_until_device_disconnected(device, DEVICE_DISCONNECT_TIMEOUT)
            .await
    }

    async fn wait_until_device_disconnected(
        &self,
        device: &str,
        timeout: Duration,
    ) -> IndiResult<()> {
        let deadline = tokio::time::Instant::now() + timeout;
        while self.is_device_connected(device).await {
            if tokio::time::Instant::now() >= deadline {
                return Err(IndiError::Incomplete(format!(
                    "Timed out waiting for INDI device {} to confirm disconnection",
                    device
                )));
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        Ok(())
    }

    pub async fn is_device_connected(&self, device: &str) -> bool {
        self.get_switch(device, CONNECTION, CONNECT)
            .await
            // Why: `CONNECTION` is the universal INDI device-connection
            // property. None means the device has not yet streamed it (the reader has not
            // yet seen `defSwitchVector CONNECTION` after `getProperties`). Treating
            // "not yet streamed" as "not connected" is correct — the caller must
            // re-poll after the initial property-discovery handshake completes.
            .unwrap_or(false)
    }

    /// Wait for a property to reach a specific state with timeout
    pub async fn wait_for_property_state(
        &self,
        device: &str,
        property: &str,
        expected_state: IndiPropertyState,
        timeout_duration: Duration,
    ) -> Result<(), IndiTimeoutError> {
        let start = Instant::now();
        let poll_interval = Duration::from_millis(self.timeout_config.property_poll_interval_ms);
        let mut last_state = None;

        loop {
            if start.elapsed() >= timeout_duration {
                return Err(IndiTimeoutError {
                    device: device.to_string(),
                    property: property.to_string(),
                    context: format!(
                        "Timed out waiting for state {:?} after {:?}",
                        expected_state, timeout_duration
                    ),
                    last_state,
                });
            }

            if let Some(state) = self.get_property_state(device, property).await {
                last_state = Some(state);

                if state == expected_state {
                    return Ok(());
                }

                if state == IndiPropertyState::Alert {
                    return Err(IndiTimeoutError {
                        device: device.to_string(),
                        property: property.to_string(),
                        context: format!(
                            "Property entered Alert state while waiting for {:?}",
                            expected_state
                        ),
                        last_state: Some(state),
                    });
                }
            }

            sleep(poll_interval).await;
        }
    }

    /// Wait for a property to no longer be busy (Ok or Idle state)
    pub async fn wait_for_property_not_busy(
        &self,
        device: &str,
        property: &str,
        timeout_duration: Duration,
    ) -> Result<(), IndiTimeoutError> {
        let start = Instant::now();
        let poll_interval = Duration::from_millis(self.timeout_config.property_poll_interval_ms);
        let mut last_state = None;

        loop {
            if start.elapsed() >= timeout_duration {
                return Err(IndiTimeoutError {
                    device: device.to_string(),
                    property: property.to_string(),
                    context: format!(
                        "Timed out waiting for property to finish (not Busy) after {:?}",
                        timeout_duration
                    ),
                    last_state,
                });
            }

            if let Some(state) = self.get_property_state(device, property).await {
                last_state = Some(state);

                if state == IndiPropertyState::Ok || state == IndiPropertyState::Idle {
                    return Ok(());
                }

                if state == IndiPropertyState::Alert {
                    return Err(IndiTimeoutError {
                        device: device.to_string(),
                        property: property.to_string(),
                        context: "Property entered Alert state".to_string(),
                        last_state: Some(state),
                    });
                }
            }

            sleep(poll_interval).await;
        }
    }
}
