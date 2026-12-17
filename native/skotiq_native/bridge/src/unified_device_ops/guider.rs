use super::{sequencer_error, UnifiedDeviceOps};
use crate::guider::Guider;
use async_trait::async_trait;
use skotiq_sequencer::{DeviceError, DeviceResult, GuiderOps, GuidingCalibration, GuidingStatus};

/// The rig's guider, or the sequencer's "no guider" when the profile names
/// none and none is connected.
async fn active_guider() -> DeviceResult<Guider> {
    Guider::active()
        .await
        .map_err(|e| DeviceError::from(e.to_string()))?
        .ok_or(DeviceError::NO_GUIDER)
}

#[async_trait]
impl GuiderOps for UnifiedDeviceOps {
    async fn guider_dither(
        &self,
        pixels: f64,
        settle_pixels: f64,
        settle_time: f64,
        settle_timeout: f64,
        ra_only: bool,
    ) -> DeviceResult<()> {
        tracing::info!(
            "Dithering {} pixels (settle: <{}px held for {}s, giving up after {}s)",
            pixels,
            settle_pixels,
            settle_time,
            settle_timeout
        );
        active_guider()
            .await?
            .dither(pixels, ra_only, settle_pixels, settle_time, settle_timeout)
            .await
            .map_err(sequencer_error(skotiq_sequencer::DeviceKind::Guider))
    }

    async fn guider_get_status(&self) -> DeviceResult<GuidingStatus> {
        let guider = active_guider().await?;
        let status = guider
            .status()
            .await
            .map_err(sequencer_error(skotiq_sequencer::DeviceKind::Guider))?;
        let shown_rms = guider.shown_rms().await;
        Ok(GuidingStatus {
            is_guiding: status.state == crate::guider::GuiderActivity::Guiding,
            stop_reason: crate::guider::stop_reason::current(),
            rms_ra: status.rms_ra,
            rms_dec: status.rms_dec,
            rms_total: status.rms_total,
            pixel_scale: status.pixel_scale,
            shown_rms,
        })
    }

    async fn guider_is_active(&self) -> DeviceResult<bool> {
        let status = active_guider()
            .await?
            .status()
            .await
            .map_err(sequencer_error(skotiq_sequencer::DeviceKind::Guider))?;
        Ok(status.state.may_move_mount())
    }

    async fn guider_get_calibration(&self) -> DeviceResult<GuidingCalibration> {
        let calib = active_guider()
            .await?
            .calibration()
            .await
            .map_err(sequencer_error(skotiq_sequencer::DeviceKind::Guider))?;
        Ok(GuidingCalibration {
            is_calibrated: calib.is_calibrated,
            ra_angle_deg: calib.ra_angle,
            dec_angle_deg: calib.dec_angle,
        })
    }

    async fn guider_start(
        &self,
        settle_pixels: f64,
        settle_time: f64,
        settle_timeout: f64,
    ) -> DeviceResult<skotiq_sequencer::GuiderStart> {
        tracing::info!("Starting guiding");
        active_guider()
            .await?
            .start(settle_pixels, settle_time, settle_timeout)
            .await
            .map_err(sequencer_error(skotiq_sequencer::DeviceKind::Guider))
    }

    async fn guider_select_fresh_star(&self) -> DeviceResult<()> {
        active_guider()
            .await?
            .select_fresh_star(None)
            .await
            .map_err(|e| e.to_string().into())
    }

    async fn guider_select_fresh_star_above(
        &self,
        floor: skotiq_sequencer::GuideStarFloor,
    ) -> DeviceResult<()> {
        active_guider()
            .await?
            .select_fresh_star(Some(floor))
            .await
            .map_err(|e| e.to_string().into())
    }

    async fn guider_guide_trends(
        &self,
    ) -> DeviceResult<Option<skotiq_sequencer::guide_insights::GuideTrendsSnapshot>> {
        Ok(active_guider().await?.guide_trends())
    }

    async fn guider_star_quality(
        &self,
    ) -> DeviceResult<Option<skotiq_sequencer::GuideStarQuality>> {
        let status = active_guider()
            .await?
            .status()
            .await
            .map_err(sequencer_error(skotiq_sequencer::DeviceKind::Guider))?;
        Ok((status.snr > 0.0 && status.star_mass > 0.0).then_some(
            skotiq_sequencer::GuideStarQuality {
                snr: status.snr,
                star_mass: status.star_mass,
            },
        ))
    }

    async fn guider_stop(&self) -> DeviceResult<()> {
        tracing::info!("Stopping guiding");
        active_guider()
            .await?
            .stop()
            .await
            .map_err(sequencer_error(skotiq_sequencer::DeviceKind::Guider))
    }

    async fn guider_note_stop_reason(&self, reason: Option<skotiq_sequencer::GuidingStopReason>) {
        crate::guider::stop_reason::set(reason);
    }

    async fn guider_withdraw_stop_reason(&self, reason: skotiq_sequencer::GuidingStopReason) {
        crate::guider::stop_reason::withdraw(reason);
    }

    async fn guider_run_ended(&self) {
        crate::guider::stop_reason::run_ended();
    }

    async fn guider_trace_between(
        &self,
        from_unix_ms: i64,
        to_unix_ms: i64,
    ) -> Vec<skotiq_sequencer::quality::GuideTraceStep> {
        let Ok(guider) = active_guider().await else {
            return Vec::new();
        };
        guider
            .trace_between(from_unix_ms, to_unix_ms)
            .await
            .into_iter()
            .map(|s| skotiq_sequencer::quality::GuideTraceStep {
                at_unix_ms: s.at_unix_ms,
                ra_px: s.ra_px,
                dec_px: s.dec_px,
            })
            .collect()
    }
}
