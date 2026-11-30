//! How a frame looks on screen: the one rule every live view, preview and
//! last-frame display uses.
//!
//! * A color sensor's raw mosaic (Bayer or X-Trans) is demosaiced bilinearly
//!   (X-Trans: its one linear method), white-balanced on the sky background
//!   and stretched per channel.
//! * A three-channel image is stretched per channel as it is; it is a product
//!   (a stack or a master), not a raw mosaic, so it gets no white balance.
//! * Anything else is gray through the auto STF.
//!
//! The stretch is PixInsight's auto STF, unlinked for color (its default).

use crate::{
    apply_stretch, auto_stretch_stf, demosaic, display_rgb, ColorFilterArray, DebayerAlgorithm,
    ImageData,
};
use rayon::prelude::*;

/// 8-bit display samples of a frame.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DisplayPixels {
    /// One value per pixel.
    Gray(Vec<u8>),
    /// Interleaved R, G, B per pixel.
    Rgb(Vec<u8>),
}

/// `image` for the screen. `cfa` is its color filter at pixel (0, 0) when it
/// is a color sensor's frame; a one-channel 16-bit frame with a filter is
/// shown in color.
pub fn display_pixels(image: &ImageData, cfa: Option<&ColorFilterArray>) -> DisplayPixels {
    if let Some(cfa) = cfa.filter(|_| image.channels == 1) {
        if let Some(mosaic) = image.as_u16() {
            return DisplayPixels::Rgb(display_mosaic(&mosaic, image.width, image.height, cfa));
        }
    }
    if image.channels == 3 {
        return DisplayPixels::Rgb(image.to_display_u8());
    }
    DisplayPixels::Gray(apply_stretch(image, &auto_stretch_stf(image)))
}

/// A color sensor's raw mosaic for the screen, as interleaved 8-bit RGB.
pub fn display_mosaic(mosaic: &[u16], width: u32, height: u32, cfa: &ColorFilterArray) -> Vec<u8> {
    let mut rgb = demosaic(cfa, mosaic, width, height, DebayerAlgorithm::Bilinear).to_rgb16();
    white_balance_on_background(&mut rgb);
    display_rgb(&rgb, width, height)
}

/// Levels below this are the clipped black floor, not sky background.
const BACKGROUND_FLOOR: usize = 100;

/// Scale R and B so the sky background's most common level matches G's.
fn white_balance_on_background(rgb: &mut [u16]) {
    if !rgb.len().is_multiple_of(3) {
        return;
    }

    let mut hist_r = vec![0u32; 65536];
    let mut hist_g = vec![0u32; 65536];
    let mut hist_b = vec![0u32; 65536];
    for pixel in rgb.chunks(3) {
        hist_r[pixel[0] as usize] += 1;
        hist_g[pixel[1] as usize] += 1;
        hist_b[pixel[2] as usize] += 1;
    }

    let peak = |hist: &[u32]| -> u16 {
        let mut max_count = 0;
        let mut peak = 0;
        for (level, &count) in hist.iter().enumerate().skip(BACKGROUND_FLOOR) {
            if count > max_count {
                max_count = count;
                peak = level;
            }
        }
        peak as u16
    };
    let (peak_r, peak_g, peak_b) = (peak(&hist_r), peak(&hist_g), peak(&hist_b));
    tracing::info!("AWB Peaks: R={}, G={}, B={}", peak_r, peak_g, peak_b);
    if peak_r == 0 || peak_g == 0 || peak_b == 0 {
        tracing::warn!("AWB failed: peak is 0");
        return;
    }

    let target = f32::from(peak_g);
    let scale_r = target / f32::from(peak_r);
    let scale_b = target / f32::from(peak_b);
    tracing::info!("AWB Scales: R={:.3}, B={:.3}", scale_r, scale_b);

    rgb.par_chunks_mut(3).for_each(|pixel| {
        pixel[0] = (f32::from(pixel[0]) * scale_r).min(65535.0) as u16;
        pixel[2] = (f32::from(pixel[2]) * scale_b).min(65535.0) as u16;
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::BayerColor;

    /// An X-Trans frame is shown in color, not as its gray mosaic.
    #[test]
    fn an_xtrans_frame_shows_in_color() {
        let (w, h) = (36u32, 36u32);
        let cfa = ColorFilterArray::parse("GGRGGBGGBGGRBRGRBGGGBGGRGGRGGBRBGBRG").unwrap();
        let mosaic: Vec<u16> = (0..w * h)
            .map(|i| {
                let (x, y) = ((i % w) as usize, (i / w) as usize);
                let noise = (i.wrapping_mul(2_654_435_761) >> 24) as u16 % 64;
                match cfa.color_at(x, y) {
                    BayerColor::Red if x < 9 => 30000 + noise,
                    _ => 1500 + noise,
                }
            })
            .collect();
        let image = ImageData::from_u16(w, h, 1, &mosaic);
        let DisplayPixels::Rgb(rgb) = display_pixels(&image, Some(&cfa)) else {
            panic!("an X-Trans frame displays in color");
        };
        let left = &rgb[(18 * w as usize + 4) * 3..][..3];
        assert!(left[0] > left[1] && left[0] > left[2], "{left:?}");
    }
}
