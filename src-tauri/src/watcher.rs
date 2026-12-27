// Debounced filesystem and `.git` watcher pushing live update events to Elm.
// Registers directory watches off the UI thread and skips heavy vendor/build
// trees (`node_modules`, `target`, `.git/objects`, caches) so startup is instant.
// Spec: GIT-1

use std::collections::BTreeSet;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use notify::{Config, Event, RecommendedWatcher, RecursiveMode, Watcher};
use serde::Serialize;
use tauri::{AppHandle, Emitter};
use tokio::sync::mpsc;
use walkdir::WalkDir;

use crate::error::{AtlasError, AtlasResult};
use crate::files::is_heavy_vendor_or_build_dir;

// Spec: GIT-1
pub const WATCH_DEBOUNCE_MS: u64 = 250;
const MAX_WATCHED_DIRS: usize = 4_096;

pub const REPO_UPDATED_EVENT: &str = "atlas://repo-updated";

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RepoUpdatedEvent {
    pub workspace: String,
    pub paths: Vec<String>,
}

pub struct WorkspaceWatcher {
    active: Arc<Mutex<Option<ActiveWatch>>>,
}

struct ActiveWatch {
    generation: u64,
    _watcher: Option<RecommendedWatcher>,
    stop_tx: mpsc::Sender<()>,
}

impl Default for WorkspaceWatcher {
    fn default() -> Self {
        Self {
            active: Arc::new(Mutex::new(None)),
        }
    }
}

impl WorkspaceWatcher {
    /// Starts watching `workspace` asynchronously on a background blocking worker
    /// so `inotify` registration never stalls the GTK/WebKit main thread.
    pub fn watch(&self, app: AppHandle, workspace: &Path) -> AtlasResult<()> {
        let canonical = std::fs::canonicalize(workspace)?;
        let ws_string = canonical.to_string_lossy().into_owned();
        let (stop_tx, mut stop_rx) = mpsc::channel::<()>(1);

        let generation = {
            let mut guard = self
                .active
                .lock()
                .map_err(|_| AtlasError::msg("Watcher state mutex poisoned."))?;
            let next_gen = guard
                .as_ref()
                .map_or(1, |prev| prev.generation.saturating_add(1));
            if let Some(prev) = guard.take() {
                let _ = prev.stop_tx.try_send(());
            }
            *guard = Some(ActiveWatch {
                generation: next_gen,
                _watcher: None,
                stop_tx,
            });
            next_gen
        };

        let active_slot = Arc::clone(&self.active);
        tauri::async_runtime::spawn_blocking(move || {
            let (event_tx, mut event_rx) = mpsc::unbounded_channel::<Vec<PathBuf>>();
            let Ok(mut watcher) = RecommendedWatcher::new(
                move |res: Result<Event, notify::Error>| {
                    if let Ok(event) = res {
                        if !event.paths.is_empty() {
                            let _ = event_tx.send(event.paths);
                        }
                    }
                },
                Config::default(),
            ) else {
                return;
            };

            register_pruned_watches(&mut watcher, &canonical);

            let still_current =
                active_slot
                    .lock()
                    .ok()
                    .is_some_and(|mut guard| match guard.as_mut() {
                        Some(slot) if slot.generation == generation => {
                            slot._watcher = Some(watcher);
                            true
                        }
                        _ => false,
                    });
            if !still_current {
                return;
            }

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
        });

        Ok(())
    }
}

fn register_pruned_watches(watcher: &mut RecommendedWatcher, root: &Path) {
    let mut watched_count: usize = 0;
    let walker = WalkDir::new(root).follow_links(false).into_iter();
    for entry in walker.filter_entry(|e| {
        if !e.file_type().is_dir() {
            return false;
        }
        if e.depth() == 0 {
            return true;
        }
        let name = e.file_name().to_string_lossy();
        if is_heavy_vendor_or_build_dir(&name) {
            return false;
        }
        if let Ok(rel) = e.path().strip_prefix(root) {
            let rel_str = rel.to_string_lossy().replace('\\', "/");
            if let Some(git_sub) = rel_str.strip_prefix(".git/") {
                // Watch `.git/refs` (and sub-folders like `refs/heads`, `refs/remotes`),
                // skipping `.git/objects`, `.git/logs`, and `.git/hooks`.
                return git_sub == "refs" || git_sub.starts_with("refs/");
            }
        }
        true
    }) {
        let Ok(entry) = entry else {
            continue;
        };
        if !entry.file_type().is_dir() {
            continue;
        }
        let _ = watcher.watch(entry.path(), RecursiveMode::NonRecursive);
        watched_count = watched_count.saturating_add(1);
        if watched_count >= MAX_WATCHED_DIRS {
            break;
        }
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
    rel.split('/').any(is_heavy_vendor_or_build_dir)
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
