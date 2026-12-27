// Workspace discovery, switching, recent workspace history, persisted theme,
// and strict dev/production environment separation.
// Spec: APP-1, APP-4, DEV-2, DEV-3, DEV-4

use std::ffi::OsStr;
use std::fs;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::error::{AtlasError, AtlasResult};
use crate::git_cmd::is_git_repo;

pub const PRODUCTION_IDENTIFIER: &str = "com.madsbuch.atlas";
pub const DEV_IDENTIFIER: &str = "com.madsbuch.atlas.dev";
const MAX_RECENT_WORKSPACES: usize = 12;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AppPrefs {
    pub active_workspace: Option<String>,
    pub recent_workspaces: Vec<String>,
    pub theme: String,
}

impl Default for AppPrefs {
    fn default() -> Self {
        Self {
            active_workspace: None,
            recent_workspaces: Vec::new(),
            theme: "system".to_string(),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WorkspaceSummary {
    pub path: String,
    pub name: String,
    pub is_git_repo: bool,
    pub has_spec: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BootstrapPayload {
    pub workspace: Option<WorkspaceSummary>,
    pub recent_workspaces: Vec<String>,
    pub theme: String,
    pub is_dev: bool,
}

pub fn normalize_theme(theme: &str) -> String {
    match theme {
        "light" | "dark" | "system" => theme.to_string(),
        _ => "system".to_string(),
    }
}

pub fn summarize_workspace(dir: &Path) -> AtlasResult<WorkspaceSummary> {
    let canonical = fs::canonicalize(dir).map_err(|err| {
        AtlasError::msg(format!(
            "Workspace folder \"{}\" cannot be opened: {err}",
            dir.display()
        ))
    })?;
    if !canonical.is_dir() {
        return Err(AtlasError::msg(format!(
            "\"{}\" is not a directory.",
            canonical.display()
        )));
    }
    let name = canonical
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_else(|| canonical.to_string_lossy().into_owned());
    let has_spec = canonical.join(".spec").is_dir();
    let git = is_git_repo(&canonical);
    Ok(WorkspaceSummary {
        path: canonical.to_string_lossy().into_owned(),
        name,
        is_git_repo: git,
        has_spec,
    })
}

pub fn load_prefs(config_dir: &Path) -> AppPrefs {
    let file = config_dir.join("prefs.json");
    let Ok(raw) = fs::read_to_string(file) else {
        return AppPrefs::default();
    };
    let mut prefs: AppPrefs = serde_json::from_str(&raw).unwrap_or_default();
    prefs.theme = normalize_theme(&prefs.theme);
    prefs
}

pub fn save_prefs(config_dir: &Path, prefs: &AppPrefs) -> AtlasResult<()> {
    fs::create_dir_all(config_dir)?;
    let file = config_dir.join("prefs.json");
    let json = serde_json::to_string_pretty(prefs)?;
    fs::write(file, format!("{json}\n"))?;
    Ok(())
}

pub fn record_recent_workspace(prefs: &mut AppPrefs, canonical_path: &str) {
    prefs.active_workspace = Some(canonical_path.to_string());
    prefs
        .recent_workspaces
        .retain(|item| item != canonical_path);
    prefs
        .recent_workspaces
        .insert(0, canonical_path.to_string());
    if prefs.recent_workspaces.len() > MAX_RECENT_WORKSPACES {
        prefs.recent_workspaces.truncate(MAX_RECENT_WORKSPACES);
    }
}

pub fn resolve_initial_workspace(cli_arg: Option<&str>, prefs: &AppPrefs) -> Option<PathBuf> {
    if let Some(arg) = cli_arg {
        let candidate = PathBuf::from(arg);
        if candidate.is_dir() {
            return Some(candidate);
        }
        if candidate.is_file() {
            if let Some(parent) = candidate.parent() {
                return Some(parent.to_path_buf());
            }
        }
    }
    if let Some(saved) = &prefs.active_workspace {
        let path = PathBuf::from(saved);
        if path.is_dir() {
            return Some(path);
        }
    }
    std::env::current_dir().ok().filter(|p| p.is_dir())
}

/// Refuses to let a debug build start under the production identifier (`com.madsbuch.atlas`)
/// so `cargo run` or a misconfigured dev launch can never touch the installed RPM's data,
/// WebView storage, or D-Bus/Wayland identity.
// Spec: DEV-2
pub fn check_startup_identifier(identifier: &str, is_debug_build: bool) -> AtlasResult<()> {
    if is_debug_build && identifier == PRODUCTION_IDENTIFIER {
        return Err(AtlasError::msg(format!(
            "Refusing to run a debug build under the production identifier ({PRODUCTION_IDENTIFIER}), \
             which would share state with the installed Atlas app. Start development builds with \
             `bun run tauri dev` (or `bun run app`) so they run as \"Atlas Dev\" ({DEV_IDENTIFIER})."
        )));
    }
    Ok(())
}

/// Resolves the directory where preferences and spec rework drafts live.
/// Debug builds always isolate state inside a `dev/` subdirectory (or `ATLAS_DATA_DIR`
/// when set); release builds ignore `ATLAS_DATA_DIR` and use the production config root.
// Spec: DEV-3
pub fn resolve_state_dir(
    base_config_dir: &Path,
    is_debug_build: bool,
    env_override: Option<&OsStr>,
) -> PathBuf {
    if is_debug_build {
        if let Some(custom) = env_override {
            if !custom.is_empty() {
                return PathBuf::from(custom);
            }
        }
        return base_config_dir.join("dev");
    }
    base_config_dir.to_path_buf()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::OsString;

    // Spec: DEV-2, DEV-3
    #[test]
    fn enforces_debug_identifier_guard_and_isolated_dev_state_directory() {
        assert!(check_startup_identifier(PRODUCTION_IDENTIFIER, true).is_err());
        assert!(check_startup_identifier(DEV_IDENTIFIER, true).is_ok());
        assert!(check_startup_identifier(PRODUCTION_IDENTIFIER, false).is_ok());

        let base = Path::new("/home/mads/.config/com.madsbuch.atlas.dev");
        assert_eq!(
            resolve_state_dir(base, true, None),
            PathBuf::from("/home/mads/.config/com.madsbuch.atlas.dev/dev")
        );

        let throwaway = OsString::from("/tmp/atlas-dev-sandbox");
        assert_eq!(
            resolve_state_dir(base, true, Some(throwaway.as_os_str())),
            PathBuf::from("/tmp/atlas-dev-sandbox")
        );

        let prod_base = Path::new("/home/mads/.config/com.madsbuch.atlas");
        // Release builds must ignore ATLAS_DATA_DIR and never append /dev.
        assert_eq!(
            resolve_state_dir(prod_base, false, Some(throwaway.as_os_str())),
            PathBuf::from("/home/mads/.config/com.madsbuch.atlas")
        );
    }
}
