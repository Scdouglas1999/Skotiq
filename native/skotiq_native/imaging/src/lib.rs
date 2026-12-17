//! Image processing and analysis: calibration, debayering, statistics, star
//! detection, registration, integration and the Darkroom recipes. Frames and
//! their files come from `skotiq_frame_codec`, re-exported here.

mod airmass;
pub mod background_extraction;
pub mod calibration;
pub mod calibration_master_stream;
pub mod calibration_masters;
pub mod color_calibration;
mod common_coverage;
pub mod deconvolution;
pub mod defect_map;
pub mod depthlock;
pub mod detection_plane;
pub mod difference_image;
pub mod drizzle;

mod debayer;
pub mod defocus_rings;
mod display;
mod frame_cutouts;
mod frame_shape;
mod frame_validation;
pub mod frame_weighting;
pub mod integration;
pub use stacking::live_stack_color;
pub mod live_stack_stretch;
pub mod master_accumulation;
pub mod mosaic_stitch;
pub mod normalization;
pub mod numeric;
pub mod optimizer;
pub mod product_header;
mod raster;
pub mod recipe;
pub mod registration;
mod resample;
pub mod sky_atlas;
pub mod stack_master;
pub mod stacking;
mod star_detect;
mod stats;
pub mod temporal_flats;
mod trail;

pub use airmass::calculate_airmass;
pub use background_extraction::*;
pub use calibration::*;
pub use calibration_masters::*;
pub use color_calibration::*;
pub use debayer::*;
pub use deconvolution::*;
pub use defocus_rings::{find_defocus_rings, DefocusRing, DefocusRings, RingSearchConfig};
pub use detection_plane::{ChannelCollapse, DetectionPlane, Quantize};
pub use difference_image::*;
pub use display::{display_mosaic, display_pixels, DisplayPixels};
pub use drizzle::*;
pub use frame_cutouts::read_frame_cutouts;
pub use frame_shape::*;
pub use frame_validation::*;
pub use frame_weighting::*;
pub use integration::*;
pub use master_accumulation::*;
pub use mosaic_stitch::*;
pub use normalization::*;
pub use optimizer::*;
pub use product_header::{
    acquisition, copy_optics_cards, CalibrationMarks, MasterHeader, MasterProvenance, ProductCards,
};
pub use raster::{write_raster, RasterError, RasterFormat, DEFAULT_JPEG_QUALITY};
pub use registration::*;
pub use skotiq_frame::{
    Acquisition, AgreementPolicy, BayerColor, BayerPattern, CardReading, ColorFilterArray,
    Disagreement, ExposureTolerance, FrameKind, FrameType, NumberMatch, Setting, XTransPattern,
};
pub use skotiq_frame_codec::*;
pub use sky_atlas::*;
pub use stats::*;
pub use trail::{measure_frame_trail, FrameTrail, TRAIL_MIN_AXIS_RATIO};
