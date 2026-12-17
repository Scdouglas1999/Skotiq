//! Acquisition recovery after the mount has already reached its intended side.
use super::*;

/// How long the nearby field's solve may take.
const NEARBY_SOLVE_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(60);

impl MeridianFlipExecutor {
    pub(super) async fn plate_solve_and_center(&self, ctx: &Flip<'_>) -> Result<(), String> {
        let extended = self.attempts_made > 1;
        let wheel = self
            .refocus
            .as_ref()
            .and(ctx.run.rig.filterwheel_id.as_deref());
        // Read the actual slot, not the plan's next filter. Always restore it,
        // including failed solving and cancellation, before releasing capture.
        if extended && self.original_recovery_filter.lock().is_none() {
            if let Some(id) = wheel {
                let position = ctx.run.device_ops.filterwheel_get_position(id).await?;
                *self.original_recovery_filter.lock() = Some((id.to_string(), position));
            }
        }
        let original = self.original_recovery_filter.lock().clone();
        let result = async {
            if let Some(id) = wheel.filter(|_| extended) {
                let names = ctx.run.device_ops.filterwheel_get_names(id).await?;
                if let Some(index) = names.iter().position(|name| {
                    matches!(name.trim().to_ascii_lowercase().as_str(), "l" | "lum" | "luminance")
                }) {
                    // Wheel slots are numbered from 0, as the names are.
                    self.recovery_filter(ctx, id, index as i32).await?;
                }
            }
            let exposure = if extended { 15.0 } else { 5.0 };
            // The nearby field corrects a pointing no frame could solve; a
            // field that solved is known and the probe would add nothing.
            let failure = match self.center_attempts(ctx, exposure).await {
                Ok(()) => return Ok(()),
                Err(failure) => failure,
            };
            if failure.solved
                || self.is_canceled(ctx)
                || self.attempts_made != self.config.max_retries + 1
                || !extended
            {
                return Err(failure.message);
            }
            self.warn_operator(ctx, "Target acquisition still failed; trying one nearby higher field to correct pointing before returning.".into());
            self.say(format!(
                "Meridian flip for '{}' (attempt {} of {}): centering did not solve; solving a \
                 nearby higher field to correct the pointing.",
                ctx.target_name,
                self.attempts_made,
                self.config.max_retries + 1
            ));
            self.nearby_pointing_reference(ctx)
                .await
                .map_err(|e| format!("{}; nearby recovery: {e}", failure.message))?;
            self.center_attempts(ctx, 15.0)
                .await
                .map_err(|failure| failure.message)
        }
        .await;
        if let Some((id, position)) = original {
            if let Err(error) = self.recovery_filter(ctx, &id, position).await {
                return Err(format!(
                    "Could not restore the science filter: {error}; recovery result: {result:?}"
                ));
            }
        }
        result
    }

    async fn recovery_filter(&self, ctx: &Flip<'_>, id: &str, position: i32) -> Result<(), String> {
        // Cleanup uses this too, so cancellation cannot skip restoration.
        tokio::time::timeout(std::time::Duration::from_secs(120), async {
            ctx.run
                .device_ops
                .filterwheel_set_position(id, position)
                .await?;
            loop {
                if ctx.run.device_ops.filterwheel_get_position(id).await? == position {
                    return Ok(());
                }
                tokio::time::sleep(std::time::Duration::from_millis(200)).await;
            }
        })
        .await
        .map_err(|_| "Filter wheel did not reach its recovery position in 120s".to_string())?
    }

    async fn nearby_pointing_reference(&self, ctx: &Flip<'_>) -> Result<(), String> {
        let (Some(lat), Some(lon)) = (ctx.run.rig.latitude, ctx.run.rig.longitude) else {
            return Err(
                "Cannot attempt nearby-field recovery without an observing location".into(),
            );
        };
        let now = chrono::Utc::now();
        let (alt, az) =
            meridian::calculate_alt_az(ctx.target_ra_hours, ctx.target_dec_degrees, lat, lon, now);
        if !(10.0..75.0).contains(&alt) {
            return Err(
                "No higher recovery field available between the horizon and zenith limits".into(),
            );
        }
        let (ra, dec) = meridian::alt_az_to_ra_dec((alt + 15.0).min(80.0), az, lat, lon, now);
        let original_side = self.get_pier_side(ctx).await?;
        if matches!(original_side, PierSide::Unknown) {
            return Err("Nearby recovery requires a known pier side".into());
        }
        let result = async {
            self.slew_to_target(ctx, ra, dec).await?;
            self.wait_for_mount_to_settle(ctx).await?;
            if self.is_canceled(ctx) {
                return Err("Recovery canceled".into());
            }
            if self.get_pier_side(ctx).await? != original_side {
                return Err("Nearby recovery changed pier side; refusing to sync".into());
            }
            let camera = ctx.run.rig.camera_id.as_deref().ok_or("No camera configured")?;
            let image = crate::instructions::take_run_frame(
                crate::instructions::RetryScope {
                    run: &ctx.run,
                    stop: &|| {
                        self.is_canceled(ctx)
                            .then_some(crate::instructions::FrameStop::Cancel)
                    },
                },
                crate::instructions::CaptureSite::FlipNearbyRecovery,
                crate::device_ops::ExposureRequest::new(camera, 15.0),
                "on the flip's solve frame",
            )
            .await
            .map_err(|end| end.to_string())?;
            let solved = self
                .recovery_solve(ctx, &image, ra * 15.0, dec, NEARBY_SOLVE_TIMEOUT)
                .await?;
            if !solved.success || !solved.ra_degrees.is_finite() || !(-90.0..=90.0).contains(&solved.dec_degrees) {
                return Err("Nearby recovery field did not solve".into());
            }
            let dec = dec.to_radians();
            let solved_dec = solved.dec_degrees.to_radians();
            let delta_ra = (ra * 15.0 - solved.ra_degrees).to_radians();
            let separation = (dec.sin() * solved_dec.sin() + dec.cos() * solved_dec.cos() * delta_ra.cos())
                .clamp(-1.0, 1.0).acos().to_degrees();
            if separation > 5.0 {
                return Err(format!("Nearby solution is {separation:.2} degrees from the requested field; refusing to sync"));
            }
            self.stop_guider_before_move(ctx, "nearby-field sync").await;
            ctx.run.device_ops.mount_sync(ctx.mount_id, solved.ra_degrees / 15.0, solved.dec_degrees).await
                .map_err(|e| format!("Nearby-field sync unavailable or failed: {e}"))
        }
        .await;
        // A failed probe must not leave the telescope aimed at the probe field.
        // A user Stop, however, must not start another slew.
        if self.is_canceled(ctx) {
            return Err("Recovery canceled".into());
        }
        self.slew_to_target(ctx, ctx.target_ra_hours, ctx.target_dec_degrees)
            .await?;
        self.confirm_tracking(ctx).await?;
        if self.get_pier_side(ctx).await? != original_side {
            return Err(
                "Recovery return changed pier side; target acquisition remains unverified".into(),
            );
        }
        result
    }

    pub(super) async fn recovery_solve(
        &self,
        ctx: &Flip<'_>,
        image: &crate::device_ops::ImageData,
        ra: f64,
        dec: f64,
        bound: std::time::Duration,
    ) -> Result<crate::device_ops::PlateSolveResult, String> {
        let solve = tokio::time::timeout(
            bound,
            ctx.run
                .device_ops
                .plate_solve(image, Some(ra), Some(dec), None),
        );
        tokio::pin!(solve);
        loop {
            tokio::select! {
                result = &mut solve => return result.map_err(|_| format!("Recovery plate solve timed out after {}s", bound.as_secs()))?.map_err(String::from),
                _ = tokio::time::sleep(std::time::Duration::from_millis(200)) => {
                    if self.is_canceled(ctx) {
                return Err("Recovery canceled".into());
            }
                }
            }
        }
    }

    /// Count a pier side change a move other than the flip made (a recenter's
    /// correction slew near the meridian) as the run's flip.
    pub(crate) async fn record_side_change(&self, ctx: &Flip<'_>, new_pier_side: PierSide) {
        self.record_flip(ctx, new_pier_side).await;
    }

    /// After such a side change: count it as the flip, then do what follows
    /// a flip, solving where the mount really points, recentering and
    /// restarting guiding when the config asks for it.
    pub(crate) async fn recover_after_side_change(
        &mut self,
        ctx: &Flip<'_>,
        new_pier_side: PierSide,
    ) -> Result<(), String> {
        self.record_side_change(ctx, new_pier_side).await;
        self.recover_target(ctx).await
    }

    /// Reacquire after a probe without ever requesting another meridian flip.
    /// The caller owns the imaging train until this returns and handles failure.
    pub(crate) async fn recover_target(&mut self, ctx: &Flip<'_>) -> Result<(), String> {
        if self.config.max_retries > 0 && self.config.retry_delays_secs.is_empty() {
            return Err("Target recovery configuration error: retry_delays_secs is empty".into());
        }
        *self.original_recovery_filter.lock() = None;
        let mut problem = String::new();
        for attempt in 1..=self.config.max_retries + 1 {
            self.attempts_made = attempt;
            if self.is_canceled(ctx) {
                return Err("Recovery canceled".into());
            }
            let result = async {
                self.pause_guider(ctx).await?;
                self.confirm_tracking(ctx).await?;
                self.plate_solve_and_center(ctx).await?;
                if self.config.resume_guiding {
                    self.resume_guider(ctx).await?;
                }
                Ok(())
            }
            .await;
            match result {
                Ok(()) => return Ok(()),
                Err(e) => problem = e,
            }
            if attempt <= self.config.max_retries {
                let delay = self
                    .config
                    .retry_delays_secs
                    .get((attempt - 1) as usize)
                    .or_else(|| self.config.retry_delays_secs.last())
                    .copied()
                    .ok_or("Target recovery configuration error: retry_delays_secs is empty")?;
                self.warn_operator(ctx, format!("Target recovery attempt {attempt} failed: {problem}. Retrying in {delay:.0}s; light capture remains held."));
                let until = tokio::time::Instant::now() + std::time::Duration::from_secs_f64(delay);
                while tokio::time::Instant::now() < until {
                    if self.is_canceled(ctx) {
                        return Err("Recovery canceled".into());
                    }
                    tokio::time::sleep(std::time::Duration::from_millis(200)).await;
                }
            }
        }
        Err(problem)
    }
}
