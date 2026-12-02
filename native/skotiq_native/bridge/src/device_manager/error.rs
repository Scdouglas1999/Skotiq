//! The error of a device operation.
//!
//! The FFI boundary (`crate::api::*`) is typed: every public function returns
//! `Result<_, SkotiqError>`. `DeviceOpError` carries the same structure
//! through the device manager (its protocol connect paths and
//! `crate::device_manager::ops::*`), where a bare `String` would flatten what
//! callers need for programmatic recovery — *which* device failed, *what
//! category* of failure it was (not-connected vs. invalid-parameter vs. timeout
//! vs. unsupported), and whether retrying could plausibly help.
//!
//! At the FFI edge each variant becomes the [`SkotiqError`] kind of the same
//! meaning. `From<String>` lands in [`DeviceOpError::Message`] so sub-helpers
//! that return `Result<_, String>` (the Alpaca trait methods, the `sim_gate`
//! connection gates, INDI client errors) keep flowing through `?`.

use crate::error::SkotiqError;
use thiserror::Error;

/// Structured failure for an internal device operation:
/// its kind, its words and, where one is in scope, the device id.
#[derive(Error, Debug, Clone)]
pub enum DeviceOpError {
    /// The device id was not present in the manager's device map.
    #[error("Device not found: {0}")]
    DeviceNotFound(String),

    /// A driver-specific handle for the device was not connected. `detail` is
    /// the driver's phrasing (it varies per driver, e.g.
    /// `"ASCOM mount not connected"`, `"Alpaca mount {id} not connected"`,
    /// `"INDI client not connected for {key}"`), so `Display` just renders it.
    #[error("{detail}")]
    NotConnected {
        /// Device id when known (the simulator/driver-bare messages omit it).
        device_id: Option<String>,
        /// The exact not-connected message for this driver arm.
        detail: String,
    },

    /// A device id failed to parse / was malformed for its driver.
    #[error("{detail}")]
    InvalidDeviceId { detail: String },

    /// A caller-supplied parameter was invalid or out of range.
    #[error("{detail}")]
    InvalidParameter { detail: String },

    /// The operation is not supported by this device / driver.
    #[error("{detail}")]
    Unsupported { detail: String },

    /// The device is connected and the operation is supported, but the device
    /// is in a state that refuses it right now (a parked mount asked to home).
    /// The operator has to change that state first; retrying unchanged cannot
    /// succeed.
    #[error("{detail}")]
    InvalidState {
        /// Device id the refusal is about.
        device_id: String,
        /// What is wrong and what to do about it.
        detail: String,
    },

    /// A hardware / SDK / protocol call failed. `detail` is the full message,
    /// often with the device id and the driver's words.
    #[error("{detail}")]
    Hardware {
        /// Device id when the message scopes the failure to one.
        device_id: Option<String>,
        /// Full failure message (often `"Failed to … {id}: {source}"`).
        detail: String,
    },

    /// The device answers, but its SDK session is broken: it takes no
    /// command until it is closed and opened again. Otherwise a hardware
    /// failure.
    #[error("{detail}")]
    SessionLost {
        device_id: Option<String>,
        detail: String,
    },

    /// The file asked for is not on the device. Otherwise a hardware failure.
    #[error("{detail}")]
    FileGone {
        device_id: Option<String>,
        detail: String,
    },

    /// The device refused because it is busy with an earlier command (a
    /// focuser still moving). Otherwise a hardware failure: only the app's
    /// own moves answer it as busy.
    #[error("{detail}")]
    Busy {
        device_id: Option<String>,
        detail: String,
    },

    /// The device did not finish in the time allowed. Retrying can work.
    #[error("{detail}")]
    Timeout {
        device_id: Option<String>,
        detail: String,
    },

    /// A connect that did not open the device, in the connect path's words
    /// (the driver's, a canceled attempt's, an identity conflict's).
    #[error("{detail}")]
    ConnectFailed {
        /// Device id the connect was for.
        device_id: String,
        /// Why it did not connect.
        detail: String,
    },

    /// One-off message that does not fit a category. Used for sub-helper
    /// errors that arrive as a bare `String` (Alpaca trait results, INDI
    /// client errors, sim-gate gates) where re-classifying would risk
    /// changing the user-visible wording.
    #[error("{0}")]
    Message(String),
}

impl DeviceOpError {
    /// `"Device not found: {id}"` — the canonical lookup-miss error.
    pub(crate) fn device_not_found(device_id: impl Into<String>) -> Self {
        DeviceOpError::DeviceNotFound(device_id.into())
    }

    /// Driver handle absent. `detail` is the arm's own phrasing.
    pub(crate) fn not_connected(device_id: Option<String>, detail: impl Into<String>) -> Self {
        DeviceOpError::NotConnected {
            device_id,
            detail: detail.into(),
        }
    }

    /// Invalid caller parameter.
    pub(crate) fn invalid_parameter(detail: impl Into<String>) -> Self {
        DeviceOpError::InvalidParameter {
            detail: detail.into(),
        }
    }

    /// Operation unsupported on this device / driver.
    pub(crate) fn unsupported(detail: impl Into<String>) -> Self {
        DeviceOpError::Unsupported {
            detail: detail.into(),
        }
    }

    /// Device state refuses the operation until the operator changes it.
    pub(crate) fn invalid_state(device_id: impl Into<String>, detail: impl Into<String>) -> Self {
        DeviceOpError::InvalidState {
            device_id: device_id.into(),
            detail: detail.into(),
        }
    }

    /// Hardware / SDK / protocol failure carrying the full message.
    pub(crate) fn hardware(device_id: Option<String>, detail: impl Into<String>) -> Self {
        DeviceOpError::Hardware {
            device_id,
            detail: detail.into(),
        }
    }

    /// A driver's failure, worded as `detail`: what kind of failure it is
    /// comes from `cause`, the driver's typed error.
    pub(crate) fn from_driver(
        device_id: Option<String>,
        detail: String,
        cause: skotiq_device::DriverError,
    ) -> Self {
        use skotiq_device::{DriverError as N, FailureKind as K};
        let cause = match cause {
            N::Failed { kind, source } => match source.downcast::<DeviceOpError>() {
                Ok(op) => return op.reworded(device_id, detail),
                Err(source) => N::Failed { kind, source },
            },
            N::DeviceNotFound(id) => return DeviceOpError::DeviceNotFound(id),
            cause => cause,
        };
        match cause.kind() {
            K::NotConnected | K::Disconnected => DeviceOpError::NotConnected { device_id, detail },
            K::NotSupported => DeviceOpError::Unsupported { detail },
            K::InvalidParameter => DeviceOpError::InvalidParameter { detail },
            K::InvalidDevice => DeviceOpError::InvalidDeviceId { detail },
            K::SessionLost => DeviceOpError::SessionLost { device_id, detail },
            K::FileGone => DeviceOpError::FileGone { device_id, detail },
            K::Timeout => DeviceOpError::Timeout { device_id, detail },
            K::Busy => DeviceOpError::Busy { device_id, detail },
            K::Fault => DeviceOpError::Hardware { device_id, detail },
        }
    }

    /// A protocol client's failure in the protocol's own words, of the kind
    /// the protocol crate's conversion to [`skotiq_device::DriverError`] names.
    pub(crate) fn protocol<E>(error: E) -> Self
    where
        E: std::fmt::Display + Into<skotiq_device::DriverError>,
    {
        let detail = error.to_string();
        Self::from_driver(None, detail, error.into())
    }

    /// `cause`, of whatever kind it is, worded as `detail`.
    pub(crate) fn caused_by(
        device_id: Option<String>,
        detail: String,
        cause: impl Into<DeviceOpError>,
    ) -> Self {
        cause.into().reworded(device_id, detail)
    }

    /// The same kind of failure, worded as `detail`.
    fn reworded(self, device_id: Option<String>, detail: String) -> Self {
        match self {
            DeviceOpError::DeviceNotFound(id) => DeviceOpError::DeviceNotFound(id),
            DeviceOpError::NotConnected { device_id: own, .. } => DeviceOpError::NotConnected {
                device_id: device_id.or(own),
                detail,
            },
            DeviceOpError::InvalidDeviceId { .. } => DeviceOpError::InvalidDeviceId { detail },
            DeviceOpError::InvalidParameter { .. } => DeviceOpError::InvalidParameter { detail },
            DeviceOpError::Unsupported { .. } => DeviceOpError::Unsupported { detail },
            DeviceOpError::InvalidState { device_id, .. } => {
                DeviceOpError::InvalidState { device_id, detail }
            }
            DeviceOpError::Timeout { device_id: own, .. } => DeviceOpError::Timeout {
                device_id: device_id.or(own),
                detail,
            },
            DeviceOpError::Hardware { device_id: own, .. } => DeviceOpError::Hardware {
                device_id: device_id.or(own),
                detail,
            },
            DeviceOpError::SessionLost { device_id: own, .. } => DeviceOpError::SessionLost {
                device_id: device_id.or(own),
                detail,
            },
            DeviceOpError::FileGone { device_id: own, .. } => DeviceOpError::FileGone {
                device_id: device_id.or(own),
                detail,
            },
            DeviceOpError::Busy { device_id: own, .. } => DeviceOpError::Busy {
                device_id: device_id.or(own),
                detail,
            },
            DeviceOpError::ConnectFailed { device_id: own, .. } => DeviceOpError::ConnectFailed {
                device_id: device_id.unwrap_or(own),
                detail,
            },
            DeviceOpError::Message(_) => DeviceOpError::Hardware { device_id, detail },
        }
    }

    /// The kind of failure this is, as a driver error names it.
    fn kind(&self) -> skotiq_device::FailureKind {
        use skotiq_device::FailureKind as K;
        match self {
            DeviceOpError::NotConnected { .. } => K::NotConnected,
            DeviceOpError::Unsupported { .. } => K::NotSupported,
            DeviceOpError::InvalidParameter { .. } => K::InvalidParameter,
            DeviceOpError::DeviceNotFound(_) | DeviceOpError::InvalidDeviceId { .. } => {
                K::InvalidDevice
            }
            DeviceOpError::Timeout { .. } => K::Timeout,
            DeviceOpError::SessionLost { .. } => K::SessionLost,
            DeviceOpError::FileGone { .. } => K::FileGone,
            DeviceOpError::Busy { .. } => K::Busy,
            DeviceOpError::InvalidState { .. }
            | DeviceOpError::Hardware { .. }
            | DeviceOpError::ConnectFailed { .. }
            | DeviceOpError::Message(_) => K::Fault,
        }
    }
}

/// Bare strings from sub-helpers (Alpaca trait methods, INDI client errors,
/// the `sim_gate` connection gates) land here so `?` keeps working without
/// reclassifying — and without changing their wording.
impl From<String> for DeviceOpError {
    fn from(s: String) -> Self {
        DeviceOpError::Message(s)
    }
}

impl From<&str> for DeviceOpError {
    fn from(s: &str) -> Self {
        DeviceOpError::Message(s.to_string())
    }
}

/// A driver's failure keeps its kind: the HTTP layer answers each kind with
/// its own status, and a retry-on-5xx client must not repeat a call the
/// driver called unsupported.
impl From<skotiq_device::DriverError> for DeviceOpError {
    fn from(e: skotiq_device::DriverError) -> Self {
        let detail = e.to_string();
        Self::from_driver(None, detail, e)
    }
}

impl From<skotiq_indi::IndiError> for DeviceOpError {
    fn from(e: skotiq_indi::IndiError) -> Self {
        Self::protocol(e)
    }
}

impl From<skotiq_alpaca::AlpacaError> for DeviceOpError {
    fn from(e: skotiq_alpaca::AlpacaError) -> Self {
        Self::protocol(e)
    }
}

#[cfg(windows)]
impl From<skotiq_ascom::AscomError> for DeviceOpError {
    fn from(e: skotiq_ascom::AscomError) -> Self {
        Self::protocol(e)
    }
}

/// FFI edge mapping: each ops-layer kind as the FFI kind the host answers
/// with its own HTTP status (not found 404, not connected 409, unsupported
/// 501, bad parameter or id 400, state conflict 409, timeout 504). A 5xx on a
/// device precondition would invite a retry-on-5xx client to reissue a call
/// that cannot succeed. Hardware faults stay `OperationFailed`.
impl From<DeviceOpError> for SkotiqError {
    fn from(e: DeviceOpError) -> Self {
        match e {
            DeviceOpError::DeviceNotFound(id) => SkotiqError::device_not_found(id),
            DeviceOpError::NotConnected {
                device_id: Some(device_id),
                detail,
            } => SkotiqError::device_not_connected(device_id, detail),
            DeviceOpError::NotConnected {
                device_id: None,
                detail,
            } => SkotiqError::not_connected_unnamed(detail),
            DeviceOpError::Unsupported { detail } => SkotiqError::not_supported("", detail),
            DeviceOpError::InvalidParameter { detail } => SkotiqError::invalid_parameter(detail),
            DeviceOpError::InvalidState { device_id, detail } => {
                SkotiqError::device_busy(device_id, detail)
            }
            DeviceOpError::InvalidDeviceId { detail } => SkotiqError::invalid_device_id("", detail),
            DeviceOpError::Timeout { detail, .. } => SkotiqError::timeout(detail),
            DeviceOpError::ConnectFailed { device_id, detail } => {
                SkotiqError::connection_failed(device_id, detail)
            }
            other => SkotiqError::operation_failed(other.to_string()),
        }
    }
}

/// An ops-layer failure carried through a driver trait; [`DeviceOpError::from_driver`]
/// takes it back out unchanged.
impl From<DeviceOpError> for skotiq_device::DriverError {
    fn from(e: DeviceOpError) -> Self {
        skotiq_device::DriverError::failed(e.kind(), e)
    }
}

/// The FFI error back to the ops layer's kinds, for the operations that
/// answer through the FFI functions.
impl From<SkotiqError> for DeviceOpError {
    fn from(e: SkotiqError) -> Self {
        use crate::error::ErrorKind as K;
        let detail = e.to_string();
        match e.kind {
            K::DeviceNotFound => DeviceOpError::DeviceNotFound(e.message),
            K::NotConnected | K::Disconnected => DeviceOpError::NotConnected {
                device_id: None,
                detail,
            },
            K::NotSupported => DeviceOpError::Unsupported { detail },
            K::InvalidParameter | K::InvalidInput => DeviceOpError::InvalidParameter { detail },
            K::InvalidDeviceId => DeviceOpError::InvalidDeviceId { detail },
            K::Busy => DeviceOpError::InvalidState {
                device_id: e.device_id.unwrap_or_default(),
                detail,
            },
            K::Timeout => DeviceOpError::Timeout {
                device_id: None,
                detail,
            },
            _ => DeviceOpError::Hardware {
                device_id: None,
                detail,
            },
        }
    }
}

/// Lets a `Result<_, String>` caller keep compiling: a `DeviceOpError` renders
/// to its `Display` wire string.
impl From<DeviceOpError> for String {
    fn from(e: DeviceOpError) -> Self {
        e.to_string()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_failed_connect_crosses_the_ffi_as_a_connection_failure_of_its_device() {
        let failed = SkotiqError::from(DeviceOpError::ConnectFailed {
            device_id: "native:zwo:1".into(),
            detail: "camera in use".into(),
        });
        assert_eq!(failed.kind, crate::error::ErrorKind::ConnectionFailed);
        assert_eq!(failed.device_id.as_deref(), Some("native:zwo:1"));
        assert_eq!(failed.message, "camera in use");
        assert_eq!(
            failed.to_string(),
            "Device connection failed: native:zwo:1 - camera in use"
        );
    }

    #[test]
    fn display_matches_legacy_strings() {
        assert_eq!(
            DeviceOpError::device_not_found("ascom:Foo").to_string(),
            "Device not found: ascom:Foo"
        );
        assert_eq!(
            DeviceOpError::not_connected(None, "ASCOM mount not connected").to_string(),
            "ASCOM mount not connected"
        );
        assert_eq!(
            DeviceOpError::invalid_parameter("Invalid direction: up").to_string(),
            "Invalid direction: up"
        );
    }

    #[test]
    fn ffi_mapping_preserves_operation_failed_string() {
        let err = DeviceOpError::hardware(
            Some("alpaca:host:0:1".to_string()),
            "Failed to park Alpaca mount: boom",
        );
        let mapped: SkotiqError = err.into();
        match mapped {
            SkotiqError {
                kind: crate::error::ErrorKind::OperationFailed,
                message: s,
                ..
            } => {
                assert_eq!(s, "Failed to park Alpaca mount: boom");
            }
            other => panic!("expected OperationFailed, got {other:?}"),
        }
    }

    /// A not-connected device is a caller precondition, not a server fault
    /// (HTTP 409). The device's id and the driver's words both cross.
    #[test]
    fn ffi_mapping_forwards_not_connected_with_its_device_and_words() {
        let mapped = SkotiqError::from(DeviceOpError::not_connected(
            Some("sim_mount_1".to_string()),
            "Device not connected",
        ));
        assert_eq!(mapped.kind, crate::error::ErrorKind::NotConnected);
        assert_eq!(mapped.device_id.as_deref(), Some("sim_mount_1"));
        assert_eq!(mapped.message, "Device not connected");
        assert_eq!(
            mapped.to_string(),
            "Device not connected: sim_mount_1 - Device not connected"
        );
    }

    /// The driver-bare arms name no device: the id is absent and the
    /// driver's sentence is the message.
    #[test]
    fn ffi_mapping_not_connected_without_id_keeps_driver_detail() {
        let mapped = SkotiqError::from(DeviceOpError::not_connected(
            None,
            "INDI client not connected for ccd",
        ));
        assert_eq!(mapped.kind, crate::error::ErrorKind::NotConnected);
        assert_eq!(mapped.device_id, None);
        assert_eq!(mapped.message, "INDI client not connected for ccd");
        assert_eq!(
            mapped.to_string(),
            "Device not connected: INDI client not connected for ccd"
        );
    }

    /// A driver that names no device leaves the id absent, never empty.
    #[test]
    fn an_unnamed_device_is_absent_not_empty() {
        let unsupported = SkotiqError::from(DeviceOpError::Unsupported {
            detail: "live view".into(),
        });
        assert_eq!(unsupported.device_id, None);
        assert_eq!(
            unsupported.to_string(),
            "Operation not supported: live view on device "
        );
    }

    /// `DeviceNotFound` renders identically in both enums, so forwarding it
    /// changes the HTTP status (500 -> 404) without changing the wire message.
    #[test]
    fn ffi_mapping_device_not_found_is_message_identical() {
        let op_err = DeviceOpError::device_not_found("ascom:Foo");
        let legacy = op_err.to_string();
        let mapped: SkotiqError = op_err.into();
        match mapped {
            SkotiqError {
                kind: crate::error::ErrorKind::DeviceNotFound,
                ..
            } => {
                assert_eq!(mapped.to_string(), legacy);
                assert_eq!(mapped.to_string(), "Device not found: ascom:Foo");
            }
            other => panic!("expected DeviceNotFound, got {other:?}"),
        }
    }

    #[test]
    fn string_roundtrips_through_message_variant() {
        let from_helper: DeviceOpError = "boom from sub-helper".to_string().into();
        assert_eq!(from_helper.to_string(), "boom from sub-helper");
        let back: String = from_helper.into();
        assert_eq!(back, "boom from sub-helper");
    }

    fn variant(error: &DeviceOpError) -> String {
        format!("{error:?}")
            .chars()
            .take_while(|c| c.is_alphanumeric())
            .collect()
    }

    /// What each protocol error becomes on its way to the ops layer, through
    /// `?` (the protocol's conversion) and through a rig driver that keeps
    /// the protocol's words.
    fn protocol_cases() -> Vec<(
        &'static str,
        skotiq_device::DriverError,
        skotiq_device::DriverError,
    )> {
        use skotiq_alpaca::AlpacaError as A;
        use skotiq_device::DriverError;
        use skotiq_indi::IndiError as I;
        use std::time::Duration;
        fn indi(name: &'static str, e: I) -> (&'static str, DriverError, DriverError) {
            (
                name,
                DriverError::from(e.clone()),
                DriverError::failed(e.kind(), e),
            )
        }
        fn alpaca(
            name: &'static str,
            e: impl Fn() -> A,
        ) -> (&'static str, DriverError, DriverError) {
            (
                name,
                DriverError::from(e()),
                DriverError::failed(e().kind(), e()),
            )
        }
        let refused = || A::connection_refused("http://rig:11111", "refused");
        vec![
            indi("indi.not_connected", I::NotConnected),
            indi("indi.channel_closed", I::ChannelClosed("send".into())),
            indi("indi.reader_died", I::ReaderDied("eof".into())),
            indi("indi.gone", I::Gone("the server link dropped".into())),
            indi(
                "indi.connection_timeout",
                I::ConnectionTimeout {
                    host: "rig".into(),
                    port: 7624,
                    duration: Duration::from_secs(5),
                },
            ),
            indi(
                "indi.property_timeout",
                I::PropertyTimeout {
                    device: "Focuser".into(),
                    property: "ABS_FOCUS_POSITION".into(),
                    duration: Duration::from_secs(5),
                    last_state: None,
                },
            ),
            indi(
                "indi.permission_denied",
                I::PermissionDenied("CCD_TEMPERATURE".into()),
            ),
            indi(
                "indi.value_out_of_range",
                I::ValueOutOfRange {
                    device: "Focuser".into(),
                    property: "ABS_FOCUS_POSITION".into(),
                    element: "FOCUS_ABSOLUTE_POSITION".into(),
                    value: 9.0,
                    min: 0.0,
                    max: 5.0,
                },
            ),
            indi("indi.device_alert", I::DeviceAlert("CCD_EXPOSURE".into())),
            indi("indi.unavailable", I::Unavailable("no such control".into())),
            indi(
                "indi.incomplete",
                I::Incomplete("the move raised an alert".into()),
            ),
            alpaca("alpaca.not_connected", || A::NotConnected),
            alpaca("alpaca.connection_refused", refused),
            alpaca("alpaca.retry_refused", || A::RetryExhausted {
                attempts: 3,
                last_error: Box::new(refused()),
            }),
            alpaca("alpaca.retry_timeout", || A::RetryExhausted {
                attempts: 3,
                last_error: Box::new(A::timeout("get", 30)),
            }),
            alpaca("alpaca.timeout", || A::timeout("get", 30)),
            alpaca("alpaca.not_implemented", || A::DeviceError {
                code: 0x400,
                message: "the camera has no ReadoutModes".into(),
            }),
            alpaca("alpaca.invalid_value", || A::DeviceError {
                code: 0x401,
                message: "Dec out of range".into(),
            }),
            alpaca("alpaca.device_not_connected", || A::DeviceError {
                code: 0x407,
                message: "not connected".into(),
            }),
            alpaca("alpaca.parked", || A::DeviceError {
                code: 0x408,
                message: "the mount is parked".into(),
            }),
            alpaca("alpaca.http", || A::HttpError {
                status: 500,
                message: "boom".into(),
                retry_after: None,
            }),
            alpaca("alpaca.retry_other", || A::RetryExhausted {
                attempts: 3,
                last_error: Box::new(A::OperationFailed("boom".into())),
            }),
        ]
    }

    #[test]
    fn protocol_failures_reach_the_ops_layer_as_the_kind_they_name() {
        let table: Vec<String> = protocol_cases()
            .into_iter()
            .map(|(name, through_from, in_words)| {
                let from_words = through_from.to_string();
                let from = DeviceOpError::from(through_from);
                let kept = DeviceOpError::from(in_words);
                format!(
                    "{name}: {} | {} | {from_words}",
                    variant(&from),
                    variant(&kept)
                )
            })
            .collect();
        let expected = [
            "indi.not_connected: NotConnected | NotConnected | Not connected to INDI server",
            "indi.channel_closed: NotConnected | NotConnected | Channel closed: send",
            "indi.reader_died: NotConnected | NotConnected | Reader task died: eof",
            "indi.gone: NotConnected | NotConnected | the server link dropped",
            "indi.connection_timeout: Timeout | Timeout | Connection timeout: failed to connect to rig:7624 after 5s",
            "indi.property_timeout: Timeout | Timeout | Property timeout for Focuser.ABS_FOCUS_POSITION after 5s",
            "indi.permission_denied: Unsupported | Unsupported | Permission denied: CCD_TEMPERATURE",
            "indi.value_out_of_range: InvalidParameter | InvalidParameter | Value 9 out of range [0, 5] for Focuser.ABS_FOCUS_POSITION.FOCUS_ABSOLUTE_POSITION",
            "indi.device_alert: Hardware | Hardware | Device alert: CCD_EXPOSURE",
            "indi.unavailable: Hardware | Hardware | no such control",
            "indi.incomplete: Hardware | Hardware | the move raised an alert",
            "alpaca.not_connected: NotConnected | NotConnected | Not connected",
            "alpaca.connection_refused: NotConnected | NotConnected | Connection refused: http://rig:11111 - refused",
            "alpaca.retry_refused: NotConnected | NotConnected | Retry exhausted after 3 attempts: Connection refused: http://rig:11111 - refused",
            "alpaca.retry_timeout: Timeout | Timeout | Retry exhausted after 3 attempts: Connection timeout after 30ms during get",
            "alpaca.timeout: Timeout | Timeout | Connection timeout after 30ms during get",
            "alpaca.not_implemented: Unsupported | Unsupported | Device error 1024: the camera has no ReadoutModes",
            "alpaca.invalid_value: InvalidParameter | InvalidParameter | Device error 1025: Dec out of range",
            "alpaca.device_not_connected: NotConnected | NotConnected | Device error 1031: not connected",
            "alpaca.parked: Hardware | Hardware | Device error 1032: the mount is parked",
            "alpaca.http: Hardware | Hardware | HTTP error 500: boom",
            "alpaca.retry_other: Hardware | Hardware | Retry exhausted after 3 attempts: Operation failed: boom",
        ];
        assert_eq!(table, expected);
    }
}
