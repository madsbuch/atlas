// Standalone coding-agent prompts and rework handovers backed by the canonical
// `madsbuch/specs` format (`spec-llms.txt` and `schema/spec.schema.json`).
// Writes complete self-contained briefings to `/tmp/atlas-spec-prompts/` so
// in-app CLI coding agents (`agy`, `claude`, `pi`, `opencode`, `codex`) read
// the entire format guide, JSON Schema, local `specs` catalogue, outline, and
// validation problems without overflowing terminal PTY paste buffers.
// Spec: charter.SPC-2, charter.SPC-9, charter.SPC-17, charter.SPC-18, charter.RWK-5, charter.RWK-6, SRW-5, AGT-5

use std::collections::HashMap;
use std::env;
use std::fs;
use std::path::{Path, PathBuf};

use serde::Serialize;

use crate::error::AtlasResult;
use crate::spec::{BuiltSpec, ChangedDraftFile, SPEC_DIR};
use crate::spec_diff::{
    ItemChange, RequirementChange, SpecDiffPayload, StoryChange, ToReconcileEntry, ValueChange,
    VersionChange,
};

pub const SPEC_NEXUS_REPO_URL: &str = "https://github.com/madsbuch/specs";
pub const SPEC_SCHEMA_URL: &str =
    "https://raw.githubusercontent.com/madsbuch/specs/main/schema/spec.schema.json";
pub const SPEC_LLMS_URL: &str =
    "https://raw.githubusercontent.com/madsbuch/specs/main/spec-llms.txt";

/// Embedded canonical format guide and JSON Schema from `madsbuch/specs`.
pub const EMBEDDED_SPEC_LLMS_TXT: &str = include_str!("../../spec-llms.txt");
pub const EMBEDDED_SPEC_SCHEMA_JSON: &str = include_str!("../../schema/spec.schema.json");

const OUTLINE_MAX_LINES: usize = 400;
const INLINE_PTY_MAX_BYTES: usize = 3_200;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PreparedSpecAgentTask {
    pub title: String,
    pub prompt: String,
    pub brief_path: String,
}

#[derive(Debug, Clone)]
struct LocalSharedPartInfo {
    folder: String,
    shared_id: String,
    title: String,
    summary: String,
}

#[derive(Debug, Clone)]
struct LocalSpecsCatalogue {
    repo_dir: PathBuf,
    parts: Vec<LocalSharedPartInfo>,
    skills: Vec<String>,
}

fn sanitize_slug(input: &str) -> String {
    let out: String = input
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '-' || c == '_' {
                c.to_ascii_lowercase()
            } else {
                '-'
            }
        })
        .collect();
    let trimmed = out.trim_matches('-');
    if trimmed.is_empty() {
        "repo".to_string()
    } else {
        trimmed.to_string()
    }
}

fn prompts_staging_dir() -> AtlasResult<(PathBuf, PathBuf, PathBuf)> {
    let dir = env::temp_dir().join("atlas-spec-prompts");
    fs::create_dir_all(&dir)?;
    let llms_path = dir.join("spec-llms.txt");
    let schema_path = dir.join("spec.schema.json");
    fs::write(&llms_path, EMBEDDED_SPEC_LLMS_TXT)?;
    fs::write(&schema_path, EMBEDDED_SPEC_SCHEMA_JSON)?;
    Ok((dir, llms_path, schema_path))
}

/// Discovers a sibling `specs` checkout (e.g. `../specs` next to the workspace)
/// and lists its shared parts and domain skills (`skills/<name>/SKILL.md`).
fn discover_local_specs_catalogue(workspace: &Path) -> Option<LocalSpecsCatalogue> {
    let parent = workspace.parent()?;
    let candidates = [parent.join("specs"), parent.join("spec-repo")];
    for candidate in candidates {
        let spec_root = candidate.join(SPEC_DIR);
        let import_script = candidate.join("scripts").join("import.mjs");
        if !spec_root.is_dir() || !import_script.is_file() {
            continue;
        }
        let mut parts = Vec::new();
        if let Ok(entries) = fs::read_dir(&spec_root) {
            for entry in entries.flatten() {
                let path = entry.path();
                if !path.is_dir() {
                    continue;
                }
                let idx_path = path.join("index.json");
                let Ok(raw) = fs::read_to_string(&idx_path) else {
                    continue;
                };
                let Ok(val) = serde_json::from_str::<serde_json::Value>(&raw) else {
                    continue;
                };
                let Some(shared_id) = val
                    .get("shared")
                    .and_then(|s| s.get("id"))
                    .and_then(serde_json::Value::as_str)
                else {
                    continue;
                };
                let folder = entry.file_name().to_string_lossy().into_owned();
                let title = val
                    .get("title")
                    .and_then(serde_json::Value::as_str)
                    .unwrap_or(&folder)
                    .to_string();
                let summary = val
                    .get("summary")
                    .and_then(serde_json::Value::as_str)
                    .unwrap_or("")
                    .to_string();
                parts.push(LocalSharedPartInfo {
                    folder,
                    shared_id: shared_id.to_string(),
                    title,
                    summary,
                });
            }
        }
        parts.sort_by(|a, b| a.shared_id.cmp(&b.shared_id));

        let mut skills = Vec::new();
        let skills_root = candidate.join("skills");
        if let Ok(entries) = fs::read_dir(&skills_root) {
            for entry in entries.flatten() {
                let path = entry.path();
                if path.is_dir() && path.join("SKILL.md").is_file() {
                    skills.push(entry.file_name().to_string_lossy().into_owned());
                }
            }
        }
        skills.sort();

        return Some(LocalSpecsCatalogue {
            repo_dir: candidate,
            parts,
            skills,
        });
    }
    None
}

fn build_outline_lines(spec: &BuiltSpec, node_id: &str, depth: usize, out: &mut Vec<String>) {
    let Some(node) = spec.nodes.get(node_id) else {
        return;
    };
    for child_id in &node.children {
        let Some(child) = spec.nodes.get(child_id) else {
            continue;
        };
        let req_count = child
            .item
            .as_ref()
            .and_then(|i| i.requirements.as_ref())
            .map_or(0, Vec::len);
        let note = if child.error.is_some() {
            " (can't be read)".to_string()
        } else if child.file.is_none() {
            " (a folder without an index.json)".to_string()
        } else if req_count > 0 {
            format!(
                " ({req_count} requirement{})",
                if req_count == 1 { "" } else { "s" }
            )
        } else {
            String::new()
        };
        let pad = "  ".repeat(depth);
        out.push(format!("{pad}- {}: {}{note}", child.id, child.title));
        build_outline_lines(spec, child_id, depth.saturating_add(1), out);
    }
}

fn format_current_spec_section(spec: &BuiltSpec, branch: &str) -> (usize, usize, String) {
    let mut item_count: usize = 0;
    let mut live_reqs: usize = 0;
    let mut dep_reqs: usize = 0;
    let mut stories_count: usize = 0;
    let mut values_count: usize = 0;

    for node in spec.nodes.values() {
        if let Some(item) = &node.item {
            item_count = item_count.saturating_add(1);
            let item_dep = item.deprecation.is_some();
            for st in item.stories.iter().flatten() {
                if !item_dep && st.deprecation.is_none() {
                    stories_count = stories_count.saturating_add(1);
                }
            }
            for rq in item.requirements.iter().flatten() {
                if item_dep || rq.deprecation.is_some() {
                    dep_reqs = dep_reqs.saturating_add(1);
                } else {
                    live_reqs = live_reqs.saturating_add(1);
                }
            }
            for vl in item.values.iter().flatten() {
                if !item_dep && vl.deprecation.is_none() {
                    values_count = values_count.saturating_add(1);
                }
            }
        }
    }

    let root_line = match spec.nodes.get("") {
        Some(root) => format!(
            "- (root): {}{}",
            root.title,
            if root.file.is_none() {
                " (no index.json)"
            } else {
                ""
            }
        ),
        None => "- (root): Spec (no index.json)".to_string(),
    };

    let mut outline = vec![root_line];
    build_outline_lines(spec, "", 1, &mut outline);
    if outline.len() > OUTLINE_MAX_LINES {
        let extra = outline.len().saturating_sub(OUTLINE_MAX_LINES);
        outline.truncate(OUTLINE_MAX_LINES);
        outline.push(format!("- ... and {extra} more"));
    }

    let mut section = format!(
        "## The current spec (on {branch})\n\n\
         {item_count} item{}, {live_reqs} live requirement{}, {stories_count} user stor{}, \
         {values_count} named value{} and {dep_reqs} deprecated requirement{}, in `{SPEC_DIR}/`. \
         Read the files themselves; this is their outline:\n\n{}",
        if item_count == 1 { "" } else { "s" },
        if live_reqs == 1 { "" } else { "s" },
        if stories_count == 1 { "y" } else { "ies" },
        if values_count == 1 { "" } else { "s" },
        if dep_reqs == 1 { "" } else { "s" },
        indent_block(&outline.join("\n"))
    );

    if !spec.problems.is_empty() {
        let prob_lines: Vec<String> = spec
            .problems
            .iter()
            .map(|p| format!("- {}: {}", p.file, p.message))
            .collect();
        section.push_str(&format!(
            "\n\n### Validation problems found by Atlas (fix all of these)\n\n{}",
            prob_lines.join("\n")
        ));
    }

    (item_count, live_reqs, section)
}

fn format_local_specs_nexus_section(local_specs: Option<&LocalSpecsCatalogue>) -> String {
    let mut text = format!(
        "## Canonical spec nexus (`madsbuch/specs`)\n\n\
         - Upstream nexus repository: {SPEC_NEXUS_REPO_URL}\n\
         - Canonical JSON Schema `$schema` URL: `{SPEC_SCHEMA_URL}`\n\
         - Canonical format guide URL: `{SPEC_LLMS_URL}`"
    );

    if let Some(cat) = local_specs {
        text.push_str(&format!(
            "\n- Local `specs` nexus checkout available on disk at: `{}`\n  \
             Import or check shared parts from this repository's root with:\n  \
             `node {}/scripts/import.mjs <part>` and `node {}/scripts/import.mjs --check`",
            cat.repo_dir.display(),
            cat.repo_dir.display(),
            cat.repo_dir.display()
        ));
        if !cat.skills.is_empty() {
            text.push_str("\n\nDomain spec skills available in the local `specs` nexus (read the matching `SKILL.md` when working on that kind of project, e.g. games):\n");
            for sk in &cat.skills {
                text.push_str(&format!(
                    "- **`{sk}`**: `{}/skills/{sk}/SKILL.md`\n",
                    cat.repo_dir.display()
                ));
            }
        }
        if !cat.parts.is_empty() {
            text.push_str("\n\nAvailable shared parts in the local `specs` nexus (only import a shared part if the user asked for it or the repository already uses it):\n");
            for p in &cat.parts {
                text.push_str(&format!(
                    "- **`{}`** ({}, `.spec/{}`): {}\n",
                    p.shared_id, p.title, p.folder, p.summary
                ));
            }
        }
    }
    text.trim_end().to_string()
}

// Spec: charter.SPC-2, charter.SPC-9, charter.SPC-17, charter.SPC-18, AGT-5
pub fn prepare_spec_agent_task(
    workspace: &Path,
    repo_name: &str,
    branch: &str,
    current: Option<&BuiltSpec>,
    kind: &str,
) -> AtlasResult<PreparedSpecAgentTask> {
    let (staging_dir, llms_path, schema_path) = prompts_staging_dir()?;
    let slug = sanitize_slug(repo_name);
    let local_specs = discover_local_specs_catalogue(workspace);
    let nexus_section = format_local_specs_nexus_section(local_specs.as_ref());

    if kind == "consistency" {
        let brief_file = staging_dir.join(format!("{slug}-spec-consistency.md"));
        let (_, _, current_section) = match current {
            Some(sp) => format_current_spec_section(sp, branch),
            None => (
                0,
                0,
                format!("## The spec to check (on {branch})\n\nNo `.spec` folder found yet."),
            ),
        };
        let problems_count = current.map_or(0, |s| s.problems.len());

        let full_doc = format!(
            "# Check that the spec of {repo_name} agrees with itself\n\n\
             Check that the `{SPEC_DIR}/` folder at the root of `{repo_name}` (on `{branch}`) agrees with itself.\n\n\
             Parts of a spec are written and changed one at a time, often from different points of view, \
             so two of them can come to disagree without anyone noticing. Follow **\"Checking that a spec agrees with itself\"** \
             in the format guide below step by step.\n\n\
             {nexus_section}\n\n\
             {current_section}\n\n\
             ## What to do\n\n\
             1. Read every file in `{SPEC_DIR}/` (deprecated entries included), changing only `{SPEC_DIR}/` (no application code).\n\
             2. Fix any schema, reference, version-history, or shared-import validation problems listed above first.\n\
             3. Bring `dependsOn` and `related` pointers up to date so every pair of entries that depends or touches is linked, `dependsOn` has no cycles or live-to-deprecated links, and stale links are removed.\n\
             4. Check every linked pair, every named value usage, and every story's `requirements` for duplicates, values stated twice instead of named once, live entries depending on deprecated entries, or text contradicting its history.\n\
             5. Fix what has one unambiguous answer (bumping `version` + `history` with `reason` whenever meaning changes; never deleting entries). Do NOT silently settle genuine contradictions — report both IDs and what deciding either way changes.\n\
             6. Validate every `{SPEC_DIR}/**/*.json` file against `{}` and end with a plain report (what you read, linked, fixed, and left for a person to decide, noting that it is a careful reading and not a proof).\n\n\
             ---\n\n\
             {EMBEDDED_SPEC_LLMS_TXT}",
            schema_path.display()
        );
        fs::write(&brief_file, &full_doc)?;

        let pty_prompt = format!(
            "Check that the `.spec/` specification of `{repo_name}` (on branch `{branch}`) agrees with itself{prob_note}.\n\n\
             1. Read the complete standalone consistency-check briefing, `.spec` format guide, current outline, and JSON Schema prepared on disk at:\n   \
                `{}`\n   \
                (local schema: `{}`, format guide: `{}`, upstream nexus: {SPEC_NEXUS_REPO_URL}).\n\
             2. Read every `.json` item in `.spec/` (deprecated entries included). Change only `.spec/` — no code.\n\
             3. Fix any validation problems, bring `dependsOn` and `related` pointers up to date, deduplicate repeated constants into named values, never delete entries (deprecate with `reason` or bump `version` + `history`), and do NOT settle contradictions silently — report them for a human decision.\n\
             4. Verify every `.spec/**/*.json` file fits `{}` and summarize what you read, linked, fixed, and found as a careful reading (not a proof).",
            brief_file.display(),
            schema_path.display(),
            llms_path.display(),
            schema_path.display(),
            prob_note = if problems_count > 0 {
                format!(" and fix the {problems_count} validation problem(s) Atlas detected")
            } else {
                String::new()
            }
        );

        return Ok(PreparedSpecAgentTask {
            title: "Check .spec consistency".to_string(),
            prompt: pty_prompt,
            brief_path: brief_file.to_string_lossy().into_owned(),
        });
    }

    // Default `"write"`: initialize a new `.spec/` or improve/repair an existing `.spec/`.
    let has_spec = current.is_some();
    let problems_count = current.map_or(0, |s| s.problems.len());
    let title = if !has_spec {
        "Initialize .spec".to_string()
    } else if problems_count > 0 {
        format!(
            "Fix .spec ({problems_count} problem{})",
            if problems_count == 1 { "" } else { "s" }
        )
    } else {
        "Improve .spec".to_string()
    };

    let brief_file = staging_dir.join(format!(
        "{slug}-{}.md",
        if has_spec {
            "improve-spec"
        } else {
            "init-spec"
        }
    ));

    let task_heading = if has_spec {
        format!("Improve the spec of `{repo_name}`: the `{SPEC_DIR}/` folder at its root (on `{branch}`).")
    } else {
        format!("Set up a spec for `{repo_name}`: write a `{SPEC_DIR}/` folder at its root (on `{branch}`).")
    };

    let step3 = if has_spec {
        format!(
            "Edit `{SPEC_DIR}/`. Keep what is right, fix every validation problem and anything out of date, and fill in what is missing. \
             Keep the IDs of existing items, stories, requirements and values; give new entries IDs no other entry in the spec has or ever had. \
             Never delete what is no longer wanted: deprecate it with `deprecation.reason` (and no date), and bump `version` + `history` whenever a requirement's meaning changes."
        )
    } else {
        format!(
            "Write `{SPEC_DIR}/index.json` first (`\"$schema\": \"{SPEC_SCHEMA_URL}\"`, `title`, one-line `summary`, concise `description`), \
             then one `.json` file per part of the product (`stories`, testable `requirements` with unique prefixed IDs like `APP-1`, and typed `values` for shared constants/colors/limits)."
        )
    };

    let current_block = match current {
        Some(sp) => {
            let (_, _, sec) = format_current_spec_section(sp, branch);
            format!("\n\n{sec}")
        }
        None => String::new(),
    };

    let full_doc = format!(
        "# {title} — {repo_name}\n\n\
         {task_heading}\n\n\
         A spec says what the work is meant to be and do, in a form people and agents can read, review and compare: \
         one JSON file per part of the work, all validating against `{SPEC_SCHEMA_URL}`, with stories (user stories or experiential intents), \
         versioned requirements, acyclic `dependsOn` links, typed named values (including `palette`), and media `figures` / `\"layout\": \"board\"` mood or storyboards.\n\n\
         {nexus_section}{current_block}\n\n\
         ## Steps\n\n\
         1. Inspect the repository: its README and docs, its files (code, scripts, assets, scores), any tests, and its configuration. If a domain skill in `specs/skills/` fits (such as `specs-for-games`), read its `SKILL.md` too.\n\
         2. Decide which case applies:\n   \
            - **The repository already has content or code**: specify what the work is and does today, grounded in its real files and tests. Where docs and implementation disagree or behavior looks accidental, record how it behaves and flag the discrepancy clearly.\n   \
            - **The repository is new or nearly empty**: write what it is meant to be and do from its README and brief; ask about genuinely undecided choices rather than guessing.\n\
         3. {step3}\n\
         4. Cite live requirement IDs in text-based source files (code, tests, shaders, dialogue scripts, scores) where comment syntax exists using standalone `Spec: <ID>` comments (e.g. `// Spec: RET-1, RET-2` or `-- Spec: RET-1`), without inventing artificial unit tests for non-software works, while keeping all file paths out of `.spec/`.\n\
         5. Check every file in `{SPEC_DIR}/` against the JSON Schema at `{}`: valid JSON, no unknown keys, unique IDs across all stories/requirements/values/identified figures, valid `dependsOn`/`related`/`replacedBy`/story `requirements` references with no `dependsOn` cycles or live-to-deprecated dependencies, matching `version` and `history` lengths, existing `figures` assets, and unedited `imports` trees.\n\n\
         ---\n\n\
         {EMBEDDED_SPEC_LLMS_TXT}",
        schema_path.display()
    );
    fs::write(&brief_file, &full_doc)?;

    let local_specs_hint = match &local_specs {
        Some(cat) => {
            let names: Vec<&str> = cat.parts.iter().map(|p| p.shared_id.as_str()).collect();
            let skills_note = if cat.skills.is_empty() {
                String::new()
            } else {
                format!("; domain skills: {}", cat.skills.join(", "))
            };
            format!(
                "\n   - Local `specs` nexus repo on disk: `{}` (shared parts via `node {}/scripts/import.mjs <part>`: {}{skills_note}).",
                cat.repo_dir.display(),
                cat.repo_dir.display(),
                if names.is_empty() {
                    "none".to_string()
                } else {
                    names.join(", ")
                }
            )
        }
        None => String::new(),
    };

    let problems_hint = match current {
        Some(sp) if !sp.problems.is_empty() => {
            let preview: Vec<String> = sp
                .problems
                .iter()
                .take(5)
                .map(|p| format!("   - {}: {}", p.file, p.message))
                .collect();
            let more = if sp.problems.len() > 5 {
                format!(
                    "\n   - ...and {} more in the briefing file.",
                    sp.problems.len().saturating_sub(5)
                )
            } else {
                String::new()
            };
            format!(
                "\n\nAtlas detected {} validation problem(s) in `.spec/` that must be fixed:\n{}{}",
                sp.problems.len(),
                preview.join("\n"),
                more
            )
        }
        _ => String::new(),
    };

    let pty_prompt = format!(
        "{task_heading}\n\n\
         1. **Read the complete standalone `.spec` briefing and schema first** (written locally by Atlas so you have the entire `madsbuch/specs` format specification, example item, outline, and JSON Schema offline):\n   \
            - Task brief + full `spec-llms.txt` format guide: `{}`\n   \
            - Canonical JSON Schema (`$schema`: `{SPEC_SCHEMA_URL}`): `{}`\n   \
            - Upstream spec nexus: {SPEC_NEXUS_REPO_URL}{local_specs_hint}{problems_hint}\n\
         2. Explore `{repo_name}`'s README, code, and tests, then {} `{SPEC_DIR}/` (`index.json` plus focused part `.json` files) following \"Write little\" and every rule in `{}` (unique IDs across stories/requirements/values, no `status`/`code`/`questions`, version `history` with `reason` on meaning changes, `deprecation` with `reason` and no `date` instead of deleting).\n\
         3. Add standalone `Spec: <ID>` citation comments in text-based source files (code, tests, scripts, scores) that satisfy each live requirement, and validate every `{SPEC_DIR}/**/*.json` file against `{}` with zero duplicate IDs, dependency cycles, or broken references.",
        brief_file.display(),
        schema_path.display(),
        if has_spec { "update and reconcile" } else { "author" },
        brief_file.display(),
        schema_path.display(),
    );

    Ok(PreparedSpecAgentTask {
        title,
        prompt: pty_prompt,
        brief_path: brief_file.to_string_lossy().into_owned(),
    })
}

fn indent_block(text: &str) -> String {
    text.trim_end()
        .split('\n')
        .map(|line| {
            if line.is_empty() {
                String::new()
            } else {
                format!("    {line}")
            }
        })
        .collect::<Vec<_>>()
        .join("\n")
}

// Spec: charter.RWK-5, charter.RWK-6, charter.SPC-18, SRW-5, AGT-5
pub fn generate_rework_handover(
    repo_name: &str,
    branch: &str,
    diff: &SpecDiffPayload,
    files: &[ChangedDraftFile],
    note: &str,
    reconcile: &[ToReconcileEntry],
) -> String {
    let file_by_id: HashMap<&str, &ChangedDraftFile> =
        files.iter().map(|f| (f.id.as_str(), f)).collect();

    let change_sections: Vec<String> = diff
        .items
        .iter()
        .filter_map(|item| {
            let f = file_by_id.get(item.id.as_str())?;
            Some(format_item_change_section(item, &f.path))
        })
        .collect();

    let affected_reqs: Vec<String> = diff
        .items
        .iter()
        .flat_map(|item| {
            item.requirements.iter().filter_map(|r| {
                let Some(after) = &r.after else {
                    return None;
                };
                let bumped = matches!(r.version, Some(VersionChange::Bumped { .. }));
                if r.kind == "added" || bumped || after.deprecation.is_some() {
                    Some(r.id.clone())
                } else {
                    None
                }
            })
        })
        .collect();

    let affected_vals: Vec<String> = diff
        .items
        .iter()
        .flat_map(|item| {
            item.values
                .iter()
                .filter(|v| v.after.is_some())
                .map(|v| v.id.clone())
        })
        .collect();

    let files_block = files
        .iter()
        .map(|f| {
            let tag = if f.is_new { " (new)" } else { "" };
            format!("### `{}`{tag}\n\n{}", f.path, indent_block(&f.text))
        })
        .collect::<Vec<_>>()
        .join("\n\n");

    let reconcile_list = if reconcile.is_empty() {
        String::new()
    } else {
        let lines = reconcile
            .iter()
            .map(|e| {
                let subject = if e.kind == "part" {
                    let key_name = if e.key.is_empty() {
                        "index"
                    } else {
                        e.key.as_str()
                    };
                    format!("the part {} (`{key_name}`)", e.label)
                } else {
                    e.label.clone()
                };
                format!(
                    "- {subject}: \"{}\" Related to {}.",
                    e.text,
                    e.because.join(", ")
                )
            })
            .collect::<Vec<_>>()
            .join("\n");
        format!("These are related to what changed and were not changed themselves:\n\n{lines}\n\n")
    };

    let format_ref = match prompts_staging_dir() {
        Ok((_, llms_path, schema_path)) => format!(
            "`{}` and `{}` (upstream nexus: `{SPEC_LLMS_URL}`)",
            llms_path.display(),
            schema_path.display()
        ),
        Err(_) => format!("`{SPEC_LLMS_URL}` and `{SPEC_SCHEMA_URL}`"),
    };

    let mut sections = vec![
        format!(
            "Update the spec of {repo_name} (`{SPEC_DIR}/` on {branch}), and bring the code and tests in line with it."
        ),
        format!("## What changed\n\n{}", change_sections.join("\n\n")),
    ];

    if !note.trim().is_empty() {
        sections.push(format!("## Also\n\n{}", note.trim()));
    }

    sections.push(format!(
        "## The files\n\nWrite each of these `.spec` files:\n\n{files_block}"
    ));

    sections.push(format!(
        "## Reconcile & implement\n\n{reconcile_list}\
         1. Write the `.spec` files above and reconcile related and unlinked entries in `{SPEC_DIR}/` following {format_ref} (report any contradiction instead of settling it silently).\n\
         2. Implement the changes{req_clause}{val_clause} and cite live requirement ids with `Spec: <id>` on its own comment line.",
        req_clause = if affected_reqs.is_empty() {
            String::new()
        } else {
            format!(" for requirements {}", affected_reqs.join(", "))
        },
        val_clause = if affected_vals.is_empty() {
            String::new()
        } else {
            format!(" and named values {}", affected_vals.join(", "))
        },
    ));

    let full_handover = format!("{}\n", sections.join("\n\n"));

    if full_handover.len() > INLINE_PTY_MAX_BYTES {
        if let Ok((dir, llms_path, schema_path)) = prompts_staging_dir() {
            let handover_path = dir.join(format!("{}-spec-rework.md", sanitize_slug(repo_name)));
            if fs::write(&handover_path, &full_handover).is_ok() {
                let changed_paths: Vec<&str> = files.iter().map(|f| f.path.as_str()).collect();
                return format!(
                    "Update the `.spec/` of `{repo_name}` (on `{branch}`) from the drafted rework and bring the code and tests in line with it.\n\n\
                     1. Read the complete rework handover (containing what changed and why, the exact new JSON contents for {}, and entries to reconcile) at:\n   \
                        `{}`\n   \
                        (format guide: `{}`, JSON Schema: `{}`, upstream nexus: {SPEC_NEXUS_REPO_URL}).\n\
                     2. Write the updated `.spec` files, reconcile related entries in `{SPEC_DIR}/` (reporting contradictions rather than settling them), implement the code and test updates, and cite live requirement IDs on standalone `Spec: <id>` comment lines.\n",
                    changed_paths.join(", "),
                    handover_path.display(),
                    llms_path.display(),
                    schema_path.display()
                );
            }
        }
    }

    full_handover
}

fn format_item_change_section(item: &ItemChange, path: &str) -> String {
    let mut lines = Vec::new();
    if item.kind != "added" {
        for f in &item.fields {
            let b = f
                .before
                .as_deref()
                .map(|s| format!("\"{s}\""))
                .unwrap_or_else(|| "none".to_string());
            let a = f
                .after
                .as_deref()
                .map(|s| format!("\"{s}\""))
                .unwrap_or_else(|| "none".to_string());
            lines.push(format!("- {}: {b} to {a}.", f.field));
        }
    }
    for s in &item.stories {
        lines.push(format_story_line(s));
    }
    for r in &item.requirements {
        lines.push(format_req_line(r));
    }
    for v in &item.values {
        lines.push(format_val_line(v));
    }
    let kind_label = if item.kind == "added" {
        "new item"
    } else {
        "changed"
    };
    let body = if lines.is_empty() {
        "- See the file below.".to_string()
    } else {
        lines.join("\n")
    };
    format!("### {} (`{path}`): {kind_label}\n\n{body}", item.title)
}

fn format_req_line(change: &RequirementChange) -> String {
    let Some(after) = &change.after else {
        return format!("- {}: deleted.", change.id);
    };
    let level = after.effective_level();
    let Some(before) = &change.before else {
        return format!("- {}: new ({level}). \"{}\"", change.id, after.text);
    };
    if let Some(dep) = &after.deprecation {
        if before.deprecation.is_none() {
            let rep = dep
                .replaced_by
                .as_ref()
                .filter(|r| !r.is_empty())
                .map(|r| format!(" Replaced by {}.", r.join(", ")))
                .unwrap_or_default();
            return format!("- {}: deprecated. Why: {}{rep}", change.id, dep.reason);
        }
    }
    let mut parts = Vec::new();
    let mut why_note = String::new();
    let mut wording_note = String::new();
    if let Some(ver) = &change.version {
        match ver {
            VersionChange::Bumped { from, to, reason } => {
                parts.push(format!("version {from} to {to}"));
                if let Some(r) = reason {
                    why_note = format!(" Why: {r}");
                }
            }
            VersionChange::Same { .. } => {
                wording_note = " A wording fix: what it means is the same.".to_string();
            }
        }
    }
    if before.text != after.text {
        parts.push(format!("was \"{}\", now \"{}\"", before.text, after.text));
    }
    if before.effective_level() != level {
        parts.push(format!("{} to {level}", before.effective_level()));
    }
    if parts.is_empty() {
        parts.push("updated pointers".to_string());
    }
    format!(
        "- {}: {}.{}{}",
        change.id,
        parts.join("; "),
        why_note,
        wording_note
    )
}

fn format_story_line(change: &StoryChange) -> String {
    let Some(after) = &change.after else {
        return format!("- {}: user story deleted.", change.id);
    };
    let Some(before) = &change.before else {
        return format!("- {}: new user story. \"{}\"", change.id, after.sentence());
    };
    if let Some(dep) = &after.deprecation {
        if before.deprecation.is_none() {
            return format!(
                "- {}: user story deprecated. Why: {}",
                change.id, dep.reason
            );
        }
    }
    format!(
        "- {}: user story was \"{}\", now \"{}\".",
        change.id,
        before.sentence(),
        after.sentence()
    )
}

fn format_val_line(change: &ValueChange) -> String {
    let Some(after) = &change.after else {
        return format!("- {}: value deleted.", change.id);
    };
    let Some(before) = &change.before else {
        return format!(
            "- {}: new {} value, {}.",
            change.id,
            after.value_type,
            after.display_text()
        );
    };
    if let Some(dep) = &after.deprecation {
        if before.deprecation.is_none() {
            return format!("- {}: value deprecated. Why: {}", change.id, dep.reason);
        }
    }
    let why = change
        .reason
        .as_ref()
        .map(|r| format!(" Why: {r}"))
        .unwrap_or_default();
    format!(
        "- {}: was {}, now {}.{why}",
        change.id,
        before.display_text(),
        after.display_text()
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::spec::{build_spec, RawSpecFile};

    // Spec: charter.SPC-2, charter.SPC-9, charter.SPC-17, charter.SPC-18, AGT-5
    #[test]
    fn writes_self_contained_spec_and_consistency_briefings_from_specs_nexus() {
        let tmp = tempfile::tempdir().unwrap();
        let specs_dir = tmp.path().join("specs");
        fs::create_dir_all(specs_dir.join(".spec/charter")).unwrap();
        fs::create_dir_all(specs_dir.join("scripts")).unwrap();
        fs::write(specs_dir.join("scripts/import.mjs"), "// stub").unwrap();
        fs::write(
            specs_dir.join(".spec/charter/index.json"),
            r#"{"title":"Charter","summary":"Shared spec system.","shared":{"id":"charter"}}"#,
        )
        .unwrap();

        let carnet_dir = tmp.path().join("carnet");
        fs::create_dir_all(&carnet_dir).unwrap();

        // 1. New repository without `.spec` (`Initialize .spec`)
        let init_task =
            prepare_spec_agent_task(&carnet_dir, "carnet", "main", None, "write").unwrap();
        assert_eq!(init_task.title, "Initialize .spec");
        assert!(init_task.prompt.contains(&init_task.brief_path));
        assert!(init_task.prompt.contains(SPEC_SCHEMA_URL));
        assert!(init_task.prompt.contains("charter"));
        let brief_text = fs::read_to_string(&init_task.brief_path).unwrap();
        assert!(brief_text.contains("## Write little"));
        assert!(brief_text.contains("## The schema"));
        assert!(brief_text.contains("\"additionalProperties\": false"));

        // 2. Existing `.spec` with validation problems (`Fix .spec` + `Check .spec consistency`)
        let broken = build_spec(
            vec![
                RawSpecFile {
                    path: "index.json".to_string(),
                    text: Some(r#"{"title":"Carnet"}"#.to_string()),
                    data_url: None,
                },
                RawSpecFile {
                    path: "notes.json".to_string(),
                    text: Some(
                        r##"{"title":"Notes","related":["#MISSING-1"],"requirements":[{"id":"N-1","text":"Keep notes."}]}"##
                            .to_string(),
                    ),
                    data_url: None,
                },
            ],
            &HashMap::new(),
        );
        let fix_task =
            prepare_spec_agent_task(&carnet_dir, "carnet", "main", Some(&broken), "write").unwrap();
        assert!(fix_task.title.starts_with("Fix .spec"));
        assert!(fix_task.prompt.contains("#MISSING-1"));
        let fix_brief = fs::read_to_string(&fix_task.brief_path).unwrap();
        assert!(fix_brief.contains("## The current spec (on main)"));
        assert!(fix_brief.contains("- notes: Notes (1 requirement)"));

        let cons_task =
            prepare_spec_agent_task(&carnet_dir, "carnet", "main", Some(&broken), "consistency")
                .unwrap();
        assert_eq!(cons_task.title, "Check .spec consistency");
        let cons_brief = fs::read_to_string(&cons_task.brief_path).unwrap();
        assert!(cons_brief.contains("## Checking that a spec agrees with itself"));
        assert!(cons_brief.contains("careful reading and not a proof"));
    }
}
