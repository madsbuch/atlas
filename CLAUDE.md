# Atlas

An agentic code editor built with Tauri 2: Rust backend (`src-tauri/`), Elm 0.19.1 frontend (`src/elm/`), and a CodeMirror 6 Custom Element (`src/editor.ts`) bridged to Tauri commands and watcher events (`src/main.ts`). JavaScript tooling uses Bun (`bun`, never npm or pnpm).

## The spec

What Atlas is meant to do lives in `.spec/`, following the canonical `.spec` format from [`madsbuch/specs`](https://github.com/madsbuch/specs) (`spec-llms.txt`, `schema/spec.schema.json`) and importing the shared **`Charter`** (`charter`, `.spec/charter/`) specification system via `node ../specs/scripts/import.mjs charter`.

- **The spec comes first**: any change to product behavior starts in `.spec/` (or in `madsbuch/specs` for shared `charter.*` requirements, re-imported with `import.mjs`) as a new requirement, a new `version` with its `history` and `reason`, or a `deprecation` with its `reason`. Nothing is deleted, renumbered or reused; history is never edited. Do not hand-edit `.spec/charter/`.
- **Requirement prefixes**:
  - `charter.SPC-`, `charter.CHG-`, `charter.RWK-` — imported shared Charter `.spec` browser, validator, search/index, semantic comparison, rework overlay, and standalone coding-agent prompts (`madsbuch/specs`)
  - `SRW-5` — Atlas local `.spec/` disk writing (`Apply to .spec/`) and direct in-app agent session rework dispatch
  - `APP-` — workspace shell, navigation rail, shortcuts, theme, split-pane resizers
  - `AGT-` — interactive PTY sessions for external CLI coding agents (`agy`, `pi`, `claude`, `opencode`, `codex`, custom), optional `git worktree` isolation, and direct `.spec` handover piping
  - `EXT-` — VS Code extensions manager (Open VSX search, `.vsix` installer, `~/.vscode/extensions` importer), declarative themes/snippets/settings, and supervised Bun/Node `vscode` Extension Host wired into CodeMirror 6 and the Command Palette
  - `TRM-` — toggleable, resizable multi-tab bottom shell terminal dock (`Ctrl+\`` / `Cmd+\``)
  - `DSN-` — light/dark color palette, typography, radii and layout bars
  - `ENG-` — Rust + Elm architecture, typed port decoding, spec conformance checks
  - `DEV-` — strict separation between local development (`Atlas Dev`, `com.madsbuch.atlas.dev`, `dev/` state subdirectory, startup identifier refusal guard, `DEV` badge) and the installed production RPM (`Atlas`, `com.madsbuch.atlas`)
  - `US-` — user stories
- **Citations**: code and tests cite live requirement IDs on their own comment line:
  - Rust / TypeScript: `// Spec: GIT-1, GIT-4`
  - Elm: `-- Spec: SPC-4, SPC-5`
  - CSS: `/* Spec: DSN-1, DSN-2 */`
- **Values**: constants and CSS tokens in `src/styles/theme.css` follow `.spec/` named values (`tests/spec.test.ts` checks every value and every `Spec:` citation).

## Architecture

- **Rust (`src-tauri/src/`)**:
  - `workspace.rs`: workspace selection, recent workspaces persistence, CLI/cwd startup resolution
  - `files.rs`: gitignore-aware file tree, file read/write/create, binary & size checks, per-line Git gutter markers against `HEAD`
  - `git.rs`: branch/upstream status, staged/unstaged/branch/commit comparisons, folder/file change stats, unified & side-by-side hunks with token-level word diffs
  - `watcher.rs`: debounced `notify` watcher over workspace + `.git`, emitting `atlas://repo-updated`
  - `spec.rs`, `spec_diff.rs`, `spec_prompt.rs`: full `.spec` parser, schema/reference/history/shared-import validator, semantic spec diffing, reconciliation finder, standalone spec/consistency/rework-handover prompts, and atomic `.spec/` writer
- **Elm (`src/elm/`)**:
  - `Main.elm`: TEA state, subscriptions, keyboard shortcuts, workspace switcher, surface navigation (`Files`, `Git`, `Spec`)
  - `Types.elm`, `Decoders.elm`, `Ports.elm`: strict JSON decoders and outgoing command encoders across a single typed Tauri request/event port pair
  - `View/Files.elm`: expandable file explorer with Git badges, quick-jump modal (`Ctrl+P`/`Cmd+P`), `<atlas-editor>` host, disk-conflict banner
  - `View/Git.elm`: live Git update dashboard, comparison mode picker (`HEAD`, `Staged/Unstaged`, branch, commit), folder/file visual change bars, unified & split word-diff viewer, embedded semantic `.spec` diff cards, commit timeline
  - `View/Spec.elm`: Better GitHub Spec browser, outline (`Shared parts` / `Own parts`), search & index, item view with inline named-value previews and history/deprecations, spec comparison view, and rework editor + review sheet (`Copy agent handover` & `Apply to .spec/`)
- **TypeScript (`src/`)**:
  - `main.ts`: mounts compiled `Main.elm`, forwards Elm requests to `@tauri-apps/api/core` `invoke` (with browser dev fallback), forwards `atlas://repo-updated` Tauri events and theme/clipboard actions back to Elm
  - `editor.ts`: `<atlas-editor>` Web Component wrapping CodeMirror 6 with language syntax highlighting, light/dark synchronization, line numbers, undo/redo, jump-to-line, and Git gutter markers (`added`, `modified`, `deleted`)

## Checks

- `bun test`: validates `.spec/` schema/references/histories, checks CSS & code constants against `.spec` named values, and verifies all `Spec:` citations across `.rs`, `.elm`, `.ts` and `.css`
- `bun run build`: compiles Elm (`--optimize`), typechecks TypeScript (`tsc --noEmit`), and bundles via Vite
- `cd src-tauri && cargo fmt --check && cargo clippy --all-targets -- -D warnings && cargo test`
