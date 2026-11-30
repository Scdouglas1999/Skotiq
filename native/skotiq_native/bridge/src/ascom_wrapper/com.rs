//! The connection a wrapper's driver object makes its COM calls through: the
//! driver's COM object, or a test's stand-in for one.

use skotiq_ascom::com::{ComCall, ComDispatch, ComValue};
use skotiq_ascom::{AscomResult, ConnectionHealth};

/// What [`ComDispatch`] requires, in a form that can be boxed.
pub(crate) trait Link {
    fn invoke(&self, call: &ComCall<'_>) -> AscomResult<ComValue>;
    fn connect(&mut self) -> AscomResult<()>;
    fn disconnect(&mut self) -> AscomResult<()>;
    fn heartbeat(&self) -> AscomResult<()>;
    fn health(&self) -> ConnectionHealth;
}

impl<T: ComDispatch> Link for T {
    fn invoke(&self, call: &ComCall<'_>) -> AscomResult<ComValue> {
        ComDispatch::invoke(self, call)
    }
    fn connect(&mut self) -> AscomResult<()> {
        ComDispatch::connect(self)
    }
    fn disconnect(&mut self) -> AscomResult<()> {
        ComDispatch::disconnect(self)
    }
    fn heartbeat(&self) -> AscomResult<()> {
        ComDispatch::heartbeat(self)
    }
    fn health(&self) -> ConnectionHealth {
        ComDispatch::health(self)
    }
}

pub(crate) struct Com(Box<dyn Link>);

impl Com {
    /// Creates the driver's COM object. Runs on the STA worker.
    pub(crate) fn open(prog_id: &str) -> AscomResult<Self> {
        Ok(Self(Box::new(skotiq_ascom::AscomDeviceConnection::new(
            prog_id,
        )?)))
    }

    #[cfg(test)]
    pub(crate) fn over(link: impl Link + 'static) -> Self {
        Self(Box::new(link))
    }
}

impl ComDispatch for Com {
    fn invoke(&self, call: &ComCall<'_>) -> AscomResult<ComValue> {
        self.0.invoke(call)
    }
    fn connect(&mut self) -> AscomResult<()> {
        self.0.connect()
    }
    fn disconnect(&mut self) -> AscomResult<()> {
        self.0.disconnect()
    }
    fn heartbeat(&self) -> AscomResult<()> {
        self.0.heartbeat()
    }
    fn health(&self) -> ConnectionHealth {
        self.0.health()
    }
}

pub(crate) type MountCom = skotiq_ascom::Mount<Com>;
pub(crate) type CameraCom = skotiq_ascom::Camera<Com>;
pub(crate) type FilterWheelCom = skotiq_ascom::FilterWheel<Com>;
pub(crate) type FocuserCom = skotiq_ascom::Focuser<Com>;
pub(crate) type RotatorCom = skotiq_ascom::Rotator<Com>;
