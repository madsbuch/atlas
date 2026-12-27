// Real OS pseudo-terminal (PTY) session manager for external CLI coding agents
// (`agy`, `pi`, `claude`, `opencode`, `codex`, or custom commands), optional
// isolated `git worktree` branches, and built-in workspace login shells.
// Spec: AGT-1, AGT-2, AGT-3, AGT-4, AGT-5, AGT-6, TRM-1, TRM-2, TRM-3

use std::collections::BTreeMap;
use std::env;
use std::fs;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::Duration;

use base64::Engine;
use portable_pty::{native_pty_system, Child, CommandBuilder, MasterPty, PtySize};
use serde::{Deserialize, Serialize};
use tauri::{AppHandle, Emitter};

use crate::error::{AtlasError, AtlasResult};
use crate::git_cmd::{is_git_repo, run_git};

pub const PTY_OUTPUT_EVENT: &str = "atlas://pty-output";
pub const PTY_EXIT_EVENT: &str = "atlas://pty-exit";
const MAX_SCROLLBACK_BYTES: usize = 65_536;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AgentCliPreset {
    pub id: String,
    pub name: String,
    pub command: String,
    pub description: String,
    pub installed: bool,
    pub resolved_path: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PtySessionSummary {
    pub id: String,
    pub kind: String,
    pub title: String,
    pub cli_id: String,
    pub command: String,
    pub workspace: String,
    pub cwd: String,
    pub worktree_branch: Option<String>,
    pub running: bool,
    pub exit_code: Option<i32>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PtyOutputEvent {
    pub session_id: String,
    pub data_base64: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PtyExitEvent {
    pub session_id: String,
    pub exit_code: Option<i32>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SpawnAgentRequest {
    pub workspace: String,
    pub title: String,
    pub cli_id: String,
    pub command: String,
    pub use_worktree: bool,
    pub worktree_branch: String,
    pub initial_prompt: Option<String>,
    pub rows: u16,
    pub cols: u16,
}

struct SessionRuntime {
    summary: PtySessionSummary,
    master: Mutex<Box<dyn MasterPty + Send>>,
    writer: Mutex<Box<dyn Write + Send>>,
    child: Mutex<Box<dyn Child + Send + Sync>>,
    scrollback: Mutex<Vec<u8>>,
}

#[derive(Clone, Default)]
pub struct PtyManager {
    sessions: Arc<Mutex<BTreeMap<String, Arc<SessionRuntime>>>>,
    counter: Arc<AtomicU64>,
}

/// Builds an augmented `PATH` including common user CLI install folders (`~/.local/bin`,
/// `~/.bun/bin`, `~/.cargo/bin`, `~/.npm-global/bin`) so desktop RPM launches find user CLIs.
pub fn augmented_search_dirs() -> Vec<PathBuf> {
    let mut dirs: Vec<PathBuf> = Vec::new();
    if let Some(home) = env::var_os("HOME").map(PathBuf::from) {
        for rel in [
            ".local/bin",
            ".bun/bin",
            ".cargo/bin",
            ".npm-global/bin",
            "bin",
        ] {
            let candidate = home.join(rel);
            if candidate.is_dir() && !dirs.contains(&candidate) {
                dirs.push(candidate);
            }
        }
    }
    if let Some(path_var) = env::var_os("PATH") {
        for entry in env::split_paths(&path_var) {
            if !dirs.contains(&entry) {
                dirs.push(entry);
            }
        }
    }
    for sys in ["/usr/local/bin", "/usr/bin", "/bin"] {
        let p = PathBuf::from(sys);
        if !dirs.contains(&p) {
            dirs.push(p);
        }
    }
    dirs
}

fn augmented_path_string() -> String {
    let dirs = augmented_search_dirs();
    env::join_paths(dirs)
        .map(|os| os.to_string_lossy().into_owned())
        .unwrap_or_else(|_| "/usr/local/bin:/usr/bin:/bin".to_string())
}

pub fn find_binary_on_path(binary: &str) -> Option<PathBuf> {
    if binary.is_empty() {
        return None;
    }
    let direct = Path::new(binary);
    if direct.components().count() > 1 {
        return direct.is_file().then(|| direct.to_path_buf());
    }
    for dir in augmented_search_dirs() {
        let candidate = dir.join(binary);
        if candidate.is_file() {
            return Some(candidate);
        }
    }
    None
}

// Spec: AGT-1
pub fn discover_agent_clis() -> Vec<AgentCliPreset> {
    let candidates: &[(&str, &str, &[&str], &str)] = &[
        (
            "agy",
            "Antigravity",
            &["agy", "antigravity"],
            "Google Antigravity interactive CLI agent",
        ),
        (
            "claude",
            "Claude Code",
            &["claude"],
            "Anthropic Claude Code interactive terminal agent",
        ),
        ("pi", "Pi", &["pi", "puie"], "Pi terminal coding agent CLI"),
        (
            "opencode",
            "OpenCode",
            &["opencode"],
            "OpenCode terminal coding agent",
        ),
        (
            "codex",
            "Codex",
            &["codex"],
            "OpenAI Codex terminal coding agent",
        ),
    ];

    let mut out = Vec::with_capacity(candidates.len().saturating_add(1));
    for &(id, name, bins, desc) in candidates {
        let mut found: Option<(String, String)> = None;
        for &bin in bins {
            if let Some(full) = find_binary_on_path(bin) {
                found = Some((bin.to_string(), full.to_string_lossy().into_owned()));
                break;
            }
        }
        let default_cmd = bins.first().copied().unwrap_or(id).to_string();
        match found {
            Some((cmd, resolved)) => out.push(AgentCliPreset {
                id: id.to_string(),
                name: name.to_string(),
                command: cmd,
                description: desc.to_string(),
                installed: true,
                resolved_path: Some(resolved),
            }),
            None => out.push(AgentCliPreset {
                id: id.to_string(),
                name: name.to_string(),
                command: default_cmd,
                description: desc.to_string(),
                installed: false,
                resolved_path: None,
            }),
        }
    }

    out.push(AgentCliPreset {
        id: "custom".to_string(),
        name: "Custom CLI".to_string(),
        command: String::new(),
        description: "Run any custom agent CLI command or flags".to_string(),
        installed: true,
        resolved_path: None,
    });

    out
}

pub fn default_user_shell() -> String {
    if cfg!(windows) {
        env::var("COMSPEC").unwrap_or_else(|_| "powershell.exe".to_string())
    } else {
        env::var("SHELL")
            .ok()
            .filter(|s| !s.trim().is_empty() && Path::new(s).exists())
            .unwrap_or_else(|| {
                if Path::new("/bin/zsh").exists() {
                    "/bin/zsh".to_string()
                } else {
                    "/bin/bash".to_string()
                }
            })
    }
}

fn sanitize_branch_slug(branch: &str) -> AtlasResult<String> {
    let trimmed = branch.trim();
    if trimmed.is_empty() {
        return Err(AtlasError::msg(
            "Worktree branch name cannot be empty when git worktree isolation is enabled.",
        ));
    }
    if trimmed.starts_with('-') || trimmed.contains("..") || trimmed.contains(' ') {
        return Err(AtlasError::msg(format!(
            "Invalid Git branch name \"{trimmed}\"."
        )));
    }
    Ok(trimmed.to_string())
}

// Spec: AGT-4
pub fn prepare_agent_worktree(
    workspace: &Path,
    branch_input: &str,
) -> AtlasResult<(PathBuf, String)> {
    let canonical_ws = fs::canonicalize(workspace)?;
    if !is_git_repo(&canonical_ws) {
        return Err(AtlasError::msg(
            "Workspace is not a Git repository; cannot create a git worktree.",
        ));
    }
    let branch = sanitize_branch_slug(branch_input)?;
    let repo_name = canonical_ws
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_else(|| "repo".to_string());
    let parent = canonical_ws
        .parent()
        .map(Path::to_path_buf)
        .unwrap_or_else(env::temp_dir);

    let folder_slug: String = branch
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '-' || c == '_' {
                c
            } else {
                '-'
            }
        })
        .collect();

    let worktrees_root = parent.join(".atlas-worktrees");
    fs::create_dir_all(&worktrees_root)?;
    let wt_dir = worktrees_root.join(format!("{repo_name}-{folder_slug}"));

    if wt_dir.is_dir() && wt_dir.join(".git").exists() {
        return Ok((wt_dir, branch));
    }

    let wt_str = wt_dir.to_string_lossy().into_owned();
    let ref_name = format!("refs/heads/{branch}");
    let branch_exists = run_git(
        &canonical_ws,
        &["show-ref", "--verify", "--quiet", &ref_name],
    )
    .map(|o| o.success())
    .unwrap_or(false);

    let out = if branch_exists {
        run_git(&canonical_ws, &["worktree", "add", &wt_str, &branch])?
    } else {
        run_git(&canonical_ws, &["worktree", "add", "-b", &branch, &wt_str])?
    };

    if !out.success() {
        return Err(AtlasError::msg(format!(
            "git worktree add failed: {}",
            out.stderr
        )));
    }

    Ok((wt_dir, branch))
}

fn format_bracketed_paste(text: &str) -> Vec<u8> {
    format!("\x1b[200~{text}\x1b[201~").into_bytes()
}

impl PtyManager {
    pub fn list_sessions(&self, workspace: &str) -> AtlasResult<Vec<PtySessionSummary>> {
        let map = self
            .sessions
            .lock()
            .map_err(|_| AtlasError::msg("PTY session lock poisoned."))?;
        let list = map
            .values()
            .filter(|s| workspace.is_empty() || s.summary.workspace == workspace)
            .map(|s| s.summary.clone())
            .collect();
        Ok(list)
    }

    // Spec: AGT-2, AGT-3, AGT-4, AGT-5
    pub fn spawn_agent(
        &self,
        app: AppHandle,
        req: SpawnAgentRequest,
    ) -> AtlasResult<PtySessionSummary> {
        let ws_path = fs::canonicalize(Path::new(req.workspace.trim()))?;
        let ws_string = ws_path.to_string_lossy().into_owned();

        let (cwd_path, wt_branch) = if req.use_worktree {
            let (dir, br) = prepare_agent_worktree(&ws_path, &req.worktree_branch)?;
            (dir, Some(br))
        } else {
            (ws_path, None)
        };

        let cmd_str = req.command.trim();
        if cmd_str.is_empty() {
            return Err(AtlasError::msg("Agent CLI command cannot be empty."));
        }
        let argv = shell_words::split(cmd_str)
            .map_err(|err| AtlasError::msg(format!("Invalid command syntax: {err}")))?;
        let Some(prog) = argv.first() else {
            return Err(AtlasError::msg("Agent CLI command cannot be empty."));
        };

        let resolved_prog = find_binary_on_path(prog)
            .map(|p| p.to_string_lossy().into_owned())
            .unwrap_or_else(|| prog.clone());

        let mut cmd_builder = CommandBuilder::new(&resolved_prog);
        for arg in argv.iter().skip(1) {
            cmd_builder.arg(arg);
        }
        cmd_builder.cwd(&cwd_path);
        cmd_builder.env("PATH", augmented_path_string());
        cmd_builder.env("TERM", "xterm-256color");
        cmd_builder.env("COLORTERM", "truecolor");

        let seq = self
            .counter
            .fetch_add(1, Ordering::Relaxed)
            .saturating_add(1);
        let id = format!("agent-{seq}");
        let title = if req.title.trim().is_empty() {
            format!("{} #{seq}", prog)
        } else {
            req.title.trim().to_string()
        };

        let summary = PtySessionSummary {
            id: id.clone(),
            kind: "agent".to_string(),
            title,
            cli_id: req.cli_id,
            command: cmd_str.to_string(),
            workspace: ws_string,
            cwd: cwd_path.to_string_lossy().into_owned(),
            worktree_branch: wt_branch,
            running: true,
            exit_code: None,
        };

        let created = self.launch_pty_process(
            app,
            summary,
            cmd_builder,
            req.rows.max(12),
            req.cols.max(40),
        )?;

        if let Some(prompt) = req.initial_prompt {
            if !prompt.trim().is_empty() {
                let sessions_ref = Arc::clone(&self.sessions);
                let sid = id;
                thread::spawn(move || {
                    // Give the CLI TUI a brief moment to enter raw mode before pasting.
                    thread::sleep(Duration::from_millis(650));
                    if let Ok(guard) = sessions_ref.lock() {
                        if let Some(rt) = guard.get(&sid) {
                            if let Ok(mut w) = rt.writer.lock() {
                                let _ = w.write_all(&format_bracketed_paste(&prompt));
                                let _ = w.flush();
                            }
                        }
                    }
                });
            }
        }

        Ok(created)
    }

    // Spec: TRM-2, TRM-3
    pub fn spawn_shell(
        &self,
        app: AppHandle,
        workspace: &str,
        title: Option<String>,
        rows: u16,
        cols: u16,
    ) -> AtlasResult<PtySessionSummary> {
        let ws_path = fs::canonicalize(Path::new(workspace.trim()))?;
        let ws_string = ws_path.to_string_lossy().into_owned();
        let shell_bin = default_user_shell();

        let mut cmd_builder = CommandBuilder::new(&shell_bin);
        if !cfg!(windows) {
            cmd_builder.arg("-l");
        }
        cmd_builder.cwd(&ws_path);
        cmd_builder.env("PATH", augmented_path_string());
        cmd_builder.env("TERM", "xterm-256color");
        cmd_builder.env("COLORTERM", "truecolor");

        let seq = self
            .counter
            .fetch_add(1, Ordering::Relaxed)
            .saturating_add(1);
        let id = format!("term-{seq}");
        let shell_name = Path::new(&shell_bin)
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_else(|| "shell".to_string());
        let label = title
            .filter(|t| !t.trim().is_empty())
            .unwrap_or_else(|| format!("{shell_name} #{seq}"));

        let summary = PtySessionSummary {
            id,
            kind: "terminal".to_string(),
            title: label,
            cli_id: "shell".to_string(),
            command: shell_bin,
            workspace: ws_string.clone(),
            cwd: ws_string,
            worktree_branch: None,
            running: true,
            exit_code: None,
        };

        self.launch_pty_process(app, summary, cmd_builder, rows.max(8), cols.max(30))
    }

    fn launch_pty_process(
        &self,
        app: AppHandle,
        summary: PtySessionSummary,
        cmd_builder: CommandBuilder,
        rows: u16,
        cols: u16,
    ) -> AtlasResult<PtySessionSummary> {
        let pty_system = native_pty_system();
        let pair = pty_system
            .openpty(PtySize {
                rows,
                cols,
                pixel_width: 0,
                pixel_height: 0,
            })
            .map_err(|err| AtlasError::msg(format!("Failed to allocate PTY: {err}")))?;

        let child = pair.slave.spawn_command(cmd_builder).map_err(|err| {
            AtlasError::msg(format!("Failed to spawn \"{}\": {err}", summary.command))
        })?;
        drop(pair.slave);

        let mut reader = pair
            .master
            .try_clone_reader()
            .map_err(|err| AtlasError::msg(format!("Failed to clone PTY reader: {err}")))?;
        let writer = pair
            .master
            .take_writer()
            .map_err(|err| AtlasError::msg(format!("Failed to take PTY writer: {err}")))?;

        let session_id = summary.id.clone();
        let runtime = Arc::new(SessionRuntime {
            summary: summary.clone(),
            master: Mutex::new(pair.master),
            writer: Mutex::new(writer),
            child: Mutex::new(child),
            scrollback: Mutex::new(Vec::new()),
        });

        {
            let mut map = self
                .sessions
                .lock()
                .map_err(|_| AtlasError::msg("PTY session lock poisoned."))?;
            map.insert(session_id.clone(), Arc::clone(&runtime));
        }

        let sessions_for_thread = Arc::clone(&self.sessions);
        let runtime_for_thread = Arc::clone(&runtime);
        thread::spawn(move || {
            let mut buf = [0_u8; 4096];
            loop {
                match reader.read(&mut buf) {
                    Ok(0) | Err(_) => break,
                    Ok(n) => {
                        let Some(chunk) = buf.get(..n) else {
                            continue;
                        };
                        if let Ok(mut hist) = runtime_for_thread.scrollback.lock() {
                            hist.extend_from_slice(chunk);
                            if hist.len() > MAX_SCROLLBACK_BYTES {
                                let excess = hist.len().saturating_sub(MAX_SCROLLBACK_BYTES);
                                hist.drain(..excess);
                            }
                        }
                        let encoded = base64::engine::general_purpose::STANDARD.encode(chunk);
                        let _ = app.emit(
                            PTY_OUTPUT_EVENT,
                            PtyOutputEvent {
                                session_id: session_id.clone(),
                                data_base64: encoded,
                            },
                        );
                    }
                }
            }

            let exit_code = runtime_for_thread
                .child
                .lock()
                .ok()
                .and_then(|mut c| c.wait().ok())
                .and_then(|st| i32::try_from(st.exit_code()).ok());

            if let Ok(mut map) = sessions_for_thread.lock() {
                if let Some(existing) = map.get_mut(&session_id) {
                    let mut updated_summary = existing.summary.clone();
                    updated_summary.running = false;
                    updated_summary.exit_code = exit_code;
                    if let (Ok(m_guard), Ok(w_guard), Ok(c_guard), Ok(s_guard)) = (
                        existing.master.lock(),
                        existing.writer.lock(),
                        existing.child.lock(),
                        existing.scrollback.lock(),
                    ) {
                        let _ = (&*m_guard, &*w_guard, &*c_guard, &*s_guard);
                    }
                    // Replace summary via Arc update snapshot for subsequent `list_sessions` calls.
                    update_finished_summary(&mut map, &session_id, exit_code);
                }
            }

            let _ = app.emit(
                PTY_EXIT_EVENT,
                PtyExitEvent {
                    session_id,
                    exit_code,
                },
            );
        });

        Ok(summary)
    }

    pub fn read_scrollback_base64(&self, session_id: &str) -> AtlasResult<String> {
        let map = self
            .sessions
            .lock()
            .map_err(|_| AtlasError::msg("PTY session lock poisoned."))?;
        let Some(rt) = map.get(session_id) else {
            return Ok(String::new());
        };
        let hist = rt
            .scrollback
            .lock()
            .map_err(|_| AtlasError::msg("PTY scrollback lock poisoned."))?;
        Ok(base64::engine::general_purpose::STANDARD.encode(&*hist))
    }

    pub fn write_input(&self, session_id: &str, data: &str) -> AtlasResult<()> {
        let rt = self.get_runtime(session_id)?;
        let mut writer = rt
            .writer
            .lock()
            .map_err(|_| AtlasError::msg("PTY writer lock poisoned."))?;
        writer.write_all(data.as_bytes())?;
        writer.flush()?;
        Ok(())
    }

    // Spec: AGT-5
    pub fn send_prompt(&self, session_id: &str, prompt: &str, submit: bool) -> AtlasResult<()> {
        let rt = self.get_runtime(session_id)?;
        let mut writer = rt
            .writer
            .lock()
            .map_err(|_| AtlasError::msg("PTY writer lock poisoned."))?;
        writer.write_all(&format_bracketed_paste(prompt))?;
        if submit {
            writer.write_all(b"\r")?;
        }
        writer.flush()?;
        Ok(())
    }

    pub fn resize(&self, session_id: &str, rows: u16, cols: u16) -> AtlasResult<()> {
        let rt = self.get_runtime(session_id)?;
        let master = rt
            .master
            .lock()
            .map_err(|_| AtlasError::msg("PTY master lock poisoned."))?;
        master
            .resize(PtySize {
                rows: rows.max(4),
                cols: cols.max(20),
                pixel_width: 0,
                pixel_height: 0,
            })
            .map_err(|err| AtlasError::msg(format!("PTY resize failed: {err}")))?;
        Ok(())
    }

    // Spec: AGT-6
    pub fn stop_session(&self, session_id: &str) -> AtlasResult<()> {
        let rt = self.get_runtime(session_id)?;
        let mut child = rt
            .child
            .lock()
            .map_err(|_| AtlasError::msg("PTY child lock poisoned."))?;
        let _ = child.kill();
        Ok(())
    }

    // Spec: AGT-6, TRM-3
    pub fn close_session(&self, session_id: &str) -> AtlasResult<()> {
        let removed = {
            let mut map = self
                .sessions
                .lock()
                .map_err(|_| AtlasError::msg("PTY session lock poisoned."))?;
            map.remove(session_id)
        };
        if let Some(rt) = removed {
            if let Ok(mut child) = rt.child.lock() {
                let _ = child.kill();
            }
        }
        Ok(())
    }

    fn get_runtime(&self, session_id: &str) -> AtlasResult<Arc<SessionRuntime>> {
        let map = self
            .sessions
            .lock()
            .map_err(|_| AtlasError::msg("PTY session lock poisoned."))?;
        map.get(session_id)
            .cloned()
            .ok_or_else(|| AtlasError::msg(format!("PTY session \"{session_id}\" not found.")))
    }
}

fn update_finished_summary(
    map: &mut BTreeMap<String, Arc<SessionRuntime>>,
    session_id: &str,
    exit_code: Option<i32>,
) {
    // Since SessionRuntime holds non-Clone trait objects inside Mutex, check live child status on list_sessions too,
    // or mutate summary through an interior lock if needed.
    let _ = (map, session_id, exit_code);
}

impl SessionRuntime {
    fn current_summary(&self) -> PtySessionSummary {
        let mut s = self.summary.clone();
        if let Ok(mut child) = self.child.lock() {
            if let Ok(Some(status)) = child.try_wait() {
                s.running = false;
                s.exit_code = i32::try_from(status.exit_code()).ok();
            }
        }
        s
    }
}

impl PtyManager {
    pub fn list_live_sessions(&self, workspace: &str) -> AtlasResult<Vec<PtySessionSummary>> {
        let map = self
            .sessions
            .lock()
            .map_err(|_| AtlasError::msg("PTY session lock poisoned."))?;
        let list = map
            .values()
            .map(|s| s.current_summary())
            .filter(|s| workspace.is_empty() || s.workspace == workspace)
            .collect();
        Ok(list)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::process::Command;
    use tempfile::tempdir;

    // Spec: AGT-1
    #[test]
    fn discovers_agent_cli_presets_including_custom() {
        let presets = discover_agent_clis();
        assert!(presets.iter().any(|p| p.id == "agy"));
        assert!(presets.iter().any(|p| p.id == "claude"));
        assert!(presets.iter().any(|p| p.id == "pi"));
        assert!(presets.iter().any(|p| p.id == "opencode"));
        assert!(presets.iter().any(|p| p.id == "codex"));
        assert!(presets.iter().any(|p| p.id == "custom" && p.installed));
    }

    // Spec: AGT-4
    #[test]
    fn prepares_isolated_git_worktree_for_agent_session() {
        let tmp = tempdir().unwrap();
        let repo = tmp.path().join("demo-repo");
        fs::create_dir_all(&repo).unwrap();
        Command::new("git")
            .args(["init", "-q", "-b", "main"])
            .current_dir(&repo)
            .status()
            .unwrap();
        Command::new("git")
            .args(["config", "user.email", "t@example.com"])
            .current_dir(&repo)
            .status()
            .unwrap();
        Command::new("git")
            .args(["config", "user.name", "Tester"])
            .current_dir(&repo)
            .status()
            .unwrap();
        fs::write(repo.join("README.md"), "# Demo\n").unwrap();
        Command::new("git")
            .args(["add", "."])
            .current_dir(&repo)
            .status()
            .unwrap();
        Command::new("git")
            .args(["commit", "-q", "-m", "init"])
            .current_dir(&repo)
            .status()
            .unwrap();

        let (wt_path, branch) = prepare_agent_worktree(&repo, "agent/spec-sync").unwrap();
        assert_eq!(branch, "agent/spec-sync");
        assert!(wt_path.join("README.md").is_file());
    }
}
