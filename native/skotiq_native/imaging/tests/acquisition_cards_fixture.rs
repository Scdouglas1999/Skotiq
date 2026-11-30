//! `acquisition()` reads every case of `test_fixtures/acquisition_cards/`,
//! the cases Dart's `FrameHeader` getters read the same way.

use serde_json::{Map, Value};
use skotiq_imaging::{acquisition, Acquisition, FitsHeader};
use skotiq_wire_fixtures::fixture_json;

fn header(cards: &Map<String, Value>) -> FitsHeader {
    let mut header = FitsHeader::new();
    for (key, value) in cards {
        match value {
            Value::String(text) => header.set_string(key, text),
            Value::Number(n) if n.is_i64() => header.set_int(key, n.as_i64().unwrap()),
            Value::Number(n) => header.set_float(key, n.as_f64().unwrap()),
            other => panic!("card {key}: {other} is neither text nor a number"),
        }
    }
    header
}

/// What was read, by the fixture's names; numbers as floats.
fn reads(taken: &Acquisition) -> Map<String, Value> {
    let text = |value: &Option<String>| value.clone().map(Value::from);
    let number = |value: Option<f64>| value.map(Value::from);
    [
        ("instrument", text(&taken.instrument)),
        ("filter", text(&taken.filter)),
        ("exposureSeconds", number(taken.exposure_s)),
        ("setPointC", number(taken.set_point_c)),
        ("sensorTempC", number(taken.sensor_temp_c)),
        ("readMode", text(&taken.read_mode)),
        ("gain", number(taken.gain)),
        ("offset", number(taken.offset)),
        ("binX", number(taken.bin_x)),
        ("binY", number(taken.bin_y)),
    ]
    .into_iter()
    .filter_map(|(key, value)| value.map(|v| (key.to_string(), v)))
    .collect()
}

#[test]
fn acquisition_reads_every_shared_case() {
    let fixture: Value = fixture_json("acquisition_cards/cases.json");
    let cases = fixture["cases"].as_array().expect("cases");
    assert!(!cases.is_empty());
    for case in cases {
        let name = case["name"].as_str().expect("name");
        let cards = case["cards"].as_object().expect("cards");
        let expected: Map<String, Value> = case["reads"]
            .as_object()
            .expect("reads")
            .iter()
            .map(|(key, value)| {
                let value = value.as_f64().map_or_else(|| value.clone(), Value::from);
                (key.clone(), value)
            })
            .collect();
        assert_eq!(reads(&acquisition(&header(cards))), expected, "{name}");
    }
}
