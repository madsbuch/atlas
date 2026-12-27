// Debounced filesystem and `.git` watcher pushing live update events to Elm.
// Spec: GIT-1

use std::collections::BTreeSet;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use notify::{Config, Event, RecommendedWatcher, RecursiveMode, Watcher};
use serde::Serialize;
use tauri::{AppHandle, Emitter};
use tokio::sync::mpsc;

use crate::error::{AtlasError, AtlasResult};

// Spec: GIT-1
pub const WATCH_DEBOUNCE_MS: u64 = 250;

pub const REPO_UPDATED_EVENT: &str = "atlas://repo-updated";

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RepoUpdatedEvent {
    pub workspace: String,
    pub paths: Vec<String>,
}

pub struct WorkspaceWatcher {
    active: Mutex<Option<ActiveWatch>>,
}

struct ActiveWatch {
    _watcher: RecommendedWatcher,
    stop_tx: mpsc::Sender<()>,
}

impl Default for WorkspaceWatcher {
    fn default() -> Self {
        Self {
            active: Mutex::new(None),
        }
    }
}

impl WorkspaceWatcher {
    pub fn watch(&self, app: AppHandle, workspace: &Path) -> AtlasResult<()> {
        let canonical = std::fs::canonicalize(workspace)?;
        let ws_string = canonical.to_string_lossy().into_owned();
        let (event_tx, mut event_rx) = mpsc::unbounded_channel::<Vec<PathBuf>>();
        let (stop_tx, mut stop_rx) = mpsc::channel::<()>(1);

        let mut watcher = RecommendedWatcher::new(
            move |res: Result<Event, notify::Error>| {
                if let Ok(event) = res {
                    if !event.paths.is_empty() {
                        let _ = event_tx.send(event.paths);
                    }
                }
            },
            Config::default(),
        )
        .map_err(|err| AtlasError::msg(format!("Failed to start filesystem watcher: {err}")))?;

        watcher
            .watch(&canonical, RecursiveMode::Recursive)
            .map_err(|err| AtlasError::msg(format!("Failed to watch workspace: {err}")))?;

        let root_for_task = Arc::new(canonical);
        tauri::async_runtime::spawn(async move {
            let mut pending: BTreeSet<String> = BTreeSet::new();
            loop {
                if pending.is_empty() {
                    tokio::select! {
                        _ = stop_rx.recv() => break,
                        maybe_paths = event_rx.recv() => {
                            let Some(paths) = maybe_paths else { break; };
                            record_relevant_paths(&root_for_task, &paths, &mut pending);
                        }
                    }
                } else {
                    tokio::select! {
                        _ = stop_rx.recv() => break,
                        maybe_paths = event_rx.recv() => {
                            match maybe_paths {
                                Some(paths) => record_relevant_paths(&root_for_task, &paths, &mut pending),
                                None => break,
                            }
                        }
                        () = tokio::time::sleep(Duration::from_millis(WATCH_DEBOUNCE_MS)) => {
                            let paths: Vec<String> = pending.iter().take(40).cloned().collect();
                            pending.clear();
                            let payload = RepoUpdatedEvent {
                                workspace: ws_string.clone(),
                                paths,
                            };
                            let _ = app.emit(REPO_UPDATED_EVENT, payload);
                        }
                    }
                }
            }
        });

        let mut guard = self
            .active
            .lock()
            .map_err(|_| AtlasError::msg("Watcher state mutex poisoned."))?;
        if let Some(prev) = guard.take() {
            let _ = prev.stop_tx.try_send(());
        }
        *guard = Some(ActiveWatch {
            _watcher: watcher,
            stop_tx,
        });
        Ok(())
    }
}

fn record_relevant_paths(root: &Path, paths: &[PathBuf], pending: &mut BTreeSet<String>) {
    for path in paths {
        let Ok(rel) = path.strip_prefix(root) else {
            continue;
        };
        let rel_str = rel.to_string_lossy().replace('\\', "/");
        if should_ignore_watch_path(&rel_str) {
            continue;
        }
        pending.insert(rel_str);
    }
}

pub fn should_ignore_watch_path(rel: &str) -> bool {
    if rel.is_empty() {
        return true;
    }
    if rel.ends_with(".lock") || rel.ends_with('~') || rel.ends_with(".swp") {
        return true;
    }
    if let Some(git_sub) = rel.strip_prefix(".git/") {
        let tracked_git_meta = git_sub == "HEAD"
            || git_sub == "index"
            || git_sub == "packed-refs"
            || git_sub == "MERGE_HEAD"
            || git_sub.starts_with("refs/");
        return !tracked_git_meta;
    }
    if rel == ".git" {
        return true;
    }
    const NOISY_PREFIXES: &[&str] = &[
        "node_modules/",
        "src-tauri/target/",
        "target/",
        "elm-stuff/",
        ".elm/",
        "dist/",
    ];
    NOISY_PREFIXES.iter().any(|prefix| rel.starts_with(prefix))
}

#[cfg(test)]
mod tests {
    use super::*;

    // Spec: GIT-1
    #[test]
    fn filters_noisy_git_internals_while_keeping_head_index_refs_and_worktree() {
        assert!(!should_ignore_watch_path("src/main.rs"));
        assert!(!should_ignore_watch_path(".spec/index.json"));
        assert!(!should_ignore_watch_path(".git/HEAD"));
        assert!(!should_ignore_watch_path(".git/index"));
        assert!(!should_ignore_watch_path(".git/refs/heads/main"));
        assert!(should_ignore_watch_path(".git/objects/ab/1234"));
        assert!(should_ignore_watch_path(".git/index.lock"));
        assert!(should_ignore_watch_path("node_modules/vite/index.js"));
        assert!(should_ignore_watch_path("src-tauri/target/debug/atlas"));
    }
}
