//! The variables a `${...}` placeholder can name, each with the one function
//! that reads its value.
//!
//! [`variable_catalog`] is the one list: the resolver refuses a name that is
//! not on it. A test here writes it to
//! `test_fixtures/interpolation_catalog/catalog.json`, and the app's catalog
//! (`packages/skotiq_core/lib/src/models/sequence/interpolation_variables.g.dart`)
//! is generated from that file by
//! `packages/skotiq_core/tool/generate_interpolation_catalog.dart`.
//!
//! Adding a variable: declare it here with its `resolve`, regenerate the
//! fixture with `SKOTIQ_WRITE_FIXTURES=1 cargo test -p skotiq_sequencer
//! catalog_fixture`, then run the Dart generator.

use super::resolver::{
    camera_label, count, local_text, night_text, now, number, session_start,
    target_name_or_untargeted, text, utc_text, EvaluationFrame, VariableValue, NO_FILTER_LABEL,
};
use crate::node::context::ExecutionContext;
use crate::scheduling::ephemeris::moon_illumination_percent;

/// Top-level groupings shown in the Dart variable-picker UI.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VariableGroup {
    Target,
    Filter,
    Frame,
    Session,
    Time,
    Moon,
    Weather,
    Observer,
    Equipment,
    Exposure,
}

impl VariableGroup {
    pub fn label(self) -> &'static str {
        match self {
            VariableGroup::Target => "Target",
            VariableGroup::Filter => "Filter",
            VariableGroup::Frame => "Frame",
            VariableGroup::Session => "Session",
            VariableGroup::Time => "Time",
            VariableGroup::Moon => "Moon",
            VariableGroup::Weather => "Weather",
            VariableGroup::Observer => "Observer",
            VariableGroup::Equipment => "Equipment",
            VariableGroup::Exposure => "Exposure",
        }
    }
}

/// One entry in the catalog. Renders as a picker row.
#[derive(Debug, Clone)]
pub struct VariableEntry {
    /// The dotted name a user types inside `${...}`.
    pub name: &'static str,
    /// Human-readable description (one line, plain text).
    pub description: &'static str,
    /// Group used to bucket the variable in the picker.
    pub group: VariableGroup,
    /// Example rendered value, shown alongside the description so the user
    /// knows the shape of what they will get.
    pub example: &'static str,
    /// Whether the variable supports a numeric format spec (`.Nf` / `0N`).
    pub supports_format: bool,
    /// Reads the value for one render, or says why it has none.
    pub resolve: fn(&ExecutionContext, &EvaluationFrame) -> Result<VariableValue, &'static str>,
}

pub fn variable_catalog() -> &'static [VariableEntry] {
    CATALOG
}

static CATALOG: &[VariableEntry] = &[
    // Target
    VariableEntry {
        name: "target.name",
        description: "Name of the active target (e.g. \"M42\")",
        group: VariableGroup::Target,
        example: "M42",
        supports_format: false,
        resolve: |ctx, _| Ok(VariableValue::Str(target_name_or_untargeted(ctx))),
    },
    VariableEntry {
        name: "target.id",
        description: "Stable internal identifier of the active target",
        group: VariableGroup::Target,
        example: "tgt-7c3a",
        supports_format: false,
        resolve: |ctx, _| text(ctx.target_id.as_deref(), "no active target (id is set by TargetHeader)"),
    },
    VariableEntry {
        name: "target.ra",
        description: "Right ascension of the active target (hours)",
        group: VariableGroup::Target,
        example: "5.59",
        supports_format: true,
        resolve: |ctx, _| number(ctx.target_ra, "no active target RA"),
    },
    VariableEntry {
        name: "target.dec",
        description: "Declination of the active target (degrees)",
        group: VariableGroup::Target,
        example: "-5.39",
        supports_format: true,
        resolve: |ctx, _| number(ctx.target_dec, "no active target Dec"),
    },
    VariableEntry {
        name: "target.rotation",
        description: "Position-angle rotation for the target (degrees)",
        group: VariableGroup::Target,
        example: "45.0",
        supports_format: true,
        resolve: |ctx, _| number(ctx.target_rotation, "target has no rotation set"),
    },
    VariableEntry {
        name: "target.alt",
        description: "Current altitude of the target (degrees)",
        group: VariableGroup::Target,
        example: "42.7",
        supports_format: true,
        resolve: |ctx, _| number(ctx.calculate_altitude(), "altitude requires target RA/Dec and observer location"),
    },
    VariableEntry {
        name: "target.az",
        description: "Current azimuth of the target (degrees)",
        group: VariableGroup::Target,
        example: "138.2",
        supports_format: true,
        resolve: |ctx, _| number(ctx.target_alt_az().map(|(_, azimuth)| azimuth), "azimuth requires target RA/Dec and observer location"),
    },
    VariableEntry {
        name: "filter",
        description: "Currently selected filter name",
        group: VariableGroup::Filter,
        example: "Ha",
        supports_format: false,
        resolve: |ctx, _| Ok(VariableValue::Str(ctx.current_filter.as_deref().filter(|f| !f.is_empty()).unwrap_or(NO_FILTER_LABEL).to_string())),
    },
    VariableEntry {
        name: "filter.position",
        description: "Filter-wheel position (1-based)",
        group: VariableGroup::Filter,
        example: "3",
        supports_format: true,
        resolve: |ctx, frame| count(frame.filter_position.map(i64::from).or_else(|| ctx.current_filter_index.map(i64::from)), "filter position is unknown (no recent filter change)"),
    },
    // Frame counters
    VariableEntry {
        name: "frame",
        description: "Current frame number within the active burst",
        group: VariableGroup::Frame,
        example: "8",
        supports_format: true,
        resolve: |_, frame| count(frame.frame.map(i64::from), "frame number is only set inside an exposure burst"),
    },
    VariableEntry {
        name: "frame.total",
        description: "Total frames requested in the active burst",
        group: VariableGroup::Frame,
        example: "30",
        supports_format: true,
        resolve: |_, frame| count(frame.frame_total.map(i64::from), "frame total is only set inside an exposure burst"),
    },
    // Session
    VariableEntry {
        name: "session.id",
        description: "Unique identifier of the active imaging session",
        group: VariableGroup::Session,
        example: "5f9a-…-83b1",
        supports_format: false,
        resolve: |ctx, _| Ok(VariableValue::Str(ctx.run.identity.session_id.clone())),
    },
    VariableEntry {
        name: "session.date",
        description: "UTC date the session started (YYYY-MM-DD)",
        group: VariableGroup::Session,
        example: "2026-01-15",
        supports_format: false,
        resolve: |ctx, frame| Ok(utc_text(session_start(ctx, frame), "%Y-%m-%d")),
    },
    VariableEntry {
        name: "session.start",
        description: "ISO-8601 UTC timestamp when the session started",
        group: VariableGroup::Session,
        example: "2026-01-15T22:14:33Z",
        supports_format: false,
        resolve: |ctx, frame| Ok(utc_text(session_start(ctx, frame), "%Y-%m-%dT%H:%M:%SZ")),
    },
    // Time
    VariableEntry {
        name: "time.now",
        description: "Current UTC timestamp (ISO-8601)",
        group: VariableGroup::Time,
        example: "2026-01-15T22:47:12Z",
        supports_format: false,
        resolve: |ctx, frame| Ok(utc_text(now(ctx, frame), "%Y-%m-%dT%H:%M:%SZ")),
    },
    VariableEntry {
        name: "time.local",
        description: "Current local timestamp (ISO-8601 with offset)",
        group: VariableGroup::Time,
        example: "2026-01-15 17:47:12 -05:00",
        supports_format: false,
        resolve: |ctx, frame| Ok(local_text(now(ctx, frame), "%Y-%m-%d %H:%M:%S %:z")),
    },
    VariableEntry {
        name: "time.date",
        description: "Current UTC date (YYYY-MM-DD)",
        group: VariableGroup::Time,
        example: "2026-01-15",
        supports_format: false,
        resolve: |ctx, frame| Ok(utc_text(now(ctx, frame), "%Y-%m-%d")),
    },
    VariableEntry {
        name: "time.night",
        description: "Local date of the observing night (YYYY-MM-DD); after midnight it is still the evening's date",
        group: VariableGroup::Time,
        example: "2026-01-15",
        supports_format: false,
        resolve: |ctx, frame| Ok(night_text(now(ctx, frame))),
    },
    VariableEntry {
        name: "time.clock",
        description: "Current UTC time of day, file-name safe (HH-MM-SS)",
        group: VariableGroup::Time,
        example: "22-47-12",
        supports_format: false,
        resolve: |ctx, frame| Ok(utc_text(now(ctx, frame), "%H-%M-%S")),
    },
    VariableEntry {
        name: "time.local_clock",
        description: "Current local time of day (HH:MM)",
        group: VariableGroup::Time,
        example: "17:47",
        supports_format: false,
        resolve: |ctx, frame| Ok(local_text(now(ctx, frame), "%H:%M")),
    },
    // Moon
    VariableEntry {
        name: "moon.phase",
        description: "Moon illuminated fraction (0.0 – 1.0)",
        group: VariableGroup::Moon,
        example: "0.42",
        supports_format: true,
        resolve: |ctx, frame| number(Some(frame.moon_phase.unwrap_or_else(|| moon_illumination_percent(&now(ctx, frame)) / 100.0)), "moon phase requires a system clock"),
    },
    VariableEntry {
        name: "moon.separation",
        description: "Angular separation between the moon and the target (degrees)",
        group: VariableGroup::Moon,
        example: "67.3",
        supports_format: true,
        resolve: |ctx, _| number(ctx.calculate_moon_separation(), "moon separation requires target RA/Dec"),
    },
    // Weather
    VariableEntry {
        name: "weather.temp_c",
        description: "Ambient temperature (°C) from the active weather source",
        group: VariableGroup::Weather,
        example: "12.4",
        supports_format: true,
        resolve: |_, frame| number(frame.weather_temp_c, "no weather temperature available (configure a weather provider)"),
    },
    VariableEntry {
        name: "weather.humidity",
        description: "Relative humidity percentage (0 – 100)",
        group: VariableGroup::Weather,
        example: "67",
        supports_format: true,
        resolve: |_, frame| number(frame.weather_humidity, "no humidity reading available (configure a weather provider)"),
    },
    VariableEntry {
        name: "sqm",
        description: "Sky-quality reading (mag / arcsec²) from the active sensor",
        group: VariableGroup::Weather,
        example: "21.2",
        supports_format: true,
        resolve: |_, frame| number(frame.sqm, "no SQM reading available (configure a sky-brightness provider)"),
    },
    // Observer
    VariableEntry {
        name: "observer.name",
        description: "Observer name from app settings",
        group: VariableGroup::Observer,
        example: "Alice",
        supports_format: false,
        resolve: |ctx, _| text(ctx.run.identity.observer_name.as_deref(), "observer name is not set in app settings"),
    },
    VariableEntry {
        name: "observer.lat",
        description: "Observer latitude (degrees)",
        group: VariableGroup::Observer,
        example: "40.7128",
        supports_format: true,
        resolve: |ctx, _| number(ctx.run.rig.latitude, "observer latitude is unset"),
    },
    VariableEntry {
        name: "observer.lon",
        description: "Observer longitude (degrees)",
        group: VariableGroup::Observer,
        example: "-74.0060",
        supports_format: true,
        resolve: |ctx, _| number(ctx.run.rig.longitude, "observer longitude is unset"),
    },
    VariableEntry {
        name: "observer.elevation",
        description: "Observer elevation (meters)",
        group: VariableGroup::Observer,
        example: "150",
        supports_format: true,
        resolve: |ctx, _| number(ctx.run.identity.site_elevation_m, "observer elevation is unset"),
    },
    // Equipment
    VariableEntry {
        name: "equipment.camera",
        description: "Camera make + model from the active equipment profile",
        group: VariableGroup::Equipment,
        example: "ZWO ASI2600MM",
        supports_format: false,
        resolve: |ctx, _| text(camera_label(ctx).as_deref(), "no camera identification in profile"),
    },
    VariableEntry {
        name: "equipment.telescope",
        description: "Telescope name from the active equipment profile",
        group: VariableGroup::Equipment,
        example: "TS-Optics 130/910 APO",
        supports_format: false,
        resolve: |ctx, _| text(ctx.run.identity.telescope_name.as_deref(), "telescope name is unset in equipment profile"),
    },
    VariableEntry {
        name: "equipment.focal_length",
        description: "Telescope focal length (mm)",
        group: VariableGroup::Equipment,
        example: "910",
        supports_format: true,
        resolve: |ctx, _| number(ctx.run.identity.telescope_focal_length_mm, "telescope focal length is unset in equipment profile"),
    },
    VariableEntry {
        name: "equipment.aperture",
        description: "Telescope aperture (mm)",
        group: VariableGroup::Equipment,
        example: "130",
        supports_format: true,
        resolve: |ctx, _| number(ctx.run.identity.telescope_aperture_mm, "telescope aperture is unset in equipment profile"),
    },
    // Exposure
    VariableEntry {
        name: "exposure.duration",
        description: "Exposure duration of the active burst (seconds)",
        group: VariableGroup::Exposure,
        example: "180",
        supports_format: true,
        resolve: |_, frame| number(frame.exposure_duration_secs, "exposure duration is only set inside an exposure burst"),
    },
    VariableEntry {
        name: "exposure.gain",
        description: "Camera gain of the active burst",
        group: VariableGroup::Exposure,
        example: "100",
        supports_format: true,
        resolve: |_, frame| count(frame.exposure_gain.map(i64::from), "exposure gain is only set inside an exposure burst"),
    },
    VariableEntry {
        name: "exposure.offset",
        description: "Camera offset of the active burst",
        group: VariableGroup::Exposure,
        example: "10",
        supports_format: true,
        resolve: |_, frame| count(frame.exposure_offset.map(i64::from), "exposure offset is only set inside an exposure burst"),
    },
    VariableEntry {
        name: "exposure.binning",
        description: "Binning of the active burst (e.g. \"1x1\")",
        group: VariableGroup::Exposure,
        example: "1x1",
        supports_format: false,
        resolve: |_, frame| text(frame.exposure_binning.as_deref(), "exposure binning is only set inside an exposure burst"),
    },
    VariableEntry {
        name: "camera.temp_c",
        description: "Sensor temperature with the frame (°C); the cooler setpoint, else 0, when the camera reports none",
        group: VariableGroup::Equipment,
        example: "-10",
        supports_format: true,
        resolve: |ctx, frame| Ok(VariableValue::Float(frame.sensor_temp_c.or(ctx.set_temp_c).unwrap_or(0.0))),
    },
    VariableEntry {
        name: "exposure.temp_c",
        description: "Target cooler temperature (°C)",
        group: VariableGroup::Exposure,
        example: "-10",
        supports_format: true,
        resolve: |ctx, _| number(ctx.set_temp_c, "cooler set-point is unset (no CoolCamera in this run)"),
    },
    VariableEntry {
        name: "exposure.total",
        description: "Total burst integration time (minutes: duration_secs × count / 60)",
        group: VariableGroup::Exposure,
        example: "30",
        supports_format: true,
        resolve: |_, frame| match (frame.exposure_duration_secs, frame.frame_total) { (Some(duration), Some(count)) => Ok(VariableValue::Float(duration * f64::from(count) / 60.0)), _ => Err("exposure.total needs duration and frame count from the active burst") },
    },
    ];

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn catalog_names_are_unique() {
        let mut seen: std::collections::HashSet<&str> = std::collections::HashSet::new();
        for entry in variable_catalog() {
            assert!(
                seen.insert(entry.name),
                "duplicate variable name in catalog: {}",
                entry.name
            );
        }
    }

    const FIXTURE: &str = "interpolation_catalog/catalog.json";

    fn catalog_contract() -> serde_json::Value {
        let entries: Vec<serde_json::Value> = variable_catalog()
            .iter()
            .map(|entry| {
                serde_json::json!({
                    "name": entry.name,
                    "description": entry.description,
                    "group": entry.group.label().to_ascii_lowercase(),
                    "example": entry.example,
                    "supportsFormat": entry.supports_format,
                })
            })
            .collect();
        serde_json::json!({ "variables": entries })
    }

    /// The fixture the app's catalog is held to is this list: the same names,
    /// words, groups, examples and format support, in the same order.
    #[test]
    fn the_catalog_fixture_matches_the_catalog() {
        skotiq_wire_fixtures::pin_json(
            FIXTURE,
            &catalog_contract(),
            "the catalog changed; regenerate the fixture and update the app's catalog",
        );
    }
}
