//! A frame stretched for the screen: an 8-bit RGBA buffer and the 256-bin
//! histogram of the stretched values, the shape every image view in the app
//! draws. How a frame looks is `skotiq_imaging::display_pixels`.

use rayon::prelude::*;
use skotiq_imaging::{DisplayPixels, ImageData};

pub(crate) struct DisplayImage {
    /// `width * height * 4` bytes, alpha 255.
    pub rgba: Vec<u8>,
    /// Counts of the stretched 8-bit values, every channel together.
    pub histogram: Vec<u32>,
}

impl From<DisplayPixels> for DisplayImage {
    fn from(pixels: DisplayPixels) -> Self {
        match pixels {
            DisplayPixels::Gray(gray) => DisplayImage {
                histogram: histogram(&gray),
                rgba: gray_to_rgba(&gray),
            },
            DisplayPixels::Rgb(rgb) => DisplayImage {
                histogram: histogram(&rgb),
                rgba: rgb_to_rgba(&rgb),
            },
        }
    }
}

/// A mono frame.
pub(crate) fn mono(image: &ImageData) -> DisplayImage {
    skotiq_imaging::display_pixels(image, None).into()
}

/// A color sensor's raw mosaic.
pub(crate) fn color(
    mosaic: &[u16],
    width: u32,
    height: u32,
    filter: skotiq_imaging::ColorFilterArray,
) -> DisplayImage {
    DisplayPixels::Rgb(skotiq_imaging::display_mosaic(
        mosaic, width, height, &filter,
    ))
    .into()
}

/// A frame read from disk, with the color filter its header names.
pub(crate) fn for_file(image: &ImageData, header: &skotiq_imaging::FitsHeader) -> DisplayImage {
    let filter = skotiq_imaging::read_color_filter_array(header);
    skotiq_imaging::display_pixels(image, filter.as_ref()).into()
}

fn histogram(values: &[u8]) -> Vec<u32> {
    let mut bins = vec![0u32; 256];
    for &value in values {
        bins[value as usize] += 1;
    }
    bins
}

pub(crate) fn gray_to_rgba(gray: &[u8]) -> Vec<u8> {
    let mut rgba = vec![0u8; gray.len() * 4];
    rgba.par_chunks_exact_mut(4)
        .zip(gray.par_iter())
        .for_each(|(dst, &value)| {
            dst[..3].fill(value);
            dst[3] = 255;
        });
    rgba
}

pub(crate) fn rgb_to_rgba(rgb: &[u8]) -> Vec<u8> {
    let mut rgba = vec![0u8; rgb.len() / 3 * 4];
    rgba.par_chunks_exact_mut(4)
        .zip(rgb.par_chunks_exact(3))
        .for_each(|(dst, src)| {
            dst[..3].copy_from_slice(src);
            dst[3] = 255;
        });
    rgba
}
