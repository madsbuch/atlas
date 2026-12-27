// Workspace file tree, safe path resolution, file reading/writing/creation,
// image preview data URLs, binary & size guards, and per-line Git gutter markers.
// Spec: FIL-1, FIL-3, FIL-4, FIL-5, FIL-6, FIL-7, FIL-8, FIL-9, FIL-10

use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs;
use std::path::{Component, Path, PathBuf};

use base64::Engine;
use serde::{Deserialize, Serialize};
use walkdir::WalkDir;

use crate::diff::{gutter_markers_from_patch, GutterKind, GutterMarker};
use crate::error::{AtlasError, AtlasResult};
use crate::git_cmd::{is_git_repo, run_git};

// Spec: FIL-5, FIL-10
pub const MAX_EDITOR_FILE_BYTES: u64 = 2_097_152;
pub const MAX_IMAGE_FILE_BYTES: u64 = 16_777_216;
pub const MAX_WORKSPACE_FILES: usize = 20_000;

pub fn is_heavy_vendor_or_build_dir(name: &str) -> bool {
    matches!(
        name,
        "node_modules"
            | "target"
            | ".elm"
            | "elm-stuff"
            | "dist"
            | ".cache"
            | ".local"
            | ".cargo"
            | ".rustup"
            | ".bun"
            | ".npm"
            | ".pnpm-store"
            | ".venv"
            | "venv"
            | "__pycache__"
            | ".atlas-worktrees"
    )
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FileTreeNode {
    pub name: String,
    pub path: String,
    pub is_dir: bool,
    pub git_status: Option<String>,
    pub has_changes: bool,
    pub ignored: bool,
    pub size_bytes: u64,
    pub children: Vec<FileTreeNode>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FlatFileEntry {
    pub path: String,
    pub name: String,
    pub git_status: Option<String>,
    pub ignored: bool,
    pub size_bytes: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FileTreePayload {
    pub root_name: String,
    pub include_ignored: bool,
    pub total_files: usize,
    pub tree: Vec<FileTreeNode>,
    pub flat_files: Vec<FlatFileEntry>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OpenedFilePayload {
    pub path: String,
    pub name: String,
    pub language: String,
    pub size_bytes: u64,
    pub editable: bool,
    pub uneditable_reason: Option<String>,
    pub is_image: bool,
    pub image_mime: Option<String>,
    pub image_data_url: Option<String>,
    pub content: String,
    pub disk_version: String,
    pub gutter: Vec<GutterMarker>,
}

fn normalize_rel_path(rel_path: &str) -> AtlasResult<PathBuf> {
    let trimmed = rel_path.trim().trim_start_matches('/');
    if trimmed.is_empty() {
        return Err(AtlasError::msg("File path cannot be empty."));
    }
    let candidate = Path::new(trimmed);
    let mut clean = PathBuf::new();
    for comp in candidate.components() {
        match comp {
            Component::Normal(part) => {
                if part == ".git" {
                    return Err(AtlasError::msg("Refusing to edit paths inside .git."));
                }
                clean.push(part);
            }
            Component::CurDir => {}
            Component::ParentDir | Component::RootDir | Component::Prefix(_) => {
                return Err(AtlasError::msg(
                    "Path must be relative and stay inside the workspace.",
                ));
            }
        }
    }
    if clean.as_os_str().is_empty() {
        return Err(AtlasError::msg("File path cannot be empty."));
    }
    Ok(clean)
}

pub fn resolve_workspace_path(workspace: &Path, rel_path: &str) -> AtlasResult<(PathBuf, String)> {
    let canonical_ws = fs::canonicalize(workspace)?;
    let clean_rel = normalize_rel_path(rel_path)?;
    let full = canonical_ws.join(&clean_rel);
    if full.exists() {
        let canonical_target = fs::canonicalize(&full)?;
        if !canonical_target.starts_with(&canonical_ws) {
            return Err(AtlasError::msg(
                "Resolved symlink points outside the active workspace.",
            ));
        }
    }
    let normalized_rel = clean_rel.to_string_lossy().replace('\\', "/");
    Ok((full, normalized_rel))
}

pub fn detect_language(path: &str) -> String {
    let lower = path.to_ascii_lowercase();
    let ext = lower
        .rsplit_once('.')
        .map(|(_, e)| e)
        .unwrap_or(lower.as_str());
    match ext {
        "rs" => "rust",
        "elm" => "elm",
        "ts" | "tsx" | "mts" | "cts" => "typescript",
        "js" | "jsx" | "mjs" | "cjs" => "javascript",
        "json" | "jsonc" => "json",
        "md" | "markdown" | "txt" => "markdown",
        "css" | "scss" => "css",
        "html" | "htm" | "svg" | "xml" => "html",
        "py" => "python",
        "toml" | "yaml" | "yml" | "sh" => "toml",
        "png" | "jpg" | "jpeg" | "gif" | "webp" | "ico" | "bmp" | "avif" => "image",
        _ => "plain",
    }
    .to_string()
}

// Spec: FIL-10
pub fn detect_image_mime(path: &str) -> Option<&'static str> {
    let lower = path.to_ascii_lowercase();
    let (_, ext) = lower.rsplit_once('.')?;
    match ext {
        "png" => Some("image/png"),
        "jpg" | "jpeg" => Some("image/jpeg"),
        "gif" => Some("image/gif"),
        "webp" => Some("image/webp"),
        "svg" => Some("image/svg+xml"),
        "ico" => Some("image/x-icon"),
        "bmp" => Some("image/bmp"),
        "avif" => Some("image/avif"),
        _ => None,
    }
}

/// FNV-1a 64-bit content fingerprint used to detect external agent edits on disk.
// Spec: FIL-8
pub fn compute_disk_version(bytes: &[u8]) -> String {
    let mut hash: u64 = 0xcbf2_9ce4_8422_2325;
    for &byte in bytes {
        hash ^= u64::from(byte);
        hash = hash.wrapping_mul(0x0100_0000_01b3);
    }
    format!("{hash:016x}:{}", bytes.len())
}

struct GitStatusInfo {
    statuses: HashMap<String, String>,
    ignored_prefixes: Vec<String>,
    ignored_exact: HashSet<String>,
}

fn collect_git_status_info(workspace: &Path) -> GitStatusInfo {
    if !is_git_repo(workspace) {
        return GitStatusInfo {
            statuses: HashMap::new(),
            ignored_prefixes: Vec::new(),
            ignored_exact: HashSet::new(),
        };
    }
    let Ok(out) = run_git(
        workspace,
        &[
            "status",
            "--porcelain=v1",
            "-z",
            "-uall",
            "--ignored=matching",
        ],
    ) else {
        return GitStatusInfo {
            statuses: HashMap::new(),
            ignored_prefixes: Vec::new(),
            ignored_exact: HashSet::new(),
        };
    };
    if !out.success() {
        return GitStatusInfo {
            statuses: HashMap::new(),
            ignored_prefixes: Vec::new(),
            ignored_exact: HashSet::new(),
        };
    }

    let mut statuses = HashMap::new();
    let mut ignored_prefixes = Vec::new();
    let mut ignored_exact = HashSet::new();

    let entries: Vec<&[u8]> = out.stdout.split(|&b| b == 0).collect();
    let mut idx: usize = 0;
    while let Some(entry_bytes) = entries.get(idx) {
        idx = idx.saturating_add(1);
        if entry_bytes.len() < 4 {
            continue;
        }
        let text = String::from_utf8_lossy(entry_bytes);
        let mut chars = text.chars();
        let x = chars.next().unwrap_or(' ');
        let y = chars.next().unwrap_or(' ');
        let _space = chars.next();
        let path_part: String = chars.collect();

        if x == 'R' || x == 'C' {
            // In `-z` porcelain v1, rename/copy is followed by the old path in the next NUL token.
            idx = idx.saturating_add(1);
        }

        if x == '!' && y == '!' {
            if let Some(dir_prefix) = path_part.strip_suffix('/') {
                ignored_prefixes.push(format!("{dir_prefix}/"));
                ignored_exact.insert(dir_prefix.to_string());
            } else {
                ignored_exact.insert(path_part);
            }
            continue;
        }

        let badge = classify_xy(x, y);
        if let Some(status_name) = badge {
            statuses.insert(path_part, status_name.to_string());
        }
    }

    GitStatusInfo {
        statuses,
        ignored_prefixes,
        ignored_exact,
    }
}

fn classify_xy(x: char, y: char) -> Option<&'static str> {
    if x == '?' && y == '?' {
        return Some("untracked");
    }
    if x == 'U' || y == 'U' || (x == 'A' && y == 'A') || (x == 'D' && y == 'D') {
        return Some("conflicted");
    }
    if x == 'R' || y == 'R' {
        return Some("renamed");
    }
    if x == 'A' || y == 'A' {
        return Some("added");
    }
    if x == 'D' || y == 'D' {
        return Some("deleted");
    }
    if x == 'M' || y == 'M' || x == 'T' || y == 'T' {
        return Some("modified");
    }
    None
}

fn is_path_ignored(rel: &str, info: &GitStatusInfo) -> bool {
    if info.ignored_exact.contains(rel) {
        return true;
    }
    info.ignored_prefixes
        .iter()
        .any(|prefix| rel.starts_with(prefix))
}

#[derive(Default)]
struct DirBuilder {
    name: String,
    path: String,
    ignored: bool,
    dirs: BTreeMap<String, DirBuilder>,
    files: Vec<FileTreeNode>,
}

impl DirBuilder {
    fn into_nodes(self) -> Vec<FileTreeNode> {
        let mut dir_entries: Vec<DirBuilder> = self.dirs.into_values().collect();
        dir_entries.sort_by(|a, b| {
            a.name
                .to_ascii_lowercase()
                .cmp(&b.name.to_ascii_lowercase())
                .then_with(|| a.name.cmp(&b.name))
        });

        let mut out = Vec::with_capacity(dir_entries.len().saturating_add(self.files.len()));
        for dir in dir_entries {
            let name = dir.name.clone();
            let path = dir.path.clone();
            let ignored = dir.ignored;
            let children = dir.into_nodes();
            let has_changes = children
                .iter()
                .any(|c| c.has_changes || c.git_status.is_some());
            out.push(FileTreeNode {
                name,
                path,
                is_dir: true,
                git_status: None,
                has_changes,
                ignored,
                size_bytes: 0,
                children,
            });
        }

        let mut files = self.files;
        files.sort_by(|a, b| {
            a.name
                .to_ascii_lowercase()
                .cmp(&b.name.to_ascii_lowercase())
                .then_with(|| a.name.cmp(&b.name))
        });
        out.extend(files);
        out
    }
}

// Spec: FIL-1, FIL-3
pub fn list_workspace_files(
    workspace: &Path,
    include_ignored: bool,
) -> AtlasResult<FileTreePayload> {
    let canonical = fs::canonicalize(workspace)?;
    let root_name = canonical
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_else(|| canonical.to_string_lossy().into_owned());

    let git_info = collect_git_status_info(&canonical);
    let mut root_builder = DirBuilder::default();
    let mut flat_files = Vec::new();

    let walker = WalkDir::new(&canonical).follow_links(false).into_iter();
    for entry in walker.filter_entry(|e| {
        if e.depth() == 0 {
            return true;
        }
        let name = e.file_name().to_string_lossy();
        if name == ".git" {
            return false;
        }
        if !include_ignored {
            if e.file_type().is_dir() && is_heavy_vendor_or_build_dir(&name) {
                return false;
            }
            if let Ok(rel) = e.path().strip_prefix(&canonical) {
                let rel_str = rel.to_string_lossy().replace('\\', "/");
                if is_path_ignored(&rel_str, &git_info) {
                    return false;
                }
            }
        }
        true
    }) {
        if flat_files.len() >= MAX_WORKSPACE_FILES {
            break;
        }
        let Ok(entry) = entry else {
            continue;
        };
        if entry.depth() == 0 {
            continue;
        }
        let Ok(rel) = entry.path().strip_prefix(&canonical) else {
            continue;
        };
        let rel_str = rel.to_string_lossy().replace('\\', "/");
        let ignored = is_path_ignored(&rel_str, &git_info);
        if ignored && !include_ignored {
            continue;
        }

        let parts: Vec<&str> = rel_str.split('/').collect();
        if entry.file_type().is_dir() {
            insert_dir(&mut root_builder, &parts, ignored);
        } else if entry.file_type().is_file() || entry.file_type().is_symlink() {
            let size_bytes = entry.metadata().map(|m| m.len()).unwrap_or(0);
            let name = entry.file_name().to_string_lossy().into_owned();
            let git_status = git_info.statuses.get(&rel_str).cloned();
            let has_changes = git_status.is_some();

            flat_files.push(FlatFileEntry {
                path: rel_str.clone(),
                name: name.clone(),
                git_status: git_status.clone(),
                ignored,
                size_bytes,
            });

            let node = FileTreeNode {
                name,
                path: rel_str.clone(),
                is_dir: false,
                git_status,
                has_changes,
                ignored,
                size_bytes,
                children: Vec::new(),
            };
            insert_file(&mut root_builder, &parts, node);
        }
    }

    flat_files.sort_by(|a, b| a.path.cmp(&b.path));
    let total_files = flat_files.len();
    let tree = root_builder.into_nodes();

    Ok(FileTreePayload {
        root_name,
        include_ignored,
        total_files,
        tree,
        flat_files,
    })
}

fn insert_dir(root: &mut DirBuilder, parts: &[&str], ignored: bool) {
    let mut current = root;
    let mut prefix = String::new();
    for &part in parts {
        if !prefix.is_empty() {
            prefix.push('/');
        }
        prefix.push_str(part);
        current = current
            .dirs
            .entry(part.to_string())
            .or_insert_with(|| DirBuilder {
                name: part.to_string(),
                path: prefix.clone(),
                ignored,
                dirs: BTreeMap::new(),
                files: Vec::new(),
            });
    }
}

fn insert_file(root: &mut DirBuilder, parts: &[&str], file_node: FileTreeNode) {
    let mut current = root;
    let mut prefix = String::new();
    let dir_count = parts.len().saturating_sub(1);
    for idx in 0..dir_count {
        let Some(&part) = parts.get(idx) else {
            break;
        };
        if !prefix.is_empty() {
            prefix.push('/');
        }
        prefix.push_str(part);
        current = current
            .dirs
            .entry(part.to_string())
            .or_insert_with(|| DirBuilder {
                name: part.to_string(),
                path: prefix.clone(),
                ignored: false,
                dirs: BTreeMap::new(),
                files: Vec::new(),
            });
    }
    current.files.push(file_node);
}

fn compute_file_gutter(workspace: &Path, rel_path: &str, content: &str) -> Vec<GutterMarker> {
    if !is_git_repo(workspace) {
        return Vec::new();
    }
    // Check if file is tracked in HEAD; if not tracked, mark non-empty lines as Added.
    let in_head = run_git(workspace, &["cat-file", "-e", &format!("HEAD:{rel_path}")])
        .map(|out| out.success())
        .unwrap_or(false);

    if !in_head {
        let line_count = content.lines().count();
        return (1..=line_count)
            .filter_map(|n| u32::try_from(n).ok())
            .map(|line| GutterMarker {
                line,
                kind: GutterKind::Added,
            })
            .collect();
    }

    let Ok(diff_out) = run_git(
        workspace,
        &[
            "diff",
            "--no-ext-diff",
            "--no-color",
            "-U0",
            "HEAD",
            "--",
            rel_path,
        ],
    ) else {
        return Vec::new();
    };
    gutter_markers_from_patch(&diff_out.stdout_lossy())
}

// Spec: FIL-4, FIL-5, FIL-6, FIL-8, FIL-10
pub fn read_workspace_file(workspace: &Path, rel_path: &str) -> AtlasResult<OpenedFilePayload> {
    let (full, clean_rel) = resolve_workspace_path(workspace, rel_path)?;
    let meta = fs::metadata(&full)
        .map_err(|err| AtlasError::msg(format!("Cannot read \"{clean_rel}\": {err}")))?;
    if !meta.is_file() {
        return Err(AtlasError::msg(format!(
            "\"{clean_rel}\" is not a regular file."
        )));
    }

    let name = full
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_else(|| clean_rel.clone());
    let language = detect_language(&clean_rel);
    let size_bytes = meta.len();

    if let Some(mime) = detect_image_mime(&clean_rel) {
        if size_bytes > MAX_IMAGE_FILE_BYTES {
            return Ok(OpenedFilePayload {
                path: clean_rel,
                name,
                language,
                size_bytes,
                editable: false,
                uneditable_reason: Some(format!(
                    "Image exceeds the {MAX_IMAGE_FILE_BYTES} byte preview limit."
                )),
                is_image: false,
                image_mime: Some(mime.to_string()),
                image_data_url: None,
                content: String::new(),
                disk_version: format!("large-image:{size_bytes}"),
                gutter: Vec::new(),
            });
        }
        let bytes = fs::read(&full)?;
        let disk_version = compute_disk_version(&bytes);
        let b64 = base64::engine::general_purpose::STANDARD.encode(&bytes);
        let data_url = format!("data:{mime};base64,{b64}");

        if mime == "image/svg+xml" && size_bytes <= MAX_EDITOR_FILE_BYTES {
            if let Ok(svg_content) = String::from_utf8(bytes) {
                let gutter = compute_file_gutter(workspace, &clean_rel, &svg_content);
                return Ok(OpenedFilePayload {
                    path: clean_rel,
                    name,
                    language: "html".to_string(),
                    size_bytes,
                    editable: true,
                    uneditable_reason: None,
                    is_image: true,
                    image_mime: Some(mime.to_string()),
                    image_data_url: Some(data_url),
                    content: svg_content,
                    disk_version,
                    gutter,
                });
            }
        }

        return Ok(OpenedFilePayload {
            path: clean_rel,
            name,
            language,
            size_bytes,
            editable: false,
            uneditable_reason: None,
            is_image: true,
            image_mime: Some(mime.to_string()),
            image_data_url: Some(data_url),
            content: String::new(),
            disk_version,
            gutter: Vec::new(),
        });
    }

    if size_bytes > MAX_EDITOR_FILE_BYTES {
        return Ok(OpenedFilePayload {
            path: clean_rel,
            name,
            language,
            size_bytes,
            editable: false,
            uneditable_reason: Some(format!(
                "File exceeds the {MAX_EDITOR_FILE_BYTES} byte editor limit."
            )),
            is_image: false,
            image_mime: None,
            image_data_url: None,
            content: String::new(),
            disk_version: format!("large:{size_bytes}"),
            gutter: Vec::new(),
        });
    }

    let bytes = fs::read(&full)?;
    let sample_len = bytes.len().min(8192);
    let has_nul = bytes.iter().take(sample_len).any(|&b| b == 0);
    if has_nul {
        return Ok(OpenedFilePayload {
            path: clean_rel,
            name,
            language,
            size_bytes,
            editable: false,
            uneditable_reason: Some("Binary file cannot be opened as editable text.".to_string()),
            is_image: false,
            image_mime: None,
            image_data_url: None,
            content: String::new(),
            disk_version: compute_disk_version(&bytes),
            gutter: Vec::new(),
        });
    }

    let Ok(content) = String::from_utf8(bytes.clone()) else {
        return Ok(OpenedFilePayload {
            path: clean_rel,
            name,
            language,
            size_bytes,
            editable: false,
            uneditable_reason: Some("File is not valid UTF-8 text.".to_string()),
            is_image: false,
            image_mime: None,
            image_data_url: None,
            content: String::new(),
            disk_version: compute_disk_version(&bytes),
            gutter: Vec::new(),
        });
    };

    let disk_version = compute_disk_version(&bytes);
    let gutter = compute_file_gutter(workspace, &clean_rel, &content);

    Ok(OpenedFilePayload {
        path: clean_rel,
        name,
        language,
        size_bytes,
        editable: true,
        uneditable_reason: None,
        is_image: false,
        image_mime: None,
        image_data_url: None,
        content,
        disk_version,
        gutter,
    })
}

// Spec: FIL-7
pub fn write_workspace_file(
    workspace: &Path,
    rel_path: &str,
    content: &str,
) -> AtlasResult<OpenedFilePayload> {
    let (full, clean_rel) = resolve_workspace_path(workspace, rel_path)?;
    if let Some(parent) = full.parent() {
        fs::create_dir_all(parent)?;
    }
    fs::write(&full, content.as_bytes())?;
    read_workspace_file(workspace, &clean_rel)
}

// Spec: FIL-9
pub fn create_workspace_file(workspace: &Path, rel_path: &str) -> AtlasResult<OpenedFilePayload> {
    let (full, clean_rel) = resolve_workspace_path(workspace, rel_path)?;
    if full.exists() {
        return Err(AtlasError::msg(format!(
            "\"{clean_rel}\" already exists in this workspace."
        )));
    }
    if let Some(parent) = full.parent() {
        fs::create_dir_all(parent)?;
    }
    fs::write(&full, b"")?;
    read_workspace_file(workspace, &clean_rel)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::process::Command;
    use tempfile::tempdir;

    // Spec: FIL-1, FIL-3, FIL-5, FIL-7, FIL-9
    #[test]
    fn lists_reads_writes_and_respects_gitignore_and_binary_guards() {
        let dir = tempdir().unwrap();
        let root = dir.path();
        Command::new("git")
            .args(["init", "-q"])
            .current_dir(root)
            .status()
            .unwrap();
        fs::write(root.join(".gitignore"), "ignored.log\nbuild/\n").unwrap();
        fs::write(root.join("ignored.log"), "secret").unwrap();
        fs::create_dir_all(root.join("build")).unwrap();
        fs::write(root.join("build/out.txt"), "built").unwrap();
        fs::create_dir_all(root.join("src")).unwrap();
        fs::write(root.join("src/lib.rs"), "pub fn hi() {}\n").unwrap();
        fs::write(root.join("logo.bin"), [0_u8, 159, 146, 150]).unwrap();

        let listed = list_workspace_files(root, false).unwrap();
        assert!(listed.flat_files.iter().any(|f| f.path == "src/lib.rs"));
        assert!(!listed.flat_files.iter().any(|f| f.path == "ignored.log"));
        assert!(!listed.flat_files.iter().any(|f| f.path == "build/out.txt"));

        let with_ignored = list_workspace_files(root, true).unwrap();
        assert!(with_ignored
            .flat_files
            .iter()
            .any(|f| f.path == "ignored.log" && f.ignored));

        let binary = read_workspace_file(root, "logo.bin").unwrap();
        assert!(!binary.editable);
        assert!(!binary.is_image);

        // Spec: FIL-10 — PNG and SVG open with base64 data URLs for the image viewer.
        let tiny_png: [u8; 8] = [0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A];
        fs::write(root.join("icon.png"), tiny_png).unwrap();
        let opened_png = read_workspace_file(root, "icon.png").unwrap();
        assert!(opened_png.is_image);
        assert!(!opened_png.editable);
        assert_eq!(opened_png.image_mime.as_deref(), Some("image/png"));
        assert!(opened_png
            .image_data_url
            .as_deref()
            .unwrap()
            .starts_with("data:image/png;base64,"));

        fs::write(
            root.join("badge.svg"),
            "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"16\" height=\"16\"></svg>",
        )
        .unwrap();
        let opened_svg = read_workspace_file(root, "badge.svg").unwrap();
        assert!(opened_svg.is_image);
        assert!(opened_svg.editable);
        assert_eq!(opened_svg.image_mime.as_deref(), Some("image/svg+xml"));

        let created = create_workspace_file(root, "notes/todo.md").unwrap();
        assert!(created.editable);
        let saved = write_workspace_file(root, "notes/todo.md", "hello\n").unwrap();
        assert_eq!(saved.content, "hello\n");
        assert_eq!(saved.gutter.len(), 1);
    }
}
