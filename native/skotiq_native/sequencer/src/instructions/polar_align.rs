//! The polar alignment instruction.

use super::*;
use crate::polar_align::{PolarAlignReport, PolarAlignStatus, PolarAlignmentImageData};

/// A run's statuses and previews handed to the node's callbacks.
struct CallbackReport<S, I> {
    status: S,
    image: I,
}

impl<S, I> PolarAlignReport for CallbackReport<S, I>
where
    S: Fn(&PolarAlignStatus) + Send + Sync,
    I: Fn(PolarAlignmentImageData) + Send + Sync,
{
    fn status(&self, status: PolarAlignStatus) {
        (self.status)(&status);
    }

    fn image(&self, image: PolarAlignmentImageData) {
        (self.image)(image);
    }
}

/// Three-point polar alignment as a sequence step: the run the Polar
/// Alignment screen starts.
pub async fn execute_polar_alignment(
    config: &PolarAlignConfig,
    ctx: &InstructionContext,
    status_callback: impl Fn(&PolarAlignStatus) + Send + Sync,
    image_callback: impl Fn(PolarAlignmentImageData) + Send + Sync,
) -> InstructionResult {
    let report = CallbackReport {
        status: status_callback,
        image: image_callback,
    };
    crate::polar_align::perform_polar_alignment(config, ctx, &report).await
}
