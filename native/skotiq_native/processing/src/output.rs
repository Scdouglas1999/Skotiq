//! Writing a pipeline's output files: the folder they go in, putting a file
//! in place whole, and the stretched preview beside a master.

use skotiq_imaging::atomic_file::{replace_file, Replace, ReplaceError};
use skotiq_imaging::{
    apply_stretch, apply_stretch_rgb_per_channel, auto_stretch_rgb_with_mode, auto_stretch_stf,
    write_raster, ImageData, PixelType, RasterFormat, RgbStretchMode, SampleRange,
};
use std::path::Path;

/// Write a stretched 8-bit preview PNG of a (U16 or F32) master.
///
/// F32 masters are first rescaled into U16 (preserving relative tone) so the
/// existing STF auto-stretch + `apply_stretch` path applies; the result is an
/// 8-bit (mono) or interleaved-RGB PNG.
pub(crate) fn write_preview_png(master: &ImageData, path: &Path) -> Result<(), String> {
    write_preview_png_with_mode(master, path, RgbStretchMode::Linked)
}

/// [`write_preview_png`] with the color STF chosen: `Unlinked` stretches each
/// channel from its own median and MAD, PixInsight's default auto-stretch,
/// so a color cast in the linear data does not leave two channels black.
pub(crate) fn write_preview_png_with_mode(
    master: &ImageData,
    path: &Path,
    mode: RgbStretchMode,
) -> Result<(), String> {
    ensure_parent_dir(path)?;
    let u16_master = to_u16_for_preview(master);

    let width = u16_master.width;
    let height = u16_master.height;
    let channels = u16_master.channels;

    let eight = if channels == 1 {
        let params = auto_stretch_stf(&u16_master);
        apply_stretch(&u16_master, &params)
    } else if channels == 3 {
        let rgb = u16_master
            .as_u16()
            .ok_or_else(|| "RGB preview requires u16 master".to_string())?;
        let (r, g, b) = auto_stretch_rgb_with_mode(&rgb, width, height, mode);
        apply_stretch_rgb_per_channel(&rgb, width, height, &r, &g, &b)
    } else {
        return Err(format!("unsupported channel count {channels} for preview"));
    };
    let preview = ImageData {
        width,
        height,
        channels,
        pixel_type: PixelType::U8,
        data: eight,
        range: SampleRange::of(PixelType::U8),
    };
    write_raster(path, &preview, RasterFormat::Png)
        .map_err(|e| format!("failed to write preview PNG: {e}"))
}

/// Convert any master into a U16 image for the auto-stretch preview path.
/// U16 is passed through; any other type is rescaled from its finite
/// min..max into 0..65535.
pub(crate) fn to_u16_for_preview(master: &ImageData) -> ImageData {
    if master.pixel_type == PixelType::U16 {
        return master.clone();
    }
    let data = master.stored_f64();
    if data.is_empty() {
        return ImageData::from_u16(master.width, master.height, master.channels, &[]);
    }
    let mut lo = f64::INFINITY;
    let mut hi = f64::NEG_INFINITY;
    for &v in &data {
        if v.is_finite() {
            lo = lo.min(v);
            hi = hi.max(v);
        }
    }
    let u16data: Vec<u16> = if !lo.is_finite() || !hi.is_finite() || hi <= lo {
        vec![0u16; data.len()]
    } else {
        let range = hi - lo;
        data.iter()
            .map(|&v| {
                let n = ((v - lo) / range).clamp(0.0, 1.0);
                (n * 65535.0).round() as u16
            })
            .collect()
    };
    ImageData::from_u16(master.width, master.height, master.channels, &u16data)
}

/// Creates the folder an output file goes in.
pub(crate) fn ensure_parent_dir(path: &Path) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        if !parent.as_os_str().is_empty() {
            std::fs::create_dir_all(parent)
                .map_err(|e| format!("failed to create directory {}: {e}", parent.display()))?;
        }
    }
    Ok(())
}

/// Why [`replace_unsynced`] failed.
pub(crate) enum ReplaceFailed<E> {
    /// The writer failed on the staged file.
    Write(E),
    /// The staged file was written but could not be renamed into place.
    Place(std::io::Error),
}

/// Put `path` in place through `staged` in one rename, without flushing it
/// first, removing `staged` on any failure. A staged file that cannot be
/// removed is logged, naming `what` was written.
pub(crate) fn replace_unsynced<E>(
    path: &Path,
    staged: &Path,
    what: &str,
    write: impl FnOnce(&Path) -> Result<(), E>,
) -> Result<(), ReplaceFailed<E>> {
    let how = Replace {
        sync: false,
        ..Replace::DURABLE
    };
    replace_file(path, staged, how, write).map_err(|e| {
        let (failure, step, cleanup) = match e {
            ReplaceError::Write { error, cleanup } => {
                (ReplaceFailed::Write(error), "write", cleanup)
            }
            ReplaceError::Place { error, cleanup } => {
                (ReplaceFailed::Place(error), "rename", cleanup)
            }
        };
        if let Some(cleanup_error) = cleanup {
            tracing::warn!(
                "could not remove '{}' after a failed {what} {step}: {cleanup_error}",
                staged.display()
            );
        }
        failure
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_float64_master_previews_like_its_float32_twin() {
        let values = [0.0f32, 0.25, 0.5, 1.0];
        let wide: Vec<u8> = values
            .iter()
            .flat_map(|v| f64::from(*v).to_le_bytes())
            .collect();
        let f64_master = ImageData {
            width: 2,
            height: 2,
            channels: 1,
            pixel_type: PixelType::F64,
            data: wide,
            range: SampleRange::of(PixelType::F64),
        };
        let f32_master = ImageData::from_f32(2, 2, 1, &values);
        let preview = to_u16_for_preview(&f64_master);
        assert_eq!(preview.as_u16(), to_u16_for_preview(&f32_master).as_u16());
        assert_eq!(preview.as_u16().map(|d| d.len()), Some(4));
    }
}
