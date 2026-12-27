# Atlas

An agentic code editor built with **Tauri 2**, **Rust**, and **Elm**.

VS Code was designed around a single human typing into tabs. Atlas is built for steering and verifying coding agents on a repository:

1. **The Spec System (`.spec/` · `Charter` from [`madsbuch/specs`](https://github.com/madsbuch/specs))** — Read, search, compare, and rework the repository's specification in the `.spec` format (`madsbuch/specs`): shared parts (with logos, provenance, waivers, and groundwork) and own parts, user stories, versioned requirements, named values (with live swatches and inline previews), figures, deprecations, validation problems, semantic spec diffs across branches or working changes, standalone coding-agent briefings (`Initialize .spec`, `Improve .spec`, `Check consistency`) backed by `spec-llms.txt` and `schema/spec.schema.json`, and rework mode with direct handover to in-app agent sessions or writing straight to `.spec/`.
2. **Live Git Update Visualization** — A debounced filesystem + `.git` watcher updates the Git surface in real time as agents edit or commit files: visual folder/file change bars (`+`/`−` lines and status badges), comparison against `HEAD`, `Staged` vs `Unstaged`, any local branch, or recent commits, unified and side-by-side diffs with word-level change highlighting, and semantic `.spec` diffs right inside the Git view.
3. **Workspace File Explorer, CodeMirror 6 Editor, Minimap & Image Viewer** — Browse the full workspace tree (with `.gitignore` toggle, Git status badges, and `Ctrl+P` / `Cmd+P` quick jump), edit code in `<atlas-editor>` with a toggleable VS Code–style proportional right-hand Canvas Minimap, syntax highlighting, Git gutter markers, completions, inline diagnostics, hovers, `F12` / `Ctrl+Click` go-to-definition, `Shift+Alt+F` formatting, and preview raster/vector images (`PNG`, `JPG`, `GIF`, `WEBP`, `SVG`, `ICO`, `BMP`, `AVIF`) with zoom, pixel dimensions, backdrop switching, and SVG source toggling.
4. **External CLI Agent Sessions (`Agents` · `Ctrl+4` / `Cmd+4`)** — Atlas does not lock you into a built-in agent: spawn, monitor, and switch between real interactive PTY TUI sessions for `agy` (Antigravity), `pi`, `claude` (Claude Code), `opencode`, `codex`, or any custom CLI command, optionally isolated in their own `git worktree` branches, and pipe `.spec` prompts or rework handovers straight into an agent session.
5. **VS Code Extensions & Live Extension Host (`Exts` · `Ctrl+5` / `Cmd+5` · `Ctrl+Shift+P`)** — Search and install `.vsix` extensions from Open VSX, install local `.vsix` archives, or import extensions from `~/.vscode/extensions`. Apply VS Code color themes, expand contributed snippets, edit extension settings, run contributed commands from the Command Palette (`Ctrl+Shift+P`), and execute real JavaScript extensions in a supervised Bun/Node `vscode` API Extension Host providing live completions, inline diagnostics, hovers, definitions, document formatting, status-bar items, output logs, and webviews.
6. **Resizable Split Panes & Built-in Multi-Tab Terminal Dock (`Ctrl+\`` / `Cmd+\``)** — Draggable pointer-captured split-pane resizers on every left sidebar (`Files`, `Git`, `Spec`, `Agents`, `Exts`) and on the top edge of the bottom xterm.js + Rust `portable-pty` Terminal dock (with double-click reset and persisted dimensions).

## Install on Fedora

Every push to `main` updates the single [`latest` GitHub Release](https://github.com/madsbuch/atlas/releases/latest) with a production Fedora RPM (incrementing the RPM release tag on each CI run so `dnf upgrade` works seamlessly):

```sh
# First install
sudo dnf install https://github.com/madsbuch/atlas/releases/download/latest/atlas-linux-x86_64.rpm

# Upgrade to the latest main build
sudo dnf upgrade https://github.com/madsbuch/atlas/releases/download/latest/atlas-linux-x86_64.rpm
```

## Development

Prerequisites: [Bun](https://bun.sh) and [Rust](https://rustup.rs) (plus GTK3 / WebKit2GTK 4.1 on Linux).

```sh
bun install

# Run the desktop development app (isolated from the installed RPM)
bun run app          # alias for `bun run tauri dev`

# Build a production Fedora RPM locally (same config as GitHub Actions)
bun run build:fedora

# Run all checks
bun test
bun run build
cd src-tauri && cargo fmt --check && cargo clippy --all-targets -- -D warnings && cargo test
```

## Dev vs Production Isolation

Development builds and the installed production RPM (`Atlas`) can run side-by-side on the same Linux workstation without touching each other:

| Layer | Installed Production RPM (`Atlas`) | Local Development (`bun run app` / `bun run tauri dev`) |
| --- | --- | --- |
| Tauri / Wayland / D-Bus ID | `com.madsbuch.atlas` | `com.madsbuch.atlas.dev` (`tauri.dev.conf.json`) |
| State directory (`prefs.json`, `spec_rework.json`) | `~/.config/com.madsbuch.atlas/` | `~/.config/com.madsbuch.atlas.dev/dev/` (or `$ATLAS_DATA_DIR`) |
| WebKitGTK storage & cache | `~/.local/share/com.madsbuch.atlas/` | `~/.local/share/com.madsbuch.atlas.dev/` |
| Window title & top-bar chrome | `Atlas` | `Atlas Dev` + `DEV` badge |
| Misconfiguration guard | Release binary | Debug binary exits immediately if started under `com.madsbuch.atlas` |
