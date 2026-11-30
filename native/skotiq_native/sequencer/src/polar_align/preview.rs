//! The live preview the three-point and all-sky polar wizards show while
//! they run: the frame as every other view shows it
//! (`skotiq_imaging::display_pixels`), JPEG-encoded.

use super::PolarAlignmentImageData;
use skotiq_imaging::{DisplayPixels, ImageData as ImagingImageData};

/// One frame's encoded preview, sent once before its solve and again with
/// the solved position.
pub(crate) struct FramePreview {
    jpeg: Vec<u8>,
    width: u32,
    height: u32,
}

impl FramePreview {
    /// Display and encode `frame` on a blocking thread: demosaicing a large
    /// color frame takes a good part of a second. `None` when it cannot be
    /// encoded.
    pub(crate) async fn of(frame: &crate::device_ops::ImageData) -> Option<Self> {
        let (width, height, cfa) = (frame.width, frame.height, frame.bayer_pattern);
        let samples = frame.data.clone();
        let jpeg = tokio::task::spawn_blocking(move || {
            let image = ImagingImageData::from_u16(width, height, 1, &samples);
            preview_jpeg(&image, cfa.as_ref())
        })
        .await
        .ok()?;
        match jpeg {
            Ok(jpeg) => Some(Self {
                jpeg,
                width,
                height,
            }),
            Err(e) => {
                tracing::warn!("Polar alignment preview not sent: {e}");
                None
            }
        }
    }

    pub(crate) fn emit<I>(
        &self,
        image_callback: &I,
        solved_ra: Option<f64>,
        solved_dec: Option<f64>,
        point: i32,
        phase: &str,
    ) where
        I: Fn(PolarAlignmentImageData),
    {
        image_callback(PolarAlignmentImageData {
            image_data: self.jpeg.clone(),
            width: self.width,
            height: self.height,
            solved_ra,
            solved_dec,
            point,
            phase: phase.to_string(),
        });
    }
}

impl FramePreview {
    pub(crate) fn emit_to(
        &self,
        report: &dyn super::PolarAlignReport,
        solved_ra: Option<f64>,
        solved_dec: Option<f64>,
        point: i32,
        phase: &str,
    ) {
        self.emit(
            &|image| report.image(image),
            solved_ra,
            solved_dec,
            point,
            phase,
        );
    }
}

/// `image` as the screen shows it, as a JPEG.
fn preview_jpeg(
    image: &ImagingImageData,
    cfa: Option<&skotiq_imaging::ColorFilterArray>,
) -> Result<Vec<u8>, String> {
    use image::ImageEncoder;

    let (pixels, color_type) = match skotiq_imaging::display_pixels(image, cfa) {
        DisplayPixels::Gray(gray) => (gray, image::ColorType::L8),
        DisplayPixels::Rgb(rgb) => (rgb, image::ColorType::Rgb8),
    };
    let mut jpeg = Vec::new();
    image::codecs::jpeg::JpegEncoder::new_with_quality(std::io::Cursor::new(&mut jpeg), 85)
        .write_image(&pixels, image.width, image.height, color_type)
        .map_err(|e| format!("Failed to encode JPEG: {}", e))?;
    Ok(jpeg)
}

#[cfg(test)]
mod tests {
    use super::*;
    use skotiq_imaging::{BayerColor, ColorFilterArray};

    /// A sky with a hash of noise at `level(color, x)` per filter color.
    fn sky(
        cfa: &ColorFilterArray,
        w: u32,
        h: u32,
        level: impl Fn(BayerColor, usize) -> u16,
    ) -> Vec<u16> {
        (0..w * h)
            .map(|i| {
                let (x, y) = ((i % w) as usize, (i / w) as usize);
                let noise = (i.wrapping_mul(2_654_435_761) >> 24) as u16 % 64;
                level(cfa.color_at(x, y), x) + noise
            })
            .collect()
    }

    fn decoded(frame: &crate::device_ops::ImageData) -> image::RgbImage {
        let image = ImagingImageData::from_u16(frame.width, frame.height, 1, &frame.data);
        let jpeg = preview_jpeg(&image, frame.bayer_pattern.as_ref()).expect("encodes");
        image::load_from_memory(&jpeg).expect("decodes").to_rgb8()
    }

    /// The mean of each channel over the columns `columns`.
    fn channel_means(rgb: &image::RgbImage, columns: std::ops::Range<u32>) -> [f64; 3] {
        let pixels: Vec<_> = rgb
            .enumerate_pixels()
            .filter(|(x, _, _)| columns.contains(x))
            .map(|(_, _, p)| *p)
            .collect();
        let n = pixels.len() as f64;
        [0, 1, 2].map(|c| pixels.iter().map(|p| f64::from(p[c])).sum::<f64>() / n)
    }

    /// A Fuji X-Trans frame previews in color: a red nebula on a gray sky
    /// shows red.
    #[test]
    fn an_xtrans_frame_previews_in_color() {
        let cfa = ColorFilterArray::parse("GGRGGBGGBGGRBRGRBGGGBGGRGGRGGBRBGBRG").unwrap();
        let (w, h) = (48, 48);
        let frame = crate::device_ops::ImageData {
            width: w,
            height: h,
            data: sky(&cfa, w, h, |c, x| match c {
                BayerColor::Red if x < 12 => 20000,
                _ => 1500,
            }),
            bayer_pattern: Some(cfa),
            ..Default::default()
        };
        let [r, g, b] = channel_means(&decoded(&frame), 2..10);
        assert!(r > g + 40.0 && r > b + 40.0, "r={r} g={g} b={b}");
    }

    /// An OSC frame whose red and blue sky sit apart from green previews with
    /// a neutral background, as the capture view shows it.
    #[test]
    fn a_bayer_sky_previews_neutral() {
        let cfa = ColorFilterArray::parse("RGGB").unwrap();
        let (w, h) = (64, 64);
        let frame = crate::device_ops::ImageData {
            width: w,
            height: h,
            data: sky(&cfa, w, h, |c, _| match c {
                BayerColor::Red => 1200,
                BayerColor::Green => 3000,
                BayerColor::Blue => 1800,
            }),
            bayer_pattern: Some(cfa),
            ..Default::default()
        };
        let [r, g, b] = channel_means(&decoded(&frame), 0..w);
        assert!(
            (r - g).abs() < 15.0 && (b - g).abs() < 15.0,
            "r={r} g={g} b={b}"
        );
    }

    /// A frame's preview reaches the wizard's callback as a JPEG of the
    /// frame's size, with the point, phase and solved position given.
    #[tokio::test]
    async fn a_frame_preview_reaches_the_callback() {
        let cfa = ColorFilterArray::parse("RGGB").unwrap();
        let (w, h) = (40, 30);
        let frame = crate::device_ops::ImageData {
            width: w,
            height: h,
            data: sky(&cfa, w, h, |_, _| 2000),
            bayer_pattern: Some(cfa),
            ..Default::default()
        };
        let preview = FramePreview::of(&frame).await.expect("a preview");
        let sent = std::sync::Mutex::new(Vec::new());
        preview.emit(
            &|data: PolarAlignmentImageData| sent.lock().unwrap().push(data),
            Some(10.0),
            Some(89.0),
            2,
            "measuring",
        );
        let sent = sent.into_inner().unwrap();
        assert_eq!(sent.len(), 1);
        let data = &sent[0];
        assert_eq!((data.width, data.height, data.point), (w, h, 2));
        assert_eq!(data.phase, "measuring");
        assert_eq!((data.solved_ra, data.solved_dec), (Some(10.0), Some(89.0)));
        let jpeg = image::load_from_memory(&data.image_data).expect("decodes");
        assert_eq!((jpeg.width(), jpeg.height()), (w, h));
    }
}
