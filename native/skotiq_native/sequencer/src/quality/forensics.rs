//! Frame-Failure Forensics: structured "why did this frame fail?"
//! classification.
//!
//! Image Grading decides Pass/Reject for a frame and names the check that
//! failed ("HFR 5.21 px exceeds absolute threshold 3.50 px"). The
//! user is left wondering whether that 5.21 px HFR is a one-off cloud
//! passage, a slow seeing degradation, a guiding failure, focus walking off,
//! or simply a satellite trail clipping the corner.
//!
//! This module produces a structured cause + evidence list every time a
//! frame is rejected. The classifier is heuristic — there is no ground truth
//! — so it reports `Unknown` when the evidence is weak rather than picking a
//! default category, which would mask the genuinely interesting cases.
//!
//! ## Classification overview
//!
//! Heuristics consult three buckets of data:
//!
//! 1. **The rejected frame's own metrics** — HFR, eccentricity, star count.
//!    These match against the absolute / baseline thresholds the grader
//!    already used.
//! 2. **Recent frame history** — `history` holds the last N frame
//!    outcomes (accepted or rejected) with metrics + timestamps. We look at
//!    HFR trajectory, the cluster of rejects, etc.
//! 3. **Environment snapshot** — sky brightness, cloud cover, wind speed,
//!    guide RMS, sensor temperature at the capture moment. Plus the
//!    delta-from-previous-snapshot for change-rate detection.
//!
//! The output is a `LikelyCause` plus an `evidence` list of human-readable
//! bullets the UI surfaces.

use serde::{Deserialize, Serialize};

use super::RejectReason;

/// Eight categories the classifier emits. Wire-stable string labels are
/// produced by [`LikelyCause::label`] so the Dart side can match against
/// canonical strings instead of relying on serde's variant names.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum LikelyCause {
    /// Sky brightness dropped + cloud cover spiked + several concurrent
    /// rejects.
    CloudPassage,
    /// HFR > 2× baseline AND last few frames also showed HFR creep — a
    /// transient seeing degradation, not a focus problem.
    SeeingSpike,
    /// Guide RMS > 2× recent median AT the capture instant.
    GuidingFailure,
    /// Wind > threshold and clustered rejects.
    WindGust,
    /// A satellite or aircraft trail. One trail does not move a frame's
    /// median HFR or eccentricity, the only per-frame metrics here, so the
    /// classifier does not emit it; stored verdicts can carry it.
    SatellitePass,
    /// Localized hot pixel / cosmic ray, often single-frame, no
    /// environmental change.
    HotPixelOrCosmic,
    /// Monotonic upward HFR trend across last 5-10 frames — focus has
    /// walked off, not a seeing transient.
    FocusDrift,
    /// Evidence is insufficient to pick a single cause. The raw metrics
    /// (and any partial signals) are still presented to the user.
    Unknown,
}

impl LikelyCause {
    /// Wire-stable label matching the snake_case serde rename — used as the
    /// DB-stored cause string and the canonical match key on the Dart side.
    pub fn label(self) -> &'static str {
        match self {
            LikelyCause::CloudPassage => "cloud_passage",
            LikelyCause::SeeingSpike => "seeing_spike",
            LikelyCause::GuidingFailure => "guiding_failure",
            LikelyCause::WindGust => "wind_gust",
            LikelyCause::SatellitePass => "satellite_pass",
            LikelyCause::HotPixelOrCosmic => "hot_pixel_or_cosmic",
            LikelyCause::FocusDrift => "focus_drift",
            LikelyCause::Unknown => "unknown",
        }
    }
}

/// Per-frame record kept in the rolling forensics history. Every
/// accepted or rejected frame contributes one entry; the oldest entry is
/// evicted when the buffer exceeds [`FORENSIC_HISTORY_LEN`].
#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct RecentFrameSample {
    /// Unix epoch seconds at capture completion. We use unix seconds (not
    /// `Instant`) so the buffer survives suspend/resume and serialises
    /// cleanly into checkpoints.
    pub unix_secs: f64,
    /// True if the frame passed grading.
    pub accepted: bool,
    pub hfr: Option<f64>,
    pub eccentricity: Option<f64>,
    pub star_count: Option<u32>,
    pub sky_brightness_mag: Option<f64>,
    pub cloud_cover_percent: Option<f64>,
    pub wind_kph: Option<f64>,
    pub guide_rms_arcsec: Option<f64>,
    pub sensor_temp_c: Option<f64>,
}

/// Maximum number of recent frames retained in the forensic history.
///
/// 10 is enough for the FocusDrift heuristic (which requires a trend over
/// 5-10 frames) without consuming significant memory.
pub const FORENSIC_HISTORY_LEN: usize = 10;

/// The weather safety's default wind limit (the app's
/// `WeatherSettings.maxWindSpeedKph`), the gust floor when no earlier frame
/// recorded the wind.
pub const WEATHER_SAFETY_DEFAULT_MAX_WIND_KPH: f64 = 30.0;

/// At or below this many detected stars a frame is treated as near-empty:
/// the field's stars were removed, not added to.
const NEAR_EMPTY_STAR_COUNT: u32 = 3;

/// Snapshot of environmental telemetry at the moment a frame was captured.
/// Threaded into [`analyze_rejection`] so the classifier can correlate the
/// reject with conditions.
#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct EnvironmentSnapshot {
    pub sky_brightness_mag: Option<f64>,
    pub cloud_cover_percent: Option<f64>,
    pub wind_kph: Option<f64>,
    pub guide_rms_arcsec: Option<f64>,
    pub sensor_temp_c: Option<f64>,
}

/// Inputs the classifier needs to render a verdict.
#[derive(Debug, Clone)]
pub struct ForensicInputs<'a> {
    /// The frames graded before the rejected one, oldest first. The rejected
    /// frame is never among them.
    pub history: &'a [RecentFrameSample],
    /// The rejected frame: its own metrics and the conditions at capture.
    pub current: RecentFrameSample,
    /// The run's HFR baseline (rolling median of its first accepted frames).
    /// `None` until the baseline locks.
    pub hfr_baseline: Option<f64>,
    /// The check that rejected the frame. Star-count rejects add weight to
    /// the cloud and hot-pixel readings.
    pub reason: RejectReason,
}

/// Forensic verdict — picked cause + supporting human-readable bullets.
#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct ForensicVerdict {
    /// `None` when the classifier could not muster a single best guess
    /// (mirrors `LikelyCause::Unknown` but surfaced as `None` so the UI
    /// can fall back to a neutral colour / wording).
    pub likely_cause: Option<LikelyCause>,
    /// Ordered list of evidence bullets. Empty when no environmental
    /// telemetry was available at all.
    pub evidence: Vec<String>,
}

/// Classify a rejection. See module docs for the heuristics; the order
/// below is deliberate (most-specific wins).
///
/// Reasoning:
///
/// * Cloud passage shows up with multiple correlated signals at once
///   (brightness drop, cloud spike, cluster of other rejects) so we check
///   it first — a missing-stars frame *during* a clear sky is a different
///   kind of bug.
/// * Guiding failure is the next most specific because RMS spikes are
///   precisely timed and unambiguous when present.
/// * FocusDrift requires a multi-frame trend so it ranks below
///   single-frame guiding failures (a transient guide RMS spike inside a
///   stable HFR trend is GuidingFailure, not FocusDrift).
/// * SeeingSpike fires when HFR is high AND nearby frames also showed
///   creep, but neither cloud cover nor guiding explained it.
/// * WindGust mirrors the cluster heuristic for cloud passages but keyed
///   on wind speed.
/// * HotPixelOrCosmic catches the single-frame isolated case with a low
///   star count and no HFR or eccentricity elevation. An isolated frame
///   with soft or elongated stars has no single cause in these metrics (a
///   gust, a guiding hiccup, a seeing moment): `Unknown`, with the isolation
///   as evidence.
/// * `Unknown` is the honest fallback — the analyzer must never
///   silently pick a default.
pub fn analyze_rejection(inputs: &ForensicInputs<'_>) -> ForensicVerdict {
    let mut evidence: Vec<String> = Vec::new();
    let env = &inputs.current.environment();
    let recent = inputs.history;
    let current = &inputs.current;

    // ----- Pre-compute some shared signals so each branch can reach
    // them without re-walking the history.
    let last_n_window_secs = 120.0; // "concurrent" rejects defined as <2min apart
    let nearby_rejects: usize = recent
        .iter()
        .filter(|s| !s.accepted && (current.unix_secs - s.unix_secs).abs() <= last_n_window_secs)
        .count();

    // How far the sky got brighter (a smaller mag/arcsec² number) and the
    // cloud cover rose, from the earliest frame in the history with a
    // reading to the rejected frame.
    let brightness_drop =
        change_to_current(recent, current, |s| s.sky_brightness_mag).map(|change| Change {
            amount: -change.amount,
            ..change
        });
    let cloud_spike_pct: Option<f64> =
        change_to_current(recent, current, |s| s.cloud_cover_percent).map(|c| c.amount);
    // The medians the rejected frame's guide RMS and wind are compared with.
    let prior_guide_rms_median = median_of_finite(
        recent
            .iter()
            .rev()
            .take(5)
            .filter_map(|s| s.guide_rms_arcsec),
    );
    let prior_wind_median =
        median_of_finite(recent.iter().rev().take(5).filter_map(|s| s.wind_kph));

    // 1) Cloud passage — sky brightness drop AND cloud cover spike, OR
    //    star-count-floor reject with concurrent cluster.
    let cloud_signals = {
        let mut score = 0;
        if let Some(drop) = brightness_drop {
            if drop.amount >= 0.5 {
                score += 1;
                evidence.push(format!(
                    "Sky brightness dropped {:.2} mag over {}",
                    drop.amount,
                    span_text(drop.over_secs)
                ));
            }
        }
        if let Some(spike) = cloud_spike_pct {
            if spike >= 30.0 {
                score += 1;
                evidence.push(format!(
                    "Cloud cover spiked from {:.0}% to {:.0}%",
                    env.cloud_cover_percent.unwrap_or(0.0) - spike,
                    env.cloud_cover_percent.unwrap_or(spike),
                ));
            }
        }
        if let Some(cc) = env.cloud_cover_percent {
            if cc >= 60.0 && score == 0 {
                // Absolute cover ceiling — still informative even if we
                // don't have a delta sample yet.
                evidence.push(format!("Cloud cover {:.0}% at capture", cc));
                score += 1;
            }
        }
        // Star-count floor + cluster is the strongest cloud signal short
        // of a sky-brightness telemetry stream.
        let star_floor_hint = inputs.reason.star_count_low() && nearby_rejects >= 2;
        if star_floor_hint {
            score += 1;
            evidence.push(format!(
                "{} other frames in same window also rejected",
                nearby_rejects
            ));
        }
        score
    };
    if cloud_signals >= 2 {
        return ForensicVerdict {
            likely_cause: Some(LikelyCause::CloudPassage),
            evidence,
        };
    }

    // 2) Guiding failure — rms at capture > 2× prior median.
    if let (Some(at_capture), Some(prior)) = (env.guide_rms_arcsec, prior_guide_rms_median) {
        if prior > 0.0 && at_capture >= prior * 2.0 && at_capture >= 1.0 {
            evidence.push(format!(
                "Guide RMS {:.2}\" at capture vs {:.2}\" recent median",
                at_capture, prior
            ));
            return ForensicVerdict {
                likely_cause: Some(LikelyCause::GuidingFailure),
                evidence,
            };
        }
    }

    // 3) Wind gust — wind > threshold + a small cluster of nearby
    //    rejects. Without a prior wind the gust floor is the weather
    //    safety's default wind limit.
    if let Some(wind) = env.wind_kph {
        let high_wind = match prior_wind_median {
            Some(prior) if prior > 0.0 => wind >= prior * 1.5 && wind >= 20.0,
            _ => wind >= WEATHER_SAFETY_DEFAULT_MAX_WIND_KPH,
        };
        if high_wind && nearby_rejects >= 2 {
            evidence.push(format!("Wind {:.0} km/h at capture", wind));
            if let Some(prior) = prior_wind_median {
                evidence.push(format!("Prior wind median {:.0} km/h", prior));
            }
            evidence.push(format!(
                "{} other frames in same window also rejected",
                nearby_rejects
            ));
            return ForensicVerdict {
                likely_cause: Some(LikelyCause::WindGust),
                evidence,
            };
        }
    }

    // 4) Focus drift — monotonic upward HFR trend across last 5-10
    //    frames. We require at least 4 successive non-decreasing HFR
    //    samples AND a meaningful total rise (>=15%) before naming this.
    if let Some(rise) = monotonic_hfr_rise(recent, current.hfr) {
        evidence.push(format!(
            "HFR trend up {:.0}% over last {} frames",
            rise.percent, rise.frames
        ));
        if let Some(baseline) = inputs.hfr_baseline {
            evidence.push(format!(
                "Baseline HFR {:.2} px, current {:.2} px",
                baseline,
                current.hfr.unwrap_or(0.0),
            ));
        }
        return ForensicVerdict {
            likely_cause: Some(LikelyCause::FocusDrift),
            evidence,
        };
    }

    // 5) Seeing spike — HFR > 2× baseline AND last 3 frames also showed
    //    HFR creep relative to baseline (but no monotonic drift, which
    //    would have been caught above). The "spike" framing distinguishes
    //    this from gradual focus drift.
    if let (Some(hfr), Some(baseline)) = (current.hfr, inputs.hfr_baseline) {
        if baseline > 0.0 && hfr >= baseline * 2.0 {
            let elevated_neighbours = recent
                .iter()
                .rev()
                .take(3)
                .filter_map(|s| s.hfr)
                .filter(|h| *h > baseline * 1.3)
                .count();
            if elevated_neighbours >= 1 {
                evidence.push(format!(
                    "HFR {:.2} px is {:.1}× baseline {:.2} px",
                    hfr,
                    hfr / baseline,
                    baseline
                ));
                evidence.push(format!(
                    "{} of last 3 frames also showed HFR > 1.3× baseline",
                    elevated_neighbours
                ));
                return ForensicVerdict {
                    likely_cause: Some(LikelyCause::SeeingSpike),
                    evidence,
                };
            }
        }
    }

    // 6) A frame with almost no stars. Satellites, aircraft, hot pixels and
    //    cosmic rays add detections; none of them removes a field's stars.
    //    What does is cloud or something in front of the optics (a tree, a
    //    dew-covered corrector, a cap).
    let near_empty = match current.star_count {
        Some(count) => count <= NEAR_EMPTY_STAR_COUNT,
        None => inputs.reason == RejectReason::NoStars,
    };
    if near_empty {
        evidence.push(match current.star_count {
            Some(count) => format!("Only {count} stars detected"),
            None => "No stars detected".to_string(),
        });
        evidence.push(
            "Too few stars for a satellite or hot pixel; cloud or something blocking the \
             optics removes them"
                .to_string(),
        );
        if nearby_rejects >= 2 {
            evidence.push(format!(
                "{} other frames in same window also rejected",
                nearby_rejects
            ));
        }
        return ForensicVerdict {
            likely_cause: Some(LikelyCause::CloudPassage),
            evidence,
        };
    }

    // 7) Single-frame isolated reject. Isolated means good frames around
    //    it; a run's first frames have nothing to compare with.
    let nearby_bad = recent.iter().rev().take(3).filter(|s| !s.accepted).count();
    let has_good_neighbours = recent.iter().rev().take(3).any(|s| s.accepted);
    if nearby_bad == 0 && has_good_neighbours {
        // Look at the rejected frame's own metrics to decide the flavour.
        let hfr_elevated = match (current.hfr, inputs.hfr_baseline) {
            (Some(hfr), Some(baseline)) if baseline > 0.0 => hfr >= baseline * 1.5,
            (Some(hfr), None) => hfr >= 4.0,
            _ => false,
        };
        let ecc_elevated = current.eccentricity.map(|e| e >= 0.7).unwrap_or(false);
        if hfr_elevated || ecc_elevated {
            evidence.push("Isolated rejection — no nearby frames bad".to_string());
            if let Some(h) = current.hfr {
                evidence.push(format!("HFR {:.2} px on this frame only", h));
            }
            if let Some(e) = current.eccentricity {
                evidence.push(format!("Eccentricity {:.2}", e));
            }
            return ForensicVerdict {
                likely_cause: Some(LikelyCause::Unknown),
                evidence,
            };
        }
        // Star-count below floor with no HFR elevation is the classical
        // hot-pixel / cosmic signature (the detector got fooled by
        // localised bright spots and missed the field stars).
        if inputs.reason.star_count_low() && !hfr_elevated && !ecc_elevated {
            evidence
                .push("Isolated rejection — star count low without HFR/ecc elevation".to_string());
            if let Some(c) = current.star_count {
                evidence.push(format!("Detected stars: {}", c));
            }
            return ForensicVerdict {
                likely_cause: Some(LikelyCause::HotPixelOrCosmic),
                evidence,
            };
        }
    }

    // 8) Unknown — emit raw metrics so the user still has *something* to
    //    look at instead of a blank panel.
    if let Some(h) = current.hfr {
        evidence.push(format!("HFR {:.2} px", h));
    }
    if let Some(e) = current.eccentricity {
        evidence.push(format!("Eccentricity {:.2}", e));
    }
    if let Some(s) = current.star_count {
        evidence.push(format!("Star count: {}", s));
    }
    if env.is_empty() && evidence.is_empty() {
        evidence.push("No environmental telemetry available at capture time".to_string());
    }
    ForensicVerdict {
        likely_cause: Some(LikelyCause::Unknown),
        evidence,
    }
}

impl RecentFrameSample {
    /// A graded frame with its metrics and the conditions it was taken in.
    pub fn taken(
        unix_secs: f64,
        accepted: bool,
        hfr: Option<f64>,
        eccentricity: Option<f64>,
        star_count: Option<u32>,
        environment: &EnvironmentSnapshot,
    ) -> Self {
        Self {
            unix_secs,
            accepted,
            hfr,
            eccentricity,
            star_count,
            sky_brightness_mag: environment.sky_brightness_mag,
            cloud_cover_percent: environment.cloud_cover_percent,
            wind_kph: environment.wind_kph,
            guide_rms_arcsec: environment.guide_rms_arcsec,
            sensor_temp_c: environment.sensor_temp_c,
        }
    }

    /// The conditions this frame was taken in.
    pub fn environment(&self) -> EnvironmentSnapshot {
        EnvironmentSnapshot {
            sky_brightness_mag: self.sky_brightness_mag,
            cloud_cover_percent: self.cloud_cover_percent,
            wind_kph: self.wind_kph,
            guide_rms_arcsec: self.guide_rms_arcsec,
            sensor_temp_c: self.sensor_temp_c,
        }
    }
}

impl EnvironmentSnapshot {
    /// True when no field is populated. Used to differentiate the
    /// "telemetry channels down" case from the "telemetry present but
    /// uninformative" case.
    pub fn is_empty(&self) -> bool {
        self.sky_brightness_mag.is_none()
            && self.cloud_cover_percent.is_none()
            && self.wind_kph.is_none()
            && self.guide_rms_arcsec.is_none()
            && self.sensor_temp_c.is_none()
    }
}

/// `current`'s reading minus the earliest reading in `history`, and the time
/// between the two frames, or `None` when either has no reading.
///
/// The earliest reading is taken however old it is (the history is
/// [`FORENSIC_HISTORY_LEN`] frames): a slow-onset cloud passage looks like
/// "30s ago we were at 21.2 mag, now we're at 20.5" just as much as
/// "3 minutes ago we were at 21.2".
fn change_to_current(
    history: &[RecentFrameSample],
    current: &RecentFrameSample,
    extract: impl Fn(&RecentFrameSample) -> Option<f64>,
) -> Option<Change> {
    let now = extract(current)?;
    let (earliest, value) = history
        .iter()
        .find_map(|s| extract(s).map(|value| (s, value)))?;
    Some(Change {
        amount: now - value,
        over_secs: current.unix_secs - earliest.unix_secs,
    })
}

/// A metric's change between two frames and the time between them.
#[derive(Debug, Clone, Copy)]
struct Change {
    amount: f64,
    over_secs: f64,
}

/// "45 s" under two minutes, whole minutes above.
fn span_text(secs: f64) -> String {
    let secs = secs.max(0.0);
    if secs < 120.0 {
        format!("{secs:.0} s")
    } else {
        format!("{:.0} min", secs / 60.0)
    }
}

/// Compute a simple median over an iterator of finite f64 values. Used
/// for guide-RMS and wind baseline computations.
fn median_of_finite<I: IntoIterator<Item = f64>>(iter: I) -> Option<f64> {
    let mut values: Vec<f64> = iter.into_iter().filter(|v| v.is_finite()).collect();
    if values.is_empty() {
        return None;
    }
    values.sort_by(|a, b| a.partial_cmp(b).expect("finite values sort cleanly"));
    let n = values.len();
    if n % 2 == 1 {
        Some(values[n / 2])
    } else {
        Some((values[n / 2 - 1] + values[n / 2]) / 2.0)
    }
}

/// Output of [`monotonic_hfr_rise`] — captures the rise percentage and
/// the number of frames it spans.
#[derive(Debug, Clone, Copy)]
struct HfrRise {
    percent: f64,
    frames: usize,
}

/// Detect a *progressively* climbing HFR trend over the trailing 5-10
/// frames including the current one. Returns `Some(...)` only when:
///
/// * The run length is at least 4 frames.
/// * The aggregate rise is >= 15 %.
/// * Each adjacent pair is *strictly* increasing (with a tiny 1 %
///   tolerance for measurement noise) — a flat-then-spike pattern does
///   NOT qualify; that signature is `SeeingSpike`. A satellite trail
///   spike on top of a stable HFR baseline is not `FocusDrift` either.
fn monotonic_hfr_rise(recent: &[RecentFrameSample], current_hfr: Option<f64>) -> Option<HfrRise> {
    // Build the timeline of HFR values for analysis. Include current
    // frame at the tail.
    let mut series: Vec<f64> = recent.iter().filter_map(|s| s.hfr).collect();
    if let Some(c) = current_hfr {
        series.push(c);
    }
    if series.len() < 5 {
        return None;
    }
    // Walk backwards counting STRICTLY increasing pairs. The 1.01
    // multiplier requires each new frame to be at least 1 % above its
    // predecessor — this kills the flat-then-spike pattern that would
    // otherwise be mis-classified as drift.
    let mut run = 1usize;
    for i in (1..series.len()).rev() {
        if series[i] > series[i - 1] * 1.01 {
            run += 1;
        } else {
            break;
        }
    }
    if run < 4 {
        return None;
    }
    let start_idx = series.len() - run;
    let start = series[start_idx];
    let end = *series.last()?;
    if start <= 0.0 {
        return None;
    }
    let rise_pct = (end / start - 1.0) * 100.0;
    if rise_pct < 15.0 {
        return None;
    }
    Some(HfrRise {
        percent: rise_pct,
        frames: run,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    /// `test_fixtures/wire_words/likely_causes.json`: every cause's stored
    /// label, which the app reads back from `frame_forensics.likely_cause`.
    /// Regenerate with
    /// `SKOTIQ_WRITE_FIXTURES=1 cargo test -p skotiq_sequencer likely_causes_fixture`.
    #[test]
    fn likely_causes_fixture() {
        let causes = [
            LikelyCause::CloudPassage,
            LikelyCause::SeeingSpike,
            LikelyCause::GuidingFailure,
            LikelyCause::WindGust,
            LikelyCause::SatellitePass,
            LikelyCause::HotPixelOrCosmic,
            LikelyCause::FocusDrift,
            LikelyCause::Unknown,
        ];
        skotiq_wire_fixtures::assert_lists_every_variant!(
            causes,
            [
                LikelyCause::CloudPassage,
                LikelyCause::SeeingSpike,
                LikelyCause::GuidingFailure,
                LikelyCause::WindGust,
                LikelyCause::SatellitePass,
                LikelyCause::HotPixelOrCosmic,
                LikelyCause::FocusDrift,
                LikelyCause::Unknown,
            ]
        );
        let labels: Vec<&str> = causes
            .iter()
            .map(|cause| {
                assert_eq!(
                    serde_json::to_value(cause).unwrap(),
                    serde_json::json!(cause.label()),
                    "the serde form is the label"
                );
                cause.label()
            })
            .collect();
        skotiq_wire_fixtures::pin_json(
            "wire_words/likely_causes.json",
            &serde_json::json!(labels),
            "a likely cause's label changed; regenerate the fixture and update the app",
        );
    }

    fn sample(unix: f64, accepted: bool) -> RecentFrameSample {
        RecentFrameSample {
            unix_secs: unix,
            accepted,
            ..Default::default()
        }
    }

    /// The rejected frame, taken at 1_700_000_000.
    fn frame(
        hfr: Option<f64>,
        eccentricity: Option<f64>,
        star_count: Option<u32>,
        environment: EnvironmentSnapshot,
    ) -> RecentFrameSample {
        RecentFrameSample::taken(
            1_700_000_000.0,
            false,
            hfr,
            eccentricity,
            star_count,
            &environment,
        )
    }

    fn with_hfr(mut s: RecentFrameSample, hfr: f64) -> RecentFrameSample {
        s.hfr = Some(hfr);
        s
    }

    // Cloud passage:
    // 9 rejects between 02:30 and 02:42, sky brightness drop of 0.7 mag
    // in 30s, cloud cover spike from 12% to 78%, 8 other frames in the
    // same window also rejected.
    #[test]
    fn cloud_passage_full_signature_classifies_correctly() {
        let now = 1_700_000_000.0;
        let history: Vec<RecentFrameSample> = (0..9)
            .map(|i| {
                let mut s = sample(now - 600.0 + i as f64 * 60.0, false);
                s.sky_brightness_mag = Some(if i < 4 { 21.2 } else { 20.5 });
                s.cloud_cover_percent = Some(if i < 4 { 12.0 } else { 78.0 });
                s
            })
            .collect();

        let inputs = ForensicInputs {
            history: &history,
            current: frame(
                None,
                None,
                Some(15),
                EnvironmentSnapshot {
                    sky_brightness_mag: Some(20.5),
                    cloud_cover_percent: Some(78.0),
                    ..Default::default()
                },
            ),
            hfr_baseline: Some(2.5),
            reason: RejectReason::StarCountBelowMinimum {
                count: 15,
                minimum: 80,
            },
        };

        let verdict = analyze_rejection(&inputs);
        assert_eq!(verdict.likely_cause, Some(LikelyCause::CloudPassage));
        let evidence = verdict.evidence.join("|").to_lowercase();
        assert!(
            evidence.contains("sky brightness"),
            "expected brightness-drop bullet, got: {}",
            evidence
        );
    }

    #[test]
    fn guiding_failure_when_rms_spikes_above_recent_median() {
        let now = 1_700_000_000.0;
        let mut recent = Vec::new();
        // 5 prior frames with RMS ~0.6"
        for i in 0..5 {
            let mut s = sample(now - 300.0 + i as f64 * 60.0, true);
            s.guide_rms_arcsec = Some(0.6);
            recent.push(s);
        }
        let inputs = ForensicInputs {
            history: &recent,
            current: frame(
                Some(3.0),
                None,
                None,
                EnvironmentSnapshot {
                    guide_rms_arcsec: Some(2.5),
                    ..Default::default()
                },
            ),
            hfr_baseline: Some(2.5),
            reason: RejectReason::HfrAboveLimit {
                hfr: 3.0,
                limit: 2.5,
            },
        };
        let verdict = analyze_rejection(&inputs);
        assert_eq!(verdict.likely_cause, Some(LikelyCause::GuidingFailure));
        assert!(verdict
            .evidence
            .iter()
            .any(|e| e.to_lowercase().contains("guide rms")));
    }

    #[test]
    fn focus_drift_detected_with_monotonic_hfr_trend() {
        let now = 1_700_000_000.0;
        // Build 6 frames with steadily climbing HFR: 2.0 -> 2.6
        let recent: Vec<RecentFrameSample> = (0..6)
            .map(|i| {
                with_hfr(
                    sample(now - 300.0 + i as f64 * 60.0, i < 3),
                    2.0 + i as f64 * 0.12,
                )
            })
            .collect();
        let inputs = ForensicInputs {
            history: &recent,
            current: frame(Some(2.8), None, None, EnvironmentSnapshot::default()),
            hfr_baseline: Some(2.0),
            reason: RejectReason::HfrAboveBaseline {
                hfr: 2.8,
                baseline: 2.0,
                percent: 25.0,
                limit: 2.5,
            },
        };
        let verdict = analyze_rejection(&inputs);
        assert_eq!(verdict.likely_cause, Some(LikelyCause::FocusDrift));
        assert!(verdict.evidence.iter().any(|e| e.contains("HFR trend")));
    }

    #[test]
    fn seeing_spike_when_hfr_double_baseline_and_neighbours_elevated() {
        let now = 1_700_000_000.0;
        let recent: Vec<RecentFrameSample> = (0..5)
            .map(|i| {
                let mut s = sample(now - 240.0 + i as f64 * 60.0, true);
                // Last three frames flirt with 1.3× baseline (2.6 px on
                // baseline 2.0).
                s.hfr = Some(if i >= 2 { 2.7 } else { 2.1 });
                s
            })
            .collect();
        let inputs = ForensicInputs {
            history: &recent,
            current: frame(Some(4.2), None, None, EnvironmentSnapshot::default()),
            hfr_baseline: Some(2.0),
            reason: RejectReason::HfrAboveLimit {
                hfr: 4.2,
                limit: 3.5,
            },
        };
        let verdict = analyze_rejection(&inputs);
        assert_eq!(verdict.likely_cause, Some(LikelyCause::SeeingSpike));
    }

    #[test]
    fn wind_gust_classification_requires_cluster() {
        let now = 1_700_000_000.0;
        let mut recent: Vec<RecentFrameSample> = Vec::new();
        // Calm frames, then two rejects in the last minute as the wind
        // picked up.
        for i in 0..3 {
            let mut s = sample(now - 150.0 + i as f64 * 30.0, true);
            s.wind_kph = Some(8.0);
            recent.push(s);
        }
        for (ago, wind) in [(60.0, 36.0), (30.0, 40.0)] {
            let mut bad = sample(now - ago, false);
            bad.wind_kph = Some(wind);
            recent.push(bad);
        }
        let inputs = ForensicInputs {
            history: &recent,
            current: frame(
                Some(5.0),
                None,
                None,
                EnvironmentSnapshot {
                    wind_kph: Some(48.0),
                    ..Default::default()
                },
            ),
            hfr_baseline: Some(2.5),
            reason: RejectReason::HfrAboveLimit {
                hfr: 5.0,
                limit: 3.5,
            },
        };
        let verdict = analyze_rejection(&inputs);
        assert_eq!(verdict.likely_cause, Some(LikelyCause::WindGust));
    }

    // The rig called one soft, elongated frame among good ones a satellite
    // pass, with nothing in the evidence about a trail.
    #[test]
    fn an_isolated_soft_or_elongated_frame_is_not_called_a_satellite_pass() {
        let now = 1_700_000_000.0;
        let recent: Vec<RecentFrameSample> = (0..4)
            .map(|i| with_hfr(sample(now - 240.0 + i as f64 * 60.0, true), 2.0))
            .collect();
        let inputs = ForensicInputs {
            history: &recent,
            current: frame(
                Some(3.8),
                Some(0.75),
                Some(120),
                EnvironmentSnapshot::default(),
            ),
            hfr_baseline: Some(2.0),
            reason: RejectReason::Eccentricity {
                eccentricity: 0.75,
                limit: 0.6,
            },
        };
        let verdict = analyze_rejection(&inputs);
        assert_eq!(verdict.likely_cause, Some(LikelyCause::Unknown));
        assert!(verdict
            .evidence
            .iter()
            .any(|e| e.to_lowercase().contains("isolated")));
    }

    #[test]
    fn hot_pixel_or_cosmic_when_isolated_low_stars_no_hfr_elevation() {
        let now = 1_700_000_000.0;
        let recent: Vec<RecentFrameSample> = (0..4)
            .map(|i| with_hfr(sample(now - 240.0 + i as f64 * 60.0, true), 2.0))
            .collect();
        let inputs = ForensicInputs {
            history: &recent,
            current: frame(
                Some(2.1),
                Some(0.3),
                Some(8),
                EnvironmentSnapshot::default(),
            ),
            hfr_baseline: Some(2.0),
            reason: RejectReason::StarCountBelowMinimum {
                count: 8,
                minimum: 30,
            },
        };
        let verdict = analyze_rejection(&inputs);
        assert_eq!(verdict.likely_cause, Some(LikelyCause::HotPixelOrCosmic));
    }

    /// The rig's first frame of 2026-11-08: a clouded sky, 2 stars where
    /// there are hundreds, and no earlier frames. It was called a hot pixel.
    #[test]
    fn a_first_frame_with_almost_no_stars_is_cloud_or_obstruction() {
        let inputs = ForensicInputs {
            history: &[],
            current: frame(None, None, Some(2), EnvironmentSnapshot::default()),
            hfr_baseline: None,
            reason: RejectReason::StarCountBelowMinimum {
                count: 2,
                minimum: 10,
            },
        };
        let verdict = analyze_rejection(&inputs);
        assert_eq!(verdict.likely_cause, Some(LikelyCause::CloudPassage));
        assert!(verdict.evidence.iter().any(|e| e.contains("Only 2 stars")));
    }

    #[test]
    fn a_frame_with_no_stars_is_cloud_or_obstruction_even_among_good_frames() {
        let now = 1_700_000_000.0;
        let recent: Vec<RecentFrameSample> = (0..4)
            .map(|i| with_hfr(sample(now - 240.0 + i as f64 * 60.0, true), 2.0))
            .collect();
        let inputs = ForensicInputs {
            history: &recent,
            current: frame(None, None, None, EnvironmentSnapshot::default()),
            hfr_baseline: Some(2.0),
            reason: RejectReason::NoStars,
        };
        let verdict = analyze_rejection(&inputs);
        assert_eq!(verdict.likely_cause, Some(LikelyCause::CloudPassage));
    }

    #[test]
    fn unknown_when_signals_too_weak() {
        let inputs = ForensicInputs {
            history: &[],
            current: frame(
                Some(2.6),
                Some(0.4),
                Some(60),
                EnvironmentSnapshot::default(),
            ),
            hfr_baseline: Some(2.0),
            reason: RejectReason::HfrAboveLimit {
                hfr: 2.6,
                limit: 2.5,
            },
        };
        let verdict = analyze_rejection(&inputs);
        assert_eq!(verdict.likely_cause, Some(LikelyCause::Unknown));
        // Must still surface the raw metric bullets — never a blank.
        assert!(!verdict.evidence.is_empty());
    }

    #[test]
    fn unknown_fallback_records_no_telemetry_bullet_when_truly_empty() {
        let inputs = ForensicInputs {
            history: &[],
            current: frame(None, None, None, EnvironmentSnapshot::default()),
            hfr_baseline: None,
            reason: RejectReason::HfrAboveLimit {
                hfr: 3.0,
                limit: 2.5,
            },
        };
        let verdict = analyze_rejection(&inputs);
        assert_eq!(verdict.likely_cause, Some(LikelyCause::Unknown));
        assert!(verdict
            .evidence
            .iter()
            .any(|e| e.to_lowercase().contains("no environmental telemetry")));
    }

    #[test]
    fn likely_cause_labels_are_wire_stable_snake_case() {
        // Every variant must have a deterministic label — the Dart side
        // matches against these strings.
        assert_eq!(LikelyCause::CloudPassage.label(), "cloud_passage");
        assert_eq!(LikelyCause::SeeingSpike.label(), "seeing_spike");
        assert_eq!(LikelyCause::GuidingFailure.label(), "guiding_failure");
        assert_eq!(LikelyCause::WindGust.label(), "wind_gust");
        assert_eq!(LikelyCause::SatellitePass.label(), "satellite_pass");
        assert_eq!(LikelyCause::HotPixelOrCosmic.label(), "hot_pixel_or_cosmic");
        assert_eq!(LikelyCause::FocusDrift.label(), "focus_drift");
        assert_eq!(LikelyCause::Unknown.label(), "unknown");
    }

    #[test]
    fn cloud_signals_dont_misfire_on_stable_clear_skies() {
        // Sanity check: stable clear skies + isolated reject must NOT
        // be classified as CloudPassage.
        let now = 1_700_000_000.0;
        let recent: Vec<RecentFrameSample> = (0..5)
            .map(|i| {
                let mut s = sample(now - 240.0 + i as f64 * 60.0, true);
                s.sky_brightness_mag = Some(21.4);
                s.cloud_cover_percent = Some(5.0);
                s.hfr = Some(2.0);
                s
            })
            .collect();
        let inputs = ForensicInputs {
            history: &recent,
            current: frame(
                Some(3.7),
                Some(0.65),
                Some(110),
                EnvironmentSnapshot {
                    sky_brightness_mag: Some(21.4),
                    cloud_cover_percent: Some(6.0),
                    ..Default::default()
                },
            ),
            hfr_baseline: Some(2.0),
            reason: RejectReason::Eccentricity {
                eccentricity: 0.65,
                limit: 0.6,
            },
        };
        let verdict = analyze_rejection(&inputs);
        assert_ne!(verdict.likely_cause, Some(LikelyCause::CloudPassage));
    }

    /// Grading classifies a frame against the history before the frame joins
    /// it, so the rejected frame's own sky is the end of every change.
    #[test]
    fn the_rejected_frames_own_sky_ends_the_brightness_and_cloud_change() {
        let now = 1_700_000_000.0;
        let history: Vec<RecentFrameSample> = (0..5)
            .map(|i| {
                let mut s = sample(now - 300.0 + i as f64 * 60.0, true);
                s.sky_brightness_mag = Some(21.2);
                s.cloud_cover_percent = Some(12.0);
                s
            })
            .collect();
        let inputs = ForensicInputs {
            history: &history,
            current: frame(
                None,
                None,
                Some(15),
                EnvironmentSnapshot {
                    sky_brightness_mag: Some(20.5),
                    cloud_cover_percent: Some(78.0),
                    ..Default::default()
                },
            ),
            hfr_baseline: Some(2.5),
            reason: RejectReason::StarCountBelowMinimum {
                count: 15,
                minimum: 80,
            },
        };
        let verdict = analyze_rejection(&inputs);
        assert_eq!(verdict.likely_cause, Some(LikelyCause::CloudPassage));
        assert!(
            verdict
                .evidence
                .iter()
                .any(|e| e.contains("Cloud cover spiked from 12% to 78%")),
            "{:?}",
            verdict.evidence
        );
    }

    #[test]
    fn the_gust_floor_is_the_weather_safetys_default_wind_limit() {
        let dart = std::fs::read_to_string(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../../packages/skotiq_core/lib/src/models/weather/weather_settings.dart"
        ))
        .expect("the app's weather settings model");
        assert!(
            dart.contains(&format!(
                "@Default({WEATHER_SAFETY_DEFAULT_MAX_WIND_KPH:.1}) double maxWindSpeedKph"
            )),
            "the app's default maxWindSpeedKph changed; update WEATHER_SAFETY_DEFAULT_MAX_WIND_KPH"
        );
    }

    /// The brightness bullet names the time the change was measured over,
    /// not a fixed window.
    #[test]
    fn the_brightness_evidence_names_the_span_it_was_measured_over() {
        let now = 1_700_000_000.0;
        let history: Vec<RecentFrameSample> = (0..5)
            .map(|i| {
                let mut s = sample(now - 300.0 + i as f64 * 60.0, true);
                s.sky_brightness_mag = Some(21.2);
                s.cloud_cover_percent = Some(12.0);
                s
            })
            .collect();
        let verdict = analyze_rejection(&ForensicInputs {
            history: &history,
            current: frame(
                None,
                None,
                Some(15),
                EnvironmentSnapshot {
                    sky_brightness_mag: Some(20.5),
                    cloud_cover_percent: Some(78.0),
                    ..Default::default()
                },
            ),
            hfr_baseline: Some(2.5),
            reason: RejectReason::StarCountBelowMinimum {
                count: 15,
                minimum: 80,
            },
        });
        assert!(
            verdict
                .evidence
                .contains(&"Sky brightness dropped 0.70 mag over 5 min".to_string()),
            "{:?}",
            verdict.evidence
        );
    }
}
