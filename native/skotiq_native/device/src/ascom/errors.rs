//! The ASCOM error numbers that name a kind of failure.
//!
//! An Alpaca server sends the number as `ErrorNumber` (`0x400`-`0xFFF`); a COM
//! driver raises the same number as its exception's `scode`, offset by
//! `0x80040000`. Both transports classify through [`error_number_kind`].

use crate::FailureKind;

const NOT_IMPLEMENTED: i32 = 0x400;
const INVALID_VALUE: i32 = 0x401;
const NOT_CONNECTED: i32 = 0x407;
const ACTION_NOT_IMPLEMENTED: i32 = 0x40C;

/// What ASCOM focuser drivers say, in their own words, when they refuse a
/// move because the focuser is already moving ("Move Failure" is the common
/// answer), lowercased.
const BUSY_ANSWERS: [&str; 4] = [
    "move failure",
    "already moving",
    "device busy",
    "focuser is busy",
];

/// Whether a driver's own account of a refusal says the device is busy.
pub fn says_busy(message: &str) -> bool {
    let message = message.to_lowercase();
    BUSY_ANSWERS.iter().any(|answer| message.contains(answer))
}

/// The kind of failure an ASCOM error number stands for, in either the Alpaca
/// or the COM form, or `None` when the number names a failure the app treats
/// like any other driver fault.
pub fn error_number_kind(number: i32) -> Option<FailureKind> {
    let number = match number as u32 {
        0x8004_0400..=0x8004_0FFF => (number as u32 - 0x8004_0000) as i32,
        _ => number,
    };
    match number {
        NOT_CONNECTED => Some(FailureKind::NotConnected),
        NOT_IMPLEMENTED | ACTION_NOT_IMPLEMENTED => Some(FailureKind::NotSupported),
        INVALID_VALUE => Some(FailureKind::InvalidParameter),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn both_transports_name_the_same_failures() {
        for (alpaca, com) in [
            (0x407, 0x8004_0407_u32),
            (0x400, 0x8004_0400),
            (0x401, 0x8004_0401),
        ] {
            let over_http = error_number_kind(alpaca);
            assert!(over_http.is_some(), "{alpaca:#x}");
            assert_eq!(over_http, error_number_kind(com as i32));
        }
        assert_eq!(error_number_kind(0x407), Some(FailureKind::NotConnected));
        assert_eq!(error_number_kind(0x40C), Some(FailureKind::NotSupported));
        assert_eq!(
            error_number_kind(0x401),
            Some(FailureKind::InvalidParameter)
        );
    }

    /// Parked, slaved and invalid-operation refusals are the driver's to
    /// explain; the app has no separate handling for them.
    #[test]
    fn other_numbers_stay_driver_faults() {
        for number in [0x402, 0x408, 0x409, 0x40B, 0x500, 0x8004_0408_u32 as i32, 1] {
            assert!(error_number_kind(number).is_none(), "{number:#x}");
        }
    }
}
