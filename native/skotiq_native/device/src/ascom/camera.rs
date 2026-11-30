//! What the ICameraV4 members mean, decided once for both ASCOM transports.
//!
//! The COM wrapper (`bridge/src/ascom_wrapper/camera.rs`) and the Alpaca
//! camera driver (`alpaca/src/camera_driver.rs`) read and write the same
//! members; the rules here say how a request becomes member values and
//! how member values become what Skotiq reports, so the two cannot drift.
//! References: ASCOM Master Interfaces 1.1.0 (ICameraV4) and ConformU's
//! `CameraTester.cs`.

use crate::ascom::sensor_type::{bayer_pattern_from_sensor, is_colour_sensor};
use crate::{DriverError, FrameType, ImageMetadata, SensorInfo, SubFrame};

/// The `Light` argument of `StartExposure`: false for frames taken with the
/// shutter closed. A camera without a shutter ignores it, and only a dark
/// exposure may be shorter than `ExposureMin` (a bias may be 0 s).
pub fn exposes_to_light(frame_type: FrameType) -> bool {
    !matches!(
        frame_type,
        FrameType::Dark | FrameType::Bias | FrameType::DarkFlat
    )
}

/// What reading one member told about it.
#[derive(Debug, Clone, PartialEq)]
pub enum Probe<T> {
    Value(T),
    /// The driver says it has no such member (`NotImplemented`).
    Absent,
    /// The member exists but gave no value: ConformU counts a member that
    /// throws `InvalidOperation` as implemented, and a read that failed for
    /// any other reason says nothing about the member.
    NoValue,
}

impl<T> From<Result<T, DriverError>> for Probe<T> {
    fn from(read: Result<T, DriverError>) -> Self {
        match read {
            Ok(value) => Probe::Value(value),
            Err(e) if e.kind() == crate::FailureKind::NotSupported => Probe::Absent,
            Err(_) => Probe::NoValue,
        }
    }
}

impl<T> Probe<T> {
    fn exists(&self) -> bool {
        !matches!(self, Probe::Absent)
    }

    fn value(self) -> Option<T> {
        match self {
            Probe::Value(value) => Some(value),
            _ => None,
        }
    }
}

/// How a camera offers `Gain` or `Offset`: the three modes of ICameraV4.
///
/// In the index mode the property is a position in a list of named settings
/// (`Gains`, `Offsets`). When every name is an ISO speed (a DSLR behind an
/// ASCOM driver: "ISO 100", "ISO 800"), Skotiq reads and writes the ISO number
/// and the index stays on the wire, as for DSLRs on their own drivers. Other
/// names ("Low", "HCG") have no number, so Skotiq uses the index itself.
#[derive(Debug, Clone, PartialEq, Default)]
pub enum CameraControl {
    /// Neither the property nor its list is implemented.
    #[default]
    Absent,
    /// The property is a position in this list of names.
    Named(Vec<String>),
    /// The property is a number, within `GainMin..=GainMax` when the driver
    /// reports the limits.
    Value { range: Option<(i32, i32)> },
}

impl CameraControl {
    /// The mode the four members of one control show. `value` is `Gain`,
    /// `names` is `Gains`, `min`/`max` are `GainMin`/`GainMax` (or the offset
    /// ones).
    pub fn detect(
        value: Probe<i32>,
        names: Probe<Vec<String>>,
        min: Probe<i32>,
        max: Probe<i32>,
    ) -> Self {
        match names {
            Probe::Value(names) if !names.is_empty() => return CameraControl::Named(names),
            _ => {}
        }
        if !value.exists() && !min.exists() && !max.exists() {
            return CameraControl::Absent;
        }
        let range = match (min.value(), max.value()) {
            (Some(min), Some(max)) if min <= max => Some((min, max)),
            _ => None,
        };
        CameraControl::Value { range }
    }

    pub fn is_present(&self) -> bool {
        !matches!(self, CameraControl::Absent)
    }

    /// The ISO speeds of an index-mode control whose names are all ISO
    /// speeds, with the index each one has on the wire, lowest speed first.
    /// Empty for every other control.
    fn iso_positions(&self) -> Vec<(i32, i32)> {
        let CameraControl::Named(names) = self else {
            return Vec::new();
        };
        let mut positions = Vec::with_capacity(names.len());
        for (index, name) in names.iter().enumerate() {
            match iso_speed(name) {
                Some(iso) => positions.push((iso, index as i32)),
                None if name.trim().eq_ignore_ascii_case("auto")
                    || name.trim().eq_ignore_ascii_case("iso auto") => {}
                None => return Vec::new(),
            }
        }
        positions.sort_unstable();
        positions
    }

    /// The camera's selectable ISO speeds, lowest first; empty unless the
    /// control is an ISO list.
    pub fn iso_speeds(&self) -> Vec<i32> {
        self.iso_positions()
            .into_iter()
            .map(|(iso, _)| iso)
            .collect()
    }

    /// The values Skotiq may request, inclusive.
    pub fn range(&self) -> Option<(i32, i32)> {
        match self {
            CameraControl::Absent => None,
            CameraControl::Value { range } => *range,
            CameraControl::Named(names) => {
                let isos = self.iso_positions();
                match (isos.first(), isos.last()) {
                    (Some(lowest), Some(highest)) => Some((lowest.0, highest.0)),
                    _ => Some((0, names.len() as i32 - 1)),
                }
            }
        }
    }

    /// The value to write to the property for a requested setting. An ISO
    /// request between two listed speeds takes the nearest one.
    pub fn to_wire(&self, requested: i32, what: &str) -> Result<i32, DriverError> {
        match self {
            CameraControl::Absent => Err(DriverError::NotSupported),
            CameraControl::Value { range } => match range {
                Some((min, max)) if requested < *min || requested > *max => {
                    Err(DriverError::InvalidParameter(format!(
                        "{what} {requested} is outside the camera's range {min} to {max}"
                    )))
                }
                _ => Ok(requested),
            },
            CameraControl::Named(names) => {
                let isos = self.iso_positions();
                if let Some(&(_, index)) = isos
                    .iter()
                    .min_by_key(|(iso, _)| (i64::from(*iso) - i64::from(requested)).abs())
                {
                    return Ok(index);
                }
                if (0..names.len() as i32).contains(&requested) {
                    Ok(requested)
                } else {
                    Err(DriverError::InvalidParameter(format!(
                        "{what} {requested} is not one of the camera's {} settings (0 to {})",
                        names.len(),
                        names.len() as i32 - 1
                    )))
                }
            }
        }
    }

    /// The setting a property value stands for: the ISO speed at that index
    /// for an ISO list, otherwise the value itself.
    pub fn from_wire(&self, wire: i32) -> i32 {
        self.iso_positions()
            .into_iter()
            .find(|(_, index)| *index == wire)
            .map_or(wire, |(iso, _)| iso)
    }
}

/// The two sensitivity controls of one camera.
#[derive(Debug, Clone, PartialEq, Default)]
pub struct CameraControls {
    pub gain: CameraControl,
    pub offset: CameraControl,
}

/// The ISO speed a gain name stands for: "ISO 800", "ISO800", "800".
fn iso_speed(name: &str) -> Option<i32> {
    let name = name.trim();
    let digits = name
        .strip_prefix("ISO")
        .or_else(|| name.strip_prefix("iso"))
        .unwrap_or(name)
        .trim();
    digits.parse::<i32>().ok().filter(|iso| *iso > 0)
}

/// The setpoint to write to `SetCCDTemperature` before `CoolerOn`, if any.
///
/// Switching a cooler off writes `CoolerOn = false` and nothing else, and a
/// camera that answers `CanSetCCDTemperature = False` (or whose answer could
/// not be read) is never sent a setpoint: on a ZWO ASI178MM an invented
/// setpoint on a cooler-off command threw and left the cooler on. `None` for
/// `requested` keeps the setpoint the driver holds.
pub fn cooler_setpoint_to_write(
    enabled: bool,
    requested: Option<f64>,
    can_set_ccd_temperature: Option<bool>,
) -> Option<f64> {
    if !enabled || can_set_ccd_temperature != Some(true) {
        return None;
    }
    requested
}

/// `StartX`, `StartY`, `NumX`, `NumY` for one exposure, in binned pixels.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FrameGeometry {
    pub start_x: i32,
    pub start_y: i32,
    pub num_x: i32,
    pub num_y: i32,
}

/// The frame to set for an exposure at `bin`, given the unbinned sensor size
/// (`CameraXSize`, `CameraYSize`) and `MaxBinX`/`MaxBinY`.
///
/// `NumX`/`NumY` and `StartX`/`StartY` are in binned pixels, and a driver need
/// not resize the frame when the binning changes, so binning is checked first
/// and every exposure sets the whole frame: a subframe as asked (already in
/// binned pixels), otherwise the full sensor divided by the binning.
pub fn frame_geometry(
    sensor: (i32, i32),
    max_bin: (i32, i32),
    bin: (i32, i32),
    subframe: Option<&SubFrame>,
) -> Result<FrameGeometry, DriverError> {
    let (bin_x, bin_y) = bin;
    if bin_x < 1 || bin_y < 1 {
        return Err(DriverError::InvalidParameter(format!(
            "Binning {bin_x}x{bin_y} must be at least 1x1"
        )));
    }
    if bin_x > max_bin.0 || bin_y > max_bin.1 {
        return Err(DriverError::InvalidParameter(format!(
            "Binning {bin_x}x{bin_y} exceeds the camera's maximum {}x{}",
            max_bin.0, max_bin.1
        )));
    }
    let full_x = sensor.0 / bin_x;
    let full_y = sensor.1 / bin_y;
    if full_x < 1 || full_y < 1 {
        return Err(DriverError::InvalidParameter(format!(
            "A {}x{} sensor has no full frame at binning {bin_x}x{bin_y}",
            sensor.0, sensor.1
        )));
    }
    let Some(roi) = subframe else {
        return Ok(FrameGeometry {
            start_x: 0,
            start_y: 0,
            num_x: full_x,
            num_y: full_y,
        });
    };
    let fits = |start: u32, size: u32, full: i32| {
        i64::from(start) + i64::from(size) <= i64::from(full) && size > 0
    };
    if !fits(roi.start_x, roi.width, full_x) || !fits(roi.start_y, roi.height, full_y) {
        return Err(DriverError::InvalidParameter(format!(
            "Subframe {}x{} at ({}, {}) does not fit the {full_x}x{full_y} frame at binning {bin_x}x{bin_y}",
            roi.width, roi.height, roi.start_x, roi.start_y
        )));
    }
    Ok(FrameGeometry {
        start_x: roi.start_x as i32,
        start_y: roi.start_y as i32,
        num_x: roi.width as i32,
        num_y: roi.height as i32,
    })
}

/// The sensor the ICameraV4 members describe. `MaxADU` is the pixel
/// container's full scale, and a driver that reports 0 gave no usable range,
/// which reads as the 16-bit ceiling. ICameraV4 has no bit depth: it is the
/// container `MaxADU` fits in. Colour and Bayer order come from `SensorType`
/// and the Bayer offsets (see [`crate::ascom::sensor_type`]); an unreadable
/// `SensorType` reads monochrome.
pub struct SensorMembers {
    pub camera_x_size: i32,
    pub camera_y_size: i32,
    pub pixel_size_x: Option<f64>,
    pub pixel_size_y: Option<f64>,
    pub max_adu: i32,
    pub sensor_type: Option<i32>,
    pub bayer_offset_x: Option<i32>,
    pub bayer_offset_y: Option<i32>,
}

impl SensorMembers {
    pub fn sensor_info(&self) -> SensorInfo {
        let max_adu = match u32::try_from(self.max_adu) {
            Ok(0) | Err(_) => u32::from(u16::MAX),
            Ok(max_adu) => max_adu,
        };
        let sensor_type = self.sensor_type.unwrap_or(0);
        SensorInfo {
            width: u32::try_from(self.camera_x_size).unwrap_or(0),
            height: u32::try_from(self.camera_y_size).unwrap_or(0),
            pixel_size_x: self.pixel_size_x.unwrap_or(0.0),
            pixel_size_y: self.pixel_size_y.unwrap_or(0.0),
            max_adu,
            bit_depth: if max_adu > u32::from(u16::MAX) {
                32
            } else if max_adu > u32::from(u8::MAX) {
                16
            } else {
                8
            },
            color: is_colour_sensor(sensor_type),
            bayer_pattern: bayer_pattern_from_sensor(
                sensor_type,
                self.bayer_offset_x,
                self.bayer_offset_y,
            )
            .map(skotiq_frame::ColorFilterArray::from),
            saturation_adu: None,
        }
    }
}

/// The exposure a frame records: `LastExposureDuration` when the camera
/// reports one, else the time the exposure was started with. A camera that
/// answers 0 (some do before their first frame) has not reported one.
pub fn recorded_exposure_seconds(
    last_exposure_duration: Option<f64>,
    commanded: Option<f64>,
) -> f64 {
    last_exposure_duration
        .filter(|seconds| *seconds > 0.0)
        .or(commanded)
        .unwrap_or(0.0)
}

/// What a camera reports about the frame it holds, each member as the
/// transport read it.
pub struct FrameMembers<E> {
    pub last_exposure_duration: Result<f64, E>,
    pub gain: Result<i32, E>,
    pub offset: Result<i32, E>,
    pub bin_x: Result<i32, E>,
    pub bin_y: Result<i32, E>,
    pub ccd_temperature: Result<f64, E>,
    pub readout_mode: Result<i32, E>,
    pub readout_modes: Result<Vec<String>, E>,
}

/// What the connection asked of the camera, standing in for what the camera
/// will not report of a frame.
#[derive(Debug, Clone, Copy, Default)]
pub struct Commanded {
    /// Seconds the exposure was started with.
    pub seconds: Option<f64>,
    /// The binning last given to the camera.
    pub bin: Option<(i32, i32)>,
}

impl<E: std::fmt::Display> FrameMembers<E> {
    /// The frame's metadata. Gain and offset are read back in the camera's
    /// mode (`controls`); an unreadable setting is recorded as unknown so the
    /// configured one stands in, never as 0. Binning the camera will not read
    /// back is the binning last given, else the 1 a camera connects at. A
    /// frame is never dropped for its metadata. `camera` names the camera in
    /// the log ("Alpaca camera alpaca:...").
    pub fn metadata(
        self,
        camera: &str,
        controls: &CameraControls,
        commanded: Commanded,
    ) -> ImageMetadata {
        let setting = |what: &str, read: Result<i32, E>, control: &CameraControl| match read {
            Ok(wire) => Some(control.from_wire(wire)),
            Err(e) => {
                tracing::warn!(
                    "Failed to read the {what} of the frame from {camera}: {e}. Recording it as \
                     unknown so the configured {what} is used instead."
                );
                None
            }
        };
        let bin = |what: &str, read: Result<i32, E>, commanded: Option<i32>| {
            read.unwrap_or_else(|e| {
                tracing::warn!(
                    "{camera} did not report {what} for the frame: {e}. Recording the binning it \
                     was last given."
                );
                commanded.unwrap_or(1)
            })
        };
        let reported = self.last_exposure_duration.map_err(|e| {
            tracing::warn!(
                "Failed to read the last exposure duration from {camera}: {e}. Recording the \
                 {:?} s the exposure was started with.",
                commanded.seconds
            );
        });
        ImageMetadata {
            exposure_time: recorded_exposure_seconds(reported.ok(), commanded.seconds),
            gain: setting("gain", self.gain, &controls.gain),
            offset: setting("offset", self.offset, &controls.offset),
            bin_x: bin("BinX", self.bin_x, commanded.bin.map(|bin| bin.0)),
            bin_y: bin("BinY", self.bin_y, commanded.bin.map(|bin| bin.1)),
            temperature: self.ccd_temperature.ok(),
            readout_mode: readout_mode_name(self.readout_mode.ok(), self.readout_modes.ok()),
            ..Default::default()
        }
    }
}

/// The name of the read mode in force, `ReadoutModes[ReadoutMode]`: `None`
/// for a camera that lists no modes or does not say which is in force.
pub fn readout_mode_name(mode: Option<i32>, modes: Option<Vec<String>>) -> Option<String> {
    let mode = usize::try_from(mode?).ok()?;
    modes?.into_iter().nth(mode)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_frame_the_camera_says_little_about_records_what_was_asked() {
        let refused = || Err::<i32, &str>("busy");
        let metadata = FrameMembers {
            last_exposure_duration: Ok(0.0),
            gain: refused(),
            offset: Ok(30),
            bin_x: refused(),
            bin_y: Ok(2),
            ccd_temperature: Err("busy"),
            readout_mode: Ok(1),
            readout_modes: Ok(vec!["Fast".to_string(), "Low noise".to_string()]),
        }
        .metadata(
            "test camera",
            &CameraControls::default(),
            Commanded {
                seconds: Some(120.0),
                bin: Some((3, 3)),
            },
        );
        assert_eq!(metadata.exposure_time, 120.0);
        assert_eq!(metadata.gain, None);
        assert_eq!(metadata.offset, Some(30));
        assert_eq!((metadata.bin_x, metadata.bin_y), (3, 2));
        assert_eq!(metadata.temperature, None);
        assert_eq!(metadata.readout_mode.as_deref(), Some("Low noise"));
    }

    #[test]
    fn a_frame_names_the_read_mode_in_force_when_the_camera_lists_it() {
        let modes = || Some(vec!["Fast".to_string(), "Low noise".to_string()]);
        assert_eq!(
            readout_mode_name(Some(1), modes()).as_deref(),
            Some("Low noise")
        );
        assert_eq!(readout_mode_name(Some(2), modes()), None);
        assert_eq!(readout_mode_name(Some(-1), modes()), None);
        assert_eq!(readout_mode_name(None, modes()), None);
        assert_eq!(readout_mode_name(Some(0), Some(Vec::new())), None);
        assert_eq!(readout_mode_name(Some(0), None), None);
    }

    #[test]
    fn a_frame_records_the_reported_exposure_or_else_the_commanded_one() {
        assert_eq!(recorded_exposure_seconds(Some(30.2), Some(30.0)), 30.2);
        assert_eq!(recorded_exposure_seconds(None, Some(30.0)), 30.0);
        assert_eq!(recorded_exposure_seconds(Some(0.0), Some(30.0)), 30.0);
        assert_eq!(recorded_exposure_seconds(None, None), 0.0);
    }

    fn members(
        max_adu: i32,
        sensor_type: Option<i32>,
        offsets: (Option<i32>, Option<i32>),
    ) -> SensorMembers {
        SensorMembers {
            camera_x_size: 4144,
            camera_y_size: 2822,
            pixel_size_x: Some(4.63),
            pixel_size_y: Some(4.63),
            max_adu,
            sensor_type,
            bayer_offset_x: offsets.0,
            bayer_offset_y: offsets.1,
        }
    }

    #[test]
    fn a_colour_sensor_names_the_bayer_order_its_offsets_give() {
        let sensor = members(65535, Some(2), (Some(1), Some(1))).sensor_info();
        assert!(sensor.color);
        assert_eq!(
            sensor.bayer_pattern,
            Some(skotiq_frame::BayerPattern::Bggr.into())
        );
        assert_eq!((sensor.max_adu, sensor.bit_depth), (65535, 16));
        assert_eq!(
            (sensor.width, sensor.height, sensor.pixel_size_x),
            (4144, 2822, 4.63)
        );
    }

    #[test]
    fn an_unreadable_sensor_type_reads_monochrome() {
        let sensor = members(4095, None, (Some(0), Some(0))).sensor_info();
        assert!(!sensor.color);
        assert_eq!(sensor.bayer_pattern, None);
        assert_eq!((sensor.max_adu, sensor.bit_depth), (4095, 16));
    }

    #[test]
    fn a_max_adu_of_zero_is_the_16_bit_ceiling() {
        let sensor = members(0, Some(0), (None, None)).sensor_info();
        assert_eq!((sensor.max_adu, sensor.bit_depth), (65535, 16));
        assert_eq!(
            members(255, Some(0), (None, None)).sensor_info().bit_depth,
            8
        );
        assert_eq!(
            members(1 << 20, Some(0), (None, None))
                .sensor_info()
                .bit_depth,
            32
        );
    }

    fn names(list: &[&str]) -> Probe<Vec<String>> {
        Probe::Value(list.iter().map(|s| s.to_string()).collect())
    }

    #[test]
    fn darks_and_biases_are_taken_with_the_shutter_closed() {
        assert!(exposes_to_light(FrameType::Light));
        assert!(exposes_to_light(FrameType::Flat));
        assert!(!exposes_to_light(FrameType::Dark));
        assert!(!exposes_to_light(FrameType::Bias));
        assert!(!exposes_to_light(FrameType::DarkFlat));
    }

    /// The three ICameraV4 modes, from what the four members answer.
    #[test]
    fn the_mode_follows_the_members_the_driver_implements() {
        assert_eq!(
            CameraControl::detect(Probe::Absent, Probe::Absent, Probe::Absent, Probe::Absent),
            CameraControl::Absent
        );
        assert_eq!(
            CameraControl::detect(
                Probe::Value(120),
                Probe::Absent,
                Probe::Value(0),
                Probe::Value(300)
            ),
            CameraControl::Value {
                range: Some((0, 300))
            }
        );
        assert_eq!(
            CameraControl::detect(
                Probe::Value(1),
                names(&["Low", "High"]),
                Probe::Absent,
                Probe::Absent
            ),
            CameraControl::Named(vec!["Low".into(), "High".into()])
        );
        // A gain that is only unreadable right now still exists.
        assert_eq!(
            CameraControl::detect(Probe::NoValue, Probe::Absent, Probe::Absent, Probe::Absent),
            CameraControl::Value { range: None }
        );
    }

    /// A DSLR behind ASCOM: Skotiq speaks ISO, the wire speaks the index.
    #[test]
    fn an_iso_list_is_read_and_written_as_iso_speeds() {
        let gain = CameraControl::detect(
            Probe::Value(2),
            names(&["ISO 100", "ISO 200", "ISO 400", "ISO 800", "ISO 1600"]),
            Probe::Absent,
            Probe::Absent,
        );
        assert_eq!(gain.iso_speeds(), vec![100, 200, 400, 800, 1600]);
        assert_eq!(gain.range(), Some((100, 1600)));
        assert_eq!(gain.from_wire(2), 400);
        assert_eq!(gain.to_wire(800, "Gain").unwrap(), 3);
        // Between two speeds the nearest one is taken.
        assert_eq!(gain.to_wire(700, "Gain").unwrap(), 3);
        assert_eq!(gain.to_wire(50, "Gain").unwrap(), 0);
    }

    #[test]
    fn an_auto_entry_keeps_the_other_speeds_on_their_indices() {
        let gain = CameraControl::Named(vec!["Auto".into(), "100".into(), "ISO800".into()]);
        assert_eq!(gain.iso_speeds(), vec![100, 800]);
        assert_eq!(gain.to_wire(800, "Gain").unwrap(), 2);
        assert_eq!(gain.from_wire(1), 100);
    }

    #[test]
    fn named_settings_without_numbers_use_the_index() {
        let gain = CameraControl::Named(vec!["Low".into(), "HCG".into()]);
        assert!(gain.iso_speeds().is_empty());
        assert_eq!(gain.range(), Some((0, 1)));
        assert_eq!(gain.from_wire(1), 1);
        assert_eq!(gain.to_wire(1, "Gain").unwrap(), 1);
        assert!(gain.to_wire(2, "Gain").is_err());
    }

    #[test]
    fn a_value_outside_the_reported_range_is_refused_in_words() {
        let gain = CameraControl::Value {
            range: Some((0, 300)),
        };
        let err = gain.to_wire(400, "Gain").unwrap_err().to_string();
        assert!(err.contains("outside the camera's range 0 to 300"), "{err}");
        assert_eq!(gain.to_wire(300, "Gain").unwrap(), 300);
        assert!(matches!(
            CameraControl::Absent.to_wire(1, "Gain"),
            Err(DriverError::NotSupported)
        ));
    }

    #[test]
    fn a_cooler_is_sent_a_setpoint_only_when_switching_on_a_camera_that_takes_one() {
        assert_eq!(
            cooler_setpoint_to_write(false, Some(-10.0), Some(true)),
            None
        );
        assert_eq!(
            cooler_setpoint_to_write(true, Some(-10.0), Some(false)),
            None
        );
        assert_eq!(cooler_setpoint_to_write(true, Some(-10.0), None), None);
        assert_eq!(cooler_setpoint_to_write(true, None, Some(true)), None);
        assert_eq!(
            cooler_setpoint_to_write(true, Some(-15.0), Some(true)),
            Some(-15.0)
        );
    }

    #[test]
    fn the_full_frame_is_in_binned_pixels() {
        let g = frame_geometry((1000, 800), (4, 4), (2, 2), None).unwrap();
        assert_eq!(
            g,
            FrameGeometry {
                start_x: 0,
                start_y: 0,
                num_x: 500,
                num_y: 400
            }
        );
    }

    #[test]
    fn a_subframe_must_fit_the_binned_frame() {
        let roi = SubFrame {
            start_x: 100,
            start_y: 100,
            width: 400,
            height: 300,
        };
        assert!(frame_geometry((1000, 800), (4, 4), (2, 2), Some(&roi)).is_ok());
        let too_wide = SubFrame { width: 401, ..roi };
        assert!(frame_geometry((1000, 800), (4, 4), (2, 2), Some(&too_wide)).is_err());
    }

    #[test]
    fn binning_beyond_the_camera_is_refused() {
        assert!(frame_geometry((1000, 800), (4, 4), (8, 8), None).is_err());
        assert!(frame_geometry((1000, 800), (4, 4), (0, 1), None).is_err());
    }
}
