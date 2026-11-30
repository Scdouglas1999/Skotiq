//! Green removal: PixInsight's SCNR (subtractive chromatic noise reduction)
//! for the green channel.
//!
//! Almost nothing in a broadband deep-sky field is green: stars run from blue
//! to orange and galaxies and dust are yellow to red, so a green cast left by
//! the color balance or by noise is never signal. SCNR limits green to a
//! neutral reference built from red and blue:
//!
//! ```text
//! averageNeutral:  N = (R + B) / 2
//! maximumNeutral:  N = max(R, B)
//! G' = (1 − amount) · G + amount · min(G, N)
//! ```
//!
//! `amount = 0` is the identity; PixInsight's default is average neutral at
//! amount 1. With `preserveLightness` (PixInsight's default too) every channel
//! of a pixel whose green was lowered is then scaled by `Y / Y'`, the ratio of
//! its channel mean before and after, so removing a green cast does not darken
//! the pixel.
//!
//! The operation is linear-stage: it runs on calibrated linear data before the
//! stretch, after the background has been neutralized, so a neutral sky is
//! equal in all three channels and is left alone. Every parameter is in value
//! units, so none scales with the preview level.

use rayon::prelude::*;
use serde_json::Value;

use crate::recipe::{
    Choice, DarkroomOp, OpContext, OpError, OpImage, OpStage, ParamSpec, ParamValue, Params,
};

const OP_ID: &str = "scnr";
const OP_VERSION: u32 = 1;

/// What this operation requires, in the words of its channel refusal.
const THREE_CHANNELS_EXPECTED: &str = "a color image with 3 channels";

/// Lowest amount; `0` is the identity.
const AMOUNT_MIN: f64 = 0.0;
/// Highest amount; `1` limits green to the neutral reference.
const AMOUNT_MAX: f64 = 1.0;
/// Amount when the parameter is absent, PixInsight's default.
const AMOUNT_DEFAULT: f64 = 1.0;

const SUMMARY: &str = "Removes a green cast by limiting green to a neutral built from red and blue (PixInsight SCNR).";

const AMOUNT: ParamSpec = ParamSpec::number("amount", "Amount", AMOUNT_MIN, AMOUNT_MAX)
    .or(ParamValue::Number(AMOUNT_DEFAULT))
    .about("How far green moves to the neutral; 0 is the identity.");
const NEUTRAL: ParamSpec = ParamSpec::choice(
    "neutral",
    "Neutral reference",
    &[
        Choice::new("average", "Average of red and blue"),
        Choice::new(NEUTRAL_MAXIMUM, "Larger of red and blue"),
    ],
)
.or(ParamValue::Text("average"))
.about("average limits green to the mean of red and blue; maximum to the larger of them, which removes less.");
const PRESERVE_LIGHTNESS: ParamSpec = ParamSpec::flag("preserveLightness", "Preserve lightness")
    .or(ParamValue::Bool(true))
    .about("Rescales a pixel whose green was lowered so its brightness is unchanged.");
const PARAMS: &[ParamSpec] = &[AMOUNT, NEUTRAL, PRESERVE_LIGHTNESS];

/// The `neutral` that limits green to the larger of red and blue.
const NEUTRAL_MAXIMUM: &str = "maximum";

/// Limits the green channel to a neutral reference built from red and blue.
pub struct ScnrV1;

/// The neutral reference green is limited to.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Neutral {
    /// `(R + B) / 2`.
    Average,
    /// `max(R, B)`.
    Maximum,
}

/// One step's validated parameters.
struct Settings {
    amount: f64,
    neutral: Neutral,
    preserve_lightness: bool,
}

impl DarkroomOp for ScnrV1 {
    fn id(&self) -> &'static str {
        OP_ID
    }

    fn version(&self) -> u32 {
        OP_VERSION
    }

    fn stage(&self) -> OpStage {
        OpStage::Linear
    }

    fn summary(&self) -> &'static str {
        SUMMARY
    }

    fn params(&self) -> &'static [ParamSpec] {
        PARAMS
    }

    fn three_channels_expected(&self) -> Option<&'static str> {
        Some(THREE_CHANNELS_EXPECTED)
    }

    fn validate_params(&self, params: &Value) -> Result<(), OpError> {
        read_settings(params).map(|_| ())
    }

    fn apply(&self, image: &OpImage, params: &Value, ctx: &OpContext) -> Result<OpImage, OpError> {
        let settings = read_settings(params)?;
        if image.channels() != 3 {
            return Err(OpError::UnsupportedChannels {
                op_id: OP_ID,
                op_version: OP_VERSION,
                channels: image.channels(),
                expected: THREE_CHANNELS_EXPECTED,
            });
        }
        if settings.amount == AMOUNT_MIN {
            return Ok(image.clone());
        }
        ctx.check_cancel()?;

        let row_len = image.width() as usize * 3;
        let source = image.data();
        let mut out = vec![0.0_f32; image.len()];
        out.par_chunks_exact_mut(row_len)
            .enumerate()
            .for_each(|(y, row)| {
                if ctx.cancel_requested() {
                    return;
                }
                let source_row = &source[y * row_len..(y + 1) * row_len];
                for (pixel, sample) in row
                    .as_chunks_mut::<3>()
                    .0
                    .iter_mut()
                    .zip(source_row.as_chunks::<3>().0)
                {
                    let [r, g, b] = sample.map(|v| v as f64);
                    let neutral = match settings.neutral {
                        Neutral::Average => 0.5 * (r + b),
                        Neutral::Maximum => r.max(b),
                    };
                    if g <= neutral {
                        *pixel = *sample;
                        continue;
                    }
                    let green = (1.0 - settings.amount) * g + settings.amount * neutral;
                    let mut out = [r, green, b];
                    if settings.preserve_lightness {
                        let before = (r + g + b) / 3.0;
                        let after = (r + green + b) / 3.0;
                        if before > 0.0 && after > 0.0 {
                            let gain = before / after;
                            out = out.map(|v| v * gain);
                        }
                    }
                    *pixel = out.map(|v| v as f32);
                }
            });
        ctx.check_cancel()?;
        image.with_data(out)
    }
}

/// Read and range-check one step's payload.
fn read_settings(params: &Value) -> Result<Settings, OpError> {
    let p = Params::new(&ScnrV1, params)?;
    p.allow_only(PARAMS)?;
    Ok(Settings {
        amount: p.number(&AMOUNT)?,
        neutral: match p.choice(&NEUTRAL)? {
            NEUTRAL_MAXIMUM => Neutral::Maximum,
            _ => Neutral::Average,
        },
        preserve_lightness: p.flag(&PRESERVE_LIGHTNESS)?,
    })
}

#[cfg(test)]
#[path = "scnr_tests.rs"]
mod scnr_tests;
