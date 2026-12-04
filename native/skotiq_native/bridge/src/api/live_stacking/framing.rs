//! Framing changes the pixels delivered to consumers, leaving registration and
//! the per-pixel running statistics on the original reference grid.
use skotiq_imaging::fits::{copy_header_cards, is_astrometry_keyword};
use skotiq_imaging::wcs_sip::{crop_header_wcs, rescale_header_wcs, GridScale};
use skotiq_imaging::FitsHeader;

#[derive(Clone, Copy, Debug, PartialEq)]
pub(super) struct FrameView {
    pub x: u32,
    pub y: u32,
    pub width: u32,
    pub height: u32,
    pub reference_width: u32,
    pub reference_height: u32,
}

impl FrameView {
    pub(super) fn new(
        (x, y, width, height): (u32, u32, u32, u32),
        reference_width: u32,
        reference_height: u32,
    ) -> Self {
        Self {
            x,
            y,
            width,
            height,
            reference_width,
            reference_height,
        }
    }

    pub(super) fn crop<T: Copy>(&self, mut pixels: Vec<T>, channels: u32) -> Vec<T> {
        if self.width == self.reference_width && self.height == self.reference_height {
            return pixels;
        }
        let stride = self.reference_width as usize * channels as usize;
        let len = self.width as usize * channels as usize;
        for y in 0..self.height as usize {
            let start = (self.y as usize + y) * stride + self.x as usize * channels as usize;
            pixels.copy_within(start..start + len, y * len);
        }
        pixels.truncate(len * self.height as usize);
        pixels
    }

    pub(super) fn shifted_wcs(&self, source: &FitsHeader) -> FitsHeader {
        let mut wcs = source.clone();
        crop_header_wcs(&mut wcs, f64::from(self.x), f64::from(self.y));
        wcs
    }
}

pub(super) fn reference_wcs(header: &FitsHeader, superpixel: bool) -> FitsHeader {
    let mut wcs = FitsHeader::new();
    copy_header_cards(&mut wcs, header, is_astrometry_keyword);
    if superpixel {
        rescale_header_wcs(&mut wcs, GridScale::Coarser(2));
    }
    wcs
}
