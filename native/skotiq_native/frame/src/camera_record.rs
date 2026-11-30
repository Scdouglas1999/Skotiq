//! What a camera's own raw file says about a frame beyond its pixels and the
//! exposure settings: the lens, the black level the samples still carry and
//! what its temperature reading measures. A raw file read from disk and a
//! frame a DSLR or mirrorless driver decoded carry the same record, so their
//! FITS headers get the same cards.

use serde::{Deserialize, Serialize};

/// Where a frame's temperature reading comes from.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum TemperatureSource {
    Sensor,
    CameraBody,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct RawCameraRecord {
    /// The lens as the camera names it; `None` on a telescope adapter.
    pub lens: Option<String>,
    /// The lens f-number.
    pub f_number: Option<f32>,
    /// The black level, in ADU, over the whole filter cell. The samples are
    /// stored with it, not subtracted.
    pub black_level: Option<u32>,
    pub temperature_source: Option<TemperatureSource>,
}
