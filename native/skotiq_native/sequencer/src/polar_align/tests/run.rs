//! The three-point run against a scripted rig whose polar axis is off the
//! pole by a known amount: the run must report that amount.

use crate::device_ops::*;
use crate::instructions::{InstructionContext, RunShared};
use crate::polar_align::{
    perform_polar_alignment, PolarAlignConfig, PolarAlignReport, PolarAlignResult,
};
use crate::polar_align::{PolarAlignStatus, PolarAlignmentImageData};
use crate::NodeStatus;
use async_trait::async_trait;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

const LATITUDE: f64 = 40.0;
const LONGITUDE: f64 = -75.0;

type V = [f64; 3];

fn dot(a: V, b: V) -> f64 {
    a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
}

fn cross(a: V, b: V) -> V {
    [
        a[1] * b[2] - a[2] * b[1],
        a[2] * b[0] - a[0] * b[2],
        a[0] * b[1] - a[1] * b[0],
    ]
}

fn unit(v: V) -> V {
    let m = dot(v, v).sqrt();
    [v[0] / m, v[1] / m, v[2] / m]
}

/// Ground-fixed equatorial frame: z the true pole of date, x the meridian on
/// the equator, y due east (hour angle -6 h).
fn from_ha_dec(ha_hours: f64, dec_deg: f64) -> V {
    let (ha, dec) = ((ha_hours * 15.0).to_radians(), dec_deg.to_radians());
    [dec.cos() * ha.cos(), -dec.cos() * ha.sin(), dec.sin()]
}

fn to_ha_dec(v: V) -> (f64, f64) {
    let ha = (-v[1]).atan2(v[0]).to_degrees() / 15.0;
    (ha, v[2].clamp(-1.0, 1.0).asin().to_degrees())
}

/// Rotation taking the true pole onto `axis` (Rodrigues about pole x axis).
fn rotation_onto(axis: V) -> impl Fn(V) -> V {
    let z = [0.0, 0.0, 1.0];
    let k = cross(z, axis);
    let sin = dot(k, k).sqrt();
    let cos = dot(z, axis);
    let k = if sin > 0.0 { unit(k) } else { [1.0, 0.0, 0.0] };
    move |v: V| {
        let kv = cross(k, v);
        let kd = dot(k, v);
        [
            v[0] * cos + kv[0] * sin + k[0] * kd * (1.0 - cos),
            v[1] * cos + kv[1] * sin + k[1] * kd * (1.0 - cos),
            v[2] * cos + kv[2] * sin + k[2] * kd * (1.0 - cos),
        ]
    }
}

fn lst_hours(at: chrono::DateTime<chrono::Utc>) -> f64 {
    skotiq_astro_math::local_sidereal_time(skotiq_astro_math::julian_day_precise(&at), LONGITUDE)
}

fn j2000_of(v: V, at: chrono::DateTime<chrono::Utc>) -> (f64, f64) {
    let (ha, dec) = to_ha_dec(v);
    let ra = ((lst_hours(at) - ha) * 15.0).rem_euclid(360.0);
    skotiq_astro_math::precess_date_to_j2000(ra, dec, skotiq_astro_math::julian_day_precise(&at))
}

/// A tracking German mount whose RA axis points `alt_arcmin` above and
/// `az_arcmin` east of the true pole, a camera that stamps each frame with
/// its time, and a solver that answers with where that frame truly points.
struct TiltedRig {
    inner: NullDeviceOps,
    axis: V,
    mount: Mutex<(f64, f64)>,
    updates: Mutex<Vec<PolarAlignResult>>,
    stop_after: usize,
    cancel: Arc<AtomicBool>,
    /// Exposures still to fail before the camera delivers.
    failing_exposures: AtomicUsize,
    /// How long the camera takes to deliver a frame.
    frame_time: std::time::Duration,
    /// Solves so far, and the one (counted from 1) that finds no solution.
    solves: AtomicUsize,
    failing_solve: Option<usize>,
}

impl TiltedRig {
    fn new(alt_arcmin: f64, az_arcmin: f64, rotate_east: bool, cancel: Arc<AtomicBool>) -> Self {
        // The axis at altitude latitude + alt, azimuth az, in this frame:
        // north on the horizon is (-sin lat, 0, cos lat), the zenith
        // (cos lat, 0, sin lat), east +y.
        let lat = LATITUDE.to_radians();
        let alt = lat + (alt_arcmin / 60.0).to_radians();
        let az = (az_arcmin / 60.0).to_radians();
        let (north, zenith) = ([-lat.sin(), 0.0, lat.cos()], [lat.cos(), 0.0, lat.sin()]);
        let axis = [0, 1, 2].map(|i| {
            alt.cos() * az.cos() * north[i]
                + alt.cos() * az.sin() * [0.0, 1.0, 0.0][i]
                + alt.sin() * zenith[i]
        });
        let now = chrono::Utc::now();
        // Half an hour beside the meridian at Dec 60 in the mount's frame, on
        // the side the steps move away from.
        let ha = if rotate_east { -0.5 } else { 0.5 };
        Self {
            inner: NullDeviceOps,
            axis,
            mount: Mutex::new(((lst_hours(now) - ha).rem_euclid(24.0), 60.0)),
            updates: Mutex::new(Vec::new()),
            stop_after: 3,
            cancel,
            failing_exposures: AtomicUsize::new(0),
            frame_time: std::time::Duration::ZERO,
            solves: AtomicUsize::new(0),
            failing_solve: None,
        }
    }

    /// Where the optical axis and the image's up direction truly point at
    /// `at`, for the mount's position.
    fn sky(&self, at: chrono::DateTime<chrono::Utc>) -> (V, V) {
        let (ra_m, dec_m) = *self.mount.lock().unwrap();
        let ha_m = lst_hours(at) - ra_m;
        let turn = rotation_onto(self.axis);
        let (ha, dec) = ((ha_m * 15.0).to_radians(), dec_m.to_radians());
        let up = [-dec.sin() * ha.cos(), dec.sin() * ha.sin(), dec.cos()];
        (turn(from_ha_dec(ha_m, dec_m)), turn(up))
    }
}

#[async_trait]
impl MountOps for TiltedRig {
    async fn mount_slew_to_coordinates(&self, _id: &str, ra: f64, dec: f64) -> DeviceResult<()> {
        *self.mount.lock().unwrap() = (ra, dec);
        Ok(())
    }
    async fn mount_abort_slew(&self, _id: &str) -> DeviceResult<()> {
        Ok(())
    }
    async fn mount_get_coordinates(&self, _id: &str) -> DeviceResult<(f64, f64)> {
        Ok(*self.mount.lock().unwrap())
    }
    async fn mount_is_simulated(&self, _id: &str) -> bool {
        // No atmosphere in this sky.
        true
    }
    async fn mount_sync(&self, _id: &str, _ra: f64, _dec: f64) -> DeviceResult<()> {
        Ok(())
    }
    async fn mount_park(&self, _id: &str) -> DeviceResult<()> {
        Ok(())
    }
    async fn mount_unpark(&self, _id: &str) -> DeviceResult<()> {
        Ok(())
    }
    async fn mount_is_slewing(&self, _id: &str) -> DeviceResult<bool> {
        Ok(false)
    }
    async fn mount_is_parked(&self, _id: &str) -> DeviceResult<bool> {
        Ok(false)
    }
    async fn mount_can_flip(&self, _id: &str) -> DeviceResult<bool> {
        Ok(false)
    }
    async fn mount_side_of_pier(&self, _id: &str) -> DeviceResult<crate::meridian::PierSide> {
        Ok(crate::meridian::PierSide::Unknown)
    }
    async fn mount_is_tracking(&self, _id: &str) -> DeviceResult<bool> {
        Ok(true)
    }
    async fn mount_set_tracking(&self, _id: &str, _enabled: bool) -> DeviceResult<()> {
        Ok(())
    }
}

#[async_trait]
impl CameraOps for TiltedRig {
    async fn camera_start_exposure(
        &self,
        _request: ExposureRequest<'_>,
    ) -> DeviceResult<ImageData> {
        if self
            .failing_exposures
            .fetch_update(Ordering::Relaxed, Ordering::Relaxed, |n| n.checked_sub(1))
            .is_ok()
        {
            return Err(DeviceError::Failed("USB transfer timed out".into()));
        }
        tokio::time::sleep(self.frame_time).await;
        let mut frame = ImageData {
            width: 8,
            height: 8,
            data: vec![100; 64],
            bits_per_pixel: 16,
            ..Default::default()
        };
        frame.metadata.timestamp = chrono::Utc::now();
        Ok(frame)
    }
    async fn camera_abort_exposure(&self, _id: &str) -> DeviceResult<()> {
        Ok(())
    }
    async fn camera_set_cooler(&self, _id: &str, _on: bool, _t: f64) -> DeviceResult<()> {
        Ok(())
    }
    async fn camera_get_temperature(&self, _id: &str) -> DeviceResult<f64> {
        Ok(0.0)
    }
    async fn camera_get_cooler_power(&self, _id: &str) -> DeviceResult<f64> {
        Ok(0.0)
    }
}

#[async_trait]
impl PlateSolveOps for TiltedRig {
    fn solver_installed(&self) -> bool {
        true
    }
    fn astap_catalog_found(&self) -> bool {
        true
    }
    fn plate_solver_name(&self) -> Option<String> {
        Some("TestSolver".into())
    }
    async fn plate_solve(
        &self,
        _image: &ImageData,
        _ra: Option<f64>,
        _dec: Option<f64>,
        _scale: Option<f64>,
    ) -> DeviceResult<PlateSolveResult> {
        let image = _image;
        self.plate_solve_frame(FrameSolve {
            what: "frame",
            image,
            camera_id: "camera",
            binning: 1,
            position: None,
            downsample: 1,
            timeout_secs: 1.0,
        })
        .await
    }
    async fn plate_solve_frame(&self, request: FrameSolve<'_>) -> DeviceResult<PlateSolveResult> {
        let solve = self.solves.fetch_add(1, Ordering::Relaxed) + 1;
        if self.failing_solve == Some(solve) {
            return Err(DeviceError::Failed("No solution".into()));
        }
        let at = request.image.metadata.timestamp;
        let (center, up) = self.sky(at);
        let toward_up = unit([
            center[0] + 1e-4 * up[0],
            center[1] + 1e-4 * up[1],
            center[2] + 1e-4 * up[2],
        ]);
        let (ra, dec) = j2000_of(center, at);
        let (ra2, dec2) = j2000_of(toward_up, at);
        let (d1, d2, dra) = (dec.to_radians(), dec2.to_radians(), (ra2 - ra).to_radians());
        let position_angle = (dra.sin() * d2.cos())
            .atan2(d1.cos() * d2.sin() - d1.sin() * d2.cos() * dra.cos())
            .to_degrees();
        Ok(PlateSolveResult {
            ra_degrees: ra,
            dec_degrees: dec,
            pixel_scale: 1.0,
            rotation: 0.0,
            up_position_angle_deg: position_angle,
            success: true,
            wcs: None,
        })
    }
}

#[async_trait]
impl OperatorNotifyOps for TiltedRig {
    async fn send_notification(
        &self,
        _level: &str,
        _title: &str,
        _message: &str,
        _transports: Option<&[String]>,
    ) -> DeviceResult<()> {
        Ok(())
    }
    async fn polar_align_update(&self, result: &PolarAlignResult) -> DeviceResult<()> {
        let mut updates = self.updates.lock().unwrap();
        updates.push(result.clone());
        if updates.len() >= self.stop_after {
            self.cancel.store(true, Ordering::Relaxed);
        }
        Ok(())
    }
}

crate::forward_device_ops!(TiltedRig => inner: FocuserOps, FilterWheelOps, RotatorOps, GuiderOps, DomeOps, CoverCalibratorOps, SafetyOps, FrameStoreOps, ConnectionOps, SiteOps);

struct Quiet;

impl PolarAlignReport for Quiet {
    fn status(&self, _status: PolarAlignStatus) {}
    fn image(&self, _image: PolarAlignmentImageData) {}
}

#[derive(Clone, Copy)]
enum Entry {
    Screen,
    SequenceNode,
}

async fn measure(alt_arcmin: f64, az_arcmin: f64, rotate_east: bool) -> PolarAlignResult {
    measure_through(Entry::Screen, alt_arcmin, az_arcmin, rotate_east, 0).await
}

async fn measure_through(
    entry: Entry,
    alt_arcmin: f64,
    az_arcmin: f64,
    rotate_east: bool,
    failing_exposures: usize,
) -> PolarAlignResult {
    let cancel = Arc::new(AtomicBool::new(false));
    let rig = Arc::new(TiltedRig::new(
        alt_arcmin,
        az_arcmin,
        rotate_east,
        cancel.clone(),
    ));
    rig.failing_exposures
        .store(failing_exposures, Ordering::Relaxed);
    let mut run = RunShared::new(rig.clone());
    run.rig.camera_id = Some("camera".into());
    run.rig.mount_id = Some("mount".into());
    run.rig.latitude = Some(LATITUDE);
    run.rig.longitude = Some(LONGITUDE);
    if let Entry::SequenceNode = entry {
        // A sequence run retries its camera; a one-shot screen run does not.
        run.device_retry = crate::instructions::DeviceRetryHandle::new(
            crate::instructions::DeviceRetryPolicy::default(),
        );
    }
    let ctx = InstructionContext::new(run, cancel);
    let config = PolarAlignConfig {
        step_size: 30.0,
        exposure_time: 0.0,
        rotate_east,
        binning: Some(2),
        auto_complete_threshold: 0.0,
        ..PolarAlignConfig::default()
    };
    let result = match entry {
        Entry::Screen => perform_polar_alignment(&config, &ctx, &Quiet).await,
        Entry::SequenceNode => {
            crate::instructions::execute_polar_alignment(&config, &ctx, |_, _| {}, |_| {}).await
        }
    };
    assert_eq!(result.status, NodeStatus::Cancelled, "{:?}", result.message);
    let updates = rig.updates.lock().unwrap();
    updates.last().cloned().expect("an adjustment measurement")
}

#[tokio::test]
async fn the_run_reports_the_axis_offset_it_was_given_east_and_west() {
    for rotate_east in [true, false] {
        for (alt, az) in [(20.0, 30.0), (-45.0, 10.0), (5.0, -60.0)] {
            let measured = measure(alt, az, rotate_east).await;
            let label = format!("east={rotate_east}, axis {alt}' high, {az}' east");
            assert!(
                (measured.altitude_error - alt * 60.0).abs() < 2.0,
                "{label}: altitude error {:.1}\"",
                measured.altitude_error
            );
            assert!(
                (measured.azimuth_error - az * 60.0).abs() < 2.0,
                "{label}: azimuth error {:.1}\"",
                measured.azimuth_error
            );
            assert!(
                (measured.total_error - (alt * alt + az * az).sqrt() * 60.0).abs() < 2.0,
                "{label}: total {:.1}\"",
                measured.total_error
            );
        }
    }
}

/// The PolarAlignment node runs the same alignment as the screen: same
/// measurement, reported in arcseconds like the screen's.
#[tokio::test]
async fn the_sequence_node_measures_what_the_screen_measures() {
    for rotate_east in [true, false] {
        let (alt, az) = (20.0, 30.0);
        let measured = measure_through(Entry::SequenceNode, alt, az, rotate_east, 0).await;
        assert!(
            (measured.altitude_error - alt * 60.0).abs() < 2.0
                && (measured.azimuth_error - az * 60.0).abs() < 2.0,
            "east={rotate_east}: the node read ({:.1}, {:.1}) for an axis {alt}' high, {az}' east",
            measured.altitude_error,
            measured.azimuth_error
        );
    }
}

/// In a sequence a dropped frame is retried like every other frame of the
/// run: the first point's failed exposure does not end the alignment.
#[tokio::test]
async fn in_a_sequence_a_dropped_frame_is_retried_and_the_run_measures_on() {
    let (alt, az) = (20.0, 30.0);
    let measured = measure_through(Entry::SequenceNode, alt, az, true, 1).await;
    assert!(
        (measured.altitude_error - alt * 60.0).abs() < 2.0
            && (measured.azimuth_error - az * 60.0).abs() < 2.0,
        "read ({:.1}, {:.1}) for an axis {alt}' high, {az}' east",
        measured.altitude_error,
        measured.azimuth_error
    );
}

/// Every status line a run sends.
#[derive(Default)]
struct Recorded(Mutex<Vec<PolarAlignStatus>>);

impl PolarAlignReport for Recorded {
    fn status(&self, status: PolarAlignStatus) {
        self.0.lock().unwrap().push(status);
    }
    fn image(&self, _image: PolarAlignmentImageData) {}
}

/// Each frame of the run says what the rig is doing and since when:
/// exposing for the exposure time, downloading once that has passed without
/// the frame, then solving with the solver's name. Adjustment frames are
/// numbered, carry when the last one solved, and a frame that did not solve
/// says so before the pause.
#[tokio::test]
async fn every_frame_states_exposing_downloading_and_solving_with_times() {
    use crate::polar_align::{PolarAlignActivity as A, PolarAlignStep};

    let cancel = Arc::new(AtomicBool::new(false));
    let mut rig = TiltedRig::new(20.0, 30.0, true, cancel.clone());
    rig.frame_time = std::time::Duration::from_millis(150);
    // The fourth solve is the first adjustment frame's.
    rig.failing_solve = Some(4);
    let rig = Arc::new(rig);
    let mut run = RunShared::new(rig.clone());
    run.rig.camera_id = Some("camera".into());
    run.rig.mount_id = Some("mount".into());
    run.rig.latitude = Some(LATITUDE);
    run.rig.longitude = Some(LONGITUDE);
    let ctx = InstructionContext::new(run, cancel);
    let config = PolarAlignConfig {
        step_size: 30.0,
        exposure_time: 0.05,
        binning: Some(2),
        auto_complete_threshold: 0.0,
        ..PolarAlignConfig::default()
    };
    let report = Recorded::default();
    let result = perform_polar_alignment(&config, &ctx, &report).await;
    assert_eq!(result.status, NodeStatus::Cancelled, "{:?}", result.message);

    let statuses = report.0.lock().unwrap().clone();
    let of = |step: PolarAlignStep, point: i32, iteration: u32| -> Vec<PolarAlignStatus> {
        statuses
            .iter()
            .filter(|s| {
                (s.step == step || step == PolarAlignStep::Adjust && s.point == 0)
                    && s.point == point
                    && s.iteration == iteration
            })
            .cloned()
            .collect()
    };
    let activities =
        |list: &[PolarAlignStatus]| -> Vec<Option<A>> { list.iter().map(|s| s.activity).collect() };

    let capture = of(PolarAlignStep::Capture, 2, 0);
    assert_eq!(
        activities(&capture),
        [Some(A::Exposing), Some(A::Downloading)]
    );
    assert_eq!(capture[0].duration_secs, Some(0.05));
    assert!(
        capture[1].since - capture[0].since >= chrono::Duration::milliseconds(50),
        "downloading began {:?} after exposing",
        capture[1].since - capture[0].since
    );
    let solve = of(PolarAlignStep::Solve, 2, 0);
    assert_eq!(activities(&solve), [Some(A::Solving)]);
    assert_eq!(solve[0].solver.as_deref(), Some("TestSolver"));
    assert!(solve[0].since >= capture[1].since);

    let failed = of(PolarAlignStep::Adjust, 0, 1);
    assert_eq!(
        activities(&failed),
        [
            Some(A::Exposing),
            Some(A::Downloading),
            Some(A::Solving),
            Some(A::Retrying)
        ],
        "{:?}",
        failed.iter().map(|s| &s.text).collect::<Vec<_>>()
    );
    assert!(
        failed[3].text.contains("Frame 1 did not solve"),
        "{}",
        failed[3].text
    );
    assert_eq!(failed[3].duration_secs, Some(2.0));
    assert!(failed.iter().all(|s| s.last_solved.is_none()));

    let solved = of(PolarAlignStep::Adjust, 0, 2);
    assert_eq!(
        activities(&solved)[..3],
        [Some(A::Exposing), Some(A::Downloading), Some(A::Solving)]
    );
    let result_line = solved.last().expect("the frame's result");
    assert_eq!(result_line.activity, None, "{}", result_line.text);
    let landed = result_line.last_solved.expect("frame 2 solved");
    assert!(landed >= solved[2].since);

    let next = of(PolarAlignStep::Adjust, 0, 3);
    assert_eq!(next[0].activity, Some(A::Exposing));
    assert_eq!(
        next[0].last_solved,
        Some(landed),
        "the next frame keeps the last solve's time"
    );
}
