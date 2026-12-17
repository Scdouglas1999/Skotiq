//! The ring search against real frames.
//!
//! `test-fixtures/defocus-rings-2026-12-16/` holds two 640 px crops of the
//! owner's 8 s frame at focuser position 50000 on 2026-12-16 (ASI1600MM at
//! 1016 mm f/4.1, a Newtonian with a central obstruction), each around one
//! defocused star; its manifest gives the crop origins and the sizes measured
//! by other means. The frames came off the host as 8-bit stretched JPEGs, so
//! the pixel values are not linear; the ring's edge, where its light falls to
//! half its level, moves little under a monotonic stretch.
//!
//! What must hold:
//! * each crop's star is one ring, about 250 px across, with the secondary's
//!   shadow in its middle;
//! * a focused frame and a starless frame with dust shadows have no rings.

use serde_json::Value;
use skotiq_imaging::{find_defocus_rings, read_fits, DefocusRings, RingSearchConfig};
use std::path::{Path, PathBuf};

fn fixtures() -> PathBuf {
    skotiq_wire_fixtures::real_fixture("defocus-rings-2026-12-16")
}

fn manifest() -> Value {
    let text = std::fs::read_to_string(fixtures().join("manifest.json")).expect("manifest");
    serde_json::from_str(&text).expect("manifest parses")
}

/// An 8-bit image as 16-bit samples.
fn rings_in_image(path: &Path) -> DefocusRings {
    let image = image::open(path).expect("image opens").into_luma8();
    let (width, height) = (image.width() as usize, image.height() as usize);
    let pixels: Vec<u16> = image
        .into_raw()
        .into_iter()
        .map(|p| u16::from(p) * 257)
        .collect();
    find_defocus_rings(&pixels, width, height, &RingSearchConfig::default())
}

fn rings_in_fits(path: &Path) -> DefocusRings {
    let (image, _) = read_fits(path).expect("fits reads");
    let pixels = image.as_u16().expect("16-bit samples");
    find_defocus_rings(
        &pixels,
        image.width as usize,
        image.height as usize,
        &RingSearchConfig::default(),
    )
}

#[test]
fn each_crop_of_the_50000_frame_is_one_ring_of_the_measured_size() {
    let manifest = manifest();
    for crop in manifest["crops"].as_array().expect("crops") {
        let file = crop["file"].as_str().expect("file");
        let low = crop["accept_diameter_px"][0].as_f64().expect("low");
        let high = crop["accept_diameter_px"][1].as_f64().expect("high");
        let found = rings_in_image(&fixtures().join(file));
        assert_eq!(found.rings.len(), 1, "{file}: {:?}", found.rings);
        let ring = &found.rings[0];
        assert!(
            (low..=high).contains(&ring.outer_diameter_px),
            "{file}: {:.1} px, accepted {low}-{high}: {ring:?}",
            ring.outer_diameter_px
        );
        assert!(
            ring.center_fill < 0.6,
            "{file}: no secondary shadow: {ring:?}"
        );
    }
}

#[test]
fn a_focused_frame_and_a_starless_frame_have_no_rings() {
    let frames = skotiq_wire_fixtures::real_fixture("star-detect-2026-10-21");
    for file in ["focused_L.fits", "no_stars_L.fits", "dark_240s.fits"] {
        let found = rings_in_fits(&frames.join(file));
        assert!(found.rings.is_empty(), "{file}: {:?}", found.rings);
    }
}

/// The whole frames of 2026-12-16, measured when they are on this computer:
/// `SKOTIQ_FIELD_FRAMES` names their folder. Prints what it finds.
#[test]
#[ignore = "needs the 2026-12-16 field frames; set SKOTIQ_FIELD_FRAMES"]
fn the_whole_frames_of_2026_12_16() {
    let folder = PathBuf::from(std::env::var("SKOTIQ_FIELD_FRAMES").expect("SKOTIQ_FIELD_FRAMES"));
    for file in [
        "test02_parked_8s.jpg",
        "test01_parked_2s.jpg",
        "test03_52000.jpg",
    ] {
        let started = std::time::Instant::now();
        let found = rings_in_image(&folder.join(file));
        println!(
            "{file}: frame ring size {:?} px from {} rings in {:.2} s",
            found.diameter_px.map(|d| (d * 10.0).round() / 10.0),
            found.rings.len(),
            started.elapsed().as_secs_f64()
        );
        for ring in &found.rings {
            println!(
                "  at ({:.0}, {:.0}): {:.1} px, SNR {:.0}, center {:.2}",
                ring.x, ring.y, ring.outer_diameter_px, ring.snr, ring.center_fill
            );
        }
    }
}
