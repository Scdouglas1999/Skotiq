//! Vendor SDK loader infrastructure.
//!
//! Every vendor SDK wrapper has the same boilerplate:
//!
//! 1. A list of candidate library paths to search (vendor install dirs, system
//!    library paths, executable-relative locations).
//! 2. `libloading::Library::new(path)` until one succeeds.
//! 3. `Library::get::<fn>(b"SymbolName\0")` for each required symbol, stored as
//!    function pointers in a struct.
//! 4. A `OnceLock<Option<Self>>` singleton with a `get() -> Option<&'static Self>`
//!    accessor.
//!
//! Across 13 vendors that ~500-line block was copy-pasted 13 times. This module
//! centralizes the path search and symbol resolution, exposes a typed error
//! channel (`VendorLoadError`), and provides the [`load_vendor_sdk!`] macro that
//! generates the whole struct/static/impl group from a single declarative entry.
//!
//! # Why a macro and not just a trait
//!
//! Each vendor's function-pointer table has unique extern "C" signatures (different
//! parameter counts and types). A trait alone cannot express "give me a struct
//! whose fields are these specific `unsafe extern "C" fn(...)` types" without
//! significant generic gymnastics. The macro does the trivial code generation
//! (struct + impl) while delegating path search and library opening to the
//! runtime helper [`open_vendor_library`].
//!
//! # What a vendor gets
//!
//! One `load_vendor_sdk!` invocation declares the function-pointer table and
//! an [`SdkSlot`] that owns the lazily loaded table together with the lock
//! that serializes calls into it. Call sites reach the table only through an
//! [`SdkGuard`] (`XyzSdk::lock().await?`), so a vendor function cannot be
//! called without the lock, and a helper that runs under its caller's lock
//! takes `sdk: &XyzSdk` from that guard. A missing library is reported as
//! `DriverError::SdkNotInstalled`, a library that opens but lacks a required
//! symbol as `DriverError::SdkError`. A symbol's type may be written inline or
//! given as the vendor's existing `type Xyz = unsafe extern "C" fn(..)` alias.
//!
//! See `zwo/` for the canonical example covering three libraries with three
//! locks (`AsiSdk`, `EafSdk`, `EfwSdk`), `player_one/` for two libraries on
//! one lock (`shared_lock:`), and `atik/` or `qhy/` for `optional_symbols`:
//! entry points a vendor only added in a later SDK release, which must not
//! fail the whole load.
//!
//! On the macro: zwo, qhy, fli, svbony, moravian, atik, player_one (camera +
//! filter wheel), gphoto2, fujifilm. Touptek's white-label brands are chosen
//! by name at run time and their entry points carry the brand's prefix, so
//! its table is resolved by hand, but each brand still has an [`SdkSlot`], all
//! sharing one [`SdkLock`]. ioptron/lx200/skywatcher are serial protocols with
//! no SDK to load.

use skotiq_device::{DriverError, Vendor};
use std::future::Future;
use std::path::PathBuf;
use std::sync::{Arc, PoisonError};
use std::time::{Duration, Instant};
use thiserror::Error;
use tokio::sync::watch;

/// Errors that can occur while locating and loading a vendor SDK shared library.
///
/// Each variant is mapped to a distinct failure mode so callers can decide whether
/// to log at `debug` (expected absence — driver simply unavailable on this host),
/// `warn` (library present but corrupt), or `error` (library present but missing
/// a documented symbol — likely a version mismatch the user should know about).
#[derive(Debug, Error)]
pub enum VendorLoadError {
    /// None of the candidate library paths exist or were openable. This is the
    /// expected outcome on machines that simply don't have the vendor SDK
    /// installed and should be logged at `debug` level.
    #[error(
        "{vendor}: none of {candidates_tried} candidate library paths could be opened; last error: {last_error}"
    )]
    PathNotFound {
        vendor: &'static str,
        candidates_tried: usize,
        last_error: String,
    },

    /// A library was found and `libloading::Library::new` succeeded, but a
    /// required symbol could not be resolved. This indicates a version
    /// mismatch — the library is present but does not expose the API the
    /// driver expects. Always logged at `error` level so the user can update.
    #[error("{vendor}: failed to resolve symbol '{symbol}' from '{library_path}': {source}")]
    SymbolNotFound {
        vendor: &'static str,
        symbol: &'static str,
        library_path: String,
        source: libloading::Error,
    },

    /// A library file existed on disk but `libloading::Library::new` rejected
    /// it (corrupt file, ABI mismatch, missing transitive dependency).
    #[error("{vendor}: library at '{library_path}' could not be opened: {source}")]
    LibraryOpenFailed {
        vendor: &'static str,
        library_path: String,
        source: libloading::Error,
    },
}

/// Why a vendor SDK cannot be used on this host.
///
/// `NotInstalled` is the ordinary case for gear the user does not own (no
/// candidate library could be found or opened) and is reported quietly.
/// `Broken` means a library was opened but is unusable (a required symbol is
/// missing, or the vendor's init call failed); that is actionable and callers
/// keep warning about it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SdkUnavailable {
    NotInstalled(String),
    Broken(String),
}

impl SdkUnavailable {
    pub fn detail(&self) -> &str {
        match self {
            Self::NotInstalled(detail) | Self::Broken(detail) => detail,
        }
    }

    pub fn to_native_error(&self) -> DriverError {
        match self {
            Self::NotInstalled(detail) => DriverError::SdkNotInstalled(detail.clone()),
            Self::Broken(detail) => DriverError::SdkError(detail.clone()),
        }
    }
}

impl From<VendorLoadError> for SdkUnavailable {
    fn from(error: VendorLoadError) -> Self {
        match error {
            VendorLoadError::PathNotFound { .. } => Self::NotInstalled(error.to_string()),
            VendorLoadError::SymbolNotFound { .. } | VendorLoadError::LibraryOpenFailed { .. } => {
                Self::Broken(error.to_string())
            }
        }
    }
}

/// How many devices of one vendor SDK may be inside it at the same moment.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LockScope {
    /// One call at a time for the whole SDK.
    Sdk,
    /// One call at a time per device; calls for different devices overlap.
    Device,
}

/// The lock scope of each vendor's camera SDK: `Device` where a reference
/// driver runs two cameras of the vendor inside the SDK at once in one
/// process, `Sdk` where none does.
///
/// - ZWO: indi-asi gives each camera a worker thread that calls
///   `ASIGetExpStatus` and `ASIGetDataAfterExp` with no lock between cameras,
///   and ships `asi_multi_camera_test.cpp`, which exposes an imaging and a
///   guide camera on two threads at once.
/// - QHY: indi-qhy runs an imaging thread per camera, each blocked in
///   `GetQHYCCDSingleFrame` on its own handle.
/// - SVBony, Player One: indi-svbony and indi-playerone give each camera a
///   worker thread.
/// - Touptek family: indi-toupbase opens several cameras in one process and
///   the SDK delivers frames on its own threads.
/// - Atik: indi-atik runs an imaging thread per camera; the DLL takes its own
///   lock on every entry.
/// - FLI: libfli keeps one process-wide device table and indi-fli drives one
///   device per process.
/// - Moravian: indi-mi drives every camera from one thread.
/// - Fujifilm, gPhoto2 and anything else: no reference runs two at once.
pub fn lock_scope(vendor: &Vendor) -> LockScope {
    match vendor {
        Vendor::Zwo
        | Vendor::Qhy
        | Vendor::Svbony
        | Vendor::PlayerOne
        | Vendor::Touptek
        | Vendor::Atik => LockScope::Device,
        _ => LockScope::Sdk,
    }
}

/// The key of one device under an SDK's lock, from whatever names it there.
pub fn device_key(id: impl std::hash::Hash) -> u64 {
    use std::hash::{BuildHasher, BuildHasherDefault, DefaultHasher};
    BuildHasherDefault::<DefaultHasher>::default().hash_one(id)
}

/// The lock that serializes calls into one vendor SDK. Vendor SDKs are not
/// thread-safe, so a function table is only reachable through an [`SdkGuard`]
/// that holds this.
///
/// [`Self::lock`] holds the whole SDK: discovery, opening and closing a
/// device, and every device of an SDK whose scope is [`LockScope::Sdk`].
/// [`Self::lock_device`] holds one device of an SDK whose scope is
/// [`LockScope::Device`]: it excludes other calls for that device and any
/// holder of the whole SDK, and overlaps with calls for other devices.
pub struct SdkLock {
    whole: tokio::sync::RwLock<()>,
    devices: std::sync::Mutex<Vec<(u64, Arc<tokio::sync::Mutex<()>>)>>,
}

impl SdkLock {
    pub const fn new() -> Self {
        Self {
            whole: tokio::sync::RwLock::const_new(()),
            devices: std::sync::Mutex::new(Vec::new()),
        }
    }

    pub async fn lock(&'static self) -> SdkLockHeld {
        SdkLockHeld(Held::Sdk(self.whole.write().await))
    }

    pub fn try_lock(&'static self) -> Option<SdkLockHeld> {
        self.whole
            .try_write()
            .ok()
            .map(|held| SdkLockHeld(Held::Sdk(held)))
    }

    /// Holds the device `device` (see [`device_key`]), or the whole SDK when
    /// `scope` says its devices may not overlap.
    pub async fn lock_device(&'static self, scope: LockScope, device: u64) -> SdkLockHeld {
        if scope == LockScope::Sdk {
            return self.lock().await;
        }
        let shared = self.whole.read().await;
        let own = {
            let mut devices = self.devices.lock().unwrap_or_else(|e| e.into_inner());
            match devices.iter().find(|(key, _)| *key == device) {
                Some((_, own)) => own.clone(),
                None => {
                    let own = Arc::new(tokio::sync::Mutex::new(()));
                    devices.push((device, own.clone()));
                    own
                }
            }
        };
        SdkLockHeld(Held::Device {
            _own: own.lock_owned().await,
            _shared: shared,
        })
    }
}

impl Default for SdkLock {
    fn default() -> Self {
        Self::new()
    }
}

/// Proof that an [`SdkLock`] is held. Dropping it releases the lock.
pub struct SdkLockHeld(#[allow(dead_code)] Held);

enum Held {
    Sdk(#[allow(dead_code)] tokio::sync::RwLockWriteGuard<'static, ()>),
    Device {
        _own: tokio::sync::OwnedMutexGuard<()>,
        _shared: tokio::sync::RwLockReadGuard<'static, ()>,
    },
}

/// A loaded SDK function table together with its held lock. Dereferences to
/// the table, so a vendor function pointer can only be called while the lock is
/// held. Dropping the guard releases the lock.
pub struct SdkGuard<T: 'static> {
    table: &'static T,
    _held: SdkLockHeld,
}

impl<T: 'static> SdkGuard<T> {
    /// Pair a table with the held lock that protects it. For loaders that keep
    /// their tables somewhere other than an [`SdkSlot`].
    pub fn new(table: &'static T, held: SdkLockHeld) -> Self {
        Self { table, _held: held }
    }
}

impl<T: 'static> std::ops::Deref for SdkGuard<T> {
    type Target = T;

    fn deref(&self) -> &T {
        self.table
    }
}

/// An SDK that is known to be loaded but whose lock is not held. It cannot
/// call into the SDK; it exists so a caller can check "is the SDK there"
/// first and take the lock later.
pub struct SdkLoaded<T: 'static> {
    table: &'static T,
    lock: &'static SdkLock,
}

impl<T: 'static> Clone for SdkLoaded<T> {
    fn clone(&self) -> Self {
        *self
    }
}

impl<T: 'static> Copy for SdkLoaded<T> {}

impl<T: 'static> SdkLoaded<T> {
    pub fn new(table: &'static T, lock: &'static SdkLock) -> Self {
        Self { table, lock }
    }

    pub async fn lock(self) -> SdkGuard<T> {
        SdkGuard::new(self.table, self.lock.lock().await)
    }

    pub fn try_lock(self) -> Option<SdkGuard<T>> {
        self.lock
            .try_lock()
            .map(|held| SdkGuard::new(self.table, held))
    }

    /// See [`SdkLock::lock_device`].
    pub async fn lock_device(self, scope: LockScope, device: u64) -> SdkGuard<T> {
        SdkGuard::new(self.table, self.lock.lock_device(scope, device).await)
    }

    /// The table without its lock. Every use must say at the call site why
    /// the call is safe without serialization.
    pub fn unlocked(self) -> &'static T {
        self.table
    }
}

/// An SDK lock that was taken before the library was loaded, for callers that
/// must hold the lock while the (possibly slow) first load runs.
pub struct SdkLockGuard<T: 'static> {
    slot: &'static SdkSlot<T>,
    held: SdkLockHeld,
}

impl<T: 'static> SdkLockGuard<T> {
    /// The table, loaded on first use, for as long as this lock is held. For
    /// callers that keep holding the lock whether or not the SDK is there.
    pub fn table(&self) -> Result<&T, DriverError> {
        self.slot.table().map_err(SdkUnavailable::to_native_error)
    }

    /// Load the SDK (first use only) while keeping the lock.
    pub fn load(self) -> Result<SdkGuard<T>, DriverError> {
        let table = self.slot.table().map_err(SdkUnavailable::to_native_error)?;
        Ok(SdkGuard::new(table, self.held))
    }
}

/// One vendor SDK: its lazily loaded function table and the lock that
/// serializes calls into it.
pub struct SdkSlot<T: 'static> {
    table: std::sync::OnceLock<Result<T, SdkUnavailable>>,
    load: fn() -> Result<T, SdkUnavailable>,
    own_lock: SdkLock,
    shared_lock: Option<&'static SdkLock>,
}

impl<T: 'static> SdkSlot<T> {
    pub const fn new(load: fn() -> Result<T, SdkUnavailable>) -> Self {
        Self {
            table: std::sync::OnceLock::new(),
            load,
            own_lock: SdkLock::new(),
            shared_lock: None,
        }
    }

    /// A slot whose calls are serialized by `lock` instead of a lock of its
    /// own: several libraries from one vendor that must not run concurrently.
    pub const fn sharing_lock(
        load: fn() -> Result<T, SdkUnavailable>,
        lock: &'static SdkLock,
    ) -> Self {
        Self {
            table: std::sync::OnceLock::new(),
            load,
            own_lock: SdkLock::new(),
            shared_lock: Some(lock),
        }
    }

    fn table(&'static self) -> Result<&'static T, &'static SdkUnavailable> {
        self.table.get_or_init(self.load).as_ref()
    }

    pub fn sdk_lock(&'static self) -> &'static SdkLock {
        self.shared_lock.unwrap_or(&self.own_lock)
    }

    /// Presence probe: loads the library on first use.
    pub fn is_available(&'static self) -> bool {
        self.table().is_ok()
    }

    /// Why the SDK is unusable, or `None` when it loaded.
    pub fn unavailable(&'static self) -> Option<&'static SdkUnavailable> {
        self.table().err()
    }

    /// Check that the SDK is loaded without taking its lock.
    pub fn installed(&'static self) -> Result<SdkLoaded<T>, DriverError> {
        let table = self.table().map_err(SdkUnavailable::to_native_error)?;
        Ok(SdkLoaded::new(table, self.sdk_lock()))
    }

    /// Load the SDK, then take its lock.
    pub async fn lock(&'static self) -> Result<SdkGuard<T>, DriverError> {
        Ok(self.installed()?.lock().await)
    }

    /// Load the SDK, then hold one of its devices; see
    /// [`SdkLock::lock_device`].
    pub async fn lock_device(
        &'static self,
        scope: LockScope,
        device: u64,
    ) -> Result<SdkGuard<T>, DriverError> {
        Ok(self.installed()?.lock_device(scope, device).await)
    }

    /// Take the lock first; the caller loads under it with
    /// [`SdkLockGuard::load`].
    pub async fn lock_before_load(&'static self) -> SdkLockGuard<T> {
        SdkLockGuard {
            slot: self,
            held: self.sdk_lock().lock().await,
        }
    }
}

impl<S: Send + Sync + 'static> SdkSlot<S> {
    /// [`SdkScan::run`] under this SDK's lock, taken before the first load so
    /// the (possibly slow) load runs on the scan's blocking thread.
    pub async fn scan<T: Clone + Send + Sync + 'static>(
        &'static self,
        scans: &'static SdkScan<T>,
        deadline: Duration,
        scan: impl FnOnce(SdkLockGuard<S>) -> Result<T, DriverError> + Send + 'static,
    ) -> Result<T, DriverError> {
        scans.run(deadline, self.lock_before_load(), scan).await
    }
}

/// How long a discovery scan may wait for its SDK's lock and run before it
/// is reported as timed out.
pub const SCAN_DEADLINE: Duration = Duration::from_secs(10);

type ScanOutcome<T> = Option<Result<T, DriverError>>;

/// One kind of discovery scan into a vendor SDK (cameras, wheels, ...): at
/// most one runs at a time, and a caller that arrives while it runs
/// subscribes to its result instead of starting a second scan. Vendor SDKs
/// are not thread-safe, and equipment refreshes, the device manager and the
/// connect flow all discover at once.
pub struct SdkScan<T> {
    what: &'static str,
    running: std::sync::Mutex<Option<watch::Receiver<ScanOutcome<T>>>>,
}

impl<T: Clone + Send + Sync + 'static> SdkScan<T> {
    /// `what` names the scan in its errors ("ZWO camera").
    pub const fn new(what: &'static str) -> Self {
        Self {
            what,
            running: std::sync::Mutex::new(None),
        }
    }

    fn clear(&self) {
        *self.running.lock().unwrap_or_else(PoisonError::into_inner) = None;
    }

    /// Run `scan` on a blocking thread once `lock` is held, and share its
    /// result with everyone who asked while it ran. Both the lock wait and
    /// the scan are bounded by `deadline`. A scan that overruns keeps its
    /// lock and its slot until the SDK call actually returns: releasing the
    /// lock early would allow concurrent calls into a non-thread-safe SDK,
    /// and freeing the slot would let refreshes pile scans up behind a hung
    /// driver. Every caller gets a timed-out scan as `Timeout`, and the next
    /// discovery after the SDK returns scans again.
    pub async fn run<L: Send + 'static>(
        &'static self,
        deadline: Duration,
        lock: impl Future<Output = L> + Send + 'static,
        scan: impl FnOnce(L) -> Result<T, DriverError> + Send + 'static,
    ) -> Result<T, DriverError> {
        let mut outcome = {
            let mut running = self.running.lock().unwrap_or_else(PoisonError::into_inner);
            match running.as_ref() {
                Some(running) => running.clone(),
                None => {
                    let (tx, rx) = watch::channel(None);
                    *running = Some(rx.clone());
                    let publisher = Publisher { tx, scans: self };
                    tokio::spawn(publisher.scan(deadline, lock, scan));
                    rx
                }
            }
        };
        let result = outcome.wait_for(Option::is_some).await.map_err(|_| {
            DriverError::SdkError(format!(
                "{} discovery stopped before it finished",
                self.what
            ))
        })?;
        match result.as_ref() {
            Some(Ok(value)) => Ok(value.clone()),
            Some(Err(error)) => Err(shared_error(error)),
            None => unreachable!("wait_for returned before the outcome was published"),
        }
    }

    fn timed_out(&self, deadline: Duration) -> DriverError {
        let after = if deadline.subsec_nanos() == 0 {
            format!("{} seconds", deadline.as_secs())
        } else {
            format!("{} ms", deadline.as_millis())
        };
        DriverError::Timeout(format!("{} discovery timed out after {after}", self.what))
    }
}

/// Every subscriber gets its own copy of a shared failure, with the variant
/// callers branch on (a timeout, an SDK that is not installed) and the
/// message they show.
fn shared_error(error: &DriverError) -> DriverError {
    match error {
        DriverError::Timeout(message) => DriverError::Timeout(message.clone()),
        DriverError::SdkNotInstalled(message) => DriverError::SdkNotInstalled(message.clone()),
        DriverError::SdkError(message) => DriverError::SdkError(message.clone()),
        other => DriverError::SdkError(other.to_string()),
    }
}

/// Publishes a scan's outcome to every subscriber. Dropping it without a
/// result (the task was cancelled) frees the slot and wakes subscribers with
/// a closed channel.
struct Publisher<T: Clone + Send + Sync + 'static> {
    tx: watch::Sender<ScanOutcome<T>>,
    scans: &'static SdkScan<T>,
}

impl<T: Clone + Send + Sync + 'static> Publisher<T> {
    async fn scan<L: Send + 'static>(
        self,
        deadline: Duration,
        lock: impl Future<Output = L> + Send + 'static,
        scan: impl FnOnce(L) -> Result<T, DriverError> + Send + 'static,
    ) {
        let started = Instant::now();
        let Ok(held) = tokio::time::timeout(deadline, lock).await else {
            // Another operation owns the SDK for the whole window: give up
            // without queueing a scan behind it.
            let timed_out = self.scans.timed_out(deadline);
            self.finish(Err(timed_out));
            return;
        };
        let mut worker = tokio::task::spawn_blocking(move || scan(held));
        let remaining = deadline.saturating_sub(started.elapsed());
        match tokio::time::timeout(remaining, &mut worker).await {
            Ok(joined) => {
                let outcome = joined.unwrap_or_else(|error| {
                    Err(DriverError::SdkError(format!(
                        "{} discovery worker failed: {error}",
                        self.scans.what
                    )))
                });
                self.finish(outcome);
            }
            Err(_) => {
                self.publish(Err(self.scans.timed_out(deadline)));
                // Hold the slot until the stalled SDK call returns; the
                // publisher's drop frees it.
                let _ = worker.await;
            }
        }
    }

    /// Send the outcome while the scan still holds the slot, so callers that
    /// arrive during a stalled SDK call share the timeout instead of queueing
    /// another scan behind it.
    fn publish(&self, outcome: Result<T, DriverError>) {
        self.tx.send_replace(Some(outcome));
    }

    /// Free the slot first, then publish: a caller arriving after this starts
    /// a fresh scan rather than reading a finished one.
    fn finish(self, outcome: Result<T, DriverError>) {
        self.scans.clear();
        self.publish(outcome);
    }
}

impl<T: Clone + Send + Sync + 'static> Drop for Publisher<T> {
    fn drop(&mut self) {
        self.scans.clear();
    }
}

/// The devices of one SDK this process holds open, with what discovery
/// reports for each, so a discovery scan lists them without opening them
/// again: an SDK that keeps one handle per device closes a live session's
/// handle when discovery opens and closes the device.
///
/// Lock order: the registry's lock is never held while waiting for an SDK
/// lock or across an SDK call. Callers may take it briefly while they hold
/// the SDK lock (discovery, connect, disconnect), so no cycle exists.
pub struct OpenRegistry<K, V>(std::sync::Mutex<Option<std::collections::HashMap<K, V>>>);

impl<K: Eq + std::hash::Hash, V: Clone> OpenRegistry<K, V> {
    pub const fn new() -> Self {
        Self(std::sync::Mutex::new(None))
    }

    fn with<R>(&self, f: impl FnOnce(&mut std::collections::HashMap<K, V>) -> R) -> R {
        let mut open = self.0.lock().unwrap_or_else(PoisonError::into_inner);
        f(open.get_or_insert_with(std::collections::HashMap::new))
    }

    pub fn insert(&self, key: K, value: V) {
        self.with(|open| open.insert(key, value));
    }

    pub fn remove(&self, key: &K) {
        self.with(|open| open.remove(key));
    }

    pub fn get(&self, key: &K) -> Option<V> {
        self.with(|open| open.get(key).cloned())
    }

    /// Forget every device; for tests that share one registry.
    #[cfg(test)]
    pub fn clear(&self) {
        self.with(|open| open.clear());
    }
}

impl<K: Eq + std::hash::Hash, V: Clone> Default for OpenRegistry<K, V> {
    fn default() -> Self {
        Self::new()
    }
}

/// Build a deterministic search list for vendor shared libraries.
///
/// Flutter Linux desktop bundles place app-specific shared objects under
/// `bundle/lib/` next to the executable. On a Raspberry Pi appliance that is
/// the natural place to ship redistributable camera SDK `.so` files. Most
/// vendor examples only try the dynamic loader path or `/usr/lib`, which means
/// a perfectly packaged appliance can still fail native discovery. This helper
/// keeps the search order consistent across vendors.
pub fn vendor_library_candidates(library_names: &[&str], system_paths: &[&str]) -> Vec<PathBuf> {
    let mut candidates = Vec::new();

    if let Ok(exe_path) = std::env::current_exe() {
        if let Some(exe_dir) = exe_path.parent() {
            for name in library_names {
                push_unique(&mut candidates, exe_dir.join(name));
                push_unique(&mut candidates, exe_dir.join("lib").join(name));
                push_unique(&mut candidates, exe_dir.join("lib64").join(name));
            }

            if let Some(parent) = exe_dir.parent() {
                for name in library_names {
                    push_unique(&mut candidates, parent.join("lib").join(name));
                    push_unique(&mut candidates, parent.join("lib64").join(name));
                }
            }
        }
    }

    for name in library_names {
        push_unique(&mut candidates, PathBuf::from(name));
    }

    for path in system_paths {
        push_unique(&mut candidates, PathBuf::from(path));
    }

    candidates
}

fn push_unique(paths: &mut Vec<PathBuf>, path: PathBuf) {
    if !paths.iter().any(|existing| existing == &path) {
        paths.push(path);
    }
}

/// Pre-load libusb into the GLOBAL symbol namespace before any vendor SDK.
///
/// Some vendor camera SDKs (notably SVBony's `libSVBCameraSDK.so`) are built
/// expecting the HOST application to provide libusb: they call `libusb_init`
/// etc. as UNDEFINED symbols and carry no `NEEDED libusb` entry of their own.
/// Loaded the default way (RTLD_LOCAL, lazy binding) those symbols stay
/// unresolved and the first call ABORTS the whole process with
/// `symbol lookup error: undefined symbol: libusb_init` — i.e. merely having
/// an SVBony SDK installed crashes Skotiq on startup discovery. Loading
/// libusb once with `RTLD_GLOBAL` publishes its symbols so any such vendor SDK
/// can resolve them. Best-effort and idempotent: if libusb is absent, SDKs
/// that don't need it still load, and ones that do were already unusable.
///
/// Called at the top of `discover_native_devices` (before ANY vendor SDK loads —
/// most vendors use their own `Library::new`, not `open_vendor_library`).
pub fn ensure_libusb_global() {
    use std::sync::OnceLock;
    static LIBUSB: OnceLock<()> = OnceLock::new();
    LIBUSB.get_or_init(|| {
        #[cfg(unix)]
        {
            use libloading::os::unix::{Library, RTLD_GLOBAL, RTLD_NOW};
            for name in ["libusb-1.0.so.0", "libusb-1.0.so", "libusb.so"] {
                // SAFETY: loading a well-known system library. We intentionally
                // leak the handle (mem::forget) so its symbols stay resident
                // for the whole process lifetime — vendor SDKs resolve against
                // them lazily long after this returns.
                match unsafe { Library::open(Some(name), RTLD_GLOBAL | RTLD_NOW) } {
                    Ok(lib) => {
                        std::mem::forget(lib);
                        tracing::info!(
                            "Pre-loaded {} with RTLD_GLOBAL for vendor SDKs that \
                             expect host-provided libusb",
                            name
                        );
                        return;
                    }
                    Err(e) => {
                        tracing::debug!("libusb pre-load of {} failed: {}", name, e);
                    }
                }
            }
            tracing::debug!(
                "libusb not found to pre-load; vendor SDKs that need it \
                 (e.g. SVBony) may be unavailable but will not crash the process"
            );
        }
    });
}

/// Walk `candidate_paths` and return the first library that loads, along with
/// the path that produced it (for logging).
pub fn open_vendor_library(
    vendor: &'static str,
    candidate_paths: &[PathBuf],
) -> Result<(libloading::Library, PathBuf), VendorLoadError> {
    // Publish libusb symbols globally before touching any vendor SDK so SDKs
    // that expect host-provided libusb (SVBony) resolve instead of aborting.
    ensure_libusb_global();

    let mut last_error: Option<libloading::Error> = None;

    for path in candidate_paths {
        tracing::debug!("{}: trying to load SDK from {}", vendor, path.display());
        // SAFETY: libloading::Library::new is unsafe because loading a foreign
        // library executes arbitrary initialization code from that library. We
        // accept that risk; this is how every vendor SDK is loaded.
        match unsafe { libloading::Library::new(path) } {
            Ok(lib) => {
                tracing::info!("{}: loaded SDK from {}", vendor, path.display());
                return Ok((lib, path.clone()));
            }
            Err(e) => {
                tracing::debug!(
                    "{}: load attempt at {} failed: {}",
                    vendor,
                    path.display(),
                    e
                );
                last_error = Some(e);
            }
        }
    }

    Err(VendorLoadError::PathNotFound {
        vendor,
        candidates_tried: candidate_paths.len(),
        last_error: last_error
            .map(|e| e.to_string())
            .unwrap_or_else(|| "no candidate paths supplied".to_string()),
    })
}

/// Resolve a single symbol from an already-opened library. Wraps
/// `libloading::Library::get` with the project's typed error variant so symbol
/// failures carry the vendor + library path + symbol name in their error
/// payload.
///
/// `symbol_name_with_nul` MUST be NUL-terminated (e.g. `b"ASIGetNumOfConnectedCameras\0"`)
/// because that is what `libloading::Library::get` expects. `symbol_name_for_log`
/// is the same name without the NUL byte, for diagnostics.
///
/// # Safety
///
/// The caller must ensure `T` exactly matches the foreign function's ABI and
/// signature. Mismatched signatures invoke undefined behavior on call.
pub unsafe fn resolve_symbol<T: Copy>(
    vendor: &'static str,
    library: &libloading::Library,
    library_path: &std::path::Path,
    symbol_name_with_nul: &[u8],
    symbol_name_for_log: &'static str,
) -> Result<T, VendorLoadError> {
    match library.get::<T>(symbol_name_with_nul) {
        Ok(sym) => Ok(*sym),
        Err(e) => {
            tracing::error!(
                "{}: failed to resolve required symbol '{}' from '{}': {}",
                vendor,
                symbol_name_for_log,
                library_path.display(),
                e
            );
            Err(VendorLoadError::SymbolNotFound {
                vendor,
                symbol: symbol_name_for_log,
                library_path: library_path.display().to_string(),
                source: e,
            })
        }
    }
}

/// The exported C name of a symbol declared as `b"Name\0"`, for diagnostics:
/// it is what a user can look for in the library with `nm` or `dumpbin`.
pub fn symbol_name(symbol_with_nul: &'static [u8], fallback: &'static str) -> &'static str {
    symbol_with_nul
        .strip_suffix(b"\0")
        .and_then(|name| std::str::from_utf8(name).ok())
        .unwrap_or(fallback)
}

/// Declarative SDK loader generator.
///
/// Generates the per-vendor SDK struct (function-pointer table) and its
/// [`SdkSlot`] from a single declarative block.
///
/// # Example
///
/// ```ignore
/// load_vendor_sdk! {
///     /// ZWO ASI Camera SDK
///     vendor_name: "ZWO ASI Camera",
///     sdk_struct: AsiSdk,
///     sdk_static: ASI_SDK,
///     // Called on first use, so dynamic paths (e.g. exe-relative) work.
///     candidate_paths_fn: collect_asi_candidate_paths,
///     // Optional: serialize this library on another library's lock.
///     // shared_lock: VENDOR_SDK_LOCK,
///     symbols: {
///         get_num_cameras: b"ASIGetNumOfConnectedCameras\0"
///             => unsafe extern "C" fn() -> std::ffi::c_int,
///         open_camera: b"ASIOpenCamera\0"
///             => unsafe extern "C" fn(std::ffi::c_int) -> std::ffi::c_int,
///     }
/// }
/// ```
///
/// The macro generates roughly:
///
/// ```ignore
/// struct AsiSdk {
///     get_num_cameras: unsafe extern "C" fn() -> c_int,
///     open_camera: unsafe extern "C" fn(c_int) -> c_int,
///     _library: libloading::Library,
/// }
/// static ASI_SDK: SdkSlot<AsiSdk> = SdkSlot::new(AsiSdk::load_for_slot);
/// impl AsiSdk {
///     pub async fn lock() -> Result<SdkGuard<AsiSdk>, DriverError> { ... }
///     pub fn installed() -> Result<SdkLoaded<AsiSdk>, DriverError> { ... }
///     pub fn slot() -> &'static SdkSlot<AsiSdk> { ... }
///     pub fn is_available() -> bool { ... }
///     pub fn required_symbol_names() -> &'static [&'static str] { ... }
/// }
/// ```
///
/// Symbol resolution errors are logged at `error` level (see
/// [`resolve_symbol`]) and surface as `DriverError::SdkError`; a library that
/// cannot be found or opened is logged at `debug` and surfaces as
/// `DriverError::SdkNotInstalled`.
#[macro_export]
macro_rules! load_vendor_sdk {
    (@slot $sdk:ident) => {
        $crate::vendor::sdk_loader::SdkSlot::new($sdk::load_for_slot)
    };
    (@slot $sdk:ident, $shared_lock:path) => {
        $crate::vendor::sdk_loader::SdkSlot::sharing_lock($sdk::load_for_slot, &$shared_lock)
    };
    (
        $(#[$sdk_meta:meta])*
        vendor_name: $vendor_name:expr,
        sdk_struct: $sdk:ident,
        sdk_static: $sdk_static:ident,
        candidate_paths_fn: $paths_fn:path,
        $( shared_lock: $shared_lock:path, )?
        symbols: {
            $( $field:ident : $sym_bytes:expr => $sig:ty ),* $(,)?
        }
        $(
            , optional_symbols: {
                $( $opt_field:ident : $opt_sym_bytes:expr => $opt_sig:ty ),* $(,)?
            }
        )?
        $(,)?
    ) => {
        $(#[$sdk_meta])*
        pub(crate) struct $sdk {
            $(
                pub(crate) $field: $sig,
            )*
            $($(
                pub(crate) $opt_field: Option<$opt_sig>,
            )*)?
            #[allow(dead_code)]
            _library: libloading::Library,
        }

        static $sdk_static: $crate::vendor::sdk_loader::SdkSlot<$sdk> =
            $crate::load_vendor_sdk!(@slot $sdk $(, $shared_lock)?);

        #[allow(dead_code)]
        impl $sdk {
            fn load() -> Result<Self, $crate::vendor::sdk_loader::VendorLoadError> {
                let candidate_paths: Vec<std::path::PathBuf> = $paths_fn();

                let (library, library_path) =
                    match $crate::vendor::sdk_loader::open_vendor_library(
                        $vendor_name,
                        &candidate_paths,
                    ) {
                        Ok(pair) => pair,
                        Err(e) => {
                            // Path-not-found is the expected case on hosts
                            // that don't have the SDK installed; debug-level
                            // logging avoids spamming the user log.
                            tracing::debug!("{}: SDK unavailable: {}", $vendor_name, e);
                            return Err(e);
                        }
                    };

                // SAFETY: each symbol's signature is supplied by the macro
                // caller and must match the foreign function's ABI; the macro
                // forwards the burden to the declaration site.
                //
                // The `#[allow(clippy::macro_metavars_in_unsafe)]` is required
                // because `$sig` is interpolated inside an `unsafe { ... }`
                // block; this is intentional — `resolve_symbol` is unsafe and
                // the signature is part of the unsafe call.
                #[allow(clippy::macro_metavars_in_unsafe)]
                let result = (|| -> Result<Self, $crate::vendor::sdk_loader::VendorLoadError> {
                    Ok(Self {
                        $(
                            // SAFETY: `resolve_symbol::<F>` is `unsafe` because
                            // the caller asserts that the symbol's ABI matches
                            // the supplied `F = $sig`. The macro caller (vendor
                            // SDK declaration site — e.g. zwo.rs, fli.rs)
                            // hand-derives each signature from the vendor C
                            // header, and any mismatch will fail at the first
                            // FFI call. `library` outlives the returned function
                            // pointer because it is stored in the same
                            // `Self { _library: library }` struct that owns the
                            // resolved symbol.
                            $field: unsafe {
                                $crate::vendor::sdk_loader::resolve_symbol::<$sig>(
                                    $vendor_name,
                                    &library,
                                    &library_path,
                                    $sym_bytes,
                                    $crate::vendor::sdk_loader::symbol_name(
                                        $sym_bytes,
                                        stringify!($field),
                                    ),
                                )?
                            },
                        )*
                        $($(
                            // A symbol the vendor only added in a later SDK
                            // release. Absent means "this build predates the
                            // feature", which must not fail the whole load —
                            // callers branch on the `Option`.
                            //
                            // SAFETY: as above; `$opt_sig` is supplied by the
                            // declaration site from the vendor header.
                            $opt_field: unsafe {
                                match library.get::<$opt_sig>($opt_sym_bytes) {
                                    Ok(symbol) => Some(*symbol),
                                    Err(e) => {
                                        tracing::debug!(
                                            "{}: optional symbol '{}' not present in '{}': {}",
                                            $vendor_name,
                                            $crate::vendor::sdk_loader::symbol_name(
                                                $opt_sym_bytes,
                                                stringify!($opt_field),
                                            ),
                                            library_path.display(),
                                            e
                                        );
                                        None
                                    }
                                }
                            },
                        )*)?
                        _library: library,
                    })
                })();

                match result {
                    Ok(sdk) => {
                        tracing::info!(
                            "{}: all required symbols resolved",
                            $vendor_name
                        );
                        Ok(sdk)
                    }
                    Err(e) => {
                        // resolve_symbol already logged at error level; surface
                        // the typed error so callers can report *which* symbol
                        // an installed-but-outdated SDK is missing.
                        tracing::error!(
                            "{}: SDK present but symbol resolution failed: {}",
                            $vendor_name,
                            e
                        );
                        Err(e)
                    }
                }
            }

            fn load_for_slot() -> Result<Self, $crate::vendor::sdk_loader::SdkUnavailable> {
                Self::load().map_err(Into::into)
            }

            /// The SDK's table-and-lock slot, for callers that need more
            /// than [`lock`](Self::lock): taking the lock before the first
            /// load, or `try_lock` from a `Drop`.
            pub fn slot() -> &'static $crate::vendor::sdk_loader::SdkSlot<Self> {
                &$sdk_static
            }

            /// Load the SDK if needed, then take its lock. The returned guard
            /// dereferences to the function table.
            pub async fn lock() -> Result<
                $crate::vendor::sdk_loader::SdkGuard<Self>,
                ::skotiq_device::DriverError,
            > {
                $sdk_static.lock().await
            }

            /// Check that the SDK is loaded without taking its lock; lock the
            /// result later with `.lock().await`.
            pub fn installed() -> Result<
                $crate::vendor::sdk_loader::SdkLoaded<Self>,
                ::skotiq_device::DriverError,
            > {
                $sdk_static.installed()
            }

            /// Whether the SDK is usable on this host.
            pub fn is_available() -> bool {
                $sdk_static.is_available()
            }

            /// List of C symbol names this SDK requires. Returned in the order
            /// they are declared in the `load_vendor_sdk!` invocation. Useful
            /// for diagnostic tooling.
            pub fn required_symbol_names() -> &'static [&'static str] {
                &[$( stringify!($field) ),*]
            }
        }
    };
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn open_vendor_library_returns_path_not_found_when_all_candidates_fail() {
        // Use paths that definitely do not exist on any host.
        let candidates = vec![
            PathBuf::from("/nonexistent/path/foo.so"),
            PathBuf::from("/nonexistent/path/bar.dll"),
        ];
        let err = open_vendor_library("TestVendor", &candidates).expect_err("must fail");
        match err {
            VendorLoadError::PathNotFound {
                vendor,
                candidates_tried,
                ..
            } => {
                assert_eq!(vendor, "TestVendor");
                assert_eq!(candidates_tried, 2);
            }
            other => panic!("expected PathNotFound, got {:?}", other),
        }
    }

    #[test]
    fn open_vendor_library_returns_path_not_found_with_empty_candidate_list() {
        let err = open_vendor_library("TestVendor", &[]).expect_err("must fail");
        match err {
            VendorLoadError::PathNotFound {
                candidates_tried, ..
            } => {
                assert_eq!(candidates_tried, 0);
            }
            other => panic!("expected PathNotFound, got {:?}", other),
        }
    }

    #[test]
    fn vendor_library_candidates_include_flutter_bundle_lib_dir() {
        let candidates = vendor_library_candidates(
            &["libCameraSdk.so", "libCameraSdk.so.1"],
            &["/usr/lib/libCameraSdk.so"],
        );

        let exe_dir = std::env::current_exe()
            .expect("current exe")
            .parent()
            .expect("exe dir")
            .to_path_buf();

        assert_eq!(candidates.first(), Some(&exe_dir.join("libCameraSdk.so")));
        assert!(candidates.contains(&PathBuf::from("libCameraSdk.so")));
        assert!(candidates.contains(&exe_dir.join("lib").join("libCameraSdk.so")));
        assert!(candidates.contains(&PathBuf::from("/usr/lib/libCameraSdk.so")));
    }

    fn absent_library_candidates() -> Vec<PathBuf> {
        vec![PathBuf::from("/nonexistent/path/libnothing.so")]
    }

    crate::load_vendor_sdk! {
        #[allow(dead_code)]
        vendor_name: "Absent Test Vendor",
        sdk_struct: AbsentSdk,
        sdk_static: ABSENT_SDK,
        candidate_paths_fn: absent_library_candidates,
        symbols: {
            do_nothing: b"do_nothing\0" => AbsentFn,
        }
    }

    type AbsentFn = unsafe extern "C" fn() -> std::ffi::c_int;

    crate::load_vendor_sdk! {
        #[allow(dead_code)]
        vendor_name: "Absent Optional Vendor",
        sdk_struct: AbsentOptionalSdk,
        sdk_static: ABSENT_OPTIONAL_SDK,
        candidate_paths_fn: absent_library_candidates,
        symbols: {
            required: b"required\0" => AbsentFn,
        },
        optional_symbols: {
            added_in_a_later_release: b"maybe\0" => AbsentFn,
        }
    }

    #[test]
    fn optional_symbols_do_not_appear_in_the_required_list() {
        // A symbol declared optional must never be able to fail a load — the
        // Atik EFW entry points are absent from every pre-2021 SDK build.
        assert_eq!(AbsentOptionalSdk::required_symbol_names(), &["required"]);
    }

    #[test]
    fn generated_loader_reports_why_an_absent_sdk_failed() {
        // The whole point of the shared loader: a vendor can tell the user
        // "no SDK here" apart from "your SDK is missing symbol X".
        assert!(!AbsentSdk::is_available());

        let why = AbsentSdk::slot()
            .unavailable()
            .expect("a failed load must carry a reason");
        assert!(matches!(why, SdkUnavailable::NotInstalled(_)), "{why:?}");
        let reason = why.detail();
        assert!(reason.contains("Absent Test Vendor"), "reason: {reason}");
        assert!(
            reason.contains("candidate library paths"),
            "reason: {reason}"
        );
        assert_eq!(AbsentSdk::required_symbol_names(), &["do_nothing"]);
    }

    #[test]
    fn symbol_names_in_diagnostics_are_the_exported_c_names() {
        assert_eq!(
            symbol_name(b"ASIOpenCamera\0", "open_camera"),
            "ASIOpenCamera"
        );
        assert_eq!(symbol_name(b"no terminator", "fallback"), "fallback");
    }

    #[tokio::test]
    async fn a_missing_library_is_reported_as_not_installed() {
        let error = match AbsentSdk::lock().await {
            Ok(_) => panic!("an absent library must not yield a guard"),
            Err(error) => error,
        };
        match &error {
            DriverError::SdkNotInstalled(detail) => {
                assert!(detail.contains("Absent Test Vendor"), "detail: {detail}");
                assert!(
                    detail.contains("candidate library paths"),
                    "detail: {detail}"
                );
            }
            other => panic!("expected SdkNotInstalled, got {other:?}"),
        }
        assert!(matches!(
            AbsentSdk::installed().err(),
            Some(DriverError::SdkNotInstalled(_))
        ));
        assert!(!AbsentSdk::is_available());
    }

    #[test]
    fn a_library_that_opens_but_lacks_a_symbol_is_an_sdk_error_not_absent() {
        let broken: SdkUnavailable = VendorLoadError::SymbolNotFound {
            vendor: "TestVendor",
            symbol: "do_nothing",
            library_path: "/x/libtest.so".to_string(),
            source: libloading::Error::DlSymUnknown,
        }
        .into();
        assert!(matches!(
            broken.to_native_error(),
            DriverError::SdkError(detail) if detail.contains("do_nothing")
        ));
    }

    struct FakeTable {
        in_call: std::sync::atomic::AtomicBool,
        overlaps: std::sync::atomic::AtomicUsize,
        calls: std::sync::atomic::AtomicUsize,
    }

    fn load_fake_table() -> Result<FakeTable, SdkUnavailable> {
        Ok(FakeTable {
            in_call: std::sync::atomic::AtomicBool::new(false),
            overlaps: std::sync::atomic::AtomicUsize::new(0),
            calls: std::sync::atomic::AtomicUsize::new(0),
        })
    }

    async fn call_through(slot: &'static SdkSlot<FakeTable>) {
        use std::sync::atomic::Ordering;
        for _ in 0..50 {
            let sdk = slot.lock().await.expect("fake table loads");
            if sdk.in_call.swap(true, Ordering::SeqCst) {
                sdk.overlaps.fetch_add(1, Ordering::SeqCst);
            }
            // Give the other task every chance to run while the guard is held.
            tokio::task::yield_now().await;
            std::thread::sleep(std::time::Duration::from_micros(200));
            sdk.calls.fetch_add(1, Ordering::SeqCst);
            sdk.in_call.store(false, Ordering::SeqCst);
        }
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn the_guard_serializes_two_tasks_on_one_lock() {
        use std::sync::atomic::Ordering;
        static SLOT: SdkSlot<FakeTable> = SdkSlot::new(load_fake_table);
        let first = tokio::spawn(call_through(&SLOT));
        let second = tokio::spawn(call_through(&SLOT));
        first.await.unwrap();
        second.await.unwrap();

        let sdk = SLOT.lock().await.unwrap();
        assert_eq!(sdk.calls.load(Ordering::SeqCst), 100);
        assert_eq!(sdk.overlaps.load(Ordering::SeqCst), 0);

        // While one guard is alive no second one can be had, by any route.
        let loaded = SLOT.installed().unwrap();
        assert!(loaded.try_lock().is_none());
        assert!(
            tokio::time::timeout(std::time::Duration::from_millis(20), SLOT.lock())
                .await
                .is_err()
        );
        drop(sdk);
        assert!(loaded.try_lock().is_some());
    }

    #[tokio::test]
    async fn slots_that_share_a_lock_exclude_each_other() {
        static SHARED: SdkLock = SdkLock::new();
        static CAMERA: SdkSlot<FakeTable> = SdkSlot::sharing_lock(load_fake_table, &SHARED);
        static WHEEL: SdkSlot<FakeTable> = SdkSlot::sharing_lock(load_fake_table, &SHARED);
        static ALONE: SdkSlot<FakeTable> = SdkSlot::new(load_fake_table);

        let camera = CAMERA.lock().await.unwrap();
        assert!(WHEEL.installed().unwrap().try_lock().is_none());
        assert!(ALONE.installed().unwrap().try_lock().is_some());
        drop(camera);
        assert!(WHEEL.installed().unwrap().try_lock().is_some());
    }

    #[tokio::test]
    async fn two_devices_of_a_device_scoped_sdk_overlap_and_one_device_does_not() {
        static LOCK: SdkLock = SdkLock::new();
        let short = std::time::Duration::from_millis(20);

        let first = LOCK.lock_device(LockScope::Device, device_key(1)).await;
        let second =
            tokio::time::timeout(short, LOCK.lock_device(LockScope::Device, device_key(2)))
                .await
                .expect("another device enters the SDK beside the first");
        assert!(
            tokio::time::timeout(short, LOCK.lock_device(LockScope::Device, device_key(1)))
                .await
                .is_err(),
            "a second call for the same device waits"
        );
        assert!(
            LOCK.try_lock().is_none(),
            "the whole SDK is not free while a device is inside it"
        );
        drop(first);
        drop(second);
        let whole = LOCK.lock().await;
        assert!(
            tokio::time::timeout(short, LOCK.lock_device(LockScope::Device, device_key(2)))
                .await
                .is_err(),
            "a device waits for a holder of the whole SDK"
        );
        drop(whole);
    }

    #[tokio::test]
    async fn every_device_of_an_sdk_scoped_sdk_waits_for_the_other() {
        static LOCK: SdkLock = SdkLock::new();
        let first = LOCK.lock_device(LockScope::Sdk, device_key(1)).await;
        assert!(tokio::time::timeout(
            std::time::Duration::from_millis(20),
            LOCK.lock_device(LockScope::Sdk, device_key(2))
        )
        .await
        .is_err());
        drop(first);
    }

    /// The table is evidence about each SDK; a vendor moves between the two
    /// sides only with a reference that shows the new side.
    #[test]
    fn the_lock_scope_of_each_camera_sdk() {
        use skotiq_device::Vendor;
        for vendor in [
            Vendor::Zwo,
            Vendor::Qhy,
            Vendor::Svbony,
            Vendor::PlayerOne,
            Vendor::Touptek,
            Vendor::Atik,
        ] {
            assert_eq!(lock_scope(&vendor), LockScope::Device, "{vendor:?}");
        }
        for vendor in [
            Vendor::Fli,
            Vendor::Moravian,
            Vendor::Fujifilm,
            Vendor::GPhoto2,
        ] {
            assert_eq!(lock_scope(&vendor), LockScope::Sdk, "{vendor:?}");
        }
    }

    #[tokio::test]
    async fn a_lock_taken_before_the_load_still_reports_an_absent_library() {
        let held = AbsentSdk::slot().lock_before_load().await;
        assert!(matches!(
            held.load().err(),
            Some(DriverError::SdkNotInstalled(_))
        ));
    }

    #[test]
    fn vendor_library_candidates_deduplicate_paths() {
        let candidates = vendor_library_candidates(&["libCameraSdk.so"], &["libCameraSdk.so"]);

        assert_eq!(
            candidates
                .iter()
                .filter(|path| path.as_os_str() == "libCameraSdk.so")
                .count(),
            1
        );
    }

    /// Stands in for an SDK table; the tests only exercise its lock.
    struct NoSdk;

    fn load_no_sdk() -> Result<NoSdk, SdkUnavailable> {
        Ok(NoSdk)
    }

    fn slot_is_free<T>(scans: &SdkScan<T>) -> bool {
        scans
            .running
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .is_none()
    }

    #[tokio::test]
    async fn discovery_times_out_behind_a_camera_operation_without_queueing_a_scan() {
        static SDK: SdkSlot<NoSdk> = SdkSlot::new(load_no_sdk);
        static SCANS: SdkScan<i32> = SdkScan::new("test");
        let camera_operation = SDK.lock().await.unwrap();
        let result = SDK
            .scan(&SCANS, Duration::from_millis(20), |_| {
                panic!("must not probe while another camera operation owns the SDK");
            })
            .await;
        assert!(matches!(result, Err(DriverError::Timeout(_))));
        assert!(slot_is_free(&SCANS));
        drop(camera_operation);
        assert_eq!(
            SDK.scan(&SCANS, Duration::from_secs(1), |_| Ok(7))
                .await
                .unwrap(),
            7
        );
    }

    #[tokio::test]
    async fn callers_that_overlap_share_one_scan() {
        static SDK: SdkSlot<NoSdk> = SdkSlot::new(load_no_sdk);
        static SCANS: SdkScan<usize> = SdkScan::new("test");
        static RUNS: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
        let (started_tx, started_rx) = tokio::sync::oneshot::channel();
        let (release_tx, release_rx) = std::sync::mpsc::channel::<()>();
        let first = tokio::spawn(SDK.scan(&SCANS, Duration::from_secs(5), move |_| {
            started_tx.send(()).unwrap();
            release_rx.recv_timeout(Duration::from_secs(5)).unwrap();
            Ok(RUNS.fetch_add(1, std::sync::atomic::Ordering::SeqCst) + 1)
        }));
        started_rx.await.unwrap();
        let second = tokio::spawn(SDK.scan(
            &SCANS,
            Duration::from_secs(5),
            |_| -> Result<usize, DriverError> {
                panic!("an overlapping caller must join the running scan");
            },
        ));
        // Let the second caller subscribe before the scan finishes.
        tokio::task::yield_now().await;
        release_tx.send(()).unwrap();
        assert_eq!(first.await.unwrap().unwrap(), 1);
        assert_eq!(second.await.unwrap().unwrap(), 1);
        assert_eq!(RUNS.load(std::sync::atomic::Ordering::SeqCst), 1);
        assert!(slot_is_free(&SCANS));
    }

    #[tokio::test]
    async fn stalled_sdk_scan_releases_the_caller_but_keeps_its_lock_and_blocks_duplicates() {
        static SDK: SdkSlot<NoSdk> = SdkSlot::new(load_no_sdk);
        static SCANS: SdkScan<i32> = SdkScan::new("test");
        let (started_tx, started_rx) = tokio::sync::oneshot::channel();
        let (release_tx, release_rx) = std::sync::mpsc::channel();
        let scan = tokio::spawn(SDK.scan(&SCANS, Duration::from_millis(500), move |_| {
            started_tx.send(()).unwrap();
            release_rx.recv_timeout(Duration::from_secs(5)).unwrap();
            Ok(1)
        }));
        started_rx.await.unwrap();
        let result = scan.await.unwrap();
        let lock_still_held = SDK.installed().unwrap().try_lock().is_none();
        let duplicate = SDK
            .scan(&SCANS, Duration::from_secs(1), |_| {
                panic!("refresh must not start another scan while the first is stalled");
            })
            .await;
        // Release the test worker before asserting so a failed test cannot
        // leave the runtime waiting for the blocking task at shutdown.
        release_tx.send(()).unwrap();
        tokio::time::timeout(Duration::from_secs(1), async {
            while !slot_is_free(&SCANS) {
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
        assert!(matches!(result, Err(DriverError::Timeout(_))));
        assert!(lock_still_held);
        assert!(matches!(duplicate, Err(DriverError::Timeout(_))));
        assert_eq!(
            SDK.scan(&SCANS, Duration::from_secs(1), |_| Ok(9))
                .await
                .unwrap(),
            9
        );
    }

    #[test]
    fn an_open_registry_answers_for_a_device_until_it_is_forgotten() {
        static OPEN: OpenRegistry<i32, &str> = OpenRegistry::new();
        assert_eq!(OPEN.get(&7), None);
        OPEN.insert(7, "EAF");
        OPEN.insert(8, "EFW");
        assert_eq!(OPEN.get(&7), Some("EAF"));
        OPEN.remove(&7);
        assert_eq!((OPEN.get(&7), OPEN.get(&8)), (None, Some("EFW")));
        OPEN.clear();
        assert_eq!(OPEN.get(&8), None);
    }
}
