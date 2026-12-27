// Live Git repository overview, folder/file change map, unified & split word
// diffs, branch/commit comparisons, and embedded semantic `.spec` diffs.
// Spec: GIT-2, GIT-3, GIT-4, GIT-5, GIT-6, GIT-8

use std::collections::{BTreeMap, HashMap};
use std::fs;
use std::path::Path;

use serde::{Deserialize, Serialize};

use crate::diff::{parse_patch, synthesize_added_patch, Hunk};
use crate::error::AtlasResult;
use crate::git_cmd::{is_git_repo, run_git};
use crate::spec::{build_spec, read_git_ref_spec_files, read_working_spec_files, SPEC_DIR};
use crate::spec_diff::{diff_specs, ItemChange, SpecDiffPayload};

// Spec: GIT-8
pub const RECENT_COMMITS_LIMIT: usize = 15;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CommitSummary {
    pub hash: String,
    pub short_hash: String,
    pub subject: String,
    pub author: String,
    pub relative_time: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ChangedFileSummary {
    pub path: String,
    pub old_path: Option<String>,
    pub folder: String,
    pub status: String,
    pub staged: bool,
    pub unstaged: bool,
    pub additions: usize,
    pub deletions: usize,
    pub is_spec: bool,
    pub is_binary: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FolderChangeSummary {
    pub folder: String,
    pub file_count: usize,
    pub additions: usize,
    pub deletions: usize,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GitOverviewPayload {
    pub is_repo: bool,
    pub branch: String,
    pub head_short: String,
    pub upstream: Option<String>,
    pub ahead: usize,
    pub behind: usize,
    pub mode: String,
    pub target: String,
    pub compare_label: String,
    pub branches: Vec<String>,
    pub recent_commits: Vec<CommitSummary>,
    pub files: Vec<ChangedFileSummary>,
    pub folders: Vec<FolderChangeSummary>,
    pub total_additions: usize,
    pub total_deletions: usize,
    pub spec_diff: Option<SpecDiffPayload>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FileDiffPayload {
    pub path: String,
    pub old_path: Option<String>,
    pub status: String,
    pub additions: usize,
    pub deletions: usize,
    pub is_binary: bool,
    pub is_spec: bool,
    pub hunks: Vec<Hunk>,
    pub spec_item_change: Option<ItemChange>,
}

fn folder_of(path: &str) -> String {
    match path.rsplit_once('/') {
        Some((dir, _)) => dir.to_string(),
        None => "(root)".to_string(),
    }
}

fn is_spec_json_path(path: &str) -> bool {
    path.starts_with(&format!("{SPEC_DIR}/")) && path.ends_with(".json")
}

fn spec_item_id_from_repo_path(path: &str) -> Option<String> {
    let rel = path.strip_prefix(&format!("{SPEC_DIR}/"))?;
    let without_ext = rel.strip_suffix(".json")?;
    if without_ext == "index" {
        Some(String::new())
    } else if let Some(folder) = without_ext.strip_suffix("/index") {
        Some(folder.to_string())
    } else {
        Some(without_ext.to_string())
    }
}

fn read_branch_meta(workspace: &Path) -> (String, String, Option<String>, usize, usize, bool) {
    let mut branch = "main".to_string();
    let mut head_short = String::new();
    let mut upstream = None;
    let mut ahead: usize = 0;
    let mut behind: usize = 0;
    let mut has_head = false;

    if let Ok(head_out) = run_git(workspace, &["rev-parse", "--short", "HEAD"]) {
        if head_out.success() {
            head_short = head_out.stdout_lossy().trim().to_string();
            has_head = !head_short.is_empty();
        }
    }

    if let Ok(st) = run_git(workspace, &["status", "--porcelain=v2", "--branch"]) {
        if st.success() {
            for line in st.stdout_lossy().lines() {
                if let Some(head) = line.strip_prefix("# branch.head ") {
                    let trimmed = head.trim();
                    if trimmed == "(detached)" {
                        branch = if head_short.is_empty() {
                            "detached".to_string()
                        } else {
                            format!("detached@{head_short}")
                        };
                    } else {
                        branch = trimmed.to_string();
                    }
                } else if let Some(up) = line.strip_prefix("# branch.upstream ") {
                    upstream = Some(up.trim().to_string());
                } else if let Some(ab) = line.strip_prefix("# branch.ab ") {
                    for tok in ab.split_whitespace() {
                        if let Some(a) = tok.strip_prefix('+') {
                            ahead = a.parse::<usize>().unwrap_or(0);
                        } else if let Some(b) = tok.strip_prefix('-') {
                            behind = b.parse::<usize>().unwrap_or(0);
                        }
                    }
                }
            }
        }
    }

    (branch, head_short, upstream, ahead, behind, has_head)
}

fn list_local_branches(workspace: &Path) -> Vec<String> {
    let Ok(out) = run_git(
        workspace,
        &["for-each-ref", "--format=%(refname:short)", "refs/heads/"],
    ) else {
        return Vec::new();
    };
    if !out.success() {
        return Vec::new();
    }
    let mut branches: Vec<String> = out
        .stdout_lossy()
        .lines()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
        .collect();
    branches.sort();
    branches
}

fn list_recent_commits(workspace: &Path, has_head: bool) -> Vec<CommitSummary> {
    if !has_head {
        return Vec::new();
    }
    let limit_arg = format!("-n{RECENT_COMMITS_LIMIT}");
    let Ok(out) = run_git(
        workspace,
        &["log", &limit_arg, "--format=%H%x1f%h%x1f%s%x1f%an%x1f%cr"],
    ) else {
        return Vec::new();
    };
    if !out.success() {
        return Vec::new();
    }
    let mut commits = Vec::new();
    for line in out.stdout_lossy().lines() {
        let fields: Vec<&str> = line.split('\x1f').collect();
        let (Some(&hash), Some(&short_hash), Some(&subject), Some(&author), Some(&rel_time)) = (
            fields.first(),
            fields.get(1),
            fields.get(2),
            fields.get(3),
            fields.get(4),
        ) else {
            continue;
        };
        commits.push(CommitSummary {
            hash: hash.to_string(),
            short_hash: short_hash.to_string(),
            subject: subject.to_string(),
            author: author.to_string(),
            relative_time: rel_time.to_string(),
        });
    }
    commits
}

fn parse_numstat_map(stdout: &[u8]) -> HashMap<String, (usize, usize, bool)> {
    let mut stats = HashMap::new();
    let tokens: Vec<&[u8]> = stdout.split(|&b| b == 0).collect();
    let mut idx: usize = 0;
    while let Some(tok) = tokens.get(idx) {
        idx = idx.saturating_add(1);
        if tok.is_empty() {
            continue;
        }
        let text = String::from_utf8_lossy(tok);
        let parts: Vec<&str> = text.split('\t').collect();
        let (Some(&add_s), Some(&del_s), Some(&path_field)) =
            (parts.first(), parts.get(1), parts.get(2))
        else {
            continue;
        };
        let is_binary = add_s == "-" || del_s == "-";
        let adds = add_s.parse::<usize>().unwrap_or(0);
        let dels = del_s.parse::<usize>().unwrap_or(0);
        let final_path = if path_field.is_empty() {
            // In `git diff --numstat -z`, renames have an empty 3rd tab field followed by old\0new\0.
            let _old = tokens.get(idx);
            let new_tok = tokens.get(idx.saturating_add(1));
            idx = idx.saturating_add(2);
            new_tok
                .map(|b| String::from_utf8_lossy(b).into_owned())
                .unwrap_or_default()
        } else {
            path_field.to_string()
        };
        if !final_path.is_empty() {
            stats.insert(final_path, (adds, dels, is_binary));
        }
    }
    stats
}

fn parse_name_status_z(stdout: &[u8]) -> Vec<(String, String, Option<String>)> {
    let mut items = Vec::new();
    let tokens: Vec<&[u8]> = stdout.split(|&b| b == 0).collect();
    let mut idx: usize = 0;
    while let Some(status_tok) = tokens.get(idx) {
        idx = idx.saturating_add(1);
        if status_tok.is_empty() {
            continue;
        }
        let status_code = String::from_utf8_lossy(status_tok);
        let first_ch = status_code.chars().next().unwrap_or('M');
        if first_ch == 'R' || first_ch == 'C' {
            let old_p = tokens
                .get(idx)
                .map(|b| String::from_utf8_lossy(b).into_owned())
                .unwrap_or_default();
            let new_p = tokens
                .get(idx.saturating_add(1))
                .map(|b| String::from_utf8_lossy(b).into_owned())
                .unwrap_or_default();
            idx = idx.saturating_add(2);
            if !new_p.is_empty() {
                items.push(("renamed".to_string(), new_p, Some(old_p)));
            }
        } else {
            let path = tokens
                .get(idx)
                .map(|b| String::from_utf8_lossy(b).into_owned())
                .unwrap_or_default();
            idx = idx.saturating_add(1);
            if !path.is_empty() {
                let kind = match first_ch {
                    'A' => "added",
                    'D' => "deleted",
                    'U' => "conflicted",
                    _ => "modified",
                };
                items.push((kind.to_string(), path, None));
            }
        }
    }
    items
}

fn untracked_file_stats(workspace: &Path, rel_path: &str) -> (usize, bool) {
    let full = workspace.join(rel_path);
    let Ok(bytes) = fs::read(full) else {
        return (0, false);
    };
    let sample_len = bytes.len().min(8192);
    if bytes.iter().take(sample_len).any(|&b| b == 0) {
        return (0, true);
    }
    let text = String::from_utf8_lossy(&bytes);
    (text.lines().count(), false)
}

fn collect_working_changes(
    workspace: &Path,
    mode: &str,
    has_head: bool,
) -> Vec<ChangedFileSummary> {
    let Ok(porcelain) = run_git(workspace, &["status", "--porcelain=v1", "-z", "-uall"]) else {
        return Vec::new();
    };
    if !porcelain.success() {
        return Vec::new();
    }

    let numstat_map = match (mode, has_head) {
        ("staged", true) => run_git(workspace, &["diff", "--cached", "--numstat", "-z", "HEAD"])
            .map(|o| parse_numstat_map(&o.stdout))
            .unwrap_or_default(),
        ("unstaged", _) => run_git(workspace, &["diff", "--numstat", "-z"])
            .map(|o| parse_numstat_map(&o.stdout))
            .unwrap_or_default(),
        (_, true) => run_git(workspace, &["diff", "--numstat", "-z", "HEAD"])
            .map(|o| parse_numstat_map(&o.stdout))
            .unwrap_or_default(),
        _ => HashMap::new(),
    };

    let mut out = Vec::new();
    let tokens: Vec<&[u8]> = porcelain.stdout.split(|&b| b == 0).collect();
    let mut idx: usize = 0;
    while let Some(entry_bytes) = tokens.get(idx) {
        idx = idx.saturating_add(1);
        if entry_bytes.len() < 4 {
            continue;
        }
        let text = String::from_utf8_lossy(entry_bytes);
        let mut chars = text.chars();
        let x = chars.next().unwrap_or(' ');
        let y = chars.next().unwrap_or(' ');
        let _sp = chars.next();
        let path: String = chars.collect();

        let old_path = if x == 'R' || x == 'C' {
            let prev = tokens
                .get(idx)
                .map(|b| String::from_utf8_lossy(b).into_owned());
            idx = idx.saturating_add(1);
            prev
        } else {
            None
        };

        let is_untracked = x == '?' && y == '?';
        let staged = !is_untracked && x != ' ';
        let unstaged = is_untracked || y != ' ';

        if mode == "staged" && !staged {
            continue;
        }
        if mode == "unstaged" && !unstaged {
            continue;
        }

        let status = if is_untracked {
            "untracked"
        } else if x == 'U' || y == 'U' || (x == 'A' && y == 'A') || (x == 'D' && y == 'D') {
            "conflicted"
        } else if mode == "staged" {
            match x {
                'A' => "added",
                'D' => "deleted",
                'R' => "renamed",
                _ => "modified",
            }
        } else if mode == "unstaged" {
            match y {
                'D' => "deleted",
                _ => "modified",
            }
        } else if x == 'R' || y == 'R' {
            "renamed"
        } else if x == 'A' && y != 'D' {
            "added"
        } else if x == 'D' || y == 'D' {
            "deleted"
        } else {
            "modified"
        };

        let (additions, deletions, is_binary) = if is_untracked || (!has_head && status == "added")
        {
            let (lines, bin) = untracked_file_stats(workspace, &path);
            (lines, 0, bin)
        } else {
            numstat_map.get(&path).copied().unwrap_or((0, 0, false))
        };

        out.push(ChangedFileSummary {
            folder: folder_of(&path),
            is_spec: path.starts_with(&format!("{SPEC_DIR}/")),
            path,
            old_path,
            status: status.to_string(),
            staged,
            unstaged,
            additions,
            deletions,
            is_binary,
        });
    }

    out.sort_by(|a, b| a.path.cmp(&b.path));
    out
}

fn collect_ref_diff_changes(
    workspace: &Path,
    diff_args_status: &[&str],
    diff_args_numstat: &[&str],
) -> Vec<ChangedFileSummary> {
    let name_status = run_git(workspace, diff_args_status)
        .map(|o| parse_name_status_z(&o.stdout))
        .unwrap_or_default();
    let numstat = run_git(workspace, diff_args_numstat)
        .map(|o| parse_numstat_map(&o.stdout))
        .unwrap_or_default();

    let mut out = Vec::new();
    for (status, path, old_path) in name_status {
        let (additions, deletions, is_binary) =
            numstat.get(&path).copied().unwrap_or((0, 0, false));
        out.push(ChangedFileSummary {
            folder: folder_of(&path),
            is_spec: path.starts_with(&format!("{SPEC_DIR}/")),
            path,
            old_path,
            status,
            staged: false,
            unstaged: false,
            additions,
            deletions,
            is_binary,
        });
    }
    out.sort_by(|a, b| a.path.cmp(&b.path));
    out
}

// Spec: GIT-2, GIT-3, GIT-4, GIT-6, GIT-8
pub fn get_git_overview(
    workspace: &Path,
    mode: &str,
    target: &str,
) -> AtlasResult<GitOverviewPayload> {
    if !is_git_repo(workspace) {
        return Ok(GitOverviewPayload {
            is_repo: false,
            branch: String::new(),
            head_short: String::new(),
            upstream: None,
            ahead: 0,
            behind: 0,
            mode: mode.to_string(),
            target: target.to_string(),
            compare_label: "Not a Git repository".to_string(),
            branches: Vec::new(),
            recent_commits: Vec::new(),
            files: Vec::new(),
            folders: Vec::new(),
            total_additions: 0,
            total_deletions: 0,
            spec_diff: None,
        });
    }

    let (branch, head_short, upstream, ahead, behind, has_head) = read_branch_meta(workspace);
    let branches = list_local_branches(workspace);
    let recent_commits = list_recent_commits(workspace, has_head);

    let effective_mode = match mode {
        "unstaged" | "staged" | "branch" | "commit" => mode,
        _ => "working",
    };

    let (files, compare_label, spec_base_ref, spec_target_ref): (
        Vec<ChangedFileSummary>,
        String,
        Option<String>,
        Option<String>,
    ) = match effective_mode {
        "branch" if !target.is_empty() => {
            let list = collect_ref_diff_changes(
                workspace,
                &["diff", "--name-status", "-z", target],
                &["diff", "--numstat", "-z", target],
            );
            (
                list,
                format!("Working tree vs {target}"),
                Some(target.to_string()),
                None,
            )
        }
        "commit" if !target.is_empty() => {
            let short_t: String = target.chars().take(7).collect();
            let list = collect_ref_diff_changes(
                workspace,
                &[
                    " diff-tree".trim(),
                    "--no-commit-id",
                    "--root",
                    "-r",
                    "--name-status",
                    "-z",
                    target,
                ],
                &[
                    "diff-tree",
                    "--no-commit-id",
                    "--root",
                    "-r",
                    "--numstat",
                    "-z",
                    target,
                ],
            );
            let parent_ref = format!("{target}~1");
            (
                list,
                format!("Commit {short_t}"),
                Some(parent_ref),
                Some(target.to_string()),
            )
        }
        "staged" => (
            collect_working_changes(workspace, "staged", has_head),
            "Staged changes vs HEAD".to_string(),
            if has_head {
                Some("HEAD".to_string())
            } else {
                None
            },
            None,
        ),
        "unstaged" => (
            collect_working_changes(workspace, "unstaged", has_head),
            "Unstaged working tree vs Index".to_string(),
            if has_head {
                Some("HEAD".to_string())
            } else {
                None
            },
            None,
        ),
        _ => (
            collect_working_changes(workspace, "working", has_head),
            if has_head {
                "Working tree + staged vs HEAD".to_string()
            } else {
                "Unborn branch (all working files)".to_string()
            },
            if has_head {
                Some("HEAD".to_string())
            } else {
                None
            },
            None,
        ),
    };

    let mut folder_map: BTreeMap<String, FolderChangeSummary> = BTreeMap::new();
    let mut total_additions: usize = 0;
    let mut total_deletions: usize = 0;
    for file in &files {
        total_additions = total_additions.saturating_add(file.additions);
        total_deletions = total_deletions.saturating_add(file.deletions);
        let entry = folder_map
            .entry(file.folder.clone())
            .or_insert_with(|| FolderChangeSummary {
                folder: file.folder.clone(),
                file_count: 0,
                additions: 0,
                deletions: 0,
            });
        entry.file_count = entry.file_count.saturating_add(1);
        entry.additions = entry.additions.saturating_add(file.additions);
        entry.deletions = entry.deletions.saturating_add(file.deletions);
    }

    let mut folders: Vec<FolderChangeSummary> = folder_map.into_values().collect();
    folders.sort_by(|a, b| {
        let vol_b = b.additions.saturating_add(b.deletions);
        let vol_a = a.additions.saturating_add(a.deletions);
        vol_b.cmp(&vol_a).then_with(|| a.folder.cmp(&b.folder))
    });

    let touches_spec = files.iter().any(|f| f.is_spec);
    let spec_diff = if touches_spec {
        compute_git_spec_diff(
            workspace,
            spec_base_ref.as_deref(),
            spec_target_ref.as_deref(),
        )
    } else {
        None
    };

    Ok(GitOverviewPayload {
        is_repo: true,
        branch,
        head_short,
        upstream,
        ahead,
        behind,
        mode: effective_mode.to_string(),
        target: target.to_string(),
        compare_label,
        branches,
        recent_commits,
        files,
        folders,
        total_additions,
        total_deletions,
        spec_diff,
    })
}

fn compute_git_spec_diff(
    workspace: &Path,
    base_ref: Option<&str>,
    target_ref: Option<&str>,
) -> Option<SpecDiffPayload> {
    let base_built = match base_ref {
        Some(r) => {
            let (raw_opt, trees) = read_git_ref_spec_files(workspace, r).ok()?;
            raw_opt.map(|raw| build_spec(raw, &trees))
        }
        None => None,
    };
    let target_built = match target_ref {
        Some(r) => {
            let (raw_opt, trees) = read_git_ref_spec_files(workspace, r).ok()?;
            raw_opt.map(|raw| build_spec(raw, &trees))
        }
        None => read_working_spec_files(workspace)
            .ok()
            .flatten()
            .map(|raw| build_spec(raw, &HashMap::new())),
    };
    if base_built.is_none() && target_built.is_none() {
        return None;
    }
    let base_label = base_ref.unwrap_or("Empty");
    let target_label = target_ref.unwrap_or("Working tree");
    Some(diff_specs(
        base_built.as_ref(),
        target_built.as_ref(),
        base_label,
        target_label,
    ))
}

// Spec: GIT-5, GIT-6
pub fn get_git_file_diff(
    workspace: &Path,
    mode: &str,
    target: &str,
    rel_path: &str,
) -> AtlasResult<FileDiffPayload> {
    let overview = get_git_overview(workspace, mode, target)?;
    let summary = overview.files.iter().find(|f| f.path == rel_path);
    let status = summary
        .map(|s| s.status.clone())
        .unwrap_or_else(|| "modified".to_string());
    let old_path = summary.and_then(|s| s.old_path.clone());
    let additions = summary.map_or(0, |s| s.additions);
    let deletions = summary.map_or(0, |s| s.deletions);
    let is_binary = summary.is_some_and(|s| s.is_binary);
    let is_spec = is_spec_json_path(rel_path);

    let hunks = if is_binary {
        Vec::new()
    } else if status == "untracked" || (overview.head_short.is_empty() && status == "added") {
        let content = fs::read_to_string(workspace.join(rel_path)).unwrap_or_default();
        synthesize_added_patch(&content)
    } else {
        let patch_out = match mode {
            "staged" => run_git(
                workspace,
                &[
                    "diff",
                    "--no-ext-diff",
                    "--no-color",
                    "--cached",
                    "HEAD",
                    "--",
                    rel_path,
                ],
            )?,
            "unstaged" => run_git(
                workspace,
                &["diff", "--no-ext-diff", "--no-color", "--", rel_path],
            )?,
            "branch" if !target.is_empty() => run_git(
                workspace,
                &[
                    "diff",
                    "--no-ext-diff",
                    "--no-color",
                    target,
                    "--",
                    rel_path,
                ],
            )?,
            "commit" if !target.is_empty() => run_git(
                workspace,
                &[
                    "show",
                    "--no-ext-diff",
                    "--no-color",
                    "--format=",
                    target,
                    "--",
                    rel_path,
                ],
            )?,
            _ => run_git(
                workspace,
                &[
                    "diff",
                    "--no-ext-diff",
                    "--no-color",
                    "HEAD",
                    "--",
                    rel_path,
                ],
            )?,
        };
        parse_patch(&patch_out.stdout_lossy())
    };

    let spec_item_change = if is_spec {
        let item_id = spec_item_id_from_repo_path(rel_path);
        overview
            .spec_diff
            .and_then(|sd| item_id.and_then(|id| sd.items.into_iter().find(|it| it.id == id)))
    } else {
        None
    };

    Ok(FileDiffPayload {
        path: rel_path.to_string(),
        old_path,
        status,
        additions,
        deletions,
        is_binary,
        is_spec,
        hunks,
        spec_item_change,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::process::Command;
    use tempfile::tempdir;

    // Spec: GIT-2, GIT-3, GIT-4, GIT-5, GIT-6, GIT-8
    #[test]
    fn computes_overview_folder_bars_word_diffs_and_semantic_spec_diffs() {
        let dir = tempdir().unwrap();
        let root = dir.path();
        Command::new("git")
            .args(["init", "-q", "-b", "main"])
            .current_dir(root)
            .status()
            .unwrap();
        Command::new("git")
            .args(["config", "user.email", "test@example.com"])
            .current_dir(root)
            .status()
            .unwrap();
        Command::new("git")
            .args(["config", "user.name", "Tester"])
            .current_dir(root)
            .status()
            .unwrap();

        fs::create_dir_all(root.join(".spec")).unwrap();
        fs::create_dir_all(root.join("src")).unwrap();
        fs::write(
            root.join(".spec/index.json"),
            r#"{"title":"Demo","requirements":[{"id":"D-1","text":"Retries up to 3 times."}]}"#,
        )
        .unwrap();
        fs::write(
            root.join("src/app.rs"),
            "pub fn retries() -> u32 {\n    3\n}\n",
        )
        .unwrap();
        Command::new("git")
            .args(["add", "."])
            .current_dir(root)
            .status()
            .unwrap();
        Command::new("git")
            .args(["commit", "-q", "-m", "initial"])
            .current_dir(root)
            .status()
            .unwrap();

        // Simulate an agent modifying both `.spec/index.json` and `src/app.rs`, plus creating a new file!
        fs::write(
            root.join(".spec/index.json"),
            r#"{"title":"Demo","requirements":[{"id":"D-1","text":"Retries up to 5 times.","version":2,"history":[{"version":1,"text":"Retries up to 3 times.","reason":"3 was too few."}]}]}"#,
        )
        .unwrap();
        fs::write(
            root.join("src/app.rs"),
            "pub fn retries() -> u32 {\n    5\n}\n",
        )
        .unwrap();
        fs::write(root.join("src/extra.rs"), "pub const READY: bool = true;\n").unwrap();

        let overview = get_git_overview(root, "working", "").unwrap();
        assert!(overview.is_repo);
        assert_eq!(overview.branch, "main");
        assert_eq!(overview.files.len(), 3);
        assert_eq!(overview.recent_commits.len(), 1);
        assert!(overview.spec_diff.is_some());

        let code_diff = get_git_file_diff(root, "working", "", "src/app.rs").unwrap();
        assert_eq!(code_diff.hunks.len(), 1);

        let spec_file_diff = get_git_file_diff(root, "working", "", ".spec/index.json").unwrap();
        assert!(spec_file_diff.spec_item_change.is_some());
    }
}
