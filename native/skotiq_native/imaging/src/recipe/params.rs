//! What an operation's parameters are, and reading them with one error
//! taxonomy for every operation.
//!
//! An operation's parameters are a JSON object. Each operation declares every
//! key once as a [`ParamSpec`] (name, type, range, default, the words an editor
//! shows) and lists them in [`DarkroomOp::params`]. The same table is what
//! [`Params`] reads against and what the operation catalogue publishes, so the
//! editor, the autopilot draft and the operation cannot disagree about a range
//! or a default.
//!
//! Defaults live in code, not in the stored recipe: a recipe written before a
//! parameter existed renders with that parameter's documented default, and the
//! default is frozen for the life of the operation version.

use std::ops::RangeInclusive;

use serde_json::{Map, Value};

use super::composite::Palette;
use super::model::{DarkroomOp, OpError};

/// One value an enumerated parameter accepts: the token a recipe stores and
/// what the editor calls it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Choice {
    pub wire: &'static str,
    pub label: &'static str,
}

impl Choice {
    pub const fn new(wire: &'static str, label: &'static str) -> Self {
        Self { wire, label }
    }

    /// A combination, named as the recipe engine names it.
    pub const fn palette(palette: Palette) -> Self {
        Self::new(palette.as_wire(), palette.display_name())
    }
}

/// The JSON type of a parameter.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ParamKind {
    /// A finite float.
    Number,
    /// A non-negative integer.
    Integer,
    /// One of `allowed`.
    Enumerated,
    /// A fixed-length array of finite floats.
    NumberArray,
    /// A variable-length array of finite floats.
    NumberList,
    /// `true` or `false`.
    Boolean,
    /// A structured value the draft measures and the editor shows read-only.
    Object,
    /// Weights of a step's narrowband masters in red, green and blue:
    /// `{"red": {"hAlpha": 1.0}, ...}`, each weight inside `min..=max`.
    ChannelMix,
}

impl ParamKind {
    /// The `camelCase` wire token.
    pub fn as_wire(&self) -> &'static str {
        match self {
            Self::Number => "number",
            Self::Integer => "integer",
            Self::Enumerated => "enum",
            Self::NumberArray => "numberArray",
            Self::NumberList => "numberList",
            Self::Boolean => "boolean",
            Self::Object => "object",
            Self::ChannelMix => "channelMix",
        }
    }
}

/// A parameter value written in an operation's declaration.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum ParamValue {
    Number(f64),
    Integer(u32),
    Bool(bool),
    Text(&'static str),
    Numbers(&'static [f64]),
    /// A structured value, as JSON text.
    Json(&'static str),
}

impl ParamValue {
    /// The value as JSON. Only [`ParamValue::Json`] can fail, when its text is
    /// not JSON.
    pub fn to_json(&self) -> Result<Value, serde_json::Error> {
        Ok(match self {
            Self::Number(n) => Value::from(*n),
            Self::Integer(n) => Value::from(*n),
            Self::Bool(b) => Value::Bool(*b),
            Self::Text(s) => Value::from(*s),
            Self::Numbers(values) => Value::from(values.to_vec()),
            Self::Json(text) => serde_json::from_str(text)?,
        })
    }
}

/// One parameter of one operation version.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct ParamSpec {
    /// Wire key.
    pub name: &'static str,
    /// What an operator calls this parameter, with its unit where it has one.
    /// The wire key is the recipe's own vocabulary (`d`, `b`, `blackPoint`);
    /// the editor labels a control with this instead.
    pub display_name: &'static str,
    pub kind: ParamKind,
    /// Whether the payload must carry it.
    pub required: bool,
    /// Lowest accepted value, for a number or each element of an array.
    pub min: Option<f64>,
    /// Highest accepted value.
    pub max: Option<f64>,
    /// Exact element count for a `numberArray`.
    pub length: Option<usize>,
    /// Element-count bounds for a `numberList`.
    pub length_range: Option<(usize, usize)>,
    /// The values an `enum` accepts.
    pub allowed: &'static [Choice],
    /// The value the operation reads when the key is absent. `None` for a
    /// required parameter, and for one whose absence means something other
    /// than a value.
    pub default: Option<ParamValue>,
    /// A value inside every constraint. The editor seeds a new step with it and
    /// the tests probe with it.
    pub example: ParamValue,
    /// Whether this parameter is validated on its own. `false` means it is
    /// constrained jointly with another parameter (`whitePoint` above
    /// `blackPoint`, `y` matching the length of `x`), so the editor validates
    /// the pair together.
    pub independent: bool,
    /// What the parameter does, in the words the editor shows.
    pub summary: &'static str,
}

impl ParamSpec {
    const fn of(name: &'static str, display_name: &'static str, kind: ParamKind) -> Self {
        Self {
            name,
            display_name,
            kind,
            required: false,
            min: None,
            max: None,
            length: None,
            length_range: None,
            allowed: &[],
            default: None,
            example: ParamValue::Json("null"),
            independent: true,
            summary: "",
        }
    }

    pub const fn number(
        name: &'static str,
        display_name: &'static str,
        min: f64,
        max: f64,
    ) -> Self {
        Self {
            min: Some(min),
            max: Some(max),
            ..Self::of(name, display_name, ParamKind::Number)
        }
    }

    pub const fn integer(
        name: &'static str,
        display_name: &'static str,
        min: u32,
        max: u32,
    ) -> Self {
        Self {
            min: Some(min as f64),
            max: Some(max as f64),
            ..Self::of(name, display_name, ParamKind::Integer)
        }
    }

    pub const fn choice(
        name: &'static str,
        display_name: &'static str,
        allowed: &'static [Choice],
    ) -> Self {
        Self {
            allowed,
            ..Self::of(name, display_name, ParamKind::Enumerated)
        }
    }

    pub const fn flag(name: &'static str, display_name: &'static str) -> Self {
        Self::of(name, display_name, ParamKind::Boolean)
    }

    /// An array of exactly `length` numbers, each inside `min..=max`.
    pub const fn numbers(
        name: &'static str,
        display_name: &'static str,
        length: usize,
        min: f64,
        max: f64,
    ) -> Self {
        Self {
            min: Some(min),
            max: Some(max),
            length: Some(length),
            ..Self::of(name, display_name, ParamKind::NumberArray)
        }
    }

    /// An array of `lengths.0..=lengths.1` numbers, each inside `min..=max`.
    pub const fn number_list(
        name: &'static str,
        display_name: &'static str,
        lengths: (usize, usize),
        min: f64,
        max: f64,
    ) -> Self {
        Self {
            min: Some(min),
            max: Some(max),
            length_range: Some(lengths),
            ..Self::of(name, display_name, ParamKind::NumberList)
        }
    }

    pub const fn object(name: &'static str, display_name: &'static str) -> Self {
        Self::of(name, display_name, ParamKind::Object)
    }

    /// Narrowband weights per output channel, each inside `min..=max`.
    pub const fn channel_mix(
        name: &'static str,
        display_name: &'static str,
        min: f64,
        max: f64,
    ) -> Self {
        Self {
            min: Some(min),
            max: Some(max),
            ..Self::of(name, display_name, ParamKind::ChannelMix)
        }
    }

    /// The value read when the key is absent, which is also the example.
    pub const fn or(self, default: ParamValue) -> Self {
        Self {
            default: Some(default),
            example: default,
            ..self
        }
    }

    /// The payload must carry this key; `example` is a valid value for it.
    pub const fn required(self, example: ParamValue) -> Self {
        Self {
            required: true,
            example,
            ..self
        }
    }

    pub const fn example(self, example: ParamValue) -> Self {
        Self { example, ..self }
    }

    /// Constrained together with another parameter.
    pub const fn joint(self) -> Self {
        Self {
            independent: false,
            ..self
        }
    }

    pub const fn about(self, summary: &'static str) -> Self {
        Self { summary, ..self }
    }

    fn range_f64(&self) -> RangeInclusive<f64> {
        self.min.unwrap_or(f64::NEG_INFINITY)..=self.max.unwrap_or(f64::INFINITY)
    }

    fn range_u32(&self) -> RangeInclusive<u32> {
        self.min.map_or(0, |m| m as u32)..=self.max.map_or(u32::MAX, |m| m as u32)
    }
}

/// The parameter object built from every default in `specs`, for a step the
/// caller wants written out in full.
pub fn default_params(specs: &[ParamSpec]) -> Result<Value, serde_json::Error> {
    let mut map = Map::new();
    for spec in specs {
        if let Some(default) = spec.default {
            map.insert(spec.name.to_string(), default.to_json()?);
        }
    }
    Ok(Value::Object(map))
}

/// The parameter object built from every example in `specs`, which satisfies
/// every constraint of every parameter at once.
pub fn example_params(specs: &[ParamSpec]) -> Result<Value, serde_json::Error> {
    let mut map = Map::new();
    for spec in specs {
        map.insert(spec.name.to_string(), spec.example.to_json()?);
    }
    Ok(Value::Object(map))
}

/// A validated view over one step's parameter object.
pub struct Params<'a> {
    op_id: &'static str,
    op_version: u32,
    map: &'a Map<String, Value>,
}

/// The JSON type name of a value, for error messages.
///
/// Shared with [`super::model::Recipe::from_json`], so the whole recipe surface
/// names a payload the same way whether the object it wanted was the recipe or
/// one operation's parameters.
pub(super) fn type_name(value: &Value) -> &'static str {
    match value {
        Value::Null => "null",
        Value::Bool(_) => "a boolean",
        Value::Number(_) => "a number",
        Value::String(_) => "a string",
        Value::Array(_) => "an array",
        Value::Object(_) => "an object",
    }
}

impl<'a> Params<'a> {
    /// Open a parameter object for an operation. A payload that is not an
    /// object is rejected here, including `null`.
    pub fn new(op: &dyn DarkroomOp, params: &'a Value) -> Result<Self, OpError> {
        match params {
            Value::Object(map) => Ok(Self {
                op_id: op.id(),
                op_version: op.version(),
                map,
            }),
            other => Err(OpError::ParamsNotObject {
                op_id: op.id(),
                op_version: op.version(),
                found: type_name(other),
            }),
        }
    }

    /// Reject any key not in `keys`. Called first in `validate_params`, so a
    /// typo in a hand-edited recipe surfaces instead of silently rendering the
    /// default.
    pub fn allow(&self, keys: &[&str]) -> Result<(), OpError> {
        for key in self.map.keys() {
            if !keys.contains(&key.as_str()) {
                return Err(OpError::UnknownParam {
                    op_id: self.op_id,
                    op_version: self.op_version,
                    key: key.clone(),
                });
            }
        }
        Ok(())
    }

    /// Reject any key `specs` does not declare.
    pub fn allow_only(&self, specs: &[ParamSpec]) -> Result<(), OpError> {
        let keys: Vec<&str> = specs.iter().map(|spec| spec.name).collect();
        self.allow(&keys)
    }

    /// The number `spec` declares: its default when absent, unless required.
    pub fn number(&self, spec: &ParamSpec) -> Result<f64, OpError> {
        match spec.default {
            Some(ParamValue::Number(default)) if !spec.required => {
                self.f64_or(spec.name, spec.range_f64(), default)
            }
            _ => self.f64_required(spec.name, spec.range_f64()),
        }
    }

    /// The integer `spec` declares: its default when absent, unless required.
    pub fn integer(&self, spec: &ParamSpec) -> Result<u32, OpError> {
        match spec.default {
            Some(ParamValue::Integer(default)) if !spec.required => {
                self.u32_or(spec.name, spec.range_u32(), default)
            }
            _ => self.u32_required(spec.name, spec.range_u32()),
        }
    }

    /// The boolean `spec` declares, `false` when absent without a default.
    pub fn flag(&self, spec: &ParamSpec) -> Result<bool, OpError> {
        let default = matches!(spec.default, Some(ParamValue::Bool(true)));
        self.bool_or(spec.name, default)
    }

    /// The choice `spec` declares, as its wire token.
    pub fn choice(&self, spec: &ParamSpec) -> Result<&'static str, OpError> {
        let allowed: Vec<&'static str> = spec.allowed.iter().map(|c| c.wire).collect();
        let default = match spec.default {
            Some(ParamValue::Text(text)) => allowed.iter().copied().find(|w| *w == text),
            _ => None,
        };
        match default {
            Some(default) => self.enum_or(spec.name, &allowed, default),
            None => {
                let value = self.get(spec.name).ok_or_else(|| self.missing(spec.name))?;
                let s = value
                    .as_str()
                    .ok_or_else(|| self.type_error(spec.name, "a string", value))?;
                allowed.iter().copied().find(|w| *w == s).ok_or_else(|| {
                    self.range_error(spec.name, format!("\"{s}\""), format!("one of {allowed:?}"))
                })
            }
        }
    }

    /// The fixed-length array `spec` declares; `None` when it is absent and
    /// has no default.
    pub fn numbers(&self, spec: &ParamSpec) -> Result<Option<Vec<f64>>, OpError> {
        let default: &[f64] = match spec.default {
            Some(ParamValue::Numbers(values)) => values,
            _ if !self.has(spec.name) => return Ok(None),
            _ => &[],
        };
        self.f64_array_or(
            spec.name,
            spec.length.unwrap_or(default.len()),
            spec.range_f64(),
            default,
        )
        .map(Some)
    }

    /// The variable-length array `spec` declares.
    pub fn number_list(&self, spec: &ParamSpec) -> Result<Vec<f64>, OpError> {
        let default: &[f64] = match spec.default {
            Some(ParamValue::Numbers(values)) => values,
            _ => &[],
        };
        let (shortest, longest) = spec.length_range.unwrap_or((0, usize::MAX));
        self.f64_list_or(spec.name, shortest..=longest, spec.range_f64(), default)
    }

    pub fn has(&self, key: &str) -> bool {
        self.map.contains_key(key)
    }

    fn get(&self, key: &str) -> Option<&'a Value> {
        self.map.get(key)
    }

    fn type_error(&self, key: &str, expected: &'static str, found: &Value) -> OpError {
        OpError::ParamType {
            op_id: self.op_id,
            op_version: self.op_version,
            key: key.to_string(),
            expected,
            found: type_name(found),
        }
    }

    fn range_error(&self, key: &str, value: String, range: String) -> OpError {
        OpError::ParamRange {
            op_id: self.op_id,
            op_version: self.op_version,
            key: key.to_string(),
            value,
            range,
        }
    }

    fn missing(&self, key: &str) -> OpError {
        OpError::MissingParam {
            op_id: self.op_id,
            op_version: self.op_version,
            key: key.to_string(),
        }
    }

    /// A finite float inside `range`, falling back to `default` when absent.
    pub fn f64_or(
        &self,
        key: &str,
        range: RangeInclusive<f64>,
        default: f64,
    ) -> Result<f64, OpError> {
        match self.get(key) {
            None => Ok(default),
            Some(value) => self.read_f64(key, value, range),
        }
    }

    /// A finite float inside `range`; the key must be present.
    pub fn f64_required(&self, key: &str, range: RangeInclusive<f64>) -> Result<f64, OpError> {
        let value = self.get(key).ok_or_else(|| self.missing(key))?;
        self.read_f64(key, value, range)
    }

    fn read_f64(
        &self,
        key: &str,
        value: &Value,
        range: RangeInclusive<f64>,
    ) -> Result<f64, OpError> {
        let n = value
            .as_f64()
            .ok_or_else(|| self.type_error(key, "a number", value))?;
        if !n.is_finite() {
            return Err(self.range_error(key, n.to_string(), "a finite number".to_string()));
        }
        if !range.contains(&n) {
            return Err(self.range_error(
                key,
                n.to_string(),
                format!("[{}, {}]", range.start(), range.end()),
            ));
        }
        Ok(n)
    }

    /// A non-negative integer inside `range`, falling back to `default` when
    /// absent.
    pub fn u32_or(
        &self,
        key: &str,
        range: RangeInclusive<u32>,
        default: u32,
    ) -> Result<u32, OpError> {
        match self.get(key) {
            None => Ok(default),
            Some(value) => self.read_u32(key, value, range),
        }
    }

    /// A non-negative integer inside `range`; the key must be present.
    pub fn u32_required(&self, key: &str, range: RangeInclusive<u32>) -> Result<u32, OpError> {
        let value = self.get(key).ok_or_else(|| self.missing(key))?;
        self.read_u32(key, value, range)
    }

    fn read_u32(
        &self,
        key: &str,
        value: &Value,
        range: RangeInclusive<u32>,
    ) -> Result<u32, OpError> {
        let n = value
            .as_u64()
            .ok_or_else(|| self.type_error(key, "a non-negative integer", value))?;
        let n = u32::try_from(n).map_err(|_| {
            self.range_error(
                key,
                n.to_string(),
                format!("[{}, {}]", range.start(), range.end()),
            )
        })?;
        if !range.contains(&n) {
            return Err(self.range_error(
                key,
                n.to_string(),
                format!("[{}, {}]", range.start(), range.end()),
            ));
        }
        Ok(n)
    }

    /// A boolean, falling back to `default` when absent.
    pub fn bool_or(&self, key: &str, default: bool) -> Result<bool, OpError> {
        match self.get(key) {
            None => Ok(default),
            Some(value) => value
                .as_bool()
                .ok_or_else(|| self.type_error(key, "a boolean", value)),
        }
    }

    /// One of `allowed`, falling back to `default` when absent. Returns the
    /// matching entry from `allowed`, so callers match on `&'static str`.
    pub fn enum_or(
        &self,
        key: &str,
        allowed: &[&'static str],
        default: &'static str,
    ) -> Result<&'static str, OpError> {
        let Some(value) = self.get(key) else {
            return Ok(default);
        };
        let s = value
            .as_str()
            .ok_or_else(|| self.type_error(key, "a string", value))?;
        allowed
            .iter()
            .find(|candidate| **candidate == s)
            .copied()
            .ok_or_else(|| self.range_error(key, format!("\"{s}\""), format!("one of {allowed:?}")))
    }

    /// A fixed-length array of finite floats, each inside `range`, falling back
    /// to `default` when absent.
    pub fn f64_array_or(
        &self,
        key: &str,
        len: usize,
        range: RangeInclusive<f64>,
        default: &[f64],
    ) -> Result<Vec<f64>, OpError> {
        let Some(value) = self.get(key) else {
            return Ok(default.to_vec());
        };
        let items = value
            .as_array()
            .ok_or_else(|| self.type_error(key, "an array of numbers", value))?;
        if items.len() != len {
            return Err(self.range_error(
                key,
                format!(
                    "{} element{}",
                    items.len(),
                    if items.len() == 1 { "" } else { "s" }
                ),
                format!("exactly {len} element{}", if len == 1 { "" } else { "s" }),
            ));
        }
        let mut out = Vec::with_capacity(len);
        for item in items {
            out.push(self.read_f64(key, item, range.clone())?);
        }
        Ok(out)
    }

    /// A variable-length array of finite floats, each inside `range`, whose
    /// length lies inside `len_range`, falling back to `default` when absent.
    ///
    /// For a payload whose length is part of its meaning — a tone curve's
    /// control points, where two points and eight points are both valid — as
    /// opposed to [`Params::f64_array_or`], whose length is fixed by the
    /// operation.
    pub fn f64_list_or(
        &self,
        key: &str,
        len_range: RangeInclusive<usize>,
        range: RangeInclusive<f64>,
        default: &[f64],
    ) -> Result<Vec<f64>, OpError> {
        let Some(value) = self.get(key) else {
            return Ok(default.to_vec());
        };
        let items = value
            .as_array()
            .ok_or_else(|| self.type_error(key, "an array of numbers", value))?;
        if !len_range.contains(&items.len()) {
            return Err(self.range_error(
                key,
                format!(
                    "{} element{}",
                    items.len(),
                    if items.len() == 1 { "" } else { "s" }
                ),
                format!("{} to {} elements", len_range.start(), len_range.end()),
            ));
        }
        let mut out = Vec::with_capacity(items.len());
        for item in items {
            out.push(self.read_f64(key, item, range.clone())?);
        }
        Ok(out)
    }
}

#[cfg(test)]
#[path = "params_tests.rs"]
mod params_tests;
