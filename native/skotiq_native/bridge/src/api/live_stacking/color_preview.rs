use super::{acquire_registry, ApiStretchedPreview, SkotiqError};
use skotiq_imaging::live_stack_color::{compose_live_rgb, LiveColorPlane};
use std::sync::{Arc, Mutex};

struct CachedColor {
    /// Revisions are unique across slots, including replacements after stop/start.
    revisions: Vec<u64>,
    max_dimension: u32,
    image: ApiStretchedPreview,
}

// Serialize only color render jobs. The registry and the individual live
// stackers remain available during cross-filter alignment and stretching.
static LAST_COLOR: Mutex<Option<CachedColor>> = Mutex::new(None);

pub(super) fn render(
    red: &str,
    green: &str,
    blue: &str,
    luminance: Option<&str>,
    max_dimension: u32,
) -> Result<ApiStretchedPreview, SkotiqError> {
    if !(1..=2048).contains(&max_dimension) {
        return Err(SkotiqError::image_error(
            "Color preview max_dimension must be between 1 and 2048".to_owned(),
        ));
    }
    let mut cache = LAST_COLOR.lock().unwrap_or_else(|p| p.into_inner());
    let mut slots = Vec::with_capacity(4);
    let mut assignments = Vec::with_capacity(4);
    {
        let guard = acquire_registry();
        for key in [Some(red), Some(green), Some(blue), luminance]
            .into_iter()
            .flatten()
        {
            let slot = guard
                .resolve_existing_key(key)
                .and_then(|k| guard.slots.get(&k).cloned())
                .ok_or_else(|| {
                    SkotiqError::image_error(format!(
                        "No live stack for color preview filter '{key}'"
                    ))
                })?;
            let index = slots
                .iter()
                .position(|s| Arc::ptr_eq(s, &slot))
                .unwrap_or_else(|| {
                    slots.push(slot);
                    slots.len() - 1
                });
            assignments.push(index);
        }
    }
    if let Some(previous) = cache.as_ref() {
        let revisions: Vec<_> = slots.iter().map(|s| s.read_meta().revision).collect();
        if previous.max_dimension == max_dimension
            && assignments
                .iter()
                .map(|&i| revisions[i])
                .eq(previous.revisions.iter().copied())
        {
            return Ok(previous.image.clone());
        }
    }

    // A dither can move one filter across a binning threshold mid-run.
    // All bands must still represent the same number of detector pixels.
    let snapshot_limit = max_dimension.max(1024);
    let shared_bin = slots
        .iter()
        .map(|s| {
            let view = s.read_meta().view;
            LiveColorPlane::sampling_bin(view.width, view.height, snapshot_limit)
        })
        .max()
        .unwrap_or(1);
    let mut planes = Vec::with_capacity(slots.len());
    let mut revisions = Vec::with_capacity(slots.len());
    let mut frame_count = u32::MAX;
    for slot in slots {
        let stacker = slot.lock_stacker();
        {
            let meta = slot.read_meta();
            if meta.channels != 1 {
                return Err(SkotiqError::image_error(format!(
                    "Color preview requires a monochrome stack for filter '{}'",
                    meta.filter_key
                )));
            }
            frame_count = frame_count.min(meta.stats.stacked_frame_count);
            revisions.push(meta.revision);
        }
        planes.push(
            LiveColorPlane::from_stacker_binned(&stacker, shared_bin)
                .map_err(SkotiqError::image_error)?,
        );
    }
    let color = compose_live_rgb(
        &planes[assignments[0]],
        &planes[assignments[1]],
        &planes[assignments[2]],
        assignments.get(3).map(|&i| &planes[i]),
    )
    .map_err(SkotiqError::image_error)?;
    let rendered = color
        .render_natural_at(frame_count, max_dimension)
        .map_err(SkotiqError::image_error)?;
    let image = ApiStretchedPreview {
        origin_x: color.origin_x,
        origin_y: color.origin_y,
        reference_width: color.reference_width,
        reference_height: color.reference_height,
        width: rendered.width,
        height: rendered.height,
        channels: rendered.channels,
        rgba: rendered.rgba,
    };
    *cache = Some(CachedColor {
        revisions: assignments.iter().map(|&i| revisions[i]).collect(),
        max_dimension,
        image: image.clone(),
    });
    Ok(image)
}
