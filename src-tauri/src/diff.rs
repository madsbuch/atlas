// Unified diff parsing, side-by-side split rows, token-level intraline word
// diffs, inline prose diffs, and editor Git gutter line markers.
// Spec: FIL-6, GIT-5, charter.CHG-2, charter.CHG-3

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum LineKind {
    Add,
    Del,
    Ctx,
    Meta,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WordSegment {
    pub text: String,
    pub changed: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DiffLine {
    pub kind: LineKind,
    pub text: String,
    pub old_no: Option<u32>,
    pub new_no: Option<u32>,
    pub segments: Vec<WordSegment>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SplitRow {
    pub left: Option<usize>,
    pub right: Option<usize>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Hunk {
    pub header: String,
    pub old_start: u32,
    pub old_count: u32,
    pub new_start: u32,
    pub new_count: u32,
    pub section: String,
    pub lines: Vec<DiffLine>,
    pub split_rows: Vec<SplitRow>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum InlineKind {
    Same,
    Del,
    Ins,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct InlinePart {
    pub text: String,
    pub kind: InlineKind,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum GutterKind {
    Added,
    Modified,
    Deleted,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct GutterMarker {
    pub line: u32,
    pub kind: GutterKind,
}

const MAX_TOKENS: usize = 400;

fn parse_hunk_header(raw: &str) -> Option<(u32, u32, u32, u32, String)> {
    let rest = raw.strip_prefix("@@ -")?;
    let (hunk_nums, tail) = rest.split_once(" @@")?;
    let (old_part, new_part) = hunk_nums.split_once(" +")?;
    let (old_start, old_count) = parse_range(old_part)?;
    let (new_start, new_count) = parse_range(new_part)?;
    let section = tail.strip_prefix(' ').unwrap_or(tail).trim().to_string();
    Some((old_start, old_count, new_start, new_count, section))
}

fn parse_range(part: &str) -> Option<(u32, u32)> {
    if let Some((start_s, count_s)) = part.split_once(',') {
        let start = start_s.parse::<u32>().ok()?;
        let count = count_s.parse::<u32>().ok()?;
        Some((start, count))
    } else {
        let start = part.parse::<u32>().ok()?;
        Some((start, 1))
    }
}

pub fn parse_patch(patch: &str) -> Vec<Hunk> {
    if patch.is_empty() {
        return Vec::new();
    }

    let mut hunks: Vec<Hunk> = Vec::new();
    let mut old_no: u32 = 0;
    let mut new_no: u32 = 0;
    let mut old_left: u32 = 0;
    let mut new_left: u32 = 0;

    let raw_lines: Vec<&str> = patch.split('\n').collect();
    for (idx, raw_line) in raw_lines.iter().copied().enumerate() {
        let raw = raw_line.strip_suffix('\r').unwrap_or(raw_line);
        if let Some((old_start, old_count, new_start, new_count, section)) = parse_hunk_header(raw)
        {
            hunks.push(Hunk {
                header: raw.to_string(),
                old_start,
                old_count,
                new_start,
                new_count,
                section,
                lines: Vec::new(),
                split_rows: Vec::new(),
            });
            old_no = old_start;
            new_no = new_start;
            old_left = old_count;
            new_left = new_count;
            continue;
        }

        let Some(current) = hunks.last_mut() else {
            continue;
        };

        if let Some(added) = raw.strip_prefix('+') {
            current.lines.push(DiffLine {
                kind: LineKind::Add,
                text: added.to_string(),
                old_no: None,
                new_no: Some(new_no),
                segments: Vec::new(),
            });
            new_no = new_no.saturating_add(1);
            new_left = new_left.saturating_sub(1);
        } else if let Some(removed) = raw.strip_prefix('-') {
            current.lines.push(DiffLine {
                kind: LineKind::Del,
                text: removed.to_string(),
                old_no: Some(old_no),
                new_no: None,
                segments: Vec::new(),
            });
            old_no = old_no.saturating_add(1);
            old_left = old_left.saturating_sub(1);
        } else if let Some(meta) = raw.strip_prefix('\\') {
            current.lines.push(DiffLine {
                kind: LineKind::Meta,
                text: meta.trim().to_string(),
                old_no: None,
                new_no: None,
                segments: Vec::new(),
            });
        } else if let Some(ctx) = raw.strip_prefix(' ') {
            current.lines.push(DiffLine {
                kind: LineKind::Ctx,
                text: ctx.to_string(),
                old_no: Some(old_no),
                new_no: Some(new_no),
                segments: Vec::new(),
            });
            old_no = old_no.saturating_add(1);
            new_no = new_no.saturating_add(1);
            old_left = old_left.saturating_sub(1);
            new_left = new_left.saturating_sub(1);
        } else if raw.is_empty()
            && idx.saturating_add(1) < raw_lines.len()
            && (old_left > 0 || new_left > 0)
        {
            current.lines.push(DiffLine {
                kind: LineKind::Ctx,
                text: String::new(),
                old_no: Some(old_no),
                new_no: Some(new_no),
                segments: Vec::new(),
            });
            old_no = old_no.saturating_add(1);
            new_no = new_no.saturating_add(1);
            old_left = old_left.saturating_sub(1);
            new_left = new_left.saturating_sub(1);
        }
    }

    for hunk in &mut hunks {
        populate_intraline_diffs(&mut hunk.lines);
        hunk.split_rows = compute_split_rows(&hunk.lines);
    }

    hunks
}

pub fn synthesize_added_patch(content: &str) -> Vec<Hunk> {
    if content.is_empty() {
        return Vec::new();
    }
    let mut lines_vec: Vec<&str> = content.split('\n').collect();
    if lines_vec.last().copied() == Some("") {
        lines_vec.pop();
    }
    let count = u32::try_from(lines_vec.len()).unwrap_or(u32::MAX);
    let mut diff_lines = Vec::with_capacity(lines_vec.len());
    for (idx, raw) in lines_vec.into_iter().enumerate() {
        let clean = raw.strip_suffix('\r').unwrap_or(raw);
        let line_no = u32::try_from(idx.saturating_add(1)).unwrap_or(u32::MAX);
        diff_lines.push(DiffLine {
            kind: LineKind::Add,
            text: clean.to_string(),
            old_no: None,
            new_no: Some(line_no),
            segments: Vec::new(),
        });
    }
    let split_rows = compute_split_rows(&diff_lines);
    vec![Hunk {
        header: format!("@@ -0,0 +1,{count} @@"),
        old_start: 0,
        old_count: 0,
        new_start: 1,
        new_count: count,
        section: String::new(),
        lines: diff_lines,
        split_rows,
    }]
}

pub fn compute_split_rows(lines: &[DiffLine]) -> Vec<SplitRow> {
    let mut rows = Vec::new();
    let mut i: usize = 0;
    while let Some(line) = lines.get(i) {
        if line.kind != LineKind::Del && line.kind != LineKind::Add {
            let above = if line.kind == LineKind::Meta && i > 0 {
                lines.get(i.saturating_sub(1)).map(|prev| prev.kind)
            } else {
                None
            };
            rows.push(SplitRow {
                left: if above == Some(LineKind::Add) {
                    None
                } else {
                    Some(i)
                },
                right: if above == Some(LineKind::Del) {
                    None
                } else {
                    Some(i)
                },
            });
            i = i.saturating_add(1);
            continue;
        }

        let mut removed = Vec::new();
        let mut added = Vec::new();
        while lines.get(i).map(|l| l.kind) == Some(LineKind::Del) {
            removed.push(i);
            i = i.saturating_add(1);
        }
        while lines.get(i).map(|l| l.kind) == Some(LineKind::Add) {
            added.push(i);
            i = i.saturating_add(1);
        }
        let pair_len = removed.len().max(added.len());
        for k in 0..pair_len {
            rows.push(SplitRow {
                left: removed.get(k).copied(),
                right: added.get(k).copied(),
            });
        }
    }
    rows
}

fn is_word_char(ch: char) -> bool {
    ch.is_alphanumeric() || ch == '_'
}

fn tokenize(text: &str) -> Vec<String> {
    let mut tokens = Vec::new();
    let mut chars = text.chars().peekable();
    while let Some(&ch) = chars.peek() {
        if is_word_char(ch) {
            let mut word = String::new();
            while let Some(&c) = chars.peek() {
                if is_word_char(c) {
                    word.push(c);
                    chars.next();
                } else {
                    break;
                }
            }
            tokens.push(word);
        } else if ch.is_whitespace() {
            let mut ws = String::new();
            while let Some(&c) = chars.peek() {
                if c.is_whitespace() {
                    ws.push(c);
                    chars.next();
                } else {
                    break;
                }
            }
            tokens.push(ws);
        } else {
            tokens.push(ch.to_string());
            chars.next();
        }
    }
    tokens
}

fn merge_segments(tokens: &[String], changed: &[bool]) -> Vec<WordSegment> {
    let mut out: Vec<WordSegment> = Vec::new();
    for (idx, tok) in tokens.iter().enumerate() {
        let flag = changed.get(idx).copied().unwrap_or(false);
        if let Some(last) = out.last_mut() {
            if last.changed == flag {
                last.text.push_str(tok);
                continue;
            }
        }
        out.push(WordSegment {
            text: tok.clone(),
            changed: flag,
        });
    }
    out
}

fn lcs_table(a: &[String], b: &[String]) -> Vec<Vec<u16>> {
    let rows = a.len().saturating_add(1);
    let cols = b.len().saturating_add(1);
    let mut dp = vec![vec![0_u16; cols]; rows];
    for i in (0..a.len()).rev() {
        for j in (0..b.len()).rev() {
            let same = a.get(i) == b.get(j);
            let val = if same {
                dp.get(i.saturating_add(1))
                    .and_then(|r| r.get(j.saturating_add(1)))
                    .copied()
                    .unwrap_or(0)
                    .saturating_add(1)
            } else {
                let down = dp
                    .get(i.saturating_add(1))
                    .and_then(|r| r.get(j))
                    .copied()
                    .unwrap_or(0);
                let right = dp
                    .get(i)
                    .and_then(|r| r.get(j.saturating_add(1)))
                    .copied()
                    .unwrap_or(0);
                down.max(right)
            };
            if let Some(cell) = dp.get_mut(i).and_then(|r| r.get_mut(j)) {
                *cell = val;
            }
        }
    }
    dp
}

pub fn word_diff(old_text: &str, new_text: &str) -> Option<(Vec<WordSegment>, Vec<WordSegment>)> {
    let a = tokenize(old_text);
    let b = tokenize(new_text);
    if a.is_empty() || b.is_empty() || a.len() > MAX_TOKENS || b.len() > MAX_TOKENS {
        return None;
    }

    let dp = lcs_table(&a, &b);
    let mut a_changed = vec![true; a.len()];
    let mut b_changed = vec![true; b.len()];
    let mut i: usize = 0;
    let mut j: usize = 0;
    let mut common: usize = 0;

    while i < a.len() && j < b.len() {
        if a.get(i) == b.get(j) {
            if let Some(flag) = a_changed.get_mut(i) {
                *flag = false;
            }
            if let Some(flag) = b_changed.get_mut(j) {
                *flag = false;
            }
            i = i.saturating_add(1);
            j = j.saturating_add(1);
            common = common.saturating_add(1);
        } else {
            let down = dp
                .get(i.saturating_add(1))
                .and_then(|r| r.get(j))
                .copied()
                .unwrap_or(0);
            let right = dp
                .get(i)
                .and_then(|r| r.get(j.saturating_add(1)))
                .copied()
                .unwrap_or(0);
            if down >= right {
                i = i.saturating_add(1);
            } else {
                j = j.saturating_add(1);
            }
        }
    }

    let unchanged_chars: usize = a
        .iter()
        .enumerate()
        .map(|(k, tok)| {
            if a_changed.get(k).copied().unwrap_or(true) {
                0
            } else {
                tok.trim().len()
            }
        })
        .sum();
    let total_chars = old_text.trim().len().max(new_text.trim().len()).max(1);
    if common == 0 || unchanged_chars.saturating_mul(100) < total_chars.saturating_mul(35) {
        return None;
    }

    Some((
        merge_segments(&a, &a_changed),
        merge_segments(&b, &b_changed),
    ))
}

fn populate_intraline_diffs(lines: &mut [DiffLine]) {
    let mut i: usize = 0;
    while i < lines.len() {
        if lines.get(i).map(|l| l.kind) != Some(LineKind::Del) {
            i = i.saturating_add(1);
            continue;
        }
        let del_start = i;
        while lines.get(i).map(|l| l.kind) == Some(LineKind::Del) {
            i = i.saturating_add(1);
        }
        let add_start = i;
        while lines.get(i).map(|l| l.kind) == Some(LineKind::Add) {
            i = i.saturating_add(1);
        }
        let dels = add_start.saturating_sub(del_start);
        let adds = i.saturating_sub(add_start);
        let pairs = dels.min(adds);
        for k in 0..pairs {
            let del_idx = del_start.saturating_add(k);
            let add_idx = add_start.saturating_add(k);
            let pair_texts = match (lines.get(del_idx), lines.get(add_idx)) {
                (Some(d), Some(a)) => Some((d.text.clone(), a.text.clone())),
                _ => None,
            };
            if let Some((old_t, new_t)) = pair_texts {
                if let Some((del_segs, add_segs)) = word_diff(&old_t, &new_t) {
                    if let Some(d_line) = lines.get_mut(del_idx) {
                        d_line.segments = del_segs;
                    }
                    if let Some(a_line) = lines.get_mut(add_idx) {
                        a_line.segments = add_segs;
                    }
                }
            }
        }
    }
}

pub fn inline_diff(old_text: &str, new_text: &str) -> Option<Vec<InlinePart>> {
    if old_text == new_text {
        return Some(vec![InlinePart {
            text: old_text.to_string(),
            kind: InlineKind::Same,
        }]);
    }
    let a = tokenize(old_text);
    let b = tokenize(new_text);
    if a.is_empty() || b.is_empty() || a.len() > MAX_TOKENS || b.len() > MAX_TOKENS {
        return None;
    }
    let dp = lcs_table(&a, &b);
    let mut parts: Vec<InlinePart> = Vec::new();
    let mut i: usize = 0;
    let mut j: usize = 0;
    let mut same_chars: usize = 0;

    let push_part = |list: &mut Vec<InlinePart>, kind: InlineKind, text: &str| {
        if let Some(last) = list.last_mut() {
            if last.kind == kind {
                last.text.push_str(text);
                return;
            }
        }
        list.push(InlinePart {
            text: text.to_string(),
            kind,
        });
    };

    while i < a.len() && j < b.len() {
        let tok_a = a.get(i);
        let tok_b = b.get(j);
        if tok_a == tok_b {
            if let Some(t) = tok_a {
                same_chars = same_chars.saturating_add(t.trim().len());
                push_part(&mut parts, InlineKind::Same, t);
            }
            i = i.saturating_add(1);
            j = j.saturating_add(1);
        } else {
            let down = dp
                .get(i.saturating_add(1))
                .and_then(|r| r.get(j))
                .copied()
                .unwrap_or(0);
            let right = dp
                .get(i)
                .and_then(|r| r.get(j.saturating_add(1)))
                .copied()
                .unwrap_or(0);
            if down >= right {
                if let Some(t) = tok_a {
                    push_part(&mut parts, InlineKind::Del, t);
                }
                i = i.saturating_add(1);
            } else {
                if let Some(t) = tok_b {
                    push_part(&mut parts, InlineKind::Ins, t);
                }
                j = j.saturating_add(1);
            }
        }
    }
    while let Some(t) = a.get(i) {
        push_part(&mut parts, InlineKind::Del, t);
        i = i.saturating_add(1);
    }
    while let Some(t) = b.get(j) {
        push_part(&mut parts, InlineKind::Ins, t);
        j = j.saturating_add(1);
    }

    let total_chars = old_text.trim().len().max(new_text.trim().len()).max(1);
    if same_chars.saturating_mul(100) < total_chars.saturating_mul(30) {
        return None;
    }
    Some(parts)
}

/// Computes 1-based editor gutter markers from a `git diff -U0 HEAD -- <file>` patch.
// Spec: FIL-6
pub fn gutter_markers_from_patch(patch: &str) -> Vec<GutterMarker> {
    let mut markers = Vec::new();
    for raw_line in patch.split('\n') {
        let raw = raw_line.strip_suffix('\r').unwrap_or(raw_line);
        let Some((_old_start, old_count, new_start, new_count, _section)) = parse_hunk_header(raw)
        else {
            continue;
        };
        if old_count == 0 && new_count > 0 {
            for offset in 0..new_count {
                markers.push(GutterMarker {
                    line: new_start.saturating_add(offset),
                    kind: GutterKind::Added,
                });
            }
        } else if old_count > 0 && new_count == 0 {
            markers.push(GutterMarker {
                line: new_start.max(1),
                kind: GutterKind::Deleted,
            });
        } else {
            let modified_span = old_count.min(new_count);
            for offset in 0..modified_span {
                markers.push(GutterMarker {
                    line: new_start.saturating_add(offset),
                    kind: GutterKind::Modified,
                });
            }
            for offset in modified_span..new_count {
                markers.push(GutterMarker {
                    line: new_start.saturating_add(offset),
                    kind: GutterKind::Added,
                });
            }
        }
    }
    markers
}

#[cfg(test)]
mod tests {
    use super::*;

    // Spec: GIT-5
    #[test]
    fn parses_patch_with_word_diffs_and_split_rows() {
        let patch = "@@ -1,3 +1,3 @@ fn demo()\n let a = 1;\n-let count = 10;\n+let count = 25;\n return count;";
        let hunks = parse_patch(patch);
        assert_eq!(hunks.len(), 1);
        let hunk = &hunks[0];
        assert_eq!(hunk.section, "fn demo()");
        assert_eq!(hunk.lines.len(), 4);
        assert_eq!(hunk.split_rows.len(), 3);
        assert!(hunk.lines[1]
            .segments
            .iter()
            .any(|s| s.changed && s.text == "10"));
        assert!(hunk.lines[2]
            .segments
            .iter()
            .any(|s| s.changed && s.text == "25"));
    }

    // Spec: FIL-6
    #[test]
    fn computes_gutter_markers_from_zero_context_patch() {
        let patch = "@@ -2,0 +3,2 @@\n+a\n+b\n@@ -8,2 +10,1 @@\n-old1\n-old2\n+new1\n@@ -15,1 +16,0 @@\n-gone";
        let markers = gutter_markers_from_patch(patch);
        assert_eq!(
            markers,
            vec![
                GutterMarker {
                    line: 3,
                    kind: GutterKind::Added
                },
                GutterMarker {
                    line: 4,
                    kind: GutterKind::Added
                },
                GutterMarker {
                    line: 10,
                    kind: GutterKind::Modified
                },
                GutterMarker {
                    line: 16,
                    kind: GutterKind::Deleted
                },
            ]
        );
    }
}
