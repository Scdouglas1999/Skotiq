//! The three-point polar alignment run: optional slew to the pole region,
//! three measurement points separated by an RA rotation, the axis fit, then
//! the adjustment loop that reports the live error until it holds below the
//! threshold or the run is stopped.

use super::math::{self, AlignmentPoint, CameraAttitude};
use super::motion::{rotate_for_next_point, slew_to_pole_region, SlewOutcome};
use super::solve::{
    adjustment_binning, adjustment_solve_hint, polar_solve_downsample, read_polar_solve_hint,
};
use super::{
    polar_mid_exposure, FramePreview, PolarAlignActivity, PolarAlignConfig, PolarAlignReport,
    PolarAlignResult, PolarAlignStatus, PolarAlignStep,
};
use crate::device_ops::{ExposureRequest, FrameSolve, ImageData, PlateSolveResult};
use crate::instructions::{
    take_frame, CaptureSite, FrameEnd, InstructionContext, InstructionResult,
};
use crate::wizard::{
    NoopProgressReporter, NullCheckpointSink, Wizard, WizardExecutor, WizardProgressReporter,
    WizardRunStatus, WizardStepOutcome,
};
use std::sync::atomic::Ordering;
use std::time::Duration;

/// Above this the fitted axis says more about the measurement than the mount.
///
/// The unit is degrees of axis movement per arcminute of error in one of the
/// three points. A 15° step measures at about 0.50, a 10° step at 1.13 and a
/// 30° step at 0.13 (pinned by
/// `a_short_arc_multiplies_one_points_error_into_the_axis`), so this sits just
/// above the 15° step.
const MAX_TRUSTWORTHY_AXIS_SENSITIVITY: f64 = 0.6;

/// How long the operator gets to turn the mount by hand between points,
/// unless they say sooner that the rotation is done.
const MANUAL_ROTATION_WAIT: Duration = Duration::from_secs(15);

/// The operator's word that the hand rotation is done.
static MANUAL_ROTATION_DONE: tokio::sync::Notify = tokio::sync::Notify::const_new();

/// The operator has turned the mount by hand: a run waiting for the
/// rotation goes on to the next point now. A word given while no run waits
/// is not kept for a later rotation.
pub fn manual_rotation_done() {
    MANUAL_ROTATION_DONE.notify_waiters();
}

/// Wait out a hand rotation: `bound`, or until the operator says it is done.
async fn wait_for_manual_rotation(bound: Duration) {
    let done = MANUAL_ROTATION_DONE.notified();
    tokio::pin!(done);
    tokio::select! {
        _ = tokio::time::sleep(bound) => {}
        _ = &mut done => {}
    }
}

/// Pause after a failed adjustment frame before the next one.
const FAILURE_RETRY_PAUSE: Duration = Duration::from_secs(2);

/// Consecutive failed adjustment frames that end the run.
const MAX_ADJUSTMENT_FAILURES: i32 = 5;

/// How long the error has to stay at or under the threshold to complete.
const AUTO_COMPLETE_HOLD_SECS: u64 = 3;

#[derive(Clone, serde::Serialize, serde::Deserialize)]
enum Stage {
    SlewToStart,
    /// Points 1..=3.
    MeasurePoint(u8),
    Adjustment,
}

struct ThreePointRun<'a> {
    config: &'a PolarAlignConfig,
    report: &'a dyn PolarAlignReport,
    mount_id: String,
    camera_id: String,
    latitude: f64,
    longitude: f64,
    binning: i32,
    /// The declination every rotation step holds, read once before the first
    /// point: the three points must share one small circle, and re-reading it
    /// per step feeds each step's pointing error into the next.
    hold_dec_degrees: Option<f64>,
    points: Vec<AlignmentPoint>,
    terminal: Option<InstructionResult>,
    /// What a cancel says: "Cancelled by user" while measuring, "Stopped"
    /// once adjusting.
    stop_words: &'static str,
    /// The adjustment frame in flight, from 1; 0 while measuring.
    iteration: u32,
    /// When the last adjustment frame solved.
    last_solved: Option<chrono::DateTime<chrono::Utc>>,
}

/// Where in the run a frame is taken: a measurement point, or an adjustment
/// frame.
#[derive(Clone, Copy)]
enum FrameOf {
    Point(u8),
    Adjustment(u32),
}

impl FrameOf {
    fn step(self, measuring: PolarAlignStep) -> PolarAlignStep {
        match self {
            Self::Point(_) => measuring,
            Self::Adjustment(_) => PolarAlignStep::Adjust,
        }
    }

    fn point(self) -> i32 {
        match self {
            Self::Point(point) => i32::from(point),
            Self::Adjustment(_) => 0,
        }
    }
}

impl std::fmt::Display for FrameOf {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Point(point) => write!(f, "point {point}/3"),
            Self::Adjustment(frame) => write!(f, "frame {frame}"),
        }
    }
}

#[async_trait::async_trait]
impl Wizard for ThreePointRun<'_> {
    type StepKey = Stage;
    type Outcome = InstructionResult;

    fn name(&self) -> &'static str {
        "Polar Alignment"
    }

    fn checkpoint_key(&self) -> &'static str {
        "polar_alignment"
    }

    fn plan_steps(&self, _resume_idx: usize) -> Vec<Stage> {
        let mut plan = Vec::new();
        if !self.config.start_from_current {
            plan.push(Stage::SlewToStart);
        }
        plan.extend([1, 2, 3].map(Stage::MeasurePoint));
        plan.push(Stage::Adjustment);
        plan
    }

    fn describe_step(&self, step: &Stage, _idx: usize) -> String {
        match step {
            Stage::SlewToStart => "Slewing to the pole region".to_string(),
            Stage::MeasurePoint(point) => format!("Measuring point {point}/3"),
            Stage::Adjustment => "Adjustment phase".to_string(),
        }
    }

    async fn execute_step(
        &mut self,
        ctx: &InstructionContext,
        step: Stage,
        _idx: usize,
        _progress: &dyn WizardProgressReporter,
    ) -> WizardStepOutcome<Stage> {
        let ended = match step {
            Stage::SlewToStart => self.slew_to_start(ctx).await,
            Stage::MeasurePoint(point) => self.measure_point(ctx, point).await,
            Stage::Adjustment => self.adjust(ctx).await,
        };
        match ended {
            Ok(StageEnd::Next) => WizardStepOutcome::Completed,
            Ok(StageEnd::Done) => WizardStepOutcome::Done,
            Ok(StageEnd::Cancelled) => WizardStepOutcome::Cancelled,
            Err(message) => WizardStepOutcome::Failed(message),
        }
    }

    fn finalize(self, status: WizardRunStatus) -> InstructionResult {
        if let Some(result) = self.terminal {
            return result;
        }
        match status {
            WizardRunStatus::Completed => InstructionResult::success(),
            WizardRunStatus::Cancelled => {
                self.report.status(PolarAlignStatus::new(
                    PolarAlignStep::Stopped,
                    0,
                    self.stop_words,
                ));
                InstructionResult::cancelled(self.stop_words)
            }
            WizardRunStatus::Failed(message) => InstructionResult::failure(message),
        }
    }
}

enum StageEnd {
    Next,
    Done,
    Cancelled,
}

impl ThreePointRun<'_> {
    fn status(
        &self,
        step: PolarAlignStep,
        point: i32,
        text: impl Into<String>,
    ) -> PolarAlignStatus {
        PolarAlignStatus {
            iteration: self.iteration,
            last_solved: self.last_solved,
            ..PolarAlignStatus::new(step, point, text)
        }
    }

    fn say(&self, step: PolarAlignStep, point: i32, text: impl Into<String>) {
        self.report.status(self.status(step, point, text));
    }

    /// A status saying what the rig is doing from now, and for how long it
    /// is meant to.
    fn doing(
        &self,
        step: PolarAlignStep,
        point: i32,
        activity: PolarAlignActivity,
        duration_secs: Option<f64>,
        text: impl Into<String>,
    ) {
        self.report.status(PolarAlignStatus {
            activity: Some(activity),
            duration_secs,
            ..self.status(step, point, text)
        });
    }

    fn cancelled(ctx: &InstructionContext) -> bool {
        ctx.cancellation_token.load(Ordering::Relaxed)
    }

    async fn slew_to_start(&mut self, ctx: &InstructionContext) -> Result<StageEnd, String> {
        match slew_to_pole_region(
            ctx,
            self.report,
            &self.mount_id,
            self.config.is_north,
            self.config.rotate_east,
            self.longitude,
        )
        .await?
        {
            SlewOutcome::Settled => Ok(StageEnd::Next),
            SlewOutcome::Cancelled => Ok(StageEnd::Cancelled),
        }
    }

    /// A frame at `site` with the run's camera retries; `Ok(None)` when the
    /// run was stopped while it was taken. Says the camera is exposing, and
    /// once the exposure time has passed without the frame, downloading.
    async fn capture(
        &self,
        ctx: &InstructionContext,
        frame: FrameOf,
        site: CaptureSite,
        binning: i32,
        what: &str,
    ) -> Result<Option<ImageData>, String> {
        let exposure_secs = self.config.exposure_time.max(0.0);
        let (step, point) = (frame.step(PolarAlignStep::Capture), frame.point());
        self.doing(
            step,
            point,
            PolarAlignActivity::Exposing,
            Some(exposure_secs),
            format!("Exposing {frame} ({exposure_secs:.0} s)..."),
        );
        let request = ExposureRequest::new(&self.camera_id, self.config.exposure_time)
            .gain(self.config.gain)
            .offset(self.config.offset)
            .binning(binning, binning);
        let taken = take_frame(ctx, site, request, what);
        tokio::pin!(taken);
        let taken = tokio::select! {
            biased;
            taken = &mut taken => taken,
            () = tokio::time::sleep(Duration::from_secs_f64(exposure_secs)) => {
                self.doing(
                    step,
                    point,
                    PolarAlignActivity::Downloading,
                    None,
                    format!("Downloading {frame}..."),
                );
                taken.await
            }
        };
        match taken {
            Ok(image) => Ok(Some(image)),
            Err(FrameEnd::Stopped { .. } | FrameEnd::Cancelled) => Ok(None),
            Err(FrameEnd::Failed(failure)) => Err(failure.into_error().to_string()),
        }
    }

    /// Plate solve `image`, saying so with the solver's name.
    async fn solve(
        &self,
        ctx: &InstructionContext,
        frame: FrameOf,
        what: &str,
        image: &ImageData,
        binning: i32,
        position: Option<crate::device_ops::SolveCone>,
    ) -> Result<PlateSolveResult, String> {
        let solver = ctx.run.device_ops.plate_solver_name();
        let text = match &solver {
            Some(name) => format!("Plate solving {frame} with {name}..."),
            None => format!("Plate solving {frame}..."),
        };
        self.report.status(PolarAlignStatus {
            activity: Some(PolarAlignActivity::Solving),
            solver,
            ..self.status(frame.step(PolarAlignStep::Solve), frame.point(), text)
        });
        ctx.run
            .device_ops
            .plate_solve_frame(FrameSolve {
                what,
                image,
                camera_id: &self.camera_id,
                binning,
                position,
                downsample: polar_solve_downsample(image.width, image.height, binning),
                timeout_secs: self.config.solve_timeout,
            })
            .await
            .map_err(|e| e.to_string())
    }

    async fn measure_point(
        &mut self,
        ctx: &InstructionContext,
        point: u8,
    ) -> Result<StageEnd, String> {
        let device_ops = &*ctx.run.device_ops;
        let p = i32::from(point);
        if point == 1 {
            self.hold_dec_degrees = match device_ops.mount_get_coordinates(&self.mount_id).await {
                Ok((_, dec)) => Some(dec),
                Err(e) => {
                    tracing::warn!(
                        "Polar alignment: could not read the mount declination to hold across \
                         the rotation steps ({}); each step will hold whatever it reads",
                        e
                    );
                    None
                }
            };
        }
        if Self::cancelled(ctx) {
            return Ok(StageEnd::Cancelled);
        }

        let taken_at = polar_mid_exposure(chrono::Utc::now(), self.config.exposure_time);
        let Some(image) = self
            .capture(
                ctx,
                FrameOf::Point(point),
                CaptureSite::PolarAlignMeasure,
                self.binning,
                &format!("on polar alignment point {point}"),
            )
            .await
            .map_err(|e| format!("Failed to capture: {e}"))?
        else {
            return Ok(StageEnd::Cancelled);
        };

        // Where the declination axis was for this frame; the fit takes a move
        // between points out instead of reading it as misalignment.
        let mount_dec_degrees = match device_ops.mount_get_coordinates(&self.mount_id).await {
            Ok((_, dec)) => Some(dec),
            Err(e) => {
                tracing::warn!(
                    "Polar alignment point {}: could not read the mount declination ({}); \
                     the fit assumes it did not move",
                    point,
                    e
                );
                None
            }
        };

        if Self::cancelled(ctx) {
            return Ok(StageEnd::Cancelled);
        }

        let preview = FramePreview::of(&image).await;
        if let Some(preview) = &preview {
            preview.emit_to(self.report, None, None, p, "measuring");
        }

        let hint = read_polar_solve_hint(device_ops, &self.mount_id).await;
        let solved = self
            .solve(
                ctx,
                FrameOf::Point(point),
                &format!("point {point}"),
                &image,
                self.binning,
                hint,
            )
            .await?;

        self.points.push(AlignmentPoint {
            ra_degrees: solved.ra_degrees,
            dec_degrees: solved.dec_degrees,
            taken_at,
            mount_dec_degrees,
        });
        tracing::info!(
            "Point {} solved: RA={:.4}°, Dec={:.4}° at {} (mount Dec {})",
            point,
            solved.ra_degrees,
            solved.dec_degrees,
            taken_at.to_rfc3339(),
            mount_dec_degrees
                .map(|d| format!("{d:.4}°"))
                .unwrap_or_else(|| "unknown".to_string())
        );
        if let Some(preview) = &preview {
            preview.emit_to(
                self.report,
                Some(solved.ra_degrees),
                Some(solved.dec_degrees),
                p,
                "measuring",
            );
        }

        if point == 3 {
            return Ok(StageEnd::Next);
        }
        if self.config.manual_rotation {
            self.doing(
                PolarAlignStep::RotateByHand,
                p,
                PolarAlignActivity::RotatingByHand,
                Some(MANUAL_ROTATION_WAIT.as_secs_f64()),
                format!("Rotate mount {}° and wait...", self.config.step_size as i32),
            );
            wait_for_manual_rotation(MANUAL_ROTATION_WAIT).await;
            return Ok(StageEnd::Next);
        }
        self.doing(
            PolarAlignStep::Rotate,
            p,
            PolarAlignActivity::Slewing,
            None,
            format!("Slewing to point {}...", point + 1),
        );
        match rotate_for_next_point(
            ctx,
            self.report,
            &self.mount_id,
            p + 1,
            self.config.step_size,
            self.config.rotate_east,
            self.longitude,
            self.hold_dec_degrees,
        )
        .await?
        {
            SlewOutcome::Settled => Ok(StageEnd::Next),
            SlewOutcome::Cancelled => Ok(StageEnd::Cancelled),
        }
    }

    /// The axis from the three points, checked against the pole.
    async fn fit_axis(&self, ctx: &InstructionContext) -> Result<math::MountAxisFit, String> {
        self.doing(
            PolarAlignStep::Calculate,
            3,
            PolarAlignActivity::Calculating,
            None,
            "Calculating polar alignment error...",
        );
        // The simulator renders a sky without an atmosphere: correcting its
        // frames for refraction would report about a minute of error on a
        // perfectly aligned simulated mount.
        let simulated_sky = ctx.run.device_ops.mount_is_simulated(&self.mount_id).await;
        let refraction_site = (!simulated_sky).then_some((self.latitude, self.longitude));
        let mount_axis = math::fit_mount_axis(&self.points, self.config.is_north, refraction_site)
            .ok_or_else(|| {
                "The three measurement points do not describe a rotation. The mount did not \
                 turn between them, or the same frame was solved three times."
                    .to_string()
            })?;
        let fit = mount_axis.fit;
        let (center_ra, center_dec) = mount_axis.axis_j2000_at(mount_axis.at);
        tracing::info!(
            "Rotation center: RA={:.4}°, Dec={:.4}° J2000 (of date RA={:.4}°, Dec={:.4}°; circle \
             radius {:.2}°, arc {:.1}°, one arcmin of error in one point moves this axis {:.2}°)",
            center_ra,
            center_dec,
            fit.ra_degrees,
            fit.dec_degrees,
            fit.radius_degrees,
            fit.arc_degrees,
            fit.axis_degrees_per_arcmin
        );
        let step_size = self.config.step_size;
        if fit.axis_degrees_per_arcmin > MAX_TRUSTWORTHY_AXIS_SENSITIVITY {
            tracing::warn!(
                "Polar alignment measured over only {:.1}° of arc ({:.0}° steps). At that lever \
                 arm one arcminute of error in one point moves the fitted axis {:.2}°, so the \
                 reported error is dominated by measurement noise. Use a larger step size.",
                fit.arc_degrees,
                step_size,
                fit.axis_degrees_per_arcmin
            );
        }

        let pole_dec = if self.config.is_north { 90.0 } else { -90.0 };
        let dec_diff = (center_dec - pole_dec).abs();
        if dec_diff > 15.0 {
            let message = format!(
                "The measured rotation axis (Dec={:.2}°) is {:.1}° from the celestial pole \
                (Dec={:.0}°) — far more than any mount can be misaligned by. The three points \
                spanned {:.1}° of arc, where one arcminute of error in a single point moves the \
                fitted axis {:.2}°, so this is a measurement problem rather than an alignment \
                one. Increase the step size (currently {:.0}°), check focus, and make sure the \
                mount is only turning in RA between points.",
                center_dec,
                dec_diff,
                pole_dec,
                fit.arc_degrees,
                fit.axis_degrees_per_arcmin,
                step_size
            );
            tracing::error!("{}", message);
            return Err(message);
        }
        Ok(mount_axis)
    }

    /// The adjustment loop.
    ///
    /// The mount is stationary while the operator turns the bolts, so the
    /// axis is not re-fitted (three near-identical points give a degenerate
    /// plane). The measured axis is held and turned by the rigid rotation the
    /// camera has made since the first adjustment frame: a bolt turns the
    /// optics and the axis together, and two solves (each a center and a
    /// roll) give that rotation. Tracking turns the camera about the axis
    /// itself, which leaves the axis where it was.
    async fn adjust(&mut self, ctx: &InstructionContext) -> Result<StageEnd, String> {
        self.stop_words = "Stopped";
        let mount_axis = self.fit_axis(ctx).await?;
        self.say(
            PolarAlignStep::Adjust,
            0,
            "Adjustment mode - make corrections",
        );

        let device_ops = &*ctx.run.device_ops;
        let threshold = self.config.auto_complete_threshold;
        let mut reference: Option<(CameraAttitude, (f64, f64))> = None;
        let mut below_threshold_since: Option<std::time::Instant> = None;
        let mut consecutive_failures = 0;
        // Only the field's position matters here, so the frames are binned at
        // least 2x2 and, once one has solved, the next searches a small cone
        // around it instead of the whole pole region.
        let mut binning = adjustment_binning(self.binning);
        let mut last_solved: Option<(f64, f64)> = None;

        loop {
            if Self::cancelled(ctx) {
                return Ok(StageEnd::Cancelled);
            }

            self.iteration += 1;
            let frame = FrameOf::Adjustment(self.iteration);
            let frame_time = polar_mid_exposure(chrono::Utc::now(), self.config.exposure_time);
            let captured = self
                .capture(
                    ctx,
                    frame,
                    CaptureSite::PolarAlignAdjust,
                    binning,
                    "on a polar alignment adjustment frame",
                )
                .await;
            let image = match captured {
                Ok(Some(image)) => image,
                Ok(None) => return Ok(StageEnd::Cancelled),
                Err(e) if binning != self.binning => {
                    // A camera that refuses the faster binning still aligns at
                    // the binning the operator chose.
                    tracing::warn!(
                        "Adjustment frame at {}x{} binning failed ({}); using the run's {}x{}",
                        binning,
                        binning,
                        e,
                        self.binning,
                        self.binning
                    );
                    binning = self.binning;
                    self.iteration -= 1;
                    continue;
                }
                Err(e) => {
                    consecutive_failures += 1;
                    tracing::warn!("Capture failed in adjustment loop: {}", e);
                    self.retrying(
                        format!("Frame {} was not captured: {}", self.iteration, e),
                        consecutive_failures,
                    );
                    give_up_after(consecutive_failures)?;
                    tokio::time::sleep(FAILURE_RETRY_PAUSE).await;
                    continue;
                }
            };

            if Self::cancelled(ctx) {
                return Ok(StageEnd::Cancelled);
            }

            let preview = FramePreview::of(&image).await;
            if let Some(preview) = &preview {
                preview.emit_to(self.report, None, None, 0, "adjusting");
            }

            let mount_hint = match last_solved {
                Some(_) => None,
                None => read_polar_solve_hint(device_ops, &self.mount_id).await,
            };
            let solved = match self
                .solve(
                    ctx,
                    frame,
                    "the adjustment frame",
                    &image,
                    binning,
                    adjustment_solve_hint(last_solved, mount_hint),
                )
                .await
            {
                Ok(solved) => solved,
                Err(e) => {
                    consecutive_failures += 1;
                    // A frame that did not solve measured nothing, so the
                    // completion hold starts again from the next solved one.
                    below_threshold_since = None;
                    tracing::warn!("Plate solve failed in adjustment loop: {}", e);
                    self.retrying(
                        format!("Frame {} did not solve: {}", self.iteration, e),
                        consecutive_failures,
                    );
                    give_up_after(consecutive_failures)?;
                    tokio::time::sleep(FAILURE_RETRY_PAUSE).await;
                    continue;
                }
            };
            consecutive_failures = 0;
            last_solved = Some((solved.ra_degrees, solved.dec_degrees));
            self.last_solved = Some(chrono::Utc::now());
            if let Some(preview) = &preview {
                preview.emit_to(
                    self.report,
                    Some(solved.ra_degrees),
                    Some(solved.dec_degrees),
                    0,
                    "adjusting",
                );
            }

            let attitude = CameraAttitude::from_solve(
                solved.ra_degrees,
                solved.dec_degrees,
                solved.up_position_angle_deg,
            );
            // The axis is fixed to the ground, so its J2000 place is taken at
            // the reference frame's own time.
            let (reference_attitude, reference_axis) =
                *reference.get_or_insert((attitude, mount_axis.axis_j2000_at(frame_time)));
            let (axis_ra, axis_dec) = math::rotate_axis_by_attitude_change(
                reference_axis,
                &reference_attitude,
                &attitude,
            );
            tracing::info!(
                "Adjustment: field at RA {:.4}°, Dec {:.4}°, up {:.2}° E of N → axis RA {:.4}°, \
                 Dec {:.4}°",
                solved.ra_degrees,
                solved.dec_degrees,
                solved.up_position_angle_deg,
                axis_ra,
                axis_dec
            );

            // The axis is in the plate solver's J2000; the pole it has to
            // reach is tonight's.
            let (axis_ra_of_date, axis_dec_of_date) = skotiq_astro_math::precess_j2000_to_date(
                axis_ra,
                axis_dec,
                skotiq_astro_math::julian_day(&frame_time),
            );
            let (az_arcmin, alt_arcmin, total_arcmin) = math::calculate_alignment_error_arcmin(
                axis_ra_of_date,
                axis_dec_of_date,
                self.config.is_north,
                self.latitude,
                self.longitude,
                frame_time,
            );
            // Arcseconds: the unit the app shows and the threshold is in.
            let result = PolarAlignResult {
                azimuth_error: az_arcmin * 60.0,
                altitude_error: alt_arcmin * 60.0,
                total_error: total_arcmin * 60.0,
                current_ra: solved.ra_degrees,
                current_dec: solved.dec_degrees,
                target_ra: axis_ra,
                target_dec: axis_dec,
            };
            let total = result.total_error;

            if total <= threshold {
                match below_threshold_since {
                    Some(since) if since.elapsed().as_secs() >= AUTO_COMPLETE_HOLD_SECS => {
                        tracing::info!(
                            "Polar alignment complete! Total error {:.1} arcsec below threshold \
                             {:.1} for {} seconds",
                            total,
                            threshold,
                            AUTO_COMPLETE_HOLD_SECS
                        );
                        let words = format!(
                            "Complete! Error {:.1}\" below threshold for {}s",
                            total, AUTO_COMPLETE_HOLD_SECS
                        );
                        self.say(PolarAlignStep::Complete, 0, words.clone());
                        self.publish_error(ctx, &result).await;
                        self.terminal = Some(InstructionResult::success_with_message(words));
                        return Ok(StageEnd::Done);
                    }
                    Some(since) => {
                        let remaining = AUTO_COMPLETE_HOLD_SECS - since.elapsed().as_secs();
                        self.say(
                            PolarAlignStep::Adjust,
                            0,
                            format!("Below threshold - completing in {}s...", remaining),
                        );
                    }
                    None => {
                        below_threshold_since = Some(std::time::Instant::now());
                        tracing::info!(
                            "Error {:.1} arcsec dropped below threshold {:.1}, starting \
                             auto-complete timer",
                            total,
                            threshold
                        );
                        self.say(
                            PolarAlignStep::Adjust,
                            0,
                            format!(
                                "Below threshold - completing in {}s...",
                                AUTO_COMPLETE_HOLD_SECS
                            ),
                        );
                    }
                }
            } else {
                if below_threshold_since.take().is_some() {
                    tracing::debug!(
                        "Error {:.1} arcsec went back above threshold {:.1}, resetting \
                         auto-complete timer",
                        total,
                        threshold
                    );
                }
                self.say(PolarAlignStep::Adjust, 0, "Adjusting - make corrections");
            }

            self.publish_error(ctx, &result).await;
        }
    }

    /// Say an adjustment frame failed and the next one follows the pause.
    fn retrying(&self, what: String, consecutive_failures: i32) {
        self.doing(
            PolarAlignStep::Adjust,
            0,
            PolarAlignActivity::Retrying,
            Some(FAILURE_RETRY_PAUSE.as_secs_f64()),
            format!(
                "{what}. Next frame in {} s (retry {consecutive_failures}/{MAX_ADJUSTMENT_FAILURES})",
                FAILURE_RETRY_PAUSE.as_secs()
            ),
        );
    }

    async fn publish_error(&self, ctx: &InstructionContext, result: &PolarAlignResult) {
        if let Err(e) = ctx.run.device_ops.polar_align_update(result).await {
            tracing::warn!("Failed to send polar align update: {}", e);
        }
    }
}

fn give_up_after(consecutive_failures: i32) -> Result<(), String> {
    if consecutive_failures >= MAX_ADJUSTMENT_FAILURES {
        return Err(format!(
            "Too many consecutive failures ({}) in adjustment loop",
            MAX_ADJUSTMENT_FAILURES
        ));
    }
    Ok(())
}

/// Run three-point polar alignment on `ctx`'s camera and mount.
///
/// Status and previews go to `report`; each adjustment measurement goes to
/// the device layer's `polar_align_update`. Succeeds when the error held under
/// the threshold, is canceled when the context is, and fails with the reason
/// otherwise.
pub async fn perform_polar_alignment(
    config: &PolarAlignConfig,
    ctx: &InstructionContext,
    report: &dyn PolarAlignReport,
) -> InstructionResult {
    let mount_id = match ctx.mount_id() {
        Ok(id) => id.to_string(),
        Err(e) => return e,
    };
    let camera_id = match ctx.camera_id() {
        Ok(id) => id.to_string(),
        Err(e) => return e,
    };
    let (Some(latitude), Some(longitude)) = (ctx.run.rig.latitude, ctx.run.rig.longitude) else {
        return InstructionResult::failure(
            "Observer latitude/longitude is required for polar alignment correction directions. \
             Set your site location before starting.",
        );
    };

    let run = ThreePointRun {
        config,
        report,
        mount_id,
        camera_id,
        latitude,
        longitude,
        binning: config.binning.unwrap_or(1),
        hold_dec_degrees: None,
        points: Vec::new(),
        terminal: None,
        stop_words: "Cancelled by user",
        iteration: 0,
        last_solved: None,
    };
    let progress = NoopProgressReporter;
    static SINK: NullCheckpointSink = NullCheckpointSink;
    let (result, _status) = WizardExecutor::new(&progress, &SINK).run(run, ctx).await;
    result
}

#[cfg(test)]
mod manual_rotation_tests {
    use super::*;

    #[tokio::test]
    async fn the_operators_word_ends_a_hand_rotation_wait() {
        let waiting = tokio::spawn(wait_for_manual_rotation(Duration::from_secs(60)));
        tokio::time::sleep(Duration::from_millis(50)).await;
        manual_rotation_done();
        tokio::time::timeout(Duration::from_secs(2), waiting)
            .await
            .expect("the wait ended at the operator's word")
            .unwrap();
    }

    #[tokio::test]
    async fn a_hand_rotation_wait_ends_at_its_bound_without_a_word() {
        tokio::time::timeout(
            Duration::from_secs(2),
            wait_for_manual_rotation(Duration::from_millis(20)),
        )
        .await
        .expect("the wait ended at its bound");
    }
}
