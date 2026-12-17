//! Live stacking: multi-filter registry fed frame by frame from Dart.
//!
//! Each optical filter (or `"Unfiltered"`) owns an independent [`SlotHandle`]
//! with a microsecond-locked metadata `RwLock` separate from the heavy
//! `LiveStacker` pixel mutex so UI queries, wait-free atomics, Darkroom
//! cache-identity checks, and other filters never stall behind a heavy stack.
//!
//! Preview rendering works directly off un-quantized `f32` running means on
//! background worker threads using native-resolution local sky-noise estimation
//! and progressive, sky-relative display stretching so faint structure visibly reveals itself
//! as more frames integrate.

use std::collections::BTreeMap;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock, RwLock, RwLockReadGuard, RwLockWriteGuard};

use rayon::prelude::*;
use skotiq_imaging::recipe::OpImage;
use skotiq_imaging::stack_master::{write_stack_master_with_wcs, FrameProvenance};
use skotiq_imaging::stacking::{
    debayer_cfa_to_rgb, FrameRefusal, FrameRefusalKind, FrameTelemetry, LiveStackConfig,
    LiveStackFraming, LiveStacker, StackerStartError, StackingStats,
};
use skotiq_imaging::{read_image, ColorFilterArray, ImageData, StarDetectionConfig};

use crate::error::{ErrorKind, SkotiqError};

pub mod broadcast;
mod color_preview;
mod framing;
use crate::live_temporal_flats::{observe, LiveTemporalFlats};
use framing::{reference_wcs, FrameView};
use std::borrow::Cow;

pub use skotiq_imaging::stacking::SensorMode;
pub use skotiq_imaging::DebayerAlgorithm;

/// How the stacker reads a frame's channels (`skotiq_imaging::stacking::SensorMode`).
#[flutter_rust_bridge::frb(mirror(SensorMode))]
pub enum _SensorMode {
    Mono,
    Osc,
    Auto,
}

/// How a one-shot-color frame is demosaiced (`skotiq_imaging::DebayerAlgorithm`).
#[flutter_rust_bridge::frb(mirror(DebayerAlgorithm))]
pub enum _DebayerAlgorithm {
    Bilinear,
    VNG,
    SuperPixel,
}

/// Default filter slot key when no filter is declared.
pub(crate) const DEFAULT_FILTER_KEY: &str = "Unfiltered";

/// The slot a requested or header filter names; a blank one is the default.
pub(crate) fn normalize_filter_key(raw: Option<&str>) -> String {
    match raw.map(str::trim) {
        Some(s) if !s.is_empty() => s.to_string(),
        _ => DEFAULT_FILTER_KEY.to_string(),
    }
}

/// What the stacker is set up with.
#[derive(Debug, Clone)]
pub struct ApiLiveStackingConfig {
    /// Display and master field: intersection (default) or reference.
    pub framing: Option<String>,
    /// Host-matched master for this reference exposure.
    pub temporal_flat_reference: Option<String>,
    pub sigma_clip_enabled: bool,
    pub sigma_clip_threshold: f64,
    pub max_match_stars: u32,
    pub match_radius_px: f64,
    pub match_flux_tolerance: f64,
    pub min_matched_pairs: u32,
    /// Maximum accepted inlier alignment residual in pixels (default 2.0).
    pub max_alignment_residual_px: f64,
    /// The residual limit in multiples of the stars' HFR, when larger than
    /// `max_alignment_residual_px`; 0 turns it off.
    pub max_alignment_residual_hfr: f64,
    /// Star detection threshold in sky-noise sigmas (default 4.0).
    pub star_detection_sigma: f64,
    /// Minimum star SNR for alignment detection (default 8.0).
    pub star_detection_min_snr: f64,
    pub sensor_mode: SensorMode,
    /// Explicit color filter array override: a Bayer pattern
    /// (`"RGGB"`/`"BGGR"`/`"GRBG"`/`"GBRG"`, case-insensitive) or a 36-letter
    /// X-Trans cell.
    pub bayer_pattern: Option<String>,
    pub demosaic_quality: DebayerAlgorithm,
}

/// The stacker's running tally.
#[derive(Debug, Clone)]
pub struct ApiLiveStackingStats {
    pub stacked_frame_count: u32,
    pub total_frames_attempted: u32,
    pub rejected_alignment_failures: u32,
    pub avg_matched_pairs: f64,
    pub avg_alignment_residual: f64,
    pub total_sigma_rejected_pixels: u64,
    pub total_integration_secs: f64,
    /// Frames left out for being taken through another filter than the stack's.
    pub other_filter_frames: u32,
    /// The filter of the most recent such frame.
    pub last_other_filter: Option<String>,
    /// The filter the stack is of; `None` when its reference named none.
    pub filter: Option<String>,
}

impl From<StackingStats> for ApiLiveStackingStats {
    fn from(s: StackingStats) -> Self {
        Self {
            stacked_frame_count: s.stacked_frame_count,
            total_frames_attempted: s.total_frames_attempted,
            rejected_alignment_failures: s.rejected_alignment_failures,
            avg_matched_pairs: s.avg_matched_pairs,
            avg_alignment_residual: s.avg_alignment_residual,
            total_sigma_rejected_pixels: s.total_sigma_rejected_pixels,
            total_integration_secs: 0.0,
            other_filter_frames: s.other_filter_frames,
            last_other_filter: s.last_other_filter,
            filter: s.filter,
        }
    }
}

/// One per-frame evaluation record surfaced to the UI so live stacking is
/// transparent rather than a black box.
#[derive(Debug, Clone)]
pub struct ApiLiveStackFrameEvent {
    pub sequence_index: u32,
    pub filter_key: String,
    pub source_label: String,
    pub accepted: bool,
    pub rejection_reason: Option<String>,
    pub detected_stars: u32,
    pub matched_pairs: u32,
    pub inlier_pairs: u32,
    pub alignment_residual_px: f64,
    pub shift_x_px: f64,
    pub shift_y_px: f64,
    pub rotation_deg: f64,
    pub sigma_rejected_pixels: u64,
    pub exposure_secs: Option<f64>,
    pub timestamp_ms: i64,
}

/// Summary of one active per-filter stack slot.
#[derive(Debug, Clone)]
pub struct ApiLiveStackFilterSummary {
    pub origin_x: u32,
    pub origin_y: u32,
    pub reference_width: u32,
    pub reference_height: u32,
    pub filter_key: String,
    pub width: u32,
    pub height: u32,
    pub channels: u32,
    pub reference_image_path: Option<String>,
    pub revision: u64,
    pub stats: ApiLiveStackingStats,
}

/// The current stack and the tally behind it.
#[derive(Debug, Clone)]
pub struct ApiLiveStackingResult {
    pub origin_x: u32,
    pub origin_y: u32,
    pub reference_width: u32,
    pub reference_height: u32,
    pub width: u32,
    pub height: u32,
    /// Channel count of the stacked result: `1` for a monochrome session, `3`
    /// for an OSC/color session, whose `data` is interleaved RGB16.
    pub channels: u32,
    pub data: Vec<u16>,
    /// How many stack pixels each side of a `data` pixel spans: 1 for the
    /// stack at full resolution. `width` and `height` are of `data`; the
    /// origin and reference size stay in stack pixels.
    pub binning: u32,
    pub stats: ApiLiveStackingStats,
    pub filter_key: String,
    pub revision: u64,
    pub last_event: Option<ApiLiveStackFrameEvent>,
}

/// Stretched RGBA8 preview returned from off-UI-thread worker pool rendering.
#[derive(Debug, Clone)]
pub struct ApiStretchedPreview {
    pub origin_x: u32,
    pub origin_y: u32,
    pub reference_width: u32,
    pub reference_height: u32,
    pub width: u32,
    pub height: u32,
    pub channels: u32,
    pub rgba: Vec<u8>,
}

/// What was written when the stacked master was saved.
#[derive(Debug, Clone)]
pub struct ApiLiveStackingMaster {
    pub file_path: String,
    pub stacked_frame_count: u32,
    /// The master's `EXPTIME`: Σ of the exposures the stacked frames reported.
    pub total_integration_secs: f64,
    /// The master's `DATE-OBS`: the earliest stacked frame's stamp, or the
    /// moment the stack started when no frame carried one.
    pub date_obs: String,
}

/// How CFA frames become RGB for the current session: decided once at start
/// (from the settings and the reference frame's Bayer geometry) and used for
/// every later frame, so the whole stack is demosaiced the same way.
#[derive(Debug, Clone, Copy)]
struct ColorIngest {
    pattern: ColorFilterArray,
    algorithm: DebayerAlgorithm,
}

#[derive(Debug, Clone)]
struct CachedRgbaPreview {
    revision: u64,
    view: FrameView,
    max_dimension: u32,
    width: u32,
    height: u32,
    channels: u32,
    rgba: Vec<u8>,
}

/// Lightweight, microsecond-locked metadata snapshot for one filter slot.
struct SlotMeta {
    filter_key: String,
    view: FrameView,
    channels: u32,
    color: Option<ColorIngest>,
    reference_image_path: Option<String>,
    revision: u64,
    stats: ApiLiveStackingStats,
    last_event: Option<ApiLiveStackFrameEvent>,
}

impl SlotMeta {
    fn record_frame_event(
        &mut self,
        telemetry: FrameTelemetry,
        sequence_index: u32,
        source_label: String,
        accepted: bool,
        rejection_reason: Option<String>,
        exposure_secs: Option<f64>,
    ) -> ApiLiveStackFrameEvent {
        let event = ApiLiveStackFrameEvent {
            sequence_index,
            filter_key: self.filter_key.clone(),
            source_label,
            accepted,
            rejection_reason,
            detected_stars: telemetry.detected_stars,
            matched_pairs: telemetry.matched_pairs,
            inlier_pairs: telemetry.inlier_pairs,
            alignment_residual_px: telemetry.alignment_residual_px,
            shift_x_px: telemetry.shift_x_px,
            shift_y_px: telemetry.shift_y_px,
            rotation_deg: telemetry.rotation_deg,
            sigma_rejected_pixels: telemetry.sigma_rejected_pixels,
            exposure_secs,
            timestamp_ms: chrono::Utc::now().timestamp_millis(),
        };
        self.last_event = Some(event.clone());
        event
    }
}

/// One filter's stack. Lock order is on [`LIVE_STACKERS`].
struct SlotHandle {
    reference_wcs: skotiq_imaging::FitsHeader,
    meta: RwLock<SlotMeta>,
    stacker: Mutex<LiveStacker>,
    temporal_flats: Mutex<LiveTemporalFlats>,
    preview_cache: Mutex<Option<CachedRgbaPreview>>,
}

impl SlotHandle {
    fn read_meta(&self) -> RwLockReadGuard<'_, SlotMeta> {
        self.meta
            .read()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn write_meta(&self) -> RwLockWriteGuard<'_, SlotMeta> {
        self.meta
            .write()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn lock_stacker(&self) -> MutexGuard<'_, LiveStacker> {
        self.stacker
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn lock_preview_cache(&self) -> MutexGuard<'_, Option<CachedRgbaPreview>> {
        self.preview_cache
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}

fn stats_api_from_stacker(stacker: &LiveStacker) -> ApiLiveStackingStats {
    let mut stats: ApiLiveStackingStats = stacker.get_stats().into();
    stats.total_integration_secs = stacker.provenance().total_integration_secs();
    stats
}

struct StackerRegistry {
    slots: BTreeMap<String, Arc<SlotHandle>>,
    active_key: Option<String>,
    next_revision: u64,
}

impl StackerRegistry {
    fn new() -> Self {
        Self {
            slots: BTreeMap::new(),
            active_key: None,
            next_revision: 0,
        }
    }

    fn bump_revision(&mut self) -> u64 {
        self.next_revision = self.next_revision.saturating_add(1);
        self.next_revision
    }

    fn resolve_existing_key(&self, raw: &str) -> Option<String> {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            return None;
        }
        if self.slots.contains_key(trimmed) {
            return Some(trimmed.to_string());
        }
        let keys: Vec<&String> = self.slots.keys().collect();
        match skotiq_device::match_filter_slot(&keys, trimmed) {
            skotiq_device::FilterSlotMatch::Slot(slot) => Some(keys[slot].clone()),
            _ => None,
        }
    }

    fn resolve_key(&self, filter_key: Option<&str>) -> Option<String> {
        if let Some(raw) = filter_key {
            let trimmed = raw.trim();
            if !trimmed.is_empty() {
                return self.resolve_existing_key(trimmed);
            }
        }
        self.active_key
            .clone()
            .or_else(|| self.slots.keys().next().cloned())
    }

    fn get_handle(&self, filter_key: Option<&str>) -> Option<(String, Arc<SlotHandle>)> {
        let key = self.resolve_key(filter_key)?;
        let handle = self.slots.get(&key).map(Arc::clone)?;
        Some((key, handle))
    }
}

/// Lock order, outermost first: `SlotHandle.stacker`, this registry,
/// `SlotHandle.meta`, `SlotHandle.preview_cache`.
///
/// Add and reset hold `stacker` while they bump the registry revision.
/// Nothing holds the registry and then locks `stacker`: lookups clone the
/// slot `Arc` and drop the registry guard first. `sync_atomic_counters`
/// reads `meta` under the registry, which is registry-before-meta. `meta`
/// and `preview_cache` are not held across a registry or stacker lock.
static LIVE_STACKERS: OnceLock<Mutex<StackerRegistry>> = OnceLock::new();
static ACTIVE_SLOT_COUNT: AtomicU32 = AtomicU32::new(0);
static ACTIVE_FRAME_COUNT: AtomicU32 = AtomicU32::new(0);

fn acquire_registry() -> MutexGuard<'static, StackerRegistry> {
    LIVE_STACKERS
        .get_or_init(|| Mutex::new(StackerRegistry::new()))
        .lock()
        .unwrap_or_else(|poisoned| {
            tracing::warn!(
                "Live stacker mutex was poisoned (a previous operation panicked); recovering"
            );
            poisoned.into_inner()
        })
}

fn sync_atomic_counters(registry: &StackerRegistry) {
    ACTIVE_SLOT_COUNT.store(registry.slots.len() as u32, Ordering::Release);
    let active_frames = registry
        .resolve_key(None)
        .and_then(|key| registry.slots.get(&key))
        .map(|slot| slot.read_meta().stats.stacked_frame_count)
        .unwrap_or(0);
    ACTIVE_FRAME_COUNT.store(active_frames, Ordering::Release);
}

fn not_started() -> SkotiqError {
    SkotiqError::image_error("Live stacker not initialized".to_string())
}

fn source_label_from_path(path: &str) -> String {
    std::path::Path::new(path)
        .file_name()
        .and_then(|n| n.to_str())
        .map(ToOwned::to_owned)
        .unwrap_or_else(|| path.to_string())
}

fn parse_bayer_pattern(pattern: &Option<String>) -> Result<Option<ColorFilterArray>, String> {
    match pattern.as_deref().map(str::trim) {
        None | Some("") => Ok(None),
        Some(s) => ColorFilterArray::parse(s).map(Some).ok_or_else(|| {
            format!(
                "Unknown Bayer pattern '{}' (expected one of: RGGB, BGGR, GRBG, GBRG, or a \
                 36-letter X-Trans cell)",
                s
            )
        }),
    }
}

fn stacker_config(config: &ApiLiveStackingConfig) -> Result<LiveStackConfig, SkotiqError> {
    let parsed = || -> Result<LiveStackConfig, String> {
        let max_residual = if config.max_alignment_residual_px.is_finite()
            && config.max_alignment_residual_px > 0.0
        {
            config.max_alignment_residual_px
        } else {
            2.0
        };
        let detection_sigma =
            if config.star_detection_sigma.is_finite() && config.star_detection_sigma > 0.0 {
                config.star_detection_sigma
            } else {
                4.0
            };
        let min_snr =
            if config.star_detection_min_snr.is_finite() && config.star_detection_min_snr > 0.0 {
                config.star_detection_min_snr
            } else {
                8.0
            };
        let framing = match config.framing.as_deref().unwrap_or("intersection") {
            "intersection" => LiveStackFraming::Intersection,
            "reference" => LiveStackFraming::Reference,
            value => return Err(format!("Unknown live stack framing: {value}")),
        };
        Ok(LiveStackConfig {
            framing,
            sigma_clip_threshold: config.sigma_clip_threshold,
            sigma_clip_enabled: config.sigma_clip_enabled,
            max_match_stars: config.max_match_stars as usize,
            match_radius_px: config.match_radius_px,
            match_flux_tolerance: config.match_flux_tolerance,
            min_matched_pairs: config.min_matched_pairs as usize,
            max_alignment_residual_px: max_residual,
            max_alignment_residual_hfr: if config.max_alignment_residual_hfr.is_finite()
                && config.max_alignment_residual_hfr > 0.0
            {
                config.max_alignment_residual_hfr
            } else {
                0.0
            },
            star_detection: StarDetectionConfig {
                detection_sigma,
                min_snr,
                ..StarDetectionConfig::default()
            },
            bayer_pattern: parse_bayer_pattern(&config.bayer_pattern)?,
            sensor_mode: config.sensor_mode,
            demosaic_algorithm: config.demosaic_quality,
        })
    };
    parsed().map_err(SkotiqError::image_error)
}

fn color_ingest(
    native: &LiveStackConfig,
    frame_cfa: Option<ColorFilterArray>,
    missing_pattern: &str,
) -> Result<Option<ColorIngest>, SkotiqError> {
    let pattern = native.bayer_pattern.or(frame_cfa);
    let ingest = |pattern| ColorIngest {
        pattern,
        algorithm: native.demosaic_algorithm,
    };
    match native.sensor_mode {
        SensorMode::Osc => pattern
            .map(ingest)
            .map(Some)
            .ok_or_else(|| SkotiqError::image_error(missing_pattern.to_string())),
        SensorMode::Auto => Ok(pattern.map(ingest)),
        SensorMode::Mono => Ok(None),
    }
}

fn ingest(
    image: Cow<'_, ImageData>,
    color: Option<ColorIngest>,
) -> Result<Cow<'_, ImageData>, SkotiqError> {
    match color {
        Some(c) => debayer_cfa_to_rgb(&image, c.pattern, c.algorithm)
            .map(Cow::Owned)
            .map_err(|e| SkotiqError::image_error(format!("Failed to debayer frame: {e}"))),
        None => Ok(image),
    }
}

/// Let Darkroom render a live stack from memory: its pixels and the identity
/// its render cache keys on.
pub(crate) fn register_darkroom_live_stack_resolver() {
    skotiq_processing::darkroom::register_live_stack_resolver(
        live_stack_identity,
        live_stack_op_image,
    );
}

fn install_slot(
    reference_wcs: skotiq_imaging::FitsHeader,
    resolved_filter: String,
    stacker: LiveStacker,
    temporal_flats: LiveTemporalFlats,
    color: Option<ColorIngest>,
    width: u32,
    height: u32,
    channels: u32,
    reference_image_path: Option<String>,
    source_label: String,
    exposure_secs: Option<f64>,
) -> ApiLiveStackingStats {
    let stats = stats_api_from_stacker(&stacker);
    let telemetry = stacker.last_frame_telemetry().cloned().unwrap_or_default();
    let seq_idx = stats.total_frames_attempted;

    let mut guard = acquire_registry();
    let revision = guard.bump_revision();
    let mut meta = SlotMeta {
        filter_key: resolved_filter.clone(),
        view: FrameView::new(stacker.framing_rect(), width, height),
        channels,
        color,
        reference_image_path,
        revision,
        stats: stats.clone(),
        last_event: None,
    };
    meta.record_frame_event(telemetry, seq_idx, source_label, true, None, exposure_secs);
    let slot = Arc::new(SlotHandle {
        reference_wcs,
        meta: RwLock::new(meta),
        stacker: Mutex::new(stacker),
        temporal_flats: Mutex::new(temporal_flats),
        preview_cache: Mutex::new(None),
    });
    guard.slots.insert(resolved_filter.clone(), slot);
    guard.active_key = Some(resolved_filter.clone());
    sync_atomic_counters(&guard);

    tracing::info!(
        "Live stacking started for '{}' ({})",
        resolved_filter,
        if color.is_some() { "color/OSC" } else { "mono" }
    );
    stats
}

/// Start live stacking for a specific optical filter slot (or auto-resolved
/// from the FITS `FILTER` header / `"Unfiltered"`).
pub fn api_stacking_start(
    filter_key: Option<String>,
    reference_image_path: String,
    config: ApiLiveStackingConfig,
    temporal_dark_reference: Option<String>,
) -> Result<ApiLiveStackingStats, SkotiqError> {
    tracing::info!(
        "Starting live stacking with reference: {} (filter={:?})",
        reference_image_path,
        filter_key
    );
    let read = read_image(std::path::Path::new(&reference_image_path))
        .map_err(|e| SkotiqError::image_error(format!("Failed to read reference image: {}", e)))?;
    let detector_width = read.image.width;
    let native = stacker_config(&config)?;
    let color = color_ingest(
        &native,
        read.cfa,
        "OSC declared but no Bayer pattern resolvable (set bayer_pattern in the \
         config or capture with a BAYERPAT FITS header)",
    )?;
    let flat = config.temporal_flat_reference.as_deref();
    let calibrated = already_flattened(&read.header);
    let mut provenance = FrameProvenance::from_header(&read.header);
    let resolved_filter =
        normalize_filter_key(filter_key.as_deref().or(provenance.filter.as_deref()));
    let raw = strip_temporal_pedestal(read.image, &mut provenance.pedestal, flat);
    let mut models = LiveTemporalFlats::default();
    let dark = raw_dark_path(&read.header, flat, temporal_dark_reference.as_deref());
    let raw = models.subtract_dark(raw, dark);
    let (corrected, learning) =
        models.frame(&raw, flat, native.bayer_pattern.or(read.cfa), calibrated);
    let reference = ingest(corrected, color)?;
    let width = reference.width;
    let height = reference.height;
    let channels = reference.channels;
    let mut stacker = LiveStacker::new_with_provenance(&reference, native, &provenance)
        .map_err(stack_not_started)?;
    if learning.is_some() {
        stacker.enable_temporal_sky_preview();
    }
    if filter_key.is_some() && resolved_filter != DEFAULT_FILTER_KEY {
        stacker.set_filter(Some(&resolved_filter));
    }
    let source_label = source_label_from_path(&reference_image_path);
    observe(
        learning,
        &raw,
        &FrameTelemetry::default(),
        reference.width,
        calibrated,
    );
    Ok(install_slot(
        reference_wcs(&read.header, detector_width != width),
        resolved_filter,
        stacker,
        models,
        color,
        width,
        height,
        channels,
        Some(reference_image_path),
        source_label,
        provenance.exposure_secs,
    ))
}

/// A reference the stacker could not start from, as the bridge raises it: a
/// refusal by kind for a reference with too few stars, which the host answers
/// with both counts, or an image error.
fn stack_not_started(error: StackerStartError) -> SkotiqError {
    let message = format!("Failed to initialize stacker: {error}");
    match error {
        StackerStartError::TooFewReferenceStars { .. } => {
            SkotiqError::refused(ErrorKind::LiveStackTooFewReferenceStars, message)
        }
        StackerStartError::Unusable(_) => SkotiqError::image_error(message),
    }
}

/// Start live stacking from a single-plane u16 reference frame in memory into
/// the slot `filter_key` names (`"Unfiltered"` when `None`).
pub fn api_stacking_start_from_data(
    filter_key: Option<String>,
    width: u32,
    height: u32,
    data: Vec<u16>,
    mut pedestal: f64,
    config: ApiLiveStackingConfig,
) -> Result<ApiLiveStackingStats, SkotiqError> {
    tracing::info!(
        "Starting live stacking from data: {}x{} ({} pixels, filter={:?})",
        width,
        height,
        data.len(),
        filter_key
    );
    let resolved_filter = normalize_filter_key(filter_key.as_deref());
    let native = stacker_config(&config)?;
    let color = color_ingest(
        &native,
        None,
        "OSC declared but no Bayer pattern resolvable (in-memory frames carry no \
         BAYERPAT header — set bayer_pattern in the config)",
    )?;
    let expected_pixels = (width as usize)
        .checked_mul(height as usize)
        .ok_or_else(|| {
            SkotiqError::image_error(format!("Image dimensions overflow: {}x{}", width, height))
        })?;
    if width == 0 || height == 0 || data.len() != expected_pixels {
        return Err(SkotiqError::image_error(format!(
            "Invalid image dimensions or pixel buffer length: {}x{} (got {} pixels)",
            width,
            height,
            data.len()
        )));
    }
    let flat = config.temporal_flat_reference.as_deref();
    let raw = strip_temporal_pedestal(
        ImageData::from_u16(width, height, 1, &data),
        &mut pedestal,
        flat,
    );
    let mut models = LiveTemporalFlats::default();
    let (corrected, learning) = models.frame(&raw, flat, native.bayer_pattern, false);
    let reference = ingest(corrected, color)?;
    let img_w = reference.width;
    let img_h = reference.height;
    let img_ch = reference.channels;
    let provenance = FrameProvenance {
        pedestal,
        filter: if resolved_filter != DEFAULT_FILTER_KEY {
            Some(resolved_filter.clone())
        } else {
            None
        },
        ..FrameProvenance::unknown()
    };
    let mut stacker = LiveStacker::new_with_provenance(&reference, native, &provenance)
        .map_err(stack_not_started)?;
    if learning.is_some() {
        stacker.enable_temporal_sky_preview();
    }
    observe(
        learning,
        &raw,
        &FrameTelemetry::default(),
        reference.width,
        false,
    );
    Ok(install_slot(
        skotiq_imaging::FitsHeader::new(),
        resolved_filter,
        stacker,
        models,
        color,
        img_w,
        img_h,
        img_ch,
        None,
        "in-memory".to_string(),
        None,
    ))
}

/// How a frame added to a slot is checked against the slot's filter.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Admission {
    /// A frame file: its header filter must name the slot's filter. A frame
    /// routed to a named slot may be headerless or name an alias of it, and
    /// is then filed under the slot's name.
    ByHeaderFilter,
    /// An in-memory frame carries no header and is not checked.
    Unchecked,
}

/// Add one frame to the slot `filter_key` names (the active one when `None`),
/// record its event, and return the stack as it now stands.
/// A frame the stacker left out, as the bridge raises it: a refusal a
/// caller answers by kind, or an image error for a frame that cannot join the
/// stack at all.
fn frame_refused(refusal: FrameRefusal) -> SkotiqError {
    match refusal.kind {
        FrameRefusalKind::Misaligned => {
            SkotiqError::refused(ErrorKind::LiveStackMisaligned, refusal.message)
        }
        FrameRefusalKind::OtherFilter => {
            SkotiqError::refused(ErrorKind::LiveStackOtherFilter, refusal.message)
        }
        FrameRefusalKind::Incompatible => SkotiqError::image_error(refusal.message),
    }
}

fn already_flattened(header: &skotiq_imaging::FitsHeader) -> bool {
    header
        .get_string("FLATFILE")
        .is_some_and(|path| !path.trim().is_empty())
        || skotiq_imaging::calibration::is_calibrated(header)
}

fn raw_dark_path<'a>(
    header: &skotiq_imaging::FitsHeader,
    flat: Option<&str>,
    dark: Option<&'a str>,
) -> Option<&'a str> {
    if flat.is_none()
        || already_flattened(header)
        || ["DARKFILE", "BIASFILE"]
            .iter()
            .any(|k| header.get_string(k).is_some_and(|p| !p.trim().is_empty()))
    {
        return None;
    }
    dark
}

fn strip_temporal_pedestal(raw: ImageData, pedestal: &mut f64, flat: Option<&str>) -> ImageData {
    if flat.is_none() {
        return raw;
    }
    if *pedestal != 0.0 {
        return skotiq_imaging::calibration::without_pedestal(raw, std::mem::take(pedestal));
    }
    // Keep bright samples that rise above 16-bit range after flat division.
    if raw.pixel_type == skotiq_imaging::PixelType::U16 {
        return ImageData::from_f32(raw.width, raw.height, raw.channels, &raw.samples_f32());
    }
    raw
}

fn add_to_slot(
    filter_key: Option<&str>,
    raw: ImageData,
    mut provenance: FrameProvenance,
    source_label: String,
    admission: Admission,
    flat: Option<&str>,
    dark: Option<&str>,
    cfa: Option<ColorFilterArray>,
    calibrated: bool,
) -> Result<ApiLiveStackingResult, SkotiqError> {
    let (target_key, slot) = {
        let guard = acquire_registry();
        guard.get_handle(filter_key).ok_or_else(|| {
            SkotiqError::image_error(
                "Live stacker not initialized. Call stacking_start first.".to_string(),
            )
        })?
    };

    // When the caller explicitly routed this frame to a named filter slot,
    // allow headerless frames and canonical aliases (e.g. "H-alpha" -> "Ha")
    // while still rejecting a frame whose header names a different filter.
    if admission == Admission::ByHeaderFilter
        && filter_key.is_some()
        && target_key != DEFAULT_FILTER_KEY
    {
        let header_compatible = match provenance.filter.as_deref() {
            None => true,
            Some(header_filter) => skotiq_device::same_filter(header_filter, &target_key),
        };
        if header_compatible {
            provenance.filter = Some(target_key.clone());
        }
    }

    let color = slot.read_meta().color;
    let raw = strip_temporal_pedestal(raw, &mut provenance.pedestal, flat);
    let mut models = slot
        .temporal_flats
        .lock()
        .unwrap_or_else(|e| e.into_inner());
    let raw = models.subtract_dark(raw, dark);
    let (corrected, learning) =
        models.frame(&raw, flat, cfa.or(color.map(|c| c.pattern)), calibrated);
    let frame = ingest(corrected, color)?;

    // Hold `slot.stacker` across the revision bump and `slot.meta` update so
    // Darkroom/preview readers holding `slot.stacker` always observe pixels
    // and revision atomically in lockstep.
    let outcome = {
        let mut stacker = slot.lock_stacker();
        let res = match admission {
            Admission::ByHeaderFilter => stacker.add_frame_with_provenance(&frame, &provenance),
            Admission::Unchecked => stacker.add_frame(&frame, provenance.pedestal),
        };
        let stats = stats_api_from_stacker(&stacker);
        let telemetry = stacker.last_frame_telemetry().cloned().unwrap_or_default();
        match res {
            Ok(stacked) => {
                observe(learning, &raw, &telemetry, frame.width, calibrated);
                let revision = {
                    let mut guard = acquire_registry();
                    let rev = guard.bump_revision();
                    guard.active_key = Some(target_key.clone());
                    rev
                };
                let view = FrameView::new(stacker.framing_rect(), stacked.width, stacked.height);
                let event = {
                    let mut meta = slot.write_meta();
                    meta.revision = revision;
                    meta.view = view;
                    meta.channels = stacked.channels;
                    meta.stats = stats.clone();
                    meta.record_frame_event(
                        telemetry,
                        stats.total_frames_attempted,
                        source_label,
                        true,
                        None,
                        provenance.exposure_secs,
                    )
                };
                *slot.lock_preview_cache() = None;
                let data = preview_pixels(&stacker, &stacked, view)?;
                Ok((view, stacked.channels, data, stats, revision, event))
            }
            Err(err) => {
                {
                    let mut meta = slot.write_meta();
                    meta.stats = stats.clone();
                    meta.record_frame_event(
                        telemetry,
                        stats.total_frames_attempted,
                        source_label,
                        false,
                        Some(err.message.clone()),
                        provenance.exposure_secs,
                    );
                }
                Err(frame_refused(err))
            }
        }
    };

    let (view, channels, data, stats, revision, event) = outcome?;
    {
        let guard = acquire_registry();
        sync_atomic_counters(&guard);
    }
    Ok(ApiLiveStackingResult {
        origin_x: view.x,
        origin_y: view.y,
        reference_width: view.reference_width,
        reference_height: view.reference_height,
        width: view.width,
        height: view.height,
        channels,
        data,
        binning: 1,
        stats,
        filter_key: target_key,
        revision,
        last_event: Some(event),
    })
}

/// Add a frame file to the slot `filter_key` names (the active one when
/// `None`) and return the updated stack. Debayering runs completely unlocked.
pub fn api_stacking_add_frame(
    filter_key: Option<String>,
    image_path: String,
    temporal_flat_reference: Option<String>,
    temporal_dark_reference: Option<String>,
) -> Result<ApiLiveStackingResult, SkotiqError> {
    tracing::info!(
        "Adding frame to stack: {} (filter={:?})",
        image_path,
        filter_key
    );
    let read = read_image(std::path::Path::new(&image_path)).map_err(|e| {
        SkotiqError::refused(
            ErrorKind::LiveStackUnreadable,
            format!("Failed to read frame image: {}", e),
        )
    })?;
    let provenance = FrameProvenance::from_header(&read.header);
    let source_label = source_label_from_path(&image_path);

    add_to_slot(
        filter_key.as_deref(),
        read.image,
        provenance,
        source_label,
        Admission::ByHeaderFilter,
        temporal_flat_reference.as_deref(),
        raw_dark_path(
            &read.header,
            temporal_flat_reference.as_deref(),
            temporal_dark_reference.as_deref(),
        ),
        read.cfa,
        already_flattened(&read.header),
    )
}

/// Add a single-plane u16 frame in memory to the slot `filter_key` names (the
/// active one when `None`).
pub fn api_stacking_add_frame_from_data(
    filter_key: Option<String>,
    width: u32,
    height: u32,
    data: Vec<u16>,
    pedestal: f64,
    temporal_flat_reference: Option<String>,
) -> Result<ApiLiveStackingResult, SkotiqError> {
    tracing::debug!(
        "Adding frame from data to stack: {}x{} (filter={:?})",
        width,
        height,
        filter_key
    );
    let expected = (width as usize)
        .checked_mul(height as usize)
        .ok_or_else(|| {
            SkotiqError::image_error(format!(
                "Invalid frame dimensions (overflow): {}x{}",
                width, height
            ))
        })?;
    if width == 0 || height == 0 || data.len() != expected {
        return Err(SkotiqError::image_error(format!(
            "Invalid frame dimensions or buffer length: {}x{} (expected {} samples, got {})",
            width,
            height,
            expected,
            data.len()
        )));
    }
    add_to_slot(
        filter_key.as_deref(),
        ImageData::from_u16(width, height, 1, &data),
        FrameProvenance {
            pedestal,
            ..FrameProvenance::unknown()
        },
        "in-memory".to_string(),
        Admission::Unchecked,
        temporal_flat_reference.as_deref(),
        None,
        None,
        false,
    )
}

fn preview_pixels(
    stacker: &LiveStacker,
    image: &ImageData,
    view: FrameView,
) -> Result<Vec<u16>, SkotiqError> {
    let mut pixels = image.as_u16().ok_or_else(|| {
        SkotiqError::image_error("Failed to convert stacked result to u16".to_string())
    })?;
    stacker.apply_temporal_sky_preview(&mut pixels);
    Ok(view.crop(pixels, image.channels))
}

/// The current stack of the slot `filter_key` names (the active one when
/// `None`), without adding a frame. With `max_dimension` the pixels are
/// area-binned by a whole factor until neither side exceeds it, which keeps
/// a remote preview a few megabytes instead of the full stack.
pub fn api_stacking_get_result(
    filter_key: Option<String>,
    max_dimension: Option<u32>,
) -> Result<ApiLiveStackingResult, SkotiqError> {
    let (_, slot) = {
        let guard = acquire_registry();
        guard
            .get_handle(filter_key.as_deref())
            .ok_or_else(not_started)?
    };
    let (view, channels, data, stats, resolved_key, revision, last_event) = {
        let stacker = slot.lock_stacker();
        let stacked = stacker.get_current_stack();
        let meta = slot.read_meta();
        (
            meta.view,
            stacked.channels,
            preview_pixels(&stacker, &stacked, meta.view)?,
            meta.stats.clone(),
            meta.filter_key.clone(),
            meta.revision,
            meta.last_event.clone(),
        )
    };
    let binning = max_dimension.map_or(1, |limit| {
        view.width.max(view.height).div_ceil(limit.max(1)).max(1)
    });
    let (data, width, height) =
        skotiq_imaging::stacking::bin_u16(data, view.width, view.height, channels, binning);
    Ok(ApiLiveStackingResult {
        origin_x: view.x,
        origin_y: view.y,
        reference_width: view.reference_width,
        reference_height: view.reference_height,
        width,
        height,
        channels,
        data,
        binning,
        stats,
        filter_key: resolved_key,
        revision,
        last_event,
    })
}

/// Render a progressive, noise-adaptive RGBA8 preview from un-quantized `f32`
/// running means ([`skotiq_imaging::live_stack_stretch`]).
pub(crate) fn stretch_live_stack_f32_preview(
    width: u32,
    height: u32,
    channels: u32,
    data: &[f32],
    stacked_frame_count: u32,
    max_dimension: u32,
) -> Result<ApiStretchedPreview, String> {
    let preview = skotiq_imaging::live_stack_stretch::render_preview(
        width,
        height,
        channels,
        data,
        stacked_frame_count,
        max_dimension,
    )?;
    Ok(ApiStretchedPreview {
        origin_x: 0,
        origin_y: 0,
        reference_width: width,
        reference_height: height,
        width: preview.width,
        height: preview.height,
        channels: preview.channels,
        rgba: preview.rgba,
    })
}

/// Off-UI-thread auto-stretch with optional parallel area downscaling (runs on
/// FRB worker thread pool, never blocking the Flutter UI isolate).
pub fn api_auto_stretch_preview_async(
    width: u32,
    height: u32,
    channels: u32,
    data: Vec<u16>,
    max_dimension: u32,
) -> Result<ApiStretchedPreview, SkotiqError> {
    let ch = if channels == 3 { 3u32 } else { 1u32 };
    let expected = (width as usize)
        .checked_mul(height as usize)
        .and_then(|p| p.checked_mul(ch as usize))
        .ok_or_else(|| {
            SkotiqError::image_error(format!(
                "Invalid image dimensions (overflow): {}x{}x{}",
                width, height, ch
            ))
        })?;
    if width == 0 || height == 0 || data.len() < expected {
        return Err(SkotiqError::image_error(format!(
            "Invalid image dimensions or buffer length: {}x{}x{} (got {} samples)",
            width,
            height,
            ch,
            data.len()
        )));
    }
    let as_f32: Vec<f32> = data[..expected].par_iter().map(|&v| v as f32).collect();
    stretch_live_stack_f32_preview(width, height, ch, &as_f32, 1, max_dimension)
        .map_err(SkotiqError::image_error)
}

/// Render a stretched, downscaled RGBA8 preview directly from an active native
/// live stack slot's un-quantized F32 running means on a background worker
/// thread (cached per `(revision, max_dimension)`).
pub fn api_stacking_render_preview_rgba(
    filter_key: Option<String>,
    max_dimension: u32,
) -> Result<ApiStretchedPreview, SkotiqError> {
    let (_, slot) = {
        let guard = acquire_registry();
        guard
            .get_handle(filter_key.as_deref())
            .ok_or_else(not_started)?
    };

    let cached_revision = slot.read_meta().revision;
    {
        let cache = slot.lock_preview_cache();
        if let Some(cached) = cache.as_ref() {
            if cached.revision == cached_revision && cached.max_dimension == max_dimension {
                return Ok(ApiStretchedPreview {
                    origin_x: cached.view.x,
                    origin_y: cached.view.y,
                    reference_width: cached.view.reference_width,
                    reference_height: cached.view.reference_height,
                    width: cached.width,
                    height: cached.height,
                    channels: cached.channels,
                    rgba: cached.rgba.clone(),
                });
            }
        }
    }

    let (data_f32, view, channels, revision, stacked_frames) = {
        let stacker = slot.lock_stacker();
        let (data_f32, _, _, channels) = stacker.get_current_preview_f32();
        let meta = slot.read_meta();
        (
            meta.view.crop(data_f32, channels),
            meta.view,
            channels,
            meta.revision,
            meta.stats.stacked_frame_count,
        )
    };
    if view.width == 0 || view.height == 0 {
        return Err(no_common_field());
    }
    let mut rendered = stretch_live_stack_f32_preview(
        view.width,
        view.height,
        channels,
        &data_f32,
        stacked_frames,
        max_dimension,
    )
    .map_err(SkotiqError::image_error)?;

    rendered.origin_x = view.x;
    rendered.origin_y = view.y;
    rendered.reference_width = view.reference_width;
    rendered.reference_height = view.reference_height;
    if slot.read_meta().revision == revision {
        *slot.lock_preview_cache() = Some(CachedRgbaPreview {
            revision,
            view,
            max_dimension,
            width: rendered.width,
            height: rendered.height,
            channels: rendered.channels,
            rgba: rendered.rgba.clone(),
        });
    }

    Ok(rendered)
}

/// Align and stretch a preview from monochrome live filter slots.
/// Slots may be assigned to multiple channels. The output is RGBA8.
pub fn api_stacking_render_color_preview(
    red: String,
    green: String,
    blue: String,
    luminance: Option<String>,
    max_dimension: u32,
) -> Result<ApiStretchedPreview, SkotiqError> {
    color_preview::render(&red, &green, &blue, luminance.as_deref(), max_dimension)
}

/// Wait-free metadata lookup of `(canonical_filter_key, revision_identity)` for
/// Darkroom pyramid cache hits.
pub(crate) fn live_stack_identity(filter_key: &str) -> Result<(String, String), String> {
    let resolved = if filter_key.trim().is_empty() || filter_key == "active" {
        None
    } else {
        Some(filter_key)
    };
    let (_, slot) = {
        let guard = acquire_registry();
        guard
            .get_handle(resolved)
            .ok_or_else(|| format!("No active live stack for filter '{filter_key}'"))?
    };
    let meta = slot.read_meta();
    let canonical_key = meta.filter_key.clone();
    let identity = format!("livestack:{}|rev:{}", meta.filter_key, meta.revision);
    Ok((canonical_key, identity))
}

/// Build an in-memory Darkroom [`OpImage`] + cache identity directly from an
/// active live stack's F32 running means.
pub(crate) fn live_stack_op_image(filter_key: &str) -> Result<(OpImage, String), String> {
    let resolved = if filter_key.trim().is_empty() || filter_key == "active" {
        None
    } else {
        Some(filter_key)
    };
    let (_, slot) = {
        let guard = acquire_registry();
        guard
            .get_handle(resolved)
            .ok_or_else(|| format!("No active live stack for filter '{filter_key}'"))?
    };
    let (data, width, height, channels, header, identity) = {
        let stacker = slot.lock_stacker();
        let (data, _, _, channels) = stacker.get_current_stack_f32();
        let meta = slot.read_meta();
        let view = meta.view;
        if view.width == 0 || view.height == 0 {
            return Err("The accepted frames have no common field. Select reference framing to see the stack.".to_owned());
        }
        let (data, width, height) = (view.crop(data, channels), view.width, view.height);
        let mut header = stacker.provenance().to_fits_header();
        skotiq_imaging::fits::copy_header_cards(
            &mut header,
            &view.shifted_wcs(&slot.reference_wcs),
            skotiq_imaging::fits::is_astrometry_keyword,
        );
        let identity = format!("livestack:{}|rev:{}", meta.filter_key, meta.revision);
        (data, width, height, channels, header, identity)
    };
    let image = OpImage::new(width, height, channels, data, header)
        .map_err(|e| format!("Live stack is not renderable in Darkroom: {e}"))?;
    Ok((image, identity))
}

/// Save the accumulated stack of the slot `filter_key` names (the active one
/// when `None`) as a FITS master, off the async runtime and outside all
/// stacker locks during disk I/O.
pub async fn api_stacking_save_master_fits(
    filter_key: Option<String>,
    file_path: String,
) -> Result<ApiLiveStackingMaster, SkotiqError> {
    tokio::task::spawn_blocking(move || save_master_fits_for_filter(filter_key, file_path))
        .await
        .map_err(|e| SkotiqError::operation_failed(format!("Task join error: {}", e)))?
}

fn no_common_field() -> SkotiqError {
    SkotiqError::image_error(
        "The accepted frames have no common field. Select reference framing to see the stack."
            .to_string(),
    )
}

fn save_master_fits_for_filter(
    filter_key: Option<String>,
    file_path: String,
) -> Result<ApiLiveStackingMaster, SkotiqError> {
    let (resolved_key, slot) = {
        let guard = acquire_registry();
        guard
            .get_handle(filter_key.as_deref())
            .ok_or_else(not_started)?
    };
    let (image, provenance, pedestal, wcs) = {
        let stacker = slot.lock_stacker();
        let provenance = stacker.provenance().clone();
        if provenance.stacked_frames() == 0 {
            return Err(SkotiqError::image_error(
                "There is no stacked master to save yet".to_string(),
            ));
        }
        let view = slot.read_meta().view;
        if view.width == 0 || view.height == 0 {
            return Err(no_common_field());
        }
        let mut image = stacker.get_current_stack();
        if view.width != image.width || view.height != image.height {
            let px = view.crop(image.as_u16().unwrap(), image.channels);
            image = ImageData::from_u16(view.width, view.height, image.channels, &px);
        }
        let pedestal = stacker.output_pedestal();
        (
            image,
            provenance,
            pedestal,
            view.shifted_wcs(&slot.reference_wcs),
        )
    };
    write_stack_master_with_wcs(
        std::path::Path::new(&file_path),
        &image,
        &provenance,
        pedestal,
        &wcs,
    )
    .map_err(|e| SkotiqError::image_error(format!("Failed to write stacked master: {:?}", e)))?;
    tracing::info!(
        "Stacked master saved: {} (filter={}, {} frames, {:.1} s integration)",
        file_path,
        resolved_key,
        provenance.stacked_frames(),
        provenance.total_integration_secs()
    );
    let date_obs = provenance
        .to_fits_header()
        .get_string("DATE-OBS")
        .ok_or_else(|| {
            SkotiqError::image_error("internal: stacked master header lacks DATE-OBS".to_string())
        })?
        .to_string();
    Ok(ApiLiveStackingMaster {
        file_path,
        stacked_frame_count: provenance.stacked_frames(),
        total_integration_secs: provenance.total_integration_secs(),
        date_obs,
    })
}

/// The tally of the slot `filter_key` names (the active one when `None`).
pub fn api_stacking_get_stats(
    filter_key: Option<String>,
) -> Result<ApiLiveStackingStats, SkotiqError> {
    let (_, slot) = {
        let guard = acquire_registry();
        guard
            .get_handle(filter_key.as_deref())
            .ok_or_else(not_started)?
    };
    let stats = slot.read_meta().stats.clone();
    Ok(stats)
}

/// List all active per-filter live stacks in O(1) without touching pixel data.
pub fn api_stacking_list_filters() -> Vec<ApiLiveStackFilterSummary> {
    let handles: Vec<Arc<SlotHandle>> = {
        let guard = acquire_registry();
        guard.slots.values().map(Arc::clone).collect()
    };
    handles
        .into_iter()
        .map(|slot| {
            let meta = slot.read_meta();
            ApiLiveStackFilterSummary {
                filter_key: meta.filter_key.clone(),
                origin_x: meta.view.x,
                origin_y: meta.view.y,
                reference_width: meta.view.reference_width,
                reference_height: meta.view.reference_height,
                width: meta.view.width,
                height: meta.view.height,
                channels: meta.channels,
                reference_image_path: meta.reference_image_path.clone(),
                revision: meta.revision,
                stats: meta.stats.clone(),
            }
        })
        .collect()
}

/// Update runtime-mutable stacking parameters on one filter slot or all active
/// slots without dropping accumulated pixels.
pub fn api_stacking_update_config(
    filter_key: Option<String>,
    config: ApiLiveStackingConfig,
) -> Result<(), SkotiqError> {
    let native_config = stacker_config(&config)?;
    if let Some(ref key) = filter_key {
        let trimmed = key.trim();
        if !trimmed.is_empty() {
            let slot = {
                let guard = acquire_registry();
                guard
                    .resolve_existing_key(trimmed)
                    .and_then(|resolved| guard.slots.get(&resolved).map(Arc::clone))
                    .ok_or_else(|| {
                        SkotiqError::image_error(format!(
                            "Live stacker not initialized for filter '{trimmed}'"
                        ))
                    })?
            };
            update_slot_config(&slot, native_config);
            return Ok(());
        }
    }
    let handles: Vec<Arc<SlotHandle>> = {
        let guard = acquire_registry();
        guard.slots.values().map(Arc::clone).collect()
    };
    for slot in handles {
        update_slot_config(&slot, native_config.clone());
    }
    Ok(())
}

fn update_slot_config(slot: &SlotHandle, config: LiveStackConfig) {
    let mut stacker = slot.lock_stacker();
    let changed = stacker.framing() != config.framing;
    stacker.update_config(config);
    if changed {
        let rect = stacker.framing_rect();
        let revision = acquire_registry().bump_revision();
        let mut meta = slot.write_meta();
        meta.view = FrameView::new(rect, meta.view.reference_width, meta.view.reference_height);
        meta.revision = revision;
        drop(meta);
        *slot.lock_preview_cache() = None;
    }
}

/// Reset the slot `filter_key` names (the active one when `None`), clearing
/// accumulated data while keeping its reference stars.
pub fn api_stacking_reset(filter_key: Option<String>) -> Result<(), SkotiqError> {
    let (resolved_key, slot) = {
        let guard = acquire_registry();
        guard
            .get_handle(filter_key.as_deref())
            .ok_or_else(not_started)?
    };
    {
        let mut models = slot
            .temporal_flats
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        *models = LiveTemporalFlats::default();
        let mut stacker = slot.lock_stacker();
        stacker.reset();
        let stats = stats_api_from_stacker(&stacker);
        let revision = {
            let mut guard = acquire_registry();
            guard.bump_revision()
        };
        {
            let mut meta = slot.write_meta();
            meta.revision = revision;
            meta.stats = stats;
            meta.view = FrameView::new(
                stacker.framing_rect(),
                meta.view.reference_width,
                meta.view.reference_height,
            );
            meta.last_event = None;
        }
        *slot.lock_preview_cache() = None;
    }
    {
        let guard = acquire_registry();
        sync_atomic_counters(&guard);
    }
    tracing::info!("Live stacker reset for '{}'", resolved_key);
    Ok(())
}

/// Stop and release the filter slot `filter_key` names, or every slot when
/// it is `None`.
pub fn api_stacking_stop(filter_key: Option<String>) -> Result<(), SkotiqError> {
    let mut guard = acquire_registry();
    let Some(filter_key) = filter_key else {
        if guard.slots.is_empty() {
            return Err(not_started());
        }
        guard.slots.clear();
        guard.active_key = None;
        sync_atomic_counters(&guard);
        tracing::info!("Live stacker stopped and resources released");
        return Ok(());
    };
    let trimmed = filter_key.trim();
    let resolved = guard.resolve_existing_key(trimmed).ok_or_else(|| {
        SkotiqError::image_error(format!(
            "Live stacker not initialized for filter '{trimmed}'"
        ))
    })?;
    guard.slots.remove(&resolved);
    if guard.active_key.as_deref() == Some(resolved.as_str()) {
        guard.active_key = guard.slots.keys().next().cloned();
    }
    sync_atomic_counters(&guard);
    tracing::info!("Live stacker stopped for '{}'", resolved);
    Ok(())
}

/// Check if live stacking is currently active (wait-free atomic read).
#[flutter_rust_bridge::frb(sync)]
pub fn api_stacking_is_active() -> bool {
    ACTIVE_SLOT_COUNT.load(Ordering::Acquire) > 0
}

/// Frames in the active stack; 0 when no stack is running (wait-free atomic read).
#[flutter_rust_bridge::frb(sync)]
pub fn api_stacking_frame_count() -> u32 {
    ACTIVE_FRAME_COUNT.load(Ordering::Acquire)
}

#[cfg(test)]
mod tests;
