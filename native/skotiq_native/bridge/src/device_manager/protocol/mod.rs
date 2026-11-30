//! Each protocol's connect path and health check, as `DeviceManager`
//! methods: Alpaca, ASCOM (Windows COM), INDI and the vendor SDKs.

pub(crate) mod alpaca;
pub(crate) mod ascom;
pub(crate) mod indi;
pub(crate) mod native;
