//! Instruction execution implementations
//!
//! These functions implement the actual device control for sequencer instructions.
//! They use the DeviceOps trait to communicate with real or simulated hardware.
//! Each instruction lives in its own child module; the `pub use` globs give
//! them all one `crate::instructions::…` path.

use crate::device_ops::{ImageData, SharedDeviceOps};
use crate::*;
use std::path::PathBuf;
use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc,
};
use std::time::Duration;
use tokio::sync::mpsc;
use tokio::time::sleep;

mod autofocus;
mod autofocus_progress;
mod center;
mod coarse_focus;
mod context;
mod cooling;
mod cover_calibrator;
mod cursor;
mod delay;
mod device_retry;
mod disconnect;
mod dither;
mod dome;
mod expose;
mod filter;
mod focuser_calibration;
mod frame_capture;
mod frame_context;
mod gating;
mod grading;
mod guiding;
mod light_filter;
mod meridian_flip;
mod meridian_gate;
mod notification;
mod park;
mod polar_align;
mod pre_meridian_hold;
mod rotator;
mod save_path;
mod script;
mod slew;
mod slew_wait;
mod wait;
mod wait_time;

pub use autofocus::*;
pub use autofocus_progress::*;
pub use center::*;
pub(crate) use coarse_focus::*;
pub use context::*;
pub use cooling::*;
pub use cover_calibrator::*;
pub use cursor::*;
pub use delay::*;
pub use device_retry::*;
pub(crate) use disconnect::*;
pub use dither::*;
pub use dome::*;
pub use expose::*;
pub use filter::*;
pub use focuser_calibration::*;
pub(crate) use frame_capture::*;
pub(crate) use frame_context::*;
pub use frame_context::{sample_frame_context, CaptureFacts};
pub use gating::*;
pub use grading::*;
pub use guiding::*;
pub use light_filter::*;
pub use meridian_flip::*;
pub(crate) use meridian_gate::*;
pub use notification::*;
pub use park::*;
pub use polar_align::*;
pub(crate) use pre_meridian_hold::*;
pub use rotator::*;
pub(crate) use save_path::*;
pub use script::*;
pub use slew::*;
pub(crate) use slew_wait::*;
pub use wait::*;
pub use wait_time::*;

#[cfg(test)]
mod tests;
