//! The operator's frame-watch settings and the site's learned horizon. A run
//! reads them from its settings ([`crate::executor::RunConfig::frame_watch`]);
//! a plan saved before they moved there carries them in its metadata.

use serde::{Deserialize, Serialize};
use std::collections::HashMap;

/// Sequence-metadata key under which a plan saved before the setting moved to
/// the run's settings carries [`FrameWatchConfig`] as a JSON string.
pub const FRAME_WATCH_METADATA_KEY: &str = "frame_watch";

/// Fraction of the frame's shorter side a solved center may sit from the
/// target before the run recenters.
pub const DEFAULT_DRIFT_LIMIT_FRACTION: f64 = 0.10;

/// Half an arcminute, independent of camera pixel scale or field of view.
pub const DEFAULT_DRIFT_LIMIT_ARCSEC: f64 = 30.0;

/// How far either side of a learned obstruction point's azimuth the point
/// blocks the sky.
pub const LEARNED_AZIMUTH_HALF_WIDTH_DEG: f64 = 6.0;

/// How far above a learned obstruction point's altitude the point still
/// blocks the sky.
pub const LEARNED_ALTITUDE_MARGIN_DEG: f64 = 1.0;

/// Where an obstruction was seen: the target's altitude and azimuth on the
/// first frame that lost its stars to it.
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq)]
pub struct HorizonPoint {
    pub azimuth_deg: f64,
    pub altitude_deg: f64,
}

impl HorizonPoint {
    /// Whether this point blocks the sky at `altitude_deg`, `azimuth_deg`.
    pub fn blocks(&self, altitude_deg: f64, azimuth_deg: f64) -> bool {
        let mut delta = (azimuth_deg - self.azimuth_deg).rem_euclid(360.0);
        if delta > 180.0 {
            delta = 360.0 - delta;
        }
        delta <= LEARNED_AZIMUTH_HALF_WIDTH_DEG
            && altitude_deg <= self.altitude_deg + LEARNED_ALTITUDE_MARGIN_DEG
    }
}

/// What a run does once the frame watch confirms an obstruction. A
/// confirmation is a guess from star counts and one probe frame, so it only
/// tells the operator unless they chose to let it move the run on.
#[derive(Debug, Clone, Copy, Default, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum ObstructionAction {
    /// Tell the operator and keep imaging the target.
    #[default]
    Notify,
    /// Skip to the next target that is up and clear; end the night when
    /// none is.
    MoveOn,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(default)]
pub struct FrameWatchConfig {
    /// Angular threshold for new runs. Zero disables recentering. Missing
    /// values in older serialized plans retain the field-fraction setting.
    #[serde(default)]
    pub drift_limit_arcsec: Option<f64>,
    /// Keep the first solved light as the run's reference for each target.
    /// Older serialized plans retain their planned-coordinate reference.
    #[serde(default)]
    pub use_first_frame_reference: bool,
    /// With [`Self::use_first_frame_reference`], the first solved frame after
    /// an autofocus becomes the reference. The sweep runs unguided and moves
    /// the field; guiding then holds the new place, so drift is measured from
    /// there rather than recentering on the sweep's own move. Off by default.
    #[serde(default)]
    pub rebaseline_after_autofocus: bool,
    /// Legacy threshold for plans without an angular limit. Zero disables it.
    pub drift_limit_fraction: f64,
    /// How far a solved frame may sit from the reference, in percent of the
    /// frame's shorter side, before it stops counting as integration. Zero
    /// excludes every frame past the recenter limit. A frame a little off
    /// center still stacks: registration aligns it and the stack loses a
    /// strip at the edge, so the recenter limit (keeping the framing) and
    /// this one (keeping the data) answer different questions.
    #[serde(default)]
    pub exclude_offset_percent: f64,
    /// Whether a run looks for obstructions at all. Off unless the operator
    /// turns it on: a false positive must never end a night.
    pub obstruction_detection: bool,
    /// What a confirmed obstruction does to the run.
    pub obstruction_action: ObstructionAction,
    /// The obstruction points the app learned at this site.
    pub learned_horizon: Vec<HorizonPoint>,
}

impl Default for FrameWatchConfig {
    fn default() -> Self {
        Self {
            drift_limit_arcsec: Some(DEFAULT_DRIFT_LIMIT_ARCSEC),
            use_first_frame_reference: true,
            rebaseline_after_autofocus: false,
            drift_limit_fraction: DEFAULT_DRIFT_LIMIT_FRACTION,
            exclude_offset_percent: 0.0,
            obstruction_detection: false,
            obstruction_action: ObstructionAction::Notify,
            learned_horizon: Vec::new(),
        }
    }
}

impl FrameWatchConfig {
    /// The settings in `metadata`, or the defaults when the key is absent or
    /// does not parse (the reason is logged).
    #[cfg(test)]
    pub fn from_metadata(metadata: &HashMap<String, String>) -> Self {
        let Some(config) = Self::carried_by(metadata) else {
            return Self::default();
        };
        config
    }

    /// The settings a plan's `metadata` carries, if it carries readable ones.
    pub fn carried_by(metadata: &HashMap<String, String>) -> Option<Self> {
        let raw = metadata.get(FRAME_WATCH_METADATA_KEY)?;
        match serde_json::from_str::<Self>(raw) {
            Ok(config) => Some(config),
            Err(e) => {
                tracing::warn!(
                    "[FRAME_WATCH] The sequence's frame-watch settings could not be read ({e}); \
                     using the defaults (recenter past {:.0} arcsec, obstruction \
                     detection off, no learned horizon)",
                    DEFAULT_DRIFT_LIMIT_ARCSEC
                );
                None
            }
        }
    }

    /// The angular limit, or the old field-relative limit for a saved legacy plan.
    pub fn drift_limit_arcmin(&self, field_short_side_arcmin: Option<f64>) -> Option<f64> {
        let limit = match self.drift_limit_arcsec {
            Some(arcsec) => arcsec / 60.0,
            None => self.drift_limit_fraction * field_short_side_arcmin?,
        };
        (limit.is_finite() && limit > 0.0).then_some(limit)
    }

    /// How far off a frame may be and still count, arcminutes: `None` when
    /// [`Self::exclude_offset_percent`] is off, or the frame's field size is
    /// not known, and the recenter limit decides.
    pub fn exclude_limit_arcmin(&self, field_short_side_arcmin: Option<f64>) -> Option<f64> {
        let percent = self.exclude_offset_percent;
        if !(percent.is_finite() && percent > 0.0) {
            return None;
        }
        let limit = percent / 100.0 * field_short_side_arcmin?;
        (limit.is_finite() && limit > 0.0).then_some(limit)
    }

    /// The learned point that blocks `altitude_deg`, `azimuth_deg`, if any.
    pub fn learned_obstruction_at(
        &self,
        altitude_deg: f64,
        azimuth_deg: f64,
    ) -> Option<&HorizonPoint> {
        self.learned_horizon
            .iter()
            .find(|p| p.blocks(altitude_deg, azimuth_deg))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn absent_or_broken_metadata_gives_the_defaults() {
        let mut metadata = HashMap::new();
        assert_eq!(
            FrameWatchConfig::from_metadata(&metadata),
            FrameWatchConfig::default()
        );
        metadata.insert(
            FRAME_WATCH_METADATA_KEY.to_string(),
            "{not json".to_string(),
        );
        assert_eq!(
            FrameWatchConfig::from_metadata(&metadata),
            FrameWatchConfig::default()
        );
    }

    /// Owner 2026-11-17: obstruction detection guesses, so it is off unless
    /// the operator turns it on, and once on it only notifies unless they
    /// chose to let it move the run on.
    #[test]
    fn obstruction_detection_is_off_and_notify_only_by_default() {
        let config = FrameWatchConfig::default();
        assert!(!config.obstruction_detection);
        assert_eq!(config.obstruction_action, ObstructionAction::Notify);
        let on = HashMap::from([(
            FRAME_WATCH_METADATA_KEY.to_string(),
            r#"{"obstruction_detection":true}"#.to_string(),
        )]);
        assert_eq!(
            FrameWatchConfig::from_metadata(&on).obstruction_action,
            ObstructionAction::Notify
        );
        let move_on = HashMap::from([(
            FRAME_WATCH_METADATA_KEY.to_string(),
            r#"{"obstruction_detection":true,"obstruction_action":"move_on"}"#.to_string(),
        )]);
        assert_eq!(
            FrameWatchConfig::from_metadata(&move_on).obstruction_action,
            ObstructionAction::MoveOn
        );
    }

    #[test]
    fn legacy_metadata_retains_its_field_relative_limit() {
        let mut metadata = HashMap::new();
        metadata.insert(
            FRAME_WATCH_METADATA_KEY.to_string(),
            r#"{"drift_limit_fraction":0.15,"obstruction_detection":true,
                "learned_horizon":[{"azimuth_deg":286.2,"altitude_deg":65.2}]}"#
                .to_string(),
        );
        let config = FrameWatchConfig::from_metadata(&metadata);
        assert_eq!(config.drift_limit_fraction, 0.15);
        assert_eq!(config.drift_limit_arcsec, None);
        assert_eq!(config.drift_limit_arcmin(Some(40.0)), Some(6.0));
        assert_eq!(config.drift_limit_arcmin(None), None);
        assert_eq!(config.learned_horizon.len(), 1);
    }

    #[test]
    fn angular_metadata_does_not_depend_on_field_size() {
        let metadata = HashMap::from([(
            FRAME_WATCH_METADATA_KEY.to_string(),
            r#"{"drift_limit_arcsec":90,"obstruction_detection":false}"#.to_string(),
        )]);
        let config = FrameWatchConfig::from_metadata(&metadata);
        assert_eq!(config.drift_limit_arcmin(None), Some(1.5));
        assert_eq!(config.drift_limit_arcmin(Some(20.0)), Some(1.5));
        assert_eq!(config.drift_limit_arcmin(Some(120.0)), Some(1.5));
        assert!(!config.obstruction_detection);
        assert_eq!(config.obstruction_action, ObstructionAction::Notify);
        assert_eq!(
            FrameWatchConfig::default().drift_limit_arcmin(None),
            Some(0.5)
        );
    }

    #[test]
    fn disabled_or_invalid_angular_limit_never_falls_back_to_fraction() {
        for limit in [0.0, -1.0, f64::NAN, f64::INFINITY] {
            let config = FrameWatchConfig {
                drift_limit_arcsec: Some(limit),
                ..Default::default()
            };
            assert_eq!(config.drift_limit_arcmin(Some(40.0)), None);
        }
    }

    #[test]
    fn a_learned_point_blocks_a_small_patch_below_and_just_above_it() {
        let point = HorizonPoint {
            azimuth_deg: 286.2,
            altitude_deg: 65.2,
        };
        assert!(point.blocks(64.0, 286.0));
        assert!(point.blocks(66.0, 291.0));
        assert!(!point.blocks(67.0, 286.0));
        assert!(!point.blocks(60.0, 300.0));
        let north = HorizonPoint {
            azimuth_deg: 358.0,
            altitude_deg: 30.0,
        };
        assert!(north.blocks(20.0, 2.0), "the patch wraps through north");
    }
}
