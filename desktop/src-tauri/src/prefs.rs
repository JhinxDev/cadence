//! Small shell preferences that have to be known before the web page loads.

use serde::{Deserialize, Serialize};
use std::fs;
use std::path::PathBuf;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Prefs {
    pub mini_always_on_top: bool,
}

impl Default for Prefs {
    fn default() -> Self {
        Self {
            mini_always_on_top: true,
        }
    }
}

pub struct PrefsStore {
    path: PathBuf,
}

impl PrefsStore {
    pub fn new(path: PathBuf) -> Self {
        Self { path }
    }

    pub fn load(&self) -> Prefs {
        fs::read_to_string(&self.path)
            .ok()
            .and_then(|raw| serde_json::from_str(&raw).ok())
            .unwrap_or_default()
    }

    pub fn save(&self, prefs: &Prefs) {
        if let Ok(json) = serde_json::to_string(prefs) {
            let temporary = self.path.with_extension("json.tmp");
            if fs::write(&temporary, json).is_ok() {
                let _ = fs::rename(&temporary, &self.path);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_pin_survives_a_restart_and_defaults_to_on() {
        let path = std::env::temp_dir().join(format!("cadence-prefs-{}.json", std::process::id()));
        let _ = fs::remove_file(&path);
        let store = PrefsStore::new(path.clone());
        assert!(store.load().mini_always_on_top);
        store.save(&Prefs {
            mini_always_on_top: false,
        });
        assert!(!PrefsStore::new(path.clone()).load().mini_always_on_top);
        let _ = fs::remove_file(path);
    }
}
