//! What the serial mount drivers share about moving an axis by hand.

use skotiq_device::{DriverError, MoveRate};

/// A rate a mount moves at when its firmware is told to start: its name and
/// its speed in multiples of the sidereal rate when the firmware's document
/// states one.
#[derive(Debug, Clone, Copy, PartialEq)]
pub(crate) struct FixedRate {
    pub label: &'static str,
    pub sidereal_multiple: Option<f64>,
}

/// `rates` as [`MoveRate`]s, indexed by position.
pub(crate) fn fixed_move_rates(rates: &[FixedRate]) -> Vec<MoveRate> {
    rates
        .iter()
        .enumerate()
        .map(|(index, rate)| {
            let speed = rate
                .sidereal_multiple
                .map(|multiple| multiple * skotiq_astro_math::SIDEREAL_DEGREES_PER_SECOND);
            MoveRate {
                label: Some(rate.label.to_string()),
                min_deg_s: speed,
                max_deg_s: speed,
                index: Some(index as u32),
            }
        })
        .collect()
}

/// The direction letter of a move: `e`/`w` on axis 0 and `n`/`s` on axis 1,
/// a positive rate moving east or north.
pub(crate) fn compass_letter(axis: i32, rate: f64) -> Result<char, DriverError> {
    match axis {
        0 if rate > 0.0 => Ok('e'),
        0 => Ok('w'),
        1 if rate > 0.0 => Ok('n'),
        1 => Ok('s'),
        _ => Err(DriverError::InvalidParameter(format!(
            "axis {axis} is not a mount axis (0 is RA, 1 is Dec)"
        ))),
    }
}

pub(crate) fn check_rate(rate: f64) -> Result<(), DriverError> {
    if rate.is_finite() {
        Ok(())
    } else {
        Err(DriverError::InvalidParameter(format!(
            "move rate {rate} is not a number"
        )))
    }
}

pub(crate) const PARKED: &str = "The mount is parked; unpark it first";

pub(crate) fn no_rate_selected() -> DriverError {
    DriverError::InvalidParameter(
        "The mount moves only at the rates it names: choose one of its move rates first".into(),
    )
}

pub(crate) fn rate_out_of_range(index: u32, count: usize) -> DriverError {
    DriverError::InvalidParameter(format!(
        "move rate {index} is not one of the mount's {count} rates"
    ))
}
