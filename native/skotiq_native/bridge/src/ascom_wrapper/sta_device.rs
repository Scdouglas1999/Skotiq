//! One ASCOM driver object on the STA worker, reached by closures that run
//! there.
//!
//! The driver's COM object is created on the worker thread and never leaves
//! it; a call is a closure sent to that thread, run against the object, and
//! answered over a oneshot channel. Each wrapper's methods are then one line
//! naming the member, its timeout and the call.

use crate::ascom_wrapper::sta_worker::{register_device, DevicePump, PumpOutcome};
use crate::device_manager::error::DeviceOpError;
use skotiq_ascom::AscomResult;
use std::time::Duration;
use tokio::sync::{mpsc, oneshot};

type Job<D> = Box<dyn FnOnce(&mut D) + Send>;

pub(crate) struct StaDevice<D> {
    /// The device kind in timeout messages ("Dome").
    kind: &'static str,
    jobs: mpsc::Sender<Job<D>>,
    /// How long a call waits for room in the queue; `None` waits for room.
    queue_wait: Option<QueueWait>,
    /// What a call is told once the worker has stopped.
    stopped: Box<dyn Fn() -> DeviceOpError + Send + Sync>,
}

fn send_error() -> DeviceOpError {
    DeviceOpError::Message("Send error: channel closed".to_string())
}

impl<D: 'static> StaDevice<D> {
    /// Creates the driver's COM object on the STA worker with `create`, and
    /// reads with `describe` what the wrapper keeps from it before it is
    /// connected (its name, say).
    pub(crate) fn new<I: Send + 'static>(
        kind: &'static str,
        create: impl FnOnce() -> AscomResult<D> + Send + 'static,
        describe: impl FnOnce(&D) -> I + Send + 'static,
    ) -> Result<(Self, I), String> {
        Self::open(
            kind,
            move || create().map_err(|e| format!("Failed to create the ASCOM {kind} driver: {e}")),
            describe,
            |_| {},
        )
    }

    /// [`Self::new`] with the refusal of a driver that cannot be created in
    /// `create`'s words, and `close` run on the worker once the wrapper is
    /// dropped, before the COM object is released there.
    pub(crate) fn open<I: Send + 'static>(
        kind: &'static str,
        create: impl FnOnce() -> Result<D, String> + Send + 'static,
        describe: impl FnOnce(&D) -> I + Send + 'static,
        close: impl FnOnce(&mut D) + Send + 'static,
    ) -> Result<(Self, I), String> {
        let (jobs, queue) = mpsc::channel::<Job<D>>(32);
        let (described, description) = std::sync::mpsc::channel();
        register_device(move || {
            let device = create()?;
            let _ = described.send(describe(&device));
            Ok(pump(device, queue, close))
        })?;
        let description = description
            .recv()
            .map_err(|e| format!("The ASCOM {kind} driver was not described: {e}"))?;
        Ok((
            Self {
                kind,
                jobs,
                queue_wait: None,
                stopped: Box::new(send_error),
            },
            description,
        ))
    }

    /// `device` on a thread of its own instead of the STA worker, for a test.
    #[cfg(test)]
    pub(crate) fn on_test_thread(
        kind: &'static str,
        device: impl FnOnce() -> D + Send + 'static,
        close: impl FnOnce(&mut D) + Send + 'static,
    ) -> Self {
        let (jobs, queue) = mpsc::channel::<Job<D>>(32);
        super::pump_on_test_thread(move || pump(device(), queue, close));
        Self {
            kind,
            jobs,
            queue_wait: None,
            stopped: Box::new(send_error),
        }
    }

    /// Calls wait at most `wait` for room in the queue. A driver call that
    /// never returns fills the queue; this refuses later calls instead of
    /// leaving each caller (and the device locks it holds) waiting for ever.
    pub(crate) fn waiting_at_most(mut self, wait: QueueWait) -> Self {
        self.queue_wait = Some(wait);
        self
    }

    /// A call made once the worker has stopped is refused with `stopped`.
    pub(crate) fn stopped_as(
        mut self,
        stopped: impl Fn() -> DeviceOpError + Send + Sync + 'static,
    ) -> Self {
        self.stopped = Box::new(stopped);
        self
    }

    /// Runs `call` against the driver and answers what it returned, or a
    /// timeout once `timeout` has passed.
    pub(crate) async fn run<T: Send + 'static>(
        &self,
        operation: &str,
        timeout: Duration,
        call: impl FnOnce(&mut D) -> AscomResult<T> + Send + 'static,
    ) -> Result<T, DeviceOpError> {
        self.run_as(operation, timeout, move |device| {
            call(device).map_err(DeviceOpError::from)
        })
        .await
    }

    /// [`Self::run`] for a call that words its own failures.
    pub(crate) async fn run_as<T, E>(
        &self,
        operation: &str,
        timeout: Duration,
        call: impl FnOnce(&mut D) -> Result<T, E> + Send + 'static,
    ) -> Result<T, E>
    where
        T: Send + 'static,
        E: From<DeviceOpError> + Send + 'static,
    {
        self.queue(operation, timeout, false, call).await
    }

    /// [`Self::run_as`] for a command that starts the device moving. A
    /// command queued behind a driver call that hung runs when that call
    /// finally returns, minutes later; one whose caller stopped waiting is
    /// dropped then instead of run.
    pub(crate) async fn run_motion<T, E>(
        &self,
        operation: &str,
        timeout: Duration,
        call: impl FnOnce(&mut D) -> Result<T, E> + Send + 'static,
    ) -> Result<T, E>
    where
        T: Send + 'static,
        E: From<DeviceOpError> + Send + 'static,
    {
        self.queue(operation, timeout, true, call).await
    }

    async fn queue<T, E>(
        &self,
        operation: &str,
        timeout: Duration,
        motion: bool,
        call: impl FnOnce(&mut D) -> Result<T, E> + Send + 'static,
    ) -> Result<T, E>
    where
        T: Send + 'static,
        E: From<DeviceOpError> + Send + 'static,
    {
        let (reply, answer) = oneshot::channel();
        let kind = self.kind;
        let command = operation.to_string();
        self.send(Box::new(move |device: &mut D| {
            if motion && reply.is_closed() {
                tracing::warn!(
                    "ASCOM {kind}: dropping {command}, a motion command its caller gave up on"
                );
                return;
            }
            // A caller that stopped waiting has been told of the timeout.
            let _ = reply.send(call(device));
        }))
        .await?;
        super::recv_with_timeout(self.kind, answer, timeout, operation).await
    }

    async fn send(&self, job: Job<D>) -> Result<(), DeviceOpError> {
        let Some(wait) = &self.queue_wait else {
            return self.jobs.send(job).await.map_err(|_| (self.stopped)());
        };
        match tokio::time::timeout(wait.wait, self.jobs.send(job)).await {
            Ok(sent) => sent.map_err(|_| (self.stopped)()),
            Err(_) => Err(DeviceOpError::Timeout {
                device_id: None,
                detail: wait.full.clone(),
            }),
        }
    }
}

/// A bounded wait for room in a device's queue, and what a caller is told
/// when the queue stays full.
pub(crate) struct QueueWait {
    pub(crate) wait: Duration,
    pub(crate) full: String,
}

/// The worker side of one device: runs each queued call against `device`.
fn pump<D: 'static>(
    mut device: D,
    mut queue: mpsc::Receiver<Job<D>>,
    close: impl FnOnce(&mut D) + 'static,
) -> DevicePump {
    let mut close = Some(close);
    Box::new(move || {
        use tokio::sync::mpsc::error::TryRecvError;
        match queue.try_recv() {
            Ok(job) => {
                job(&mut device);
                PumpOutcome::DidWork
            }
            Err(TryRecvError::Empty) => PumpOutcome::Idle,
            // The COM object is released when this closure is dropped, still
            // on the worker thread that owns the apartment.
            Err(TryRecvError::Disconnected) => {
                if let Some(close) = close.take() {
                    close(&mut device);
                }
                PumpOutcome::Finished
            }
        }
    })
}

/// An ASCOM failure as the driver traits classify it. `NotImplemented` is
/// `NotSupported`, as an Alpaca server's 0x400 is, so the shared rules of
/// `skotiq_device::ascom` see a missing member the same way over both
/// transports.
pub(crate) fn driver_error(error: DeviceOpError) -> skotiq_device::DriverError {
    match error {
        DeviceOpError::Unsupported { .. } => skotiq_device::DriverError::NotSupported,
        other => other.into(),
    }
}

/// The accessory heartbeat: `Connected` read back, `false` meaning the
/// device is gone, as the Alpaca probe reads it.
macro_rules! sta_accessory {
    ($wrapper:ty) => {
        #[async_trait::async_trait]
        impl skotiq_device::AccessoryDriver for $wrapper {
            async fn disconnect(&self) -> Result<(), skotiq_device::DriverError> {
                self.device
                    .run(
                        "disconnect",
                        $crate::timeout_ops::Timeouts::connection(),
                        |d| d.disconnect(),
                    )
                    .await
                    .map_err($crate::ascom_wrapper::sta_device::driver_error)
            }

            async fn heartbeat(&self) -> Result<(), skotiq_device::DriverError> {
                let connected = self
                    .device
                    .run(
                        "heartbeat",
                        $crate::timeout_ops::Timeouts::heartbeat(),
                        |d| d.is_connected(),
                    )
                    .await
                    .map_err($crate::ascom_wrapper::sta_device::driver_error)?;
                if connected {
                    Ok(())
                } else {
                    Err(skotiq_device::DriverError::NotConnected)
                }
            }
        }
    };
}
pub(crate) use sta_accessory;
