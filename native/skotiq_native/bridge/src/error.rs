//! The one error every FFI function answers with: what kind of failure it
//! is, the device it concerns, whether trying again can help, and the
//! sentence a person reads. Dart decides by [ErrorKind] and shows
//! [SkotiqError::message]; the `Display` text is for logs and the
//! `Result<_, String>` paths inside Rust.

use flutter_rust_bridge::frb;
use std::fmt;

/// What kind of failure an FFI call answered with. Dart switches on it (the
/// host's HTTP status, a refusal answered its own way); it never reads the
/// words.
#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ErrorKind {
    /// No device has the id.
    DeviceNotFound,
    /// The device did not open.
    ConnectionFailed,
    /// The device is not connected.
    NotConnected,
    /// The device dropped its link.
    Disconnected,
    /// The device reported a fault.
    Hardware,
    /// The operation did not finish in the time allowed.
    Timeout,
    /// A caller-supplied parameter is not usable.
    InvalidParameter,
    /// The input data is not usable.
    InvalidInput,
    /// The device id is malformed for its driver.
    InvalidDeviceId,
    /// The operation failed.
    OperationFailed,
    /// The device or driver does not do this.
    NotSupported,
    /// The device is busy with another operation.
    Busy,
    /// The device cannot do this in the state it is in (a dither while
    /// guiding is paused). The message is the whole sentence, including what
    /// to do instead.
    InvalidState,
    /// A manual action released its hold, and another pause that took the
    /// run over meanwhile (weather, a safety or device pause, the operator)
    /// keeps it paused. The message names that pause in the words its origin
    /// gave ("weather turned unsafe").
    RunStillPaused,
    /// Image processing failed.
    Image,
    /// No image has been captured yet.
    NoImageAvailable,
    /// The exposure was canceled.
    ExposureCancelled,
    /// The camera delivered an exposure that validation rejected.
    ExposureFailed,
    /// A file could not be read or written.
    Io,
    /// A value could not be encoded or decoded.
    Serialization,
    /// A fault inside Skotiq.
    Internal,
    /// The operation was canceled.
    Cancelled,
    /// The async runtime did not start.
    RuntimeInitFailed,
    /// PHD2 answered `get_lock_position` without a numeric x and y.
    NoLockPosition,
    /// PHD2 has no guide star selected.
    NoStarSelected,
    /// The guide frame holds no star fit to guide on.
    NoGuideStarFound,
    /// The sequencer is running, paused, stopping or recovering.
    ExecutorNotIdle,
    /// The sequencer has no sequence loaded.
    NoSequenceLoaded,
    /// A manual action holds the run paused, and the command was not its
    /// release.
    RunHeldByAction,
    /// No DepthLock goal has the id.
    DepthLockNoSuchGoal,
    /// The caller's DepthLock goal revision is not the current one.
    DepthLockStaleRevision,
    /// DepthLock storage is not initialized.
    DepthLockUnavailable,
    /// Calibration frames brightened during the set: a light leak.
    LightLeak,
    /// The live stacker left a frame out because it did not align to the
    /// reference.
    LiveStackMisaligned,
    /// The live stacker left a frame out because it was taken through another
    /// filter than the stack's.
    LiveStackOtherFilter,
    /// The frame file handed to the live stacker could not be read.
    LiveStackUnreadable,
    /// The live stacker did not start: the reference frame holds fewer stars
    /// than alignment needs. The message ends with both counts, in the form
    /// `test_fixtures/ffi_replies/live_stack_too_few_reference_stars.json`
    /// holds.
    LiveStackTooFewReferenceStars,
}

impl ErrorKind {
    /// Whether trying the same call again can work.
    fn retryable(self) -> bool {
        use ErrorKind as K;
        matches!(
            self,
            K::ConnectionFailed
                | K::Disconnected
                | K::Hardware
                | K::Timeout
                | K::OperationFailed
                | K::Busy
                | K::RunStillPaused
                | K::NoLockPosition
                | K::NoStarSelected
                | K::NoGuideStarFound
                | K::ExecutorNotIdle
                | K::NoSequenceLoaded
                | K::RunHeldByAction
                | K::DepthLockNoSuchGoal
                | K::DepthLockStaleRevision
                | K::DepthLockUnavailable
        )
    }
}

/// The failure an FFI call answers with.
#[frb(dart_code = "
  @override
  String toString() => 'SkotiqError(${kind.name}): $message';
")]
#[derive(Debug, Clone, PartialEq)]
pub struct SkotiqError {
    pub kind: ErrorKind,
    /// The sentence a person reads: the driver's or the operation's own
    /// words. A device that is not found, or not connected with no words
    /// from its driver, is named here by its id.
    pub message: String,
    /// The device the failure concerns, when one does.
    pub device_id: Option<String>,
    /// Whether trying the same call again can work.
    pub retryable: bool,
}

impl SkotiqError {
    pub fn new(kind: ErrorKind, message: impl Into<String>) -> Self {
        SkotiqError {
            kind,
            message: message.into(),
            device_id: None,
            retryable: kind.retryable(),
        }
    }

    /// An empty `device_id` means the driver named no device: the id is
    /// absent, not an empty name.
    fn on_device(
        kind: ErrorKind,
        device_id: impl Into<String>,
        message: impl Into<String>,
    ) -> Self {
        let device_id = device_id.into();
        SkotiqError {
            device_id: (!device_id.is_empty()).then_some(device_id),
            ..Self::new(kind, message)
        }
    }

    /// A refusal a caller answers by its kind.
    pub fn refused(kind: ErrorKind, message: impl Into<String>) -> Self {
        Self::new(kind, message)
    }

    pub fn operation_failed(message: String) -> Self {
        Self::new(ErrorKind::OperationFailed, message)
    }

    pub fn image_error(message: String) -> Self {
        Self::new(ErrorKind::Image, message)
    }

    pub fn invalid_parameter(message: String) -> Self {
        Self::new(ErrorKind::InvalidParameter, message)
    }

    pub fn invalid_input(message: String) -> Self {
        Self::new(ErrorKind::InvalidInput, message)
    }

    pub fn invalid_state(message: String) -> Self {
        Self::new(ErrorKind::InvalidState, message)
    }

    pub fn timeout(message: String) -> Self {
        Self::new(ErrorKind::Timeout, message)
    }

    pub fn internal(message: String) -> Self {
        Self::new(ErrorKind::Internal, message)
    }

    pub fn io_error(message: String) -> Self {
        Self::new(ErrorKind::Io, message)
    }

    pub fn serialization_error(message: String) -> Self {
        Self::new(ErrorKind::Serialization, message)
    }

    pub fn runtime_init_failed(message: String) -> Self {
        Self::new(ErrorKind::RuntimeInitFailed, message)
    }

    pub fn no_image_available() -> Self {
        Self::new(ErrorKind::NoImageAvailable, "")
    }

    pub fn exposure_cancelled() -> Self {
        Self::new(ErrorKind::ExposureCancelled, "")
    }

    pub fn cancelled() -> Self {
        Self::new(ErrorKind::Cancelled, "")
    }

    /// `paused_by` in the words its origin gave ("weather turned unsafe").
    pub fn run_still_paused(paused_by: String) -> Self {
        Self::new(ErrorKind::RunStillPaused, paused_by)
    }

    pub fn device_not_found(device_id: String) -> Self {
        Self::on_device(ErrorKind::DeviceNotFound, device_id.clone(), device_id)
    }

    /// `who` is the device id, or the driver's own words when it named none.
    pub fn not_connected(who: String) -> Self {
        Self::on_device(ErrorKind::NotConnected, who.clone(), who)
    }

    /// `device_id` is not connected; `detail` is the driver's words.
    pub(crate) fn device_not_connected(
        device_id: impl Into<String>,
        detail: impl Into<String>,
    ) -> Self {
        Self::on_device(ErrorKind::NotConnected, device_id, detail)
    }

    /// Not connected, in the driver's words, with no device named.
    pub(crate) fn not_connected_unnamed(detail: impl Into<String>) -> Self {
        Self::new(ErrorKind::NotConnected, detail)
    }

    pub fn connection_failed(device_id: impl Into<String>, reason: impl Into<String>) -> Self {
        Self::on_device(ErrorKind::ConnectionFailed, device_id, reason)
    }

    pub fn device_disconnected(device_id: impl Into<String>, reason: impl Into<String>) -> Self {
        Self::on_device(ErrorKind::Disconnected, device_id, reason)
    }

    pub fn hardware_error(device_id: impl Into<String>, message: impl Into<String>) -> Self {
        Self::on_device(ErrorKind::Hardware, device_id, message)
    }

    /// `device_id` may be empty when the id itself is what could not be read.
    pub fn invalid_device_id(device_id: impl Into<String>, reason: impl Into<String>) -> Self {
        Self::on_device(ErrorKind::InvalidDeviceId, device_id, reason)
    }

    /// `device_id` may be empty when the driver named no device.
    pub fn not_supported(device_id: impl Into<String>, operation: impl Into<String>) -> Self {
        Self::on_device(ErrorKind::NotSupported, device_id, operation)
    }

    pub fn device_busy(device_id: impl Into<String>, current_operation: impl Into<String>) -> Self {
        Self::on_device(ErrorKind::Busy, device_id, current_operation)
    }

    pub fn exposure_failed(camera_id: impl Into<String>, reason: impl Into<String>) -> Self {
        Self::on_device(ErrorKind::ExposureFailed, camera_id, reason)
    }

    /// `operation` on `device_id` did not finish within `timeout_secs`.
    pub fn device_timeout(
        device_id: impl Into<String>,
        operation: &str,
        timeout_secs: f64,
    ) -> Self {
        let device_id = device_id.into();
        let message = format!("{device_id} timed out after {timeout_secs}s during {operation}");
        Self::on_device(ErrorKind::Timeout, device_id, message)
    }
}

impl fmt::Display for SkotiqError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        use ErrorKind as K;
        let m = &self.message;
        let id = self.device_id.as_deref().unwrap_or_default();
        match self.kind {
            K::DeviceNotFound => write!(f, "Device not found: {m}"),
            K::ConnectionFailed => write!(f, "Device connection failed: {id} - {m}"),
            K::NotConnected => match self.device_id.as_deref() {
                Some(id) if id != m => write!(f, "Device not connected: {id} - {m}"),
                _ => write!(f, "Device not connected: {m}"),
            },
            K::Disconnected => write!(f, "Device disconnected unexpectedly: {id} - {m}"),
            K::Hardware => write!(f, "Hardware error: {id} - {m}"),
            K::Timeout => write!(f, "Operation timed out: {m}"),
            K::InvalidParameter => write!(f, "Invalid parameter: {m}"),
            K::InvalidInput | K::LightLeak => write!(f, "Invalid input: {m}"),
            K::InvalidDeviceId => write!(f, "Invalid device ID: {id} - {m}"),
            K::NotSupported => write!(f, "Operation not supported: {m} on device {id}"),
            K::Busy => write!(f, "Device busy: {id} - {m}"),
            K::RunStillPaused => write!(f, "Operation failed: The run is still paused: {m}."),
            K::InvalidState => write!(f, "{m}"),
            K::Image => write!(f, "Image processing error: {m}"),
            K::LiveStackMisaligned
            | K::LiveStackOtherFilter
            | K::LiveStackUnreadable
            | K::LiveStackTooFewReferenceStars => write!(f, "Image error: {m}"),
            K::NoImageAvailable => write!(f, "No image available"),
            K::ExposureCancelled => write!(f, "Exposure cancelled"),
            K::ExposureFailed => write!(f, "Exposure failed: {id} - {m}"),
            K::Io => write!(f, "File I/O error: {m}"),
            K::Serialization => write!(f, "Serialization error: {m}"),
            K::Internal => write!(f, "Internal error: {m}"),
            K::Cancelled => write!(f, "Operation cancelled"),
            K::RuntimeInitFailed => write!(f, "Runtime initialization failed: {m}"),
            K::OperationFailed
            | K::NoLockPosition
            | K::NoStarSelected
            | K::NoGuideStarFound
            | K::ExecutorNotIdle
            | K::NoSequenceLoaded
            | K::RunHeldByAction
            | K::DepthLockNoSuchGoal
            | K::DepthLockStaleRevision
            | K::DepthLockUnavailable => write!(f, "Operation failed: {m}"),
        }
    }
}

impl std::error::Error for SkotiqError {}

impl From<std::io::Error> for SkotiqError {
    fn from(e: std::io::Error) -> Self {
        SkotiqError::io_error(e.to_string())
    }
}

impl From<anyhow::Error> for SkotiqError {
    fn from(e: anyhow::Error) -> Self {
        SkotiqError::internal(e.to_string())
    }
}

impl From<tokio::time::error::Elapsed> for SkotiqError {
    fn from(_: tokio::time::error::Elapsed) -> Self {
        SkotiqError::timeout("Operation timed out".to_string())
    }
}

impl From<tokio::task::JoinError> for SkotiqError {
    fn from(e: tokio::task::JoinError) -> Self {
        if e.is_cancelled() {
            SkotiqError::cancelled()
        } else if e.is_panic() {
            SkotiqError::internal("Task panicked".to_string())
        } else {
            SkotiqError::internal(format!("Task join error: {}", e))
        }
    }
}

impl From<String> for SkotiqError {
    fn from(s: String) -> Self {
        SkotiqError::internal(s)
    }
}

impl From<&str> for SkotiqError {
    fn from(s: &str) -> Self {
        SkotiqError::internal(s.to_string())
    }
}

impl From<skotiq_processing::json_call::JsonCallError> for SkotiqError {
    fn from(e: skotiq_processing::json_call::JsonCallError) -> Self {
        use skotiq_processing::json_call::JsonCallError;
        match e {
            JsonCallError::Args(m) => SkotiqError::invalid_input(m),
            JsonCallError::Failed(m) => SkotiqError::operation_failed(m),
            JsonCallError::Encode(m) => SkotiqError::serialization_error(m),
            JsonCallError::Cancelled(outcome) => SkotiqError::new(ErrorKind::Cancelled, outcome),
        }
    }
}

impl From<SkotiqError> for String {
    fn from(e: SkotiqError) -> Self {
        e.to_string()
    }
}

impl From<&SkotiqError> for String {
    fn from(e: &SkotiqError) -> Self {
        e.to_string()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Rust-side strings (logs, `Result<_, String>` callers) read as they did
    /// when each kind was its own enum variant.
    #[test]
    fn each_kind_renders_in_its_old_words() {
        let cases: Vec<(SkotiqError, &str)> = vec![
            (
                SkotiqError::device_not_found("cam".into()),
                "Device not found: cam",
            ),
            (
                SkotiqError::connection_failed("cam", "busy"),
                "Device connection failed: cam - busy",
            ),
            (
                SkotiqError::not_connected("cam".into()),
                "Device not connected: cam",
            ),
            (
                SkotiqError::device_disconnected("cam", "cable"),
                "Device disconnected unexpectedly: cam - cable",
            ),
            (
                SkotiqError::hardware_error("cam", "jam"),
                "Hardware error: cam - jam",
            ),
            (
                SkotiqError::timeout("slew".into()),
                "Operation timed out: slew",
            ),
            (
                SkotiqError::invalid_parameter("gain".into()),
                "Invalid parameter: gain",
            ),
            (
                SkotiqError::invalid_input("nope".into()),
                "Invalid input: nope",
            ),
            (
                SkotiqError::refused(ErrorKind::LightLeak, "light leak: 3 of 9"),
                "Invalid input: light leak: 3 of 9",
            ),
            (
                SkotiqError::invalid_device_id("", "bad id"),
                "Invalid device ID:  - bad id",
            ),
            (
                SkotiqError::not_supported("", "readout"),
                "Operation not supported: readout on device ",
            ),
            (
                SkotiqError::device_busy("foc", "moving"),
                "Device busy: foc - moving",
            ),
            (
                SkotiqError::operation_failed("boom".into()),
                "Operation failed: boom",
            ),
            (
                SkotiqError::refused(ErrorKind::NoLockPosition, "no lock"),
                "Operation failed: no lock",
            ),
            (
                SkotiqError::run_still_paused("weather turned unsafe".into()),
                "Operation failed: The run is still paused: weather turned unsafe.",
            ),
            (
                SkotiqError::invalid_state("Resume first.".into()),
                "Resume first.",
            ),
            (
                SkotiqError::image_error("stride".into()),
                "Image processing error: stride",
            ),
            (
                SkotiqError::refused(ErrorKind::LiveStackMisaligned, "off"),
                "Image error: off",
            ),
            (SkotiqError::no_image_available(), "No image available"),
            (SkotiqError::exposure_cancelled(), "Exposure cancelled"),
            (
                SkotiqError::exposure_failed("cam", "saturated"),
                "Exposure failed: cam - saturated",
            ),
            (SkotiqError::io_error("gone".into()), "File I/O error: gone"),
            (
                SkotiqError::serialization_error("json".into()),
                "Serialization error: json",
            ),
            (SkotiqError::internal("bug".into()), "Internal error: bug"),
            (SkotiqError::cancelled(), "Operation cancelled"),
            (
                SkotiqError::runtime_init_failed("tokio".into()),
                "Runtime initialization failed: tokio",
            ),
        ];
        for (error, words) in cases {
            assert_eq!(error.to_string(), words, "{:?}", error.kind);
        }
    }
}
