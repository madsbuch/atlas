// Semantic `.spec` comparison and post-change reconciliation list.
// Matches items, stories, requirements, values and identified figures by id,
// highlights promises taken away (`weakened`), tracks requirement moves across
// parts, and lists related or dependent untouched entries that need reconciliation.
// Spec: charter.CHG-1, charter.CHG-2, charter.CHG-3, charter.CHG-4, charter.CHG-5, charter.CHG-6, charter.SPC-28, charter.SPC-29, SRW-5

use std::collections::{BTreeMap, BTreeSet, HashMap};

use serde::{Deserialize, Serialize};

use crate::diff::{inline_diff, InlinePart};
use crate::spec::{
    is_node_deprecated, BuiltNode, BuiltSpec, SpecFigure, SpecItem, SpecRequirement, SpecStory,
    SpecValue,
};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FieldChange {
    pub field: String,
    pub before: Option<String>,
    pub after: Option<String>,
    pub inline: Option<Vec<InlinePart>>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "lowercase")]
pub enum VersionChange {
    Bumped {
        from: u32,
        to: u32,
        reason: Option<String>,
    },
    Same {
        at: u32,
    },
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RequirementMove {
    pub from: Option<String>,
    pub to: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RequirementChange {
    pub id: String,
    pub kind: String,
    pub before: Option<SpecRequirement>,
    pub after: Option<SpecRequirement>,
    pub inline_text: Option<Vec<InlinePart>>,
    pub weakened: Option<String>,
    pub version: Option<VersionChange>,
    pub moved: Option<RequirementMove>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StoryChange {
    pub id: String,
    pub kind: String,
    pub before: Option<SpecStory>,
    pub after: Option<SpecStory>,
    pub inline_text: Option<Vec<InlinePart>>,
    pub weakened: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ValueChange {
    pub id: String,
    pub kind: String,
    pub before: Option<SpecValue>,
    pub after: Option<SpecValue>,
    pub reason: Option<String>,
    pub unexplained: bool,
    pub weakened: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FigureChange {
    pub id: Option<String>,
    pub src: String,
    pub kind: String,
    pub before: Option<SpecFigure>,
    pub after: Option<SpecFigure>,
    pub weakened: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ItemChange {
    pub id: String,
    pub title: String,
    pub file: Option<String>,
    pub kind: String,
    pub moved_from: Option<String>,
    pub weakened: Option<String>,
    pub fields: Vec<FieldChange>,
    pub stories: Vec<StoryChange>,
    pub requirements: Vec<RequirementChange>,
    pub values: Vec<ValueChange>,
    pub figures: Vec<FigureChange>,
    pub unchanged_requirements: Vec<SpecRequirement>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct KindCounts {
    pub added: usize,
    pub changed: usize,
    pub moved: usize,
    pub removed: usize,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SpecDiffCounts {
    pub items: KindCounts,
    pub requirements: KindCounts,
    pub stories: KindCounts,
    pub values: KindCounts,
    pub weakened: usize,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WeakenedNotice {
    pub item_id: String,
    pub item_title: String,
    pub entry_id: Option<String>,
    pub message: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SpecDiffPayload {
    pub base_label: String,
    pub target_label: String,
    pub items: Vec<ItemChange>,
    pub counts: SpecDiffCounts,
    pub weakened_notices: Vec<WeakenedNotice>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ToReconcileEntry {
    pub key: String,
    pub kind: String,
    pub label: String,
    pub node_id: String,
    pub text: String,
    pub because: Vec<String>,
}

fn level_rank(level: &str) -> u8 {
    match level {
        "may" => 0,
        "should" => 1,
        _ => 2,
    }
}

fn version_change(before: &SpecRequirement, after: &SpecRequirement) -> Option<VersionChange> {
    let from = before.effective_version();
    let to = after.effective_version();
    if to != from {
        let reason = after
            .history
            .as_ref()
            .and_then(|h| h.iter().find(|e| e.version == from))
            .map(|e| e.reason.clone());
        return Some(VersionChange::Bumped { from, to, reason });
    }
    let changed = before.text != after.text || before.effective_level() != after.effective_level();
    if changed {
        Some(VersionChange::Same { at: to })
    } else {
        None
    }
}

fn history_broken(before: &SpecRequirement, after: &SpecRequirement) -> Option<String> {
    let from = before.effective_version();
    let to = after.effective_version();
    if to < from {
        return Some(format!("Its version went back from {from} to {to}."));
    }
    let old_hist = before.history.as_deref().unwrap_or(&[]);
    let cur_hist = after.history.as_deref().unwrap_or(&[]);
    for (idx, earlier) in old_hist.iter().enumerate() {
        if cur_hist.get(idx) != Some(earlier) {
            return Some("The record of its earlier versions was changed or deleted.".to_string());
        }
    }
    if to == from {
        return None;
    }
    let Some(left) = cur_hist.iter().find(|e| e.version == from) else {
        return Some(format!(
            "It is at version {to} without a record of version {from} and why it changed."
        ));
    };
    let left_level = left.level.as_deref().unwrap_or("must");
    if left.text != before.text || left_level != before.effective_level() {
        return Some(format!(
            "Its history doesn't record version {from} as it was."
        ));
    }
    None
}

fn requirement_weakened(
    before: Option<&SpecRequirement>,
    after: Option<&SpecRequirement>,
    before_item_dep: bool,
    after_item_dep: bool,
) -> Option<String> {
    let b = before?;
    let was_dep = before_item_dep || b.deprecation.is_some();
    let Some(a) = after else {
        return Some(if was_dep {
            "A deprecated requirement is deleted. Keep it: it is the record of what was dropped and why.".to_string()
        } else {
            format!(
                "A {} requirement is deleted. Deprecate it instead, with the reason, so the record stays.",
                b.effective_level()
            )
        });
    };
    if let Some(broken) = history_broken(b, a) {
        return Some(broken);
    }
    let is_dep = after_item_dep || a.deprecation.is_some();
    if is_dep && !was_dep {
        return Some(match &a.deprecation {
            Some(d) => format!("Deprecated: {}", d.reason),
            None => "Deprecated with its part.".to_string(),
        });
    }
    if level_rank(a.effective_level()) < level_rank(b.effective_level()) {
        return Some(format!(
            "Lowered from {} to {}.",
            b.effective_level(),
            a.effective_level()
        ));
    }
    None
}

fn story_weakened(
    before: Option<&SpecStory>,
    after: Option<&SpecStory>,
    before_item_dep: bool,
    after_item_dep: bool,
) -> Option<String> {
    let b = before?;
    let was_dep = before_item_dep || b.deprecation.is_some();
    let Some(a) = after else {
        return Some(
            "A story is deleted. Deprecate it instead, with the reason, so the record stays."
                .to_string(),
        );
    };
    let is_dep = after_item_dep || a.deprecation.is_some();
    if is_dep && !was_dep {
        return Some(match &a.deprecation {
            Some(d) => format!("Deprecated: {}", d.reason),
            None => "Deprecated with its part.".to_string(),
        });
    }
    None
}

fn value_weakened(
    before: Option<&SpecValue>,
    after: Option<&SpecValue>,
    before_item_dep: bool,
    after_item_dep: bool,
) -> Option<String> {
    let b = before?;
    let was_dep = before_item_dep || b.deprecation.is_some();
    let Some(a) = after else {
        return Some(
            "A named value is deleted. Deprecate it instead, with the reason, so the record stays."
                .to_string(),
        );
    };
    let is_dep = after_item_dep || a.deprecation.is_some();
    if is_dep && !was_dep {
        return Some(match &a.deprecation {
            Some(d) => format!("Deprecated: {}", d.reason),
            None => "Deprecated with its part.".to_string(),
        });
    }
    None
}

fn figure_weakened(
    before: Option<&SpecFigure>,
    after: Option<&SpecFigure>,
    before_item_dep: bool,
    after_item_dep: bool,
) -> Option<String> {
    let b = before?;
    let was_dep = before_item_dep || b.deprecation.is_some();
    let Some(a) = after else {
        if b.id.is_some() || b.deprecation.is_some() {
            return Some(
                "A figure is deleted. Deprecate it instead, with the reason, so the record stays."
                    .to_string(),
            );
        }
        return None;
    };
    let is_dep = after_item_dep || a.deprecation.is_some();
    if is_dep && !was_dep {
        return Some(match &a.deprecation {
            Some(d) => format!("Deprecated: {}", d.reason),
            None => "Deprecated with its part.".to_string(),
        });
    }
    None
}

fn outline_order(spec: &BuiltSpec) -> Vec<String> {
    let mut order = Vec::new();
    visit_outline(spec, "", &mut order);
    order
}

fn visit_outline(spec: &BuiltSpec, id: &str, out: &mut Vec<String>) {
    let Some(node) = spec.nodes.get(id) else {
        return;
    };
    if node.file.is_some() {
        out.push(id.to_string());
    }
    for child in &node.children {
        visit_outline(spec, child, out);
    }
}

// Spec: charter.CHG-1, charter.CHG-2, charter.CHG-3, charter.CHG-4, charter.CHG-5
pub fn diff_specs(
    before: Option<&BuiltSpec>,
    after: Option<&BuiltSpec>,
    base_label: &str,
    target_label: &str,
) -> SpecDiffPayload {
    let empty = empty_spec();
    let old = before.unwrap_or(&empty);
    let new = after.unwrap_or(&empty);

    // Detect moved items when an item disappeared in `old` and an identical item appeared in `new`.
    let old_ids: BTreeSet<String> = outline_order(old).into_iter().collect();
    let new_order = outline_order(new);
    let new_ids: BTreeSet<String> = new_order.iter().cloned().collect();

    let mut moved_to_from: HashMap<String, String> = HashMap::new();
    let mut moved_old_consumed: BTreeSet<String> = BTreeSet::new();
    for added_id in new_ids.difference(&old_ids) {
        let Some(added_item) = new.nodes.get(added_id).and_then(|n| n.item.as_ref()) else {
            continue;
        };
        for removed_id in old_ids.difference(&new_ids) {
            if moved_old_consumed.contains(removed_id) {
                continue;
            }
            let Some(removed_item) = old.nodes.get(removed_id).and_then(|n| n.item.as_ref()) else {
                continue;
            };
            if added_item == removed_item {
                moved_to_from.insert(added_id.clone(), removed_id.clone());
                moved_old_consumed.insert(removed_id.clone());
                break;
            }
        }
    }

    // Track requirement locations across the whole spec to detect cross-item moves.
    let old_req_owner: HashMap<String, (String, SpecRequirement)> = old.requirements.clone();
    let new_req_owner: HashMap<String, (String, SpecRequirement)> = new.requirements.clone();

    // Build combined outline order: new outline with removed old items interleaved.
    let mut combined_ids: Vec<(String, Option<String>)> = Vec::new();
    let mut seen_old: BTreeSet<String> = moved_old_consumed.clone();
    for nid in &new_order {
        if let Some(prev_id) = moved_to_from.get(nid) {
            combined_ids.push((nid.clone(), Some(prev_id.clone())));
        } else {
            seen_old.insert(nid.clone());
            combined_ids.push((nid.clone(), None));
        }
    }
    for oid in outline_order(old) {
        if !seen_old.contains(&oid) {
            combined_ids.push((oid, None));
        }
    }

    let mut items = Vec::new();
    let mut counts = SpecDiffCounts::default();
    let mut weakened_notices = Vec::new();
    let mut moved_reqs_counted: BTreeSet<String> = BTreeSet::new();

    for (id, moved_from) in combined_ids {
        let old_lookup_id = moved_from.as_deref().unwrap_or(id.as_str());
        let old_node = old.nodes.get(old_lookup_id).filter(|n| n.file.is_some());
        let new_node = new.nodes.get(&id).filter(|n| n.file.is_some());

        let Some(change) = compare_item_nodes(
            &id,
            moved_from,
            old_node,
            new_node,
            &old_req_owner,
            &new_req_owner,
        ) else {
            continue;
        };

        match change.kind.as_str() {
            "added" => counts.items.added = counts.items.added.saturating_add(1),
            "removed" => counts.items.removed = counts.items.removed.saturating_add(1),
            "moved" => counts.items.moved = counts.items.moved.saturating_add(1),
            _ => counts.items.changed = counts.items.changed.saturating_add(1),
        }

        if let Some(w) = &change.weakened {
            counts.weakened = counts.weakened.saturating_add(1);
            weakened_notices.push(WeakenedNotice {
                item_id: change.id.clone(),
                item_title: change.title.clone(),
                entry_id: None,
                message: w.clone(),
            });
        }

        for sc in &change.stories {
            match sc.kind.as_str() {
                "added" => counts.stories.added = counts.stories.added.saturating_add(1),
                "removed" => counts.stories.removed = counts.stories.removed.saturating_add(1),
                _ => counts.stories.changed = counts.stories.changed.saturating_add(1),
            }
            if let Some(w) = &sc.weakened {
                counts.weakened = counts.weakened.saturating_add(1);
                weakened_notices.push(WeakenedNotice {
                    item_id: change.id.clone(),
                    item_title: change.title.clone(),
                    entry_id: Some(sc.id.clone()),
                    message: w.clone(),
                });
            }
        }

        for vc in &change.values {
            match vc.kind.as_str() {
                "added" => counts.values.added = counts.values.added.saturating_add(1),
                "removed" => counts.values.removed = counts.values.removed.saturating_add(1),
                _ => counts.values.changed = counts.values.changed.saturating_add(1),
            }
            if let Some(w) = &vc.weakened {
                counts.weakened = counts.weakened.saturating_add(1);
                weakened_notices.push(WeakenedNotice {
                    item_id: change.id.clone(),
                    item_title: change.title.clone(),
                    entry_id: Some(vc.id.clone()),
                    message: w.clone(),
                });
            }
        }

        for fc in &change.figures {
            if let Some(w) = &fc.weakened {
                counts.weakened = counts.weakened.saturating_add(1);
                weakened_notices.push(WeakenedNotice {
                    item_id: change.id.clone(),
                    item_title: change.title.clone(),
                    entry_id: fc.id.clone(),
                    message: w.clone(),
                });
            }
        }

        for rc in &change.requirements {
            if rc.moved.is_some() {
                if moved_reqs_counted.insert(rc.id.clone()) {
                    counts.requirements.moved = counts.requirements.moved.saturating_add(1);
                }
            } else {
                match rc.kind.as_str() {
                    "added" => {
                        counts.requirements.added = counts.requirements.added.saturating_add(1)
                    }
                    "removed" => {
                        counts.requirements.removed = counts.requirements.removed.saturating_add(1)
                    }
                    _ => {
                        counts.requirements.changed = counts.requirements.changed.saturating_add(1)
                    }
                }
            }
            if let Some(w) = &rc.weakened {
                counts.weakened = counts.weakened.saturating_add(1);
                weakened_notices.push(WeakenedNotice {
                    item_id: change.id.clone(),
                    item_title: change.title.clone(),
                    entry_id: Some(rc.id.clone()),
                    message: w.clone(),
                });
            }
        }

        items.push(change);
    }

    SpecDiffPayload {
        base_label: base_label.to_string(),
        target_label: target_label.to_string(),
        items,
        counts,
        weakened_notices,
    }
}

fn empty_spec() -> BuiltSpec {
    BuiltSpec {
        nodes: BTreeMap::new(),
        requirements: HashMap::new(),
        stories: HashMap::new(),
        values: HashMap::new(),
        figures: HashMap::new(),
        relations: BTreeMap::new(),
        dependencies: BTreeMap::new(),
        assets: BTreeMap::new(),
        problems: Vec::new(),
    }
}

fn compare_item_nodes(
    id: &str,
    moved_from: Option<String>,
    old_node: Option<&BuiltNode>,
    new_node: Option<&BuiltNode>,
    old_req_owner: &HashMap<String, (String, SpecRequirement)>,
    new_req_owner: &HashMap<String, (String, SpecRequirement)>,
) -> Option<ItemChange> {
    let old_item = old_node.and_then(|n| n.item.as_ref());
    let new_item = new_node.and_then(|n| n.item.as_ref());

    let title = new_node
        .or(old_node)
        .map(|n| n.title.clone())
        .unwrap_or_else(|| id.to_string());
    let file = new_node
        .and_then(|n| n.file.clone())
        .or_else(|| old_node.and_then(|n| n.file.clone()));

    let kind = match (old_node, new_node, &moved_from) {
        (None, Some(_), _) => "added",
        (Some(_), None, _) => "removed",
        (Some(_), Some(_), Some(_)) => "moved",
        (Some(_), Some(_), None) => "changed",
        (None, None, _) => return None,
    };

    let old_item_dep = old_item.is_some_and(|i| i.deprecation.is_some());
    let new_item_dep = new_item.is_some_and(|i| i.deprecation.is_some());

    let item_weakened = match (old_item, new_item) {
        (Some(_), None) => Some(
            "An item was deleted from .spec. Deprecate the item instead, with the reason, so the record stays."
                .to_string(),
        ),
        (Some(_), Some(ni)) if !old_item_dep && new_item_dep => ni
            .deprecation
            .as_ref()
            .map(|d| format!("Deprecated: {}", d.reason)),
        _ => None,
    };

    let mut fields = Vec::new();
    if let (Some(oi), Some(ni)) = (old_item, new_item) {
        push_field_change(&mut fields, "title", Some(&oi.title), Some(&ni.title));
        push_field_change(
            &mut fields,
            "summary",
            oi.summary.as_deref(),
            ni.summary.as_deref(),
        );
        push_field_change(
            &mut fields,
            "description",
            oi.description.as_deref(),
            ni.description.as_deref(),
        );
        let old_layout = oi.layout.as_deref().unwrap_or("document");
        let new_layout = ni.layout.as_deref().unwrap_or("document");
        if old_layout != new_layout {
            push_field_change(&mut fields, "layout", Some(old_layout), Some(new_layout));
        }
        let old_deps = oi.depends_on.as_ref().map(|d| d.join(", "));
        let new_deps = ni.depends_on.as_ref().map(|d| d.join(", "));
        push_field_change(
            &mut fields,
            "dependsOn",
            old_deps.as_deref(),
            new_deps.as_deref(),
        );
        let old_dep_reason = oi.deprecation.as_ref().map(|d| d.reason.as_str());
        let new_dep_reason = ni.deprecation.as_ref().map(|d| d.reason.as_str());
        push_field_change(&mut fields, "deprecation", old_dep_reason, new_dep_reason);
    }

    let stories = diff_stories(old_item, new_item, old_item_dep, new_item_dep);
    let values = diff_values(old_item, new_item, old_item_dep, new_item_dep);
    let figures = diff_figures(old_item, new_item, old_item_dep, new_item_dep);
    let (requirements, unchanged_requirements) = diff_requirements(
        id,
        moved_from.as_deref(),
        old_item,
        new_item,
        old_item_dep,
        new_item_dep,
        old_req_owner,
        new_req_owner,
    );

    if kind == "changed"
        && fields.is_empty()
        && stories.is_empty()
        && requirements.is_empty()
        && values.is_empty()
        && figures.is_empty()
        && item_weakened.is_none()
    {
        return None;
    }

    Some(ItemChange {
        id: id.to_string(),
        title,
        file,
        kind: kind.to_string(),
        moved_from,
        weakened: item_weakened,
        fields,
        stories,
        requirements,
        values,
        figures,
        unchanged_requirements,
    })
}

fn push_field_change(
    out: &mut Vec<FieldChange>,
    field: &str,
    before: Option<&str>,
    after: Option<&str>,
) {
    if before == after {
        return;
    }
    let inline = match (before, after) {
        (Some(b), Some(a)) => inline_diff(b, a),
        _ => None,
    };
    out.push(FieldChange {
        field: field.to_string(),
        before: before.map(str::to_string),
        after: after.map(str::to_string),
        inline,
    });
}

fn diff_stories(
    old_item: Option<&SpecItem>,
    new_item: Option<&SpecItem>,
    old_dep: bool,
    new_dep: bool,
) -> Vec<StoryChange> {
    let old_list = old_item.and_then(|i| i.stories.as_deref()).unwrap_or(&[]);
    let new_list = new_item.and_then(|i| i.stories.as_deref()).unwrap_or(&[]);
    let old_map: HashMap<&str, &SpecStory> = old_list.iter().map(|s| (s.id.as_str(), s)).collect();

    let mut out = Vec::new();
    let mut seen = BTreeSet::new();

    for ns in new_list {
        seen.insert(ns.id.as_str());
        if let Some(&os) = old_map.get(ns.id.as_str()) {
            if os == ns && old_dep == new_dep {
                continue;
            }
            let inline_text = inline_diff(&os.sentence(), &ns.sentence());
            let weakened = story_weakened(Some(os), Some(ns), old_dep, new_dep);
            if os != ns || weakened.is_some() {
                out.push(StoryChange {
                    id: ns.id.clone(),
                    kind: "changed".to_string(),
                    before: Some(os.clone()),
                    after: Some(ns.clone()),
                    inline_text,
                    weakened,
                });
            }
        } else {
            out.push(StoryChange {
                id: ns.id.clone(),
                kind: "added".to_string(),
                before: None,
                after: Some(ns.clone()),
                inline_text: None,
                weakened: None,
            });
        }
    }

    for os in old_list {
        if !seen.contains(os.id.as_str()) {
            out.push(StoryChange {
                id: os.id.clone(),
                kind: "removed".to_string(),
                before: Some(os.clone()),
                after: None,
                inline_text: None,
                weakened: story_weakened(Some(os), None, old_dep, new_dep),
            });
        }
    }
    out
}

fn diff_values(
    old_item: Option<&SpecItem>,
    new_item: Option<&SpecItem>,
    old_dep: bool,
    new_dep: bool,
) -> Vec<ValueChange> {
    let old_list = old_item.and_then(|i| i.values.as_deref()).unwrap_or(&[]);
    let new_list = new_item.and_then(|i| i.values.as_deref()).unwrap_or(&[]);
    let old_map: HashMap<&str, &SpecValue> = old_list.iter().map(|v| (v.id.as_str(), v)).collect();

    let mut out = Vec::new();
    let mut seen = BTreeSet::new();

    for nv in new_list {
        seen.insert(nv.id.as_str());
        if let Some(&ov) = old_map.get(nv.id.as_str()) {
            let weakened = value_weakened(Some(ov), Some(nv), old_dep, new_dep);
            if ov == nv && weakened.is_none() {
                continue;
            }
            let core_changed =
                ov.value_type != nv.value_type || ov.value != nv.value || ov.dark != nv.dark;
            let old_hist_len = ov.history.as_ref().map_or(0, Vec::len);
            let new_hist = nv.history.as_deref().unwrap_or(&[]);
            let reason = if core_changed && new_hist.len() > old_hist_len {
                new_hist.last().map(|h| h.reason.clone())
            } else {
                None
            };
            let unexplained = core_changed && reason.is_none();
            out.push(ValueChange {
                id: nv.id.clone(),
                kind: "changed".to_string(),
                before: Some(ov.clone()),
                after: Some(nv.clone()),
                reason,
                unexplained,
                weakened,
            });
        } else {
            out.push(ValueChange {
                id: nv.id.clone(),
                kind: "added".to_string(),
                before: None,
                after: Some(nv.clone()),
                reason: None,
                unexplained: false,
                weakened: None,
            });
        }
    }

    for ov in old_list {
        if !seen.contains(ov.id.as_str()) {
            out.push(ValueChange {
                id: ov.id.clone(),
                kind: "removed".to_string(),
                before: Some(ov.clone()),
                after: None,
                reason: None,
                unexplained: false,
                weakened: value_weakened(Some(ov), None, old_dep, new_dep),
            });
        }
    }

    out
}

fn figure_match_key(fig: &SpecFigure) -> String {
    match &fig.id {
        Some(fid) => format!("#{fid}"),
        None => format!("src:{}", fig.src),
    }
}

fn diff_figures(
    old_item: Option<&SpecItem>,
    new_item: Option<&SpecItem>,
    old_dep: bool,
    new_dep: bool,
) -> Vec<FigureChange> {
    let old_list = old_item.and_then(|i| i.figures.as_deref()).unwrap_or(&[]);
    let new_list = new_item.and_then(|i| i.figures.as_deref()).unwrap_or(&[]);
    let old_map: HashMap<String, &SpecFigure> =
        old_list.iter().map(|f| (figure_match_key(f), f)).collect();

    let mut out = Vec::new();
    let mut seen = BTreeSet::new();
    for nf in new_list {
        let key = figure_match_key(nf);
        seen.insert(key.clone());
        if let Some(&of) = old_map.get(&key) {
            let weakened = figure_weakened(Some(of), Some(nf), old_dep, new_dep);
            if of != nf || weakened.is_some() {
                out.push(FigureChange {
                    id: nf.id.clone(),
                    src: nf.src.clone(),
                    kind: "changed".to_string(),
                    before: Some(of.clone()),
                    after: Some(nf.clone()),
                    weakened,
                });
            }
        } else {
            out.push(FigureChange {
                id: nf.id.clone(),
                src: nf.src.clone(),
                kind: "added".to_string(),
                before: None,
                after: Some(nf.clone()),
                weakened: None,
            });
        }
    }
    for of in old_list {
        let key = figure_match_key(of);
        if !seen.contains(&key) {
            out.push(FigureChange {
                id: of.id.clone(),
                src: of.src.clone(),
                kind: "removed".to_string(),
                before: Some(of.clone()),
                after: None,
                weakened: figure_weakened(Some(of), None, old_dep, new_dep),
            });
        }
    }
    out
}

#[allow(clippy::too_many_arguments)]
fn diff_requirements(
    item_id: &str,
    moved_from: Option<&str>,
    old_item: Option<&SpecItem>,
    new_item: Option<&SpecItem>,
    old_dep: bool,
    new_dep: bool,
    old_req_owner: &HashMap<String, (String, SpecRequirement)>,
    new_req_owner: &HashMap<String, (String, SpecRequirement)>,
) -> (Vec<RequirementChange>, Vec<SpecRequirement>) {
    let old_list = old_item
        .and_then(|i| i.requirements.as_deref())
        .unwrap_or(&[]);
    let new_list = new_item
        .and_then(|i| i.requirements.as_deref())
        .unwrap_or(&[]);
    let old_map: HashMap<&str, &SpecRequirement> =
        old_list.iter().map(|r| (r.id.as_str(), r)).collect();

    let mut changes = Vec::new();
    let mut unchanged = Vec::new();
    let mut seen = BTreeSet::new();
    let effective_old_id = moved_from.unwrap_or(item_id);

    for nr in new_list {
        seen.insert(nr.id.as_str());
        if let Some(&or) = old_map.get(nr.id.as_str()) {
            let weakened = requirement_weakened(Some(or), Some(nr), old_dep, new_dep);
            let ver = version_change(or, nr);
            let same_meaning_and_meta = or.text == nr.text
                && or.effective_level() == nr.effective_level()
                && or.effective_version() == nr.effective_version()
                && or.deprecation == nr.deprecation
                && or.depends_on == nr.depends_on
                && or.related == nr.related
                && weakened.is_none();
            if same_meaning_and_meta {
                unchanged.push(nr.clone());
            } else {
                let inline_text = if or.text != nr.text {
                    inline_diff(&or.text, &nr.text)
                } else {
                    None
                };
                changes.push(RequirementChange {
                    id: nr.id.clone(),
                    kind: "changed".to_string(),
                    before: Some(or.clone()),
                    after: Some(nr.clone()),
                    inline_text,
                    weakened,
                    version: ver,
                    moved: None,
                });
            }
        } else if let Some((prev_owner, prev_req)) = old_req_owner.get(&nr.id) {
            let moved = if prev_owner != effective_old_id {
                Some(RequirementMove {
                    from: Some(prev_owner.clone()),
                    to: None,
                })
            } else {
                None
            };
            let weakened = requirement_weakened(Some(prev_req), Some(nr), false, new_dep);
            let ver = version_change(prev_req, nr);
            let inline_text = if prev_req.text != nr.text {
                inline_diff(&prev_req.text, &nr.text)
            } else {
                None
            };
            let kind = if prev_req == nr && weakened.is_none() {
                "added"
            } else {
                "changed"
            };
            changes.push(RequirementChange {
                id: nr.id.clone(),
                kind: kind.to_string(),
                before: Some(prev_req.clone()),
                after: Some(nr.clone()),
                inline_text,
                weakened,
                version: ver,
                moved,
            });
        } else {
            changes.push(RequirementChange {
                id: nr.id.clone(),
                kind: "added".to_string(),
                before: None,
                after: Some(nr.clone()),
                inline_text: None,
                weakened: None,
                version: None,
                moved: None,
            });
        }
    }

    for or in old_list {
        if !seen.contains(or.id.as_str()) {
            if let Some((next_owner, _next_req)) = new_req_owner.get(&or.id) {
                if next_owner != item_id {
                    // Moved to another item: not deleted, so not flagged as weakened.
                    changes.push(RequirementChange {
                        id: or.id.clone(),
                        kind: "removed".to_string(),
                        before: Some(or.clone()),
                        after: None,
                        inline_text: None,
                        weakened: None,
                        version: None,
                        moved: Some(RequirementMove {
                            from: None,
                            to: Some(next_owner.clone()),
                        }),
                    });
                    continue;
                }
            }
            changes.push(RequirementChange {
                id: or.id.clone(),
                kind: "removed".to_string(),
                before: Some(or.clone()),
                after: None,
                inline_text: None,
                weakened: requirement_weakened(Some(or), None, old_dep, new_dep),
                version: None,
                moved: None,
            });
        }
    }

    (changes, unchanged)
}

// Spec: charter.CHG-6, charter.RWK-6, charter.SPC-28, SRW-5
pub fn to_reconcile(
    diff: &SpecDiffPayload,
    before: Option<&BuiltSpec>,
    after: &BuiltSpec,
) -> Vec<ToReconcileEntry> {
    let mut touched: HashMap<String, String> = HashMap::new();
    for item in &diff.items {
        if item.kind != "changed" || !item.fields.is_empty() || !item.figures.is_empty() {
            touched.insert(item.id.clone(), item.title.clone());
        }
        for s in &item.stories {
            touched.insert(format!("#{}", s.id), s.id.clone());
        }
        for r in &item.requirements {
            touched.insert(format!("#{}", r.id), r.id.clone());
        }
        for v in &item.values {
            touched.insert(format!("#{}", v.id), v.id.clone());
        }
        for f in &item.figures {
            if let Some(fid) = &f.id {
                touched.insert(format!("#{fid}"), fid.clone());
            }
        }
    }

    let mut found: BTreeMap<String, ToReconcileEntry> = BTreeMap::new();
    for (key, changed_name) in &touched {
        let mut neighbors: BTreeSet<String> = BTreeSet::new();
        if let Some(list) = after.relations.get(key) {
            neighbors.extend(list.iter().cloned());
        }
        if let Some(list) = after.dependencies.get(key) {
            neighbors.extend(list.iter().cloned());
        }
        if let Some(old) = before {
            if let Some(list) = old.relations.get(key) {
                neighbors.extend(list.iter().cloned());
            }
            if let Some(list) = old.dependencies.get(key) {
                neighbors.extend(list.iter().cloned());
            }
        }
        for other in neighbors {
            if touched.contains_key(&other) {
                continue;
            }
            if let Some(existing) = found.get_mut(&other) {
                if !existing.because.contains(changed_name) {
                    existing.because.push(changed_name.clone());
                }
                continue;
            }
            if let Some(entry) = describe_live_entry(after, &other, changed_name) {
                found.insert(other, entry);
            }
        }
    }

    let mut out: Vec<ToReconcileEntry> = found.into_values().collect();
    for e in &mut out {
        e.because.sort();
    }
    out
}

fn describe_live_entry(
    spec: &BuiltSpec,
    key: &str,
    because_first: &str,
) -> Option<ToReconcileEntry> {
    if let Some(id) = key.strip_prefix('#') {
        if let Some((node_id, req)) = spec.requirements.get(id) {
            if is_node_deprecated(&spec.nodes, node_id) || req.deprecation.is_some() {
                return None;
            }
            return Some(ToReconcileEntry {
                key: key.to_string(),
                kind: "requirement".to_string(),
                label: req.id.clone(),
                node_id: node_id.clone(),
                text: req.text.clone(),
                because: vec![because_first.to_string()],
            });
        }
        if let Some((node_id, story)) = spec.stories.get(id) {
            if is_node_deprecated(&spec.nodes, node_id) || story.deprecation.is_some() {
                return None;
            }
            return Some(ToReconcileEntry {
                key: key.to_string(),
                kind: "story".to_string(),
                label: story.id.clone(),
                node_id: node_id.clone(),
                text: story.sentence(),
                because: vec![because_first.to_string()],
            });
        }
        if let Some((node_id, val)) = spec.values.get(id) {
            if is_node_deprecated(&spec.nodes, node_id) || val.deprecation.is_some() {
                return None;
            }
            return Some(ToReconcileEntry {
                key: key.to_string(),
                kind: "value".to_string(),
                label: val.id.clone(),
                node_id: node_id.clone(),
                text: val.display_text(),
                because: vec![because_first.to_string()],
            });
        }
        if let Some((node_id, fig)) = spec.figures.get(id) {
            if is_node_deprecated(&spec.nodes, node_id) || fig.deprecation.is_some() {
                return None;
            }
            return Some(ToReconcileEntry {
                key: key.to_string(),
                kind: "figure".to_string(),
                label: id.to_string(),
                node_id: node_id.clone(),
                text: fig.caption.clone().unwrap_or_else(|| fig.src.clone()),
                because: vec![because_first.to_string()],
            });
        }
        return None;
    }

    let node = spec.nodes.get(key)?;
    if is_node_deprecated(&spec.nodes, key) {
        return None;
    }
    let text = node
        .item
        .as_ref()
        .and_then(|i| i.summary.clone())
        .unwrap_or_else(|| node.title.clone());
    Some(ToReconcileEntry {
        key: key.to_string(),
        kind: "part".to_string(),
        label: node.title.clone(),
        node_id: node.id.clone(),
        text,
        because: vec![because_first.to_string()],
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::spec::{build_spec, RawSpecFile};
    use std::collections::HashMap;

    // Spec: charter.CHG-1, charter.CHG-2, charter.CHG-3, charter.CHG-4, charter.CHG-5, charter.CHG-6
    #[test]
    fn detects_deleted_lowered_version_bumped_moved_and_dependent_reconcile() {
        let base_a = RawSpecFile {
            path: "a.json".to_string(),
            text: Some(
                r##"{"title":"Part A","requirements":[{"id":"A-1","text":"Must retry 3 times."},{"id":"A-2","text":"Must log errors.","dependsOn":["#A-1"]},{"id":"A-3","text":"Moves to B."}]}"##.to_string(),
            ),
            data_url: None,
        };
        let next_a = RawSpecFile {
            path: "a.json".to_string(),
            text: Some(
                r##"{"title":"Part A","requirements":[{"id":"A-1","text":"Must retry 5 times.","version":2,"history":[{"version":1,"text":"Must retry 3 times.","reason":"3 was too low."}]},{"id":"A-2","text":"Must log errors.","dependsOn":["#A-1"]}]}"##.to_string(),
            ),
            data_url: None,
        };
        let next_b = RawSpecFile {
            path: "b.json".to_string(),
            text: Some(
                r#"{"title":"Part B","requirements":[{"id":"A-3","text":"Moves to B."}]}"#
                    .to_string(),
            ),
            data_url: None,
        };

        let s_old = build_spec(vec![base_a], &HashMap::new());
        let s_new = build_spec(vec![next_a, next_b], &HashMap::new());
        let diff = diff_specs(Some(&s_old), Some(&s_new), "HEAD", "Working tree");

        assert_eq!(diff.counts.requirements.moved, 1);
        let rec = to_reconcile(&diff, Some(&s_old), &s_new);
        assert!(rec.iter().any(|e| e.label == "A-2" && e.because.contains(&"A-1".to_string())));
    }
}
