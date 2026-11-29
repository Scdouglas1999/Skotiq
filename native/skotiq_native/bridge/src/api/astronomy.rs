/// Altitude in degrees above the horizon (-90 to +90) for a target at `ra_hours`
/// (hours, 0-24) / `dec_degrees` (degrees), seen from `latitude` / `longitude`
/// in degrees (north and east positive) at `time_unix_millis` (UTC epoch ms).
#[flutter_rust_bridge::frb(sync)]
pub fn api_calculate_altitude(
    ra_hours: f64,
    dec_degrees: f64,
    latitude: f64,
    longitude: f64,
    time_unix_millis: i64,
) -> f64 {
    use chrono::{TimeZone, Utc};

    let time = Utc
        .timestamp_millis_opt(time_unix_millis)
        .single()
        .unwrap_or_else(|| Utc::now());

    skotiq_sequencer::meridian::calculate_altitude(ra_hours, dec_degrees, latitude, longitude, time)
}
