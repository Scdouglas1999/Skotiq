//! Mount motion for three-point polar alignment: the slew to the pole region
//! (when the run does not start from the current pointing) and the RA-only
//! rotation between the three measurement points. Both wait for the mount to
//! settle and both stop the mount before returning on a cancel.

use super::{PolarAlignActivity, PolarAlignReport, PolarAlignStatus, PolarAlignStep};
use crate::device_ops::DeviceOps;
use crate::instructions::InstructionContext;
use std::sync::atomic::Ordering;
use std::time::{Duration, Instant};

/// Longest the mount gets to settle on a polar-alignment move before the run
/// stops it and fails.
pub const POLE_SLEW_TIMEOUT_SECS: u64 = 120;
/// Settle wait when the driver cannot report `slewing`.
pub const POLE_SLEW_SETTLE_SECS: u64 = 8;
/// How often a move is polled for `slewing`.
const SLEW_POLL: Duration = Duration::from_millis(500);
/// Mechanical settle after the mount reports it stopped, before the next
/// exposure.
const SLEW_SETTLE: Duration = Duration::from_secs(1);

/// How far from the true pole the pole-region target sits, in degrees: the
/// outer edge of the classic TPPA region, where the RA step still projects
/// half its length onto the sky (cos 60°).
pub const POLE_REGION_OFFSET_DEG: f64 = 30.0;

/// How far beside the meridian the pole-region target sits, in hours of hour
/// angle: enough that the first rotation step moves away from the meridian,
/// with room for the minutes the slew and the first frame take.
pub const POLE_REGION_MERIDIAN_MARGIN_HOURS: f64 = 0.25;

/// How a polar-alignment mount move ended.
pub enum SlewOutcome {
    /// The mount reached and settled on the target.
    Settled,
    /// The run was cancelled during the move (the mount was stopped).
    Cancelled,
}

/// The pole-region target `(ra_hours, dec_degrees)`, both of date.
///
/// Just beside the local meridian (high, little atmosphere), on the side the
/// rotation steps move away from: [`POLE_REGION_MERIDIAN_MARGIN_HOURS`] east
/// of it when the run rotates east (RA increasing), west when it rotates west.
/// On the meridian itself the first step in one direction crosses it and the
/// rotation guard refuses the run. Dec is [`POLE_REGION_OFFSET_DEG`] from the
/// celestial pole of the observer's hemisphere.
pub fn pole_region_target(lst_hours: f64, is_north: bool, rotate_east: bool) -> (f64, f64) {
    let ra_hours = if rotate_east {
        lst_hours + POLE_REGION_MERIDIAN_MARGIN_HOURS
    } else {
        lst_hours - POLE_REGION_MERIDIAN_MARGIN_HOURS
    }
    .rem_euclid(24.0);
    let dec_degrees = if is_north {
        90.0 - POLE_REGION_OFFSET_DEG
    } else {
        -90.0 + POLE_REGION_OFFSET_DEG
    };
    (ra_hours, dec_degrees)
}

fn cancelled(ctx: &InstructionContext) -> bool {
    ctx.cancellation_token.load(Ordering::Relaxed)
}

/// Slew to the pole region and wait until the mount settles.
pub async fn slew_to_pole_region(
    ctx: &InstructionContext,
    report: &dyn PolarAlignReport,
    mount_id: &str,
    is_north: bool,
    rotate_east: bool,
    longitude_deg: f64,
) -> Result<SlewOutcome, String> {
    use skotiq_astro_math::{julian_day, local_sidereal_time};

    let lst = local_sidereal_time(julian_day(&chrono::Utc::now()), longitude_deg);
    let (target_ra_h, target_dec) = pole_region_target(lst, is_north, rotate_east);

    report.status(PolarAlignStatus {
        activity: Some(PolarAlignActivity::Slewing),
        ..PolarAlignStatus::new(
            PolarAlignStep::SlewToPole,
            0,
            format!(
                "Slewing to pole region (RA {:.2}h, Dec {:.0}°)...",
                target_ra_h, target_dec
            ),
        )
    });

    if cancelled(ctx) {
        return Ok(SlewOutcome::Cancelled);
    }

    let device_ops = &*ctx.run.device_ops;
    // RA = local sidereal time is an hour angle of zero OF DATE; the slew
    // path takes J2000.
    let (slew_ra_h, slew_dec) = device_ops
        .mount_readback_to_j2000(mount_id, target_ra_h, target_dec)
        .await
        .map_err(|e| {
            format!(
                "Could not express the pole-region target for the mount: {}",
                e
            )
        })?;
    device_ops
        .mount_slew_to_coordinates(mount_id, slew_ra_h, slew_dec)
        .await
        .map_err(|e| format!("Failed to slew to pole region: {}", e))?;

    wait_for_slew_settle(
        ctx,
        report,
        PolarAlignStep::SlewToPole,
        mount_id,
        "reach the pole region",
    )
    .await
}

/// Wait until a commanded move settles.
///
/// A cancel seen while the mount moves stops the mount before this returns.
/// A driver that cannot report `slewing` gets a fixed settle instead. On the
/// timeout the mount is stopped and the run fails; the move is never reported
/// done early. `what` names the move in the error ("rotate to point 2").
async fn wait_for_slew_settle(
    ctx: &InstructionContext,
    report: &dyn PolarAlignReport,
    step: PolarAlignStep,
    mount_id: &str,
    what: &str,
) -> Result<SlewOutcome, String> {
    let device_ops = &*ctx.run.device_ops;
    let deadline = Instant::now() + Duration::from_secs(POLE_SLEW_TIMEOUT_SECS);
    loop {
        if cancelled(ctx) {
            if let Err(e) = device_ops.mount_abort_slew(mount_id).await {
                report.status(stop_refused(step, "Cancelled", &e.to_string()));
            }
            return Ok(SlewOutcome::Cancelled);
        }

        match device_ops.mount_is_slewing(mount_id).await {
            Ok(false) => break,
            Ok(true) => {}
            Err(e) => {
                tracing::warn!(
                    "mount_is_slewing failed ({}); using {}s fixed settle",
                    e,
                    POLE_SLEW_SETTLE_SECS
                );
                tokio::time::sleep(Duration::from_secs(POLE_SLEW_SETTLE_SECS)).await;
                break;
            }
        }

        if Instant::now() >= deadline {
            let abort = device_ops.mount_abort_slew(mount_id).await;
            return Err(match abort {
                Ok(()) => format!(
                    "Timed out after {}s waiting for the mount to {}",
                    POLE_SLEW_TIMEOUT_SECS, what
                ),
                Err(e) => format!(
                    "Timed out after {}s waiting for the mount to {}, and \
                     the mount did not accept the stop command ({}) — it may still be slewing",
                    POLE_SLEW_TIMEOUT_SECS, what, e
                ),
            });
        }

        tokio::time::sleep(SLEW_POLL).await;
    }

    tokio::time::sleep(SLEW_SETTLE).await;
    Ok(SlewOutcome::Settled)
}

/// The warning for a stop the mount refused while the run was ending: the run
/// is over, but the mount may still be moving.
fn stop_refused(step: PolarAlignStep, reason: &str, error: &str) -> PolarAlignStatus {
    let text = format!(
        "{reason}, but the mount did not accept the stop command ({error}). It may still \
         be slewing — stop it from the mount controls before starting another run."
    );
    tracing::error!("Polar alignment: {}", text);
    PolarAlignStatus {
        warning: true,
        ..PolarAlignStatus::new(step, 0, text)
    }
}

/// Where the next measurement point is, in the MOUNT's own frame: same mount
/// declination, mount RA offset by the step.
///
/// Before alignment the mount's idea of where it points and the plate-solved
/// truth differ by the very error being measured, so a target built from the
/// solved coordinates makes the mount correct that difference on the way: a
/// move in both axes, not a rotation about the polar axis.
///
/// `rotate_east` increases RA. RA wraps into `[0, 24)`.
pub fn rotation_step_target(
    mount_ra_hours: f64,
    mount_dec_degrees: f64,
    step_degrees: f64,
    rotate_east: bool,
) -> (f64, f64) {
    let step_hours = step_degrees / 15.0;
    let ra_hours = if rotate_east {
        mount_ra_hours + step_hours
    } else {
        mount_ra_hours - step_hours
    };
    (ra_hours.rem_euclid(24.0), mount_dec_degrees)
}

/// Fold an hour angle into `[-12, 12)` hours (negative = east of the meridian).
pub fn normalize_hour_angle(ha_hours: f64) -> f64 {
    (ha_hours + 12.0).rem_euclid(24.0) - 12.0
}

/// Would stepping from `ha_before` to `ha_after` (hours) carry the mount across
/// the meridian or the anti-meridian? Either is where a German equatorial
/// flips, a large move in both axes that ruins the single-axis geometry and
/// surprises an operator standing at the mount. The step is assumed shorter
/// than 12 h.
pub fn step_crosses_meridian(ha_before_hours: f64, ha_after_hours: f64) -> bool {
    let before = normalize_hour_angle(ha_before_hours);
    let after = normalize_hour_angle(ha_after_hours);
    if (before - after).abs() > 12.0 {
        return true;
    }
    (before < 0.0) != (after < 0.0) && before != after
}

/// Local sidereal time for the rotation guard: the mount's own report when the
/// driver offers one, otherwise computed from the clock and site longitude.
async fn sidereal_hours_for_rotation(
    device_ops: &dyn DeviceOps,
    mount_id: &str,
    observer_longitude_deg: f64,
) -> f64 {
    if let Ok(Some(lst)) = device_ops.mount_sidereal_time(mount_id).await {
        return lst.rem_euclid(24.0);
    }
    use skotiq_astro_math::{julian_day, local_sidereal_time};
    let jd = julian_day(&chrono::Utc::now());
    local_sidereal_time(jd, observer_longitude_deg).rem_euclid(24.0)
}

/// Rotate the mount about its polar axis by `step_degrees` for the next
/// measurement point and wait for it to settle.
///
/// The target is built in the mount's frame ([`rotation_step_target`]) at
/// `hold_dec_degrees`, the declination read before the first point, so the
/// three points share one small circle. A step that would cross the meridian
/// is refused.
#[allow(clippy::too_many_arguments)]
pub async fn rotate_for_next_point(
    ctx: &InstructionContext,
    report: &dyn PolarAlignReport,
    mount_id: &str,
    next_point: i32,
    step_degrees: f64,
    rotate_east: bool,
    observer_longitude_deg: f64,
    hold_dec_degrees: Option<f64>,
) -> Result<SlewOutcome, String> {
    let device_ops = &*ctx.run.device_ops;
    let (mount_ra_hours, mount_dec_degrees) = device_ops
        .mount_get_coordinates(mount_id)
        .await
        .map_err(|e| format!("Could not read the mount's position before rotating: {}", e))?;
    let (target_ra_hours, target_dec) = rotation_step_target(
        mount_ra_hours,
        hold_dec_degrees.unwrap_or(mount_dec_degrees),
        step_degrees,
        rotate_east,
    );

    let lst = sidereal_hours_for_rotation(device_ops, mount_id, observer_longitude_deg).await;
    let ha_before = normalize_hour_angle(lst - mount_ra_hours);
    let ha_after = normalize_hour_angle(lst - target_ra_hours);
    if step_crosses_meridian(ha_before, ha_after) {
        return Err(format!(
            "Rotating {} by {:.0}° from hour angle {:+.2}h would carry the mount across the \
             meridian, where a German equatorial flips and moves both axes. Choose the other \
             rotation direction or a smaller step.",
            if rotate_east { "east" } else { "west" },
            step_degrees,
            ha_before
        ));
    }

    tracing::info!(
        "Polar alignment point {}: rotating {} {:.1}° in RA in the mount's frame \
         (mount RA {:.4}h -> {:.4}h, Dec {:.4}° held from the first point, mount now \
         reads Dec {:.4}°, HA {:+.2}h -> {:+.2}h)",
        next_point,
        if rotate_east { "east" } else { "west" },
        step_degrees,
        mount_ra_hours,
        target_ra_hours,
        target_dec,
        mount_dec_degrees,
        ha_before,
        ha_after
    );

    // The target is in the mount's frame and the slew path takes J2000 and
    // precesses it on the way out; handing it the mount-frame numbers would
    // precess them twice.
    let (slew_ra_hours, slew_dec) = device_ops
        .mount_readback_to_j2000(mount_id, target_ra_hours, target_dec)
        .await
        .map_err(|e| format!("Could not express the rotation target for the mount: {}", e))?;

    if cancelled(ctx) {
        return Ok(SlewOutcome::Cancelled);
    }

    device_ops
        .mount_slew_to_coordinates(mount_id, slew_ra_hours, slew_dec)
        .await
        .map_err(|e| format!("Failed to rotate to point {}: {}", next_point, e))?;

    wait_for_slew_settle(
        ctx,
        report,
        PolarAlignStep::Rotate,
        mount_id,
        &format!("rotate to point {}", next_point),
    )
    .await
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The rotation between measurement points is a step about the polar axis in
    /// the MOUNT's frame: mount RA moves by the step, mount Dec does not move at
    /// all. Nothing about the plate solution enters the target — that is what made
    /// the rig swing toward the pole in two axes instead of stepping in RA.
    #[test]
    fn rotation_step_holds_mount_dec_and_steps_mount_ra_only() {
        let (ra, dec) = rotation_step_target(2.0, 61.2259, 10.0, true);
        assert!(
            (ra - (2.0 + 10.0 / 15.0)).abs() < 1e-12,
            "east step adds 10°/15 h: {ra}"
        );
        assert_eq!(dec, 61.2259, "declination must be exactly the mount's own");

        let (ra, dec) = rotation_step_target(2.0, 61.2259, 10.0, false);
        assert!(
            (ra - (2.0 - 10.0 / 15.0)).abs() < 1e-12,
            "west step subtracts: {ra}"
        );
        assert_eq!(dec, 61.2259);
    }

    #[test]
    fn rotation_step_wraps_ra_into_a_day() {
        let (ra, _) = rotation_step_target(23.8, 50.0, 10.0, true);
        assert!(
            (ra - (23.8 + 10.0 / 15.0 - 24.0)).abs() < 1e-12,
            "wraps past 24h: {ra}"
        );
        let (ra, _) = rotation_step_target(0.2, 50.0, 10.0, false);
        assert!(
            (ra - (0.2 - 10.0 / 15.0 + 24.0)).abs() < 1e-12,
            "wraps below 0h: {ra}"
        );
    }

    #[test]
    fn hour_angle_normalizes_into_half_open_half_day() {
        assert_eq!(normalize_hour_angle(0.0), 0.0);
        assert!((normalize_hour_angle(13.0) - (-11.0)).abs() < 1e-12);
        assert!((normalize_hour_angle(-13.0) - 11.0).abs() < 1e-12);
        assert!((normalize_hour_angle(25.5) - 1.5).abs() < 1e-12);
        assert_eq!(normalize_hour_angle(12.0), -12.0);
    }

    /// A German equatorial flips at the meridian and at the anti-meridian; a step
    /// that lands on the other side of either is refused rather than performed,
    /// because the flip is a two-axis move that neither the geometry nor the
    /// operator standing beside the mount wants.
    #[test]
    fn meridian_guard_flags_crossings_and_only_crossings() {
        // East of the meridian stepping further east: fine.
        assert!(!step_crosses_meridian(-4.3, -4.97));
        // Stepping across the meridian itself.
        assert!(step_crosses_meridian(-0.3, 0.37));
        assert!(step_crosses_meridian(0.3, -0.37));
        // Stepping across the anti-meridian (below the pole), both directions.
        assert!(step_crosses_meridian(11.8, -11.53));
        assert!(step_crosses_meridian(-11.8, 11.53));
        // Same side, near but not over either boundary.
        assert!(!step_crosses_meridian(11.0, 11.6));
        assert!(!step_crosses_meridian(-11.6, -11.0));
        // No motion is not a crossing.
        assert!(!step_crosses_meridian(0.0, 0.0));
    }

    /// The pole-region slew target sits just beside the meridian on the side the
    /// rotation moves away from, and `POLE_REGION_OFFSET_DEG` from the pole
    /// toward the equator, with the correct sign per hemisphere.
    #[test]
    fn pole_region_target_beside_meridian_and_offset_from_pole() {
        let m = POLE_REGION_MERIDIAN_MARGIN_HOURS;
        // Rotating east lowers the hour angle, so it starts east of the meridian
        // (RA above LST); rotating west starts west of it.
        let (ra_e, dec) = pole_region_target(6.5, true, true);
        assert!(
            (ra_e - (6.5 + m)).abs() < 1e-9,
            "east run starts at HA -margin"
        );
        let (ra_w, _) = pole_region_target(6.5, true, false);
        assert!(
            (ra_w - (6.5 - m)).abs() < 1e-9,
            "west run starts at HA +margin"
        );
        assert!(
            (dec - (90.0 - POLE_REGION_OFFSET_DEG)).abs() < 1e-9,
            "north dec should be 90 - offset, got {dec}"
        );

        // Two default steps from either start never cross the meridian.
        for rotate_east in [true, false] {
            let (ra, _) = pole_region_target(6.5, true, rotate_east);
            let step = if rotate_east {
                15.0 / 15.0
            } else {
                -15.0 / 15.0
            };
            let ha0 = normalize_hour_angle(6.5 - ra);
            let ha2 = normalize_hour_angle(6.5 - (ra + 2.0 * step));
            assert!(!step_crosses_meridian(ha0, ha2), "east={rotate_east}");
        }

        let (_, dec_s) = pole_region_target(6.5, false, true);
        assert!(
            (dec_s - (-90.0 + POLE_REGION_OFFSET_DEG)).abs() < 1e-9,
            "south dec should be -90 + offset, got {dec_s}"
        );

        // RA wraps into [0, 24) both above 24 and below 0.
        assert!((pole_region_target(25.0, true, false).0 - (1.0 - m)).abs() < 1e-9);
        assert!((pole_region_target(-1.0, true, true).0 - (23.0 + m)).abs() < 1e-9);

        // The offset keeps the target within the ≈30° pole region but off the
        // degenerate pole itself.
        let (_, dec_n) = pole_region_target(0.0, true, true);
        assert!(
            (60.0..90.0).contains(&dec_n),
            "north dec in pole region: {dec_n}"
        );
    }
}
