// VS Code extension manager: Open VSX search & download, safe pure-Rust `.vsix`
// ZIP extraction, `~/.vscode/extensions` importer, starter extension pack,
// and live parsing of declarative `contributes` (JSONC color themes, snippets,
// languages, commands, and configuration settings).
// Spec: EXT-1, EXT-2, APP-4

use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs;
use std::io::Read;
use std::path::{Component, Path, PathBuf};

use base64::Engine;
use flate2::read::DeflateDecoder;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use walkdir::WalkDir;

use crate::error::{AtlasError, AtlasResult};
use crate::files::detect_image_mime;
use crate::workspace::user_home_dir;

const MAX_VSIX_BYTES: usize = 96 * 1024 * 1024;
const MAX_EXTRACTED_FILE_BYTES: u64 = 48 * 1024 * 1024;

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ExtensionsStateFile {
    pub disabled_ids: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MarketplaceExtension {
    pub id: String,
    pub namespace: String,
    pub name: String,
    pub display_name: String,
    pub version: String,
    pub description: String,
    pub download_count: u64,
    pub icon_url: Option<String>,
    pub download_url: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ContributedTheme {
    pub id: String,
    pub label: String,
    pub extension_id: String,
    pub is_dark: bool,
    pub tokens: BTreeMap<String, String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ContributedSnippet {
    pub language: String,
    pub prefix: String,
    pub label: String,
    pub body: String,
    pub description: String,
    pub extension_id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ContributedCommand {
    pub command: String,
    pub title: String,
    pub category: Option<String>,
    pub extension_id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ContributedLanguage {
    pub id: String,
    pub aliases: Vec<String>,
    pub extensions: Vec<String>,
    pub extension_id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ContributedSetting {
    pub key: String,
    pub title: String,
    pub description: String,
    pub value_type: String,
    pub default_value: Value,
    pub current_value: Value,
    pub enum_values: Vec<String>,
    pub extension_id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct InstalledExtension {
    pub id: String,
    pub publisher: String,
    pub name: String,
    pub display_name: String,
    pub version: String,
    pub description: String,
    pub enabled: bool,
    pub has_runtime: bool,
    pub active_in_host: bool,
    pub activation_error: Option<String>,
    pub entrypoint: Option<String>,
    pub install_path: String,
    pub icon_data_url: Option<String>,
    pub categories: Vec<String>,
    pub themes: Vec<ContributedTheme>,
    pub commands: Vec<ContributedCommand>,
    pub languages: Vec<ContributedLanguage>,
    pub settings: Vec<ContributedSetting>,
    pub snippets_count: usize,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ExtensionsSnapshot {
    pub extensions: Vec<InstalledExtension>,
    pub themes: Vec<ContributedTheme>,
    pub snippets: Vec<ContributedSnippet>,
    pub commands: Vec<ContributedCommand>,
    pub languages: Vec<ContributedLanguage>,
    pub settings: BTreeMap<String, Value>,
    pub host_runtime: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HostExtensionDescriptor {
    pub id: String,
    pub version: String,
    pub enabled: bool,
    pub install_path: String,
    pub entrypoint: Option<String>,
    pub package_json: Value,
}

pub fn extensions_dir(config_dir: &Path) -> PathBuf {
    config_dir.join("extensions")
}

fn state_file_path(config_dir: &Path) -> PathBuf {
    config_dir.join("extensions_state.json")
}

fn settings_file_path(config_dir: &Path) -> PathBuf {
    config_dir.join("extension_settings.json")
}

pub fn load_extensions_state(config_dir: &Path) -> ExtensionsStateFile {
    let Ok(raw) = fs::read_to_string(state_file_path(config_dir)) else {
        return ExtensionsStateFile::default();
    };
    serde_json::from_str(&raw).unwrap_or_default()
}

pub fn save_extensions_state(config_dir: &Path, state: &ExtensionsStateFile) -> AtlasResult<()> {
    fs::create_dir_all(config_dir)?;
    let json = serde_json::to_string_pretty(state)?;
    fs::write(state_file_path(config_dir), format!("{json}\n"))?;
    Ok(())
}

pub fn load_extension_settings(config_dir: &Path) -> BTreeMap<String, Value> {
    let Ok(raw) = fs::read_to_string(settings_file_path(config_dir)) else {
        return BTreeMap::new();
    };
    serde_json::from_str(&raw).unwrap_or_default()
}

pub fn save_extension_setting(
    config_dir: &Path,
    key: &str,
    value: Value,
) -> AtlasResult<BTreeMap<String, Value>> {
    fs::create_dir_all(config_dir)?;
    let mut settings = load_extension_settings(config_dir);
    settings.insert(key.to_string(), value);
    let json = serde_json::to_string_pretty(&settings)?;
    fs::write(settings_file_path(config_dir), format!("{json}\n"))?;
    Ok(settings)
}

pub fn set_extension_enabled(config_dir: &Path, ext_id: &str, enabled: bool) -> AtlasResult<()> {
    let mut st = load_extensions_state(config_dir);
    let target = ext_id.to_ascii_lowercase();
    st.disabled_ids
        .retain(|id| id.to_ascii_lowercase() != target);
    if !enabled {
        st.disabled_ids.push(ext_id.to_string());
    }
    save_extensions_state(config_dir, &st)
}

pub fn uninstall_extension(config_dir: &Path, ext_id: &str) -> AtlasResult<()> {
    let root = extensions_dir(config_dir);
    if !root.is_dir() {
        return Ok(());
    }
    let target_low = ext_id.to_ascii_lowercase();
    for entry in fs::read_dir(&root)? {
        let Ok(entry) = entry else {
            continue;
        };
        let path = entry.path();
        if !path.is_dir() {
            continue;
        }
        if entry.file_name().to_string_lossy().starts_with('.') {
            continue;
        }
        let pkg_path = path.join("package.json");
        if let Ok(raw) = fs::read_to_string(&pkg_path) {
            if let Ok(pkg) = serde_json::from_str::<Value>(&raw) {
                let pub_name = pkg
                    .get("publisher")
                    .and_then(Value::as_str)
                    .unwrap_or("local");
                let name = pkg.get("name").and_then(Value::as_str).unwrap_or("");
                let id = format!("{pub_name}.{name}").to_ascii_lowercase();
                if id == target_low {
                    fs::remove_dir_all(&path)?;
                }
            }
        }
    }
    let mut st = load_extensions_state(config_dir);
    st.disabled_ids
        .retain(|id| id.to_ascii_lowercase() != target_low);
    let _ = save_extensions_state(config_dir, &st);
    Ok(())
}

// ------------------------------------------------------------ Open VSX Client

// Spec: EXT-1
pub async fn search_open_vsx(query: &str) -> AtlasResult<Vec<MarketplaceExtension>> {
    let client = reqwest::Client::builder()
        .user_agent("Atlas-Editor/0.1")
        .build()
        .map_err(|err| AtlasError::msg(format!("HTTP client error: {err}")))?;

    let trimmed = query.trim();
    let sort_by = if trimmed.is_empty() {
        "downloadCount"
    } else {
        "relevance"
    };
    let resp = client
        .get("https://open-vsx.org/api/-/search")
        .query(&[
            ("query", trimmed),
            ("size", "24"),
            ("sortBy", sort_by),
            ("sortOrder", "desc"),
        ])
        .send()
        .await
        .map_err(|err| AtlasError::msg(format!("Open VSX search failed: {err}")))?;

    if !resp.status().is_success() {
        return Err(AtlasError::msg(format!(
            "Open VSX returned HTTP {}",
            resp.status()
        )));
    }

    let body: Value = resp
        .json()
        .await
        .map_err(|err| AtlasError::msg(format!("Invalid Open VSX response: {err}")))?;

    let mut out = Vec::new();
    for item in body
        .get("extensions")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
    {
        let namespace = item
            .get("namespace")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();
        let name = item
            .get("name")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();
        if namespace.is_empty() || name.is_empty() {
            continue;
        }
        let id = format!("{namespace}.{name}");
        let display_name = item
            .get("displayName")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .unwrap_or(&name)
            .to_string();
        let version = item
            .get("version")
            .and_then(Value::as_str)
            .unwrap_or("0.0.0")
            .to_string();
        let description = item
            .get("description")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();
        let download_count = item
            .get("downloadCount")
            .and_then(Value::as_u64)
            .unwrap_or(0);
        let files = item.get("files");
        let icon_url = files
            .and_then(|f| f.get("icon"))
            .and_then(Value::as_str)
            .map(str::to_string);
        let download_url = files
            .and_then(|f| f.get("download"))
            .and_then(Value::as_str)
            .map(str::to_string);

        out.push(MarketplaceExtension {
            id,
            namespace,
            name,
            display_name,
            version,
            description,
            download_count,
            icon_url,
            download_url,
        });
    }
    Ok(out)
}

// Spec: EXT-1
pub async fn install_from_open_vsx(
    config_dir: &Path,
    namespace: &str,
    name: &str,
    download_url_hint: Option<&str>,
) -> AtlasResult<String> {
    let client = reqwest::Client::builder()
        .user_agent("Atlas-Editor/0.1")
        .build()
        .map_err(|err| AtlasError::msg(format!("HTTP client error: {err}")))?;

    let download_url = match download_url_hint.filter(|u| !u.trim().is_empty()) {
        Some(url) => url.to_string(),
        None => {
            let meta_url = format!("https://open-vsx.org/api/{namespace}/{name}/latest");
            let meta_resp = client.get(&meta_url).send().await.map_err(|err| {
                AtlasError::msg(format!("Open VSX metadata lookup failed: {err}"))
            })?;
            if !meta_resp.status().is_success() {
                return Err(AtlasError::msg(format!(
                    "Extension {namespace}.{name} not found on Open VSX (HTTP {}).",
                    meta_resp.status()
                )));
            }
            let meta_json: Value = meta_resp
                .json()
                .await
                .map_err(|err| AtlasError::msg(format!("Invalid Open VSX metadata: {err}")))?;
            meta_json
                .get("files")
                .and_then(|f| f.get("download"))
                .and_then(Value::as_str)
                .map(str::to_string)
                .ok_or_else(|| {
                    AtlasError::msg(format!(
                        "Open VSX metadata for {namespace}.{name} has no .vsix download URL."
                    ))
                })?
        }
    };

    let vsix_resp = client
        .get(&download_url)
        .send()
        .await
        .map_err(|err| AtlasError::msg(format!("Failed to download .vsix: {err}")))?;
    if !vsix_resp.status().is_success() {
        return Err(AtlasError::msg(format!(
            "Failed to download .vsix (HTTP {}).",
            vsix_resp.status()
        )));
    }
    let bytes = vsix_resp
        .bytes()
        .await
        .map_err(|err| AtlasError::msg(format!("Failed reading .vsix bytes: {err}")))?;
    if bytes.len() > MAX_VSIX_BYTES {
        return Err(AtlasError::msg("Downloaded .vsix exceeds 96 MiB limit."));
    }

    install_vsix_bytes(config_dir, &bytes)
}

// Spec: EXT-1
pub fn install_local_vsix(config_dir: &Path, vsix_path: &Path) -> AtlasResult<String> {
    let bytes = fs::read(vsix_path).map_err(|err| {
        AtlasError::msg(format!(
            "Cannot read .vsix file \"{}\": {err}",
            vsix_path.display()
        ))
    })?;
    if bytes.len() > MAX_VSIX_BYTES {
        return Err(AtlasError::msg(".vsix file exceeds 96 MiB limit."));
    }
    install_vsix_bytes(config_dir, &bytes)
}

pub fn install_vsix_bytes(config_dir: &Path, bytes: &[u8]) -> AtlasResult<String> {
    use std::sync::atomic::{AtomicU64, Ordering};
    static STAGING_SEQ: AtomicU64 = AtomicU64::new(0);

    let root = extensions_dir(config_dir);
    fs::create_dir_all(&root)?;
    let seq = STAGING_SEQ.fetch_add(1, Ordering::Relaxed);
    let staging = root.join(format!(".staging-{}-{seq}", std::process::id()));
    if staging.exists() {
        let _ = fs::remove_dir_all(&staging);
    }
    fs::create_dir_all(&staging)?;

    let extract_res = extract_vsix_bytes(bytes, &staging);
    if let Err(err) = extract_res {
        let _ = fs::remove_dir_all(&staging);
        return Err(err);
    }

    let pkg_raw = fs::read_to_string(staging.join("package.json")).map_err(|_| {
        let _ = fs::remove_dir_all(&staging);
        AtlasError::msg("Invalid .vsix archive: missing extension/package.json.")
    })?;
    let pkg: Value = serde_json::from_str(&pkg_raw).map_err(|err| {
        let _ = fs::remove_dir_all(&staging);
        AtlasError::msg(format!("Invalid package.json inside .vsix: {err}"))
    })?;

    let publisher = pkg
        .get("publisher")
        .and_then(Value::as_str)
        .unwrap_or("local");
    let name = pkg.get("name").and_then(Value::as_str).unwrap_or("");
    if name.is_empty() {
        let _ = fs::remove_dir_all(&staging);
        return Err(AtlasError::msg("Extension package.json is missing `name`."));
    }
    let version = pkg
        .get("version")
        .and_then(Value::as_str)
        .unwrap_or("0.0.0");
    let ext_id = format!("{publisher}.{name}");
    let _ = uninstall_extension(config_dir, &ext_id);

    let safe_folder = format!(
        "{}.{}-{}",
        sanitize_segment(publisher),
        sanitize_segment(name),
        sanitize_segment(version)
    );
    let final_dir = root.join(safe_folder);
    if final_dir.exists() {
        let _ = fs::remove_dir_all(&final_dir);
    }
    fs::rename(&staging, &final_dir)?;
    set_extension_enabled(config_dir, &ext_id, true)?;
    Ok(ext_id)
}

/// Imports extensions already installed in local VS Code / VSCodium / Cursor / Antigravity
/// user folders into Atlas's isolated `extensions/` directory without touching the originals.
// Spec: EXT-1
pub fn import_local_vscode_extensions(config_dir: &Path) -> AtlasResult<usize> {
    let Some(home) = user_home_dir() else {
        return Ok(0);
    };
    let candidates = [
        home.join(".vscode/extensions"),
        home.join(".vscode-oss/extensions"),
        home.join(".cursor/extensions"),
        home.join(".antigravity/extensions"),
    ];
    let dest_root = extensions_dir(config_dir);
    fs::create_dir_all(&dest_root)?;

    let mut imported: usize = 0;
    for src_root in candidates {
        if !src_root.is_dir() {
            continue;
        }
        let Ok(entries) = fs::read_dir(&src_root) else {
            continue;
        };
        for item in entries {
            let Ok(entry) = item else {
                continue;
            };
            let src_dir = entry.path();
            if !src_dir.is_dir() {
                continue;
            }
            let folder_name = entry.file_name().to_string_lossy().into_owned();
            if folder_name.starts_with('.') {
                continue;
            }
            if !src_dir.join("package.json").is_file() {
                continue;
            }
            let dest_dir = dest_root.join(&folder_name);
            if dest_dir.exists() {
                continue;
            }
            copy_dir_filtered(&src_dir, &dest_dir)?;
            imported = imported.saturating_add(1);
        }
    }
    Ok(imported)
}

fn copy_dir_filtered(src: &Path, dst: &Path) -> AtlasResult<()> {
    for entry in WalkDir::new(src).follow_links(false) {
        let Ok(entry) = entry else {
            continue;
        };
        let Ok(rel) = entry.path().strip_prefix(src) else {
            continue;
        };
        let target = dst.join(rel);
        if entry.file_type().is_dir() {
            fs::create_dir_all(&target)?;
        } else if entry.file_type().is_file() {
            if let Ok(meta) = entry.metadata() {
                if meta.len() > MAX_EXTRACTED_FILE_BYTES {
                    continue;
                }
            }
            if let Some(parent) = target.parent() {
                fs::create_dir_all(parent)?;
            }
            let _ = fs::copy(entry.path(), &target);
        }
    }
    Ok(())
}

/// Installs a ready-to-use VS Code extension (`atlas-labs.spec-companion`) that
/// includes both a Tokyo Night color theme, Rust/Elm snippets, configurable settings,
/// and a live `vscode` runtime entrypoint (`extension.js`) registering inline TODO/Spec
/// diagnostics, `@spec` completions, hover docs, status-bar counter, commands, and a webview.
// Spec: EXT-1, EXT-2, EXT-3, EXT-4, EXT-5
pub fn install_starter_extension(config_dir: &Path) -> AtlasResult<String> {
    let root = extensions_dir(config_dir);
    let ext_dir = root.join("atlas-labs.spec-companion-1.0.0");
    if ext_dir.exists() {
        let _ = fs::remove_dir_all(&ext_dir);
    }
    fs::create_dir_all(ext_dir.join("themes"))?;
    fs::create_dir_all(ext_dir.join("snippets"))?;

    let pkg_json = r##"{
  "name": "spec-companion",
  "displayName": "Tokyo Night & Spec Companion",
  "publisher": "atlas-labs",
  "version": "1.0.0",
  "description": "VS Code extension providing the Tokyo Night color theme, Rust & Elm snippets, live TODO/Spec diagnostics, hover tooltips, status bar summary, and Spec report webview.",
  "main": "./extension.js",
  "categories": ["Themes", "Linters", "Snippets"],
  "activationEvents": ["*"],
  "contributes": {
    "themes": [
      {
        "label": "Tokyo Night",
        "uiTheme": "vs-dark",
        "path": "./themes/tokyo-night.json"
      }
    ],
    "snippets": [
      {
        "language": "rust",
        "path": "./snippets/rust.json"
      },
      {
        "language": "elm",
        "path": "./snippets/elm.json"
      }
    ],
    "commands": [
      {
        "command": "specCompanion.showReport",
        "title": "Open Spec & TODO Webview Report",
        "category": "Spec Companion"
      },
      {
        "command": "specCompanion.insertSpecHeader",
        "title": "Insert Spec Citation Comment",
        "category": "Spec Companion"
      }
    ],
    "configuration": {
      "title": "Spec Companion",
      "properties": {
        "specCompanion.highlightTodos": {
          "type": "boolean",
          "default": true,
          "description": "Report inline warning diagnostics on TODO and FIXME comments."
        },
        "specCompanion.defaultPrefix": {
          "type": "string",
          "default": "APP-1",
          "description": "Default requirement ID inserted by Insert Spec Citation Comment."
        }
      }
    }
  }
}
"##;

    let theme_json = r##"{
  // Tokyo Night VS Code Color Theme (JSONC supported)
  "name": "Tokyo Night",
  "type": "dark",
  "colors": {
    "editor.background": "#1a1b26",
    "sideBar.background": "#16161e",
    "panel.background": "#13131a",
    "editorWidget.background": "#1f2335",
    "editor.foreground": "#c0caf5",
    "descriptionForeground": "#7aa2f7",
    "sideBar.border": "#292e42",
    "focusBorder": "#7aa2f7",
    "button.background": "#3d59a1",
    "button.foreground": "#ffffff",
    "editor.selectionBackground": "#33467c99"
  },
  "tokenColors": [
    { "scope": ["keyword", "storage"], "settings": { "foreground": "#bb9af7" } },
    { "scope": ["string"], "settings": { "foreground": "#9ece6a" } },
    { "scope": ["constant.numeric"], "settings": { "foreground": "#ff9e64" } },
    { "scope": ["comment"], "settings": { "foreground": "#565f89" } },
    { "scope": ["entity.name.type", "support.type"], "settings": { "foreground": "#2ac3de" } },
    { "scope": ["entity.name.function"], "settings": { "foreground": "#7aa2f7" } },
    { "scope": ["variable.other.property", "support.type.property-name"], "settings": { "foreground": "#7dcfff" } }
  ]
}
"##;

    let rust_snippets = r##"{
  "Tauri Async Command": {
    "prefix": "tauricmd",
    "body": [
      "#[tauri::command]",
      "async fn ${1:command_name}(${2:arg}: String) -> AtlasResult<${3:String}> {",
      "    $0",
      "}"
    ],
    "description": "Create an async Tauri command handler"
  },
  "Spec Citation": {
    "prefix": "spec",
    "body": ["// Spec: ${1:APP-1}"],
    "description": "Insert a standalone Spec: requirement citation"
  }
}
"##;

    let elm_snippets = r##"{
  "Elm View Function": {
    "prefix": "elmview",
    "body": [
      "${1:viewPart} : Model -> Html Msg",
      "${1:viewPart} model =",
      "    div [ class \"${2:card}\" ]",
      "        [ text \"${0:Hello}\" ]"
    ],
    "description": "Create a typed Elm Html view function"
  }
}
"##;

    let ext_js = r##""use strict";
const vscode = require("vscode");

function activate(context) {
  const diagCollection = vscode.languages.createDiagnosticCollection("spec-companion");
  const statusItem = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Left, 50);
  statusItem.command = "specCompanion.showReport";
  statusItem.tooltip = "Click to open Spec Companion Webview Report";
  statusItem.text = "◈ Spec Companion: ready";
  statusItem.show();

  function scanDoc(doc) {
    if (!doc) return;
    const cfg = vscode.workspace.getConfiguration("specCompanion");
    const checkTodos = cfg.get("highlightTodos", true);
    const diags = [];
    let specRefs = 0;
    for (let i = 0; i < doc.lineCount; i++) {
      const line = doc.lineAt(i).text;
      const specMatch = line.match(/Spec:\s*([A-Z]+-\d+(?:,\s*[A-Z]+-\d+)*)/);
      if (specMatch) {
        specRefs += specMatch[1].split(",").length;
      }
      if (checkTodos) {
        const todoIdx = line.search(/\b(TODO|FIXME)\b/);
        if (todoIdx >= 0) {
          diags.push(
            new vscode.Diagnostic(
              new vscode.Range(i, todoIdx, i, line.length),
              "Pending TODO/FIXME tracked by Spec Companion",
              vscode.DiagnosticSeverity.Warning,
            ),
          );
        }
      }
    }
    diagCollection.set(doc.uri, diags);
    statusItem.text = `◈ Specs cited: ${specRefs} · TODOs: ${diags.length}`;
  }

  context.subscriptions.push(
    diagCollection,
    statusItem,
    vscode.workspace.onDidOpenTextDocument(scanDoc),
    vscode.workspace.onDidChangeTextDocument((e) => scanDoc(e.document)),
    vscode.languages.registerHoverProvider("*", {
      provideHover(doc, pos) {
        const range = doc.getWordRangeAtPosition(pos, /[A-Z]{2,5}-\d+/);
        if (!range) return null;
        const word = doc.getText(range);
        const md = new vscode.MarkdownString(`**Spec Requirement \`${word}\`**\n\nVerified live by *Spec Companion* in the Atlas VS Code Extension Host.`);
        return new vscode.Hover(md, range);
      },
    }),
    vscode.languages.registerCompletionItemProvider("*", {
      provideCompletionItems() {
        const cfg = vscode.workspace.getConfiguration("specCompanion");
        const defId = cfg.get("defaultPrefix", "APP-1");
        const item = new vscode.CompletionItem("Spec: citation header", vscode.CompletionItemKind.Snippet);
        item.detail = "Spec Companion (VS Code Extension Host)";
        item.insertText = new vscode.SnippetString(`// Spec: \${1:${defId}}`);
        return [item];
      },
    }),
    vscode.commands.registerCommand("specCompanion.insertSpecHeader", async () => {
      const ed = vscode.window.activeTextEditor;
      if (!ed) {
        vscode.window.showWarningMessage("Open a text file in Files first to insert a Spec citation.");
        return;
      }
      const cfg = vscode.workspace.getConfiguration("specCompanion");
      const defId = cfg.get("defaultPrefix", "APP-1");
      await ed.edit((builder) => {
        builder.insert(new vscode.Position(0, 0), `// Spec: ${defId}\n`);
      });
      vscode.window.showInformationMessage(`Inserted // Spec: ${defId}`);
    }),
    vscode.commands.registerCommand("specCompanion.showReport", () => {
      const docs = vscode.workspace.textDocuments;
      const panel = vscode.window.createWebviewPanel(
        "specCompanionReport",
        "Spec Companion — Live Extension Webview",
        vscode.ViewColumn.One,
        {},
      );
      const rows = docs
        .map((d) => `<li><code>${d.relPath || d.fileName}</code> (${d.lineCount} lines, <b>${d.languageId}</b>)</li>`)
        .join("");
      panel.webview.html = `<div style="font-family:system-ui,sans-serif;padding:18px;line-height:1.5">
        <h2 style="margin-top:0">Spec Companion (Running in Atlas Extension Host)</h2>
        <p>Active workspace: <code>${vscode.workspace.rootPath || "(demo)"}</code></p>
        <p>Synchronized open documents (${docs.length}):</p>
        <ul>${rows || "<li>Open a file in the Files tab to inspect live diagnostics and hovers.</li>"}</ul>
      </div>`;
    }),
  );

  for (const d of vscode.workspace.textDocuments) scanDoc(d);
}

module.exports = { activate };
"##;

    fs::write(ext_dir.join("package.json"), pkg_json)?;
    fs::write(ext_dir.join("themes/tokyo-night.json"), theme_json)?;
    fs::write(ext_dir.join("snippets/rust.json"), rust_snippets)?;
    fs::write(ext_dir.join("snippets/elm.json"), elm_snippets)?;
    fs::write(ext_dir.join("extension.js"), ext_js)?;

    let ext_id = "atlas-labs.spec-companion".to_string();
    set_extension_enabled(config_dir, &ext_id, true)?;
    Ok(ext_id)
}

// ------------------------------------------------------ Pure-Rust VSIX/ZIP

fn read_u16_le(bytes: &[u8], offset: usize) -> Option<u16> {
    let slice = bytes.get(offset..offset.checked_add(2)?)?;
    let arr: [u8; 2] = slice.try_into().ok()?;
    Some(u16::from_le_bytes(arr))
}

fn read_u32_le(bytes: &[u8], offset: usize) -> Option<u32> {
    let slice = bytes.get(offset..offset.checked_add(4)?)?;
    let arr: [u8; 4] = slice.try_into().ok()?;
    Some(u32::from_le_bytes(arr))
}

/// Extracts a `.vsix` (ZIP) archive into `dest_dir`, stripping the outer
/// `extension/` prefix and enforcing strict zip-slip path safety.
pub fn extract_vsix_bytes(bytes: &[u8], dest_dir: &Path) -> AtlasResult<()> {
    if bytes.len() < 22 {
        return Err(AtlasError::msg(
            "Archive is too small to be a valid .vsix ZIP.",
        ));
    }
    let min_search = bytes.len().saturating_sub(65_557);
    let mut eocd_pos: Option<usize> = None;
    let mut cursor = bytes.len().saturating_sub(22);
    loop {
        if read_u32_le(bytes, cursor) == Some(0x0605_4b50) {
            eocd_pos = Some(cursor);
            break;
        }
        if cursor <= min_search || cursor == 0 {
            break;
        }
        cursor = cursor.saturating_sub(1);
    }

    let eocd = eocd_pos.ok_or_else(|| {
        AtlasError::msg("Invalid .vsix archive: ZIP End-of-Central-Directory signature not found.")
    })?;

    let entry_count = usize::from(
        read_u16_le(bytes, eocd.saturating_add(10))
            .ok_or_else(|| AtlasError::msg("Truncated ZIP EOCD header."))?,
    );
    let cd_offset_u32 = read_u32_le(bytes, eocd.saturating_add(16))
        .ok_or_else(|| AtlasError::msg("Truncated ZIP central directory offset."))?;
    let mut cd_pos = usize::try_from(cd_offset_u32)
        .map_err(|_| AtlasError::msg("ZIP central directory offset overflow."))?;

    for _ in 0..entry_count {
        if read_u32_le(bytes, cd_pos) != Some(0x0201_4b50) {
            return Err(AtlasError::msg("Corrupt ZIP central directory entry."));
        }
        let method = read_u16_le(bytes, cd_pos.saturating_add(10)).unwrap_or(0);
        let comp_size = usize::try_from(read_u32_le(bytes, cd_pos.saturating_add(20)).unwrap_or(0))
            .unwrap_or(0);
        let uncomp_size = u64::from(read_u32_le(bytes, cd_pos.saturating_add(24)).unwrap_or(0));
        let name_len = usize::from(read_u16_le(bytes, cd_pos.saturating_add(28)).unwrap_or(0));
        let extra_len = usize::from(read_u16_le(bytes, cd_pos.saturating_add(30)).unwrap_or(0));
        let comment_len = usize::from(read_u16_le(bytes, cd_pos.saturating_add(32)).unwrap_or(0));
        let local_offset =
            usize::try_from(read_u32_le(bytes, cd_pos.saturating_add(42)).unwrap_or(0))
                .unwrap_or(0);

        let name_start = cd_pos.saturating_add(46);
        let name_end = name_start.saturating_add(name_len);
        let raw_name = bytes
            .get(name_start..name_end)
            .map(|b| String::from_utf8_lossy(b).replace('\\', "/"))
            .unwrap_or_default();

        cd_pos = name_end
            .saturating_add(extra_len)
            .saturating_add(comment_len);

        // Only extract files inside `extension/` (or root if already unpacked).
        let stripped = raw_name
            .strip_prefix("extension/")
            .unwrap_or(raw_name.as_str());
        if stripped.is_empty()
            || raw_name == "[Content_Types].xml"
            || raw_name == "extension.vsixmanifest"
        {
            continue;
        }

        let Some(clean_rel) = sanitize_zip_rel_path(stripped) else {
            continue;
        };
        let target_path = dest_dir.join(&clean_rel);

        if raw_name.ends_with('/') {
            fs::create_dir_all(&target_path)?;
            continue;
        }
        if uncomp_size > MAX_EXTRACTED_FILE_BYTES {
            continue;
        }

        if read_u32_le(bytes, local_offset) != Some(0x0403_4b50) {
            return Err(AtlasError::msg("Corrupt ZIP local file header."));
        }
        let local_name_len =
            usize::from(read_u16_le(bytes, local_offset.saturating_add(26)).unwrap_or(0));
        let local_extra_len =
            usize::from(read_u16_le(bytes, local_offset.saturating_add(28)).unwrap_or(0));
        let data_start = local_offset
            .saturating_add(30)
            .saturating_add(local_name_len)
            .saturating_add(local_extra_len);
        let data_end = data_start.saturating_add(comp_size);
        let Some(comp_slice) = bytes.get(data_start..data_end) else {
            return Err(AtlasError::msg("Truncated ZIP compressed data stream."));
        };

        let decoded: Vec<u8> = match method {
            0 => comp_slice.to_vec(),
            8 => {
                let mut decoder = DeflateDecoder::new(comp_slice);
                let mut buf = Vec::new();
                decoder
                    .by_ref()
                    .take(MAX_EXTRACTED_FILE_BYTES)
                    .read_to_end(&mut buf)
                    .map_err(|err| AtlasError::msg(format!("ZIP deflate error: {err}")))?;
                buf
            }
            other => {
                return Err(AtlasError::msg(format!(
                    "Unsupported ZIP compression method {other} in .vsix."
                )));
            }
        };

        if let Some(parent) = target_path.parent() {
            fs::create_dir_all(parent)?;
        }
        fs::write(&target_path, decoded)?;
    }

    Ok(())
}

fn sanitize_zip_rel_path(rel: &str) -> Option<PathBuf> {
    let mut clean = PathBuf::new();
    for comp in Path::new(rel).components() {
        match comp {
            Component::Normal(part) => clean.push(part),
            Component::CurDir => {}
            Component::ParentDir | Component::RootDir | Component::Prefix(_) => return None,
        }
    }
    if clean.as_os_str().is_empty() {
        None
    } else {
        Some(clean)
    }
}

fn sanitize_segment(s: &str) -> String {
    s.chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '-' || c == '_' || c == '.' {
                c
            } else {
                '-'
            }
        })
        .collect()
}

// -------------------------------------------------- Contributions & JSONC

/// Strips `//` line comments, `/* ... */` block comments, and trailing commas
/// so standard VS Code JSONC files (`themes/*.json`, `snippets/*.json`) parse cleanly.
pub fn parse_jsonc(raw: &str) -> Result<Value, serde_json::Error> {
    let stripped = strip_jsonc_comments_and_trailing_commas(raw);
    serde_json::from_str(&stripped)
}

fn strip_jsonc_comments_and_trailing_commas(input: &str) -> String {
    let chars: Vec<char> = input.chars().collect();
    let mut no_comments = String::with_capacity(input.len());
    let mut idx: usize = 0;
    let mut in_string = false;
    let mut escaped = false;

    while let Some(&ch) = chars.get(idx) {
        if in_string {
            no_comments.push(ch);
            if escaped {
                escaped = false;
            } else if ch == '\\' {
                escaped = true;
            } else if ch == '"' {
                in_string = false;
            }
            idx = idx.saturating_add(1);
            continue;
        }

        if ch == '"' {
            in_string = true;
            no_comments.push(ch);
            idx = idx.saturating_add(1);
            continue;
        }

        if ch == '/' && chars.get(idx.saturating_add(1)) == Some(&'/') {
            idx = idx.saturating_add(2);
            while let Some(&c2) = chars.get(idx) {
                idx = idx.saturating_add(1);
                if c2 == '\n' {
                    no_comments.push('\n');
                    break;
                }
            }
            continue;
        }

        if ch == '/' && chars.get(idx.saturating_add(1)) == Some(&'*') {
            idx = idx.saturating_add(2);
            while let Some(&c2) = chars.get(idx) {
                if c2 == '*' && chars.get(idx.saturating_add(1)) == Some(&'/') {
                    idx = idx.saturating_add(2);
                    break;
                }
                if c2 == '\n' {
                    no_comments.push('\n');
                }
                idx = idx.saturating_add(1);
            }
            continue;
        }

        no_comments.push(ch);
        idx = idx.saturating_add(1);
    }

    // Remove trailing commas before `]` or `}` outside strings.
    let c2: Vec<char> = no_comments.chars().collect();
    let mut clean = String::with_capacity(no_comments.len());
    let mut i: usize = 0;
    in_string = false;
    escaped = false;
    while let Some(&ch) = c2.get(i) {
        if in_string {
            clean.push(ch);
            if escaped {
                escaped = false;
            } else if ch == '\\' {
                escaped = true;
            } else if ch == '"' {
                in_string = false;
            }
            i = i.saturating_add(1);
            continue;
        }
        if ch == '"' {
            in_string = true;
            clean.push(ch);
            i = i.saturating_add(1);
            continue;
        }
        if ch == ',' {
            let mut look = i.saturating_add(1);
            while let Some(&ws) = c2.get(look) {
                if ws.is_whitespace() {
                    look = look.saturating_add(1);
                } else {
                    break;
                }
            }
            if matches!(c2.get(look), Some(&'}') | Some(&']')) {
                i = i.saturating_add(1);
                continue;
            }
        }
        clean.push(ch);
        i = i.saturating_add(1);
    }
    clean
}

fn load_nls_map(ext_dir: &Path) -> HashMap<String, String> {
    let Ok(raw) = fs::read_to_string(ext_dir.join("package.nls.json")) else {
        return HashMap::new();
    };
    let Ok(val) = parse_jsonc(&raw) else {
        return HashMap::new();
    };
    let mut map = HashMap::new();
    if let Some(obj) = val.as_object() {
        for (k, v) in obj {
            if let Some(s) = v.as_str() {
                map.insert(k.clone(), s.to_string());
            } else if let Some(msg) = v.get("message").and_then(Value::as_str) {
                map.insert(k.clone(), msg.to_string());
            }
        }
    }
    map
}

fn resolve_nls(text: &str, nls: &HashMap<String, String>) -> String {
    if let Some(inner) = text.strip_prefix('%').and_then(|s| s.strip_suffix('%')) {
        if let Some(found) = nls.get(inner) {
            return found.clone();
        }
    }
    text.to_string()
}

// Spec: EXT-1, EXT-2
pub fn build_extensions_snapshot(
    config_dir: &Path,
    active_host_ids: &HashSet<String>,
    host_errors: &HashMap<String, String>,
    runtime_commands: &[String],
    host_runtime: Option<String>,
) -> (ExtensionsSnapshot, Vec<HostExtensionDescriptor>) {
    let state = load_extensions_state(config_dir);
    let mut user_settings = load_extension_settings(config_dir);
    let disabled_low: HashSet<String> = state
        .disabled_ids
        .iter()
        .map(|s| s.to_ascii_lowercase())
        .collect();

    let root = extensions_dir(config_dir);
    let mut installed = Vec::new();
    let mut all_themes = Vec::new();
    let mut all_snippets = Vec::new();
    let mut all_commands = Vec::new();
    let mut all_languages = Vec::new();
    let mut descriptors = Vec::new();

    if let Ok(entries) = fs::read_dir(&root) {
        let mut dirs: Vec<PathBuf> = entries
            .filter_map(Result::ok)
            .map(|e| e.path())
            .filter(|p| p.is_dir())
            .collect();
        dirs.sort();

        for ext_dir in dirs {
            if ext_dir
                .file_name()
                .map(|n| n.to_string_lossy().starts_with('.'))
                .unwrap_or(false)
            {
                continue;
            }
            let pkg_path = ext_dir.join("package.json");
            let Ok(pkg_raw) = fs::read_to_string(&pkg_path) else {
                continue;
            };
            let Ok(pkg) = parse_jsonc(&pkg_raw) else {
                continue;
            };
            let nls = load_nls_map(&ext_dir);

            let publisher = pkg
                .get("publisher")
                .and_then(Value::as_str)
                .unwrap_or("local")
                .to_string();
            let name = pkg
                .get("name")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string();
            if name.is_empty() {
                continue;
            }
            let id = format!("{publisher}.{name}");
            let enabled = !disabled_low.contains(&id.to_ascii_lowercase());
            let display_raw = pkg
                .get("displayName")
                .and_then(Value::as_str)
                .filter(|s| !s.is_empty())
                .unwrap_or(&name);
            let display_name = resolve_nls(display_raw, &nls);
            let version = pkg
                .get("version")
                .and_then(Value::as_str)
                .unwrap_or("0.0.0")
                .to_string();
            let desc_raw = pkg.get("description").and_then(Value::as_str).unwrap_or("");
            let description = resolve_nls(desc_raw, &nls);

            let entrypoint = pkg
                .get("main")
                .and_then(Value::as_str)
                .or_else(|| pkg.get("browser").and_then(Value::as_str))
                .map(str::to_string);
            let has_runtime = entrypoint.is_some();

            let icon_data_url = pkg
                .get("icon")
                .and_then(Value::as_str)
                .and_then(|rel_icon| read_icon_data_url(&ext_dir, rel_icon));

            let categories: Vec<String> = pkg
                .get("categories")
                .and_then(Value::as_array)
                .map(|arr| {
                    arr.iter()
                        .filter_map(Value::as_str)
                        .map(str::to_string)
                        .collect()
                })
                .unwrap_or_default();

            let contributes = pkg.get("contributes");
            let ext_themes = parse_contributed_themes(&ext_dir, &id, contributes, &nls);
            let ext_snippets = parse_contributed_snippets(&ext_dir, &id, contributes);
            let ext_commands = parse_contributed_commands(&id, contributes, &nls);
            let ext_languages = parse_contributed_languages(&id, contributes);
            let ext_settings =
                parse_contributed_settings(&id, contributes, &nls, &mut user_settings);

            if enabled {
                all_themes.extend(ext_themes.clone());
                all_snippets.extend(ext_snippets.clone());
                all_commands.extend(ext_commands.clone());
                all_languages.extend(ext_languages.clone());
            }

            descriptors.push(HostExtensionDescriptor {
                id: id.clone(),
                version: version.clone(),
                enabled,
                install_path: ext_dir.to_string_lossy().into_owned(),
                entrypoint: entrypoint.clone(),
                package_json: pkg,
            });

            installed.push(InstalledExtension {
                id: id.clone(),
                publisher,
                name,
                display_name,
                version,
                description,
                enabled,
                has_runtime,
                active_in_host: enabled && active_host_ids.contains(&id),
                activation_error: host_errors.get(&id).cloned(),
                entrypoint,
                install_path: ext_dir.to_string_lossy().into_owned(),
                icon_data_url,
                categories,
                themes: ext_themes,
                commands: ext_commands,
                languages: ext_languages,
                settings: ext_settings,
                snippets_count: ext_snippets.len(),
            });
        }
    }

    // Merge runtime-registered commands that were not declared in `package.json`.
    let known_cmds: HashSet<String> = all_commands.iter().map(|c| c.command.clone()).collect();
    for cmd_id in runtime_commands {
        if !known_cmds.contains(cmd_id) {
            all_commands.push(ContributedCommand {
                command: cmd_id.clone(),
                title: cmd_id.clone(),
                category: Some("Runtime".to_string()),
                extension_id: "extension-host".to_string(),
            });
        }
    }

    installed.sort_by(|a, b| {
        a.display_name
            .to_ascii_lowercase()
            .cmp(&b.display_name.to_ascii_lowercase())
    });

    (
        ExtensionsSnapshot {
            extensions: installed,
            themes: all_themes,
            snippets: all_snippets,
            commands: all_commands,
            languages: all_languages,
            settings: user_settings,
            host_runtime,
        },
        descriptors,
    )
}

fn read_icon_data_url(ext_dir: &Path, rel_icon: &str) -> Option<String> {
    let clean = sanitize_zip_rel_path(rel_icon.trim_start_matches("./"))?;
    let full = ext_dir.join(clean);
    let mime = detect_image_mime(&full.to_string_lossy())?;
    let meta = fs::metadata(&full).ok()?;
    if meta.len() > 2 * 1024 * 1024 {
        return None;
    }
    let bytes = fs::read(&full).ok()?;
    let b64 = base64::engine::general_purpose::STANDARD.encode(bytes);
    Some(format!("data:{mime};base64,{b64}"))
}

fn parse_contributed_themes(
    ext_dir: &Path,
    ext_id: &str,
    contributes: Option<&Value>,
    nls: &HashMap<String, String>,
) -> Vec<ContributedTheme> {
    let Some(arr) = contributes
        .and_then(|c| c.get("themes"))
        .and_then(Value::as_array)
    else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for item in arr {
        let label_raw = item
            .get("label")
            .or_else(|| item.get("id"))
            .and_then(Value::as_str)
            .unwrap_or("Theme");
        let label = resolve_nls(label_raw, nls);
        let ui_theme = item
            .get("uiTheme")
            .and_then(Value::as_str)
            .unwrap_or("vs-dark");
        let is_dark = ui_theme != "vs" && ui_theme != "hc-light";
        let Some(rel_path) = item.get("path").and_then(Value::as_str) else {
            continue;
        };
        let Some(clean) = sanitize_zip_rel_path(rel_path.trim_start_matches("./")) else {
            continue;
        };
        let theme_file = ext_dir.join(clean);
        let Ok(raw) = fs::read_to_string(&theme_file) else {
            continue;
        };
        let Ok(theme_json) = parse_jsonc(&raw) else {
            continue;
        };
        let tokens = map_vscode_theme_tokens(&theme_json);
        let theme_id = format!("ext:{ext_id}:{label}");
        out.push(ContributedTheme {
            id: theme_id,
            label,
            extension_id: ext_id.to_string(),
            is_dark,
            tokens,
        });
    }
    out
}

fn map_vscode_theme_tokens(theme_json: &Value) -> BTreeMap<String, String> {
    let mut tokens = BTreeMap::new();
    if let Some(colors) = theme_json.get("colors").and_then(Value::as_object) {
        let pick = |keys: &[&str]| -> Option<String> {
            for k in keys {
                if let Some(val) = colors.get(*k).and_then(Value::as_str) {
                    if val.starts_with('#') {
                        return Some(val.to_string());
                    }
                }
            }
            None
        };
        if let Some(v) = pick(&["editor.background"]) {
            tokens.insert("bg".to_string(), v);
        }
        if let Some(v) = pick(&["sideBar.background", "activityBar.background"]) {
            tokens.insert("bg-subtle".to_string(), v);
        }
        if let Some(v) = pick(&[
            "panel.background",
            "terminal.background",
            "editorGroupHeader.tabsBackground",
        ]) {
            tokens.insert("bg-inset".to_string(), v);
        }
        if let Some(v) = pick(&[
            "editorWidget.background",
            "quickInput.background",
            "sideBar.background",
        ]) {
            tokens.insert("bg-overlay".to_string(), v);
        }
        if let Some(v) = pick(&["editor.foreground", "foreground"]) {
            tokens.insert("fg".to_string(), v);
        }
        if let Some(v) = pick(&["descriptionForeground", "sideBar.foreground"]) {
            tokens.insert("fg-muted".to_string(), v);
        }
        if let Some(v) = pick(&["sideBar.border", "panel.border", "editorGroup.border"]) {
            tokens.insert("border".to_string(), v.clone());
            tokens.insert("border-muted".to_string(), v);
        }
        if let Some(v) = pick(&["focusBorder", "textLink.foreground", "button.background"]) {
            tokens.insert("accent".to_string(), v.clone());
            tokens.insert("accent-emphasis".to_string(), v);
        }
        if let Some(v) = pick(&["button.background"]) {
            tokens.insert("btn-primary-bg".to_string(), v);
        }
        if let Some(v) = pick(&["button.foreground"]) {
            tokens.insert("btn-primary-fg".to_string(), v);
        }
        if let Some(v) = pick(&["editor.selectionBackground"]) {
            tokens.insert("selection-bg".to_string(), v);
        }
    }

    if let Some(token_colors) = theme_json.get("tokenColors").and_then(Value::as_array) {
        for rule in token_colors {
            let Some(fg) = rule
                .get("settings")
                .and_then(|s| s.get("foreground"))
                .and_then(Value::as_str)
                .filter(|s| s.starts_with('#'))
            else {
                continue;
            };
            let scopes: Vec<String> = match rule.get("scope") {
                Some(Value::String(s)) => s.split(',').map(|p| p.trim().to_string()).collect(),
                Some(Value::Array(arr)) => arr
                    .iter()
                    .filter_map(Value::as_str)
                    .map(str::to_string)
                    .collect(),
                _ => Vec::new(),
            };
            for sc in &scopes {
                if !tokens.contains_key("syntax-keyword")
                    && (sc == "keyword" || sc.starts_with("keyword.") || sc == "storage")
                {
                    tokens.insert("syntax-keyword".to_string(), fg.to_string());
                }
                if !tokens.contains_key("syntax-string")
                    && (sc == "string" || sc.starts_with("string."))
                {
                    tokens.insert("syntax-string".to_string(), fg.to_string());
                }
                if !tokens.contains_key("syntax-number")
                    && (sc == "constant.numeric" || sc == "constant")
                {
                    tokens.insert("syntax-number".to_string(), fg.to_string());
                }
                if !tokens.contains_key("syntax-comment")
                    && (sc == "comment" || sc.starts_with("comment."))
                {
                    tokens.insert("syntax-comment".to_string(), fg.to_string());
                }
                if !tokens.contains_key("syntax-type")
                    && (sc.starts_with("entity.name.type")
                        || sc.starts_with("support.type")
                        || sc.starts_with("entity.name.class"))
                {
                    tokens.insert("syntax-type".to_string(), fg.to_string());
                }
                if !tokens.contains_key("syntax-function")
                    && (sc.starts_with("entity.name.function")
                        || sc.starts_with("support.function"))
                {
                    tokens.insert("syntax-function".to_string(), fg.to_string());
                }
                if !tokens.contains_key("syntax-property")
                    && (sc.contains("property") || sc.starts_with("variable.other.member"))
                {
                    tokens.insert("syntax-property".to_string(), fg.to_string());
                }
            }
        }
    }
    tokens
}

fn parse_contributed_snippets(
    ext_dir: &Path,
    ext_id: &str,
    contributes: Option<&Value>,
) -> Vec<ContributedSnippet> {
    let Some(arr) = contributes
        .and_then(|c| c.get("snippets"))
        .and_then(Value::as_array)
    else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for item in arr {
        let language = item
            .get("language")
            .and_then(Value::as_str)
            .unwrap_or("plain")
            .to_string();
        let Some(rel_path) = item.get("path").and_then(Value::as_str) else {
            continue;
        };
        let Some(clean) = sanitize_zip_rel_path(rel_path.trim_start_matches("./")) else {
            continue;
        };
        let Ok(raw) = fs::read_to_string(ext_dir.join(clean)) else {
            continue;
        };
        let Ok(json) = parse_jsonc(&raw) else {
            continue;
        };
        let Some(obj) = json.as_object() else {
            continue;
        };
        for (snip_name, def) in obj {
            let prefixes: Vec<String> = match def.get("prefix") {
                Some(Value::String(s)) => vec![s.clone()],
                Some(Value::Array(a)) => a
                    .iter()
                    .filter_map(Value::as_str)
                    .map(str::to_string)
                    .collect(),
                _ => Vec::new(),
            };
            let body = match def.get("body") {
                Some(Value::String(s)) => s.clone(),
                Some(Value::Array(lines)) => lines
                    .iter()
                    .filter_map(Value::as_str)
                    .collect::<Vec<_>>()
                    .join("\n"),
                _ => String::new(),
            };
            if body.is_empty() {
                continue;
            }
            let description = def
                .get("description")
                .and_then(Value::as_str)
                .unwrap_or(snip_name)
                .to_string();
            for prefix in prefixes {
                if !prefix.is_empty() {
                    out.push(ContributedSnippet {
                        language: language.clone(),
                        prefix,
                        label: snip_name.clone(),
                        body: body.clone(),
                        description: description.clone(),
                        extension_id: ext_id.to_string(),
                    });
                }
            }
        }
    }
    out
}

fn parse_contributed_commands(
    ext_id: &str,
    contributes: Option<&Value>,
    nls: &HashMap<String, String>,
) -> Vec<ContributedCommand> {
    let Some(arr) = contributes
        .and_then(|c| c.get("commands"))
        .and_then(Value::as_array)
    else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for item in arr {
        let Some(cmd) = item.get("command").and_then(Value::as_str) else {
            continue;
        };
        let title_raw = item.get("title").and_then(Value::as_str).unwrap_or(cmd);
        let title = resolve_nls(title_raw, nls);
        let category = item
            .get("category")
            .and_then(Value::as_str)
            .map(|c| resolve_nls(c, nls));
        out.push(ContributedCommand {
            command: cmd.to_string(),
            title,
            category,
            extension_id: ext_id.to_string(),
        });
    }
    out
}

fn parse_contributed_languages(
    ext_id: &str,
    contributes: Option<&Value>,
) -> Vec<ContributedLanguage> {
    let Some(arr) = contributes
        .and_then(|c| c.get("languages"))
        .and_then(Value::as_array)
    else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for item in arr {
        let Some(id) = item.get("id").and_then(Value::as_str) else {
            continue;
        };
        let aliases = item
            .get("aliases")
            .and_then(Value::as_array)
            .map(|a| {
                a.iter()
                    .filter_map(Value::as_str)
                    .map(str::to_string)
                    .collect()
            })
            .unwrap_or_default();
        let extensions = item
            .get("extensions")
            .and_then(Value::as_array)
            .map(|a| {
                a.iter()
                    .filter_map(Value::as_str)
                    .map(str::to_string)
                    .collect()
            })
            .unwrap_or_default();
        out.push(ContributedLanguage {
            id: id.to_string(),
            aliases,
            extensions,
            extension_id: ext_id.to_string(),
        });
    }
    out
}

fn parse_contributed_settings(
    ext_id: &str,
    contributes: Option<&Value>,
    nls: &HashMap<String, String>,
    user_settings: &mut BTreeMap<String, Value>,
) -> Vec<ContributedSetting> {
    let Some(cfg_val) = contributes.and_then(|c| c.get("configuration")) else {
        return Vec::new();
    };
    let groups: Vec<&Value> = match cfg_val {
        Value::Array(arr) => arr.iter().collect(),
        obj @ Value::Object(_) => vec![obj],
        _ => Vec::new(),
    };
    let mut out = Vec::new();
    for grp in groups {
        let Some(props) = grp.get("properties").and_then(Value::as_object) else {
            continue;
        };
        for (key, schema) in props {
            let value_type = match schema.get("type") {
                Some(Value::String(t)) => t.clone(),
                Some(Value::Array(arr)) => arr
                    .first()
                    .and_then(Value::as_str)
                    .unwrap_or("string")
                    .to_string(),
                _ => "string".to_string(),
            };
            let default_value = schema.get("default").cloned().unwrap_or(Value::Null);
            let current_value = user_settings
                .entry(key.clone())
                .or_insert_with(|| default_value.clone())
                .clone();
            let desc_raw = schema
                .get("description")
                .or_else(|| schema.get("markdownDescription"))
                .and_then(Value::as_str)
                .unwrap_or("");
            let description = resolve_nls(desc_raw, nls);
            let enum_values = schema
                .get("enum")
                .and_then(Value::as_array)
                .map(|a| {
                    a.iter()
                        .filter_map(Value::as_str)
                        .map(str::to_string)
                        .collect()
                })
                .unwrap_or_default();
            out.push(ContributedSetting {
                key: key.clone(),
                title: key.clone(),
                description,
                value_type,
                default_value,
                current_value,
                enum_values,
                extension_id: ext_id.to_string(),
            });
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use flate2::write::DeflateEncoder;
    use flate2::Compression;
    use std::io::Write;

    fn build_minimal_vsix(files: &[(&str, &[u8])]) -> Vec<u8> {
        let mut archive = Vec::new();
        let mut central = Vec::new();

        for &(name, content) in files {
            let local_offset = u32::try_from(archive.len()).unwrap();
            let mut enc = DeflateEncoder::new(Vec::new(), Compression::default());
            enc.write_all(content).unwrap();
            let compressed = enc.finish().unwrap();
            let comp_len = u32::try_from(compressed.len()).unwrap();
            let uncomp_len = u32::try_from(content.len()).unwrap();
            let name_bytes = name.as_bytes();
            let name_len = u16::try_from(name_bytes.len()).unwrap();

            // Local file header
            archive.extend_from_slice(&0x0403_4b50_u32.to_le_bytes());
            archive.extend_from_slice(&20_u16.to_le_bytes());
            archive.extend_from_slice(&0_u16.to_le_bytes());
            archive.extend_from_slice(&8_u16.to_le_bytes()); // Deflate
            archive.extend_from_slice(&0_u16.to_le_bytes());
            archive.extend_from_slice(&0_u16.to_le_bytes());
            archive.extend_from_slice(&0_u32.to_le_bytes());
            archive.extend_from_slice(&comp_len.to_le_bytes());
            archive.extend_from_slice(&uncomp_len.to_le_bytes());
            archive.extend_from_slice(&name_len.to_le_bytes());
            archive.extend_from_slice(&0_u16.to_le_bytes());
            archive.extend_from_slice(name_bytes);
            archive.extend_from_slice(&compressed);

            // Central directory entry
            central.extend_from_slice(&0x0201_4b50_u32.to_le_bytes());
            central.extend_from_slice(&20_u16.to_le_bytes());
            central.extend_from_slice(&20_u16.to_le_bytes());
            central.extend_from_slice(&0_u16.to_le_bytes());
            central.extend_from_slice(&8_u16.to_le_bytes());
            central.extend_from_slice(&0_u16.to_le_bytes());
            central.extend_from_slice(&0_u16.to_le_bytes());
            central.extend_from_slice(&0_u32.to_le_bytes());
            central.extend_from_slice(&comp_len.to_le_bytes());
            central.extend_from_slice(&uncomp_len.to_le_bytes());
            central.extend_from_slice(&name_len.to_le_bytes());
            central.extend_from_slice(&0_u16.to_le_bytes());
            central.extend_from_slice(&0_u16.to_le_bytes());
            central.extend_from_slice(&0_u16.to_le_bytes());
            central.extend_from_slice(&0_u16.to_le_bytes());
            central.extend_from_slice(&0_u32.to_le_bytes());
            central.extend_from_slice(&local_offset.to_le_bytes());
            central.extend_from_slice(name_bytes);
        }

        let cd_offset = u32::try_from(archive.len()).unwrap();
        let cd_size = u32::try_from(central.len()).unwrap();
        let count = u16::try_from(files.len()).unwrap();
        archive.extend_from_slice(&central);

        // EOCD
        archive.extend_from_slice(&0x0605_4b50_u32.to_le_bytes());
        archive.extend_from_slice(&0_u16.to_le_bytes());
        archive.extend_from_slice(&0_u16.to_le_bytes());
        archive.extend_from_slice(&count.to_le_bytes());
        archive.extend_from_slice(&count.to_le_bytes());
        archive.extend_from_slice(&cd_size.to_le_bytes());
        archive.extend_from_slice(&cd_offset.to_le_bytes());
        archive.extend_from_slice(&0_u16.to_le_bytes());
        archive
    }

    // Spec: EXT-1, EXT-2
    #[test]
    fn extracts_vsix_and_parses_jsonc_themes_snippets_commands_and_settings() {
        let tmp = tempfile::tempdir().unwrap();
        let cfg = tmp.path();

        let vsix = build_minimal_vsix(&[
            (
                "extension/package.json",
                br#"{
                  "publisher": "demo",
                  "name": "sample",
                  "displayName": "Demo Sample",
                  "version": "0.2.0",
                  "contributes": {
                    "themes": [{ "label": "Demo Dark", "uiTheme": "vs-dark", "path": "./themes/dark.json" }],
                    "snippets": [{ "language": "rust", "path": "./snippets/rust.json" }]
                  }
                }"#,
            ),
            (
                "extension/themes/dark.json",
                br##"{
                  // JSONC comment & trailing comma
                  "colors": { "editor.background": "#111218", "editor.foreground": "#eaeef6", },
                  "tokenColors": [{ "scope": "keyword", "settings": { "foreground": "#ff79c6" } }],
                }"##,
            ),
            (
                "extension/snippets/rust.json",
                br#"{ "Main": { "prefix": "fnm", "body": ["fn main() {}"], } }"#,
            ),
        ]);

        let installed_id = install_vsix_bytes(cfg, &vsix).unwrap();
        assert_eq!(installed_id, "demo.sample");

        let starter_id = install_starter_extension(cfg).unwrap();
        assert_eq!(starter_id, "atlas-labs.spec-companion");

        let (snap, descriptors) = build_extensions_snapshot(
            cfg,
            &HashSet::new(),
            &HashMap::new(),
            &[],
            Some("bun".to_string()),
        );
        assert_eq!(snap.extensions.len(), 2);
        assert_eq!(snap.themes.len(), 2);
        assert!(snap.snippets.iter().any(|s| s.prefix == "fnm"));
        assert!(snap.snippets.iter().any(|s| s.prefix == "tauricmd"));
        assert!(descriptors
            .iter()
            .any(|d| d.id == "atlas-labs.spec-companion"));
    }
}
