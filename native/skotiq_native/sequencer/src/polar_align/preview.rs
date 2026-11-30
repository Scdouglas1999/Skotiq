//! The live preview the three-point and all-sky polar wizards show while
//! they run, JPEG-encoded.

use super::PolarAlignmentImageData;
use skotiq_imaging::ImageData as ImagingImageData;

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
        let image = ImagingImageData::from_u16(width, height, 1, &frame.data);
        let jpeg = tokio::task::spawn_blocking(move || preview_jpeg(&image, cfa.as_ref()))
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

/// `image` for the preview, as a JPEG: a Bayer frame demosaiced and
/// stretched on its green channel, anything else gray.
fn preview_jpeg(
    image: &ImagingImageData,
    cfa: Option<&skotiq_imaging::ColorFilterArray>,
) -> Result<Vec<u8>, String> {
    use image::ImageEncoder;

    let (pixels, color_type) = match cfa.and_then(|cfa| cfa.bayer()) {
        Some(pattern) => {
            let rgb = skotiq_imaging::debayer(
                &image.data,
                image.width,
                image.height,
                pattern,
                skotiq_imaging::DebayerAlgorithm::Bilinear,
            )
            .to_rgb16();
            let (_, green, _) = skotiq_imaging::auto_stretch_rgb(&rgb, image.width, image.height);
            (
                skotiq_imaging::apply_stretch_rgb(&rgb, image.width, image.height, &green),
                image::ColorType::Rgb8,
            )
        }
        None => (
            skotiq_imaging::apply_stretch(image, &skotiq_imaging::auto_stretch_stf(image)),
            image::ColorType::L8,
        ),
    };
    let mut jpeg = Vec::new();
    image::codecs::jpeg::JpegEncoder::new_with_quality(std::io::Cursor::new(&mut jpeg), 85)
        .write_image(&pixels, image.width, image.height, color_type)
        .map_err(|e| format!("Failed to encode JPEG: {}", e))?;
    Ok(jpeg)
}
