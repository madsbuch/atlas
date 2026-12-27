// Rework handover instructions dispatched directly into an in-app CLI agent
// session when handing over a drafted `.spec` rework.
// Spec: SRW-5, AGT-5

use crate::spec::{ChangedDraftFile, SPEC_DIR};
use crate::spec_diff::{
    ItemChange, RequirementChange, SpecDiffPayload, StoryChange, ToReconcileEntry, ValueChange,
    VersionChange,
};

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

// Spec: SRW-5, AGT-5
pub fn generate_rework_handover(
    repo_name: &str,
    branch: &str,
    diff: &SpecDiffPayload,
    files: &[ChangedDraftFile],
    note: &str,
    reconcile: &[ToReconcileEntry],
) -> String {
    let file_by_id: std::collections::HashMap<&str, &ChangedDraftFile> =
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
        "## Reconcile & implement\n\n{reconcile_list}1. Write the `.spec` files above and reconcile related entries in `{SPEC_DIR}/` (read `spec-llms.txt` / `schema/spec.schema.json` if present).\n2. Implement the changes{req_clause}{val_clause} and cite live requirement ids with `Spec: <id>` on its own comment line.",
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

    format!("{}\n", sections.join("\n\n"))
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
