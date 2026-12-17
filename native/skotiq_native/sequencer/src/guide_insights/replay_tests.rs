//! The guide trends and their notices over the real PHD2 guide log of the
//! 2026-12-16 field test (`test-fixtures/phd2-guide-log-2026-12-16`).

use super::trends::PULL_CORRECTIONS;
use super::*;
use chrono::NaiveDateTime;

const LOG: &str = include_str!(
    "../../../test-fixtures/phd2-guide-log-2026-12-16/PHD2_GuideLog_2026-12-16_221147.txt"
);

/// Guide camera arcseconds per pixel in the log's header.
const SCALE: f64 = 1.41;

/// What a guide log line tells the trends.
enum Entry {
    Step(GuideStepSample),
    Dithered,
    SettleBegan,
    SettleDone,
}

/// The log's lines as PHD2's event server would have sent them, with the
/// local time each happened at.
fn entries() -> Vec<(NaiveDateTime, Entry)> {
    let mut out = Vec::new();
    let mut started: Option<NaiveDateTime> = None;
    let mut last = None;
    for line in LOG.lines() {
        let line = line.trim_end();
        if let Some(at) = line.strip_prefix("Guiding Begins at ") {
            let at = NaiveDateTime::parse_from_str(at, "%Y-%m-%d %H:%M:%S").unwrap();
            started = Some(at);
            last = Some(at);
            continue;
        }
        let Some(start) = started else { continue };
        let now = last.unwrap_or(start);
        if line.contains("Settling started") {
            out.push((now, Entry::SettleBegan));
        } else if line.contains("Settling complete") || line.contains("Settling failed") {
            out.push((now, Entry::SettleDone));
        } else if line.starts_with("INFO: DITHER by") {
            out.push((now, Entry::Dithered));
        }
        let fields: Vec<&str> = line.split(',').collect();
        if fields.len() < 13 || fields[2] != "\"Mount\"" {
            continue;
        }
        let secs: f64 = fields[1].parse().unwrap();
        let at = start + chrono::Duration::milliseconds((secs * 1000.0).round() as i64);
        let number = |i: usize| fields[i].parse::<f64>().unwrap_or(0.0);
        let pulse = |ms: usize, dir: usize| GuidePulse::from_phd2(number(ms) as i64, fields[dir]);
        last = Some(at);
        out.push((
            at,
            Entry::Step(GuideStepSample {
                at_secs: at.and_utc().timestamp_millis() as f64 / 1000.0,
                ra_px: number(5),
                dec_px: number(6),
                ra_pulse: pulse(9, 10),
                dec_pulse: pulse(11, 12),
            }),
        ));
    }
    out
}

fn local(hms: &str) -> NaiveDateTime {
    NaiveDateTime::parse_from_str(&format!("2026-12-16 {hms}"), "%Y-%m-%d %H:%M:%S").unwrap()
}

/// The trends after every line up to `until`.
fn trends_until(until: NaiveDateTime) -> GuideTrends {
    let mut trends = GuideTrends::new();
    for (at, entry) in entries() {
        if at > until {
            break;
        }
        feed(&mut trends, entry);
    }
    trends
}

fn feed(trends: &mut GuideTrends, entry: Entry) {
    match entry {
        Entry::Step(step) => trends.guide_step(step),
        Entry::Dithered => trends.dithered(),
        Entry::SettleBegan => trends.settle_began(),
        Entry::SettleDone => trends.settle_done(),
    }
}

/// The 20 minutes before the guide-rate experiment at 22:52:28: FINDINGS
/// measured lag-1 autocorrelation RA 0.02, Dec -0.07 there. Leaving out the
/// settles and the steps either side of them, as the trends do, gives RA 0.03
/// and Dec -0.01.
#[test]
fn step_errors_before_the_experiment_are_uncorrelated_as_findings_measured() {
    let noise = trends_until(local("22:52:28"))
        .snapshot()
        .step_noise
        .expect("20 min of guiding");
    println!("lag-1 RA {:.3} Dec {:.3}", noise.ra.lag1, noise.dec.lag1);
    assert!((noise.ra.lag1 - 0.02).abs() < 0.02, "{noise:?}");
    assert!(noise.dec.lag1.abs() < 0.08, "{noise:?}");
    assert!(noise.ra.lag1.abs() <= UNCORRELATED_LAG1, "{noise:?}");
    assert!(
        (2.5..3.5).contains(&noise.step_secs),
        "one correction every 2.6 to 3.1 s: {noise:?}"
    );
}

/// Dec corrections 253 S / 35 N with no polar alignment at a new site.
#[test]
fn one_way_dec_drift_gives_a_polar_error_of_several_degrees() {
    let drift = trends_until(local("22:52:28"))
        .snapshot()
        .dec_drift
        .expect("20 min of guiding");
    assert_eq!(drift.correction_direction, PulseDirection::South);
    assert!(drift.one_way_share > 0.9, "{drift:?}");
    let arcsec_per_sec = drift.px_per_sec * SCALE;
    // FINDINGS: about 1.1"/s while guiding; PHD2's calibration (6.6 px/s)
    // times the net south correction gives 0.9 to 1.5"/s per session.
    assert!((0.9..1.6).contains(&arcsec_per_sec), "{drift:?}");
    // The mount obeyed its corrections (FINDINGS: about 107%).
    assert!(
        (0.8..1.3).contains(&(drift.response_px_per_sec / 6.631)),
        "{drift:?}"
    );
}

/// The Dec disturbance of 22:55:00 to 22:56:15 is the only stretch in the log
/// where error grew through long corrections.
#[test]
fn the_dec_disturbance_is_the_one_pull_in_the_log() {
    let mut trends = GuideTrends::new();
    let mut pulls = Vec::new();
    for (at, entry) in entries() {
        feed(&mut trends, entry);
        if let Some(pull) = trends.snapshot().last_pull {
            if pulls.last().map(|(_, p): &(_, GuidePull)| p.episode) != Some(pull.episode) {
                pulls.push((at, pull));
            }
        }
    }
    assert_eq!(pulls.len(), 1, "{pulls:?}");
    let (at, pull) = pulls[0];
    assert!(
        at >= local("22:55:00") && at <= local("22:56:15"),
        "{at} {pull:?}"
    );
    assert_eq!(pull.axis, GuideAxis::Dec);
    assert_eq!(pull.direction, PulseDirection::South);
    assert_eq!(pull.corrections, PULL_CORRECTIONS);
    assert!((pull.from_px - 12.0).abs() < 0.1, "{pull:?}");
    assert!((pull.to_px - 36.1).abs() < 0.1, "{pull:?}");
}

/// The run's monitor reads the trends once per tick; over the whole log it
/// tells the polar error, the tuning hint and the pull once each.
#[test]
fn replaying_the_night_tells_each_finding_once() {
    let mut trends = GuideTrends::new();
    let mut watch = GuideInsightWatch::new();
    let mut told = Vec::new();
    for (at, entry) in entries() {
        feed(&mut trends, entry);
        let snapshot = trends.snapshot();
        for insight in watch.judge(GuideReading {
            trends: Some(&snapshot),
            pixel_scale: Some(SCALE),
            last_polar_alignment: None,
            guiding: true,
            now: at.and_utc(),
        }) {
            told.push((at, insight));
        }
    }
    let kinds: Vec<_> = told.iter().map(|(_, i)| i.kind).collect();
    assert_eq!(
        kinds
            .iter()
            .filter(|k| **k == GuideInsightKind::PolarAlignment)
            .count(),
        1,
        "{told:#?}"
    );
    assert_eq!(
        kinds
            .iter()
            .filter(|k| **k == GuideInsightKind::MountPulled)
            .count(),
        1,
        "{told:#?}"
    );
    assert_eq!(
        kinds
            .iter()
            .filter(|k| **k == GuideInsightKind::ChasingNoise)
            .count(),
        1,
        "{told:#?}"
    );
    for (at, insight) in &told {
        println!("{at} {}: {}", insight.source, insight.problem);
    }
    let polar = &told
        .iter()
        .find(|(_, i)| i.kind == GuideInsightKind::PolarAlignment)
        .unwrap()
        .1;
    assert!(
        polar.problem.contains("No polar alignment was recorded"),
        "{polar:?}"
    );
    let tuning = &told
        .iter()
        .find(|(_, i)| i.kind == GuideInsightKind::ChasingNoise)
        .unwrap()
        .1;
    assert!(tuning.problem.contains("RA guide errors"), "{tuning:?}");
    assert!(
        tuning
            .problem
            .contains("keep its corrections at full strength"),
        "{tuning:?}"
    );
}

/// Guiding whose errors wander slowly and are corrected both ways: no polar
/// estimate, no tuning hint and no pull.
#[test]
fn steady_guiding_that_wanders_slowly_tells_nothing() {
    let mut trends = GuideTrends::new();
    let mut watch = GuideInsightWatch::new();
    let mut error: f64 = 0.0;
    let mut told = Vec::new();
    for i in 0..600 {
        // A slow sine wander the guider follows: strongly correlated steps.
        let wander = 2.0 * (f64::from(i) / 40.0).sin();
        error = 0.8 * error + 0.2 * wander;
        let pulse = |e: f64, north_or_east: PulseDirection, other: PulseDirection| {
            (e.abs() > 0.3).then_some(GuidePulse {
                direction: if e < 0.0 { north_or_east } else { other },
                ms: (e.abs() * 150.0) as u32,
            })
        };
        trends.guide_step(GuideStepSample {
            at_secs: 3.0 * f64::from(i),
            ra_px: error,
            dec_px: -error,
            ra_pulse: pulse(error, PulseDirection::East, PulseDirection::West),
            dec_pulse: pulse(-error, PulseDirection::North, PulseDirection::South),
        });
        let snapshot = trends.snapshot();
        told.extend(watch.judge(GuideReading {
            trends: Some(&snapshot),
            pixel_scale: Some(SCALE),
            last_polar_alignment: None,
            guiding: true,
            now: "2026-12-17T03:00:00Z".parse().unwrap(),
        }));
    }
    assert!(told.is_empty(), "{told:#?}");
}
