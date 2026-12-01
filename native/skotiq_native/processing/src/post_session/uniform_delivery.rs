//! Export masters on one grid, cropped to full exposure support in every lane.
use crate::output::{write_preview_png, write_preview_png_with_mode};
use crate::post_session::helpers::image_to_f64;
use rayon::prelude::*;
use serde::Deserialize;
use skotiq_imaging::copy_optics_cards;
use skotiq_imaging::robust_stats::{median_upper_in_place_f32, MAD_TO_SIGMA};
use skotiq_imaging::{
    read_frame, read_frame_header, write_fits, FitsHeader, ImageData, RgbStretchMode,
    ADU_FULL_SCALE,
};
use std::path::Path;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Input {
    path: String,
    coverage_path: String,
    filter: String,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Args {
    masters: Vec<Input>,
    output_dir: String,
    #[serde(default = "minimum_area")]
    min_retained_area: f64,
    /// `adu` (default): every filter's samples are its ADU / 65535, so ratios
    /// and the zero point survive. `perFilter`: each filter spans 0..1 between
    /// its own minimum and maximum.
    #[serde(default)]
    scale: Option<String>,
    /// Write the RGB and LRGB composites when R, G and B (and L) are present.
    #[serde(default = "yes")]
    composites: bool,
}
fn minimum_area() -> f64 {
    0.8
}
fn yes() -> bool {
    true
}

/// Largest all-true rectangle in O(width * height) time and O(width) memory.
fn rectangle(mask: &[bool], width: usize, height: usize) -> Option<[usize; 4]> {
    let mut heights = vec![0; width];
    let mut best = (0, None);
    for y in 0..height {
        let mut stack: Vec<(usize, usize)> = Vec::new();
        for x in 0..=width {
            let h = if x == width {
                0
            } else {
                heights[x] = if mask[y * width + x] {
                    heights[x] + 1
                } else {
                    0
                };
                heights[x]
            };
            let mut start = x;
            while stack.last().is_some_and(|&(_, previous)| previous > h) {
                let (left, previous) = stack.pop().unwrap();
                let area = previous * (x - left);
                if area > best.0 {
                    best = (area, Some([left, y + 1 - previous, x, y + 1]));
                }
                start = left;
            }
            if stack.last().is_none_or(|&(_, previous)| previous < h) {
                stack.push((start, h));
            }
        }
    }
    best.1
}

/// One delivered linear master on the common crop.
#[derive(Debug, Clone, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct UniformMaster {
    pub(super) channels: u32,
    pub(super) filter: String,
    pub(super) path: std::path::PathBuf,
    pub(super) preview_path: std::path::PathBuf,
}

/// The RGB composite of the R, G and B masters, and the LRGB one when an L
/// master was delivered too.
#[derive(Debug, Clone, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct UniformComposites {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) lrgb_path: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) lrgb_preview_path: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) lrgb_xisf_path: Option<String>,
    /// The filters of the L, R, G and B masters the LRGB composite combines,
    /// as the request named them.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) lrgb_filters: Option<Vec<String>>,
    /// The filters of the R, G and B masters the RGB composite combines, as
    /// the request named them.
    pub(super) rgb_filters: Vec<String>,
    pub(super) rgb_path: String,
    pub(super) rgb_preview_path: String,
    pub(super) rgb_xisf_path: String,
}

/// Response for `api_deliver_uniform_masters`. Fields are in name order, the order
/// the reply had when it was built as a JSON value.
#[derive(Debug, Clone, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct UniformDelivery {
    pub(super) composites: Option<UniformComposites>,
    pub(super) crop: [usize; 4],
    pub(super) height: usize,
    pub(super) masters: Vec<UniformMaster>,
    pub(super) retained_area: f64,
    pub(super) scale: &'static str,
    pub(super) width: usize,
}

pub(super) fn deliver(json: &str) -> Result<UniformDelivery, String> {
    let args: Args = serde_json::from_str(json).map_err(|e| e.to_string())?;
    if args.masters.is_empty() || !(0.0..=1.0).contains(&args.min_retained_area) {
        return Err("delivery needs masters and a retained-area fraction between 0 and 1".into());
    }
    let per_filter = match args.scale.as_deref().map(str::trim).unwrap_or("") {
        "" | "adu" => false,
        "perFilter" => true,
        other => {
            return Err(format!(
                "unknown scale '{other}'; expected adu or perFilter"
            ))
        }
    };
    let mut loaded = Vec::new();
    let mut mask = Vec::new();
    let mut geometry = (0, 0, 0);
    let mut grid = String::new();
    let mut filters = std::collections::HashSet::new();
    for input in &args.masters {
        if input.filter.is_empty()
            || !input
                .filter
                .chars()
                .all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-')
            || !filters.insert(&input.filter)
        {
            return Err("each delivery filter must have a unique filename-safe label".into());
        }
        let header = read_frame_header(Path::new(&input.path)).map_err(|e| e.to_string())?;
        let (coverage, coverage_header) =
            read_frame(Path::new(&input.coverage_path)).map_err(|e| e.to_string())?;
        let stated = header
            .image_size()
            .map(|(width, height)| (width, height, header.planes()));
        let size = (coverage.width, coverage.height, coverage.channels);
        let reference = header.get_string("GRIDREF").unwrap_or_default().to_string();
        let count = header.get_int("NFRAMES").unwrap_or(0);
        if count <= 0
            || reference.is_empty()
            || coverage_header.get_int("NFRAMES") != Some(count)
            || coverage_header.get_string("GRIDREF").unwrap_or_default() != reference
            || stated != Some(size)
        {
            return Err(format!(
                "{} has missing or mismatched geometric coverage",
                input.filter
            ));
        }
        if loaded.is_empty() {
            geometry = size;
            grid = reference.clone();
            mask = vec![true; (size.0 * size.1) as usize];
        } else if size != geometry || reference != grid {
            return Err(
                "masters must be built on the same reference grid before common cropping".into(),
            );
        }
        let counts = coverage.stored_f64();
        for (i, values) in counts.chunks(size.2 as usize).enumerate() {
            mask[i] &= values.iter().all(|&v| v == count as f64);
        }
        loaded.push(header);
    }
    let (width, height, channels) = geometry;
    let crop = rectangle(&mask, width as usize, height as usize)
        .ok_or("No rectangle is covered by every exposure. Exclude shifted frames and rebuild.")?;
    let [x0, y0, x1, y1] = crop;
    let (cw, ch) = (x1 - x0, y1 - y0);
    let fraction = (cw * ch) as f64 / (width as f64 * height as f64);
    if fraction < args.min_retained_area {
        return Err(format!("Only {:.1}% of the field has full shared coverage. Exclude shifted frames or tighten minimum overlap and rebuild.", fraction * 100.0));
    }
    let out = Path::new(&args.output_dir);
    std::fs::create_dir_all(out).map_err(|e| e.to_string())?;
    for input in &args.masters {
        for ext in ["fits", "png"] {
            let path = out.join(format!("{}_master_linear.{ext}", input.filter));
            if path.exists() {
                return Err(format!("output already exists: {}", path.display()));
            }
        }
    }
    let mut results = Vec::new();
    // Cropped mono planes by color role, for the composites: the first master
    // of each role.
    let mut planes: std::collections::HashMap<&'static str, ColorPlane> =
        std::collections::HashMap::new();
    for (input, mut header) in args.masters.iter().zip(loaded) {
        let (image, _) = read_frame(Path::new(&input.path)).map_err(|e| e.to_string())?;
        let pixels = image_to_f64(&image);
        drop(image);
        let c = channels as usize;
        let mut cropped = Vec::with_capacity(cw * ch * c);
        for y in y0..y1 {
            let start = (y * width as usize + x0) * c;
            cropped.extend_from_slice(&pixels[start..start + cw * c]);
        }
        drop(pixels);
        let (offset, divisor) = if per_filter {
            let low = cropped.iter().copied().fold(f64::INFINITY, f64::min);
            let high = cropped.iter().copied().fold(f64::NEG_INFINITY, f64::max);
            if !(low.is_finite() && high > low) {
                return Err(format!("{} has no usable range", input.filter));
            }
            (low, high - low)
        } else {
            (0.0, ADU_FULL_SCALE)
        };
        let samples: Vec<f32> = cropped
            .iter()
            .map(|&v| ((v - offset) / divisor) as f32)
            .collect();
        if samples.iter().any(|v| !v.is_finite()) {
            return Err(format!("{} contains non-finite pixels", input.filter));
        }
        skotiq_imaging::wcs_sip::crop_header_wcs(&mut header, x0 as f64, y0 as f64);
        header.add_history(&format!(
            "Common full-coverage crop x={x0}..{x1}, y={y0}..{y1}"
        ));
        if per_filter {
            header.set_float("SKLOW", offset);
            header.set_float("SKHIGH", offset + divisor);
            header.add_history(&format!(
                "Linear samples = (ADU - {offset}) / {divisor}, this filter's own range"
            ));
        } else {
            header.set_float("SKSCALE", ADU_FULL_SCALE);
            header.add_history(&format!(
                "Linear samples = ADU / {ADU_FULL_SCALE}; no offset, clipping or stretch"
            ));
        }
        let path = out.join(format!("{}_master_linear.fits", input.filter));
        let preview = out.join(format!("{}_master_linear.png", input.filter));
        let image = ImageData::from_f32(cw as u32, ch as u32, channels, &samples)
            .with_range(skotiq_imaging::SampleRange::UNIT);
        write_fits(&path, &image, &header).map_err(|e| e.to_string())?;
        write_preview_png(&image, &preview)?;
        results.push(UniformMaster {
            channels,
            filter: input.filter.clone(),
            path,
            preview_path: preview,
        });
        if channels == 1 {
            let named = header
                .get_string("FILTER")
                .map(str::to_string)
                .unwrap_or_else(|| input.filter.clone());
            let role = match skotiq_imaging::recipe::composite::classify_filter(Some(&named), 1) {
                skotiq_imaging::recipe::composite::FilterRole::Luminance => Some("L"),
                skotiq_imaging::recipe::composite::FilterRole::Red => Some("R"),
                skotiq_imaging::recipe::composite::FilterRole::Green => Some("G"),
                skotiq_imaging::recipe::composite::FilterRole::Blue => Some("B"),
                _ => None,
            };
            if let Some(role) = role.filter(|_| args.composites) {
                planes.entry(role).or_insert(ColorPlane {
                    samples,
                    header,
                    filter: input.filter.clone(),
                });
            }
        }
    }
    let composites = if args.composites {
        write_composites(out, &planes, cw as u32, ch as u32, per_filter)?
    } else {
        None
    };
    Ok(UniformDelivery {
        composites,
        crop,
        height: ch,
        masters: results,
        retained_area: fraction,
        scale: if per_filter { "perFilter" } else { "adu" },
        width: cw,
    })
}

/// One mono master cropped for the composites.
struct ColorPlane {
    samples: Vec<f32>,
    header: FitsHeader,
    /// The master's filter as the request named it.
    filter: String,
}

/// Header for a composite: the optics, site and WCS of one of its masters.
fn composite_header(source: &FitsHeader, history: &[&str]) -> FitsHeader {
    let mut header = FitsHeader::new();
    copy_optics_cards(&mut header, source);
    skotiq_imaging::replace_astrometry_headers(&mut header, source);
    for key in ["OBJECT", "GRIDREF"] {
        if let Some(v) = source.get_string(key) {
            header.set_string(key, v);
        }
    }
    header.set_string("COLORSPC", "RGB");
    for line in history {
        header.add_history(line);
    }
    header
}

fn write_rgb(
    path_stem: &Path,
    rgb: &[f32],
    width: u32,
    height: u32,
    header: &FitsHeader,
) -> Result<(String, String, String), String> {
    let image =
        ImageData::from_f32(width, height, 3, rgb).with_range(skotiq_imaging::SampleRange::UNIT);
    let fits = path_stem.with_extension("fits");
    let xisf = path_stem.with_extension("xisf");
    write_fits(&fits, &image, header)
        .map_err(|e| format!("failed to write '{}': {e:?}", fits.display()))?;
    skotiq_imaging::write_frame(&xisf, &image, header)
        .map_err(|e| format!("failed to write '{}': {e}", xisf.display()))?;
    // The stretched thumbnail the master library shows for the composite,
    // each channel auto-stretched on its own as PixInsight's STF does.
    let png = path_stem.with_extension("png");
    write_preview_png_with_mode(&image, &png, RgbStretchMode::Unlinked)?;
    Ok((
        fits.to_string_lossy().to_string(),
        xisf.to_string_lossy().to_string(),
        png.to_string_lossy().to_string(),
    ))
}

/// The planar RGB composite of the R, G and B masters and, with an L master,
/// a linear LRGB composite, as FITS and XISF. Linear, no color calibration or
/// background extraction.
///
/// The LRGB composite keeps each pixel's color ratios from RGB and takes its
/// brightness from L: `c' = L · c̃ / Ỹ`, where `c̃` is the channel averaged over
/// 3×3 pixels and `Ỹ` the mean of the three. Pixels where `Ỹ` is within the
/// RGB noise of zero take L in every channel, so the ratio never divides noise
/// by noise.
fn write_composites(
    out: &Path,
    planes: &std::collections::HashMap<&'static str, ColorPlane>,
    width: u32,
    height: u32,
    per_filter: bool,
) -> Result<Option<UniformComposites>, String> {
    let (Some(red), Some(green), Some(blue)) = (planes.get("R"), planes.get("G"), planes.get("B"))
    else {
        return Ok(None);
    };
    let (r, g, b, rh) = (&red.samples, &green.samples, &blue.samples, &red.header);
    let rgb_filters = vec![
        red.filter.clone(),
        green.filter.clone(),
        blue.filter.clone(),
    ];
    let n = r.len();
    let mut rgb = Vec::with_capacity(n * 3);
    for i in 0..n {
        rgb.extend_from_slice(&[r[i], g[i], b[i]]);
    }
    let scale_note = if per_filter {
        "Channels keep each filter's own 0..1 scaling; color ratios are not physical"
    } else {
        "Channels are ADU / 65535 of each master; no color calibration or background extraction"
    };
    let header = composite_header(
        rh,
        &[
            "Planes 1, 2, 3 are the R, G and B masters on the common crop",
            scale_note,
        ],
    );
    let (rgb_fits, rgb_xisf, rgb_png) =
        write_rgb(&out.join("RGB_linear"), &rgb, width, height, &header)?;
    let mut result = UniformComposites {
        lrgb_path: None,
        lrgb_preview_path: None,
        lrgb_xisf_path: None,
        lrgb_filters: None,
        rgb_filters: rgb_filters.clone(),
        rgb_path: rgb_fits,
        rgb_preview_path: rgb_png,
        rgb_xisf_path: rgb_xisf,
    };

    if let Some(luminance) = planes.get("L") {
        let (l, lh) = (&luminance.samples, &luminance.header);
        let (w, h) = (width as usize, height as usize);
        let smooth = |plane: &[f32]| -> Vec<f32> {
            (0..w * h)
                .into_par_iter()
                .map(|i| {
                    let (x, y) = (i % w, i / w);
                    let (mut sum, mut count) = (0.0f32, 0.0f32);
                    for yy in y.saturating_sub(1)..(y + 2).min(h) {
                        for xx in x.saturating_sub(1)..(x + 2).min(w) {
                            sum += plane[yy * w + xx];
                            count += 1.0;
                        }
                    }
                    sum / count
                })
                .collect()
        };
        let (rs, gs, bs) = (smooth(r), smooth(g), smooth(b));
        let luma: Vec<f32> = (0..n).map(|i| (rs[i] + gs[i] + bs[i]) / 3.0).collect();
        // The RGB noise floor: robust sigma of the smoothed luminance's
        // neighbor differences.
        let mut diffs: Vec<f32> = luma
            .windows(2)
            .step_by(7)
            .map(|p| (p[1] - p[0]).abs())
            .collect();
        let floor = if diffs.is_empty() {
            0.0
        } else {
            3.0 * MAD_TO_SIGMA as f32 * median_upper_in_place_f32(&mut diffs)
                / std::f32::consts::SQRT_2
        };
        let mut lrgb = Vec::with_capacity(n * 3);
        for i in 0..n {
            if luma[i] > floor && luma[i] > 0.0 {
                let k = l[i] / luma[i];
                lrgb.extend_from_slice(&[rs[i] * k, gs[i] * k, bs[i] * k]);
            } else {
                lrgb.extend_from_slice(&[l[i], l[i], l[i]]);
            }
        }
        let header = composite_header(
            lh,
            &[
                "Linear LRGB: brightness from the L master, color ratios from RGB averaged over 3x3 pixels",
                scale_note,
            ],
        );
        let (fits, xisf, png) = write_rgb(&out.join("LRGB_linear"), &lrgb, width, height, &header)?;
        result.lrgb_path = Some(fits);
        result.lrgb_xisf_path = Some(xisf);
        result.lrgb_preview_path = Some(png);
        result.lrgb_filters = Some(
            std::iter::once(luminance.filter.clone())
                .chain(rgb_filters)
                .collect(),
        );
    }
    Ok(Some(result))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rectangle_never_includes_partial_coverage() {
        let mask = [
            false, true, true, true, false, true, true, true, false, true, true, false,
        ];
        let r = rectangle(&mask, 4, 3).unwrap();
        assert_eq!((r[2] - r[0]) * (r[3] - r[1]), 6);
        for y in r[1]..r[3] {
            for x in r[0]..r[2] {
                assert!(mask[y * 4 + x]);
            }
        }
        assert_eq!(rectangle(&[false; 12], 4, 3), None);
    }

    /// A linear composite with a strong color cast (blue sky glow far above
    /// red and green) previews with every channel's background lifted into
    /// the STF's target range, not two black channels and a blue one.
    #[test]
    fn a_linear_composite_previews_auto_stretched_per_channel() {
        let dir = tempfile::tempdir().expect("temp dir");
        let (w, h) = (96u32, 64u32);
        let mut seed = 7u32;
        let mut noise = || {
            seed = seed.wrapping_mul(1_103_515_245).wrapping_add(12_345);
            ((seed >> 16) & 0x7fff) as f32 / 32_768.0 - 0.5
        };
        let background = [0.004f32, 0.006, 0.03];
        let mut rgb = Vec::with_capacity((w * h * 3) as usize);
        for i in 0..(w * h) {
            let star = i % 397 == 0;
            for level in background {
                let v = level * (1.0 + 0.1 * noise());
                rgb.push(if star { 0.9 } else { v });
            }
        }
        let header = FitsHeader::default();
        let (_, _, png) = write_rgb(&dir.path().join("RGB_linear"), &rgb, w, h, &header)
            .expect("composite written");
        let preview = image::open(&png).expect("preview").to_rgb8();
        for c in 0..3 {
            let mut values: Vec<u8> = preview.pixels().map(|p| p.0[c]).collect();
            values.sort_unstable();
            let median = values[values.len() / 2] as f32 / 255.0;
            assert!(
                (0.12..=0.45).contains(&median),
                "channel {c} preview median {median} is outside the auto-stretch range"
            );
        }
    }
}

/// The request keys this module reads (see [`skotiq_wire_fixtures::pin_args`]).
#[cfg(test)]
mod args_fixture_tests {
    #[test]
    fn args_fixture() {
        skotiq_wire_fixtures::pin_args::<super::Args>("master_accumulate_deliver_uniform");
    }
}
