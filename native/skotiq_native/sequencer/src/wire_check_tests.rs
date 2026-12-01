use super::*;

/// Wire documents with the findings each one gets. The host's load route
/// answers with these words; regenerate with
/// `SKOTIQ_WRITE_FIXTURES=1 cargo test -p skotiq_sequencer --lib wire_check`.
#[test]
fn wire_check_cases_fixture() {
    let cases: Vec<Value> = skotiq_wire_fixtures::fixture_json("sequence_wire_checks/cases.json");
    let checked: Vec<Value> = cases
        .iter()
        .map(|case| {
            let json = case["json"].as_str().expect("json");
            serde_json::json!({ "json": json, "issues": check_sequence_wire(json) })
        })
        .collect();
    skotiq_wire_fixtures::pin_json(
        "sequence_wire_checks/cases.json",
        &Value::Array(checked),
        "a wire check finding changed: regenerate the fixture",
    );
}

#[test]
fn a_payload_that_is_not_json_is_one_error() {
    let issues = check_sequence_wire("{not json");
    assert_eq!(issues.len(), 1);
    assert_eq!(issues[0].severity, WireIssueSeverity::Error);
    assert_eq!(issues[0].code, "sequence_wire_malformed");
    assert!(issues[0]
        .description
        .starts_with("The sequence payload could not be parsed: "));
}

#[test]
fn numbers_read_as_the_app_writes_them() {
    assert_eq!(dart_double_string(25.0), "25.0");
    assert_eq!(dart_double_string(-1.0), "-1.0");
    assert_eq!(dart_double_string(0.712), "0.712");
    assert_eq!(dart_double_string(1e22), "1e+22");
    assert_eq!(dart_double_string(1.5e-7), "1.5e-7");
}

/// A Target Group holds steps like any container, so a placeholder target
/// whose only child is an empty group points nothing there: a warning.
#[test]
fn a_target_group_is_a_container_not_a_step() {
    let json = serde_json::json!({
        "root_node_id": "root",
        "nodes": [
            {"id": "root", "node_type": {"type": "Loop"}, "children": ["t"]},
            {"id": "t", "node_type": {"type": "TargetHeader", "ra_hours": 0.0, "dec_degrees": 0.0},
             "children": ["g"]},
            {"id": "g", "node_type": {"type": "TargetGroup"}, "children": []},
        ],
    })
    .to_string();
    let issues = check_sequence_wire(&json);
    assert_eq!(issues.len(), 1, "{issues:?}");
    assert_eq!(issues[0].code, "target_coordinates_unset");
    assert_eq!(issues[0].severity, WireIssueSeverity::Warning);
}
