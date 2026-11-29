//! The process-wide event bus. Every component publishes onto it and the
//! Dart side streams it (`api::event_stream`). Each event carries a unique id
//! drawn from one process-wide sequence.

pub mod bus;
pub mod depthlock_events;
pub mod equipment;
pub mod guiding;
pub mod imaging;
pub mod sequencer;
pub mod system;
