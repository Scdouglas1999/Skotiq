//! The kinds of device Skotiq drives.

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum DeviceKind {
    Camera,
    Mount,
    Focuser,
    FilterWheel,
    Guider,
    Dome,
    Rotator,
    Weather,
    SafetyMonitor,
    Switch,
    CoverCalibrator,
}

impl DeviceKind {
    pub const ALL: [DeviceKind; 11] = [
        DeviceKind::Camera,
        DeviceKind::Mount,
        DeviceKind::Focuser,
        DeviceKind::FilterWheel,
        DeviceKind::Guider,
        DeviceKind::Dome,
        DeviceKind::Rotator,
        DeviceKind::Weather,
        DeviceKind::SafetyMonitor,
        DeviceKind::Switch,
        DeviceKind::CoverCalibrator,
    ];

    /// The kind as the hotplug events name it (`device_class`), which the
    /// app keys off.
    pub fn wire_name(self) -> &'static str {
        match self {
            DeviceKind::Camera => "camera",
            DeviceKind::Mount => "mount",
            DeviceKind::Focuser => "focuser",
            DeviceKind::FilterWheel => "filterWheel",
            DeviceKind::Rotator => "rotator",
            DeviceKind::Dome => "dome",
            DeviceKind::Weather => "weather",
            DeviceKind::SafetyMonitor => "safetyMonitor",
            DeviceKind::CoverCalibrator => "coverCalibrator",
            DeviceKind::Switch => "switch",
            DeviceKind::Guider => "guider",
        }
    }

    /// The kind in a sentence: "dome", "safety monitor".
    pub fn noun(self) -> String {
        self.as_str().to_lowercase()
    }

    pub fn as_str(&self) -> &'static str {
        match self {
            DeviceKind::Camera => "Camera",
            DeviceKind::Mount => "Mount",
            DeviceKind::Focuser => "Focuser",
            DeviceKind::FilterWheel => "Filter Wheel",
            DeviceKind::Guider => "Guider",
            DeviceKind::Dome => "Dome",
            DeviceKind::Rotator => "Rotator",
            DeviceKind::Weather => "Weather",
            DeviceKind::SafetyMonitor => "Safety Monitor",
            DeviceKind::Switch => "Switch",
            DeviceKind::CoverCalibrator => "Cover Calibrator",
        }
    }
}

#[cfg(test)]
mod all_list_tests {
    #[test]
    fn all_names_every_variant() {
        skotiq_wire_fixtures::assert_lists_every_variant!(
            super::DeviceKind::ALL,
            [
                super::DeviceKind::Camera,
                super::DeviceKind::Mount,
                super::DeviceKind::Focuser,
                super::DeviceKind::FilterWheel,
                super::DeviceKind::Guider,
                super::DeviceKind::Dome,
                super::DeviceKind::Rotator,
                super::DeviceKind::Weather,
                super::DeviceKind::SafetyMonitor,
                super::DeviceKind::Switch,
                super::DeviceKind::CoverCalibrator
            ]
        );
    }
}
