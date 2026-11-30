use skotiq_imaging::{ImageData, PixelType};

/// The star field survives a write_fits -> read_frame -> decode round trip.
/// A big-endian decode passes none of these: 440 ADU reads back as 47105 and
/// the 40614 ADU star as 42654, inverting the contrast so star detection
/// finds nothing.
#[test]
fn round_trips_u16_fits_pixels_through_the_linear_decoder() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("roundtrip.fits");

    let mut image = ImageData::new(4, 4, 1, PixelType::U16);
    // A sky background with one bright star, i.e. the values from the
    // Stack & Share repro.
    let samples: [u16; 16] = [
        440, 441, 439, 440, 440, 40614, 12000, 440, 441, 9000, 3000, 440, 440, 440, 441, 439,
    ];
    for (i, &value) in samples.iter().enumerate() {
        image.bytes_mut()[i * 2..i * 2 + 2].copy_from_slice(&value.to_le_bytes());
    }

    let header = skotiq_imaging::FitsHeader::new();
    skotiq_imaging::write_fits(&path, &image, &header).unwrap();

    let (read_back, _) = skotiq_imaging::read_frame(&path).unwrap();
    let linear = read_back.samples_f64();

    assert_eq!(linear.len(), samples.len());
    for (i, &expected) in samples.iter().enumerate() {
        assert_eq!(
            linear[i], expected as f64,
            "pixel {i} decoded as {} but the file holds {expected}",
            linear[i]
        );
    }
}

/// Every other consumer in the imaging crate reads `ImageData.data` with
/// `from_le_bytes`; this decoder must agree with them, or the same buffer
/// yields two different images depending on which path touches it.
#[test]
fn agrees_with_image_data_native_accessors() {
    let mut image = ImageData::new(2, 1, 1, PixelType::U16);
    image.bytes_mut()[0..2].copy_from_slice(&440u16.to_le_bytes());
    image.bytes_mut()[2..4].copy_from_slice(&40614u16.to_le_bytes());

    let linear = image.samples_f64();
    let native = image.as_u16().unwrap();

    assert_eq!(linear, vec![native[0] as f64, native[1] as f64]);
    assert_eq!(linear, vec![440.0, 40614.0]);
}

#[test]
fn round_trips_f32_pixels() {
    let mut image = ImageData::new(2, 1, 1, PixelType::F32);
    image.bytes_mut()[0..4].copy_from_slice(&1.5f32.to_le_bytes());
    image.bytes_mut()[4..8].copy_from_slice(&(-2.25f32).to_le_bytes());

    assert_eq!(image.samples_f64(), vec![1.5, -2.25]);
}

/// A frame that states its exposure as `EXPOSURE` (no `EXPTIME`) reports it
/// from both readers.
#[tokio::test]
async fn a_frame_stating_its_exposure_as_exposure_reports_it() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("exposure.fits");
    let mut header = skotiq_imaging::FitsHeader::new();
    header.set_float("EXPOSURE", 45.0);
    skotiq_imaging::write_fits(
        &path,
        &ImageData::from_u16(2, 2, 1, &[10, 20, 30, 40]),
        &header,
    )
    .unwrap();
    let path = path.to_string_lossy().into_owned();
    let display = super::read_fits_file_blocking(&path).unwrap();
    assert_eq!(display.exposure_time, Some(45.0));
    let linear = super::api_read_fits_linear_data(path).await.unwrap();
    assert_eq!(linear.exposure_time, Some(45.0));
}
