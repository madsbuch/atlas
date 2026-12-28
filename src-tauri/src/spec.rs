// `.spec` parser, schema/reference/dependency/history/shared-import validator,
// outline builder, media asset loader, and working-tree / Git-ref loader.
// Ported from Better GitHub (`src/lib/spec.ts`) and kept in lockstep with
// `madsbuch/specs` so local workspaces get complete Charter checks and media.
// Spec: charter.SPC-1, charter.SPC-2, charter.SPC-3, charter.SPC-4, charter.SPC-12, charter.SPC-13, charter.SPC-14, charter.SPC-19, charter.SPC-20, charter.SPC-21, charter.SPC-22, charter.SPC-23, charter.SPC-26, charter.SPC-8, charter.SPC-25, charter.SPC-11, charter.SPC-15, charter.SPC-16, charter.SPC-24, charter.SPC-27, charter.SPC-28, charter.SPC-29, charter.SPC-7, charter.RWK-1, SRW-5

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::fs;
use std::path::Path;

use base64::Engine;
use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use walkdir::WalkDir;

use crate::error::{AtlasError, AtlasResult};
use crate::git_cmd::{is_git_repo, run_git};

pub const SPEC_DIR: &str = ".spec";
pub const SPEC_SCHEMA_URL: &str =
    "https://raw.githubusercontent.com/madsbuch/specs/main/schema/spec.schema.json";

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SpecDeprecation {
    pub reason: String,
    #[serde(rename = "replacedBy", skip_serializing_if = "Option::is_none")]
    pub replaced_by: Option<Vec<String>>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SpecRequirementVersion {
    pub version: u32,
    pub text: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub level: Option<String>,
    pub reason: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub date: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SpecRequirement {
    pub id: String,
    pub text: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub level: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub version: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub history: Option<Vec<SpecRequirementVersion>>,
    #[serde(rename = "dependsOn", skip_serializing_if = "Option::is_none")]
    pub depends_on: Option<Vec<String>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub related: Option<Vec<String>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub deprecation: Option<SpecDeprecation>,
}

impl SpecRequirement {
    pub fn effective_version(&self) -> u32 {
        self.version.unwrap_or(1)
    }

    pub fn effective_level(&self) -> &str {
        self.level.as_deref().unwrap_or("must")
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SpecStory {
    pub id: String,
    #[serde(rename = "as", skip_serializing_if = "Option::is_none")]
    pub as_who: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub want: Option<String>,
    #[serde(rename = "soThat", skip_serializing_if = "Option::is_none")]
    pub so_that: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub requirements: Option<Vec<String>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub related: Option<Vec<String>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub deprecation: Option<SpecDeprecation>,
}

impl SpecStory {
    pub fn sentence(&self) -> String {
        if let Some(direct) = &self.text {
            return direct.clone();
        }
        let who = self.as_who.as_deref().unwrap_or("");
        let want = self.want.as_deref().unwrap_or("");
        match &self.so_that {
            Some(why) => format!("As {who}, I want {want}, so that {why}."),
            None => format!("As {who}, I want {want}."),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SpecValueChange {
    pub value: Value,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub dark: Option<Value>,
    pub reason: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub date: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SpecValue {
    pub id: String,
    #[serde(rename = "type")]
    pub value_type: String,
    pub value: Value,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub dark: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub unit: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub related: Option<Vec<String>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub deprecation: Option<SpecDeprecation>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub history: Option<Vec<SpecValueChange>>,
}

impl SpecValue {
    pub fn display_text(&self) -> String {
        match &self.value {
            Value::Array(items) => items
                .iter()
                .filter_map(Value::as_str)
                .collect::<Vec<_>>()
                .join(", "),
            Value::String(s) => match &self.unit {
                Some(u) => format!("{s} {u}"),
                None => s.clone(),
            },
            Value::Number(n) => match &self.unit {
                Some(u) => format!("{n} {u}"),
                None => n.to_string(),
            },
            other => other.to_string(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SpecFigure {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub id: Option<String>,
    pub src: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub alt: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub caption: Option<String>,
    #[serde(rename = "dependsOn", skip_serializing_if = "Option::is_none")]
    pub depends_on: Option<Vec<String>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub related: Option<Vec<String>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub deprecation: Option<SpecDeprecation>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SpecShared {
    pub id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub logo: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(untagged)]
pub enum SpecGroundwork {
    Plain(String),
    Detailed {
        text: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        ways: Option<Vec<String>>,
    },
}

impl SpecGroundwork {
    pub fn text(&self) -> &str {
        match self {
            Self::Plain(t) => t,
            Self::Detailed { text, .. } => text,
        }
    }

    pub fn ways(&self) -> &[String] {
        match self {
            Self::Plain(_) => &[],
            Self::Detailed { ways, .. } => ways.as_deref().unwrap_or(&[]),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SpecImportValue {
    pub id: String,
    pub value: Value,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub dark: Option<Value>,
    pub reason: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SpecImportWaiver {
    #[serde(rename = "ref")]
    pub reference: String,
    pub reason: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SpecImport {
    pub id: String,
    pub at: String,
    pub from: String,
    pub commit: String,
    pub tree: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub order: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub values: Option<Vec<SpecImportValue>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub waived: Option<Vec<SpecImportWaiver>>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SpecItem {
    #[serde(rename = "$schema", skip_serializing_if = "Option::is_none")]
    pub schema: Option<String>,
    pub title: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub summary: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub deprecation: Option<SpecDeprecation>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub order: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub layout: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub stories: Option<Vec<SpecStory>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub requirements: Option<Vec<SpecRequirement>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub values: Option<Vec<SpecValue>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub figures: Option<Vec<SpecFigure>>,
    #[serde(rename = "dependsOn", skip_serializing_if = "Option::is_none")]
    pub depends_on: Option<Vec<String>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub related: Option<Vec<String>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub imports: Option<Vec<SpecImport>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub shared: Option<SpecShared>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub groundwork: Option<Vec<SpecGroundwork>>,
}

#[derive(Debug, Clone)]
pub struct RawSpecFile {
    /// Path relative to `.spec`, e.g. `"index.json"` or `"spec/diff.json"`.
    pub path: String,
    /// UTF-8 JSON text for `.json` items; `None` for non-JSON assets.
    pub text: Option<String>,
    /// Data URL for media assets (images, audio clips, video clips) when available.
    pub data_url: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SpecProblem {
    pub file: String,
    pub message: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SpecNodePayload {
    pub id: String,
    pub name: String,
    pub title: String,
    pub file: Option<String>,
    pub error: Option<String>,
    pub item: Option<SpecItem>,
    pub children: Vec<String>,
    pub parent: Option<String>,
    pub is_reworked: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SpecCountsPayload {
    pub items: usize,
    pub requirements: usize,
    pub deprecated: usize,
    pub stories: usize,
    pub values: usize,
    pub figures: usize,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LoadedSpecPayload {
    pub has_spec: bool,
    pub source: String,
    pub rework_active: bool,
    pub reworked_ids: Vec<String>,
    pub nodes: Vec<SpecNodePayload>,
    pub root_children_shared: Vec<String>,
    pub root_children_own: Vec<String>,
    pub relations: BTreeMap<String, Vec<String>>,
    pub assets: BTreeMap<String, String>,
    pub problems: Vec<SpecProblem>,
    pub counts: SpecCountsPayload,
}

#[derive(Debug, Clone)]
pub struct BuiltSpec {
    pub nodes: BTreeMap<String, BuiltNode>,
    pub requirements: HashMap<String, (String, SpecRequirement)>,
    pub stories: HashMap<String, (String, SpecStory)>,
    pub values: HashMap<String, (String, SpecValue)>,
    pub figures: HashMap<String, (String, SpecFigure)>,
    pub relations: BTreeMap<String, Vec<String>>,
    pub dependencies: BTreeMap<String, Vec<String>>,
    pub assets: BTreeMap<String, Option<String>>,
    pub problems: Vec<SpecProblem>,
}

#[derive(Debug, Clone)]
pub struct BuiltNode {
    pub id: String,
    pub name: String,
    pub title: String,
    pub file: Option<String>,
    pub error: Option<String>,
    pub item: Option<SpecItem>,
    pub parent: Option<String>,
    pub children: Vec<String>,
}

const LEGACY_CODE: &str =
    "`code` is no longer part of the format: a spec has no list of code references. Remove it.";
const LEGACY_QUESTIONS: &str = "`questions` is no longer part of the format: open questions belong with project planning, not in the spec. Remove them.";
const LEGACY_STATUS: &str = "`status` is no longer part of the format: what is in a spec is what the work is to do, and what was dropped has a `deprecation`. Remove it.";
const LEGACY_DEPRECATION_DATE: &str = "`date` is no longer part of a `deprecation`: when it was deprecated is in git, in the commit that added it. Remove it.";

fn check_allowed_keys(obj: &Map<String, Value>, allowed: &[&str], at: &str) -> Result<(), String> {
    for key in obj.keys() {
        if !allowed.contains(&key.as_str()) {
            let prefix = if at.is_empty() {
                String::new()
            } else {
                format!("{at}: ")
            };
            return Err(format!("{prefix}Unrecognized key \"{key}\"."));
        }
    }
    Ok(())
}

fn is_valid_entry_id(id: &str) -> bool {
    let mut chars = id.chars();
    let Some(first) = chars.next() else {
        return false;
    };
    if !first.is_ascii_alphanumeric() {
        return false;
    }
    chars.all(|c| c.is_ascii_alphanumeric() || c == '.' || c == '_' || c == '-')
}

fn is_valid_shared_id(id: &str) -> bool {
    if id.len() < 2 || id.len() > 31 {
        return false;
    }
    let mut chars = id.chars();
    let Some(first) = chars.next() else {
        return false;
    };
    if !first.is_ascii_lowercase() {
        return false;
    }
    chars.all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-')
}

fn is_valid_git_oid(oid: &str) -> bool {
    oid.len() == 40
        && oid
            .chars()
            .all(|c| c.is_ascii_hexdigit() && !c.is_ascii_uppercase())
}

fn is_valid_hex_color(hex: &str) -> bool {
    let Some(rest) = hex.strip_prefix('#') else {
        return false;
    };
    (rest.len() == 6 || rest.len() == 8) && rest.chars().all(|c| c.is_ascii_hexdigit())
}

// Spec: charter.SPC-15
fn validate_spec_value(val: &SpecValue, at: &str) -> Result<(), String> {
    if !is_valid_entry_id(&val.id) {
        return Err(format!("{at}.id: Invalid id \"{}\".", val.id));
    }
    match val.value_type.as_str() {
        "color" => {
            let Some(s) = val.value.as_str() else {
                return Err(format!("{at}.value: Color value must be a hex string."));
            };
            if !is_valid_hex_color(s) {
                return Err(format!("{at}.value: Invalid hex color \"{s}\"."));
            }
            if let Some(d_val) = &val.dark {
                let Some(d) = d_val.as_str() else {
                    return Err(format!("{at}.dark: Color dark value must be a hex string."));
                };
                if !is_valid_hex_color(d) {
                    return Err(format!("{at}.dark: Invalid dark hex color \"{d}\"."));
                }
            }
            if val.unit.is_some() {
                return Err(format!("{at}.unit: Color values do not take a unit."));
            }
        }
        "palette" => {
            let Some(arr) = val.value.as_array() else {
                return Err(format!(
                    "{at}.value: Palette value must be a non-empty array of hex colors."
                ));
            };
            if arr.is_empty() || arr.iter().any(|c| !c.as_str().is_some_and(is_valid_hex_color)) {
                return Err(format!(
                    "{at}.value: Palette value must be a non-empty array of valid hex colors."
                ));
            }
            if let Some(d_val) = &val.dark {
                let Some(d_arr) = d_val.as_array() else {
                    return Err(format!(
                        "{at}.dark: Palette dark value must be an array of hex colors."
                    ));
                };
                if d_arr.is_empty()
                    || d_arr
                        .iter()
                        .any(|c| !c.as_str().is_some_and(is_valid_hex_color))
                {
                    return Err(format!(
                        "{at}.dark: Palette dark value must contain valid hex colors."
                    ));
                }
            }
            if val.unit.is_some() {
                return Err(format!("{at}.unit: Palette values do not take a unit."));
            }
        }
        "dimension" => {
            let Some(s) = val.value.as_str() else {
                return Err(format!("{at}.value: Dimension value must be a string."));
            };
            let re = Regex::new(r"^-?\d+(?:\.\d+)?(?:px|rem|em|%|pt|dp|vw|vh)$")
                .map_err(|e| e.to_string())?;
            if !re.is_match(s) {
                return Err(format!("{at}.value: Invalid dimension \"{s}\"."));
            }
            if val.dark.is_some() || val.unit.is_some() {
                return Err(format!("{at}: Dimension values do not take dark or unit."));
            }
        }
        "duration" => {
            let Some(s) = val.value.as_str() else {
                return Err(format!("{at}.value: Duration value must be a string."));
            };
            let re = Regex::new(r"^\d+(?:\.\d+)?(?:ms|s|min|h|d)$").map_err(|e| e.to_string())?;
            if !re.is_match(s) {
                return Err(format!("{at}.value: Invalid duration \"{s}\"."));
            }
            if val.dark.is_some() || val.unit.is_some() {
                return Err(format!("{at}: Duration values do not take dark or unit."));
            }
        }
        "number" => {
            if !val.value.is_number() {
                return Err(format!("{at}.value: Number value must be a JSON number."));
            }
            if val.dark.is_some() {
                return Err(format!("{at}.dark: Number values do not take dark."));
            }
            if let Some(u) = &val.unit {
                if u.is_empty() {
                    return Err(format!("{at}.unit: Unit must not be empty."));
                }
            }
        }
        "text" => {
            if !val.value.is_string() {
                return Err(format!("{at}.value: Text value must be a string."));
            }
            if val.dark.is_some() || val.unit.is_some() {
                return Err(format!("{at}: Text values do not take dark or unit."));
            }
        }
        "font" => {
            let Some(s) = val.value.as_str() else {
                return Err(format!("{at}.value: Font value must be a string."));
            };
            if s.is_empty() {
                return Err(format!("{at}.value: Font value must not be empty."));
            }
            if val.dark.is_some() || val.unit.is_some() {
                return Err(format!("{at}: Font values do not take dark or unit."));
            }
        }
        "list" => {
            let Some(arr) = val.value.as_array() else {
                return Err(format!(
                    "{at}.value: List value must be an array of strings."
                ));
            };
            if arr.is_empty() || arr.iter().any(|v| v.as_str().map_or(true, str::is_empty)) {
                return Err(format!(
                    "{at}.value: List value must be a non-empty array of non-empty strings."
                ));
            }
            if val.dark.is_some() || val.unit.is_some() {
                return Err(format!("{at}: List values do not take dark or unit."));
            }
        }
        other => {
            return Err(format!("{at}.type: Unknown value type \"{other}\"."));
        }
    }
    Ok(())
}

// Spec: charter.SPC-1, charter.SPC-2, charter.SPC-3, charter.SPC-4, charter.SPC-12, charter.SPC-13, charter.SPC-14, charter.SPC-19, charter.SPC-20, charter.SPC-21, charter.SPC-22, charter.SPC-23, charter.SPC-26, charter.SPC-28, charter.SPC-29
pub fn parse_spec_item(raw_json: &str) -> Result<(SpecItem, Vec<String>), String> {
    let mut val: Value =
        serde_json::from_str(raw_json).map_err(|_| "The file isn't valid JSON.".to_string())?;
    let Some(obj) = val.as_object_mut() else {
        return Err("Spec item must be a JSON object.".to_string());
    };

    let mut notes = Vec::new();
    if obj.remove("code").is_some() {
        notes.push(LEGACY_CODE.to_string());
    }
    if obj.remove("questions").is_some() {
        notes.push(LEGACY_QUESTIONS.to_string());
    }

    let mut seen_status = false;
    let mut seen_date = false;
    let mut dropped_without_reason = Vec::new();

    strip_legacy_status_and_date(
        obj,
        "The item",
        &mut seen_status,
        &mut seen_date,
        &mut dropped_without_reason,
    );

    for (list_key, label) in [
        ("requirements", "Requirement"),
        ("stories", "Story"),
        ("values", "Value"),
        ("figures", "Figure"),
    ] {
        if let Some(Value::Array(entries)) = obj.get_mut(list_key) {
            for entry in entries {
                if let Some(entry_obj) = entry.as_object_mut() {
                    let entry_id = entry_obj
                        .get("id")
                        .or_else(|| entry_obj.get("src"))
                        .and_then(Value::as_str)
                        .unwrap_or("?")
                        .to_string();
                    strip_legacy_status_and_date(
                        entry_obj,
                        &format!("{label} {entry_id}"),
                        &mut seen_status,
                        &mut seen_date,
                        &mut dropped_without_reason,
                    );
                }
            }
        }
    }

    if seen_status {
        notes.push(LEGACY_STATUS.to_string());
    }
    if seen_date {
        notes.push(LEGACY_DEPRECATION_DATE.to_string());
    }
    for what in dropped_without_reason {
        notes.push(format!(
            "{what} was marked deprecated without saying why. Add \"deprecation\": {{ \"reason\": \"...\" }}."
        ));
    }

    validate_raw_item_object(obj)?;
    let item: SpecItem = serde_json::from_value(val).map_err(|err| err.to_string())?;
    validate_parsed_item(&item)?;
    Ok((item, notes))
}

fn strip_legacy_status_and_date(
    obj: &mut Map<String, Value>,
    what: &str,
    seen_status: &mut bool,
    seen_date: &mut bool,
    dropped: &mut Vec<String>,
) {
    if let Some(status_val) = obj.remove("status") {
        *seen_status = true;
        if status_val.as_str() == Some("deprecated") && !obj.contains_key("deprecation") {
            dropped.push(what.to_string());
        }
    }
    if let Some(Value::Object(dep_obj)) = obj.get_mut("deprecation") {
        if dep_obj.remove("date").is_some() {
            *seen_date = true;
        }
    }
}

fn validate_raw_item_object(obj: &Map<String, Value>) -> Result<(), String> {
    check_allowed_keys(
        obj,
        &[
            "$schema",
            "title",
            "summary",
            "deprecation",
            "order",
            "layout",
            "description",
            "stories",
            "requirements",
            "values",
            "figures",
            "dependsOn",
            "related",
            "imports",
            "shared",
            "groundwork",
        ],
        "",
    )?;
    if let Some(Value::Object(dep)) = obj.get("deprecation") {
        check_allowed_keys(dep, &["reason", "replacedBy"], "deprecation")?;
    }
    if let Some(Value::Object(shared)) = obj.get("shared") {
        check_allowed_keys(shared, &["id", "logo"], "shared")?;
    }
    if let Some(Value::Array(stories)) = obj.get("stories") {
        for (idx, story) in stories.iter().enumerate() {
            if let Some(s_obj) = story.as_object() {
                check_allowed_keys(
                    s_obj,
                    &[
                        "id",
                        "as",
                        "want",
                        "soThat",
                        "text",
                        "requirements",
                        "related",
                        "deprecation",
                    ],
                    &format!("stories.{idx}"),
                )?;
                let has_text = s_obj.contains_key("text");
                let has_user_story =
                    s_obj.contains_key("as") || s_obj.contains_key("want") || s_obj.contains_key("soThat");
                if has_text && has_user_story {
                    return Err(format!(
                        "stories.{idx}: A story must use either `text` (direct intent) or `as`/`want` (user story), not both."
                    ));
                }
                if !has_text && (!s_obj.contains_key("as") || !s_obj.contains_key("want")) {
                    return Err(format!(
                        "stories.{idx}: Story requires either `text` or both `as` and `want`."
                    ));
                }
                if let Some(Value::Object(dep)) = s_obj.get("deprecation") {
                    check_allowed_keys(
                        dep,
                        &["reason", "replacedBy"],
                        &format!("stories.{idx}.deprecation"),
                    )?;
                }
            }
        }
    }
    if let Some(Value::Array(reqs)) = obj.get("requirements") {
        for (idx, req) in reqs.iter().enumerate() {
            if let Some(r_obj) = req.as_object() {
                check_allowed_keys(
                    r_obj,
                    &[
                        "id",
                        "text",
                        "level",
                        "version",
                        "history",
                        "dependsOn",
                        "related",
                        "deprecation",
                    ],
                    &format!("requirements.{idx}"),
                )?;
                if let Some(Value::Object(dep)) = r_obj.get("deprecation") {
                    check_allowed_keys(
                        dep,
                        &["reason", "replacedBy"],
                        &format!("requirements.{idx}.deprecation"),
                    )?;
                }
                if let Some(Value::Array(hist)) = r_obj.get("history") {
                    for (h_idx, h_val) in hist.iter().enumerate() {
                        if let Some(h_obj) = h_val.as_object() {
                            check_allowed_keys(
                                h_obj,
                                &["version", "text", "level", "reason", "date"],
                                &format!("requirements.{idx}.history.{h_idx}"),
                            )?;
                        }
                    }
                }
            }
        }
    }
    if let Some(Value::Array(vals)) = obj.get("values") {
        for (idx, v_val) in vals.iter().enumerate() {
            if let Some(v_obj) = v_val.as_object() {
                check_allowed_keys(
                    v_obj,
                    &[
                        "id",
                        "type",
                        "value",
                        "dark",
                        "unit",
                        "description",
                        "related",
                        "deprecation",
                        "history",
                    ],
                    &format!("values.{idx}"),
                )?;
                if let Some(Value::Object(dep)) = v_obj.get("deprecation") {
                    check_allowed_keys(
                        dep,
                        &["reason", "replacedBy"],
                        &format!("values.{idx}.deprecation"),
                    )?;
                }
                if let Some(Value::Array(hist)) = v_obj.get("history") {
                    for (h_idx, h_val) in hist.iter().enumerate() {
                        if let Some(h_obj) = h_val.as_object() {
                            check_allowed_keys(
                                h_obj,
                                &["value", "dark", "reason", "date"],
                                &format!("values.{idx}.history.{h_idx}"),
                            )?;
                        }
                    }
                }
            }
        }
    }
    if let Some(Value::Array(figs)) = obj.get("figures") {
        for (idx, f_val) in figs.iter().enumerate() {
            if let Some(f_obj) = f_val.as_object() {
                check_allowed_keys(
                    f_obj,
                    &[
                        "id",
                        "src",
                        "alt",
                        "caption",
                        "dependsOn",
                        "related",
                        "deprecation",
                    ],
                    &format!("figures.{idx}"),
                )?;
                if let Some(Value::Object(dep)) = f_obj.get("deprecation") {
                    check_allowed_keys(
                        dep,
                        &["reason", "replacedBy"],
                        &format!("figures.{idx}.deprecation"),
                    )?;
                }
            }
        }
    }
    if let Some(Value::Array(imps)) = obj.get("imports") {
        for (idx, i_val) in imps.iter().enumerate() {
            if let Some(i_obj) = i_val.as_object() {
                check_allowed_keys(
                    i_obj,
                    &[
                        "id", "at", "from", "commit", "tree", "order", "values", "waived",
                    ],
                    &format!("imports.{idx}"),
                )?;
            }
        }
    }
    Ok(())
}

fn validate_parsed_item(item: &SpecItem) -> Result<(), String> {
    if item.title.is_empty() {
        return Err("title: Must not be empty.".to_string());
    }
    if let Some(layout) = &item.layout {
        if !matches!(layout.as_str(), "document" | "board") {
            return Err(format!(
                "layout: Invalid layout \"{layout}\" (expected \"document\" or \"board\")."
            ));
        }
    }
    if let Some(dep) = &item.deprecation {
        if dep.reason.is_empty() {
            return Err("deprecation.reason: Must not be empty.".to_string());
        }
    }
    if let Some(shared) = &item.shared {
        if !is_valid_shared_id(&shared.id) {
            return Err(format!("shared.id: Invalid shared id \"{}\".", shared.id));
        }
        if let Some(logo) = &shared.logo {
            if logo.is_empty() || logo.starts_with('/') {
                return Err("shared.logo: Must be a relative path from .spec.".to_string());
            }
        }
    }
    if let Some(gw) = &item.groundwork {
        if gw.is_empty() || gw.iter().any(|g| g.text().is_empty()) {
            return Err("groundwork: Must contain non-empty items.".to_string());
        }
    }
    for (idx, story) in item.stories.iter().flatten().enumerate() {
        if !is_valid_entry_id(&story.id) {
            return Err(format!("stories.{idx}.id: Invalid id \"{}\".", story.id));
        }
        if let Some(direct) = &story.text {
            if direct.is_empty() {
                return Err(format!("stories.{idx}.text: Must not be empty."));
            }
        } else {
            let as_ok = story.as_who.as_deref().is_some_and(|s| !s.is_empty());
            let want_ok = story.want.as_deref().is_some_and(|s| !s.is_empty());
            if !as_ok || !want_ok {
                return Err(format!("stories.{idx}: `as` and `want` must not be empty."));
            }
            if story.so_that.as_deref() == Some("") {
                return Err(format!("stories.{idx}.soThat: Must not be empty."));
            }
        }
        if let Some(dep) = &story.deprecation {
            if dep.reason.is_empty() {
                return Err(format!(
                    "stories.{idx}.deprecation.reason: Must not be empty."
                ));
            }
        }
    }
    for (idx, req) in item.requirements.iter().flatten().enumerate() {
        if !is_valid_entry_id(&req.id) {
            return Err(format!("requirements.{idx}.id: Invalid id \"{}\".", req.id));
        }
        if req.text.is_empty() {
            return Err(format!("requirements.{idx}.text: Must not be empty."));
        }
        if let Some(level) = &req.level {
            if !matches!(level.as_str(), "must" | "should" | "may") {
                return Err(format!(
                    "requirements.{idx}.level: Invalid level \"{level}\"."
                ));
            }
        }
        if req.version == Some(0) {
            return Err(format!("requirements.{idx}.version: Must be >= 1."));
        }
        if req
            .depends_on
            .iter()
            .flatten()
            .any(|r| r.trim().is_empty())
        {
            return Err(format!(
                "requirements.{idx}.dependsOn: References must not be empty."
            ));
        }
        if let Some(dep) = &req.deprecation {
            if dep.reason.is_empty() {
                return Err(format!(
                    "requirements.{idx}.deprecation.reason: Must not be empty."
                ));
            }
        }
        for (h_idx, earlier) in req.history.iter().flatten().enumerate() {
            if earlier.version == 0 || earlier.text.is_empty() || earlier.reason.is_empty() {
                return Err(format!(
                    "requirements.{idx}.history.{h_idx}: version >= 1, text and reason are required."
                ));
            }
            if let Some(level) = &earlier.level {
                if !matches!(level.as_str(), "must" | "should" | "may") {
                    return Err(format!(
                        "requirements.{idx}.history.{h_idx}.level: Invalid level \"{level}\"."
                    ));
                }
            }
        }
    }
    for (idx, val) in item.values.iter().flatten().enumerate() {
        validate_spec_value(val, &format!("values.{idx}"))?;
        if let Some(dep) = &val.deprecation {
            if dep.reason.is_empty() {
                return Err(format!(
                    "values.{idx}.deprecation.reason: Must not be empty."
                ));
            }
        }
    }
    for (idx, fig) in item.figures.iter().flatten().enumerate() {
        if let Some(fid) = &fig.id {
            if !is_valid_entry_id(fid) {
                return Err(format!("figures.{idx}.id: Invalid id \"{fid}\"."));
            }
        }
        if fig.src.is_empty() || fig.src.starts_with('/') {
            return Err(format!(
                "figures.{idx}.src: Must be relative to .spec without leading slash."
            ));
        }
        if fig
            .depends_on
            .iter()
            .flatten()
            .any(|r| r.trim().is_empty())
        {
            return Err(format!(
                "figures.{idx}.dependsOn: References must not be empty."
            ));
        }
        if let Some(dep) = &fig.deprecation {
            if dep.reason.is_empty() {
                return Err(format!(
                    "figures.{idx}.deprecation.reason: Must not be empty."
                ));
            }
        }
    }
    if item
        .depends_on
        .iter()
        .flatten()
        .any(|r| r.trim().is_empty())
    {
        return Err("dependsOn: References must not be empty.".to_string());
    }
    for (idx, imp) in item.imports.iter().flatten().enumerate() {
        if !is_valid_shared_id(&imp.id) {
            return Err(format!(
                "imports.{idx}.id: Invalid shared id \"{}\".",
                imp.id
            ));
        }
        if imp.at.is_empty()
            || imp.at.starts_with('/')
            || imp.at.starts_with('.')
            || imp.at.ends_with('/')
        {
            return Err(format!("imports.{idx}.at: Invalid folder \"{}\".", imp.at));
        }
        if imp.from.is_empty() || !is_valid_git_oid(&imp.commit) || !is_valid_git_oid(&imp.tree) {
            return Err(format!(
                "imports.{idx}: requires non-empty `from` and 40-hex `commit` and `tree`."
            ));
        }
    }
    Ok(())
}

pub fn split_spec_ref(reference: &str) -> (String, Option<String>, Option<u32>) {
    let Some((item_id, frag)) = reference.split_once('#') else {
        return (reference.to_string(), None, None);
    };
    if let Some((entity_id, ver_s)) = frag.rsplit_once('@') {
        if let Ok(ver) = ver_s.parse::<u32>() {
            return (item_id.to_string(), Some(entity_id.to_string()), Some(ver));
        }
    }
    (item_id.to_string(), Some(frag.to_string()), None)
}

#[derive(Debug, Clone)]
pub enum ResolvedTarget {
    Part(String),
    Requirement(String, SpecRequirement),
    Story(String, SpecStory),
    Value(String, SpecValue),
    Figure(String, SpecFigure),
}

impl ResolvedTarget {
    pub fn node_id(&self) -> &str {
        match self {
            Self::Part(n)
            | Self::Requirement(n, _)
            | Self::Story(n, _)
            | Self::Value(n, _)
            | Self::Figure(n, _) => n,
        }
    }

    pub fn spec_key(&self) -> String {
        match self {
            Self::Part(n) => n.clone(),
            Self::Requirement(_, r) => format!("#{}", r.id),
            Self::Story(_, s) => format!("#{}", s.id),
            Self::Value(_, v) => format!("#{}", v.id),
            Self::Figure(n, f) => match &f.id {
                Some(fid) => format!("#{fid}"),
                None => n.clone(),
            },
        }
    }
}

pub fn resolve_spec_ref(
    nodes: &BTreeMap<String, BuiltNode>,
    requirements: &HashMap<String, (String, SpecRequirement)>,
    stories: &HashMap<String, (String, SpecStory)>,
    values: &HashMap<String, (String, SpecValue)>,
    figures: &HashMap<String, (String, SpecFigure)>,
    reference: &str,
) -> Option<ResolvedTarget> {
    let (id, entity, version) = split_spec_ref(reference);
    let Some(entity_id) = entity else {
        return nodes.get(&id).map(|_| ResolvedTarget::Part(id));
    };

    let req_match = if id.is_empty() {
        requirements.get(&entity_id).cloned()
    } else {
        nodes.get(&id).and_then(|n| {
            n.item
                .as_ref()?
                .requirements
                .as_ref()?
                .iter()
                .find(|r| r.id == entity_id)
                .cloned()
                .map(|r| (id.clone(), r))
        })
    };
    if let Some((node_id, req)) = req_match {
        if let Some(ver) = version {
            if ver < 1 || ver > req.effective_version() {
                return None;
            }
        }
        return Some(ResolvedTarget::Requirement(node_id, req));
    }

    if version.is_some() {
        return None;
    }

    let story_match = if id.is_empty() {
        stories.get(&entity_id).cloned()
    } else {
        nodes.get(&id).and_then(|n| {
            n.item
                .as_ref()?
                .stories
                .as_ref()?
                .iter()
                .find(|s| s.id == entity_id)
                .cloned()
                .map(|s| (id.clone(), s))
        })
    };
    if let Some((node_id, story)) = story_match {
        return Some(ResolvedTarget::Story(node_id, story));
    }

    let value_match = if id.is_empty() {
        values.get(&entity_id).cloned()
    } else {
        nodes.get(&id).and_then(|n| {
            n.item
                .as_ref()?
                .values
                .as_ref()?
                .iter()
                .find(|v| v.id == entity_id)
                .cloned()
                .map(|v| (id.clone(), v))
        })
    };
    if let Some((node_id, val)) = value_match {
        return Some(ResolvedTarget::Value(node_id, val));
    }

    let fig_match = if id.is_empty() {
        figures.get(&entity_id).cloned()
    } else {
        nodes.get(&id).and_then(|n| {
            n.item
                .as_ref()?
                .figures
                .as_ref()?
                .iter()
                .find(|f| f.id.as_deref() == Some(entity_id.as_str()))
                .cloned()
                .map(|f| (id.clone(), f))
        })
    };
    fig_match.map(|(node_id, fig)| ResolvedTarget::Figure(node_id, fig))
}

pub fn is_node_deprecated(nodes: &BTreeMap<String, BuiltNode>, node_id: &str) -> bool {
    let mut cur = Some(node_id);
    while let Some(id) = cur {
        if let Some(node) = nodes.get(id) {
            if node.item.as_ref().is_some_and(|i| i.deprecation.is_some()) {
                return true;
            }
            cur = node.parent.as_deref();
        } else {
            break;
        }
    }
    false
}

fn is_target_deprecated(nodes: &BTreeMap<String, BuiltNode>, target: &ResolvedTarget) -> bool {
    match target {
        ResolvedTarget::Part(n) => is_node_deprecated(nodes, n),
        ResolvedTarget::Requirement(n, r) => r.deprecation.is_some() || is_node_deprecated(nodes, n),
        ResolvedTarget::Story(n, s) => s.deprecation.is_some() || is_node_deprecated(nodes, n),
        ResolvedTarget::Value(n, v) => v.deprecation.is_some() || is_node_deprecated(nodes, n),
        ResolvedTarget::Figure(n, f) => f.deprecation.is_some() || is_node_deprecated(nodes, n),
    }
}

// Spec: charter.SPC-1, charter.SPC-2, charter.SPC-3, charter.SPC-4, charter.SPC-12, charter.SPC-13, charter.SPC-14, charter.SPC-15, charter.SPC-16, charter.SPC-19, charter.SPC-20, charter.SPC-21, charter.SPC-22, charter.SPC-23, charter.SPC-26, charter.SPC-28, charter.SPC-29, charter.SPC-8, charter.SPC-25
pub fn build_spec(
    mut files: Vec<RawSpecFile>,
    folder_trees: &HashMap<String, String>,
) -> BuiltSpec {
    files.sort_by(|a, b| a.path.cmp(&b.path));

    let mut nodes: BTreeMap<String, BuiltNode> = BTreeMap::new();
    nodes.insert(
        String::new(),
        BuiltNode {
            id: String::new(),
            name: String::new(),
            title: "Spec".to_string(),
            file: None,
            error: None,
            item: None,
            parent: None,
            children: Vec::new(),
        },
    );

    let mut assets: BTreeMap<String, Option<String>> = BTreeMap::new();
    let mut problems: Vec<SpecProblem> = Vec::new();

    for file in files {
        let Some(without_ext) = file.path.strip_suffix(".json") else {
            assets.insert(file.path, file.data_url);
            continue;
        };
        let id = if without_ext == "index" {
            String::new()
        } else if let Some(folder) = without_ext.strip_suffix("/index") {
            folder.to_string()
        } else {
            without_ext.to_string()
        };

        ensure_node(&mut nodes, &id);
        let full_file = format!("{SPEC_DIR}/{}", file.path);

        let already = nodes.get(&id).and_then(|n| n.file.clone());
        if let Some(existing_file) = already {
            problems.push(SpecProblem {
                file: full_file,
                message: format!(
                    "{existing_file} already describes \"{id}\". This file isn't shown."
                ),
            });
            continue;
        }

        let raw_text = file.text.unwrap_or_default();
        match parse_spec_item(&raw_text) {
            Ok((item, notes)) => {
                if let Some(node) = nodes.get_mut(&id) {
                    node.file = Some(full_file.clone());
                    node.title = item.title.clone();
                    node.item = Some(item);
                }
                for message in notes {
                    problems.push(SpecProblem {
                        file: full_file.clone(),
                        message,
                    });
                }
            }
            Err(err) => {
                if let Some(node) = nodes.get_mut(&id) {
                    node.file = Some(full_file.clone());
                    node.error = Some(err.clone());
                }
                problems.push(SpecProblem {
                    file: full_file,
                    message: err,
                });
            }
        }
    }

    let mut requirements: HashMap<String, (String, SpecRequirement)> = HashMap::new();
    let mut stories: HashMap<String, (String, SpecStory)> = HashMap::new();
    let mut values: HashMap<String, (String, SpecValue)> = HashMap::new();
    let mut figures: HashMap<String, (String, SpecFigure)> = HashMap::new();

    let node_ids: Vec<String> = nodes.keys().cloned().collect();
    for node_id in &node_ids {
        let Some(node) = nodes.get(node_id) else {
            continue;
        };
        let Some(item) = &node.item else {
            continue;
        };
        let file_label = node.file.clone().unwrap_or_else(|| node_id.clone());

        for story in item.stories.iter().flatten() {
            if let Some(owner_node) =
                existing_owner(&story.id, &requirements, &stories, &values, &figures)
            {
                let where_msg = duplicate_where(owner_node, node_id, &nodes);
                problems.push(SpecProblem {
                    file: file_label.clone(),
                    message: format!(
                        "Story id {} is {where_msg}. Ids are unique in the whole spec.",
                        story.id
                    ),
                });
            } else {
                stories.insert(story.id.clone(), (node_id.clone(), story.clone()));
            }
        }
        for req in item.requirements.iter().flatten() {
            if let Some(owner_node) =
                existing_owner(&req.id, &requirements, &stories, &values, &figures)
            {
                let where_msg = duplicate_where(owner_node, node_id, &nodes);
                problems.push(SpecProblem {
                    file: file_label.clone(),
                    message: format!(
                        "Requirement id {} is {where_msg}. Ids are unique in the whole spec.",
                        req.id
                    ),
                });
            } else {
                requirements.insert(req.id.clone(), (node_id.clone(), req.clone()));
            }
        }
        for val in item.values.iter().flatten() {
            if let Some(owner_node) =
                existing_owner(&val.id, &requirements, &stories, &values, &figures)
            {
                let where_msg = duplicate_where(owner_node, node_id, &nodes);
                problems.push(SpecProblem {
                    file: file_label.clone(),
                    message: format!(
                        "Value id {} is {where_msg}. Ids are unique in the whole spec.",
                        val.id
                    ),
                });
            } else {
                values.insert(val.id.clone(), (node_id.clone(), val.clone()));
            }
            if val.value_type == "palette" {
                if let (Some(v_arr), Some(d_arr)) =
                    (val.value.as_array(), val.dark.as_ref().and_then(Value::as_array))
                {
                    if v_arr.len() != d_arr.len() {
                        problems.push(SpecProblem {
                            file: file_label.clone(),
                            message: format!(
                                "Palette {} has {} dark color(s), but value has {}.",
                                val.id,
                                d_arr.len(),
                                v_arr.len()
                            ),
                        });
                    }
                }
            }
        }
        for fig in item.figures.iter().flatten() {
            let Some(fid) = &fig.id else {
                continue;
            };
            if let Some(owner_node) =
                existing_owner(fid, &requirements, &stories, &values, &figures)
            {
                let where_msg = duplicate_where(owner_node, node_id, &nodes);
                problems.push(SpecProblem {
                    file: file_label.clone(),
                    message: format!(
                        "Figure id {fid} is {where_msg}. Ids are unique in the whole spec."
                    ),
                });
            } else {
                figures.insert(fid.clone(), (node_id.clone(), fig.clone()));
            }
        }
    }

    // Sort children by import/item `order`, then `title`.
    let placed_orders: HashMap<String, f64> = nodes
        .get("")
        .and_then(|r| r.item.as_ref())
        .and_then(|i| i.imports.as_ref())
        .map(|imps| {
            imps.iter()
                .filter_map(|imp| imp.order.map(|o| (imp.at.clone(), o)))
                .collect()
        })
        .unwrap_or_default();

    let order_map: HashMap<String, (Option<f64>, String)> = nodes
        .iter()
        .map(|(id, n)| {
            let ord = placed_orders
                .get(id)
                .copied()
                .or_else(|| n.item.as_ref().and_then(|i| i.order));
            (id.clone(), (ord, n.title.clone()))
        })
        .collect();

    for node in nodes.values_mut() {
        node.children.sort_by(|a, b| {
            let (ord_a, title_a) = order_map.get(a).cloned().unwrap_or((None, a.clone()));
            let (ord_b, title_b) = order_map.get(b).cloned().unwrap_or((None, b.clone()));
            match (ord_a, ord_b) {
                (Some(oa), Some(ob)) => oa
                    .partial_cmp(&ob)
                    .unwrap_or(std::cmp::Ordering::Equal)
                    .then_with(|| title_a.cmp(&title_b)),
                (Some(_), None) => std::cmp::Ordering::Less,
                (None, Some(_)) => std::cmp::Ordering::Greater,
                (None, None) => title_a.cmp(&title_b),
            }
        });
    }

    let mut relations: BTreeMap<String, BTreeSet<String>> = BTreeMap::new();
    let mut dependencies_bi: BTreeMap<String, BTreeSet<String>> = BTreeMap::new();
    let mut directed_deps: BTreeMap<String, Vec<(String, String)>> = BTreeMap::new();

    for node_id in &node_ids {
        let Some(node) = nodes.get(node_id) else {
            continue;
        };
        let (Some(item), Some(file)) = (&node.item, &node.file) else {
            continue;
        };
        let node_deprecated = is_node_deprecated(&nodes, node_id);

        for fig in item.figures.iter().flatten() {
            if !assets.contains_key(&fig.src) {
                problems.push(SpecProblem {
                    file: file.clone(),
                    message: format!("Figure {} isn't in {SPEC_DIR}.", fig.src),
                });
            }
        }

        for req in item.requirements.iter().flatten() {
            let hist = req.history.as_deref().unwrap_or(&[]);
            let version = req.effective_version();
            let out_of_order = hist.iter().enumerate().any(|(idx, earlier)| {
                u32::try_from(idx.saturating_add(1)).ok() != Some(earlier.version)
            });
            let expected_version = u32::try_from(hist.len().saturating_add(1)).unwrap_or(1);
            if out_of_order {
                problems.push(SpecProblem {
                    file: file.clone(),
                    message: format!(
                        "Requirement {}'s history isn't in order: its versions run 1, 2, 3, oldest first.",
                        req.id
                    ),
                });
            } else if version != expected_version {
                let message = if version > expected_version {
                    let count_msg = if hist.is_empty() {
                        "no earlier versions".to_string()
                    } else {
                        format!("only {}", hist.len())
                    };
                    format!(
                        "Requirement {} is at version {version}, but its history has {count_msg}. Add what each earlier version said, and why it changed.",
                        req.id
                    )
                } else {
                    let plural = if hist.len() == 1 { "" } else { "s" };
                    format!(
                        "Requirement {} has a history of {} earlier version{plural}, so it is at version {expected_version}, not {version}.",
                        req.id,
                        hist.len()
                    )
                };
                problems.push(SpecProblem {
                    file: file.clone(),
                    message,
                });
            }
        }

        for story in item.stories.iter().flatten() {
            let story_deprecated = node_deprecated || story.deprecation.is_some();
            for req_ref in story.requirements.iter().flatten() {
                match resolve_spec_ref(
                    &nodes,
                    &requirements,
                    &stories,
                    &values,
                    &figures,
                    req_ref,
                ) {
                    Some(ResolvedTarget::Requirement(target_node_id, target_req)) => {
                        let target_item_dep = is_node_deprecated(&nodes, &target_node_id);
                        if !story_deprecated
                            && (target_item_dep || target_req.deprecation.is_some())
                        {
                            problems.push(SpecProblem {
                                file: file.clone(),
                                message: format!(
                                    "Story {} is made true by {}, which is deprecated.",
                                    story.id, target_req.id
                                ),
                            });
                        }
                    }
                    _ => {
                        problems.push(SpecProblem {
                            file: file.clone(),
                            message: format!(
                                "Story {} names \"{req_ref}\", which isn't a requirement in the spec.",
                                story.id
                            ),
                        });
                    }
                }
            }
        }

        let mut dep_records: Vec<(String, Option<&SpecDeprecation>)> =
            vec![("The item".to_string(), item.deprecation.as_ref())];
        for story in item.stories.iter().flatten() {
            dep_records.push((
                format!("Story {}", story.id),
                story.deprecation.as_ref(),
            ));
        }
        for req in item.requirements.iter().flatten() {
            dep_records.push((format!("Requirement {}", req.id), req.deprecation.as_ref()));
        }
        for val in item.values.iter().flatten() {
            dep_records.push((format!("Value {}", val.id), val.deprecation.as_ref()));
        }
        for fig in item.figures.iter().flatten() {
            let label = match &fig.id {
                Some(fid) => format!("Figure {fid}"),
                None => format!("Figure {}", fig.src),
            };
            dep_records.push((label, fig.deprecation.as_ref()));
        }
        for (what, dep) in dep_records {
            if let Some(d) = dep {
                for rep_ref in d.replaced_by.iter().flatten() {
                    if resolve_spec_ref(
                        &nodes,
                        &requirements,
                        &stories,
                        &values,
                        &figures,
                        rep_ref,
                    )
                    .is_none()
                    {
                        problems.push(SpecProblem {
                            file: file.clone(),
                            message: format!(
                                "{what} is replaced by \"{rep_ref}\", which isn't in the spec."
                            ),
                        });
                    }
                }
            }
        }

        // Validate `related` pointers and build bidirectional relation index.
        let mut pointer_groups: Vec<(String, Option<String>, Vec<String>, bool)> = vec![(
            node_id.clone(),
            None,
            item.related.clone().unwrap_or_default(),
            false,
        )];
        for req in item.requirements.iter().flatten() {
            pointer_groups.push((
                format!("#{}", req.id),
                Some(format!("Requirement {}", req.id)),
                req.related.clone().unwrap_or_default(),
                false,
            ));
        }
        for story in item.stories.iter().flatten() {
            let mut combined = story.related.clone().unwrap_or_default();
            for r in story.requirements.iter().flatten() {
                combined.push(r.clone());
            }
            pointer_groups.push((
                format!("#{}", story.id),
                Some(format!("Story {}", story.id)),
                combined,
                true,
            ));
        }
        for val in item.values.iter().flatten() {
            pointer_groups.push((
                format!("#{}", val.id),
                Some(format!("Value {}", val.id)),
                val.related.clone().unwrap_or_default(),
                false,
            ));
        }
        for fig in item.figures.iter().flatten() {
            let from_key = match &fig.id {
                Some(fid) => format!("#{fid}"),
                None => node_id.clone(),
            };
            let label = match &fig.id {
                Some(fid) => format!("Figure {fid}"),
                None => format!("Figure {}", fig.src),
            };
            pointer_groups.push((
                from_key,
                Some(label),
                fig.related.clone().unwrap_or_default(),
                false,
            ));
        }

        for (from, what, refs, is_story) in pointer_groups {
            let story_reqs: BTreeSet<String> = if is_story {
                item.stories
                    .iter()
                    .flatten()
                    .find(|s| format!("#{}", s.id) == from)
                    .and_then(|s| s.requirements.clone())
                    .unwrap_or_default()
                    .into_iter()
                    .collect()
            } else {
                BTreeSet::new()
            };
            for r in refs {
                let Some(target) =
                    resolve_spec_ref(&nodes, &requirements, &stories, &values, &figures, &r)
                else {
                    match &what {
                        None => problems.push(SpecProblem {
                            file: file.clone(),
                            message: format!("Nothing in the spec is called \"{r}\"."),
                        }),
                        Some(label) => {
                            if !story_reqs.contains(&r) {
                                problems.push(SpecProblem {
                                    file: file.clone(),
                                    message: format!(
                                        "{label} is related to \"{r}\", which isn't in the spec."
                                    ),
                                });
                            }
                        }
                    }
                    continue;
                };
                let to = target.spec_key();
                if to == from {
                    continue;
                }
                relations
                    .entry(from.clone())
                    .or_default()
                    .insert(to.clone());
                relations.entry(to).or_default().insert(from.clone());
            }
        }

        // Validate `dependsOn` pointers (`charter.SPC-28`): resolution, live-to-deprecated, and DAG edges.
        let mut dep_groups: Vec<(String, String, String, Vec<String>, bool)> = vec![(
            format!("part:{node_id}"),
            node_id.clone(),
            "The part".to_string(),
            item.depends_on.clone().unwrap_or_default(),
            node_deprecated,
        )];
        for req in item.requirements.iter().flatten() {
            dep_groups.push((
                format!("#{}", req.id),
                format!("#{}", req.id),
                format!("Requirement {}", req.id),
                req.depends_on.clone().unwrap_or_default(),
                node_deprecated || req.deprecation.is_some(),
            ));
        }
        for fig in item.figures.iter().flatten() {
            let graph_key = match &fig.id {
                Some(fid) => format!("#{fid}"),
                None => format!("fig:{node_id}:{}", fig.src),
            };
            let rel_key = match &fig.id {
                Some(fid) => format!("#{fid}"),
                None => node_id.clone(),
            };
            let label = match &fig.id {
                Some(fid) => format!("Figure {fid}"),
                None => format!("Figure {}", fig.src),
            };
            dep_groups.push((
                graph_key,
                rel_key,
                label,
                fig.depends_on.clone().unwrap_or_default(),
                node_deprecated || fig.deprecation.is_some(),
            ));
        }

        for (from_graph_key, from_rel_key, label, dep_refs, src_deprecated) in dep_groups {
            for r in dep_refs {
                let Some(target) =
                    resolve_spec_ref(&nodes, &requirements, &stories, &values, &figures, &r)
                else {
                    problems.push(SpecProblem {
                        file: file.clone(),
                        message: format!("{label} depends on \"{r}\", which isn't in the spec."),
                    });
                    continue;
                };
                if !src_deprecated && is_target_deprecated(&nodes, &target) {
                    problems.push(SpecProblem {
                        file: file.clone(),
                        message: format!("{label} depends on \"{r}\", which is deprecated."),
                    });
                }
                let to_graph_key = match &target {
                    ResolvedTarget::Part(n) => format!("part:{n}"),
                    ResolvedTarget::Requirement(_, rq) => format!("#{}", rq.id),
                    ResolvedTarget::Story(_, st) => format!("#{}", st.id),
                    ResolvedTarget::Value(_, vl) => format!("#{}", vl.id),
                    ResolvedTarget::Figure(n, fg) => match &fg.id {
                        Some(fid) => format!("#{fid}"),
                        None => format!("fig:{n}:{}", fg.src),
                    },
                };
                directed_deps
                    .entry(from_graph_key.clone())
                    .or_default()
                    .push((to_graph_key, file.clone()));

                let to_rel_key = target.spec_key();
                if to_rel_key != from_rel_key {
                    dependencies_bi
                        .entry(from_rel_key.clone())
                        .or_default()
                        .insert(to_rel_key.clone());
                    dependencies_bi
                        .entry(to_rel_key)
                        .or_default()
                        .insert(from_rel_key.clone());
                }
            }
        }
    }

    detect_dependency_cycles(&directed_deps, &mut problems);

    check_shared_and_import_problems(
        &nodes,
        &requirements,
        &stories,
        &values,
        &figures,
        &assets,
        folder_trees,
        &mut problems,
    );

    let relations_vec: BTreeMap<String, Vec<String>> = relations
        .into_iter()
        .map(|(k, set)| (k, set.into_iter().collect()))
        .collect();
    let dependencies_vec: BTreeMap<String, Vec<String>> = dependencies_bi
        .into_iter()
        .map(|(k, set)| (k, set.into_iter().collect()))
        .collect();

    BuiltSpec {
        nodes,
        requirements,
        stories,
        values,
        figures,
        relations: relations_vec,
        dependencies: dependencies_vec,
        assets,
        problems,
    }
}

fn format_graph_node_key(key: &str) -> String {
    if let Some(rest) = key.strip_prefix("part:") {
        if rest.is_empty() {
            "(root)".to_string()
        } else {
            rest.to_string()
        }
    } else if let Some(rest) = key.strip_prefix("fig:") {
        rest.to_string()
    } else {
        key.to_string()
    }
}

// Spec: charter.SPC-28
fn detect_dependency_cycles(
    directed_deps: &BTreeMap<String, Vec<(String, String)>>,
    problems: &mut Vec<SpecProblem>,
) {
    let mut state: HashMap<String, u8> = HashMap::new();
    let mut stack: Vec<(String, String)> = Vec::new();

    fn dfs(
        node: &str,
        file_hint: &str,
        graph: &BTreeMap<String, Vec<(String, String)>>,
        state: &mut HashMap<String, u8>,
        stack: &mut Vec<(String, String)>,
        problems: &mut Vec<SpecProblem>,
    ) {
        state.insert(node.to_string(), 1);
        stack.push((node.to_string(), file_hint.to_string()));
        if let Some(edges) = graph.get(node) {
            for (to_key, edge_file) in edges {
                let st = state.get(to_key).copied().unwrap_or(0);
                if st == 1 {
                    let start = stack.iter().position(|(k, _)| k == to_key).unwrap_or(0);
                    let mut chain: Vec<String> = stack
                        .iter()
                        .skip(start)
                        .map(|(k, _)| format_graph_node_key(k))
                        .collect();
                    chain.push(format_graph_node_key(to_key));
                    let report_file = stack
                        .get(start)
                        .map(|(_, f)| f.clone())
                        .unwrap_or_else(|| edge_file.clone());
                    problems.push(SpecProblem {
                        file: report_file,
                        message: format!("Dependency cycle in `dependsOn`: {}.", chain.join(" -> ")),
                    });
                } else if st == 0 {
                    dfs(to_key, edge_file, graph, state, stack, problems);
                }
            }
        }
        stack.pop();
        state.insert(node.to_string(), 2);
    }

    for (start_node, edges) in directed_deps {
        if state.get(start_node).copied().unwrap_or(0) == 0 {
            let file_hint = edges
                .first()
                .map(|(_, f)| f.as_str())
                .unwrap_or(".spec/index.json");
            dfs(
                start_node,
                file_hint,
                directed_deps,
                &mut state,
                &mut stack,
                problems,
            );
        }
    }
}

fn ensure_node(nodes: &mut BTreeMap<String, BuiltNode>, id: &str) {
    if nodes.contains_key(id) {
        return;
    }
    let (parent_id, name) = match id.rsplit_once('/') {
        Some((p, n)) => (p.to_string(), n.to_string()),
        None => (String::new(), id.to_string()),
    };
    ensure_node(nodes, &parent_id);
    nodes.insert(
        id.to_string(),
        BuiltNode {
            id: id.to_string(),
            name: name.clone(),
            title: name,
            file: None,
            error: None,
            item: None,
            parent: Some(parent_id.clone()),
            children: Vec::new(),
        },
    );
    if let Some(parent) = nodes.get_mut(&parent_id) {
        if !parent.children.iter().any(|c| c == id) {
            parent.children.push(id.to_string());
        }
    }
}

fn existing_owner<'a>(
    id: &str,
    requirements: &'a HashMap<String, (String, SpecRequirement)>,
    stories: &'a HashMap<String, (String, SpecStory)>,
    values: &'a HashMap<String, (String, SpecValue)>,
    figures: &'a HashMap<String, (String, SpecFigure)>,
) -> Option<&'a str> {
    requirements
        .get(id)
        .map(|(n, _)| n.as_str())
        .or_else(|| stories.get(id).map(|(n, _)| n.as_str()))
        .or_else(|| values.get(id).map(|(n, _)| n.as_str()))
        .or_else(|| figures.get(id).map(|(n, _)| n.as_str()))
}

fn duplicate_where(
    owner_node: &str,
    current_node: &str,
    nodes: &BTreeMap<String, BuiltNode>,
) -> String {
    if owner_node == current_node {
        "more than once in this item".to_string()
    } else {
        let other = nodes
            .get(owner_node)
            .and_then(|n| n.file.clone())
            .unwrap_or_else(|| owner_node.to_string());
        format!("already in {other}")
    }
}

#[allow(clippy::too_many_arguments)]
fn check_shared_and_import_problems(
    nodes: &BTreeMap<String, BuiltNode>,
    requirements: &HashMap<String, (String, SpecRequirement)>,
    stories: &HashMap<String, (String, SpecStory)>,
    values: &HashMap<String, (String, SpecValue)>,
    figures: &HashMap<String, (String, SpecFigure)>,
    assets: &BTreeMap<String, Option<String>>,
    folder_trees: &HashMap<String, String>,
    problems: &mut Vec<SpecProblem>,
) {
    let mut shared_parts: Vec<(String, SpecShared)> = Vec::new();
    for (id, node) in nodes {
        if let (Some(item), Some(file)) = (&node.item, &node.file) {
            if let Some(shared) = &item.shared {
                let expected_file = format!("{SPEC_DIR}/{id}/index.json");
                if id.is_empty() || file != &expected_file {
                    problems.push(SpecProblem {
                        file: file.clone(),
                        message:
                            "Only a folder's index.json can make a shared part. This one is read without it."
                                .to_string(),
                    });
                } else {
                    shared_parts.push((id.clone(), shared.clone()));
                }
            }
            if item.groundwork.is_some() && item.shared.is_none() {
                problems.push(SpecProblem {
                    file: file.clone(),
                    message:
                        "Only a shared part's index.json lists groundwork. This item isn't a shared part."
                            .to_string(),
                });
            }
        }
    }

    let mut shared_by_id: HashMap<String, String> = HashMap::new();
    for (node_id, shared) in &shared_parts {
        let file = nodes
            .get(node_id)
            .and_then(|n| n.file.clone())
            .unwrap_or_else(|| node_id.clone());
        if let Some(other_node) = shared_by_id.get(&shared.id) {
            let other_file = nodes
                .get(other_node)
                .and_then(|n| n.file.clone())
                .unwrap_or_else(|| other_node.clone());
            problems.push(SpecProblem {
                file: file.clone(),
                message: format!(
                    "The shared part id {} is {other_file}'s too. Each shared part has an id of its own.",
                    shared.id
                ),
            });
        } else {
            shared_by_id.insert(shared.id.clone(), node_id.clone());
        }
        if let Some(logo) = &shared.logo {
            if !assets.contains_key(logo) {
                problems.push(SpecProblem {
                    file,
                    message: format!("The logo {logo} isn't in {SPEC_DIR}."),
                });
            }
        }
    }

    for (node_id, node) in nodes {
        let (Some(item), Some(file)) = (&node.item, &node.file) else {
            continue;
        };
        let owner = shared_parts
            .iter()
            .find(|(part_id, _)| node_id == part_id || node_id.starts_with(&format!("{part_id}/")));
        let mut all_ids: Vec<(&str, &str)> = Vec::new();
        for s in item.stories.iter().flatten() {
            all_ids.push(("Story", &s.id));
        }
        for r in item.requirements.iter().flatten() {
            all_ids.push(("Requirement", &r.id));
        }
        for v in item.values.iter().flatten() {
            all_ids.push(("Value", &v.id));
        }
        for f in item.figures.iter().flatten() {
            if let Some(fid) = &f.id {
                all_ids.push(("Figure", fid));
            }
        }
        for (what, entry_id) in all_ids {
            if let Some((owner_node_id, owner_shared)) = owner {
                let prefix = format!("{}.", owner_shared.id);
                if !entry_id.starts_with(&prefix) {
                    let owner_title = nodes
                        .get(owner_node_id)
                        .map(|n| n.title.as_str())
                        .unwrap_or(owner_node_id);
                    problems.push(SpecProblem {
                        file: file.clone(),
                        message: format!(
                            "{what} {entry_id} is in the shared part \"{owner_title}\", so its id starts with \"{prefix}\"."
                        ),
                    });
                }
            } else if let Some((prefix, _)) = entry_id.split_once('.') {
                if let Some(shared_node_id) = shared_by_id.get(prefix) {
                    let shared_title = nodes
                        .get(shared_node_id)
                        .map(|n| n.title.as_str())
                        .unwrap_or(prefix);
                    problems.push(SpecProblem {
                        file: file.clone(),
                        message: format!(
                            "{what} {entry_id} uses the namespace of the shared part \"{shared_title}\", but isn't in it."
                        ),
                    });
                }
            }
        }

        if !node_id.is_empty() && item.imports.is_some() {
            problems.push(SpecProblem {
                file: file.clone(),
                message: "Only the root item lists imports. These are left out.".to_string(),
            });
        }
    }

    let Some(root_node) = nodes.get("") else {
        return;
    };
    let (Some(root_item), Some(root_file)) = (&root_node.item, &root_node.file) else {
        return;
    };
    let imports = root_item.imports.as_deref().unwrap_or(&[]);
    let mut seen_at = BTreeSet::new();
    for entry in imports {
        let where_path = format!("{SPEC_DIR}/{}", entry.at);
        if !seen_at.insert(entry.at.clone()) {
            problems.push(SpecProblem {
                file: root_file.clone(),
                message: format!("{where_path} is imported twice."),
            });
            continue;
        }
        let Some(part_node) = nodes.get(&entry.at) else {
            problems.push(SpecProblem {
                file: root_file.clone(),
                message: format!(
                    "{where_path} is imported from {}, but the spec has no such folder.",
                    entry.from
                ),
            });
            continue;
        };
        let shared = part_node.item.as_ref().and_then(|i| i.shared.as_ref());
        match shared {
            None => problems.push(SpecProblem {
                file: root_file.clone(),
                message: format!(
                    "{where_path} is imported as the shared part {}, but its index.json doesn't make it a shared part.",
                    entry.id
                ),
            }),
            Some(s) if s.id != entry.id => problems.push(SpecProblem {
                file: root_file.clone(),
                message: format!(
                    "{where_path} is imported as the shared part {}, but its index.json says it is {}.",
                    entry.id, s.id
                ),
            }),
            Some(_) => {}
        }

        if let Some(actual_tree) = folder_trees.get(&entry.at) {
            if actual_tree != &entry.tree {
                let short_commit: String = entry.commit.chars().take(7).collect();
                problems.push(SpecProblem {
                    file: root_file.clone(),
                    message: format!(
                        "{where_path} isn't what was copied from {} at {short_commit}: it was edited here. Change it in {} and import it again.",
                        entry.from, entry.from
                    ),
                });
            }
        }

        let in_part = |nid: &str| nid == entry.at || nid.starts_with(&format!("{}/", entry.at));
        for set_val in entry.values.iter().flatten() {
            let Some((val_node, found_val)) = values.get(&set_val.id) else {
                problems.push(SpecProblem {
                    file: root_file.clone(),
                    message: format!(
                        "{where_path} sets {}, which isn't a named value of it.",
                        set_val.id
                    ),
                });
                continue;
            };
            if !in_part(val_node) {
                problems.push(SpecProblem {
                    file: root_file.clone(),
                    message: format!(
                        "{where_path} sets {}, which isn't a named value of it.",
                        set_val.id
                    ),
                });
                continue;
            }
            let candidate = SpecValue {
                id: set_val.id.clone(),
                value_type: found_val.value_type.clone(),
                value: set_val.value.clone(),
                dark: set_val.dark.clone(),
                unit: found_val.unit.clone(),
                description: None,
                related: None,
                deprecation: None,
                history: None,
            };
            let dark_len_mismatch = candidate.value_type == "palette"
                && candidate
                    .dark
                    .as_ref()
                    .and_then(Value::as_array)
                    .is_some_and(|d| {
                        candidate
                            .value
                            .as_array()
                            .is_some_and(|v| d.len() != v.len())
                    });
            if validate_spec_value(&candidate, &set_val.id).is_err() || dark_len_mismatch {
                problems.push(SpecProblem {
                    file: root_file.clone(),
                    message: format!(
                        "{where_path} sets {} to {}, which a {} can't be.",
                        set_val.id, set_val.value, found_val.value_type
                    ),
                });
            }
        }

        for waived in entry.waived.iter().flatten() {
            let resolved = resolve_spec_ref(
                nodes,
                requirements,
                stories,
                values,
                figures,
                &waived.reference,
            );
            let valid = match resolved {
                Some(ResolvedTarget::Part(n))
                | Some(ResolvedTarget::Requirement(n, _))
                | Some(ResolvedTarget::Story(n, _))
                | Some(ResolvedTarget::Figure(n, _)) => in_part(&n),
                _ => false,
            };
            if !valid {
                problems.push(SpecProblem {
                    file: root_file.clone(),
                    message: format!(
                        "{where_path} waives \"{}\", which isn't an entry or part of it.",
                        waived.reference
                    ),
                });
            }
        }
    }
}

pub fn spec_counts_of(spec: &BuiltSpec, node_id: &str) -> SpecCountsPayload {
    let mut counts = SpecCountsPayload {
        items: 0,
        requirements: 0,
        deprecated: 0,
        stories: 0,
        values: 0,
        figures: 0,
    };
    visit_counts(spec, node_id, false, &mut counts);
    counts
}

fn visit_counts(spec: &BuiltSpec, node_id: &str, count_self: bool, counts: &mut SpecCountsPayload) {
    let Some(node) = spec.nodes.get(node_id) else {
        return;
    };
    if count_self && node.file.is_some() {
        counts.items = counts.items.saturating_add(1);
    }
    if let Some(item) = &node.item {
        let item_dep = is_node_deprecated(&spec.nodes, node_id);
        for s in item.stories.iter().flatten() {
            if item_dep || s.deprecation.is_some() {
                counts.deprecated = counts.deprecated.saturating_add(1);
            } else {
                counts.stories = counts.stories.saturating_add(1);
            }
        }
        for v in item.values.iter().flatten() {
            if item_dep || v.deprecation.is_some() {
                counts.deprecated = counts.deprecated.saturating_add(1);
            } else {
                counts.values = counts.values.saturating_add(1);
            }
        }
        for r in item.requirements.iter().flatten() {
            if item_dep || r.deprecation.is_some() {
                counts.deprecated = counts.deprecated.saturating_add(1);
            } else {
                counts.requirements = counts.requirements.saturating_add(1);
            }
        }
        for f in item.figures.iter().flatten() {
            if item_dep || f.deprecation.is_some() {
                counts.deprecated = counts.deprecated.saturating_add(1);
            } else {
                counts.figures = counts.figures.saturating_add(1);
            }
        }
    }
    for child in &node.children {
        visit_counts(spec, child, true, counts);
    }
}

fn sniff_media_mime(bytes: &[u8]) -> Option<&'static str> {
    if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        return Some("image/png");
    }
    if bytes.starts_with(b"\xff\xd8\xff") {
        return Some("image/jpeg");
    }
    if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
        return Some("image/gif");
    }
    if bytes.starts_with(b"RIFF") && bytes.get(8..12) == Some(b"WEBP") {
        return Some("image/webp");
    }
    if bytes.starts_with(b"RIFF") && bytes.get(8..12) == Some(b"WAVE") {
        return Some("audio/wav");
    }
    if bytes.starts_with(b"OggS") {
        return Some("audio/ogg");
    }
    if bytes.starts_with(b"fLaC") {
        return Some("audio/flac");
    }
    if bytes.starts_with(b"ID3")
        || (bytes.first() == Some(&0xFF)
            && bytes.get(1).is_some_and(|b| (b & 0xE0) == 0xE0))
    {
        return Some("audio/mpeg");
    }
    if bytes.starts_with(b"\x1a\x45\xdf\xa3") {
        return Some("video/webm");
    }
    if bytes.get(4..8) == Some(b"ftyp") && bytes.get(8..12) == Some(b"M4A ") {
        return Some("audio/mp4");
    }
    None
}

// Spec: charter.SPC-29
fn media_data_url(rel_path: &str, bytes: &[u8]) -> Option<String> {
    let lower = rel_path.to_ascii_lowercase();
    let (ext_mime, max_bytes) = if lower.ends_with(".png") {
        ("image/png", 10_000_000)
    } else if lower.ends_with(".jpg") || lower.ends_with(".jpeg") {
        ("image/jpeg", 10_000_000)
    } else if lower.ends_with(".gif") {
        ("image/gif", 10_000_000)
    } else if lower.ends_with(".webp") {
        ("image/webp", 10_000_000)
    } else if lower.ends_with(".avif") {
        ("image/avif", 10_000_000)
    } else if lower.ends_with(".svg") {
        ("image/svg+xml", 5_000_000)
    } else if lower.ends_with(".mp3") {
        ("audio/mpeg", 50_000_000)
    } else if lower.ends_with(".ogg") || lower.ends_with(".opus") {
        ("audio/ogg", 50_000_000)
    } else if lower.ends_with(".wav") {
        ("audio/wav", 50_000_000)
    } else if lower.ends_with(".m4a") {
        ("audio/mp4", 50_000_000)
    } else if lower.ends_with(".aac") {
        ("audio/aac", 50_000_000)
    } else if lower.ends_with(".flac") {
        ("audio/flac", 50_000_000)
    } else if lower.ends_with(".mp4") {
        ("video/mp4", 50_000_000)
    } else if lower.ends_with(".webm") {
        ("video/webm", 50_000_000)
    } else {
        return None;
    };
    if bytes.len() > max_bytes {
        return None;
    }
    let mime = if ext_mime == "image/svg+xml" {
        ext_mime
    } else {
        sniff_media_mime(bytes).unwrap_or(ext_mime)
    };
    let encoded = base64::engine::general_purpose::STANDARD.encode(bytes);
    Some(format!("data:{mime};base64,{encoded}"))
}

pub fn read_working_spec_files(workspace: &Path) -> AtlasResult<Option<Vec<RawSpecFile>>> {
    let spec_root = workspace.join(SPEC_DIR);
    if !spec_root.is_dir() {
        return Ok(None);
    }
    let mut files = Vec::new();
    for entry in WalkDir::new(&spec_root).follow_links(false) {
        let Ok(entry) = entry else {
            continue;
        };
        if !entry.file_type().is_file() {
            continue;
        };
        let Ok(rel) = entry.path().strip_prefix(&spec_root) else {
            continue;
        };
        let rel_str = rel.to_string_lossy().replace('\\', "/");
        if rel_str.ends_with(".json") {
            let text = fs::read_to_string(entry.path()).unwrap_or_default();
            files.push(RawSpecFile {
                path: rel_str,
                text: Some(text),
                data_url: None,
            });
        } else {
            let bytes = fs::read(entry.path()).unwrap_or_default();
            let data_url = media_data_url(&rel_str, &bytes);
            files.push(RawSpecFile {
                path: rel_str,
                text: None,
                data_url,
            });
        }
    }
    Ok(Some(files))
}

pub type GitRefSpecFiles = (Option<Vec<RawSpecFile>>, HashMap<String, String>);

// Spec: charter.SPC-7
pub fn read_git_ref_spec_files(workspace: &Path, git_ref: &str) -> AtlasResult<GitRefSpecFiles> {
    if !is_git_repo(workspace) {
        return Err(AtlasError::msg("Workspace is not a Git repository."));
    }
    let tree_spec = format!("{git_ref}:{SPEC_DIR}");
    let check = run_git(workspace, &["ls-tree", "-r", "-z", &tree_spec])?;
    if !check.success() {
        return Ok((None, HashMap::new()));
    }

    let mut folder_trees = HashMap::new();
    if let Ok(top) = run_git(workspace, &["ls-tree", "-z", &tree_spec]) {
        if top.success() {
            for line_bytes in top.stdout.split(|&b| b == 0) {
                if line_bytes.is_empty() {
                    continue;
                }
                let line = String::from_utf8_lossy(line_bytes);
                if let Some((meta, name)) = line.split_once('\t') {
                    let parts: Vec<&str> = meta.split_whitespace().collect();
                    if parts.get(1) == Some(&"tree") {
                        if let Some(&oid) = parts.get(2) {
                            folder_trees.insert(name.to_string(), oid.to_string());
                        }
                    }
                }
            }
        }
    }

    let mut files = Vec::new();
    for line_bytes in check.stdout.split(|&b| b == 0) {
        if line_bytes.is_empty() {
            continue;
        }
        let line = String::from_utf8_lossy(line_bytes);
        let Some((_meta, rel_path)) = line.split_once('\t') else {
            continue;
        };
        let blob_spec = format!("{git_ref}:{SPEC_DIR}/{rel_path}");
        let Ok(blob) = run_git(workspace, &["cat-file", "blob", &blob_spec]) else {
            continue;
        };
        if !blob.success() {
            continue;
        }
        if rel_path.ends_with(".json") {
            let text = String::from_utf8_lossy(&blob.stdout).into_owned();
            files.push(RawSpecFile {
                path: rel_path.to_string(),
                text: Some(text),
                data_url: None,
            });
        } else {
            let data_url = media_data_url(rel_path, &blob.stdout);
            files.push(RawSpecFile {
                path: rel_path.to_string(),
                text: None,
                data_url,
            });
        }
    }

    Ok((Some(files), folder_trees))
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct ReworkDraft {
    pub active: bool,
    /// Map from item id (`""` for root, `"files"`, `"spec/rework"`, etc.) to modified `SpecItem`.
    pub items: BTreeMap<String, SpecItem>,
}

pub fn load_rework_draft(config_dir: &Path, workspace: &str) -> ReworkDraft {
    let path = config_dir.join("spec_rework.json");
    let Ok(raw) = fs::read_to_string(path) else {
        return ReworkDraft::default();
    };
    let all: BTreeMap<String, ReworkDraft> = serde_json::from_str(&raw).unwrap_or_default();
    all.get(workspace).cloned().unwrap_or_default()
}

pub fn save_rework_draft(
    config_dir: &Path,
    workspace: &str,
    draft: &ReworkDraft,
) -> AtlasResult<()> {
    fs::create_dir_all(config_dir)?;
    let path = config_dir.join("spec_rework.json");
    let mut all: BTreeMap<String, ReworkDraft> = fs::read_to_string(&path)
        .ok()
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_default();
    if !draft.active && draft.items.is_empty() {
        all.remove(workspace);
    } else {
        all.insert(workspace.to_string(), draft.clone());
    }
    let json = serde_json::to_string_pretty(&all)?;
    fs::write(path, format!("{json}\n"))?;
    Ok(())
}

pub fn item_path_in_spec(original: &BuiltSpec, item_id: &str) -> String {
    if let Some(existing_file) = original.nodes.get(item_id).and_then(|n| n.file.as_deref()) {
        if let Some(stripped) = existing_file.strip_prefix(&format!("{SPEC_DIR}/")) {
            return stripped.to_string();
        }
    }
    if item_id.is_empty() {
        "index.json".to_string()
    } else if original
        .nodes
        .get(item_id)
        .is_some_and(|n| !n.children.is_empty())
    {
        format!("{item_id}/index.json")
    } else {
        format!("{item_id}.json")
    }
}

pub fn format_spec_item_json(item: &SpecItem) -> AtlasResult<String> {
    let mut normalized = item.clone();
    if normalized.schema.is_none() {
        normalized.schema = Some(SPEC_SCHEMA_URL.to_string());
    }
    let json = serde_json::to_string_pretty(&normalized)?;
    Ok(format!("{json}\n"))
}

#[derive(Debug, Clone)]
pub struct ChangedDraftFile {
    pub id: String,
    pub path: String,
    pub text: String,
    pub is_new: bool,
}

// Spec: charter.RWK-1
pub fn apply_rework_overlay(
    raw_files: &[RawSpecFile],
    original: &BuiltSpec,
    draft: &ReworkDraft,
) -> (Vec<RawSpecFile>, Vec<ChangedDraftFile>, Vec<String>) {
    let mut by_path: BTreeMap<String, RawSpecFile> = raw_files
        .iter()
        .map(|f| (f.path.clone(), f.clone()))
        .collect();
    let mut changed = Vec::new();
    let mut settled = Vec::new();

    for (item_id, draft_item) in &draft.items {
        let mut candidate = draft_item.clone();
        if let Some(orig_schema) = original
            .nodes
            .get(item_id)
            .and_then(|n| n.item.as_ref())
            .and_then(|i| i.schema.clone())
        {
            candidate.schema = Some(orig_schema);
        } else if candidate.schema.is_none() {
            candidate.schema = Some(SPEC_SCHEMA_URL.to_string());
        }
        let Ok(formatted) = format_spec_item_json(&candidate) else {
            continue;
        };
        let rel_in_spec = item_path_in_spec(original, item_id);
        let existing = by_path.get(&rel_in_spec).and_then(|f| f.text.as_deref());
        let same_as_disk = existing.is_some_and(|disk_text| {
            match (
                serde_json::from_str::<Value>(disk_text),
                serde_json::from_str::<Value>(&formatted),
            ) {
                (Ok(a), Ok(b)) => a == b,
                _ => disk_text.trim() == formatted.trim(),
            }
        });
        if same_as_disk {
            settled.push(item_id.clone());
            continue;
        }
        let is_new = existing.is_none();
        by_path.insert(
            rel_in_spec.clone(),
            RawSpecFile {
                path: rel_in_spec.clone(),
                text: Some(formatted.clone()),
                data_url: None,
            },
        );
        changed.push(ChangedDraftFile {
            id: item_id.clone(),
            path: format!("{SPEC_DIR}/{rel_in_spec}"),
            text: formatted,
            is_new,
        });
    }

    (by_path.into_values().collect(), changed, settled)
}

pub fn to_loaded_payload(
    built: &BuiltSpec,
    source: &str,
    rework_active: bool,
    reworked_ids: &[String],
) -> LoadedSpecPayload {
    let reworked_set: BTreeSet<&str> = reworked_ids.iter().map(String::as_str).collect();
    let imported_folders: BTreeSet<String> = built
        .nodes
        .get("")
        .and_then(|r| r.item.as_ref())
        .and_then(|i| i.imports.as_ref())
        .map(|imps| imps.iter().map(|imp| imp.at.clone()).collect())
        .unwrap_or_default();

    let root_children = built
        .nodes
        .get("")
        .map(|r| r.children.clone())
        .unwrap_or_default();
    let mut root_children_shared = Vec::new();
    let mut root_children_own = Vec::new();
    for child_id in root_children {
        if imported_folders.contains(&child_id) {
            root_children_shared.push(child_id);
        } else {
            root_children_own.push(child_id);
        }
    }

    let nodes: Vec<SpecNodePayload> = built
        .nodes
        .values()
        .map(|n| SpecNodePayload {
            id: n.id.clone(),
            name: n.name.clone(),
            title: n.title.clone(),
            file: n.file.clone(),
            error: n.error.clone(),
            item: n.item.clone(),
            children: n.children.clone(),
            parent: n.parent.clone(),
            is_reworked: reworked_set.contains(n.id.as_str()),
        })
        .collect();

    let assets: BTreeMap<String, String> = built
        .assets
        .iter()
        .filter_map(|(k, v)| v.as_ref().map(|url| (k.clone(), url.clone())))
        .collect();

    LoadedSpecPayload {
        has_spec: true,
        source: source.to_string(),
        rework_active,
        reworked_ids: reworked_ids.to_vec(),
        nodes,
        root_children_shared,
        root_children_own,
        relations: built.relations.clone(),
        assets,
        problems: built.problems.clone(),
        counts: spec_counts_of(built, ""),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    // Spec: charter.SPC-1, charter.SPC-2, charter.SPC-3, charter.SPC-4, charter.SPC-12, charter.SPC-13, charter.SPC-14, charter.SPC-19, charter.SPC-20, charter.SPC-21, charter.SPC-22, charter.SPC-23, charter.SPC-26, ENG-4
    #[test]
    fn parses_atlas_own_spec_without_any_problems() {
        let atlas_root = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("..");
        let files = read_working_spec_files(&atlas_root)
            .unwrap()
            .expect("Atlas has .spec");
        let built = build_spec(files, &HashMap::new());
        assert_eq!(built.problems, Vec::new());
        assert!(built.requirements.contains_key("APP-1"));
        assert!(built.requirements.contains_key("SPC-1"));
        assert!(built.values.contains_key("color.bg"));
    }

    // Spec: charter.SPC-14, charter.SPC-15, charter.SPC-28, charter.SPC-29
    #[test]
    fn validates_dependencies_storyboards_palettes_and_experiential_stories() {
        let ok_spec = build_spec(
            vec![
                RawSpecFile {
                    path: "visuals/ashlands.json".to_string(),
                    text: Some(
                        r##"{
                            "title": "Ashlands",
                            "layout": "board",
                            "stories": [
                                { "id": "EXP-1", "text": "Crossing the flats feels industrial and exposed.", "requirements": ["#ASH-1", "#ASH-2"] }
                            ],
                            "requirements": [
                                { "id": "ASH-1", "text": "Materials use `palette.ash`.", "related": ["#FIG-panel-1"] },
                                { "id": "ASH-2", "text": "Bridge collapses after crossing.", "dependsOn": ["#ASH-1"], "related": ["#FIG-panel-2"] }
                            ],
                            "values": [
                                { "id": "palette.ash", "type": "palette", "value": ["#181619", "#e05a2b"], "dark": ["#100e11", "#ff6b3d"] }
                            ],
                            "figures": [
                                { "id": "FIG-panel-1", "src": "assets/panel1.png", "caption": "Wide shot" },
                                { "id": "FIG-panel-2", "src": "assets/motif.ogg", "dependsOn": ["#FIG-panel-1"], "caption": "Collapse drone" }
                            ]
                        }"##
                            .to_string(),
                    ),
                    data_url: None,
                },
                RawSpecFile {
                    path: "assets/panel1.png".to_string(),
                    text: None,
                    data_url: Some("data:image/png;base64,AA==".to_string()),
                },
                RawSpecFile {
                    path: "assets/motif.ogg".to_string(),
                    text: None,
                    data_url: Some("data:audio/ogg;base64,AA==".to_string()),
                },
            ],
            &HashMap::new(),
        );
        assert_eq!(ok_spec.problems, Vec::new());
        assert_eq!(ok_spec.stories.get("EXP-1").unwrap().1.sentence(), "Crossing the flats feels industrial and exposed.");
        assert!(ok_spec.figures.contains_key("FIG-panel-1"));

        // Verify cycle and live-to-deprecated dependency errors
        let bad_spec = build_spec(
            vec![RawSpecFile {
                path: "story.json".to_string(),
                text: Some(
                    r##"{
                        "title": "Story",
                        "requirements": [
                            { "id": "S-1", "text": "First.", "dependsOn": ["#S-2"] },
                            { "id": "S-2", "text": "Second.", "dependsOn": ["#S-1"] },
                            { "id": "S-old", "text": "Cut beat.", "deprecation": { "reason": "Cut." } },
                            { "id": "S-3", "text": "Rests on cut beat.", "dependsOn": ["#S-old"] }
                        ],
                        "values": [
                            { "id": "pal.bad", "type": "palette", "value": ["#112233", "#445566"], "dark": ["#000000"] }
                        ]
                    }"##
                        .to_string(),
                ),
                data_url: None,
            }],
            &HashMap::new(),
        );
        assert!(bad_spec.problems.iter().any(|p| p.message.contains("Dependency cycle")));
        assert!(bad_spec.problems.iter().any(|p| p.message.contains("depends on \"#S-old\", which is deprecated")));
        assert!(bad_spec.problems.iter().any(|p| p.message.contains("Palette pal.bad has 1 dark color(s)")));
    }

    // Spec: charter.SPC-1, charter.SPC-2, charter.SPC-3, charter.SPC-4, charter.SPC-12, charter.SPC-13, charter.SPC-14, charter.SPC-19, charter.SPC-20, charter.SPC-21, charter.SPC-22, charter.SPC-23, charter.SPC-26, charter.SPC-8, charter.SPC-25, charter.RWK-1, SRW-5
    #[test]
    fn parses_better_github_spec_and_roundtrips_rework_overlay() {
        let bg_root = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../better-github");
        if bg_root.join(".spec").is_dir() {
            let files = read_working_spec_files(&bg_root).unwrap().unwrap();
            let built = build_spec(files, &HashMap::new());
            assert_eq!(
                built.problems,
                Vec::new(),
                "better-github .spec should parse with zero problems"
            );
            assert!(built.requirements.len() > 50);
        }

        let tmp = tempfile::tempdir().unwrap();
        let cfg = tmp.path().join("cfg");
        let ws = tmp.path().join("repo");
        fs::create_dir_all(ws.join(".spec")).unwrap();
        fs::write(
            ws.join(".spec/index.json"),
            r#"{"title":"Demo","requirements":[{"id":"DM-1","text":"Initial requirement."}]}"#,
        )
        .unwrap();

        let raw = read_working_spec_files(&ws).unwrap().unwrap();
        let orig = build_spec(raw.clone(), &HashMap::new());
        let mut draft = load_rework_draft(&cfg, "demo");
        draft.active = true;
        let mut edited = orig.nodes.get("").unwrap().item.clone().unwrap();
        edited.requirements.as_mut().unwrap()[0] = SpecRequirement {
            id: "DM-1".to_string(),
            text: "Updated requirement.".to_string(),
            level: None,
            version: Some(2),
            history: Some(vec![SpecRequirementVersion {
                version: 1,
                text: "Initial requirement.".to_string(),
                level: None,
                reason: "Clarified behavior.".to_string(),
                date: None,
            }]),
            depends_on: None,
            related: None,
            deprecation: None,
        };
        draft.items.insert(String::new(), edited);
        save_rework_draft(&cfg, "demo", &draft).unwrap();

        let (overlaid, changed, settled) = apply_rework_overlay(&raw, &orig, &draft);
        assert_eq!(changed.len(), 1);
        assert!(settled.is_empty());
        let rebuilt = build_spec(overlaid, &HashMap::new());
        assert_eq!(rebuilt.problems, Vec::new());
        assert_eq!(
            rebuilt
                .requirements
                .get("DM-1")
                .unwrap()
                .1
                .effective_version(),
            2
        );
    }

    // Spec: charter.SPC-29
    #[test]
    fn sniffs_audio_and_image_mime_types_for_figure_data_urls() {
        let wav_bytes = b"RIFF\x24\x00\x00\x00WAVEfmt ";
        let wav_url = media_data_url("assets/alpine-wind.mp3", wav_bytes).unwrap();
        assert!(
            wav_url.starts_with("data:audio/wav;base64,"),
            "expected WAV magic bytes to override mismatched .mp3 extension: {wav_url}"
        );

        let ogg_url = media_data_url("assets/cue.ogg", b"OggS\x00\x02").unwrap();
        assert!(ogg_url.starts_with("data:audio/ogg;base64,"));

        let flac_url = media_data_url("assets/cue.wav", b"fLaC\x00\x00\x00\x22").unwrap();
        assert!(flac_url.starts_with("data:audio/flac;base64,"));

        let mp3_url = media_data_url("assets/cue.wav", b"ID3\x04\x00\x00").unwrap();
        assert!(mp3_url.starts_with("data:audio/mpeg;base64,"));

        let m4a_url = media_data_url("assets/cue.mp3", b"\x00\x00\x00\x20ftypM4A ").unwrap();
        assert!(m4a_url.starts_with("data:audio/mp4;base64,"));
    }
}
