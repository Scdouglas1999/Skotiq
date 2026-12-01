use flutter_rust_bridge::frb;
use serde::{Deserialize, Serialize};

/// Polar alignment error data
#[frb]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PolarAlignmentEvent {
    pub azimuth_error: f64,
    pub altitude_error: f64,
    pub total_error: f64,
    pub current_ra: f64,
    pub current_dec: f64,
    pub target_ra: f64,
    pub target_dec: f64,
}

pub use skotiq_sequencer::{PolarAlignActivity, PolarAlignStep};

/// What a polar alignment run is doing.
#[frb(mirror(PolarAlignStep))]
pub enum _PolarAlignStep {
    SlewToPole,
    Capture,
    Solve,
    Rotate,
    RotateByHand,
    Calculate,
    Adjust,
    Complete,
    Stopped,
    Failed,
}

/// What the rig is doing for a polar alignment run.
#[frb(mirror(PolarAlignActivity))]
pub enum _PolarAlignActivity {
    Exposing,
    Downloading,
    Solving,
    Slewing,
    RotatingByHand,
    Calculating,
    Retrying,
}

/// Polar alignment status update
#[frb]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PolarAlignmentStatus {
    pub status: String,
    pub phase: String,
    /// The step the status names; `point` is the measurement point it is at.
    pub step: PolarAlignStep,
    pub point: i32,
    /// What the rig is doing; absent on a status that only reports.
    pub activity: Option<PolarAlignActivity>,
    /// When the activity began, in milliseconds since the Unix epoch on the
    /// host's clock (the clock of the event's own timestamp).
    pub since_ms: i64,
    /// How long the activity is meant to take: the exposure, the hand
    /// rotation's wait, the pause before a retry.
    pub duration_secs: Option<f64>,
    /// The plate solver a solve runs.
    pub solver: Option<String>,
    /// The adjustment frame the status is about, from 1; 0 while measuring.
    pub iteration: u32,
    /// When the last adjustment frame solved, on the host's clock.
    pub last_solved_ms: Option<i64>,
}

/// Polar alignment image data for UI display
#[frb]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PolarAlignmentImageEvent {
    /// JPEG-encoded image bytes for display
    pub image_data: Vec<u8>,
    /// Image width
    pub width: u32,
    /// Image height
    pub height: u32,
    /// Plate solve result (if available)
    pub solved_ra: Option<f64>,
    pub solved_dec: Option<f64>,
    /// Current measurement point (1-3) or 0 for adjustment phase
    pub point: i32,
    /// Phase: "measuring" or "adjusting"
    pub phase: String,
}

#[frb]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum ImagingEvent {
    // Basic exposure events
    ExposureStarted {
        duration_secs: f64,
        frame_type: crate::device::FrameType,
    },
    ExposureStartedWithFrame {
        duration_secs: f64,
        frame_type: crate::device::FrameType,
        frame_number: u32,
        total_frames: Option<u32>,
    },
    ExposureProgress {
        progress: f64,
        remaining_secs: f64,
    },
    ExposureCompleted {
        file_path: Option<String>,
        hfr: f64,
        stars_detected: u32,
    },
    ExposureCompletedWithFrame {
        frame_number: u32,
        total_frames: Option<u32>,
        hfr: f64,
        stars_detected: u32,
    },
    ExposureFailed {
        error: String,
    },
    ExposureCancelled,

    DownloadStarted,
    DownloadCompleted,

    // Image events
    ImageReady {
        width: u32,
        height: u32,
    },
    ImageSaved {
        file_path: String,
    },

    // Post-session integration pipeline progress
    /// Progress update from the offline batch-integration pipeline
    /// (`skotiq_processing::post_session::entrypoints::integrate_session`).
    /// Emitted at every phase boundary and, during the per-frame register
    /// loop, per frame — never per pixel. The UI filters these by `category == Imaging` +
    /// `eventType == "IntegrationProgress"` and drives a progress bar from
    /// `fraction`.
    IntegrationProgress {
        /// Current pipeline phase: one of `"calibrating"`, `"registering"`,
        /// `"normalizing"`, `"weighting"`, `"integrating"`, `"writing"`, or
        /// `"preview"`.
        phase: String,
        /// Overall completion fraction in `0.0..=1.0`, monotonically advancing
        /// across the phase sequence above.
        fraction: f32,
        /// Frames processed so far in the current phase (`None` when the phase
        /// has no per-frame granularity, e.g. `integrating`/`writing`).
        #[serde(skip_serializing_if = "Option::is_none")]
        frames_done: Option<u32>,
        /// Total frames in the current phase (`None` when N/A).
        #[serde(skip_serializing_if = "Option::is_none")]
        frames_total: Option<u32>,
    },

    /// One report from a post-session integration pass for the Darkroom pass
    /// view: the caller's `run_id`, what happened (`kind`, see
    /// `processing/src/post_session/telemetry.rs`), and its details as a JSON
    /// object. The details travel as a string so a new field never needs a
    /// bridge regeneration.
    IntegrationTelemetry {
        run_id: String,
        kind: String,
        detail_json: String,
    },

    // Temperature events
    TemperatureChanged {
        temp_celsius: f64,
        cooler_power: f64,
    },

    // Deprecated (for backwards compatibility)
    #[serde(rename = "ExposureComplete")]
    ExposureComplete {
        success: bool,
    },
    #[serde(rename = "ExposureFailed_Old")]
    ExposureFailedOld {
        reason: String,
    },
}
