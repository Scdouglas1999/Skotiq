//! Positional astronomy below the drivers, the sequencer, the bridge and the
//! image pipelines: time and sidereal time ([`time`]), precession between
//! J2000 and the equator of date ([`precession`]), the horizontal frame
//! ([`horizontal`]), a catalog target's place for an observer ([`sky`]),
//! atmospheric refraction ([`refraction`]), angular separation
//! ([`separation`]) and direction vectors ([`vector`]).
//!
//! Right ascensions are hours where a mount speaks them and degrees where a
//! plate solve does; each function's name and arguments say which.
//! Longitudes are east-positive, azimuths run from north through east.

pub mod horizontal;
pub mod precession;
pub mod refraction;
pub mod separation;
pub mod sky;
pub mod time;
pub mod vector;

pub use horizontal::{
    alt_az_from_hour_angle, alt_az_to_ra_dec, calculate_alt_az, calculate_altitude,
    hour_angle_from_alt_az,
};
pub use precession::{
    precess_date_to_j2000, precess_date_to_j2000_hours, precess_j2000_to_date,
    precess_j2000_to_date_hours, target_of_date,
};
pub use refraction::{apparent_place, refraction_degrees};
pub use separation::angular_separation;
pub use sky::{target_hour_angle, target_sky_state, TargetSkyState};
pub use time::{
    greenwich_mean_sidereal_degrees, hour_angle, julian_day, julian_day_precise,
    local_sidereal_time, wrap_hours, SIDEREAL_DEGREES_PER_SECOND, SIDEREAL_PER_SOLAR,
};
pub use vector::{cross, dot, ra_dec_of, unit_vector};
