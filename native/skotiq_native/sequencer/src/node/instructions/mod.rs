//! The leaf nodes' own code: the instructions whose node does more than run
//! one `crate::instructions` procedure, and each node's saved configuration
//! (`<node>::wire`). [`crate::node::registry`] runs them all.

pub mod autofocus;
pub mod calibrator_on;
pub mod center;
pub mod change_filter;
pub mod cool_camera;
pub mod delay;
pub mod dither;
pub mod expose;
pub mod flat_wizard;
pub mod live_stacking;
pub mod meridian_flip;
pub mod move_rotator;
pub mod notification;
pub mod open_cover;
pub mod open_dome;
pub mod plugin_node;
pub mod polar_alignment;
pub mod run_script;
pub mod science_photometry;
pub mod slew;
pub mod smart_exposure;
pub mod start_guiding;
pub mod wait_for_time;
pub mod warm_camera;
