//! What the server has told the client about its devices: their
//! properties, values, number ranges, update times and frames.

use super::*;

/// Number element limits (min, max, step)
#[derive(Debug, Clone, Default)]
pub struct NumberLimits {
    pub min: Option<f64>,
    pub max: Option<f64>,
    pub step: Option<f64>,
    pub format: Option<String>,
}

pub(super) type PropertyValueMap = HashMap<(String, String, String), String>;

pub(super) type NumberLimitsMap = HashMap<(String, String, String), NumberLimits>;

pub(super) type BlobMap = HashMap<(String, String, String), Vec<u8>>;

/// Milliseconds since UNIX epoch when a property last received a `set*Vector` update.
pub(super) type PropertyUpdateMap = HashMap<(String, String), u64>;

/// One connection's property state, written by its reader and read by the
/// device wrappers. Everything is cleared on disconnect.
#[derive(Debug, Default)]
pub(super) struct PropertyStore {
    pub(super) devices: HashMap<String, IndiDevice>,
    pub(super) properties: HashMap<(String, String), IndiProperty>,
    pub(super) values: PropertyValueMap,
    pub(super) updated_ms: PropertyUpdateMap,
    pub(super) limits: NumberLimitsMap,
    /// The last frame each BLOB element sent, until it is taken.
    pub(super) blobs: BlobMap,
}

pub(super) type SharedStore = Arc<RwLock<PropertyStore>>;

fn key3(device: &str, property: &str, element: &str) -> (String, String, String) {
    (
        device.to_string(),
        property.to_string(),
        element.to_string(),
    )
}

impl PropertyStore {
    /// A `def*Vector`: the property is (re)defined with no elements yet, and
    /// its device is known from now on.
    pub(super) fn define(&mut self, property: IndiProperty) {
        self.devices
            .entry(property.device.clone())
            .or_insert_with(|| IndiDevice {
                name: property.device.clone(),
            });
        self.properties
            .insert((property.device.clone(), property.name.clone()), property);
    }

    /// A `def*` element inside a `def*Vector`.
    pub(super) fn define_element(
        &mut self,
        device: &str,
        property: &str,
        element: &str,
        label: String,
    ) {
        if let Some(prop) = map_get_mut_2(&mut self.properties, device, property) {
            prop.elements.push(element.to_string());
            prop.element_labels.push(label);
        }
    }

    pub(super) fn set_limits(
        &mut self,
        device: &str,
        property: &str,
        element: &str,
        limits: NumberLimits,
    ) {
        self.limits.insert(key3(device, property, element), limits);
    }

    /// A range sent with a `oneNumber`: the parts it gives replace the
    /// known ones.
    pub(super) fn update_limits(
        &mut self,
        device: &str,
        property: &str,
        element: &str,
        min: Option<f64>,
        max: Option<f64>,
        step: Option<f64>,
    ) {
        let limits = self
            .limits
            .entry(key3(device, property, element))
            .or_default();
        limits.min = min.or(limits.min);
        limits.max = max.or(limits.max);
        limits.step = step.or(limits.step);
    }

    pub(super) fn set_state(&mut self, device: &str, property: &str, state: IndiPropertyState) {
        if let Some(p) = map_get_mut_2(&mut self.properties, device, property) {
            p.state = state;
        }
    }

    pub(super) fn set_switch_rule(&mut self, device: &str, property: &str, rule: IndiSwitchRule) {
        if let Some(p) = map_get_mut_2(&mut self.properties, device, property) {
            p.switch_rule = Some(rule);
        }
    }

    pub(super) fn set_value(&mut self, device: &str, property: &str, element: &str, text: String) {
        self.values.insert(key3(device, property, element), text);
    }

    /// Records that the server sent something for the property now.
    pub(super) fn touch(&mut self, device: &str, property: &str) {
        self.updated_ms.insert(
            (device.to_string(), property.to_string()),
            current_time_ms(),
        );
    }

    pub(super) fn keep_blob(&mut self, device: &str, property: &str, element: &str, data: Vec<u8>) {
        self.blobs.insert(key3(device, property, element), data);
    }

    pub(super) fn take_blob(
        &mut self,
        device: &str,
        property: &str,
        element: &str,
    ) -> Option<Vec<u8>> {
        self.blobs.remove(&key3(device, property, element))
    }

    /// A `delProperty`: the property and everything known about it go, or
    /// with no property named, the whole device.
    pub(super) fn delete(&mut self, device: &str, property: Option<&str>) {
        let gone = |(owner, name): (&String, &String)| {
            owner == device && property.is_none_or(|property| name == property)
        };
        self.properties.retain(|(d, p), _| !gone((d, p)));
        self.updated_ms.retain(|(d, p), _| !gone((d, p)));
        self.values.retain(|(d, p, _), _| !gone((d, p)));
        self.limits.retain(|(d, p, _), _| !gone((d, p)));
        self.blobs.retain(|(d, p, _), _| !gone((d, p)));
        if property.is_none() {
            self.devices.remove(device);
        }
    }

    pub(super) fn clear(&mut self) {
        *self = Self::default();
    }

    pub(super) fn property(&self, device: &str, property: &str) -> Option<&IndiProperty> {
        map_get_2(&self.properties, device, property)
    }

    pub(super) fn properties_of(&self, device: &str) -> Vec<IndiProperty> {
        self.properties
            .iter()
            .filter(|((owner, _), _)| owner == device)
            .map(|(_, prop)| prop.clone())
            .collect()
    }

    pub(super) fn has_any_property(&self, device: &str) -> bool {
        self.properties.keys().any(|(owner, _)| owner == device)
    }

    pub(super) fn value(&self, device: &str, property: &str, element: &str) -> Option<&String> {
        map_get_3(&self.values, device, property, element)
    }

    pub(super) fn limits(
        &self,
        device: &str,
        property: &str,
        element: &str,
    ) -> Option<&NumberLimits> {
        map_get_3(&self.limits, device, property, element)
    }

    pub(super) fn updated_ms(&self, device: &str, property: &str) -> Option<u64> {
        map_get_2(&self.updated_ms, device, property).copied()
    }
}
