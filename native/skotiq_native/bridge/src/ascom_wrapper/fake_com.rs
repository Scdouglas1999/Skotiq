//! A stand-in for an ASCOM driver behind [`Com`]: every member call is
//! written down as one line and answered by a script, so a test sees exactly
//! which COM calls a wrapper makes, in order.

use super::com::Com;
use skotiq_ascom::com::{ComArg, ComCall, ComDispatch, ComValue, Dispatch};
use skotiq_ascom::{AscomError, AscomResult};

/// How a scripted driver answers one call: the value, or a refusal.
pub(crate) type Answer = AscomResult<ComValue>;

/// One member call as the script sees it.
pub(crate) struct Call<'a> {
    pub(crate) dispatch: Dispatch,
    pub(crate) member: &'a str,
    pub(crate) args: &'a [ComArg<'a>],
}

impl Call<'_> {
    pub(crate) fn bool_arg(&self, at: usize) -> bool {
        match self.args.get(at) {
            Some(ComArg::Bool(value)) => *value,
            other => panic!("{}: argument {at} is not a BOOL: {other:?}", self.member),
        }
    }

    pub(crate) fn i4_arg(&self, at: usize) -> i32 {
        match self.args.get(at) {
            Some(ComArg::I4(value)) => *value,
            other => panic!("{}: argument {at} is not an I4: {other:?}", self.member),
        }
    }

    pub(crate) fn r8_arg(&self, at: usize) -> f64 {
        match self.args.get(at) {
            Some(ComArg::R8(value)) | Some(ComArg::Date(value)) => *value,
            other => panic!("{}: argument {at} is not a number: {other:?}", self.member),
        }
    }
}

/// The refusal a driver raises for a member it does not have.
pub(crate) fn not_implemented(member: &str) -> AscomError {
    AscomError::Invoke {
        dispatch: Dispatch::Get,
        member: member.to_string(),
        cause: "the driver does not offer this member".to_string(),
        code: Some(0x8004_0400_u32 as i32),
    }
}

/// A refusal with the driver's own words.
pub(crate) fn refused(call: &Call<'_>, cause: &str) -> AscomError {
    AscomError::Invoke {
        dispatch: call.dispatch,
        member: call.member.to_string(),
        cause: cause.to_string(),
        code: None,
    }
}

/// Whether `refuse` names `call`: `Member` refuses every call of it,
/// `get:Member` and `put:Member` only reading or writing it.
fn refuses(refuse: &[&str], call: &Call<'_>) -> bool {
    let prefix = match call.dispatch {
        Dispatch::Get => "get:",
        Dispatch::Put => "put:",
        Dispatch::Method => "call:",
    };
    refuse
        .iter()
        .any(|name| *name == call.member || name.strip_prefix(prefix) == Some(call.member))
}

type Script = Box<dyn FnMut(&Call<'_>) -> Answer>;

/// A driver whose every call is passed to `saw` as one line and answered by
/// `script`. The connection calls (`connect`, `disconnect`, `heartbeat`) are
/// written down as `connection.<name>` and succeed.
pub(crate) struct Scripted {
    script: std::cell::RefCell<Script>,
    saw: Box<dyn Fn(String)>,
}

impl Scripted {
    pub(crate) fn com(
        script: impl FnMut(&Call<'_>) -> Answer + 'static,
        saw: impl Fn(String) + 'static,
    ) -> Com {
        Com::over(Self {
            script: std::cell::RefCell::new(Box::new(script)),
            saw: Box::new(saw),
        })
    }
}

/// `R8` arguments of a goto or sync are of-date coordinates, which move from
/// day to day: they are written to one decimal.
fn arg_text(member: &str, arg: &ComArg<'_>) -> String {
    let coordinates = matches!(member, "SlewToCoordinatesAsync" | "SyncToCoordinates");
    match arg {
        ComArg::Bool(v) => format!("{v}"),
        ComArg::I4(v) => format!("{v}"),
        ComArg::R8(v) if coordinates => format!("{v:.1}"),
        ComArg::R8(v) => format!("{v:.4}"),
        ComArg::Date(v) => format!("date {v:.6}"),
        ComArg::Bstr(v) => format!("{v:?}"),
    }
}

impl ComDispatch for Scripted {
    fn invoke(&self, call: &ComCall<'_>) -> AscomResult<ComValue> {
        let verb = match call.dispatch {
            Dispatch::Get => "get",
            Dispatch::Put => "put",
            Dispatch::Method => "call",
        };
        let args: Vec<String> = call
            .args
            .iter()
            .map(|arg| arg_text(call.member, arg))
            .collect();
        let line = if args.is_empty() {
            format!("{verb} {}", call.member)
        } else {
            format!("{verb} {} {}", call.member, args.join(" "))
        };
        (self.saw)(line);
        (self.script.borrow_mut())(&Call {
            dispatch: call.dispatch,
            member: call.member,
            args: call.args,
        })
    }

    fn connect(&mut self) -> AscomResult<()> {
        (self.saw)("connection.connect".to_string());
        Ok(())
    }

    fn disconnect(&mut self) -> AscomResult<()> {
        (self.saw)("connection.disconnect".to_string());
        Ok(())
    }

    fn heartbeat(&self) -> AscomResult<()> {
        (self.saw)("connection.heartbeat".to_string());
        Ok(())
    }
}

/// A German equatorial mount that has every `ITelescope` capability (moving
/// either axis at 0 to 4 degrees per second) and
/// keeps the state its commands change (tracking, parked, position, tracking
/// rate). It starts parked, not tracking, at RA 5.5 h / Dec 22 degrees, on
/// the east side of the pier. `refuse` is as for [`camera`].
pub(crate) fn telescope(refuse: &'static [&'static str]) -> impl FnMut(&Call<'_>) -> Answer {
    let (mut tracking, mut parked, mut rate) = (false, true, 0);
    let mut position = (5.5, 22.0);
    move |call| {
        let member = call.member;
        if refuses(refuse, call) {
            return Err(refused(call, "the mount is busy"));
        }
        Ok(match call.dispatch {
            Dispatch::Get => match member {
                "RightAscension" => ComValue::R8(position.0),
                "Declination" => ComValue::R8(position.1),
                "Tracking" => ComValue::Bool(tracking),
                "AtPark" => ComValue::Bool(parked),
                "TrackingRate" => ComValue::I4(rate),
                "TrackingRates" => ComValue::I4Array {
                    data: vec![0, 1],
                    dim1: 2,
                    dim2: 1,
                },
                "Slewing" | "AtHome" | "IsPulseGuiding" => ComValue::Bool(false),
                "Altitude" => ComValue::R8(45.0),
                "Azimuth" => ComValue::R8(180.0),
                "SiderealTime" => ComValue::R8(5.0),
                "SideOfPier" => ComValue::I4(0),
                "AlignmentMode" => ComValue::I4(2),
                "EquatorialSystem" => ComValue::I4(1),
                "SiteLatitude" => ComValue::R8(40.0),
                "SiteLongitude" => ComValue::R8(-75.0),
                "SiteElevation" => ComValue::R8(100.0),
                "UTCDate" => ComValue::Date(46338.125),
                can if can.starts_with("Can") => ComValue::Bool(true),
                other => panic!("the scripted telescope has no property {other}"),
            },
            Dispatch::Put => {
                match member {
                    "Tracking" => tracking = call.bool_arg(0),
                    "TrackingRate" => rate = call.i4_arg(0),
                    "SiteLatitude" | "SiteLongitude" | "SiteElevation" | "UTCDate" => {}
                    other => panic!("the scripted telescope cannot write {other}"),
                }
                ComValue::Empty
            }
            Dispatch::Method => match member {
                "CanMoveAxis" => ComValue::Bool(true),
                "AxisRates" => ComValue::Rates(vec![(0.0, 4.0)]),
                "SlewToCoordinatesAsync" | "SyncToCoordinates" => {
                    position = (call.r8_arg(0), call.r8_arg(1));
                    ComValue::Empty
                }
                "Park" => {
                    parked = true;
                    tracking = false;
                    ComValue::Empty
                }
                "Unpark" => {
                    parked = false;
                    ComValue::Empty
                }
                "AbortSlew" | "PulseGuide" | "MoveAxis" | "SlewToAltAzAsync" | "FindHome"
                | "SetPark" => ComValue::Empty,
                other => panic!("the scripted telescope has no method {other}"),
            },
        })
    }
}

/// A cooled color camera (64 x 48, RGGB, gain 0..600, offset 0..255, two
/// read modes) that keeps the settings written to it and finishes an
/// exposure at once. `refuse` names the calls it answers with a driver
/// error (see [`refuses`]).
pub(crate) fn camera(refuse: &'static [&'static str]) -> impl FnMut(&Call<'_>) -> Answer {
    let (mut bin, mut start, mut size) = ((1, 1), (0, 0), (64, 48));
    let (mut gain, mut offset, mut mode) = (100, 10, 0);
    let (mut cooler_on, mut setpoint) = (false, 0.0);
    let (mut state, mut exposed) = (0, 0.0);
    move |call| {
        let member = call.member;
        if refuses(refuse, call) {
            return Err(refused(call, "the camera is busy"));
        }
        Ok(match call.dispatch {
            Dispatch::Get => match member {
                "CameraXSize" => ComValue::I4(64),
                "CameraYSize" => ComValue::I4(48),
                "PixelSizeX" | "PixelSizeY" => ComValue::R8(3.76),
                "MaxADU" => ComValue::I4(65535),
                "SensorType" => ComValue::I4(2),
                "SensorName" => ComValue::Bstr("IMX571".to_string()),
                "BayerOffsetX" | "BayerOffsetY" => ComValue::I4(0),
                "MaxBinX" | "MaxBinY" => ComValue::I4(4),
                "BinX" => ComValue::I4(bin.0),
                "BinY" => ComValue::I4(bin.1),
                "StartX" => ComValue::I4(start.0),
                "StartY" => ComValue::I4(start.1),
                "NumX" => ComValue::I4(size.0),
                "NumY" => ComValue::I4(size.1),
                "CanSetCCDTemperature" | "CanAbortExposure" | "CanStopExposure" => {
                    ComValue::Bool(true)
                }
                "CanAsymmetricBin" | "HasShutter" => ComValue::Bool(false),
                "CCDTemperature" => ComValue::R8(-9.5),
                "SetCCDTemperature" => ComValue::R8(setpoint),
                "CoolerOn" => ComValue::Bool(cooler_on),
                "CoolerPower" => ComValue::R8(35.0),
                "Gain" => ComValue::I4(gain),
                "GainMin" => ComValue::I4(0),
                "GainMax" => ComValue::I4(600),
                "Offset" => ComValue::I4(offset),
                "OffsetMin" => ComValue::I4(0),
                "OffsetMax" => ComValue::I4(255),
                "Gains" | "Offsets" => return Err(not_implemented(member)),
                "CameraState" => ComValue::I4(state),
                "ImageReady" => ComValue::Bool(state == 0 && exposed > 0.0),
                "PercentCompleted" => ComValue::I4(100),
                "ExposureMin" => ComValue::R8(0.001),
                "ExposureMax" => ComValue::R8(3600.0),
                "ReadoutMode" => ComValue::I4(mode),
                "ReadoutModes" => {
                    ComValue::BstrArray(vec!["Normal".to_string(), "Fast".to_string()])
                }
                "LastExposureDuration" => ComValue::R8(exposed),
                "ImageArray" => {
                    let (width, height) = (size.0 as usize, size.1 as usize);
                    ComValue::I4Array {
                        data: (0..width * height).map(|i| i as i32 * 7).collect(),
                        dim1: width,
                        dim2: height,
                    }
                }
                other => panic!("the scripted camera has no property {other}"),
            },
            Dispatch::Put => {
                match member {
                    "BinX" => bin.0 = call.i4_arg(0),
                    "BinY" => bin.1 = call.i4_arg(0),
                    "StartX" => start.0 = call.i4_arg(0),
                    "StartY" => start.1 = call.i4_arg(0),
                    "NumX" => size.0 = call.i4_arg(0),
                    "NumY" => size.1 = call.i4_arg(0),
                    "Gain" => gain = call.i4_arg(0),
                    "Offset" => offset = call.i4_arg(0),
                    "ReadoutMode" => mode = call.i4_arg(0),
                    "SetCCDTemperature" => setpoint = call.r8_arg(0),
                    "CoolerOn" => cooler_on = call.bool_arg(0),
                    other => panic!("the scripted camera cannot write {other}"),
                }
                ComValue::Empty
            }
            Dispatch::Method => {
                match member {
                    "StartExposure" => {
                        exposed = call.r8_arg(0);
                        state = 0;
                    }
                    "AbortExposure" | "StopExposure" => state = 0,
                    other => panic!("the scripted camera has no method {other}"),
                }
                ComValue::Empty
            }
        })
    }
}
