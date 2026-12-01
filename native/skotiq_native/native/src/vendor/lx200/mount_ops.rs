//! `MountDriver` implementation for `Lx200Mount`.

use super::*;

#[async_trait]
impl MountDriver for Lx200Mount {
    async fn slew_to_coordinates(
        &mut self,
        ra_hours: f64,
        dec_degrees: f64,
    ) -> Result<(), DriverError> {
        if !self.is_connected() {
            return Err(DriverError::NotConnected);
        }

        tracing::info!("Slewing to RA={:.4}h, Dec={:.4}°", ra_hours, dec_degrees);

        self.set_target(ra_hours, dec_degrees)?;

        if let SlewAck::Refused { code, message } = self.send_slew_command()? {
            return Err(DriverError::SdkError(slew_refusal_message(
                &self.mount_type,
                code,
                &message,
            )));
        }

        *self
            .is_slewing
            .lock()
            .map_err(|_| DriverError::SdkError("Lock poisoned".into()))? = true;

        Ok(())
    }

    async fn get_coordinates(&self) -> Result<(f64, f64), DriverError> {
        if !self.is_connected() {
            return Err(DriverError::NotConnected);
        }

        let ra_response = self.send_command(commands::GET_RA)?;
        let dec_response = self.send_command(commands::GET_DEC)?;

        let ra = parse_sexagesimal(&ra_response)?;
        let dec = parse_sexagesimal(&dec_response)?;

        Ok((ra, dec))
    }

    async fn sync_to_coordinates(
        &mut self,
        ra_hours: f64,
        dec_degrees: f64,
    ) -> Result<(), DriverError> {
        if !self.is_connected() {
            return Err(DriverError::NotConnected);
        }

        tracing::info!("Syncing to RA={:.4}h, Dec={:.4}°", ra_hours, dec_degrees);

        // `:CM#` syncs to whatever target the mount holds. If it refused the
        // new one, that is the previous goto's, so syncing anyway moves the
        // mount's idea of where it points to the wrong place and says it
        // worked.
        self.set_target(ra_hours, dec_degrees)?;

        let reply = self.send_command(commands::SYNC)?;
        if let Some(why) = self.mount_type.sync_refusal(&reply) {
            return Err(DriverError::SdkError(format!(
                "Mount refused the sync: {why}"
            )));
        }

        Ok(())
    }

    async fn park(&mut self) -> Result<(), DriverError> {
        if !self.is_connected() {
            return Err(DriverError::NotConnected);
        }

        tracing::info!("Parking mount");
        self.send_order(self.mount_type.park_command(), "Mount refused to park")?;

        // A mount without park telemetry has only this record across an app
        // restart.
        *self
            .park_state
            .lock()
            .map_err(|_| DriverError::SdkError("Lock poisoned".into()))? = Some(true);
        if let Err(e) = write_persisted_park_state(&self.park_state_file, &self.device_id, true) {
            // Persistence failure must not silently mask a real park — log
            // loudly and propagate so the operator knows the cache is broken.
            tracing::error!(
                "Failed to persist LX200 park state for {}: {}",
                self.device_id,
                e
            );
            return Err(e);
        }

        Ok(())
    }

    async fn unpark(&mut self) -> Result<(), DriverError> {
        if !self.is_connected() {
            return Err(DriverError::NotConnected);
        }

        tracing::info!("Unparking mount");
        self.send_order(self.mount_type.unpark_command(), "Mount refused to unpark")?;

        *self
            .park_state
            .lock()
            .map_err(|_| DriverError::SdkError("Lock poisoned".into()))? = Some(false);
        if let Err(e) = write_persisted_park_state(&self.park_state_file, &self.device_id, false) {
            tracing::error!(
                "Failed to persist LX200 unpark state for {}: {}",
                self.device_id,
                e
            );
            return Err(e);
        }

        Ok(())
    }

    async fn is_slewing(&self) -> Result<bool, DriverError> {
        if !self.is_connected() {
            return Ok(false);
        }

        // Without status flags, the distance bar is asked while a goto is
        // latched; a mount that does not answer keeps the latched value.
        let read = match self.mount_type.status_query() {
            Some(query) => self
                .send_command(query)
                .ok()
                .map(|status| parse_onstep_status_fields(&status).1),
            None if *self.is_slewing.lock().unwrap_or_else(|e| e.into_inner()) => self
                .send_command(commands::DISTANCE_BARS)
                .ok()
                .map(|bars| !bars.trim().is_empty()),
            None => None,
        };
        let mut latched = self.is_slewing.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(is_slewing) = read {
            *latched = is_slewing;
        }
        Ok(*latched)
    }

    async fn is_parked(&self) -> Result<bool, DriverError> {
        if !self.is_connected() {
            return Err(DriverError::NotConnected);
        }

        match self.mount_type.park_reading() {
            // The flags are the mount's own answer: a serial error is the
            // answer too, never a guess.
            ParkReading::StatusFlags(query) => {
                let (_, _, is_parked, _, _) =
                    parse_onstep_status_fields(&self.send_command(query)?);
                self.remember_park_reading(is_parked)?;
                return Ok(is_parked);
            }
            // A mount that answers in the documented shape and was never
            // parked by us reads unparked. Any other answer falls through to
            // the record.
            ParkReading::MeadeTracking => {
                if let Ok(status) = self.send_command(commands::MEADE_GET_STATUS) {
                    match parse_meade_gw_tracking(&status) {
                        Some(true) => {
                            self.remember_park_reading(false)?;
                            return Ok(false);
                        }
                        Some(false) => {
                            let cached = *self
                                .park_state
                                .lock()
                                .map_err(|_| DriverError::SdkError("Lock poisoned".into()))?;
                            return Ok(cached.unwrap_or(false));
                        }
                        None => tracing::debug!(
                            "Meade :GW# response {:?} is not <mount><tracking><alignment>; reading the park record",
                            status
                        ),
                    }
                }
            }
            ParkReading::Remembered => {}
        }

        // No record: the state is unknown, not "unparked".
        let cached = *self
            .park_state
            .lock()
            .map_err(|_| DriverError::SdkError("Lock poisoned".into()))?;
        match cached {
            Some(parked) => Ok(parked),
            None => Err(DriverError::NotSupported),
        }
    }

    async fn pulse_guide(
        &mut self,
        direction: GuideDirection,
        duration_ms: u32,
    ) -> Result<(), DriverError> {
        if !self.is_connected() {
            return Err(DriverError::NotConnected);
        }

        // `:Mgdnnnn#`: d = n/s/e/w, nnnn = milliseconds, 20-16399 on OnStep.
        if let Some(prefix) = self.mount_type.timed_pulse_prefix() {
            let dir_char = match direction {
                GuideDirection::North => 'n',
                GuideDirection::South => 's',
                GuideDirection::East => 'e',
                GuideDirection::West => 'w',
            };

            let clamped_ms = duration_ms.clamp(20, 16399);
            let cmd = format!("{}{}{}#", prefix, dir_char, clamped_ms);
            self.send_command_no_response(&cmd)?;

            return Ok(());
        }

        // Guide rate, start the move, wait, stop the move. `abort_slew` cuts
        // the wait short.
        self.send_command_no_response(commands::SET_RATE_GUIDE)?;

        let start_cmd = match direction {
            GuideDirection::North => commands::MOVE_NORTH,
            GuideDirection::South => commands::MOVE_SOUTH,
            GuideDirection::East => commands::MOVE_EAST,
            GuideDirection::West => commands::MOVE_WEST,
        };
        let stop_cmd = match direction {
            GuideDirection::North => commands::STOP_MOVE_NORTH,
            GuideDirection::South => commands::STOP_MOVE_SOUTH,
            GuideDirection::East => commands::STOP_MOVE_EAST,
            GuideDirection::West => commands::STOP_MOVE_WEST,
        };
        self.send_command_no_response(start_cmd)?;

        let cancelled = serial_link::pulse_guide_wait(
            Duration::from_millis(duration_ms as u64),
            &self.pulse_guide_cancel,
        )
        .await;

        let stop_result = self.send_command_no_response(stop_cmd);

        if cancelled {
            tracing::info!(
                "LX200 pulse_guide cancelled mid-sleep; stop {} sent immediately",
                stop_cmd
            );
        }

        stop_result
    }

    async fn abort_slew(&mut self) -> Result<(), DriverError> {
        if !self.is_connected() {
            return Err(DriverError::NotConnected);
        }

        tracing::info!("Aborting slew");
        self.pulse_guide_cancel.notify_waiters();
        self.stop_own_moves();
        self.send_command_no_response(commands::STOP_SLEW)?;
        *self
            .is_slewing
            .lock()
            .map_err(|_| DriverError::SdkError("Lock poisoned".into()))? = false;

        Ok(())
    }

    async fn move_rates(&self) -> Vec<MoveRate> {
        let rates: Vec<FixedRate> = self
            .mount_type
            .move_rates()
            .iter()
            .map(|(_, rate)| *rate)
            .collect();
        move_rate::fixed_move_rates(&rates)
    }

    /// Sends the rate command now; the next start of a move takes the
    /// selection.
    async fn select_move_rate(&mut self, index: u32) -> Result<(), DriverError> {
        let rates = self.mount_type.move_rates();
        if rates.is_empty() {
            return Err(DriverError::NotSupported);
        }
        let (command, _) = rates
            .get(index as usize)
            .ok_or_else(|| move_rate::rate_out_of_range(index, rates.len()))?;
        if !self.is_connected() {
            return Err(DriverError::NotConnected);
        }
        self.send_command_no_response(command)?;
        *self.move_rate.lock().unwrap_or_else(|e| e.into_inner()) = Some(index);
        Ok(())
    }

    /// A start runs at the rate selected for it and only its sign counts. A
    /// stop sends both directions' halt for the axis, whatever this driver
    /// knows of its motion, and is sent to a parked mount too.
    async fn move_axis(&mut self, axis: i32, rate: f64) -> Result<(), DriverError> {
        if self.mount_type.move_rates().is_empty() {
            return Err(DriverError::NotSupported);
        }
        move_rate::check_rate(rate)?;
        let letter = move_rate::compass_letter(axis, rate)?;
        if !self.is_connected() {
            return Err(DriverError::NotConnected);
        }
        let slot = axis as usize;
        if rate == 0.0 {
            return self.stop_axis(slot);
        }

        let selected = self
            .move_rate
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .take();
        if selected.is_none() {
            return Err(move_rate::no_rate_selected());
        }
        match self.is_parked().await {
            Ok(true) => return Err(DriverError::InvalidParameter(move_rate::PARKED.into())),
            Ok(false) => {}
            Err(e) if e.kind() == FailureKind::NotSupported => {}
            Err(e) => return Err(e),
        }

        let running = self.moving.lock().unwrap_or_else(|e| e.into_inner())[slot];
        if let Some(other) = running.filter(|&other| other != letter) {
            self.send_command_no_response(&format!(":Q{other}#"))?;
        }
        self.send_command_no_response(&format!(":M{letter}#"))?;
        self.moving.lock().unwrap_or_else(|e| e.into_inner())[slot] = Some(letter);
        Ok(())
    }

    async fn set_tracking(&mut self, enabled: bool) -> Result<(), DriverError> {
        if !self.is_connected() {
            return Err(DriverError::NotConnected);
        }

        // Without a tracking-off command the answer is NotSupported, never a
        // stand-in such as `:Q#`: that stops slews, not tracking, and the
        // mount would track on while the app reported it stopped.
        let tracking = self
            .mount_type
            .tracking_command(enabled)
            .ok_or(DriverError::NotSupported)?;
        self.send_order(
            tracking,
            &format!(
                "Mount refused to turn tracking {}",
                if enabled { "on" } else { "off" }
            ),
        )?;

        *self
            .is_tracking
            .lock()
            .map_err(|_| DriverError::SdkError("Lock poisoned".into()))? = enabled;
        tracing::info!("Tracking {}", if enabled { "enabled" } else { "disabled" });

        Ok(())
    }

    async fn get_tracking(&self) -> Result<bool, DriverError> {
        if !self.is_connected() {
            return Ok(false);
        }

        if let Some(query) = self.mount_type.status_query() {
            if let Ok(status) = self.send_command(query) {
                let (is_tracking, _, _, _, _) = parse_onstep_status_fields(&status);
                *self.is_tracking.lock().unwrap_or_else(|e| e.into_inner()) = is_tracking;
                return Ok(is_tracking);
            }
        }

        Ok(*self.is_tracking.lock().unwrap_or_else(|e| e.into_inner()))
    }

    async fn get_side_of_pier(&self) -> Result<PierSide, DriverError> {
        if !self.is_connected() {
            return Ok(PierSide::Unknown);
        }

        match self.mount_type.pier_side_reading() {
            PierSideReading::StatusFlags(query) => Ok(self
                .send_command(query)
                .map_or(PierSide::Unknown, |status| {
                    parse_onstep_status_fields(&status).4
                })),
            PierSideReading::Query(query) => {
                let reply = self.send_command(query)?;
                Ok(match reply.trim() {
                    "East" => PierSide::East,
                    "West" => PierSide::West,
                    _ => PierSide::Unknown,
                })
            }
            PierSideReading::NotCarried => Ok(PierSide::Unknown),
        }
    }

    async fn get_alt_az(&self) -> Result<(f64, f64), DriverError> {
        if !self.is_connected() {
            return Err(DriverError::NotConnected);
        }

        let alt_response = self.send_command(commands::GET_ALT)?;
        let az_response = self.send_command(commands::GET_AZ)?;

        let alt = parse_sexagesimal(&alt_response)?;
        let az = parse_sexagesimal(&az_response)?;

        Ok((alt, az.abs()))
    }

    async fn get_site(&self) -> Result<MountSiteInfo, DriverError> {
        if !self.is_connected() {
            return Err(DriverError::NotConnected);
        }

        let latitude_deg = parse_sexagesimal(&self.send_command(commands::GET_SITE_LATITUDE)?)?;
        let longitude_wire = parse_sexagesimal(&self.send_command(commands::GET_SITE_LONGITUDE)?)?;

        if !(-90.0..=90.0).contains(&latitude_deg) {
            return Err(DriverError::SdkError(format!(
                "Mount reported latitude {} outside -90..90",
                latitude_deg
            )));
        }
        let longitude_deg = lx200_longitude_to_east_positive(longitude_wire);
        if !(-180.0..=180.0).contains(&longitude_deg) {
            return Err(DriverError::SdkError(format!(
                "Mount reported longitude {} outside -180..180",
                longitude_deg
            )));
        }

        Ok(MountSiteInfo {
            latitude_deg,
            longitude_deg,
            // No LX200 command carries elevation. `None` says "not carried"
            // rather than claiming sea level.
            elevation_m: None,
        })
    }

    async fn set_site(&mut self, site: MountSiteInfo) -> Result<(), DriverError> {
        if !self.is_connected() {
            return Err(DriverError::NotConnected);
        }
        if !(-90.0..=90.0).contains(&site.latitude_deg)
            || !(-180.0..=180.0).contains(&site.longitude_deg)
        {
            return Err(DriverError::SdkError(format!(
                "Refusing to write site {:.4},{:.4} to the mount: out of range",
                site.latitude_deg, site.longitude_deg
            )));
        }

        let (lat, lon) = self.mount_type.site_text(&site);
        tracing::info!(
            "Writing site to mount: lat {} lon {} (east-positive {:.4})",
            lat,
            lon,
            site.longitude_deg
        );

        if !self.send_command_bool(&format!("{}{}#", commands::SET_SITE_LATITUDE, lat))? {
            return Err(DriverError::SdkError(
                "Mount rejected the site latitude".into(),
            ));
        }
        if !self.send_command_bool(&format!("{}{}#", commands::SET_SITE_LONGITUDE, lon))? {
            return Err(DriverError::SdkError(
                "Mount rejected the site longitude".into(),
            ));
        }

        Ok(())
    }

    async fn get_clock(&self) -> Result<MountClock, DriverError> {
        if !self.is_connected() {
            return Err(DriverError::NotConnected);
        }

        let time_text = self.send_command(commands::GET_LOCAL_TIME)?;
        let date_text = self.send_command(commands::GET_CALENDAR_DATE)?;
        let utc_offset_hours = parse_utc_offset(&self.send_command(commands::GET_UTC_OFFSET)?)?;

        let (utc_unix_seconds, _) =
            parse_mount_local_datetime(&date_text, &time_text, utc_offset_hours)?;

        Ok(MountClock {
            utc_unix_seconds,
            utc_offset_hours,
        })
    }

    async fn set_clock(&mut self, clock: MountClock) -> Result<(), DriverError> {
        if !self.is_connected() {
            return Err(DriverError::NotConnected);
        }

        let (date_text, time_text) =
            format_mount_local_datetime(clock.utc_unix_seconds, clock.utc_offset_hours)?;
        let offset_text = format_utc_offset(clock.utc_offset_hours, &self.mount_type);

        tracing::info!(
            "Writing clock to mount: {} {} UTC offset {}",
            date_text,
            time_text,
            offset_text
        );

        // Offset first: the mount interprets the local time it is about to be
        // given against whatever offset it currently holds.
        if !self.send_command_bool(&format!("{}{}#", commands::SET_UTC_OFFSET, offset_text))? {
            return Err(DriverError::SdkError(
                "Mount rejected the UTC offset".into(),
            ));
        }
        if !self.send_command_bool(&format!("{}{}#", commands::SET_LOCAL_TIME, time_text))? {
            return Err(DriverError::SdkError(
                "Mount rejected the local time".into(),
            ));
        }
        // `:SC#` answers `1` and THEN, on Meade firmware, two `#`-terminated
        // strings ("Updating planetary data..."). Drain them so the next
        // command does not read them as its own reply.
        if !self.send_command_bool(&format!("{}{}#", commands::SET_CALENDAR_DATE, date_text))? {
            return Err(DriverError::SdkError("Mount rejected the date".into()));
        }
        self.drain_calendar_chatter();

        Ok(())
    }

    // A dialect without the command reports NotSupported before the
    // connection: it does not acquire one by connecting.
    async fn find_home(&mut self) -> Result<(), DriverError> {
        let home = self
            .mount_type
            .home_command()
            .ok_or(DriverError::NotSupported)?;
        if !self.is_connected() {
            return Err(DriverError::NotConnected);
        }

        tracing::info!("Finding home");
        self.send_order(home, "Mount refused to go home")?;

        // Homing is a slew: callers that poll `is_slewing` wait for it.
        *self
            .is_slewing
            .lock()
            .map_err(|_| DriverError::SdkError("Lock poisoned".into()))? = true;

        Ok(())
    }

    async fn set_park(&mut self) -> Result<(), DriverError> {
        let set_park = self
            .mount_type
            .set_park_command()
            .ok_or(DriverError::NotSupported)?;
        if !self.is_connected() {
            return Err(DriverError::NotConnected);
        }

        tracing::info!("Setting park position to the current position");
        self.send_order(set_park, "Mount refused to store the park position")
    }

    async fn at_home(&self) -> Result<bool, DriverError> {
        let query = self
            .mount_type
            .status_query()
            .ok_or(DriverError::NotSupported)?;
        if !self.is_connected() {
            return Err(DriverError::NotConnected);
        }

        let (_, _, _, is_homed, _) = parse_onstep_status_fields(&self.send_command(query)?);
        Ok(is_homed)
    }

    async fn get_sidereal_time(&self) -> Result<f64, DriverError> {
        if !self.is_connected() {
            return Err(DriverError::NotConnected);
        }

        let response = self.send_command(commands::GET_SIDEREAL_TIME)?;
        parse_sexagesimal(&response)
    }

    async fn set_tracking_rate(&mut self, rate: TrackingRate) -> Result<(), DriverError> {
        if !self.is_connected() {
            return Err(DriverError::NotConnected);
        }

        let cmd = self
            .mount_type
            .tracking_rate_command(rate)
            .ok_or(DriverError::NotSupported)?;

        self.send_command_no_response(cmd)?;
        *self
            .commanded_tracking_rate
            .lock()
            .map_err(|_| DriverError::SdkError("Lock poisoned".into()))? = Some(rate);
        tracing::info!("Set tracking rate to {:?}", rate);

        Ok(())
    }

    /// OnStep firmware (the Pegasus NYX-101 included) reports its rate in
    /// the `:GU#` status flags, so the answer is the mount's own, whoever set
    /// it. The other LX200 dialects have no rate query: the answer is the
    /// rate commanded on this connection, and not supported before one is.
    async fn get_tracking_rate(&self) -> Result<TrackingRate, DriverError> {
        if !self.is_connected() {
            return Err(DriverError::NotConnected);
        }
        if let Some(query) = self.mount_type.status_query() {
            return Ok(parse_onstep_tracking_rate(&self.send_command(query)?));
        }
        self.commanded_tracking_rate
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .ok_or(DriverError::NotSupported)
    }

    async fn can_slew(&self) -> bool {
        true
    }

    async fn can_sync(&self) -> bool {
        true
    }

    async fn can_pulse_guide(&self) -> bool {
        true
    }

    async fn tracking_rates(&self) -> Vec<TrackingRate> {
        TrackingRate::ALL
            .into_iter()
            .filter(|&rate| self.mount_type.tracking_rate_command(rate).is_some())
            .collect()
    }

    async fn can_find_home(&self) -> Result<bool, DriverError> {
        Ok(self.mount_type.home_command().is_some())
    }

    async fn can_set_park(&self) -> Result<bool, DriverError> {
        Ok(self.mount_type.set_park_command().is_some())
    }
}

impl Lx200Mount {
    /// Sends `order`; one the firmware answers is read, so the answer cannot
    /// pass for the next reply, and a `0` is the error `refused`.
    fn send_order(&self, order: Command, refused: &str) -> Result<(), DriverError> {
        if !order.answers {
            return self.send_command_no_response(order.command);
        }
        if self.send_command_bool(order.command)? {
            Ok(())
        } else {
            Err(DriverError::SdkError(refused.to_string()))
        }
    }

    /// Halts both directions of `axis`: Meade halts a move by its direction
    /// (`:Qe#` stops an eastward move only), and the direction of a move this
    /// driver did not start is not known.
    fn stop_axis(&self, axis: usize) -> Result<(), DriverError> {
        let (first, second) = if axis == 0 {
            (commands::STOP_MOVE_EAST, commands::STOP_MOVE_WEST)
        } else {
            (commands::STOP_MOVE_NORTH, commands::STOP_MOVE_SOUTH)
        };
        let sent = self
            .send_command_no_response(first)
            .and(self.send_command_no_response(second));
        if sent.is_ok() {
            self.moving.lock().unwrap_or_else(|e| e.into_inner())[axis] = None;
        }
        sent
    }

    /// Halts the moves this driver started and has not stopped. Motion it
    /// did not start (a hand controller) is left alone.
    pub(crate) fn stop_own_moves(&self) {
        let moving = *self.moving.lock().unwrap_or_else(|e| e.into_inner());
        for (axis, letter) in moving.iter().enumerate() {
            if letter.is_none() {
                continue;
            }
            if let Err(e) = self.stop_axis(axis) {
                tracing::error!(
                    "LX200 {}: could not stop the move on axis {axis}: {e}. The mount may still be moving: stop it at the hand controller.",
                    self.device_id
                );
            }
        }
    }

    /// Keeps a park state the mount reported. A failed write is logged: it
    /// does not make the reading less true.
    fn remember_park_reading(&self, parked: bool) -> Result<(), DriverError> {
        *self
            .park_state
            .lock()
            .map_err(|_| DriverError::SdkError("Lock poisoned".into()))? = Some(parked);
        if let Err(e) = write_persisted_park_state(&self.park_state_file, &self.device_id, parked) {
            tracing::warn!(
                "Could not keep the park state {} reported for {}: {}",
                parked,
                self.device_id,
                e
            );
        }
        Ok(())
    }
}
