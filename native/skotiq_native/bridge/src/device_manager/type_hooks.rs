//! What a device type does around its connect and its close, beside its
//! [`policy`](super::policy::policy). A reconnect keeps what the device held
//! and reports what the device says (owner rules): a camera gets back its
//! cooler, gain and offset, a mount keeps its tracking and is never moved.

use crate::device::{DeviceInfo, DeviceKind};
use crate::device_manager::{DeviceManager, HeldTracking};

impl DeviceManager {
    /// Before the connect is announced and before anything else reaches the
    /// device: a camera restores what it held (a reopened sensor warms from
    /// the moment its cooler stopped). Whether a camera cooler came back on.
    pub(super) async fn before_announcing(&self, info: &DeviceInfo) -> bool {
        match info.device_type {
            DeviceKind::Camera => self.restore_camera_state(info).await,
            _ => false,
        }
    }

    /// Once the connect is announced: a camera publishes its gain, offset
    /// and binning (a client that links later learns them from this) and
    /// says when it reports no pixel size; a mount is watched by the motion
    /// guard (`motion_guard`) for moving on its own or losing its position.
    pub(super) async fn on_announced(&self, info: &DeviceInfo) {
        match info.device_type {
            DeviceKind::Camera => {
                self.publish_camera_settings(&info.id).await;
                self.publish_unknown_pixel_size_notice(&info.id).await;
            }
            DeviceKind::Mount => crate::device_manager::motion_guard::ensure_sampler(),
            _ => {}
        }
    }

    /// Once the heartbeat watches the device: a mount keeps the tracking it
    /// had at its last disconnect (`keep_state`) and is checked; a camera's
    /// cooler is checked, unless this connect just switched it back on and
    /// it has not settled.
    pub(super) async fn on_monitored(
        &self,
        info: &DeviceInfo,
        held_tracking: Option<HeldTracking>,
        cooler_restored: bool,
    ) {
        match info.device_type {
            DeviceKind::Mount => {
                self.keep_mount_tracking(info, held_tracking).await;
                self.check_mount_after_connect(info);
            }
            DeviceKind::Camera if !cooler_restored => self.check_cooler_at_connect(info).await,
            _ => {}
        }
    }

    /// Before a device is released for good: a camera whose cooler was
    /// switched off for the disconnect gets it back at its next connect.
    pub(super) async fn on_closing(&self, device_id: &str) {
        self.keep_cooler_through_disconnect(device_id).await;
    }
}
