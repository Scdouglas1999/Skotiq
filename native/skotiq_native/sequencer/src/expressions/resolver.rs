//! Resolver — turns parsed [`TemplatePart`]s into a rendered string by
//! consulting an [`ExecutionContext`] and a per-call [`EvaluationFrame`].
//!
//! Each variable's value comes from its catalog entry's `resolve`; this
//! module looks the name up, applies the format spec and joins the parts.

use super::catalog::variable_catalog;
use super::errors::InterpolationError;
use super::parser::{parse_template, TemplatePart};
use crate::node::context::ExecutionContext;
use chrono::{DateTime, FixedOffset, NaiveDate, Offset, TimeZone, Utc};

/// Synthetic filter label for rigs with no filter wheel.
///
/// Deliberately NOT "L": a missing filter on a
/// narrowband/RGB capture must not be recorded as luminance.
pub(crate) const NO_FILTER_LABEL: &str = "nofilter";

/// Synthetic target label for a run with no TargetHeader in scope.
///
/// A frame from a run with no target is saved under this label rather than
/// refused.
pub(crate) const NO_TARGET_LABEL: &str = "untargeted";

/// Per-call values that vary frame-to-frame inside a single
/// [`ExecutionContext`]. Built fresh for each call site (e.g. once per frame
/// in `expose.rs`).
///
/// `frame` and `frame_total` are `None` for call sites that aren't inside an
/// exposure (e.g. a notification at the end of a target group). The variable
/// resolver returns [`InterpolationError::Unresolvable`] when a template
/// references a frame field outside an exposure burst, surfacing the bug
/// instead of silently substituting `"0"`.
#[derive(Debug, Clone, Default)]
pub struct EvaluationFrame {
    /// 1-based frame index within the current burst.
    pub frame: Option<u32>,
    /// Total frames in the current burst.
    pub frame_total: Option<u32>,
    pub exposure_duration_secs: Option<f64>,
    pub exposure_gain: Option<i32>,
    pub exposure_offset: Option<i32>,
    /// Binning string ("1x1", "2x2", ...).
    pub exposure_binning: Option<String>,
    /// 1-based filter wheel position.
    pub filter_position: Option<i32>,
    /// Session start (used by `session.start`/`session.date` so the value is
    /// stable across calls within one run).
    pub session_start: Option<DateTime<Utc>>,
    /// Now-clock override (tests inject a deterministic timestamp;
    /// production leaves this `None` so `time.now` reads the wall clock).
    pub now_override: Option<DateTime<Utc>>,
    /// Moon illumination fraction (0.0 – 1.0).
    pub moon_phase: Option<f64>,
    /// Ambient temperature (°C).
    pub weather_temp_c: Option<f64>,
    /// Relative humidity (%).
    pub weather_humidity: Option<f64>,
    /// Sky-quality measurement (mag/arcsec²).
    pub sqm: Option<f64>,
    /// Sensor temperature (°C) the camera reported with the frame.
    pub sensor_temp_c: Option<f64>,
}

impl EvaluationFrame {
    pub fn empty() -> Self {
        Self::default()
    }
}

/// One resolved variable value. Carries enough type information that the
/// format-spec evaluator can apply the right rules.
#[derive(Debug, Clone)]
pub enum VariableValue {
    Str(String),
    Int(i64),
    Float(f64),
}

pub fn interpolate(
    template: &str,
    ctx: &ExecutionContext,
    frame: &EvaluationFrame,
) -> Result<String, InterpolationError> {
    interpolate_with(template, ctx, frame, |value| value)
}

/// [`interpolate`] with every rendered variable passed through `value_text`
/// before it lands in the result, so a save path can keep a value inside its
/// own path segment.
pub fn interpolate_with(
    template: &str,
    ctx: &ExecutionContext,
    frame: &EvaluationFrame,
    value_text: impl Fn(String) -> String,
) -> Result<String, InterpolationError> {
    render(
        template,
        |name, offset| resolve_variable(name, offset, ctx, frame),
        value_text,
    )
}

/// The template grammar over any source of values: parse, look each name up
/// with `value_of`, apply its format spec. The app's Dart renderer
/// (`interpolation_catalog.dart` `renderInterpolation`) reads the same
/// grammar; `test_fixtures/interpolation_catalog/render_cases.json` holds both
/// to it.
pub(crate) fn render(
    template: &str,
    value_of: impl Fn(&str, usize) -> Result<VariableValue, InterpolationError>,
    value_text: impl Fn(String) -> String,
) -> Result<String, InterpolationError> {
    let parts = parse_template(template)?;
    let mut out = String::with_capacity(template.len());
    for part in parts {
        match part {
            TemplatePart::Literal(s) => out.push_str(&s),
            TemplatePart::Variable {
                name,
                format_spec,
                offset,
            } => {
                let value = value_of(&name, offset)?;
                let rendered = apply_format_spec(&name, offset, &value, format_spec.as_deref())?;
                out.push_str(&value_text(rendered));
            }
        }
    }
    Ok(out)
}

/// Convenience for `Option<String>` templates that are common in
/// `ExposureConfig.save_to` / `NotificationConfig.title`. `None` and empty
/// templates short-circuit to `Ok(None)`.
pub fn interpolate_optional(
    template: Option<&str>,
    ctx: &ExecutionContext,
    frame: &EvaluationFrame,
) -> Result<Option<String>, InterpolationError> {
    match template {
        None => Ok(None),
        Some("") => Ok(None),
        Some(s) => Ok(Some(interpolate(s, ctx, frame)?)),
    }
}

/// Resolve a single dotted variable name to a [`VariableValue`].
///
/// Errors on unknown names ([`InterpolationError::UnknownVariable`]) and on
/// known names whose runtime data is missing ([`InterpolationError::Unresolvable`]).
pub fn resolve_variable(
    name: &str,
    offset: usize,
    ctx: &ExecutionContext,
    frame: &EvaluationFrame,
) -> Result<VariableValue, InterpolationError> {
    let entry = variable_catalog()
        .iter()
        .find(|e| e.name == name)
        .ok_or_else(|| InterpolationError::UnknownVariable {
            name: name.to_string(),
            offset,
        })?;
    (entry.resolve)(ctx, frame).map_err(|reason| InterpolationError::Unresolvable {
        name: name.to_string(),
        reason: reason.to_string(),
    })
}

/// The active target's name, or [`NO_TARGET_LABEL`] when the run has none:
/// `${target.name}` is in the default save-path template, and a light frame
/// already exposed must still be saved.
pub(super) fn target_name_or_untargeted(ctx: &ExecutionContext) -> String {
    match ctx.target_name.as_deref().filter(|n| !n.is_empty()) {
        Some(name) => name.to_string(),
        None => {
            tracing::warn!(
                "[TEMPLATE] `${{target.name}}` has no active target — using the synthetic \
                 label \"{}\". The sequence was started without a TargetHeader/TargetGroup; \
                 review the configuration.",
                NO_TARGET_LABEL
            );
            NO_TARGET_LABEL.to_string()
        }
    }
}

pub(super) fn camera_label(ctx: &ExecutionContext) -> Option<String> {
    match (
        ctx.run.identity.camera_make.as_deref(),
        ctx.run.identity.camera_model.as_deref(),
    ) {
        (Some(make), Some(model)) => Some(format!("{make} {model}")),
        (None, Some(model)) => Some(model.to_string()),
        (Some(make), None) => Some(make.to_string()),
        (None, None) => None,
    }
}

pub(super) fn now(ctx: &ExecutionContext, frame: &EvaluationFrame) -> DateTime<Utc> {
    frame
        .now_override
        .unwrap_or_else(|| ctx.run.clock.now_utc())
}

pub(super) fn session_start(ctx: &ExecutionContext, frame: &EvaluationFrame) -> DateTime<Utc> {
    frame
        .session_start
        .unwrap_or_else(|| ctx.run.clock.now_utc())
}

pub(super) fn utc_text(at: DateTime<Utc>, format: &str) -> VariableValue {
    VariableValue::Str(at.format(format).to_string())
}

pub(super) fn local_text(at: DateTime<Utc>, format: &str) -> VariableValue {
    VariableValue::Str(at.with_timezone(&chrono::Local).format(format).to_string())
}

/// The observing night [`at`] belongs to, as the local date the evening
/// started: the night rolls over at local noon, so a frame taken at 00:30 keeps
/// the evening's date.
pub(crate) fn observing_night(at: DateTime<Utc>, offset: FixedOffset) -> NaiveDate {
    (at.with_timezone(&offset) - chrono::Duration::hours(12)).date_naive()
}

/// [`observing_night`] in the host's time zone, as `YYYY-MM-DD`.
pub(super) fn night_text(at: DateTime<Utc>) -> VariableValue {
    let offset = chrono::Local
        .offset_from_utc_datetime(&at.naive_utc())
        .fix();
    VariableValue::Str(observing_night(at, offset).format("%Y-%m-%d").to_string())
}

pub(super) fn text(
    value: Option<&str>,
    missing: &'static str,
) -> Result<VariableValue, &'static str> {
    match value {
        Some(v) if !v.is_empty() => Ok(VariableValue::Str(v.to_string())),
        _ => Err(missing),
    }
}

pub(super) fn number(
    value: Option<f64>,
    missing: &'static str,
) -> Result<VariableValue, &'static str> {
    match value {
        Some(v) if v.is_finite() => Ok(VariableValue::Float(v)),
        Some(_) => Err("value is not finite"),
        None => Err(missing),
    }
}

pub(super) fn count(
    value: Option<i64>,
    missing: &'static str,
) -> Result<VariableValue, &'static str> {
    value.map(VariableValue::Int).ok_or(missing)
}

/// Apply a Python-style format spec to a resolved value.
///
/// Supported specs:
/// * Bare (no spec) → default formatting (`Display`).
/// * `0N` (e.g. `04`) → integer zero-pad to width N.
/// * `.Nf` (e.g. `.1f`) → fixed-point with N decimal places.
fn apply_format_spec(
    name: &str,
    offset: usize,
    value: &VariableValue,
    spec: Option<&str>,
) -> Result<String, InterpolationError> {
    let Some(spec) = spec else {
        return Ok(default_render(value));
    };
    if spec.is_empty() {
        return Ok(default_render(value));
    }

    if let Some(width_str) = spec.strip_prefix('0') {
        if width_str.chars().all(|c| c.is_ascii_digit()) {
            let width: usize =
                format!("0{width_str}")
                    .parse()
                    .map_err(|e: std::num::ParseIntError| {
                        InterpolationError::InvalidFormatSpec {
                            name: name.to_string(),
                            spec: spec.to_string(),
                            offset,
                            reason: e.to_string(),
                        }
                    })?;
            return zero_pad(name, offset, value, spec, width);
        }
    }

    if let Some(rest) = spec.strip_prefix('.') {
        if let Some(digits) = rest.strip_suffix('f') {
            if digits.chars().all(|c| c.is_ascii_digit()) && !digits.is_empty() {
                let precision: usize = digits.parse().map_err(|e: std::num::ParseIntError| {
                    InterpolationError::InvalidFormatSpec {
                        name: name.to_string(),
                        spec: spec.to_string(),
                        offset,
                        reason: e.to_string(),
                    }
                })?;
                return fixed_point(name, offset, value, spec, precision);
            }
        }
    }

    Err(InterpolationError::InvalidFormatSpec {
        name: name.to_string(),
        spec: spec.to_string(),
        offset,
        reason: "unsupported spec; use `0N` for integer zero-pad or `.Nf` for fixed-point"
            .to_string(),
    })
}

fn default_render(value: &VariableValue) -> String {
    match value {
        VariableValue::Str(s) => s.clone(),
        VariableValue::Int(i) => i.to_string(),
        // An integer-valued float renders without ".0".
        VariableValue::Float(f) => {
            if f.fract() == 0.0 && f.abs() < 1.0e16 {
                format!("{}", *f as i64)
            } else {
                format!("{f}")
            }
        }
    }
}

fn zero_pad(
    name: &str,
    _offset: usize,
    value: &VariableValue,
    spec: &str,
    width: usize,
) -> Result<String, InterpolationError> {
    match value {
        VariableValue::Int(i) => {
            if *i < 0 {
                Ok(format!("{i:0>width$}", width = width))
            } else {
                Ok(format!("{i:0width$}", width = width))
            }
        }
        VariableValue::Float(f) => {
            if f.fract() == 0.0 && f.abs() < 1.0e16 {
                let i = *f as i64;
                Ok(format!("{i:0width$}", width = width))
            } else {
                Err(InterpolationError::IncompatibleFormatSpec {
                    name: name.to_string(),
                    spec: spec.to_string(),
                    value_type: "float",
                    reason: format!(
                        "zero-pad spec applied to non-integer float ({f}); use `.Nf` instead"
                    ),
                })
            }
        }
        VariableValue::Str(_) => Err(InterpolationError::IncompatibleFormatSpec {
            name: name.to_string(),
            spec: spec.to_string(),
            value_type: "string",
            reason: "zero-pad spec applied to a string value".to_string(),
        }),
    }
}

fn fixed_point(
    name: &str,
    _offset: usize,
    value: &VariableValue,
    spec: &str,
    precision: usize,
) -> Result<String, InterpolationError> {
    match value {
        VariableValue::Float(f) => Ok(format!("{f:.precision$}", precision = precision)),
        VariableValue::Int(i) => {
            let f = *i as f64;
            Ok(format!("{f:.precision$}", precision = precision))
        }
        VariableValue::Str(_) => Err(InterpolationError::IncompatibleFormatSpec {
            name: name.to_string(),
            spec: spec.to_string(),
            value_type: "string",
            reason: "fixed-point spec applied to string value".to_string(),
        }),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::node::context::ExecutionContext;

    fn ctx_with_target() -> ExecutionContext {
        let mut ctx = ExecutionContext::new_for_test("root".to_string());
        ctx.target_name = Some("M42".to_string());
        ctx.target_id = Some("tgt-42".to_string());
        ctx.target_ra = Some(5.59);
        ctx.target_dec = Some(-5.39);
        ctx.target_rotation = Some(45.0);
        ctx.current_filter = Some("Ha".to_string());
        ctx.current_filter_index = Some(3);
        ctx.run.rig.latitude = Some(40.7);
        ctx.run.rig.longitude = Some(-74.0);
        ctx.run.identity.observer_name = Some("Alice".to_string());
        ctx.run.identity.site_elevation_m = Some(150.0);
        ctx.run.identity.camera_make = Some("ZWO".to_string());
        ctx.run.identity.camera_model = Some("ASI2600MM".to_string());
        ctx.run.identity.telescope_name = Some("TS APO".to_string());
        ctx.run.identity.telescope_focal_length_mm = Some(910.0);
        ctx.run.identity.telescope_aperture_mm = Some(130.0);
        ctx.set_temp_c = Some(-10.0);
        ctx
    }

    fn frame_with_burst() -> EvaluationFrame {
        EvaluationFrame {
            frame: Some(8),
            frame_total: Some(30),
            exposure_duration_secs: Some(180.0),
            exposure_gain: Some(100),
            exposure_offset: Some(10),
            exposure_binning: Some("1x1".to_string()),
            filter_position: Some(3),
            session_start: Some(
                chrono::Utc
                    .with_ymd_and_hms(2026, 1, 15, 22, 14, 33)
                    .single()
                    .unwrap(),
            ),
            now_override: Some(
                chrono::Utc
                    .with_ymd_and_hms(2026, 1, 15, 22, 47, 12)
                    .single()
                    .unwrap(),
            ),
            moon_phase: Some(0.42),
            weather_temp_c: Some(12.4),
            weather_humidity: Some(67.0),
            sqm: Some(21.2),
            sensor_temp_c: Some(-9.6),
        }
    }
    use chrono::TimeZone;

    #[test]
    fn resolves_target_name() {
        let ctx = ctx_with_target();
        let frame = frame_with_burst();
        let out = interpolate("${target.name}", &ctx, &frame).expect("must resolve");
        assert_eq!(out, "M42");
    }

    #[test]
    fn frame_format_spec_zero_pads() {
        let ctx = ctx_with_target();
        let frame = frame_with_burst();
        let out = interpolate("${frame:04}", &ctx, &frame).expect("must resolve");
        assert_eq!(out, "0008");
    }

    #[test]
    fn fixed_point_for_float() {
        let ctx = ctx_with_target();
        let frame = frame_with_burst();
        // target.alt is computed from ctx — exact value depends on system
        // clock, so we check it parses and has 1 decimal place.
        let out = interpolate("${target.alt:.1f}", &ctx, &frame).expect("must resolve");
        let dot = out.find('.').expect("expected a decimal point");
        // exactly one digit after the dot
        assert_eq!(out.len() - dot - 1, 1, "got {out}");
    }

    #[test]
    fn session_date_renders_from_start() {
        let ctx = ctx_with_target();
        let frame = frame_with_burst();
        let out = interpolate("${session.date}", &ctx, &frame).expect("must resolve");
        assert_eq!(out, "2026-01-15");
    }

    #[test]
    fn time_now_uses_override() {
        let ctx = ctx_with_target();
        let frame = frame_with_burst();
        let out = interpolate("${time.now}", &ctx, &frame).expect("must resolve");
        assert_eq!(out, "2026-01-15T22:47:12Z");
    }

    /// With no session start or override, the time variables read the run's
    /// clock.
    #[test]
    fn time_variables_without_an_override_read_the_run_clock() {
        let ctx =
            ctx_with_target().with_clock(crate::scheduling::MockClock::at("2001-09-09T01:46:40Z"));
        let frame = EvaluationFrame::default();
        let out = interpolate(
            "${session.date} ${time.now} ${time.date} ${time.clock}",
            &ctx,
            &frame,
        )
        .expect("must resolve");
        assert_eq!(out, "2001-09-09 2001-09-09T01:46:40Z 2001-09-09 01-46-40");
    }

    #[test]
    fn exposure_total_is_minutes() {
        let ctx = ctx_with_target();
        let frame = frame_with_burst();
        // 30 frames × 180 s = 5400 s = 90 min.
        let out = interpolate("${exposure.total:.1f}", &ctx, &frame).expect("must resolve");
        assert_eq!(out, "90.0");
    }

    #[test]
    fn hierarchical_save_path_renders() {
        let ctx = ctx_with_target();
        let frame = frame_with_burst();
        let out = interpolate(
            "${session.date}/${target.name}/${filter}/sub_${frame:04}.fits",
            &ctx,
            &frame,
        )
        .expect("must resolve");
        assert_eq!(out, "2026-01-15/M42/Ha/sub_0008.fits");
    }

    #[test]
    fn unknown_variable_errors() {
        let ctx = ctx_with_target();
        let frame = frame_with_burst();
        let err = interpolate("${target.naem}", &ctx, &frame).expect_err("typo must error");
        match err {
            InterpolationError::UnknownVariable { name, .. } => assert_eq!(name, "target.naem"),
            other => panic!("expected UnknownVariable, got {other:?}"),
        }
    }

    /// `${target.name}` renders the synthetic `untargeted` label rather than
    /// erroring: an untargeted run (every calibration sequence) must still be
    /// able to save its frames. `${target.id}` below keeps the strict
    /// behavior — it is a join key, not a display label.
    #[test]
    fn missing_target_name_renders_untargeted_label() {
        let mut ctx = ctx_with_target();
        ctx.target_name = None;
        let frame = frame_with_burst();
        let rendered = interpolate("${target.name}", &ctx, &frame).expect("must render");
        assert_eq!(rendered, "untargeted");
    }

    #[test]
    fn missing_target_id_errors() {
        let mut ctx = ctx_with_target();
        ctx.target_id = None;
        let frame = frame_with_burst();
        let err = interpolate("${target.id}", &ctx, &frame).expect_err("must error");
        match err {
            InterpolationError::Unresolvable { name, .. } => assert_eq!(name, "target.id"),
            other => panic!("expected Unresolvable, got {other:?}"),
        }
    }

    #[test]
    fn frame_outside_burst_errors() {
        let ctx = ctx_with_target();
        let frame = EvaluationFrame::empty();
        let err = interpolate("${frame}", &ctx, &frame).expect_err("must error");
        assert!(matches!(err, InterpolationError::Unresolvable { .. }));
    }

    #[test]
    fn doubled_dollar_yields_literal() {
        let ctx = ctx_with_target();
        let frame = frame_with_burst();
        let out = interpolate("price is $${100}", &ctx, &frame).expect("must resolve");
        assert_eq!(out, "price is ${100}");
    }

    #[test]
    fn invalid_format_spec_errors() {
        let ctx = ctx_with_target();
        let frame = frame_with_burst();
        let err = interpolate("${frame:xyz}", &ctx, &frame).expect_err("bad spec must error");
        match err {
            InterpolationError::InvalidFormatSpec { name, spec, .. } => {
                assert_eq!(name, "frame");
                assert_eq!(spec, "xyz");
            }
            other => panic!("expected InvalidFormatSpec, got {other:?}"),
        }
    }

    #[test]
    fn zero_pad_on_string_errors() {
        let ctx = ctx_with_target();
        let frame = frame_with_burst();
        let err = interpolate("${target.name:04}", &ctx, &frame).expect_err("must error");
        assert!(matches!(
            err,
            InterpolationError::IncompatibleFormatSpec { .. }
        ));
    }

    #[test]
    fn float_default_renders_integer_when_no_fraction() {
        // gain=100 (int) renders as "100", not "100.0".
        let ctx = ctx_with_target();
        let frame = frame_with_burst();
        let out = interpolate("${exposure.gain}", &ctx, &frame).expect("must resolve");
        assert_eq!(out, "100");
    }

    #[test]
    fn observer_lat_renders_default_with_decimals() {
        let ctx = ctx_with_target();
        let frame = frame_with_burst();
        let out = interpolate("${observer.lat}", &ctx, &frame).expect("must resolve");
        assert_eq!(out, "40.7");
    }

    #[test]
    fn round_trip_template_remains_unchanged() {
        // Saving a template should NOT pre-render. The parser is the only
        // thing that touches the string before resolve-time. This test
        // pins the contract: parse → render-from-parts → re-parse yields
        // the same parts.
        let original = "${session.date}/${target.name}/${filter}/sub_${frame:04}.fits";
        let parts = parse_template(original).expect("parse");
        // Re-build the source from the parts and ensure it round-trips.
        let mut rebuilt = String::new();
        for part in &parts {
            match part {
                TemplatePart::Literal(s) => rebuilt.push_str(s),
                TemplatePart::Variable {
                    name, format_spec, ..
                } => {
                    rebuilt.push_str("${");
                    rebuilt.push_str(name);
                    if let Some(spec) = format_spec {
                        rebuilt.push(':');
                        rebuilt.push_str(spec);
                    }
                    rebuilt.push('}');
                }
            }
        }
        assert_eq!(rebuilt, original);
    }
}
/// A rig with no filter wheel must still render the default save-path
/// template: an Unresolvable `${filter}` aborts frame 1 of every sequence on
/// an OSC/DSLR rig ("Save-path template render failed … no filter set"). The
/// label is deliberately NOT "L".
#[test]
fn filter_falls_back_to_nofilter_label_when_unset() {
    let mut ctx = ExecutionContext::new_for_test("root".to_string());
    ctx.target_name = Some("M31".to_string());
    ctx.current_filter = None;
    let frame = EvaluationFrame {
        frame: Some(1),
        frame_total: Some(3),
        ..EvaluationFrame::default()
    };

    let rendered = interpolate("${target.name}_${filter}_${frame:04}.fits", &ctx, &frame)
        .expect("default template must render without a filter wheel");
    assert_eq!(rendered, "M31_nofilter_0001.fits");
    assert!(!rendered.contains("_L_"), "must not mis-label as luminance");
}

#[test]
fn filter_uses_the_real_name_when_set() {
    let mut ctx = ExecutionContext::new_for_test("root".to_string());
    ctx.target_name = Some("M31".to_string());
    ctx.current_filter = Some("Ha".to_string());
    let frame = EvaluationFrame {
        frame: Some(2),
        frame_total: Some(3),
        ..EvaluationFrame::default()
    };
    let rendered = interpolate("${target.name}_${filter}_${frame:04}.fits", &ctx, &frame).unwrap();
    assert_eq!(rendered, "M31_Ha_0002.fits");
}

/// A calibration / untargeted run must still render the default save-path
/// template: an Unresolvable `${target.name}` aborts frame 1 of every sequence
/// with no TargetHeader ("Save-path template render failed … no active
/// target").
#[test]
fn target_name_falls_back_to_untargeted_label_when_unset() {
    let mut ctx = ExecutionContext::new_for_test("root".to_string());
    ctx.target_name = None;
    ctx.current_filter = Some("Ha".to_string());
    let frame = EvaluationFrame {
        frame: Some(1),
        frame_total: Some(2),
        ..EvaluationFrame::default()
    };

    let rendered = interpolate("${target.name}_${filter}_${frame:04}.fits", &ctx, &frame)
        .expect("default template must render for an untargeted (calibration) run");
    assert_eq!(rendered, "untargeted_Ha_0001.fits");
}

/// The real target name must still win when a TargetHeader is in scope.
#[test]
fn target_name_uses_the_real_name_when_set() {
    let mut ctx = ExecutionContext::new_for_test("root".to_string());
    ctx.target_name = Some("M31".to_string());
    ctx.current_filter = None;
    let frame = EvaluationFrame {
        frame: Some(7),
        frame_total: Some(9),
        ..EvaluationFrame::default()
    };
    let rendered = interpolate("${target.name}_${filter}_${frame:04}.fits", &ctx, &frame).unwrap();
    assert_eq!(rendered, "M31_nofilter_0007.fits");
}

#[cfg(test)]
mod render_case_tests {
    use super::*;
    use std::collections::BTreeMap;

    #[derive(serde::Deserialize)]
    struct Cases {
        values: BTreeMap<String, String>,
        cases: Vec<Case>,
    }

    #[derive(serde::Deserialize)]
    struct Case {
        template: String,
        expected: Option<String>,
        #[serde(default)]
        refused: bool,
    }

    /// A value arrives as text, as the app holds it; it is a number when it
    /// reads as one.
    fn typed(text: &str) -> VariableValue {
        if let Ok(i) = text.parse::<i64>() {
            VariableValue::Int(i)
        } else if let Ok(f) = text.parse::<f64>() {
            VariableValue::Float(f)
        } else {
            VariableValue::Str(text.to_string())
        }
    }

    #[test]
    fn the_sequencer_renders_the_shared_template_cases() {
        let fixture: Cases =
            skotiq_wire_fixtures::fixture_json("interpolation_catalog/render_cases.json");
        for case in fixture.cases {
            let rendered = render(
                &case.template,
                |name, offset| {
                    fixture.values.get(name).map(|v| typed(v)).ok_or_else(|| {
                        InterpolationError::UnknownVariable {
                            name: name.to_string(),
                            offset,
                        }
                    })
                },
                |text| text,
            );
            match (&case.expected, case.refused) {
                (Some(expected), false) => assert_eq!(
                    rendered.as_ref().ok(),
                    Some(expected),
                    "template {:?}",
                    case.template
                ),
                (None, true) => assert!(
                    rendered.is_err(),
                    "template {:?} must be refused, rendered {rendered:?}",
                    case.template
                ),
                _ => panic!("case {:?} names no sequencer outcome", case.template),
            }
        }
    }
}

#[cfg(test)]
mod observing_night_tests {
    use super::observing_night;
    use chrono::{FixedOffset, NaiveDate, TimeZone, Utc};

    /// Field test 2026-12-16, Philadelphia (UTC-5): frames taken that evening
    /// were named for 2026-12-17, the UTC date.
    #[test]
    fn an_evening_and_the_hours_after_midnight_share_the_night() {
        let est = FixedOffset::west_opt(5 * 3600).unwrap();
        let night = NaiveDate::from_ymd_opt(2026, 12, 16).unwrap();
        // 21:41 EST, 22:11 EST (run start), 00:30 EST the next day.
        for (h, m, d) in [(2, 41, 17), (3, 11, 17), (5, 30, 17)] {
            let at = Utc.with_ymd_and_hms(2026, 12, d, h, m, 0).unwrap();
            assert_eq!(observing_night(at, est), night, "{at}");
        }
        // Local noon starts the next night.
        let noon = Utc.with_ymd_and_hms(2026, 12, 17, 17, 0, 0).unwrap();
        assert_eq!(
            observing_night(noon, est),
            NaiveDate::from_ymd_opt(2026, 12, 17).unwrap()
        );
    }

    #[test]
    fn east_of_greenwich_the_night_is_the_local_evening_too() {
        let tokyo = FixedOffset::east_opt(9 * 3600).unwrap();
        // 20:00 JST on 2026-12-16 is 11:00 UTC the same day.
        let at = Utc.with_ymd_and_hms(2026, 12, 16, 11, 0, 0).unwrap();
        assert_eq!(
            observing_night(at, tokyo),
            NaiveDate::from_ymd_opt(2026, 12, 16).unwrap()
        );
        // 03:00 JST on 2026-12-17.
        let late = Utc.with_ymd_and_hms(2026, 12, 16, 18, 0, 0).unwrap();
        assert_eq!(
            observing_night(late, tokyo),
            NaiveDate::from_ymd_opt(2026, 12, 16).unwrap()
        );
    }
}
