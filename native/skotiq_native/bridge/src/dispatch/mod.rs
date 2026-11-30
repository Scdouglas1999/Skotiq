//! The old path of [`crate::device_manager::error`]. Files that packages
//! running beside the device-registry move still edit name it; the
//! integrator points them at `device_manager::error` and removes this.

pub(crate) use crate::device_manager::error;
