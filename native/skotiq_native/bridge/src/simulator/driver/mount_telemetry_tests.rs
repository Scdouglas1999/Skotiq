//! The horizon-frame telemetry the simulated mount derives from its pointing.

use super::*;
use crate::device::{mount_status_field as field, FieldAvailability, PierSide};
use chrono::TimeZone;

fn parked_status() -> MountStatus {
    crate::simulator::mount::SimulatedMount::default().status
}

/// Altitude and azimuth have to follow the mount's own RA/Dec and the clock.
/// They were stored constants: after a slew to RA 5.5h / Dec +30° the mount
/// reported altitude 0.0, azimuth 0.0 and sidereal time 0.0 while marking all
/// three `Available`. Independently computed truth at that instant was
/// +72.83° / 239.76° / 6.642 h.
#[test]
fn derived_telemetry_tracks_ra_dec_and_time() {
    let latitude = 40.0;
    let longitude = -75.0;
    let now = chrono::Utc.with_ymd_and_hms(2026, 7, 28, 3, 17, 0).unwrap();

    let mut status = parked_status();
    status.right_ascension = 5.5;
    status.declination = 30.0;
    apply_derived_mount_telemetry(&mut status, Some((latitude, longitude)), now);

    let expected = skotiq_astro_math::calculate_alt_az(5.5, 30.0, latitude, longitude, now);
    let altitude = status.altitude.expect("altitude derived");
    let azimuth = status.azimuth.expect("azimuth derived");
    assert!((altitude - expected.0).abs() < 1e-9);
    assert!((azimuth - expected.1).abs() < 1e-9);
    assert!(
        altitude != 0.0 && azimuth != 0.0,
        "the stubbed 0.0/0.0 pair survived"
    );

    let lst = status.sidereal_time.expect("LST derived");
    let expected_lst =
        skotiq_astro_math::local_sidereal_time(skotiq_astro_math::julian_day(&now), longitude);
    assert!((lst - expected_lst).abs() < 1e-9);
}

/// The same pointing at two different times must give two different
/// altitudes, or a horizon limit can never trip.
#[test]
fn derived_altitude_moves_with_the_clock() {
    let site = Some((40.0, -75.0));
    let mut early = parked_status();
    early.right_ascension = 5.5;
    early.declination = 30.0;
    let mut late = early.clone();

    apply_derived_mount_telemetry(
        &mut early,
        site,
        chrono::Utc.with_ymd_and_hms(2026, 7, 28, 3, 17, 0).unwrap(),
    );
    apply_derived_mount_telemetry(
        &mut late,
        site,
        chrono::Utc.with_ymd_and_hms(2026, 7, 28, 6, 17, 0).unwrap(),
    );

    let delta = (early.altitude.unwrap() - late.altitude.unwrap()).abs();
    assert!(
        delta > 1.0,
        "three hours of sky rotation moved the reported altitude by only {delta:.4}°"
    );
}

/// A target that can never rise must never be reported above the horizon.
/// Dec −80° from latitude +40° peaks at −30°, yet the simulator reported it
/// at +45°, which is what made altitude safety-park untestable.
#[test]
fn permanently_invisible_target_is_reported_below_the_horizon() {
    let base = chrono::Utc.with_ymd_and_hms(2026, 7, 28, 0, 0, 0).unwrap();
    for hour in 0..24 {
        let mut status = parked_status();
        status.right_ascension = 5.5;
        status.declination = -80.0;
        apply_derived_mount_telemetry(
            &mut status,
            Some((40.0, -75.0)),
            base + chrono::Duration::hours(hour),
        );
        let altitude = status.altitude.expect("altitude derived");
        assert!(
            altitude < 0.0,
            "Dec -80 from lat +40 reported altitude {altitude} at hour {hour}"
        );
    }
}

/// Pier side is mechanical state the mount is left in by a slew, NOT a
/// function of where it happens to be pointing. Deriving it here made it
/// change as the sky turned, with no mount command — and made a meridian
/// flip, whose whole signature is "the side changed", impossible to detect:
/// re-slewing to the same RA/Dec re-derived the same answer, so
/// `verify_pier_side_changed` failed every simulated flip.
#[test]
fn pier_side_is_left_alone_by_the_derived_telemetry() {
    let site = Some((40.0, -75.0));
    let now = chrono::Utc.with_ymd_and_hms(2026, 7, 28, 3, 17, 0).unwrap();
    let lst = skotiq_astro_math::local_sidereal_time(skotiq_astro_math::julian_day(&now), -75.0);

    for stored in [PierSide::East, PierSide::West, PierSide::Unknown] {
        for hour_angle in [-3.0, 3.0] {
            let mut status = parked_status();
            status.right_ascension = (lst - hour_angle).rem_euclid(24.0);
            status.side_of_pier = Some(stored);
            apply_derived_mount_telemetry(&mut status, site, now);
            assert_eq!(
                status.side_of_pier,
                Some(stored),
                "the reported pier side was recomputed from the pointing \
                 (hour angle {hour_angle}h) instead of reporting the side \
                 the mount was actually left on"
            );
        }
    }
}

/// A tracking mount that has never slewed reported pier "—": the side was
/// only ever set when a slew arrived. Unpark and tracking-on seed it once
/// from the pointing, and never overwrite a side a slew already recorded.
#[test]
fn a_mount_that_never_slewed_gets_a_side_once() {
    use crate::simulator::mount::seed_unknown_pier_side;
    let now = chrono::Utc.with_ymd_and_hms(2026, 7, 28, 3, 17, 0).unwrap();
    let lst = skotiq_astro_math::local_sidereal_time(skotiq_astro_math::julian_day(&now), -75.0);

    let mut status = parked_status();
    status.right_ascension = (lst - 3.0).rem_euclid(24.0);
    seed_unknown_pier_side(&mut status, Some(lst));
    assert_eq!(
        status.side_of_pier,
        Some(crate::simulator::mount::pier_side_after_slew_to(
            status.right_ascension,
            lst
        ))
    );
    assert_ne!(status.side_of_pier, Some(PierSide::Unknown));

    for recorded in [PierSide::East, PierSide::West] {
        let mut status = parked_status();
        status.side_of_pier = Some(recorded);
        status.right_ascension = (lst + 3.0).rem_euclid(24.0);
        seed_unknown_pier_side(&mut status, Some(lst));
        assert_eq!(status.side_of_pier, Some(recorded));
    }

    let mut status = parked_status();
    seed_unknown_pier_side(&mut status, None);
    assert_eq!(status.side_of_pier, Some(PierSide::Unknown));
}

/// With no site there is no honest answer, so the fields must report
/// `Unsupported` and carry `None` rather than a fabricated default — the
/// exact distinction `FieldAvailability` exists to preserve.
#[test]
fn without_a_site_the_horizon_fields_are_unsupported() {
    let mut status = parked_status();
    status.right_ascension = 5.5;
    status.declination = 30.0;
    apply_derived_mount_telemetry(
        &mut status,
        None,
        chrono::Utc.with_ymd_and_hms(2026, 7, 28, 3, 17, 0).unwrap(),
    );

    assert_eq!(status.altitude, None);
    assert_eq!(status.azimuth, None);
    assert_eq!(status.sidereal_time, None);
    // SIDE_OF_PIER is deliberately absent: it is stored mechanical state,
    // not a horizon-frame projection, so a missing site does not make it
    // unknowable.
    for key in [field::ALTITUDE, field::AZIMUTH, field::SIDEREAL_TIME] {
        assert_eq!(
            status.availability.get(key),
            Some(&FieldAvailability::Unsupported),
            "{key} must not advertise itself available without a site"
        );
    }
}

/// A derived field must advertise itself available, so the UI renders the
/// value rather than a dash.
#[test]
fn derived_fields_are_marked_available() {
    let mut status = parked_status();
    status.right_ascension = 5.5;
    status.declination = 30.0;
    apply_derived_mount_telemetry(
        &mut status,
        Some((40.0, -75.0)),
        chrono::Utc.with_ymd_and_hms(2026, 7, 28, 3, 17, 0).unwrap(),
    );
    for key in [field::ALTITUDE, field::AZIMUTH, field::SIDEREAL_TIME] {
        assert_eq!(
            status.availability.get(key),
            Some(&FieldAvailability::Available)
        );
    }
}
