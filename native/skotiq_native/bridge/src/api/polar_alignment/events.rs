use crate::event::bus::{EventPayload, SkotiqEvent};
use crate::event::equipment::{EventCategory, EventSeverity};
use crate::event::imaging::{PolarAlignmentEvent, PolarAlignmentImageEvent, PolarAlignmentStatus};
use crate::state::get_state;
use skotiq_sequencer::{
    PolarAlignReport, PolarAlignStatus, PolarAlignStep, PolarAlignmentImageData,
};

/// Publish a polar alignment status line.
pub(crate) fn emit_polar_status(step: PolarAlignStep, status: &str, point: i32) {
    publish_status(&PolarAlignStatus::new(step, point, status));
}

fn publish_status(status: &PolarAlignStatus) {
    let phase = status.step.phase();
    let severity = if status.warning {
        tracing::error!("Polar alignment: {} (phase={})", status.text, phase);
        EventSeverity::Warning
    } else {
        tracing::info!(
            "Polar alignment: {} (phase={}, point={})",
            status.text,
            phase,
            status.point
        );
        EventSeverity::Info
    };
    get_state().publish_event(SkotiqEvent::new(
        severity,
        EventCategory::PolarAlignment,
        EventPayload::PolarAlignmentStatus(PolarAlignmentStatus {
            status: status.text.clone(),
            phase: phase.to_string(),
            step: status.step,
            point: status.point,
            activity: status.activity,
            since_ms: status.since.timestamp_millis(),
            duration_secs: status.duration_secs,
            solver: status.solver.clone(),
            iteration: status.iteration,
            last_solved_ms: status.last_solved.map(|at| at.timestamp_millis()),
        }),
    ));
}

/// Publish a polar alignment preview.
pub(crate) fn emit_polar_image(image: skotiq_sequencer::PolarAlignmentImageData) {
    get_state().publish_event(SkotiqEvent::new(
        EventSeverity::Info,
        EventCategory::PolarAlignment,
        EventPayload::PolarAlignmentImage(PolarAlignmentImageEvent {
            image_data: image.image_data,
            width: image.width,
            height: image.height,
            solved_ra: image.solved_ra,
            solved_dec: image.solved_dec,
            point: image.point,
            phase: image.phase,
        }),
    ));
}

/// The Polar Alignment screen's view of a run: every status line and preview
/// is an event.
pub(crate) struct ScreenReport;

impl PolarAlignReport for ScreenReport {
    fn status(&self, status: PolarAlignStatus) {
        publish_status(&status);
    }

    fn image(&self, image: PolarAlignmentImageData) {
        emit_polar_image(image);
    }
}

/// Publish a polar alignment error measurement.
pub(crate) fn emit_polar_error(
    az: f64,
    alt: f64,
    total: f64,
    cur_ra: f64,
    cur_dec: f64,
    tgt_ra: f64,
    tgt_dec: f64,
) {
    get_state().publish_event(SkotiqEvent::new(
        EventSeverity::Info,
        EventCategory::PolarAlignment,
        EventPayload::PolarAlignment(PolarAlignmentEvent {
            azimuth_error: az,
            altitude_error: alt,
            total_error: total,
            current_ra: cur_ra,
            current_dec: cur_dec,
            target_ra: tgt_ra,
            target_dec: tgt_dec,
        }),
    ));
}
