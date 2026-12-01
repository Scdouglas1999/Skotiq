//! Plate solving.

use super::{DeviceResult, ImageData};
use async_trait::async_trait;

/// Plate solve result
#[derive(Debug, Clone)]
pub struct PlateSolveResult {
    pub ra_degrees: f64,
    pub dec_degrees: f64,
    pub pixel_scale: f64,
    pub rotation: f64,
    /// Position angle of the image's +Y axis, degrees east of north, read
    /// from the CD matrix. Unlike `rotation` (the solver's CROTA2) its sign
    /// does not depend on whether the image is mirrored, which is what a
    /// camera attitude needs (see `polar_align::CameraAttitude`).
    pub up_position_angle_deg: f64,
    pub success: bool,
    /// The solve's full WCS, SIP distortion included, for writing into the
    /// solved frame.
    pub wcs: Option<skotiq_imaging::SipWcs>,
}

/// Where a solve searches: `radius_deg` around a position, J2000 degrees.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct SolveCone {
    pub ra_degrees: f64,
    pub dec_degrees: f64,
    pub radius_deg: f64,
}

/// One frame to solve with its own position hint, scale source and budget.
#[derive(Debug, Clone, Copy)]
pub struct FrameSolve<'a> {
    /// Names the frame in the log and in a failure ("point 2").
    pub what: &'a str,
    pub image: &'a ImageData,
    /// The camera the frame came from: its pixel pitch sets the field scale.
    pub camera_id: &'a str,
    /// The binning the frame was taken at.
    pub binning: i32,
    /// `None` solves blind.
    pub position: Option<SolveCone>,
    /// The solver's downsample factor; 1 reads the frame as it is.
    pub downsample: u32,
    pub timeout_secs: f64,
}

#[async_trait]
pub trait PlateSolveOps: Send + Sync {
    /// Whether a plate solver program is installed for this rig's solves.
    fn solver_installed(&self) -> bool;

    /// Whether ASTAP's star catalog was found where ASTAP looks for it.
    fn astap_catalog_found(&self) -> bool;

    /// The name of the solver a solve runs first ("ASTAP"), or `None` when
    /// none is set up.
    fn plate_solver_name(&self) -> Option<String> {
        None
    }

    async fn plate_solve(
        &self,
        image_data: &ImageData,
        hint_ra: Option<f64>,
        hint_dec: Option<f64>,
        hint_scale: Option<f64>,
    ) -> DeviceResult<PlateSolveResult>;

    /// Solve `request.image` searching `request.position` (hinted first,
    /// blind as the fallback) within `request.timeout_secs`. `Ok` only for a
    /// solved frame; a frame that did not solve is an error naming
    /// `request.what`. Defaulted to [`Self::plate_solve`] for the test
    /// doubles; the device layer overrides it.
    async fn plate_solve_frame(&self, request: FrameSolve<'_>) -> DeviceResult<PlateSolveResult> {
        let (ra, dec) = request.position.map_or((None, None), |cone| {
            (Some(cone.ra_degrees), Some(cone.dec_degrees))
        });
        match self.plate_solve(request.image, ra, dec, None).await? {
            solved if solved.success => Ok(solved),
            _ => Err(format!("Plate solve failed for {}: no solution found", request.what).into()),
        }
    }
}
