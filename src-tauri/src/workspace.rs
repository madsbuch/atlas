// Workspace discovery, safe home/root guards, 1-level directory browser,
// recent workspace history, persisted theme, and dev/production separation.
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
const MAX_DIRECTORY_ENTRIES: usize = 250;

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

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DirectoryEntry {
    pub name: String,
    pub path: String,
    pub is_git_repo: bool,
    pub has_spec: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DirectoryListingPayload {
    pub current_path: String,
    pub parent_path: Option<String>,
    pub can_open_current: bool,
    pub entries: Vec<DirectoryEntry>,
}

// Spec: APP-4
pub fn normalize_theme(theme: &str) -> String {
    match theme {
        "light" | "dark" | "system" => theme.to_string(),
        other if other.starts_with("ext:") && other.len() <= 160 => other.to_string(),
        _ => "system".to_string(),
    }
}

pub fn user_home_dir() -> Option<PathBuf> {
    let raw = std::env::var_os("HOME").or_else(|| std::env::var_os("USERPROFILE"))?;
    if raw.is_empty() {
        return None;
    }
    let path = PathBuf::from(raw);
    Some(fs::canonicalize(&path).unwrap_or(path))
}

/// Returns `true` for `$HOME`, `/`, and broad OS root directories that must
/// never be opened recursively as an editor workspace.
// Spec: APP-1
pub fn is_broad_system_or_home_dir(dir: &Path) -> bool {
    is_broad_dir_with_home(dir, user_home_dir().as_deref())
}

fn is_broad_dir_with_home(dir: &Path, home: Option<&Path>) -> bool {
    let canonical = fs::canonicalize(dir).unwrap_or_else(|_| dir.to_path_buf());
    if canonical.parent().is_none() {
        return true;
    }
    if let Some(h) = home {
        let canon_home = fs::canonicalize(h).unwrap_or_else(|_| h.to_path_buf());
        if canonical == canon_home {
            return true;
        }
    }
    const SYSTEM_ROOTS: &[&str] = &[
        "/home", "/Users", "/root", "/tmp", "/var", "/usr", "/etc", "/opt", "/proc", "/sys",
        "/dev", "/run",
    ];
    let as_str = canonical.to_string_lossy();
    SYSTEM_ROOTS.iter().any(|&root| as_str == root)
}

// Spec: APP-1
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
    if is_broad_system_or_home_dir(&canonical) {
        return Err(AtlasError::msg(format!(
            "Refusing to open home or system root folder \"{}\" as a workspace. Pick a project folder inside it instead.",
            canonical.display()
        )));
    }
    let name = canonical
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_else(|| canonical.to_string_lossy().into_owned());
    let has_spec = canonical.join(".spec").is_dir();
    let git = canonical.join(".git").exists() || is_git_repo(&canonical);
    Ok(WorkspaceSummary {
        path: canonical.to_string_lossy().into_owned(),
        name,
        is_git_repo: git,
        has_spec,
    })
}

pub fn sanitize_prefs(prefs: &mut AppPrefs, home: Option<&Path>) -> bool {
    let mut changed = false;
    let normalized_theme = normalize_theme(&prefs.theme);
    if normalized_theme != prefs.theme {
        prefs.theme = normalized_theme;
        changed = true;
    }
    if let Some(active) = &prefs.active_workspace {
        if is_broad_dir_with_home(Path::new(active), home) {
            prefs.active_workspace = None;
            changed = true;
        }
    }
    let before_len = prefs.recent_workspaces.len();
    prefs
        .recent_workspaces
        .retain(|p| !is_broad_dir_with_home(Path::new(p), home));
    if prefs.recent_workspaces.len() != before_len {
        changed = true;
    }
    if prefs.active_workspace.is_none() {
        if let Some(first_valid) = prefs
            .recent_workspaces
            .iter()
            .find(|p| Path::new(p.as_str()).is_dir())
            .cloned()
        {
            prefs.active_workspace = Some(first_valid);
            changed = true;
        }
    }
    changed
}

pub fn load_prefs(config_dir: &Path) -> AppPrefs {
    let file = config_dir.join("prefs.json");
    let Ok(raw) = fs::read_to_string(file) else {
        return AppPrefs::default();
    };
    let mut prefs: AppPrefs = serde_json::from_str(&raw).unwrap_or_default();
    if sanitize_prefs(&mut prefs, user_home_dir().as_deref()) {
        let _ = save_prefs(config_dir, &prefs);
    }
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
    if is_broad_system_or_home_dir(Path::new(canonical_path)) {
        return;
    }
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

// Spec: APP-1
pub fn resolve_initial_workspace(cli_arg: Option<&str>, prefs: &AppPrefs) -> Option<PathBuf> {
    if let Some(arg) = cli_arg {
        let candidate = PathBuf::from(arg);
        let dir_opt = if candidate.is_dir() {
            Some(candidate)
        } else if candidate.is_file() {
            candidate.parent().map(Path::to_path_buf)
        } else {
            None
        };
        if let Some(dir) = dir_opt {
            if !is_broad_system_or_home_dir(&dir) {
                return Some(dir);
            }
        }
    }
    if let Some(saved) = &prefs.active_workspace {
        let path = PathBuf::from(saved);
        if path.is_dir() && !is_broad_system_or_home_dir(&path) {
            return Some(path);
        }
    }
    let cwd = std::env::current_dir().ok().filter(|p| p.is_dir())?;
    if is_broad_system_or_home_dir(&cwd) {
        return None;
    }
    // Only auto-open the launch working directory when started inside an actual
    // Git or `.spec` repository (never when launched from a desktop session in `$HOME`).
    if cwd.join(".git").exists() || cwd.join(".spec").is_dir() || is_git_repo(&cwd) {
        return Some(cwd);
    }
    None
}

/// Fast 1-level directory browser for choosing a workspace without typing paths.
/// Hides dot-directories and heavy build folders (`node_modules`, `target`) so
/// even browsing `$HOME` returns in under a millisecond.
// Spec: APP-1
pub fn browse_directories(path: Option<&str>) -> AtlasResult<DirectoryListingPayload> {
    let target = match path.map(str::trim).filter(|s| !s.is_empty()) {
        Some(explicit) => PathBuf::from(explicit),
        None => user_home_dir().unwrap_or_else(|| PathBuf::from("/")),
    };
    let canonical = fs::canonicalize(&target).map_err(|err| {
        AtlasError::msg(format!(
            "Cannot browse folder \"{}\": {err}",
            target.display()
        ))
    })?;
    if !canonical.is_dir() {
        return Err(AtlasError::msg(format!(
            "\"{}\" is not a directory.",
            canonical.display()
        )));
    }

    let parent_path = canonical.parent().map(|p| p.to_string_lossy().into_owned());
    let can_open_current = !is_broad_system_or_home_dir(&canonical);

    let read_dir = fs::read_dir(&canonical).map_err(|err| {
        AtlasError::msg(format!(
            "Cannot read folder \"{}\": {err}",
            canonical.display()
        ))
    })?;

    let mut entries: Vec<DirectoryEntry> = Vec::new();
    for item in read_dir {
        let Ok(entry) = item else {
            continue;
        };
        let name = entry.file_name().to_string_lossy().into_owned();
        if name.starts_with('.') || name == "node_modules" || name == "target" {
            continue;
        }
        let entry_path = entry.path();
        if !entry_path.is_dir() {
            continue;
        }
        let is_git = entry_path.join(".git").exists();
        let has_spec = entry_path.join(".spec").is_dir();
        entries.push(DirectoryEntry {
            name,
            path: entry_path.to_string_lossy().into_owned(),
            is_git_repo: is_git,
            has_spec,
        });
    }

    entries.sort_by(|a, b| {
        let a_proj = a.has_spec || a.is_git_repo;
        let b_proj = b.has_spec || b.is_git_repo;
        b_proj
            .cmp(&a_proj)
            .then_with(|| {
                a.name
                    .to_ascii_lowercase()
                    .cmp(&b.name.to_ascii_lowercase())
            })
            .then_with(|| a.name.cmp(&b.name))
    });
    if entries.len() > MAX_DIRECTORY_ENTRIES {
        entries.truncate(MAX_DIRECTORY_ENTRIES);
    }

    Ok(DirectoryListingPayload {
        current_path: canonical.to_string_lossy().into_owned(),
        parent_path,
        can_open_current,
        entries,
    })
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

    // Spec: APP-1
    #[test]
    fn rejects_home_and_system_roots_and_browses_one_level_cleanly() {
        let tmp = tempfile::tempdir().unwrap();
        let fake_home = tmp.path().join("fake-home");
        let projects = fake_home.join("my-apps");
        let repo = projects.join("atlas");
        fs::create_dir_all(repo.join(".git")).unwrap();
        fs::create_dir_all(repo.join(".spec")).unwrap();
        fs::create_dir_all(fake_home.join(".cache/huge")).unwrap();

        assert!(is_broad_dir_with_home(Path::new("/"), Some(&fake_home)));
        assert!(is_broad_dir_with_home(&fake_home, Some(&fake_home)));
        assert!(!is_broad_dir_with_home(&repo, Some(&fake_home)));

        let mut poisoned_prefs = AppPrefs {
            active_workspace: Some(fake_home.to_string_lossy().into_owned()),
            recent_workspaces: vec![
                fake_home.to_string_lossy().into_owned(),
                repo.to_string_lossy().into_owned(),
            ],
            theme: "dark".to_string(),
        };
        assert!(sanitize_prefs(&mut poisoned_prefs, Some(&fake_home)));
        assert_eq!(
            poisoned_prefs.active_workspace,
            Some(repo.to_string_lossy().into_owned())
        );
        assert_eq!(
            poisoned_prefs.recent_workspaces,
            vec![repo.to_string_lossy().into_owned()]
        );

        let home_listing = browse_directories(Some(fake_home.to_string_lossy().as_ref())).unwrap();
        // `.cache` dot-directory is hidden.
        assert_eq!(home_listing.entries.len(), 1);
        assert_eq!(home_listing.entries[0].name, "my-apps");

        let apps_listing = browse_directories(Some(projects.to_string_lossy().as_ref())).unwrap();
        assert_eq!(apps_listing.entries.len(), 1);
        assert_eq!(apps_listing.entries[0].name, "atlas");
        assert!(apps_listing.entries[0].is_git_repo);
        assert!(apps_listing.entries[0].has_spec);
    }
}
