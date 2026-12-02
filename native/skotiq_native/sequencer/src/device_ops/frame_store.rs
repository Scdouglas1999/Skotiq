//! Saving a frame and measuring its stars.

use super::{DeviceResult, ImageData};
use async_trait::async_trait;
pub use skotiq_imaging::DetectedStar;

/// A light frame's star shape: the median eccentricity, and the mean
/// direction of the stars' long axes with how well they agree on it.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct FrameStarShape {
    pub eccentricity: f64,
    /// `(degrees from the image +x axis toward +y in [0, 180), agreement 0
    /// to 1)`, when the measurement gives one.
    pub elongation: Option<(f64, f64)>,
}

/// Save a frame as the operator chose: the app's archive file at `frame_path`
/// (FITS or XISF, the capture file format; header from `frame_ctx`, through
/// [`FrameStoreOps::save_fits`]), the
/// camera's own file beside it under the same name with the camera's
/// extension, or both. The camera's file is written byte for byte and never
/// over an existing file: when either name is taken, both move to the next
/// free `_001`-style name. A frame without a camera file (every astronomy
/// camera) always gets the archive file.
///
/// Only a frame kept as a frame (`keeper`: a sequence's light, dark, flat or
/// bias, a secondary camera's sequence frame, a capture the operator saves)
/// follows `saving`; a scratch frame (live view, loop, framing, plate solve,
/// autofocus) gets the archive file only. The caller knows which it is.
///
/// Every saved frame comes through here. Returns the file the app records the
/// frame by: the archive file when one is written, else the camera's file.
pub async fn save_frame<T: FrameStoreOps + ?Sized>(
    ops: &T,
    image_data: &ImageData,
    frame_path: &str,
    frame_ctx: &crate::device_ops::FrameContext,
    saving: crate::CameraFileSaving,
    keeper: bool,
) -> DeviceResult<String> {
    let saving = if keeper {
        saving
    } else {
        crate::CameraFileSaving::Converted
    };
    let camera_file = image_data
        .metadata
        .camera_file
        .as_ref()
        .filter(|_| saving.writes_camera_file());
    let Some(file) = camera_file else {
        ops.save_fits(image_data, frame_path, frame_ctx).await?;
        return Ok(frame_path.to_string());
    };
    let (frame_path, camera_path) = free_names(frame_path, file);
    write_camera_file(&camera_path, file).await?;
    if !saving.writes_converted() {
        return Ok(camera_path);
    }
    ops.save_fits(image_data, &frame_path, frame_ctx).await?;
    Ok(frame_path)
}

/// The first archive-file and camera-file pair, starting from `frame_path`, of which
/// neither exists yet.
fn free_names(frame_path: &str, file: &skotiq_device::CameraFile) -> (String, String) {
    let path = std::path::Path::new(frame_path);
    let stem = path
        .file_stem()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_default();
    let extension = path.extension().map(|e| e.to_string_lossy().into_owned());
    let mut candidate = frame_path.to_string();
    for suffix in 1u32.. {
        let camera = camera_file_path(&candidate, file);
        if !std::path::Path::new(&candidate).exists() && !std::path::Path::new(&camera).exists() {
            return (candidate, camera);
        }
        let name = match &extension {
            Some(ext) => format!("{stem}_{suffix:03}.{ext}"),
            None => format!("{stem}_{suffix:03}"),
        };
        candidate = path.with_file_name(name).to_string_lossy().into_owned();
    }
    unreachable!("u32 suffixes run out only after four billion files")
}

/// The camera's file beside `frame_path`: same folder and name, the camera's
/// extension.
pub fn camera_file_path(frame_path: &str, file: &skotiq_device::CameraFile) -> String {
    let path = std::path::Path::new(frame_path);
    match file.extension() {
        Some(extension) => path.with_extension(extension),
        None => path.to_path_buf(),
    }
    .to_string_lossy()
    .into_owned()
}

async fn write_camera_file(path: &str, file: &skotiq_device::CameraFile) -> DeviceResult<()> {
    let path = path.to_string();
    let bytes = file.bytes.clone();
    let target = path.clone();
    let written = tokio::task::spawn_blocking(move || -> std::io::Result<()> {
        use std::io::Write;
        if let Some(parent) = std::path::Path::new(&target).parent() {
            std::fs::create_dir_all(parent)?;
        }
        let mut out = std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&target)?;
        out.write_all(&bytes)?;
        out.sync_all()
    })
    .await
    .map_err(|e| format!("Saving the camera's file {path} stopped: {e}"))?;
    written.map_err(|e| format!("Could not save the camera's file {path}: {e}"))?;
    Ok(())
}

#[async_trait]
pub trait FrameStoreOps: Send + Sync {
    /// Write `image_data` in the capture file format (FITS or XISF) with the
    /// header its [`FrameContext`](crate::device_ops::FrameContext) describes;
    /// the bridge's `frame_header` holds the keyword list. Callers save
    /// through [`save_frame`], which decides whether an archive file is
    /// written.
    async fn save_fits(
        &self,
        image_data: &ImageData,
        file_path: &str,
        frame_ctx: &crate::device_ops::FrameContext,
    ) -> DeviceResult<()>;

    /// The extension, without the dot, of the file format frames are saved
    /// in: the host's capture file format setting.
    fn frame_file_extension(&self) -> &'static str {
        "fits"
    }

    /// Measure a light frame's stars: what the grader, the focus triggers and
    /// the star-shape watch read off it. One call per frame, so the device
    /// layer detects the stars once.
    async fn measure_light_frame(
        &self,
        image_data: &ImageData,
    ) -> DeviceResult<LightFrameMeasurement>;

    /// The stars the device layer detected in `image_data`, with the default
    /// [`skotiq_imaging::StarDetectionConfig`], when it delivered this frame
    /// and holds it unchanged; `None` otherwise.
    async fn detected_stars(
        &self,
        _image_data: &ImageData,
    ) -> Option<std::sync::Arc<Vec<DetectedStar>>> {
        None
    }
}

/// What a light frame's stars say. Each field is `None` when it could not be
/// measured on this frame, never a stand-in value.
#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct LightFrameMeasurement {
    /// Median half-flux radius of the measurable stars, pixels.
    pub hfr: Option<f64>,
    /// How many stars were detected; `None` when detection did not run.
    pub star_count: Option<u32>,
    pub star_shape: Option<FrameStarShape>,
    /// Trailing measured from the image itself, which sees streaks the star
    /// detector discards.
    pub trail: Option<skotiq_imaging::FrameTrail>,
    /// The frame's signal-to-noise ([`skotiq_imaging::frame_snr`]).
    pub snr: Option<f64>,
}

#[cfg(test)]
mod save_frame_tests {
    use super::*;
    use crate::CameraFileSaving;

    fn frame(camera_file: Option<skotiq_device::CameraFile>) -> ImageData {
        ImageData {
            width: 2,
            height: 2,
            data: vec![1, 2, 3, 4],
            bits_per_pixel: 14,
            bayer_pattern: Some(skotiq_device::BayerPattern::Rggb.into()),
            metadata: skotiq_device::ImageMetadata {
                exposure_time: 1.0,
                camera_file,
                ..Default::default()
            },
        }
    }

    fn camera_file() -> skotiq_device::CameraFile {
        skotiq_device::CameraFile {
            file_name: "IMG_0042.CR3".to_string(),
            bytes: std::sync::Arc::new(b"the camera's bytes".to_vec()),
        }
    }

    fn scratch(name: &str) -> std::path::PathBuf {
        let dir = std::env::temp_dir().join(format!("sk-save-frame-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    async fn save(
        dir: &std::path::Path,
        image: &ImageData,
        saving: CameraFileSaving,
    ) -> DeviceResult<String> {
        save_as(dir, image, saving, true).await
    }

    async fn save_as(
        dir: &std::path::Path,
        image: &ImageData,
        saving: CameraFileSaving,
        keeper: bool,
    ) -> DeviceResult<String> {
        let fits = dir.join("M31_Light_0001.fits");
        save_frame(
            &super::super::NullDeviceOps,
            image,
            fits.to_str().unwrap(),
            &crate::device_ops::FrameContext::default(),
            saving,
            keeper,
        )
        .await
    }

    struct XisfStore;

    #[async_trait]
    impl FrameStoreOps for XisfStore {
        async fn save_fits(
            &self,
            _: &ImageData,
            _: &str,
            _: &crate::device_ops::FrameContext,
        ) -> DeviceResult<()> {
            Ok(())
        }
        fn frame_file_extension(&self) -> &'static str {
            "xisf"
        }
        async fn measure_light_frame(&self, _: &ImageData) -> DeviceResult<LightFrameMeasurement> {
            Ok(LightFrameMeasurement::default())
        }
    }

    struct Wrapper {
        inner: XisfStore,
    }
    crate::forward_device_ops!(Wrapper => inner: FrameStoreOps);

    /// A wrapper names frames in the format the layer it wraps saves them in.
    #[test]
    fn a_forwarding_wrapper_keeps_the_wrapped_layers_file_format() {
        assert_eq!(Wrapper { inner: XisfStore }.frame_file_extension(), "xisf");
    }

    #[tokio::test]
    async fn a_scratch_frame_never_writes_the_camera_file() {
        let dir = scratch("scratch");
        for saving in [CameraFileSaving::CameraFile, CameraFileSaving::Both] {
            let recorded = save_as(&dir, &frame(Some(camera_file())), saving, false)
                .await
                .unwrap();
            assert!(recorded.ends_with("M31_Light_0001.fits"), "{recorded}");
        }
        assert!(!dir.join("M31_Light_0001.CR3").exists());
        let _ = std::fs::remove_dir_all(dir);
    }

    #[tokio::test]
    async fn the_camera_file_is_written_as_delivered_under_the_frame_name() {
        let dir = scratch("both");
        let recorded = save(&dir, &frame(Some(camera_file())), CameraFileSaving::Both)
            .await
            .unwrap();
        assert!(recorded.ends_with("M31_Light_0001.fits"), "{recorded}");
        let raw = dir.join("M31_Light_0001.CR3");
        assert_eq!(std::fs::read(&raw).unwrap(), b"the camera's bytes");

        let dir = scratch("camera");
        let recorded = save(
            &dir,
            &frame(Some(camera_file())),
            CameraFileSaving::CameraFile,
        )
        .await
        .unwrap();
        assert!(recorded.ends_with("M31_Light_0001.CR3"), "{recorded}");
        let _ = std::fs::remove_dir_all(dir);
    }

    #[tokio::test]
    async fn converted_only_and_cameras_without_a_file_record_the_fits_file() {
        let dir = scratch("converted");
        let recorded = save(
            &dir,
            &frame(Some(camera_file())),
            CameraFileSaving::Converted,
        )
        .await
        .unwrap();
        assert!(recorded.ends_with(".fits"));
        assert!(!dir.join("M31_Light_0001.CR3").exists());

        // An astronomy camera delivers no file: it gets the FITS file whatever the setting.
        let recorded = save(&dir, &frame(None), CameraFileSaving::CameraFile)
            .await
            .unwrap();
        assert!(recorded.ends_with(".fits"));
        let _ = std::fs::remove_dir_all(dir);
    }

    #[tokio::test]
    async fn an_existing_file_is_never_overwritten() {
        let dir = scratch("existing");
        std::fs::write(dir.join("M31_Light_0001.CR3"), b"an earlier frame").unwrap();
        let recorded = save(&dir, &frame(Some(camera_file())), CameraFileSaving::Both)
            .await
            .unwrap();
        assert!(recorded.ends_with("M31_Light_0001_001.fits"), "{recorded}");
        assert_eq!(
            std::fs::read(dir.join("M31_Light_0001.CR3")).unwrap(),
            b"an earlier frame"
        );
        assert_eq!(
            std::fs::read(dir.join("M31_Light_0001_001.CR3")).unwrap(),
            b"the camera's bytes"
        );
        let _ = std::fs::remove_dir_all(dir);
    }
}
