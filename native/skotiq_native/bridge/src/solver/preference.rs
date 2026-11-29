//! The operator's plate-solver choice: the executable and catalog paths they
//! set and which solver runs. Kept in `platesolver.json` in the host's profile
//! directory and handed to `skotiq_platesolve`, which every solve reads.

use crate::storage::JsonStore;
use serde::{Deserialize, Serialize};
use std::path::Path;
use std::sync::OnceLock;

/// The plate-solver settings as saved and as the app reads and writes them.
/// An empty path means "find it": standard install locations, or for the
/// catalog the folder next to the executable.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PlateSolverPreference {
    /// ASTAP executable.
    #[serde(default)]
    pub astap_path: String,
    /// Astrometry.net `solve-field`.
    #[serde(default)]
    pub astrometry_path: String,
    /// ASTAP star catalog directory.
    #[serde(default)]
    pub catalog_path: String,
    /// `"astap" | "astrometry" | "auto"`. `auto` tries ASTAP first,
    /// Astrometry.net second.
    #[serde(default = "default_solver_choice")]
    pub solver_choice: String,
}

fn default_solver_choice() -> String {
    "auto".to_string()
}

impl Default for PlateSolverPreference {
    fn default() -> Self {
        Self {
            astap_path: String::new(),
            astrometry_path: String::new(),
            catalog_path: String::new(),
            solver_choice: default_solver_choice(),
        }
    }
}

fn named(path: &str) -> Option<&str> {
    Some(path).filter(|p| !p.is_empty())
}

impl PlateSolverPreference {
    pub(crate) fn astap(&self) -> Option<&str> {
        named(&self.astap_path)
    }

    pub(crate) fn astrometry(&self) -> Option<&str> {
        named(&self.astrometry_path)
    }

    pub(crate) fn catalog(&self) -> Option<&str> {
        named(&self.catalog_path)
    }
}

static STORE: OnceLock<JsonStore<PlateSolverPreference>> = OnceLock::new();

fn store() -> Result<&'static JsonStore<PlateSolverPreference>, String> {
    STORE
        .get()
        .ok_or_else(|| "Plate-solver storage not initialized".to_string())
}

/// Open `platesolver.json` in `dir` and make the saved choice live.
pub(crate) fn open(dir: &Path) -> Result<(), String> {
    STORE
        .set(JsonStore::open(dir, "platesolver.json")?)
        .map_err(|_| "Plate-solver storage already initialized".to_string())?;
    if let Ok(pref) = load() {
        apply(&pref);
        tracing::info!(
            "Plate-solver preference loaded at startup: astap={:?} catalog={:?}",
            pref.astap().unwrap_or("(auto)"),
            pref.catalog().unwrap_or("(auto)"),
        );
    }
    Ok(())
}

/// The saved choice; defaults when nothing was saved.
pub(crate) fn load() -> Result<PlateSolverPreference, String> {
    store()?.load()
}

/// Hand the solver crate `pref`.
fn apply(pref: &PlateSolverPreference) {
    skotiq_platesolve::set_solver_preference(
        pref.astap(),
        pref.astrometry(),
        pref.catalog(),
        Some(pref.solver_choice.as_str()),
    );
}

/// Make `pref` the operator's solver choice: live at once, then saved.
/// Live first, so the paths just set are honored this session even if the
/// storage write fails.
pub(crate) fn save(pref: &PlateSolverPreference) -> Result<(), String> {
    apply(pref);
    store()?.save(pref)
}

/// A plate-solver store for this test process. One directory outlives every
/// test in the binary: the store is opened once per process, so a test that
/// opened it in its own `TempDir` would delete it under every later test.
#[cfg(test)]
pub(crate) fn open_for_tests() {
    static DIR: OnceLock<tempfile::TempDir> = OnceLock::new();
    let dir = DIR.get_or_init(|| tempfile::TempDir::new().expect("create platesolver store"));
    let _ = open(dir.path());
}
