//! A value one owner puts in place and every holder of a clone reads when it
//! uses it.

use parking_lot::Mutex;
use std::sync::Arc;

/// An optional value shared by clones: the owner fills or empties it, and
/// each reader sees what it holds at the moment it asks.
pub struct SharedSlot<T>(Arc<Mutex<Option<T>>>);

impl<T> Clone for SharedSlot<T> {
    fn clone(&self) -> Self {
        Self(self.0.clone())
    }
}

impl<T> Default for SharedSlot<T> {
    fn default() -> Self {
        Self(Arc::new(Mutex::new(None)))
    }
}

impl<T: Clone> SharedSlot<T> {
    /// Put `value` in the slot and return what it held.
    pub fn replace(&self, value: T) -> Option<T> {
        self.0.lock().replace(value)
    }

    pub fn get(&self) -> Option<T> {
        self.0.lock().clone()
    }

    /// Empty the slot and return what it held.
    pub fn take(&self) -> Option<T> {
        self.0.lock().take()
    }
}

#[cfg(test)]
mod tests {
    use super::SharedSlot;

    #[test]
    fn clones_share_one_value() {
        let owner = SharedSlot::default();
        let reader = owner.clone();
        assert_eq!(reader.get(), None);
        assert_eq!(owner.replace(1), None);
        assert_eq!(reader.get(), Some(1));
        assert_eq!(owner.replace(2), Some(1));
        assert_eq!(reader.take(), Some(2));
        assert_eq!(owner.get(), None);
    }
}
