//! Coarse focus from out-of-focus stars.
//!
//! Far from focus a star is a ring, the image of the telescope's pupil, and
//! the star detector finds nothing a sweep can fit. The ring's outer diameter
//! on the sensor is the defocus distance divided by the focal ratio, so it
//! grows in proportion to the distance from focus, in steps, on either side.
//! One ring cannot say which side focus is on, and how far the drawtube
//! travels per step depends on the focuser the motor turns, so a stated step
//! size is not trusted to steer by. A short probe move measures both: the
//! change in ring size gives the scale in pixels per step and the direction.
//! The focuser then moves to where the rings would close, checks there, and
//! hands over to the sweep.

use super::*;
use crate::device_ops::FocuserTravel;

/// Data key on a sweep that stopped at its first point because the stars
/// were rings: the [`RingReading`] there.
pub(crate) const AF_DEFOCUS_RINGS_KEY: &str = "af_defocus_rings";

/// The probe aims to change the ring size by this fraction.
const PROBE_RING_CHANGE: f64 = 0.25;
/// A probe whose ring size changed less is lengthened by [`PROBE_GROWTH`].
const MIN_RING_CHANGE_FRACTION: f64 = 0.08;
/// ... or less than this many pixels, which is within a ring's measurement.
const MIN_RING_CHANGE_PX: f64 = 6.0;
const PROBE_GROWTH: i32 = 4;
/// Probes taken before the ring size is given up as not changing.
const MAX_PROBES: u32 = 3;
/// Moves toward focus after the probe.
const MAX_MOVES: u32 = 5;
/// A newest reading is taken as across focus from the one before only when
/// that fits this much better. Three readings fit either way about as well;
/// a move on the same-side reading is checked by the next one, which a wrong
/// guess leaves far larger.
const CROSSING_MISFIT_RATIO: f64 = 0.5;
/// Furthest a move is trusted, in probe lengths: past it a small error in
/// the scale is a large error in the move.
const MAX_EXTRAPOLATION: f64 = 30.0;

/// The ring size the sweep's first point measured.
#[derive(Debug, Clone, Copy, PartialEq)]
pub(crate) struct RingReading {
    pub(crate) position: i32,
    pub(crate) diameter_px: f64,
}

impl RingReading {
    /// The sweep's result for a first point that showed rings.
    pub(crate) fn into_result(self) -> InstructionResult {
        let mut result = InstructionResult::failure(format!(
            "The stars are rings {:.0} px across at {}, too far out of focus to sweep",
            self.diameter_px, self.position
        ));
        result.data = Some(Box::new(self.to_data()));
        result
    }

    fn to_data(self) -> serde_json::Value {
        serde_json::json!({
            AF_DEFOCUS_RINGS_KEY: {
                "position": self.position,
                "diameter_px": self.diameter_px,
            }
        })
    }

    pub(crate) fn from_result(result: &InstructionResult) -> Option<Self> {
        let reading = result.data.as_ref()?.get(AF_DEFOCUS_RINGS_KEY)?;
        Some(Self {
            position: i32::try_from(reading.get("position")?.as_i64()?).ok()?,
            diameter_px: reading.get("diameter_px")?.as_f64()?,
        })
    }
}

/// The size of the out-of-focus rings in `frame`, in its pixels, when it
/// holds any.
pub(crate) async fn ring_size(frame: &ImageData) -> Option<f64> {
    rings_in_place_of_stars(frame, false).await
}

/// Of the stars detected in a frame with rings, the share that must lie on
/// the rings for them to be taken as knots of the rings. Not all: in a
/// crowded field overlapping rings blend, and the search leaves the blends
/// out.
const KNOT_SHARE: f64 = 0.4;
/// Rings a frame must hold for its detected stars to be taken as knots: a
/// focused field can hold a round galaxy or cluster or two, not several.
/// Taking a field for rings wrongly costs a probe frame or three: rings that
/// do not change with the focuser are not followed.
const MIN_RINGS_FOR_KNOTS: usize = 3;

/// The ring size in a sweep's first frame, when rings stand in for its
/// stars: when its stars could not be measured, or when most of what the
/// detector took for stars lies on the rings. Seeing and spider vanes break a
/// ring into knots that pass for stars, and their HFR says nothing about
/// focus.
pub(crate) async fn rings_in_place_of_stars(
    frame: &ImageData,
    stars_measured: bool,
) -> Option<f64> {
    let width = frame.width as usize;
    let height = frame.height as usize;
    let pixels = frame.data.clone();
    tokio::task::spawn_blocking(move || {
        let found = skotiq_imaging::find_defocus_rings(
            &pixels,
            width,
            height,
            &skotiq_imaging::RingSearchConfig::default(),
        );
        let diameter = found.diameter_px?;
        if !stars_measured {
            return Some(diameter);
        }
        if found.rings.len() < MIN_RINGS_FOR_KNOTS {
            return None;
        }
        let image = skotiq_imaging::ImageData::from_u16(width as u32, height as u32, 1, &pixels);
        let stars =
            skotiq_imaging::detect_stars(&image, &skotiq_imaging::StarDetectionConfig::default());
        let on_rings = stars
            .iter()
            .filter(|star| {
                found.rings.iter().any(|ring| {
                    let r = ((star.x - ring.x).powi(2) + (star.y - ring.y).powi(2)).sqrt();
                    r <= ring.outer_diameter_px / 2.0
                })
            })
            .count();
        (on_rings as f64 >= KNOT_SHARE * stars.len() as f64).then_some(diameter)
    })
    .await
    .ok()
    .flatten()
}

/// How coarse focus ended.
pub(crate) enum CoarseFocus {
    /// The focuser was moved near focus; the sweep goes around `position`.
    Moved { position: i32 },
    /// The rings did not lead to focus; the focuser is back where it was.
    NotFollowed,
    /// The run was canceled.
    Ended(InstructionResult),
}

/// What a look expects to see.
#[derive(Debug, Clone, Copy)]
enum Expect {
    /// Rings much like the last ones: a probe's short move from them.
    Rings,
    /// Focus, where the ring sizes put it.
    Focus,
}

/// What one frame showed.
#[derive(Debug, Clone, Copy)]
struct Look {
    diameter_px: Option<f64>,
    /// Enough stars measured for a sweep.
    stars: bool,
}

/// Why the rings did not lead to focus, as the operator reads it.
struct NotFollowed(String);

/// The pixels per step a stated step size predicts, from the focal ratio and
/// the size of a (binned) pixel.
pub(crate) fn predicted_px_per_step(step_um: f64, focal_ratio: f64, pixel_um: f64) -> Option<f64> {
    let scale = step_um / (focal_ratio * pixel_um);
    (scale.is_finite() && scale > 0.0).then_some(scale)
}

/// The first probe, in steps: a quarter of the ring size by the predicted
/// scale, or twice the sweep's span when nothing predicts it. At least one
/// sweep step.
pub(crate) fn first_probe_steps(
    config: &AutofocusConfig,
    predicted_px_per_step: Option<f64>,
    diameter_px: f64,
) -> i32 {
    let sweep_span = 2.0 * f64::from(config.steps_out) * f64::from(config.step_size);
    let probe = predicted_px_per_step
        .map(|scale| PROBE_RING_CHANGE * diameter_px / scale)
        .unwrap_or(2.0 * sweep_span);
    probe
        .round()
        .clamp(f64::from(config.step_size.max(1)), f64::from(i32::MAX / 4)) as i32
}

/// Focus as the ring sizes read so far place it: a straight line through
/// size against position, where the sizes on the far side of focus count as
/// negative, crosses zero at focus.
#[derive(Debug, Clone, Copy, PartialEq)]
pub(crate) struct RingFit {
    pub(crate) focus: f64,
    /// Ring growth, in pixels per step.
    pub(crate) px_per_step: f64,
    /// Sum of squared misfits, in square pixels.
    misfit: f64,
}

impl RingFit {
    /// The least-squares line through `(position, side × size)`.
    fn of(readings: &[(i32, f64)], sides: &[f64]) -> Option<Self> {
        let n = readings.len() as f64;
        let points: Vec<(f64, f64)> = readings
            .iter()
            .zip(sides)
            .map(|(&(position, size), side)| (f64::from(position), side * size))
            .collect();
        let mean_x = points.iter().map(|p| p.0).sum::<f64>() / n;
        let mean_y = points.iter().map(|p| p.1).sum::<f64>() / n;
        let sxx: f64 = points.iter().map(|p| (p.0 - mean_x).powi(2)).sum();
        let sxy: f64 = points.iter().map(|p| (p.0 - mean_x) * (p.1 - mean_y)).sum();
        if sxx <= 0.0 {
            return None;
        }
        let slope = sxy / sxx;
        if slope == 0.0 || !slope.is_finite() {
            return None;
        }
        let intercept = mean_y - slope * mean_x;
        let misfit = points
            .iter()
            .map(|p| (p.1 - intercept - slope * p.0).powi(2))
            .sum();
        Some(Self {
            focus: -intercept / slope,
            px_per_step: slope.abs(),
            misfit,
        })
    }

    /// The fit after the newest reading, which is on the same side of focus
    /// as the one before it or, if that fits clearly worse, across focus from
    /// it. `sides` gains the newest reading's side.
    pub(crate) fn after(readings: &[(i32, f64)], sides: &mut Vec<f64>) -> Option<Self> {
        // The probe's two readings come with their sides; without them there
        // is no side to carry on from.
        let last_side = *sides.last()?;
        let mut same = sides.clone();
        same.push(last_side);
        let mut across = sides.clone();
        across.push(-last_side);
        let (fit, chosen) = match (Self::of(readings, &same), Self::of(readings, &across)) {
            (Some(s), Some(a)) if a.misfit < CROSSING_MISFIT_RATIO * s.misfit => (a, across),
            (Some(s), _) => (s, same),
            (None, Some(a)) => (a, across),
            (None, None) => return None,
        };
        *sides = chosen;
        Some(fit)
    }
}

/// Coarse focus from the ring size `first`, read at the sweep's first point.
/// The focuser starts where the sweep left it; on anything but a move near
/// focus it goes back there. The operator is told either way.
pub(crate) async fn coarse_focus_from_rings(
    config: &AutofocusConfig,
    ctx: &InstructionContext,
    progress_callback: AutofocusProgressSink<'_>,
    pause: &crate::node::context::PauseGate,
    first: RingReading,
) -> CoarseFocus {
    let (camera_id, focuser_id) = match (ctx.camera_id(), ctx.focuser_id()) {
        (Ok(camera), Ok(focuser)) => (camera.to_string(), focuser.to_string()),
        _ => return CoarseFocus::NotFollowed,
    };
    let origin = match ctx.run.device_ops.focuser_get_position(&focuser_id).await {
        Ok(position) => position,
        Err(error) => {
            tracing::warn!("Coarse focus: focuser position unreadable ({error}); not used");
            return CoarseFocus::NotFollowed;
        }
    };
    let travel = ctx
        .run
        .device_ops
        .focuser_travel(&focuser_id)
        .await
        .ok()
        .flatten();
    let binning = autofocus_binning(config);
    let optics = Optics::of(ctx, &camera_id, binning).await;
    let stated_step_um = travel.and_then(|travel| travel.step_size_um);
    let predicted = stated_step_um.and_then(|step| optics.predict(step));

    let search = Search {
        config,
        ctx,
        progress_callback,
        pause,
        camera_id: &camera_id,
        focuser_id: &focuser_id,
        travel,
        binning,
        deadline: tokio::time::Instant::now()
            + Duration::from_secs_f64(config.max_duration_secs.max(1.0)),
    };
    let outcome = search.run(first, predicted).await;

    let ring = format!(
        "the stars were rings {:.0} px across at position {}, far out of focus",
        first.diameter_px, first.position
    );
    match outcome {
        Ok(Found {
            position,
            px_per_step,
        }) => {
            let measured_step_um = px_per_step.and_then(|scale| optics.step_um(scale));
            let step_note = match (measured_step_um, stated_step_um) {
                (Some(measured), Some(stated))
                    if measured / stated > 2.0 || stated / measured > 2.0 =>
                {
                    format!(
                        " The drawtube moved {measured:.2} µm per step; the focuser states \
                         {stated:.2} µm."
                    )
                }
                _ => String::new(),
            };
            tell(
                ctx,
                &format!(
                    "{ring}. Their size put focus near {position}, and the sweep starts \
                     there.{step_note}"
                ),
                serde_json::json!({
                    "rings_at": first.position,
                    "ring_diameter_px": first.diameter_px,
                    "moved_to": position,
                    "px_per_step": px_per_step,
                    "measured_step_um": measured_step_um,
                    "stated_step_um": stated_step_um,
                }),
            );
            CoarseFocus::Moved { position }
        }
        Err(Stop::Canceled(result)) => {
            if let Err(error) = restore_autofocus_origin(&focuser_id, ctx, origin, None).await {
                tracing::error!(
                    "Coarse focus canceled; the focuser could not return to {origin}: {error}"
                );
            }
            CoarseFocus::Ended(result)
        }
        Err(Stop::NotFollowed(NotFollowed(reason))) => {
            let restored = restore_autofocus_origin(&focuser_id, ctx, origin, None).await;
            let back = match restored {
                Ok(()) => format!("The focuser is back at {origin}"),
                Err(_) => "The focuser could not be returned to where it was".to_string(),
            };
            tell(
                ctx,
                &format!(
                    "{ring}, and their size did not lead to focus: {reason}. {back}, and the \
                     sweep runs as it would have."
                ),
                serde_json::json!({
                    "rings_at": first.position,
                    "ring_diameter_px": first.diameter_px,
                    "not_followed": reason,
                    "returned_to": restored.is_ok().then_some(origin),
                }),
            );
            CoarseFocus::NotFollowed
        }
    }
}

fn tell(ctx: &InstructionContext, problem: &str, details: serde_json::Value) {
    let mut details = details;
    if let Some(details) = details.as_object_mut() {
        details.insert("node_id".to_string(), serde_json::json!(ctx.node_id));
    }
    let continuation = crate::executor::coarse_focus_continuation(problem, details);
    tracing::warn!("{}", continuation.operator_message);
    let (decision, line) = continuation.split();
    ctx.run.emit_decision(decision);
    if let Some(event_tx) = &ctx.run.event_tx {
        // A send fails only when nothing listens, as in a run with no app.
        if event_tx.send(line.into_event()).is_err() {
            tracing::debug!("Coarse focus notice had no listener");
        }
    }
}

fn autofocus_binning(config: &AutofocusConfig) -> i32 {
    match config.binning {
        Binning::One => 1,
        Binning::Two => 2,
        Binning::Three => 3,
        Binning::Four => 4,
    }
}

/// The optics that turn a step into a ring size, as far as the run knows them.
struct Optics {
    focal_ratio: Option<f64>,
    /// Binned pixel, in micrometers.
    pixel_um: Option<f64>,
}

impl Optics {
    async fn of(ctx: &InstructionContext, camera_id: &str, binning: i32) -> Self {
        let identity = &ctx.run.identity;
        let focal_ratio = identity
            .telescope_focal_length_mm
            .zip(identity.telescope_aperture_mm)
            .map(|(focal_length, aperture)| focal_length / aperture)
            .filter(|ratio| ratio.is_finite() && *ratio > 0.0);
        let pixel_um = ctx
            .run
            .device_ops
            .camera_get_pixel_size_um(camera_id)
            .await
            .ok()
            .flatten()
            .map(|(x, _)| x * f64::from(binning))
            .filter(|pixel| pixel.is_finite() && *pixel > 0.0);
        Self {
            focal_ratio,
            pixel_um,
        }
    }

    fn predict(&self, step_um: f64) -> Option<f64> {
        predicted_px_per_step(step_um, self.focal_ratio?, self.pixel_um?)
    }

    /// The drawtube travel per step a measured scale means.
    fn step_um(&self, px_per_step: f64) -> Option<f64> {
        Some(px_per_step * self.focal_ratio? * self.pixel_um?)
    }
}

struct Found {
    position: i32,
    /// The measured scale; `None` when the probe itself reached focus.
    px_per_step: Option<f64>,
}

/// What the probe found.
enum Probe {
    /// The ring size at the probe's position.
    Sized { position: i32, diameter_px: f64 },
    /// Stars and no rings at the probe: focus is near it.
    AtFocus(i32),
}

enum Stop {
    Canceled(InstructionResult),
    NotFollowed(NotFollowed),
}

impl From<NotFollowed> for Stop {
    fn from(why: NotFollowed) -> Self {
        Self::NotFollowed(why)
    }
}

struct Search<'a> {
    config: &'a AutofocusConfig,
    ctx: &'a InstructionContext,
    progress_callback: AutofocusProgressSink<'a>,
    pause: &'a crate::node::context::PauseGate,
    camera_id: &'a str,
    focuser_id: &'a str,
    travel: Option<FocuserTravel>,
    binning: i32,
    deadline: tokio::time::Instant,
}

impl Search<'_> {
    async fn run(&self, first: RingReading, predicted: Option<f64>) -> Result<Found, Stop> {
        let (probe_position, probe_diameter) = match self.probe(first, predicted).await? {
            Probe::AtFocus(position) => {
                return Ok(Found {
                    position,
                    px_per_step: None,
                })
            }
            Probe::Sized {
                position,
                diameter_px,
            } => (position, diameter_px),
        };
        let half_sweep = f64::from(self.config.steps_out) * f64::from(self.config.step_size);
        let probe_length = f64::from((probe_position - first.position).abs());
        let mut readings = vec![
            (first.position, first.diameter_px),
            (probe_position, probe_diameter),
        ];
        let mut sides = vec![1.0, 1.0];
        let not_sized = || NotFollowed("their size gave no direction to focus".to_string());
        let mut fit = RingFit::of(&readings, &sides).ok_or_else(not_sized)?;
        for _ in 0..MAX_MOVES {
            let (last_position, last_diameter) = readings[readings.len() - 1];
            let distance = (fit.focus - f64::from(last_position)).abs();
            if distance > MAX_EXTRAPOLATION * probe_length {
                return Err(NotFollowed(format!(
                    "they put focus {distance:.0} steps away, too far to trust a \
                     {probe_length:.0}-step probe"
                ))
                .into());
            }
            let target = self.within_travel(fit.focus)?;
            let found = Found {
                position: target,
                px_per_step: Some(fit.px_per_step),
            };
            if distance <= half_sweep {
                return Ok(found);
            }
            let look = self.look(target, last_diameter, Expect::Focus).await?;
            let Some(diameter) = look.diameter_px else {
                // No rings where their size put focus: the sweep there finds
                // the stars, or fails as any sweep would.
                return Ok(found);
            };
            readings.push((target, diameter));
            fit = RingFit::after(&readings, &mut sides).ok_or_else(not_sized)?;
        }
        let (last_position, last_diameter) = readings[readings.len() - 1];
        Err(NotFollowed(format!(
            "after {MAX_MOVES} moves they were still {last_diameter:.0} px across at \
             {last_position}"
        ))
        .into())
    }

    /// A move from the first reading long enough to change the ring size.
    async fn probe(&self, first: RingReading, predicted: Option<f64>) -> Result<Probe, Stop> {
        let mut steps = first_probe_steps(self.config, predicted, first.diameter_px);
        let max = self.travel.map_or(i32::MAX, |travel| travel.max_position);
        for _ in 0..MAX_PROBES {
            let up = first.position.saturating_add(steps);
            let down = first.position.saturating_sub(steps);
            let position = if up <= max {
                up
            } else if down >= 0 {
                down
            } else {
                break;
            };
            let look = self
                .look(position, first.diameter_px, Expect::Rings)
                .await?;
            if look.stars && look.diameter_px.is_none() {
                return Ok(Probe::AtFocus(position));
            }
            let Some(diameter) = look.diameter_px else {
                return Err(NotFollowed(format!(
                    "a probe move to {position} lost them without showing stars"
                ))
                .into());
            };
            let change = diameter - first.diameter_px;
            if change.abs()
                >= (MIN_RING_CHANGE_FRACTION * first.diameter_px).max(MIN_RING_CHANGE_PX)
            {
                tracing::info!(
                    "Coarse focus: rings {:.1} px at {} and {:.1} px at {}: {:.4} px per step",
                    first.diameter_px,
                    first.position,
                    diameter,
                    position,
                    change.abs() / f64::from(position - first.position).abs()
                );
                return Ok(Probe::Sized {
                    position,
                    diameter_px: diameter,
                });
            }
            steps = steps.saturating_mul(PROBE_GROWTH);
        }
        Err(NotFollowed("their size did not change with the focuser's position".to_string()).into())
    }

    fn within_travel(&self, estimate: f64) -> Result<i32, Stop> {
        let max = self
            .travel
            .map_or(f64::from(i32::MAX), |travel| f64::from(travel.max_position));
        if !(0.0..=max).contains(&estimate) {
            return Err(NotFollowed(format!(
                "they put focus at {estimate:.0}, outside the focuser's travel"
            ))
            .into());
        }
        Ok(estimate.round() as i32)
    }

    /// Move to `position` and take one frame there.
    async fn look(&self, position: i32, diameter_px: f64, expect: Expect) -> Result<Look, Stop> {
        let ctx = self.ctx;
        if let Some(result) = ctx.check_canceled() {
            return Err(Stop::Canceled(result));
        }
        if self.pause.is_paused() && !self.pause.wait_while_paused(&ctx.cancellation_token).await {
            return Err(Stop::Canceled(InstructionResult::canceled(
                "Autofocus canceled while paused",
            )));
        }
        if tokio::time::Instant::now() > self.deadline {
            return Err(NotFollowed("the autofocus time limit ran out".to_string()).into());
        }
        if let Some(cb) = self.progress_callback {
            cb(
                5.0,
                &AutofocusProgress::MovingByRingSize {
                    diameter_px,
                    position,
                },
            );
        }
        if let Err(error) = ctx
            .run
            .device_ops
            .focuser_move_to(self.focuser_id, position)
            .await
        {
            return Err(NotFollowed(format!("the move to {position} failed ({error})")).into());
        }
        if let Err(error) =
            wait_for_focuser_idle(self.focuser_id, ctx, Duration::from_secs(300)).await
        {
            return Err(
                NotFollowed(format!("the move to {position} did not finish ({error})")).into(),
            );
        }
        if let Some(result) = wait_for_autofocus_settle(self.config, ctx).await {
            return Err(Stop::Canceled(result));
        }
        let frame = match take_frame(
            ctx,
            CaptureSite::AutofocusSample,
            crate::device_ops::ExposureRequest::new(self.camera_id, self.config.exposure_duration)
                .gain(self.config.gain)
                .offset(self.config.offset)
                .binning(self.binning, self.binning),
            &format!("on coarse focus at {position}"),
        )
        .await
        {
            Ok(frame) => frame,
            Err(FrameEnd::Failed(failure)) => {
                return Err(
                    NotFollowed(format!("the frame at {position} failed ({failure})")).into(),
                )
            }
            Err(FrameEnd::Canceled | FrameEnd::Stopped { .. }) => {
                return Err(Stop::Canceled(ctx.check_canceled().unwrap_or_else(|| {
                    InstructionResult::canceled("Operation canceled")
                })))
            }
        };
        let detected = ctx.run.device_ops.detected_stars(&frame).await;
        let measurement = calculate_hfr_with_crops(
            &frame,
            self.config.outer_crop_ratio,
            self.config.inner_crop_ratio,
            self.config.use_brightest_n_stars,
            detected.as_deref().map(Vec::as_slice),
        );
        let stars = measurement.star_count >= self.config.min_star_count.max(1)
            && measurement.hfr.is_some();
        let diameter_px = match expect {
            Expect::Rings => ring_size(&frame).await,
            // Near focus a few clumps of stars pass for rings: the frame is
            // read as the sweep's first point is, and its stars can say no.
            Expect::Focus => rings_in_place_of_stars(&frame, stars).await,
        };
        tracing::info!(
            "Coarse focus at {}: rings {:?} px, {} stars, HFR {:?}",
            position,
            diameter_px,
            measurement.star_count,
            measurement.hfr
        );
        Ok(Look { diameter_px, stars })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn config() -> AutofocusConfig {
        AutofocusConfig {
            step_size: 100,
            steps_out: 4,
            ..Default::default()
        }
    }

    /// The rig of 2026-12-16: 3.8 µm pixels at f/4.1, and the EAF's stated
    /// 8 µm a step against the 0.2 µm its focuser actually moved.
    #[test]
    fn the_stated_eaf_step_predicts_forty_times_the_measured_scale() {
        let stated = predicted_px_per_step(8.0, 1016.0 / 250.0, 3.8).unwrap();
        let measured = 256.0 / f64::from(69_970 - 50_000);
        assert!(
            (stated / measured - 40.0).abs() < 2.0,
            "{stated} vs {measured}"
        );
    }

    #[test]
    fn a_predicted_scale_sizes_the_probe_to_a_quarter_of_the_ring() {
        let probe = first_probe_steps(&config(), Some(0.0128), 256.0);
        assert!((probe - 5000).abs() <= 1, "{probe}");
    }

    #[test]
    fn without_a_scale_the_probe_is_twice_the_sweep() {
        assert_eq!(first_probe_steps(&config(), None, 256.0), 1600);
    }

    #[test]
    fn the_probe_is_never_shorter_than_a_sweep_step() {
        assert_eq!(first_probe_steps(&config(), Some(1000.0), 50.0), 100);
    }

    /// The simulator drive of 2026-12-17: the probe's sizes on a crowded
    /// field put the scale at twice the truth, and the first move stopped
    /// 2200 steps short of focus at 25075 with rings 57 px across. All three
    /// readings together put focus near it.
    #[test]
    fn three_readings_on_one_side_put_focus_past_the_short_move() {
        let readings = [(19_800, 162.0), (20_600, 120.1), (22_896, 57.2)];
        let mut sides = vec![1.0, 1.0];
        let fit = RingFit::after(&readings, &mut sides).unwrap();
        assert_eq!(sides, vec![1.0, 1.0, 1.0]);
        assert!((24_000.0..25_400.0).contains(&fit.focus), "{fit:?}");
    }

    /// A move that crossed focus reads rings on the far side; the line
    /// through the near-side sizes and the far-side one, negated, puts
    /// focus between them.
    #[test]
    fn a_move_across_focus_is_read_as_one() {
        // Focus at 10000, 0.02 px per step.
        let size = |position: i32| 0.02 * f64::from((position - 10_000).abs());
        let readings = [
            (2_000, size(2_000)),
            (3_000, size(3_000)),
            (13_000, size(13_000)),
        ];
        let mut sides = vec![1.0, 1.0];
        let fit = RingFit::after(&readings, &mut sides).unwrap();
        assert_eq!(sides, vec![1.0, 1.0, -1.0]);
        assert!((fit.focus - 10_000.0).abs() < 1.0, "{fit:?}");
        assert!((fit.px_per_step - 0.02).abs() < 1e-9);
    }

    #[test]
    fn two_readings_put_focus_where_their_line_closes() {
        let fit = RingFit::of(&[(50_000, 256.0), (55_000, 192.0)], &[1.0, 1.0]).unwrap();
        assert!((fit.focus - 70_000.0).abs() < 1.0, "{fit:?}");
        assert!(RingFit::of(&[(50_000, 256.0), (50_000, 250.0)], &[1.0, 1.0]).is_none());
    }

    #[test]
    fn a_reading_round_trips_through_the_result_data() {
        let reading = RingReading {
            position: 50_000,
            diameter_px: 247.5,
        };
        assert_eq!(
            RingReading::from_result(&reading.into_result()),
            Some(reading)
        );
        assert_eq!(
            RingReading::from_result(&InstructionResult::failure("no rings")),
            None
        );
    }
}
