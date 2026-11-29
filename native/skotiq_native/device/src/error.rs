//! The error every driver returns.

#[derive(Debug, thiserror::Error)]
pub enum DriverError {
    #[error("Device not connected")]
    NotConnected,

    #[error("Device disconnected")]
    Disconnected,

    #[error("Device not found: {0}")]
    DeviceNotFound(String),

    #[error("Invalid device: {0}")]
    InvalidDevice(String),

    /// The vendor SDK no longer lists the device, so a cached device list
    /// that offers it is out of date. Worded as an invalid device.
    #[error("Invalid device: {0}")]
    NotEnumerated(String),

    #[error("SDK error: {0}")]
    SdkError(String),

    /// The device still answers, but its SDK session is broken: it takes no
    /// exposure until it is closed and opened again. Worded as an SDK error.
    #[error("SDK error: {0}")]
    SessionLost(String),

    /// The file asked for is not on the device (a camera whose memory was
    /// cleared). Worded as an SDK error.
    #[error("SDK error: {0}")]
    FileGone(String),

    #[error("SDK not loaded")]
    SdkNotLoaded,

    #[error("SDK not installed: {0}")]
    SdkNotInstalled(String),

    #[error("Invalid parameter: {0}")]
    InvalidParameter(String),

    #[error("Operation not supported")]
    NotSupported,

    #[error("Operation timeout: {0}")]
    Timeout(String),

    #[error("IO error: {0}")]
    Io(#[from] std::io::Error),

    #[error("Unknown error: {0}")]
    Unknown(String),

    /// A failure in the words of the protocol client or layer that produced
    /// it, of the kind that layer decided.
    #[error("{source}")]
    Failed {
        kind: FailureKind,
        source: Box<dyn std::error::Error + Send + Sync>,
    },
}

/// What kind of failure a driver error is, whatever words it carries.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FailureKind {
    NotConnected,
    Disconnected,
    NotSupported,
    InvalidParameter,
    InvalidDevice,
    Timeout,
    /// See [`DriverError::SessionLost`].
    SessionLost,
    /// See [`DriverError::FileGone`].
    FileGone,
    /// The device refused because it is busy with an earlier command (a
    /// focuser that is still moving). It is free again once that ends.
    Busy,
    /// A device, SDK, protocol or host fault of no other kind.
    Fault,
}

impl DriverError {
    /// A failure of `kind` in the words of `source`.
    pub fn failed(
        kind: FailureKind,
        source: impl Into<Box<dyn std::error::Error + Send + Sync>>,
    ) -> Self {
        DriverError::Failed {
            kind,
            source: source.into(),
        }
    }

    /// A fault of no other kind, in the words of `source`.
    pub fn fault(source: impl Into<Box<dyn std::error::Error + Send + Sync>>) -> Self {
        Self::failed(FailureKind::Fault, source)
    }

    pub fn kind(&self) -> FailureKind {
        match self {
            DriverError::NotConnected => FailureKind::NotConnected,
            DriverError::Disconnected => FailureKind::Disconnected,
            DriverError::NotSupported => FailureKind::NotSupported,
            DriverError::InvalidParameter(_) => FailureKind::InvalidParameter,
            DriverError::DeviceNotFound(_)
            | DriverError::InvalidDevice(_)
            | DriverError::NotEnumerated(_) => FailureKind::InvalidDevice,
            DriverError::Timeout(_) => FailureKind::Timeout,
            DriverError::SessionLost(_) => FailureKind::SessionLost,
            DriverError::FileGone(_) => FailureKind::FileGone,
            DriverError::SdkError(_)
            | DriverError::SdkNotLoaded
            | DriverError::SdkNotInstalled(_)
            | DriverError::Io(_)
            | DriverError::Unknown(_) => FailureKind::Fault,
            DriverError::Failed { kind, .. } => *kind,
        }
    }

    /// The device is closed: it says it is not connected or was disconnected.
    pub fn is_closed(&self) -> bool {
        matches!(
            self.kind(),
            FailureKind::NotConnected | FailureKind::Disconnected
        )
    }
}
