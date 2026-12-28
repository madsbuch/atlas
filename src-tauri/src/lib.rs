// Tauri application state and async command handlers bridging Rust to Elm.
// Runs filesystem, Git, `.spec`, and VS Code extension I/O on background workers
// so the GTK/WebKit window thread renders immediately and never freezes.
// Spec: APP-1, APP-4, FIL-1, FIL-4, FIL-7, FIL-9, FIL-10, GIT-1, GIT-2, GIT-5, charter.SPC-1, charter.SPC-2, charter.SPC-7, charter.CHG-1, charter.RWK-1, charter.RWK-4, SRW-5, AGT-1, AGT-2, EXT-1, EXT-2, EXT-3, EXT-4, EXT-5, TRM-2, ENG-1

pub mod diff;
pub mod error;
pub mod ext_host;
pub mod extensions;
pub mod files;
pub mod git;
pub mod git_cmd;
pub mod pty;
pub mod spec;
pub mod spec_diff;
pub mod spec_prompt;
pub mod watcher;
pub mod workspace;

use std::collections::{BTreeMap, HashMap};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use tauri::{AppHandle, Manager, State};

use crate::error::{AtlasError, AtlasResult};
use crate::ext_host::ExtHostManager;
use crate::extensions::{
    build_extensions_snapshot, import_local_vscode_extensions, install_from_open_vsx,
    install_local_vsix, install_starter_extension, save_extension_setting, search_open_vsx,
    set_extension_enabled, uninstall_extension, ExtensionsSnapshot, MarketplaceExtension,
};
use crate::files::{
    create_workspace_file, list_workspace_files, read_workspace_file, write_workspace_file,
    FileTreePayload, OpenedFilePayload,
};
use crate::git::{get_git_file_diff, get_git_overview, FileDiffPayload, GitOverviewPayload};
use crate::pty::{
    discover_agent_clis, AgentCliPreset, PtyManager, PtySessionSummary, SpawnAgentRequest,
};
use crate::spec::{
    apply_rework_overlay, build_spec, format_spec_item_json, item_path_in_spec, load_rework_draft,
    parse_spec_item, read_git_ref_spec_files, read_working_spec_files, save_rework_draft,
    to_loaded_payload, BuiltSpec, LoadedSpecPayload, ReworkDraft, SpecCountsPayload, SpecItem,
    SPEC_DIR,
};
use crate::spec_diff::{diff_specs, to_reconcile, SpecDiffPayload, ToReconcileEntry};
use crate::spec_prompt::{
    generate_rework_handover, prepare_spec_agent_task, PreparedSpecAgentTask,
};
use crate::watcher::WorkspaceWatcher;
use crate::workspace::{
    browse_directories as browse_workspace_directories, check_startup_identifier, load_prefs,
    normalize_theme, record_recent_workspace, resolve_initial_workspace, resolve_state_dir,
    save_prefs, summarize_workspace, AppPrefs, BootstrapPayload, DirectoryListingPayload,
};

pub struct AppState {
    pub config_dir: PathBuf,
    pub prefs: Mutex<AppPrefs>,
    pub watcher: WorkspaceWatcher,
    pub pty: PtyManager,
    pub ext_host: ExtHostManager,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReworkReviewPayload {
    pub diff: SpecDiffPayload,
    pub reconcile: Vec<ToReconcileEntry>,
    pub handover_prompt: String,
    pub changed_files: Vec<String>,
}

fn require_workspace_path(workspace: &str) -> AtlasResult<PathBuf> {
    let p = PathBuf::from(workspace);
    if !p.is_dir() {
        return Err(AtlasError::msg(format!(
            "Workspace \"{workspace}\" does not exist or is not a directory."
        )));
    }
    Ok(p)
}

async fn run_blocking<T, F>(job: F) -> AtlasResult<T>
where
    T: Send + 'static,
    F: FnOnce() -> AtlasResult<T> + Send + 'static,
{
    tauri::async_runtime::spawn_blocking(job)
        .await
        .map_err(|err| AtlasError::msg(format!("Background worker failed: {err}")))?
}

#[tauri::command]
async fn get_bootstrap(
    app: AppHandle,
    state: State<'_, AppState>,
) -> AtlasResult<BootstrapPayload> {
    let active_opt = {
        let prefs = state
            .prefs
            .lock()
            .map_err(|_| AtlasError::msg("Preferences lock poisoned."))?;
        prefs.active_workspace.clone()
    };

    let summary = match active_opt {
        Some(active) => {
            run_blocking(move || Ok(summarize_workspace(Path::new(&active)).ok())).await?
        }
        None => None,
    };

    let config_dir = state.config_dir.clone();
    let (recent_workspaces, theme) = {
        let mut prefs = state
            .prefs
            .lock()
            .map_err(|_| AtlasError::msg("Preferences lock poisoned."))?;
        if let Some(ws) = &summary {
            record_recent_workspace(&mut prefs, &ws.path);
            let _ = save_prefs(&config_dir, &prefs);
        } else if prefs.active_workspace.is_some() {
            prefs.active_workspace = None;
            let _ = save_prefs(&config_dir, &prefs);
        }
        (prefs.recent_workspaces.clone(), prefs.theme.clone())
    };

    if let Some(ws) = &summary {
        let _ = state.watcher.watch(app, Path::new(&ws.path));
    }

    Ok(BootstrapPayload {
        workspace: summary,
        recent_workspaces,
        theme,
        is_dev: cfg!(debug_assertions),
    })
}

#[tauri::command]
async fn open_workspace(
    app: AppHandle,
    state: State<'_, AppState>,
    path: String,
) -> AtlasResult<BootstrapPayload> {
    let trimmed = path.trim().to_string();
    let summary = run_blocking(move || summarize_workspace(Path::new(&trimmed))).await?;

    let config_dir = state.config_dir.clone();
    let (recent_workspaces, theme) = {
        let mut prefs = state
            .prefs
            .lock()
            .map_err(|_| AtlasError::msg("Preferences lock poisoned."))?;
        record_recent_workspace(&mut prefs, &summary.path);
        save_prefs(&config_dir, &prefs)?;
        (prefs.recent_workspaces.clone(), prefs.theme.clone())
    };

    let _ = state.watcher.watch(app, Path::new(&summary.path));

    Ok(BootstrapPayload {
        workspace: Some(summary),
        recent_workspaces,
        theme,
        is_dev: cfg!(debug_assertions),
    })
}

#[tauri::command]
async fn browse_directories(path: Option<String>) -> AtlasResult<DirectoryListingPayload> {
    run_blocking(move || browse_workspace_directories(path.as_deref())).await
}

#[tauri::command]
fn set_theme(state: State<'_, AppState>, theme: String) -> AtlasResult<String> {
    let normalized = normalize_theme(&theme);
    let mut prefs = state
        .prefs
        .lock()
        .map_err(|_| AtlasError::msg("Preferences lock poisoned."))?;
    prefs.theme = normalized.clone();
    save_prefs(&state.config_dir, &prefs)?;
    Ok(normalized)
}

#[tauri::command]
async fn list_files(workspace: String, include_ignored: bool) -> AtlasResult<FileTreePayload> {
    run_blocking(move || {
        let ws = require_workspace_path(&workspace)?;
        list_workspace_files(&ws, include_ignored)
    })
    .await
}

#[tauri::command]
async fn read_file(workspace: String, path: String) -> AtlasResult<OpenedFilePayload> {
    run_blocking(move || {
        let ws = require_workspace_path(&workspace)?;
        read_workspace_file(&ws, &path)
    })
    .await
}

#[tauri::command]
async fn write_file(
    workspace: String,
    path: String,
    content: String,
) -> AtlasResult<OpenedFilePayload> {
    run_blocking(move || {
        let ws = require_workspace_path(&workspace)?;
        write_workspace_file(&ws, &path, &content)
    })
    .await
}

#[tauri::command]
async fn create_file(workspace: String, path: String) -> AtlasResult<OpenedFilePayload> {
    run_blocking(move || {
        let ws = require_workspace_path(&workspace)?;
        create_workspace_file(&ws, &path)
    })
    .await
}

#[tauri::command]
async fn git_overview(
    workspace: String,
    mode: String,
    target: String,
) -> AtlasResult<GitOverviewPayload> {
    run_blocking(move || {
        let ws = require_workspace_path(&workspace)?;
        get_git_overview(&ws, &mode, &target)
    })
    .await
}

#[tauri::command]
async fn git_file_diff(
    workspace: String,
    mode: String,
    target: String,
    path: String,
) -> AtlasResult<FileDiffPayload> {
    run_blocking(move || {
        let ws = require_workspace_path(&workspace)?;
        get_git_file_diff(&ws, &mode, &target, &path)
    })
    .await
}

fn load_built_for_source(
    ws: &Path,
    source: &str,
) -> AtlasResult<(Option<Vec<crate::spec::RawSpecFile>>, Option<BuiltSpec>)> {
    if source.is_empty() || source == "working" {
        let raw_opt = read_working_spec_files(ws)?;
        let built = raw_opt
            .as_ref()
            .map(|files| build_spec(files.clone(), &HashMap::new()));
        Ok((raw_opt, built))
    } else {
        let (raw_opt, folder_trees) = read_git_ref_spec_files(ws, source)?;
        let built = raw_opt
            .as_ref()
            .map(|files| build_spec(files.clone(), &folder_trees));
        Ok((raw_opt, built))
    }
}

fn load_spec_sync(
    config_dir: &Path,
    workspace: &str,
    source: &str,
) -> AtlasResult<LoadedSpecPayload> {
    let ws = require_workspace_path(workspace)?;
    let effective_source = if source.is_empty() { "working" } else { source };
    let (raw_opt, orig_opt) = load_built_for_source(&ws, effective_source)?;
    let mut draft = if effective_source == "working" {
        load_rework_draft(config_dir, workspace)
    } else {
        ReworkDraft::default()
    };

    let Some(raw_files) = raw_opt else {
        if draft.active && !draft.items.is_empty() {
            let empty_built = build_spec(Vec::new(), &HashMap::new());
            let (overlaid, changed, _) = apply_rework_overlay(&[], &empty_built, &draft);
            let built = build_spec(overlaid, &HashMap::new());
            let ids: Vec<String> = changed.into_iter().map(|c| c.id).collect();
            return Ok(to_loaded_payload(&built, effective_source, true, &ids));
        }
        return Ok(LoadedSpecPayload {
            has_spec: false,
            source: effective_source.to_string(),
            rework_active: draft.active,
            reworked_ids: Vec::new(),
            nodes: Vec::new(),
            root_children_shared: Vec::new(),
            root_children_own: Vec::new(),
            relations: BTreeMap::new(),
            assets: BTreeMap::new(),
            problems: Vec::new(),
            counts: SpecCountsPayload {
                items: 0,
                requirements: 0,
                deprecated: 0,
                stories: 0,
                values: 0,
                figures: 0,
            },
        });
    };

    let Some(original) = orig_opt else {
        return Err(AtlasError::msg("Failed to build specification."));
    };

    if effective_source == "working" && !draft.items.is_empty() {
        let (overlaid, changed, settled) = apply_rework_overlay(&raw_files, &original, &draft);
        if !settled.is_empty() {
            for s_id in &settled {
                draft.items.remove(s_id);
            }
            let _ = save_rework_draft(config_dir, workspace, &draft);
        }
        if draft.active {
            let reworked_built = build_spec(overlaid, &HashMap::new());
            let ids: Vec<String> = changed.into_iter().map(|c| c.id).collect();
            return Ok(to_loaded_payload(
                &reworked_built,
                effective_source,
                true,
                &ids,
            ));
        }
    }

    let reworked_ids: Vec<String> = draft.items.keys().cloned().collect();
    Ok(to_loaded_payload(
        &original,
        effective_source,
        draft.active && effective_source == "working",
        &reworked_ids,
    ))
}

#[tauri::command]
async fn load_spec(
    state: State<'_, AppState>,
    workspace: String,
    source: String,
) -> AtlasResult<LoadedSpecPayload> {
    let config_dir = state.config_dir.clone();
    run_blocking(move || load_spec_sync(&config_dir, &workspace, &source)).await
}

#[tauri::command]
async fn compare_specs(
    state: State<'_, AppState>,
    workspace: String,
    base_source: String,
    target_source: String,
) -> AtlasResult<SpecDiffPayload> {
    let config_dir = state.config_dir.clone();
    run_blocking(move || {
        let ws = require_workspace_path(&workspace)?;
        let (_, base_built) = load_built_for_source(&ws, &base_source)?;
        let target_built = if target_source == "rework" {
            let (raw_opt, orig_opt) = load_built_for_source(&ws, "working")?;
            let draft = load_rework_draft(&config_dir, &workspace);
            let orig = orig_opt.unwrap_or_else(|| build_spec(Vec::new(), &HashMap::new()));
            let (overlaid, _, _) =
                apply_rework_overlay(raw_opt.as_deref().unwrap_or(&[]), &orig, &draft);
            Some(build_spec(overlaid, &HashMap::new()))
        } else {
            load_built_for_source(&ws, &target_source)?.1
        };

        Ok(diff_specs(
            base_built.as_ref(),
            target_built.as_ref(),
            &base_source,
            &target_source,
        ))
    })
    .await
}

#[tauri::command]
async fn set_rework_active(
    state: State<'_, AppState>,
    workspace: String,
    active: bool,
) -> AtlasResult<LoadedSpecPayload> {
    let config_dir = state.config_dir.clone();
    run_blocking(move || {
        let mut draft = load_rework_draft(&config_dir, &workspace);
        draft.active = active;
        save_rework_draft(&config_dir, &workspace, &draft)?;
        load_spec_sync(&config_dir, &workspace, "working")
    })
    .await
}

#[tauri::command]
async fn save_rework_item(
    state: State<'_, AppState>,
    workspace: String,
    item_id: String,
    item: SpecItem,
) -> AtlasResult<LoadedSpecPayload> {
    let config_dir = state.config_dir.clone();
    run_blocking(move || {
        let formatted = format_spec_item_json(&item)?;
        let (validated, _) = parse_spec_item(&formatted).map_err(AtlasError::msg)?;

        let mut draft = load_rework_draft(&config_dir, &workspace);
        draft.active = true;
        draft.items.insert(item_id, validated);
        save_rework_draft(&config_dir, &workspace, &draft)?;
        load_spec_sync(&config_dir, &workspace, "working")
    })
    .await
}

#[tauri::command]
async fn revert_rework_item(
    state: State<'_, AppState>,
    workspace: String,
    item_id: String,
) -> AtlasResult<LoadedSpecPayload> {
    let config_dir = state.config_dir.clone();
    run_blocking(move || {
        let mut draft = load_rework_draft(&config_dir, &workspace);
        draft.items.remove(&item_id);
        save_rework_draft(&config_dir, &workspace, &draft)?;
        load_spec_sync(&config_dir, &workspace, "working")
    })
    .await
}

#[tauri::command]
async fn discard_rework(
    state: State<'_, AppState>,
    workspace: String,
) -> AtlasResult<LoadedSpecPayload> {
    let config_dir = state.config_dir.clone();
    run_blocking(move || {
        let draft = ReworkDraft {
            active: false,
            items: BTreeMap::new(),
        };
        save_rework_draft(&config_dir, &workspace, &draft)?;
        load_spec_sync(&config_dir, &workspace, "working")
    })
    .await
}

#[tauri::command]
async fn review_rework(
    state: State<'_, AppState>,
    workspace: String,
    note: String,
) -> AtlasResult<ReworkReviewPayload> {
    let config_dir = state.config_dir.clone();
    run_blocking(move || {
        let ws = require_workspace_path(&workspace)?;
        let summary = summarize_workspace(&ws)?;
        let git = get_git_overview(&ws, "working", "")?;
        let branch = if git.branch.is_empty() {
            "main".to_string()
        } else {
            git.branch
        };

        let (raw_opt, orig_opt) = load_built_for_source(&ws, "working")?;
        let orig = orig_opt.unwrap_or_else(|| build_spec(Vec::new(), &HashMap::new()));
        let draft = load_rework_draft(&config_dir, &workspace);
        let (overlaid, changed, _) =
            apply_rework_overlay(raw_opt.as_deref().unwrap_or(&[]), &orig, &draft);
        let after = build_spec(overlaid, &HashMap::new());

        let diff = diff_specs(Some(&orig), Some(&after), "Disk (.spec)", "Rework draft");
        let reconcile = to_reconcile(&diff, Some(&orig), &after);
        let handover_prompt =
            generate_rework_handover(&summary.name, &branch, &diff, &changed, &note, &reconcile);
        let changed_files = changed.into_iter().map(|c| c.path).collect();

        Ok(ReworkReviewPayload {
            diff,
            reconcile,
            handover_prompt,
            changed_files,
        })
    })
    .await
}

// Spec: charter.SPC-9, charter.SPC-17, AGT-5
#[tauri::command]
async fn prepare_spec_task(
    workspace: String,
    source: String,
    kind: String,
) -> AtlasResult<PreparedSpecAgentTask> {
    run_blocking(move || {
        let ws = require_workspace_path(&workspace)?;
        let summary = summarize_workspace(&ws)?;
        let branch = if source == "working" || source.is_empty() {
            get_git_overview(&ws, "working", "")
                .ok()
                .map(|g| g.branch)
                .filter(|b| !b.is_empty())
                .unwrap_or_else(|| "main".to_string())
        } else {
            source.clone()
        };
        let (_, built_opt) = load_built_for_source(&ws, &source)?;
        prepare_spec_agent_task(&ws, &summary.name, &branch, built_opt.as_ref(), &kind)
    })
    .await
}

// Spec: SRW-5
#[tauri::command]
async fn apply_rework_to_disk(
    state: State<'_, AppState>,
    workspace: String,
) -> AtlasResult<LoadedSpecPayload> {
    let config_dir = state.config_dir.clone();
    run_blocking(move || {
        let ws = require_workspace_path(&workspace)?;
        let draft = load_rework_draft(&config_dir, &workspace);
        if draft.items.is_empty() {
            return Err(AtlasError::msg("No rework changes to apply."));
        }

        let (_, orig_opt) = load_built_for_source(&ws, "working")?;
        let orig = orig_opt.unwrap_or_else(|| build_spec(Vec::new(), &HashMap::new()));
        let spec_root = ws.join(SPEC_DIR);
        fs::create_dir_all(&spec_root)?;

        let mut writes: Vec<(PathBuf, String)> = Vec::new();
        for (item_id, item) in &draft.items {
            let mut candidate = item.clone();
            if let Some(orig_schema) = orig
                .nodes
                .get(item_id)
                .and_then(|n| n.item.as_ref())
                .and_then(|i| i.schema.clone())
            {
                candidate.schema = Some(orig_schema);
            }
            let formatted = format_spec_item_json(&candidate)?;
            let _ = parse_spec_item(&formatted).map_err(AtlasError::msg)?;
            let rel_in_spec = item_path_in_spec(&orig, item_id);
            if rel_in_spec.contains("..") || rel_in_spec.starts_with('/') {
                return Err(AtlasError::msg(format!(
                    "Invalid spec item path \"{rel_in_spec}\"."
                )));
            }
            writes.push((spec_root.join(rel_in_spec), formatted));
        }

        for (target_path, content) in writes {
            if let Some(parent) = target_path.parent() {
                fs::create_dir_all(parent)?;
            }
            fs::write(&target_path, content)?;
        }

        let cleared = ReworkDraft {
            active: false,
            items: BTreeMap::new(),
        };
        save_rework_draft(&config_dir, &workspace, &cleared)?;
        load_spec_sync(&config_dir, &workspace, "working")
    })
    .await
}

// ------------------------------------------------ VS Code Extensions & Host
// Spec: EXT-1, EXT-2, EXT-3, EXT-4, EXT-5

async fn refresh_extensions_and_host(
    app: AppHandle,
    state: &State<'_, AppState>,
    workspace: Option<String>,
) -> AtlasResult<ExtensionsSnapshot> {
    let config_dir = state.config_dir.clone();
    let (act, errs, cmds, rt) = state.ext_host.snapshot_status();
    let (initial_snap, descriptors) = run_blocking(move || {
        Ok(build_extensions_snapshot(
            &config_dir,
            &act,
            &errs,
            &cmds,
            rt,
        ))
    })
    .await?;

    let _ = state
        .ext_host
        .sync_extensions(
            &state.config_dir,
            Some(app),
            workspace.as_deref(),
            &descriptors,
            &initial_snap.settings,
        )
        .await;

    let config_dir2 = state.config_dir.clone();
    let (act2, errs2, cmds2, rt2) = state.ext_host.snapshot_status();
    run_blocking(move || Ok(build_extensions_snapshot(&config_dir2, &act2, &errs2, &cmds2, rt2).0))
        .await
}

#[tauri::command]
async fn list_extensions(
    app: AppHandle,
    state: State<'_, AppState>,
    workspace: Option<String>,
) -> AtlasResult<ExtensionsSnapshot> {
    refresh_extensions_and_host(app, &state, workspace).await
}

#[tauri::command]
async fn search_marketplace(query: String) -> AtlasResult<Vec<MarketplaceExtension>> {
    search_open_vsx(&query).await
}

#[tauri::command]
async fn install_marketplace_extension(
    app: AppHandle,
    state: State<'_, AppState>,
    namespace: String,
    name: String,
    download_url: Option<String>,
    workspace: Option<String>,
) -> AtlasResult<ExtensionsSnapshot> {
    install_from_open_vsx(
        &state.config_dir,
        &namespace,
        &name,
        download_url.as_deref(),
    )
    .await?;
    refresh_extensions_and_host(app, &state, workspace).await
}

#[tauri::command]
async fn install_vsix_path(
    app: AppHandle,
    state: State<'_, AppState>,
    path: String,
    workspace: Option<String>,
) -> AtlasResult<ExtensionsSnapshot> {
    let config_dir = state.config_dir.clone();
    let trimmed = path.trim().to_string();
    run_blocking(move || install_local_vsix(&config_dir, Path::new(&trimmed))).await?;
    refresh_extensions_and_host(app, &state, workspace).await
}

#[tauri::command]
async fn import_vscode_extensions(
    app: AppHandle,
    state: State<'_, AppState>,
    workspace: Option<String>,
) -> AtlasResult<ExtensionsSnapshot> {
    let config_dir = state.config_dir.clone();
    run_blocking(move || import_local_vscode_extensions(&config_dir)).await?;
    refresh_extensions_and_host(app, &state, workspace).await
}

#[tauri::command]
async fn install_starter_pack(
    app: AppHandle,
    state: State<'_, AppState>,
    workspace: Option<String>,
) -> AtlasResult<ExtensionsSnapshot> {
    let config_dir = state.config_dir.clone();
    run_blocking(move || install_starter_extension(&config_dir)).await?;
    refresh_extensions_and_host(app, &state, workspace).await
}

#[tauri::command]
async fn toggle_extension(
    app: AppHandle,
    state: State<'_, AppState>,
    extension_id: String,
    enabled: bool,
    workspace: Option<String>,
) -> AtlasResult<ExtensionsSnapshot> {
    let config_dir = state.config_dir.clone();
    run_blocking(move || set_extension_enabled(&config_dir, &extension_id, enabled)).await?;
    if !enabled {
        state.ext_host.restart();
    }
    refresh_extensions_and_host(app, &state, workspace).await
}

#[tauri::command]
async fn remove_extension(
    app: AppHandle,
    state: State<'_, AppState>,
    extension_id: String,
    workspace: Option<String>,
) -> AtlasResult<ExtensionsSnapshot> {
    let config_dir = state.config_dir.clone();
    run_blocking(move || uninstall_extension(&config_dir, &extension_id)).await?;
    state.ext_host.restart();
    refresh_extensions_and_host(app, &state, workspace).await
}

#[tauri::command]
async fn update_extension_setting(
    app: AppHandle,
    state: State<'_, AppState>,
    key: String,
    value: Value,
    workspace: Option<String>,
) -> AtlasResult<ExtensionsSnapshot> {
    let config_dir = state.config_dir.clone();
    run_blocking(move || save_extension_setting(&config_dir, &key, value)).await?;
    refresh_extensions_and_host(app, &state, workspace).await
}

#[tauri::command]
async fn ext_sync_document(
    app: AppHandle,
    state: State<'_, AppState>,
    path: String,
    language: String,
    content: String,
    saved: bool,
) -> AtlasResult<()> {
    let (activated, _, _, _) = state.ext_host.snapshot_status();
    if activated.is_empty() {
        return Ok(());
    }
    let _ = state
        .ext_host
        .request(
            &state.config_dir,
            Some(app),
            "doc/sync",
            json!({
                "path": path,
                "language": language,
                "content": content,
                "saved": saved,
            }),
        )
        .await;
    Ok(())
}

#[tauri::command]
async fn ext_execute_command(
    app: AppHandle,
    state: State<'_, AppState>,
    command: String,
    args: Option<Vec<Value>>,
) -> AtlasResult<Value> {
    state
        .ext_host
        .request(
            &state.config_dir,
            Some(app),
            "commands/execute",
            json!({
                "command": command,
                "args": args.unwrap_or_default(),
            }),
        )
        .await
}

#[tauri::command]
async fn ext_complete(
    app: AppHandle,
    state: State<'_, AppState>,
    path: String,
    line: u32,
    col: u32,
) -> AtlasResult<Value> {
    let (activated, _, _, _) = state.ext_host.snapshot_status();
    if activated.is_empty() {
        return Ok(json!({ "items": [] }));
    }
    state
        .ext_host
        .request(
            &state.config_dir,
            Some(app),
            "languages/complete",
            json!({ "path": path, "line": line, "col": col }),
        )
        .await
}

#[tauri::command]
async fn ext_hover(
    app: AppHandle,
    state: State<'_, AppState>,
    path: String,
    line: u32,
    col: u32,
) -> AtlasResult<Value> {
    let (activated, _, _, _) = state.ext_host.snapshot_status();
    if activated.is_empty() {
        return Ok(json!({ "contents": [] }));
    }
    state
        .ext_host
        .request(
            &state.config_dir,
            Some(app),
            "languages/hover",
            json!({ "path": path, "line": line, "col": col }),
        )
        .await
}

#[tauri::command]
async fn ext_definition(
    app: AppHandle,
    state: State<'_, AppState>,
    path: String,
    line: u32,
    col: u32,
) -> AtlasResult<Value> {
    let (activated, _, _, _) = state.ext_host.snapshot_status();
    if activated.is_empty() {
        return Ok(json!({ "location": null }));
    }
    state
        .ext_host
        .request(
            &state.config_dir,
            Some(app),
            "languages/definition",
            json!({ "path": path, "line": line, "col": col }),
        )
        .await
}

#[tauri::command]
async fn ext_format_document(
    app: AppHandle,
    state: State<'_, AppState>,
    path: String,
) -> AtlasResult<Value> {
    let (activated, _, _, _) = state.ext_host.snapshot_status();
    if activated.is_empty() {
        return Ok(json!({ "edits": [] }));
    }
    state
        .ext_host
        .request(
            &state.config_dir,
            Some(app),
            "languages/format",
            json!({ "path": path }),
        )
        .await
}

// ------------------------------------------------ Agent CLIs & PTYs

#[tauri::command]
async fn list_agent_clis() -> AtlasResult<Vec<AgentCliPreset>> {
    run_blocking(|| Ok(discover_agent_clis())).await
}

#[tauri::command]
fn list_pty_sessions(
    state: State<'_, AppState>,
    workspace: String,
) -> AtlasResult<Vec<PtySessionSummary>> {
    state.pty.list_live_sessions(&workspace)
}

#[tauri::command]
fn spawn_agent_session(
    app: AppHandle,
    state: State<'_, AppState>,
    request: SpawnAgentRequest,
) -> AtlasResult<PtySessionSummary> {
    state.pty.spawn_agent(app, request)
}

#[tauri::command]
fn spawn_shell_session(
    app: AppHandle,
    state: State<'_, AppState>,
    workspace: String,
    title: Option<String>,
    rows: u16,
    cols: u16,
) -> AtlasResult<PtySessionSummary> {
    state.pty.spawn_shell(app, &workspace, title, rows, cols)
}

#[tauri::command]
fn pty_scrollback(state: State<'_, AppState>, session_id: String) -> AtlasResult<String> {
    state.pty.read_scrollback_base64(&session_id)
}

#[tauri::command]
fn pty_write(state: State<'_, AppState>, session_id: String, data: String) -> AtlasResult<()> {
    state.pty.write_input(&session_id, &data)
}

#[tauri::command]
fn pty_send_prompt(
    state: State<'_, AppState>,
    session_id: String,
    prompt: String,
    submit: bool,
) -> AtlasResult<()> {
    state.pty.send_prompt(&session_id, &prompt, submit)
}

#[tauri::command]
fn pty_resize(
    state: State<'_, AppState>,
    session_id: String,
    rows: u16,
    cols: u16,
) -> AtlasResult<()> {
    state.pty.resize(&session_id, rows, cols)
}

#[tauri::command]
fn pty_stop(state: State<'_, AppState>, session_id: String) -> AtlasResult<()> {
    state.pty.stop_session(&session_id)
}

#[tauri::command]
fn pty_close(state: State<'_, AppState>, session_id: String) -> AtlasResult<()> {
    state.pty.close_session(&session_id)
}

pub fn run() {
    let cli_workspace = std::env::args().nth(1).filter(|arg| !arg.starts_with('-'));

    let builder = tauri::Builder::default()
        .plugin(tauri_plugin_opener::init())
        .setup(move |app| {
            // Spec: DEV-2
            if let Err(err) =
                check_startup_identifier(&app.config().identifier, cfg!(debug_assertions))
            {
                eprintln!("\n{err}\n");
                std::process::exit(1);
            }
            // Spec: DEV-3
            let base_config_dir = app
                .path()
                .app_config_dir()
                .unwrap_or_else(|_| std::env::temp_dir().join("atlas-config"));
            let env_override = std::env::var_os("ATLAS_DATA_DIR");
            let config_dir = resolve_state_dir(
                &base_config_dir,
                cfg!(debug_assertions),
                env_override.as_deref(),
            );
            let mut prefs = load_prefs(&config_dir);
            if let Some(initial) = resolve_initial_workspace(cli_workspace.as_deref(), &prefs) {
                if let Ok(summary) = summarize_workspace(&initial) {
                    record_recent_workspace(&mut prefs, &summary.path);
                    let _ = save_prefs(&config_dir, &prefs);
                }
            }
            app.manage(AppState {
                config_dir,
                prefs: Mutex::new(prefs),
                watcher: WorkspaceWatcher::default(),
                pty: PtyManager::default(),
                ext_host: ExtHostManager::default(),
            });
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            get_bootstrap,
            open_workspace,
            browse_directories,
            set_theme,
            list_files,
            read_file,
            write_file,
            create_file,
            git_overview,
            git_file_diff,
            load_spec,
            compare_specs,
            set_rework_active,
            save_rework_item,
            revert_rework_item,
            discard_rework,
            review_rework,
            prepare_spec_task,
            apply_rework_to_disk,
            list_extensions,
            search_marketplace,
            install_marketplace_extension,
            install_vsix_path,
            import_vscode_extensions,
            install_starter_pack,
            toggle_extension,
            remove_extension,
            update_extension_setting,
            ext_sync_document,
            ext_execute_command,
            ext_complete,
            ext_hover,
            ext_definition,
            ext_format_document,
            list_agent_clis,
            list_pty_sessions,
            spawn_agent_session,
            spawn_shell_session,
            pty_scrollback,
            pty_write,
            pty_send_prompt,
            pty_resize,
            pty_stop,
            pty_close,
        ]);

    // Avoid `expect`/`unwrap` under strict Clippy rules.
    if let Err(err) = builder.run(tauri::generate_context!()) {
        eprintln!("Atlas terminated with error: {err}");
    }
}
