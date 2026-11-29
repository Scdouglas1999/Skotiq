//! The JSON files the native side keeps in the host's profile directory:
//! `profiles.json`, `settings.json` and `platesolver.json`, each one
//! [`JsonStore`].

use crate::state::EquipmentProfile;
use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use skotiq_imaging::atomic_file::{replace_file, Replace, ReplaceError};
use std::fs;
use std::marker::PhantomData;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, PoisonError};

/// One JSON document on disk. A missing or unreadable file reads as
/// `T::default()`; a save writes a sibling and renames it into place.
pub(crate) struct JsonStore<T> {
    path: PathBuf,
    name: &'static str,
    /// Held by every save, so two writers never share the staged file and an
    /// edit is not lost to a concurrent one.
    writing: Mutex<()>,
    _document: PhantomData<fn() -> T>,
}

impl<T: Serialize + DeserializeOwned + Default> JsonStore<T> {
    /// The store for `file_name` in `dir`, creating `dir` when it is missing.
    pub(crate) fn open(dir: &Path, file_name: &'static str) -> Result<Self, String> {
        if !dir.exists() {
            fs::create_dir_all(dir)
                .map_err(|e| format!("Failed to create storage directory: {}", e))?;
        }
        Ok(Self {
            path: dir.join(file_name),
            name: file_name,
            writing: Mutex::new(()),
            _document: PhantomData,
        })
    }

    pub(crate) fn load(&self) -> Result<T, String> {
        if !self.path.exists() {
            return Ok(T::default());
        }
        let data = fs::read_to_string(&self.path)
            .map_err(|e| format!("Failed to read {}: {}", self.name, e))?;
        match serde_json::from_str(&data) {
            Ok(document) => Ok(document),
            // Builds that wrote in place could leave half a file after a
            // crash. What it held is lost either way; refusing it would
            // refuse every later save too.
            Err(e) => {
                tracing::warn!(
                    "{} is not readable JSON ({}); starting it over",
                    self.path.display(),
                    e
                );
                Ok(T::default())
            }
        }
    }

    pub(crate) fn save(&self, document: &T) -> Result<(), String> {
        let _writing = self.writing.lock().unwrap_or_else(PoisonError::into_inner);
        self.write(document)
    }

    fn write(&self, document: &T) -> Result<(), String> {
        let json = serde_json::to_string_pretty(document)
            .map_err(|e| format!("Failed to serialize {}: {}", self.name, e))?;
        let staged = self.path.with_file_name(format!("{}.tmp", self.name));
        replace_file(&self.path, &staged, Replace::DURABLE, |staged| {
            fs::write(staged, &json)
        })
        .map_err(|e| {
            let error = match e {
                ReplaceError::Write { error, .. } | ReplaceError::Place { error, .. } => error,
            };
            format!("Failed to write {}: {}", self.name, error)
        })
    }

    /// Load the document, change it with `edit`, and save it.
    pub(crate) fn update<R>(
        &self,
        edit: impl FnOnce(&mut T) -> Result<R, String>,
    ) -> Result<R, String> {
        let _writing = self.writing.lock().unwrap_or_else(PoisonError::into_inner);
        let mut document = self.load()?;
        let result = edit(&mut document)?;
        self.write(&document)?;
        Ok(result)
    }
}

/// `profiles.json`.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub(crate) struct ProfilesFile {
    pub(crate) profiles: Vec<EquipmentProfile>,
}

pub(crate) type ProfileStore = JsonStore<ProfilesFile>;

impl ProfileStore {
    pub(crate) fn open_in(dir: &Path) -> Result<Self, String> {
        Self::open(dir, "profiles.json")
    }

    pub(crate) fn load_profiles(&self) -> Result<Vec<EquipmentProfile>, String> {
        Ok(self.load()?.profiles)
    }

    /// Save `profile`, replacing the one with its id.
    pub(crate) fn save_profile(&self, profile: &EquipmentProfile) -> Result<(), String> {
        self.update(|file| {
            file.profiles.retain(|p| p.id != profile.id);
            file.profiles.push(profile.clone());
            Ok(())
        })
    }

    pub(crate) fn delete_profile(&self, profile_id: &str) -> Result<(), String> {
        self.update(|file| {
            let before = file.profiles.len();
            file.profiles.retain(|p| p.id != profile_id);
            if file.profiles.len() == before {
                return Err(format!("Profile not found: {}", profile_id));
            }
            Ok(())
        })
    }

    pub(crate) fn get_profile(&self, profile_id: &str) -> Result<EquipmentProfile, String> {
        self.load_profiles()?
            .into_iter()
            .find(|p| p.id == profile_id)
            .ok_or_else(|| format!("Profile not found: {}", profile_id))
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ObserverLocation {
    pub latitude: f64,
    pub longitude: f64,
    pub elevation: f64,
}

/// `settings.json`: the observing site is the only value native code keeps
/// there. `theme`, `language` and `auto_connect` are still written because
/// older builds require them to read the file; nothing reads them.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub(crate) struct SettingsFile {
    location: Option<ObserverLocation>,
    #[serde(default = "SettingsFile::legacy_theme")]
    theme: String,
    #[serde(default = "SettingsFile::legacy_language")]
    language: String,
    #[serde(default = "SettingsFile::legacy_auto_connect")]
    auto_connect: bool,
}

impl SettingsFile {
    fn legacy_theme() -> String {
        "dark".to_string()
    }

    fn legacy_language() -> String {
        "en".to_string()
    }

    fn legacy_auto_connect() -> bool {
        true
    }
}

impl Default for SettingsFile {
    fn default() -> Self {
        Self {
            location: None,
            theme: Self::legacy_theme(),
            language: Self::legacy_language(),
            auto_connect: Self::legacy_auto_connect(),
        }
    }
}

pub(crate) type SettingsStore = JsonStore<SettingsFile>;

impl SettingsStore {
    pub(crate) fn open_in(dir: &Path) -> Result<Self, String> {
        Self::open(dir, "settings.json")
    }

    /// The observing site the file records.
    pub(crate) fn load_location(&self) -> Result<Option<ObserverLocation>, String> {
        Ok(self.load()?.location)
    }

    /// Record `location` as the observing site, keeping the rest of the file.
    pub(crate) fn save_location(&self, location: Option<ObserverLocation>) -> Result<(), String> {
        self.update(|file| {
            file.location = location;
            Ok(())
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::TempDir;

    /// The file older builds wrote loads its site; saving a site keeps the
    /// keys those builds require to read the file back.
    #[test]
    fn settings_file_stays_readable_both_ways() {
        let temp_dir = TempDir::new().unwrap();
        let path = temp_dir.path().join("settings.json");
        std::fs::write(
            &path,
            r#"{"location":{"latitude":41.5,"longitude":-71.25,"elevation":30.0},
               "theme":"light","language":"de","auto_connect":false}"#,
        )
        .unwrap();
        let storage = SettingsStore::open_in(temp_dir.path()).unwrap();
        let site = storage.load_location().unwrap().expect("site");
        assert_eq!((site.latitude, site.longitude), (41.5, -71.25));

        storage.save_location(None).unwrap();
        let written: serde_json::Value =
            serde_json::from_str(&std::fs::read_to_string(&path).unwrap()).unwrap();
        assert_eq!(
            written,
            serde_json::json!({
                "location": null,
                "theme": "light",
                "language": "de",
                "auto_connect": false,
            })
        );

        std::fs::write(&path, r#"{"location":null}"#).unwrap();
        storage
            .save_location(Some(ObserverLocation {
                latitude: 10.0,
                longitude: 20.0,
                elevation: 0.0,
            }))
            .unwrap();
        let written: serde_json::Value =
            serde_json::from_str(&std::fs::read_to_string(&path).unwrap()).unwrap();
        for key in ["theme", "language", "auto_connect"] {
            assert!(written.get(key).is_some(), "{key} missing: {written}");
        }
    }

    fn profile(id: &str) -> EquipmentProfile {
        EquipmentProfile {
            id: id.to_string(),
            name: "Test Profile".to_string(),
            camera_id: Some("camera1".to_string()),
            mount_id: None,
            focuser_id: None,
            filter_wheel_id: None,
            guider_id: None,
            guide_camera_id: None,
            guide_focal_length_mm: None,
            rotator_id: None,
            dome_id: None,
            weather_id: None,
            safety_monitor_id: None,
            cover_calibrator_id: None,
            telescope_focal_length: 1000.0,
            telescope_aperture: 200.0,
        }
    }

    #[test]
    fn test_save_and_load_profile() {
        let temp_dir = TempDir::new().unwrap();
        let storage = ProfileStore::open_in(temp_dir.path()).unwrap();

        storage.save_profile(&profile("test-profile")).unwrap();

        let loaded = storage.load_profiles().unwrap();
        assert_eq!(loaded.len(), 1);
        assert_eq!(loaded[0].id, "test-profile");

        let retrieved = storage.get_profile("test-profile").unwrap();
        assert_eq!(retrieved.name, "Test Profile");
    }

    /// A file cut short by a crash in an older build reads as empty, and the
    /// next save replaces it.
    #[test]
    fn a_truncated_file_does_not_lock_the_store() {
        let temp_dir = TempDir::new().unwrap();
        std::fs::write(
            temp_dir.path().join("profiles.json"),
            r#"{"profiles":[{"id":"a","na"#,
        )
        .unwrap();
        let storage = ProfileStore::open_in(temp_dir.path()).unwrap();
        assert!(storage.load_profiles().unwrap().is_empty());
        storage.save_profile(&profile("b")).unwrap();
        assert_eq!(storage.get_profile("b").unwrap().id, "b");
    }

    /// A save puts a complete new file in place by rename: it never writes
    /// into the old one, so a crash cannot leave half a file.
    #[cfg(unix)]
    #[test]
    fn a_save_replaces_the_file_instead_of_writing_into_it() {
        use std::os::unix::fs::PermissionsExt;
        let temp_dir = TempDir::new().unwrap();
        let path = temp_dir.path().join("settings.json");
        std::fs::write(&path, r#"{"location":null}"#).unwrap();
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o444)).unwrap();
        let storage = SettingsStore::open_in(temp_dir.path()).unwrap();
        storage
            .save_location(Some(ObserverLocation {
                latitude: 1.0,
                longitude: 2.0,
                elevation: 3.0,
            }))
            .unwrap();
        assert_eq!(storage.load_location().unwrap().unwrap().longitude, 2.0);
        let names: Vec<_> = std::fs::read_dir(temp_dir.path())
            .unwrap()
            .map(|e| e.unwrap().file_name())
            .collect();
        assert_eq!(names, vec![std::ffi::OsString::from("settings.json")]);
    }

    #[test]
    fn test_delete_profile() {
        let temp_dir = TempDir::new().unwrap();
        let storage = ProfileStore::open_in(temp_dir.path()).unwrap();

        storage.save_profile(&profile("test-profile")).unwrap();
        storage.delete_profile("test-profile").unwrap();

        assert_eq!(storage.load_profiles().unwrap().len(), 0);
    }
}
