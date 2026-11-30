//! The words every crate uses about a frame, below the drivers, imaging, the
//! sequencer and the bridge: the color filter array of a one-shot-color
//! sensor ([`cfa`]), the filter-name rule ([`filter_name`]), what a frame is
//! ([`frame_type`]), what its `IMAGETYP` card says it is ([`frame_kind`]),
//! whether two frames were taken the same way ([`acquisition`]) and what a
//! camera's raw file records beside the pixels ([`camera_record`]).

pub mod acquisition;
pub mod camera_record;
pub mod cfa;
pub mod filter_name;
pub mod frame_kind;
pub mod frame_type;

pub use acquisition::{
    Acquisition, AgreementPolicy, Disagreement, ExposureTolerance, NumberMatch, Setting,
};
pub use camera_record::{RawCameraRecord, TemperatureSource};
pub use cfa::{BayerColor, BayerPattern, ColorFilterArray, XTransPattern};
pub use filter_name::{filter_bands, match_filter_slot, same_filter, FilterSlotMatch};
pub use frame_kind::{CardReading, FrameKind};
pub use frame_type::FrameType;
