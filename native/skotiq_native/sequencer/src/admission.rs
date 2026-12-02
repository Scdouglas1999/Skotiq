//! Which equipment operations may run at the same time.
//!
//! An operation of a class runs only while it holds that class's
//! [`Admission`]; a second one of the same class is turned away until the
//! first lets go. The record is the executor's: a run's own autofocus (its
//! node, triggers, flip and recovery refocus) and the operator's one-shot
//! operations ask the same record, so they never sweep one focuser twice.

use parking_lot::Mutex;
use std::sync::Arc;

/// Operations that may not overlap one another.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AdmissionClass {
    /// Autofocus and focuser backlash calibration: they drive the camera
    /// and focuser together.
    Focus,
    /// Centering on a target outside a run.
    Centering,
    /// Three-point and all-sky polar alignment.
    Polar,
}

impl AdmissionClass {
    const COUNT: usize = 3;
    const ALL: [Self; Self::COUNT] = [Self::Focus, Self::Centering, Self::Polar];

    /// The operation in the operator's words.
    pub fn describe(self) -> &'static str {
        match self {
            Self::Focus => "an autofocus or backlash calibration",
            Self::Centering => "a centering",
            Self::Polar => "a polar alignment",
        }
    }

    fn index(self) -> usize {
        match self {
            Self::Focus => 0,
            Self::Centering => 1,
            Self::Polar => 2,
        }
    }
}

/// The classes in use. Clones share one record.
#[derive(Clone, Default)]
pub struct AdmissionRecord {
    held: Arc<Mutex<[bool; AdmissionClass::COUNT]>>,
}

impl std::fmt::Debug for AdmissionRecord {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("AdmissionRecord")
            .field("held", &*self.held.lock())
            .finish()
    }
}

impl AdmissionRecord {
    /// Take `class`, or `None` while something else holds it.
    pub fn try_admit(&self, class: AdmissionClass) -> Option<Admission> {
        let mut held = self.held.lock();
        let slot = &mut held[class.index()];
        if *slot {
            return None;
        }
        *slot = true;
        Some(Admission {
            record: self.clone(),
            class,
        })
    }

    /// Whether something holds `class`.
    pub fn is_held(&self, class: AdmissionClass) -> bool {
        self.held.lock()[class.index()]
    }

    /// A class something holds, if any.
    pub fn any_held(&self) -> Option<AdmissionClass> {
        let held = self.held.lock();
        AdmissionClass::ALL
            .into_iter()
            .find(|class| held[class.index()])
    }
}

/// A held class; dropping it lets the next operation of the class in.
#[must_use = "the class is released as soon as the admission is dropped"]
pub struct Admission {
    record: AdmissionRecord,
    class: AdmissionClass,
}

impl Admission {
    pub fn class(&self) -> AdmissionClass {
        self.class
    }
}

impl std::fmt::Debug for Admission {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Admission")
            .field("class", &self.class)
            .finish()
    }
}

impl Drop for Admission {
    fn drop(&mut self) {
        self.record.held.lock()[self.class.index()] = false;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_class_admits_one_operation_at_a_time() {
        let record = AdmissionRecord::default();
        let first = record.try_admit(AdmissionClass::Focus).expect("idle");
        assert!(record.try_admit(AdmissionClass::Focus).is_none());
        assert!(record.is_held(AdmissionClass::Focus));
        drop(first);
        assert!(!record.is_held(AdmissionClass::Focus));
        assert!(record.try_admit(AdmissionClass::Focus).is_some());
    }

    #[test]
    fn classes_do_not_turn_each_other_away() {
        let record = AdmissionRecord::default();
        let _focus = record.try_admit(AdmissionClass::Focus).expect("idle");
        let _centering = record.try_admit(AdmissionClass::Centering).expect("free");
        let _polar = record.try_admit(AdmissionClass::Polar).expect("free");
    }

    #[test]
    fn two_records_are_independent_and_clones_share_one() {
        let record = AdmissionRecord::default();
        let _held = record.try_admit(AdmissionClass::Focus).expect("idle");
        assert!(record.clone().try_admit(AdmissionClass::Focus).is_none());
        assert!(AdmissionRecord::default()
            .try_admit(AdmissionClass::Focus)
            .is_some());
    }
}
