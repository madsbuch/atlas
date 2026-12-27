// Supervised Bun/Node VS Code Extension Host subprocess bridge.
// Spawns `ext_host_runtime.js` over newline-delimited JSON-RPC stdio and
// forwards live diagnostics, status-bar items, output channel logs, messages,
// workspace edits, and webview panels to the frontend via Tauri events.
// Spec: EXT-3, EXT-4, EXT-5

use std::collections::{HashMap, HashSet};
use std::fs;
use std::io::{BufRead, BufReader, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use tauri::{AppHandle, Emitter};
use tokio::sync::oneshot;

use crate::error::{AtlasError, AtlasResult};
use crate::extensions::HostExtensionDescriptor;
use crate::workspace::user_home_dir;

pub const EXT_EVENT_NAME: &str = "atlas://ext-event";
const RUNTIME_JS_SOURCE: &str = include_str!("ext_host_runtime.js");

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ExtensionHostEvent {
    pub event: String,
    pub data: Value,
}

type PendingMap = Arc<Mutex<HashMap<u64, oneshot::Sender<Result<Value, String>>>>>;

struct RunningHost {
    stdin: Mutex<ChildStdin>,
    child: Mutex<Child>,
    pending: PendingMap,
}

#[derive(Default, Clone)]
struct HostStatusCache {
    activated: HashSet<String>,
    errors: HashMap<String, String>,
    registered_commands: Vec<String>,
    runtime_name: Option<String>,
}

pub struct ExtHostManager {
    host: Mutex<Option<Arc<RunningHost>>>,
    status: Arc<Mutex<HostStatusCache>>,
    next_id: AtomicU64,
}

impl Default for ExtHostManager {
    fn default() -> Self {
        Self {
            host: Mutex::new(None),
            status: Arc::new(Mutex::new(HostStatusCache::default())),
            next_id: AtomicU64::new(1),
        }
    }
}

pub fn discover_js_runtime() -> Option<(String, PathBuf)> {
    let mut candidates: Vec<(&str, PathBuf)> = Vec::new();
    if let Some(path_var) = std::env::var_os("PATH") {
        for dir in std::env::split_paths(&path_var) {
            candidates.push(("bun", dir.join("bun")));
            candidates.push(("node", dir.join("node")));
        }
    }
    if let Some(home) = user_home_dir() {
        candidates.push(("bun", home.join(".bun/bin/bun")));
        candidates.push(("node", home.join(".nvm/current/bin/node")));
    }
    candidates.push(("bun", PathBuf::from("/usr/bin/bun")));
    candidates.push(("node", PathBuf::from("/usr/bin/node")));
    candidates.push(("node", PathBuf::from("/usr/local/bin/node")));

    for (label, bin) in candidates {
        if bin.is_file() {
            return Some((label.to_string(), bin));
        }
    }
    None
}

impl ExtHostManager {
    pub fn snapshot_status(
        &self,
    ) -> (
        HashSet<String>,
        HashMap<String, String>,
        Vec<String>,
        Option<String>,
    ) {
        let Ok(st) = self.status.lock() else {
            return (
                HashSet::new(),
                HashMap::new(),
                Vec::new(),
                discover_js_runtime().map(|(n, _)| n),
            );
        };
        let rt = st
            .runtime_name
            .clone()
            .or_else(|| discover_js_runtime().map(|(n, _)| n));
        (
            st.activated.clone(),
            st.errors.clone(),
            st.registered_commands.clone(),
            rt,
        )
    }

    fn ensure_started(
        &self,
        config_dir: &Path,
        app: Option<AppHandle>,
    ) -> AtlasResult<Arc<RunningHost>> {
        let mut guard = self
            .host
            .lock()
            .map_err(|_| AtlasError::msg("Extension Host lock poisoned."))?;

        if let Some(existing) = guard.as_ref() {
            let alive = existing
                .child
                .lock()
                .ok()
                .and_then(|mut c| c.try_wait().ok())
                .is_some_and(|status| status.is_none());
            if alive {
                return Ok(Arc::clone(existing));
            }
        }

        let Some((runtime_name, runtime_bin)) = discover_js_runtime() else {
            return Err(AtlasError::msg(
                "No Bun or Node.js runtime found on PATH to launch the VS Code Extension Host.",
            ));
        };

        let runtime_dir = config_dir.join("runtime");
        fs::create_dir_all(&runtime_dir)?;
        let script_path = runtime_dir.join("ext-host-runtime.cjs");
        fs::write(&script_path, RUNTIME_JS_SOURCE)?;

        let node_modules_dir = runtime_dir.join("node_modules");
        let vscode_pkg_dir = node_modules_dir.join("vscode");
        fs::create_dir_all(&vscode_pkg_dir)?;
        fs::write(
            vscode_pkg_dir.join("package.json"),
            r#"{"name":"vscode","version":"1.96.0","main":"index.js"}"#,
        )?;
        fs::write(
            vscode_pkg_dir.join("index.js"),
            "\"use strict\";\nmodule.exports = globalThis.__ATLAS_VSCODE_API__;\n",
        )?;

        let mut child = Command::new(&runtime_bin)
            .arg(&script_path)
            .env("NODE_PATH", &node_modules_dir)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|err| {
                AtlasError::msg(format!(
                    "Failed to spawn VS Code Extension Host ({}): {err}",
                    runtime_bin.display()
                ))
            })?;

        let stdin = child
            .stdin
            .take()
            .ok_or_else(|| AtlasError::msg("Extension Host stdin unavailable."))?;
        let stdout = child
            .stdout
            .take()
            .ok_or_else(|| AtlasError::msg("Extension Host stdout unavailable."))?;
        let stderr = child.stderr.take();

        let pending: PendingMap = Arc::new(Mutex::new(HashMap::new()));
        let pending_reader = Arc::clone(&pending);
        let status_reader = Arc::clone(&self.status);
        let app_for_stdout = app.clone();

        std::thread::spawn(move || {
            let reader = BufReader::new(stdout);
            for line_res in reader.lines() {
                let Ok(line) = line_res else {
                    break;
                };
                let trimmed = line.trim();
                if trimmed.is_empty() {
                    continue;
                }
                let Ok(msg) = serde_json::from_str::<Value>(trimmed) else {
                    continue;
                };
                let msg_type = msg.get("type").and_then(Value::as_str).unwrap_or("");
                if msg_type == "response" {
                    let Some(id) = msg.get("id").and_then(Value::as_u64) else {
                        continue;
                    };
                    let sender_opt = pending_reader
                        .lock()
                        .ok()
                        .and_then(|mut map| map.remove(&id));
                    if let Some(tx) = sender_opt {
                        let ok = msg.get("ok").and_then(Value::as_bool).unwrap_or(false);
                        if ok {
                            let _ = tx.send(Ok(msg.get("result").cloned().unwrap_or(Value::Null)));
                        } else {
                            let err_msg = msg
                                .get("error")
                                .and_then(Value::as_str)
                                .unwrap_or("Extension Host request failed.")
                                .to_string();
                            let _ = tx.send(Err(err_msg));
                        }
                    }
                } else if msg_type == "event" {
                    let event_name = msg
                        .get("event")
                        .and_then(Value::as_str)
                        .unwrap_or("")
                        .to_string();
                    let data = msg.get("data").cloned().unwrap_or(Value::Null);
                    if event_name == "commands" {
                        if let Some(cmds) = data.get("commands").and_then(Value::as_array) {
                            if let Ok(mut st) = status_reader.lock() {
                                st.registered_commands = cmds
                                    .iter()
                                    .filter_map(Value::as_str)
                                    .map(str::to_string)
                                    .collect();
                            }
                        }
                    }
                    if let Some(app_handle) = &app_for_stdout {
                        let _ = app_handle.emit(
                            EXT_EVENT_NAME,
                            ExtensionHostEvent {
                                event: event_name,
                                data,
                            },
                        );
                    }
                }
            }
        });

        if let Some(err_pipe) = stderr {
            let app_for_stderr = app;
            std::thread::spawn(move || {
                let reader = BufReader::new(err_pipe);
                for line_res in reader.lines() {
                    let Ok(line) = line_res else {
                        break;
                    };
                    if let Some(app_handle) = &app_for_stderr {
                        let _ = app_handle.emit(
                            EXT_EVENT_NAME,
                            ExtensionHostEvent {
                                event: "output".to_string(),
                                data: json!({
                                    "channel": "Extension Host (stderr)",
                                    "line": line,
                                }),
                            },
                        );
                    }
                }
            });
        }

        if let Ok(mut st) = self.status.lock() {
            st.runtime_name = Some(runtime_name);
        }

        let running = Arc::new(RunningHost {
            stdin: Mutex::new(stdin),
            child: Mutex::new(child),
            pending,
        });
        *guard = Some(Arc::clone(&running));
        Ok(running)
    }

    pub fn restart(&self) {
        if let Ok(mut guard) = self.host.lock() {
            if let Some(prev) = guard.take() {
                if let Ok(mut c) = prev.child.lock() {
                    let _ = c.kill();
                }
            }
        }
        if let Ok(mut st) = self.status.lock() {
            st.activated.clear();
            st.errors.clear();
            st.registered_commands.clear();
        }
    }

    pub async fn request(
        &self,
        config_dir: &Path,
        app: Option<AppHandle>,
        method: &str,
        params: Value,
    ) -> AtlasResult<Value> {
        let host = self.ensure_started(config_dir, app)?;
        let req_id = self.next_id.fetch_add(1, Ordering::Relaxed);
        let (tx, rx) = oneshot::channel();
        {
            let mut map = host
                .pending
                .lock()
                .map_err(|_| AtlasError::msg("Extension Host pending map poisoned."))?;
            map.insert(req_id, tx);
        }

        let line = serde_json::to_string(&json!({
            "id": req_id,
            "method": method,
            "params": params,
        }))?;

        {
            let mut stdin = host
                .stdin
                .lock()
                .map_err(|_| AtlasError::msg("Extension Host stdin lock poisoned."))?;
            if let Err(err) = writeln!(stdin, "{line}").and_then(|()| stdin.flush()) {
                if let Ok(mut map) = host.pending.lock() {
                    map.remove(&req_id);
                }
                return Err(AtlasError::msg(format!(
                    "Failed writing to Extension Host: {err}"
                )));
            }
        }

        match tokio::time::timeout(Duration::from_secs(12), rx).await {
            Ok(Ok(Ok(val))) => Ok(val),
            Ok(Ok(Err(err_msg))) => Err(AtlasError::msg(err_msg)),
            Ok(Err(_)) => Err(AtlasError::msg("Extension Host closed unexpectedly.")),
            Err(_) => {
                if let Ok(mut map) = host.pending.lock() {
                    map.remove(&req_id);
                }
                Err(AtlasError::msg(format!(
                    "Extension Host timed out on `{method}`."
                )))
            }
        }
    }

    pub async fn sync_extensions(
        &self,
        config_dir: &Path,
        app: Option<AppHandle>,
        workspace: Option<&str>,
        descriptors: &[HostExtensionDescriptor],
        settings: &std::collections::BTreeMap<String, Value>,
    ) -> AtlasResult<()> {
        let has_enabled_runtime = descriptors
            .iter()
            .any(|d| d.enabled && d.entrypoint.is_some());
        if !has_enabled_runtime {
            return Ok(());
        }
        let storage_dir = config_dir.join("extension_storage");
        let res = self
            .request(
                config_dir,
                app,
                "host/sync",
                json!({
                    "workspace": workspace.unwrap_or(""),
                    "storageDir": storage_dir.to_string_lossy(),
                    "extensions": descriptors,
                    "settings": settings,
                }),
            )
            .await?;

        if let Ok(mut st) = self.status.lock() {
            if let Some(arr) = res.get("activated").and_then(Value::as_array) {
                st.activated = arr
                    .iter()
                    .filter_map(Value::as_str)
                    .map(str::to_string)
                    .collect();
            }
            if let Some(errs) = res.get("errors").and_then(Value::as_object) {
                st.errors = errs
                    .iter()
                    .filter_map(|(k, v)| v.as_str().map(|s| (k.clone(), s.to_string())))
                    .collect();
            }
            if let Some(cmds) = res.get("commands").and_then(Value::as_array) {
                st.registered_commands = cmds
                    .iter()
                    .filter_map(Value::as_str)
                    .map(str::to_string)
                    .collect();
            }
        }
        Ok(())
    }
}

impl Drop for ExtHostManager {
    fn drop(&mut self) {
        self.restart();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::extensions::{build_extensions_snapshot, install_starter_extension};

    // Spec: EXT-3, EXT-4, EXT-5
    #[tokio::test]
    async fn activates_starter_extension_and_serves_completions_and_hovers() {
        if discover_js_runtime().is_none() {
            return;
        }
        let tmp = tempfile::tempdir().unwrap();
        let cfg = tmp.path();
        install_starter_extension(cfg).unwrap();

        let (snap, descriptors) =
            build_extensions_snapshot(cfg, &HashSet::new(), &HashMap::new(), &[], None);
        let mgr = ExtHostManager::default();
        mgr.sync_extensions(
            cfg,
            None,
            Some(cfg.to_string_lossy().as_ref()),
            &descriptors,
            &snap.settings,
        )
        .await
        .unwrap();

        let (activated, errors, cmds, _) = mgr.snapshot_status();
        assert!(
            activated.contains("atlas-labs.spec-companion"),
            "errors: {errors:?}"
        );
        assert!(cmds.iter().any(|c| c == "specCompanion.showReport"));

        mgr.request(
            cfg,
            None,
            "doc/sync",
            json!({
                "path": "src/main.rs",
                "language": "rust",
                "content": "// Spec: APP-1\n// TODO: test\nfn main() {}\n",
                "saved": false,
            }),
        )
        .await
        .unwrap();

        let hover = mgr
            .request(
                cfg,
                None,
                "languages/hover",
                json!({ "path": "src/main.rs", "line": 1, "col": 11 }),
            )
            .await
            .unwrap();
        let contents = hover.get("contents").and_then(Value::as_array).unwrap();
        assert!(!contents.is_empty());

        let comp = mgr
            .request(
                cfg,
                None,
                "languages/complete",
                json!({ "path": "src/main.rs", "line": 3, "col": 1 }),
            )
            .await
            .unwrap();
        let items = comp.get("items").and_then(Value::as_array).unwrap();
        assert!(!items.is_empty());
    }
}
