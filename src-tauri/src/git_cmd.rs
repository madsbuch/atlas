// Safe Git subprocess runner using `--no-optional-locks` so background polling
// never contends with an external coding agent's git index lock.
// Spec: GIT-1, GIT-2

use std::path::Path;
use std::process::Command;

use crate::error::{AtlasError, AtlasResult};

#[derive(Debug, Clone)]
pub struct GitOutput {
    pub status: i32,
    pub stdout: Vec<u8>,
    pub stderr: String,
}

impl GitOutput {
    pub fn stdout_lossy(&self) -> String {
        String::from_utf8_lossy(&self.stdout).into_owned()
    }

    pub fn success(&self) -> bool {
        self.status == 0
    }
}

pub fn run_git(workspace: &Path, args: &[&str]) -> AtlasResult<GitOutput> {
    let output = Command::new("git")
        .arg("--no-optional-locks")
        .arg("-C")
        .arg(workspace)
        .args(args)
        .env("LC_ALL", "C")
        .output()
        .map_err(|err| AtlasError::msg(format!("Failed to execute git: {err}")))?;

    Ok(GitOutput {
        status: output.status.code().unwrap_or(-1),
        stdout: output.stdout,
        stderr: String::from_utf8_lossy(&output.stderr).trim().to_string(),
    })
}

pub fn is_git_repo(workspace: &Path) -> bool {
    run_git(workspace, &["rev-parse", "--is-inside-work-tree"])
        .map(|out| out.success() && out.stdout_lossy().trim() == "true")
        .unwrap_or(false)
}
