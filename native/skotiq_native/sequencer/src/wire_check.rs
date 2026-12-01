//! The checks a sequence's wire JSON gets before it is loaded through the
//! host's `POST /api/sequencer/load`, where no app model of the sequence is
//! ever built: the tree resolves, every target has coordinates in range and
//! is not left on the RA 0h / Dec +0° placeholder where a step would point the
//! mount there, every DepthLock binding names a goal, and every slew with its
//! own coordinates has them in range.
//!
//! The checks read the JSON itself rather than a parsed
//! [`crate::SequenceDefinition`]: serde defaults some of what they look at (a
//! malformed `depth_goal` reads as unbound), and a document that does not
//! parse still gets an answer naming what is wrong with it.

use serde::Serialize;
use serde_json::{Map, Value};
use std::collections::{HashMap, HashSet};

/// Whether a finding refuses the load or only warns.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum WireIssueSeverity {
    Error,
    Warning,
}

/// One finding against a wire sequence.
#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WireIssue {
    pub severity: WireIssueSeverity,
    pub title: String,
    pub description: String,
    pub code: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub affected_node_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub resolution_hint: Option<String>,
}

impl WireIssue {
    fn error(title: &str, description: String, code: &str) -> Self {
        Self {
            severity: WireIssueSeverity::Error,
            title: title.to_string(),
            description,
            code: code.to_string(),
            affected_node_id: None,
            resolution_hint: None,
        }
    }

    fn on(mut self, node_id: &str) -> Self {
        self.affected_node_id = Some(node_id.to_string());
        self
    }

    fn hint(mut self, hint: impl Into<String>) -> Self {
        self.resolution_hint = Some(hint.into());
        self
    }
}

/// Whether nodes of this wire type hold steps
/// ([`crate::NodeType::accepts_children`]); any other type is a leaf.
fn holds_steps(kind: &str) -> bool {
    static CONTAINERS: std::sync::OnceLock<HashSet<&'static str>> = std::sync::OnceLock::new();
    CONTAINERS
        .get_or_init(|| {
            crate::node_type_facts::every_kind()
                .iter()
                .filter(|kind| kind.accepts_children())
                .map(crate::NodeType::wire_name)
                .collect()
        })
        .contains(kind)
}

/// Wire types that can take their pointing from a TargetHeader.
const POINTING_TYPES: [&str; 2] = ["SlewToTarget", "CenterTarget"];

struct WireNode<'a> {
    id: &'a str,
    name: &'a str,
    kind: &'a str,
    config: Option<&'a Map<String, Value>>,
    enabled: bool,
    children: Vec<&'a str>,
}

impl WireNode<'_> {
    fn field(&self, key: &str) -> Option<&Value> {
        self.config.and_then(|config| config.get(key))
    }
}

/// Every finding against the serialized `SequenceDefinition` in `json`,
/// errors and warnings alike. A payload that cannot be read at all comes back
/// as one error: a sequence the host cannot read is one it must not run.
pub fn check_sequence_wire(json: &str) -> Vec<WireIssue> {
    let decoded: Value = match serde_json::from_str(json) {
        Ok(decoded) => decoded,
        Err(error) => {
            return vec![WireIssue::error(
                "Sequence Is Not Valid JSON",
                format!("The sequence payload could not be parsed: {error}"),
                "sequence_wire_malformed",
            )
            .hint("Send the sequence as the JSON the desktop editor serializes.")]
        }
    };
    let Value::Object(document) = &decoded else {
        return vec![WireIssue::error(
            "Sequence Is Not an Object",
            format!(
                "The sequence payload decoded to {}, not a JSON object with `nodes` and \
                 `root_node_id`.",
                dart_type_name(&decoded)
            ),
            "sequence_wire_malformed",
        )];
    };
    let Some(Value::Array(raw_nodes)) = document.get("nodes") else {
        return vec![WireIssue::error(
            "Sequence Has No Nodes",
            "The sequence payload carries no `nodes` array, so there is nothing to execute."
                .to_string(),
            "sequence_wire_malformed",
        )];
    };

    let mut issues = Vec::new();
    let mut nodes: Vec<WireNode> = Vec::new();
    let mut index: HashMap<&str, usize> = HashMap::new();
    for raw in raw_nodes {
        let Value::Object(raw) = raw else {
            issues.push(WireIssue::error(
                "Malformed Node",
                "A `nodes` entry is not a JSON object.".to_string(),
                "sequence_wire_malformed",
            ));
            continue;
        };
        let id = match raw.get("id") {
            Some(Value::String(id)) if !id.is_empty() => id.as_str(),
            _ => {
                issues.push(WireIssue::error(
                    "Node Without an Id",
                    "A node carries no `id`. Node ids are the sequence's identity: without one \
                     the executor cannot attribute its frames or resume it from a checkpoint."
                        .to_string(),
                    "sequence_wire_malformed",
                ));
                continue;
            }
        };
        if index.contains_key(id) {
            issues.push(
                WireIssue::error(
                    "Duplicate Node Id",
                    format!(
                        "More than one node uses the id \"{id}\". Frame attribution, checkpoint \
                         resume and skip-to-node all address nodes by id."
                    ),
                    "sequence_wire_duplicate_node_id",
                )
                .on(id),
            );
            continue;
        }
        let config = match raw.get("node_type") {
            Some(Value::Object(config)) => Some(config),
            _ => None,
        };
        index.insert(id, nodes.len());
        nodes.push(WireNode {
            id,
            name: raw.get("name").and_then(Value::as_str).unwrap_or(id),
            kind: config
                .and_then(|config| config.get("type"))
                .and_then(Value::as_str)
                .unwrap_or(""),
            config,
            // Only an explicit `false` disables a node; serde reads an absent
            // `enabled` as true.
            enabled: !matches!(raw.get("enabled"), Some(Value::Bool(false))),
            children: match raw.get("children") {
                Some(Value::Array(children)) => children.iter().filter_map(Value::as_str).collect(),
                _ => Vec::new(),
            },
        });
    }

    match document.get("root_node_id") {
        Some(Value::String(root)) if index.contains_key(root.as_str()) => {}
        root => issues.push(WireIssue::error(
            "Sequence Has No Root",
            match root {
                Some(Value::String(root)) => {
                    format!("The sequence names \"{root}\" as its root, but no node has that id.")
                }
                _ => "The sequence carries no `root_node_id`.".to_string(),
            },
            "sequence_wire_malformed",
        )),
    }

    let mut parent_of: HashMap<&str, &str> = HashMap::new();
    for node in &nodes {
        for &child in &node.children {
            if !index.contains_key(child) {
                issues.push(
                    WireIssue::error(
                        "Dangling Child Reference",
                        format!(
                            "Node \"{}\" lists a child \"{child}\" that is not in the sequence.",
                            node.name
                        ),
                        "sequence_wire_dangling_child",
                    )
                    .on(node.id),
                );
                continue;
            }
            parent_of.entry(child).or_insert(node.id);
        }
    }

    let tree = Tree {
        nodes: &nodes,
        index: &index,
        parent_of: &parent_of,
    };
    check_targets(&tree, &mut issues);
    check_depth_goals(&nodes, &mut issues);
    check_slews(&nodes, &mut issues);
    issues
}

struct Tree<'a, 'n> {
    nodes: &'a [WireNode<'n>],
    index: &'a HashMap<&'n str, usize>,
    parent_of: &'a HashMap<&'n str, &'n str>,
}

impl<'a, 'n> Tree<'a, 'n> {
    fn node(&self, id: &str) -> Option<&'a WireNode<'n>> {
        self.index.get(id).map(|&i| &self.nodes[i])
    }

    fn parent(&self, node: &WireNode) -> Option<&'a WireNode<'n>> {
        self.parent_of.get(node.id).and_then(|id| self.node(id))
    }

    /// The node and every ancestor are enabled: it runs on this run.
    fn is_live(&self, node: &'a WireNode<'n>) -> bool {
        let mut seen = HashSet::new();
        let mut cursor = Some(node);
        while let Some(current) = cursor {
            if !seen.insert(current.id) {
                break;
            }
            if !current.enabled {
                return false;
            }
            cursor = self.parent(current);
        }
        true
    }

    fn has_enabled_instruction(&self, parent: &WireNode, visited: &mut HashSet<&'n str>) -> bool {
        for &child_id in &parent.children {
            let Some(child) = self.node(child_id) else {
                continue;
            };
            if !child.enabled || !visited.insert(child.id) {
                continue;
            }
            if !holds_steps(child.kind) {
                return true;
            }
            if self.has_enabled_instruction(child, visited) {
                return true;
            }
        }
        false
    }

    fn targets(&self) -> impl Iterator<Item = &'a WireNode<'n>> {
        self.nodes.iter().filter(|node| node.kind == "TargetHeader")
    }

    /// The TargetHeader a pointing step reads from: its nearest TargetHeader
    /// ancestor, else the sequence's first target, as the Slew editor shows.
    fn pointing_source(&self, node: &'a WireNode<'n>) -> Option<&'a WireNode<'n>> {
        let mut seen = HashSet::new();
        let mut cursor = Some(node);
        while let Some(current) = cursor {
            if !seen.insert(current.id) {
                break;
            }
            if current.kind == "TargetHeader" {
                return Some(current);
            }
            cursor = self.parent(current);
        }
        self.targets().next()
    }

    fn has_external_pointing_consumer(&self, target: &WireNode) -> bool {
        self.nodes.iter().any(|node| {
            POINTING_TYPES.contains(&node.kind)
                && node.field("use_target_coords") == Some(&Value::Bool(true))
                && self.is_live(node)
                && self.pointing_source(node).map(|source| source.id) == Some(target.id)
        })
    }
}

fn check_targets(tree: &Tree, issues: &mut Vec<WireIssue>) {
    for target in tree.targets() {
        let name = target
            .field("target_name")
            .and_then(Value::as_str)
            .unwrap_or(target.name);
        let ra = target.field("ra_hours").and_then(Value::as_f64);
        let dec = target.field("dec_degrees").and_then(Value::as_f64);
        if !ra.is_some_and(|ra| (0.0..24.0).contains(&ra)) {
            issues.push(
                WireIssue::error(
                    "Invalid RA",
                    format!("Target \"{name}\" has invalid RA: {}h", or_missing(ra)),
                    "target_coordinates_invalid",
                )
                .on(target.id)
                .hint("RA must be between 0 and 24 hours."),
            );
        }
        if !dec.is_some_and(|dec| (-90.0..=90.0).contains(&dec)) {
            issues.push(
                WireIssue::error(
                    "Invalid Dec",
                    format!("Target \"{name}\" has invalid Dec: {}°", or_missing(dec)),
                    "target_coordinates_invalid",
                )
                .on(target.id)
                .hint("Declination must be between -90 and +90 degrees."),
            );
        }
        if ra != Some(0.0) || dec != Some(0.0) {
            continue;
        }
        // Refused only when the placeholder reaches the mount or the frames on
        // this run; otherwise a warning.
        let consumed = tree.is_live(target)
            && (tree.has_enabled_instruction(target, &mut HashSet::from([target.id]))
                || tree.has_external_pointing_consumer(target));
        issues.push(WireIssue {
            severity: if consumed {
                WireIssueSeverity::Error
            } else {
                WireIssueSeverity::Warning
            },
            title: "Target Coordinates Not Set".to_string(),
            description: if consumed {
                format!(
                    "Target \"{name}\" is still at the RA 0h / Dec +0° placeholder. Running this \
                     sequence would point the mount at that spot in Pisces and record every \
                     frame under it as \"{name}\"."
                )
            } else {
                format!(
                    "Target \"{name}\" is still at the RA 0h / Dec +0° placeholder. Nothing \
                     enabled under it points there yet, so the run is not affected — but the \
                     target does not know where it is."
                )
            },
            code: "target_coordinates_unset".to_string(),
            affected_node_id: Some(target.id.to_string()),
            resolution_hint: Some(format!(
                "Set \"{name}\"'s RA/Dec before sending the sequence to the rig."
            )),
        });
    }
}

/// A SmartExposure plan's DepthLock binding decides whether the plan can end
/// early, and serde reads a malformed one as unbound, so the plan would run
/// its full count with nobody told.
fn check_depth_goals(nodes: &[WireNode], issues: &mut Vec<WireIssue>) {
    for node in nodes.iter().filter(|node| node.kind == "SmartExposure") {
        let Some(Value::Array(plans)) = node.field("plans") else {
            continue;
        };
        for (index, plan) in plans.iter().enumerate() {
            let Value::Object(plan) = plan else {
                continue;
            };
            let binding = match plan.get("depth_goal") {
                None | Some(Value::Null) => continue,
                Some(binding) => binding,
            };
            let filter_name = match plan.get("filter_name") {
                Some(Value::String(name)) => name.clone(),
                _ => format!("plan {}", index + 1),
            };
            let Value::Object(binding) = binding else {
                issues.push(
                    WireIssue::error(
                        "Invalid Depth Goal Binding",
                        format!(
                            "Smart Exposure \"{}\" binds {filter_name} to a `depth_goal` that is \
                             not an object.",
                            node.name
                        ),
                        "depth_goal_binding_invalid",
                    )
                    .on(node.id)
                    .hint("A depth goal binding is {\"goal_id\": \"<id>\", \"revision\": <n>}."),
                );
                continue;
            };
            if !matches!(binding.get("goal_id"), Some(Value::String(id)) if !id.is_empty()) {
                issues.push(
                    WireIssue::error(
                        "Depth Goal Without an Id",
                        format!(
                            "Smart Exposure \"{}\" binds {filter_name} to a depth goal with no \
                             `goal_id`, so the executor cannot find the goal the plan is \
                             supposed to stop on.",
                            node.name
                        ),
                        "depth_goal_binding_invalid",
                    )
                    .on(node.id)
                    .hint("`goal_id` must be a non-empty string."),
                );
            }
            let revision = binding.get("revision");
            if !revision.and_then(Value::as_i64).is_some_and(|r| r >= 0) {
                issues.push(
                    WireIssue::error(
                        "Invalid Depth Goal Revision",
                        format!(
                            "Smart Exposure \"{}\" binds {filter_name} to depth goal revision \
                             {}. The revision is how the executor tells the goal it was bound \
                             to from one that has since been redefined.",
                            node.name,
                            match revision {
                                None | Some(Value::Null) => "missing".to_string(),
                                Some(value) => dart_value_string(value),
                            }
                        ),
                        "depth_goal_binding_invalid",
                    )
                    .on(node.id)
                    .hint("`revision` must be a non-negative integer."),
                );
            }
        }
    }
}

/// A Slew or Center that neither takes a target's pointing nor carries its own
/// coordinates in range.
fn check_slews(nodes: &[WireNode], issues: &mut Vec<WireIssue>) {
    for node in nodes {
        if !POINTING_TYPES.contains(&node.kind)
            || node.field("use_target_coords") == Some(&Value::Bool(true))
        {
            continue;
        }
        let ra = node.field("custom_ra").and_then(Value::as_f64);
        let dec = node.field("custom_dec").and_then(Value::as_f64);
        if let Some(ra) = ra.filter(|ra| !(0.0..24.0).contains(ra)) {
            issues.push(
                WireIssue::error(
                    "Invalid Slew RA",
                    format!(
                        "Slew \"{}\" has invalid RA: {}h",
                        node.name,
                        dart_double_string(ra)
                    ),
                    "slew_coordinates_invalid",
                )
                .on(node.id)
                .hint("RA must be between 0 and 24 hours."),
            );
        }
        if let Some(dec) = dec.filter(|dec| !(-90.0..=90.0).contains(dec)) {
            issues.push(
                WireIssue::error(
                    "Invalid Slew Dec",
                    format!(
                        "Slew \"{}\" has invalid Dec: {}°",
                        node.name,
                        dart_double_string(dec)
                    ),
                    "slew_coordinates_invalid",
                )
                .on(node.id)
                .hint("Declination must be between -90 and +90 degrees."),
            );
        }
    }
}

fn or_missing(value: Option<f64>) -> String {
    value.map_or_else(|| "missing".to_string(), dart_double_string)
}

/// A number as the app has always written it in these messages: a whole
/// value keeps one decimal (`25.0`), very large or small ones use an exponent.
fn dart_double_string(value: f64) -> String {
    if value == 0.0 {
        return "0.0".to_string();
    }
    let magnitude = value.abs();
    if !(1e-6..1e21).contains(&magnitude) {
        let text = format!("{value:e}");
        return match text.split_once('e') {
            Some((mantissa, exponent)) if !exponent.starts_with('-') => {
                format!("{mantissa}e+{exponent}")
            }
            _ => text,
        };
    }
    if value.fract() == 0.0 {
        format!("{value:.1}")
    } else {
        format!("{value}")
    }
}

/// A JSON value as the app's messages write one.
fn dart_value_string(value: &Value) -> String {
    match value {
        Value::Null => "null".to_string(),
        Value::Bool(flag) => flag.to_string(),
        Value::Number(number) => match number.as_i64() {
            Some(whole) => whole.to_string(),
            None => dart_double_string(number.as_f64().unwrap_or(f64::NAN)),
        },
        Value::String(text) => text.clone(),
        Value::Array(items) => format!(
            "[{}]",
            items
                .iter()
                .map(dart_value_string)
                .collect::<Vec<_>>()
                .join(", ")
        ),
        Value::Object(map) => format!(
            "{{{}}}",
            map.iter()
                .map(|(key, value)| format!("{key}: {}", dart_value_string(value)))
                .collect::<Vec<_>>()
                .join(", ")
        ),
    }
}

fn dart_type_name(value: &Value) -> &'static str {
    match value {
        Value::Null => "Null",
        Value::Bool(_) => "bool",
        Value::Number(number) if number.is_i64() || number.is_u64() => "int",
        Value::Number(_) => "double",
        Value::String(_) => "String",
        Value::Array(_) => "List<dynamic>",
        Value::Object(_) => "_Map<String, dynamic>",
    }
}

#[cfg(test)]
#[path = "wire_check_tests.rs"]
mod tests;
