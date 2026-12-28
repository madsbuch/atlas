// Interactive in-memory backend used when running the frontend in a browser
// (`bun run dev`) outside the Tauri shell, preloaded with Atlas's real `.spec/`
// and source files plus simulated live coding-agent Git activity, PTYs, images,
// and VS Code extensions.
// Spec: APP-1, FIL-1, FIL-4, FIL-6, FIL-7, FIL-9, FIL-10, GIT-2, GIT-3, GIT-4, GIT-5, GIT-6, GIT-8, charter.SPC-1, charter.SPC-2, charter.CHG-1, charter.RWK-1, SRW-5, AGT-1, AGT-2, AGT-4, AGT-5, EXT-1, EXT-2, EXT-3, EXT-4, EXT-5, TRM-2

import charterLogoUrl from "../.spec/charter/logo.png?inline";
import atlasIconPngUrl from "../src-tauri/icons/128x128.png?inline";

const rawSpecFiles = import.meta.glob<string>("../.spec/**/*.json", {
  query: "?raw",
  import: "default",
  eager: true,
});

const rawSampleSources = import.meta.glob<string>(
  [
    "../README.md",
    "../CLAUDE.md",
    "../package.json",
    "../elm.json",
    "../src/editor.ts",
    "../src/styles/theme.css",
    "../src/elm/Types.elm",
    "../src-tauri/src/watcher.rs",
    "../src-tauri/src/git.rs",
  ],
  {
    query: "?raw",
    import: "default",
    eager: true,
  },
);

interface GutterMarker {
  line: number;
  kind: "added" | "modified" | "deleted";
}

interface DemoFile {
  path: string;
  headContent: string | null;
  indexContent: string | null;
  workingContent: string;
  ignored?: boolean;
  binary?: boolean;
  imageMime?: string;
  imageDataUrl?: string;
}

interface SpecProblem {
  file: string;
  message: string;
}

interface SpecRequirementVersion {
  version: number;
  text: string;
  level?: string;
  reason: string;
  date?: string;
}

interface SpecDeprecation {
  reason: string;
  replacedBy?: string[];
}

interface SpecRequirement {
  id: string;
  text: string;
  level?: string;
  version?: number;
  history?: SpecRequirementVersion[];
  dependsOn?: string[];
  related?: string[];
  deprecation?: SpecDeprecation;
}

interface SpecStory {
  id: string;
  as?: string;
  want?: string;
  soThat?: string;
  text?: string;
  requirements?: string[];
  related?: string[];
  deprecation?: SpecDeprecation;
}

interface SpecValueChange {
  value: unknown;
  dark?: string | string[];
  reason: string;
  date?: string;
}

interface SpecValue {
  id: string;
  type: string;
  value: unknown;
  dark?: string | string[];
  unit?: string;
  description?: string;
  related?: string[];
  deprecation?: SpecDeprecation;
  history?: SpecValueChange[];
}

interface SpecFigure {
  id?: string;
  src: string;
  alt?: string;
  caption?: string;
  dependsOn?: string[];
  related?: string[];
  deprecation?: SpecDeprecation;
}

interface SpecItem {
  $schema?: string;
  title: string;
  summary?: string;
  deprecation?: SpecDeprecation;
  order?: number;
  layout?: "document" | "board";
  description?: string;
  stories?: SpecStory[];
  requirements?: SpecRequirement[];
  values?: SpecValue[];
  figures?: SpecFigure[];
  dependsOn?: string[];
  related?: string[];
  imports?: unknown[];
  shared?: { id: string; logo?: string };
  groundwork?: unknown[];
}

interface BuiltNode {
  id: string;
  name: string;
  title: string;
  file: string | null;
  error: string | null;
  item: SpecItem | null;
  children: string[];
  parent: string | null;
  isReworked: boolean;
}

const DEMO_WORKSPACE = "/home/mads/my-apps/atlas (demo)";
let activeTheme = "system";
let reworkActive = false;
let reworkItems = new Map<string, SpecItem>();

const virtualFs = new Map<string, DemoFile>();

function initDemoFilesystem(): void {
  if (virtualFs.size > 0) return;

  for (const [globPath, content] of Object.entries(rawSpecFiles)) {
    const rel = globPath.replace(/^\.\.\//, "");
    virtualFs.set(rel, {
      path: rel,
      headContent: content,
      indexContent: content,
      workingContent: content,
    });
  }

  for (const [globPath, content] of Object.entries(rawSampleSources)) {
    const rel = globPath.startsWith("../")
      ? globPath.slice(3)
      : globPath.startsWith("./")
        ? `src/${globPath.slice(2)}`
        : globPath;
    virtualFs.set(rel, {
      path: rel,
      headContent: content,
      indexContent: content,
      workingContent: content,
    });
  }

  // Simulated `.gitignore`-ignored build log + binary icon to test `Ignored` and binary guards.
  virtualFs.set("dist/agent-trace.log", {
    path: "dist/agent-trace.log",
    headContent: null,
    indexContent: null,
    workingContent: "[09:45:12] watcher: coalesced 14 fs events in 250ms\n",
    ignored: true,
  });
  virtualFs.set("src-tauri/icons/128x128.png", {
    path: "src-tauri/icons/128x128.png",
    headContent: "PNG",
    indexContent: "PNG",
    workingContent: "PNG",
    binary: true,
    imageMime: "image/png",
    imageDataUrl: atlasIconPngUrl,
  });
  const badgeSvg = `<svg xmlns="http://www.w3.org/2000/svg" width="220" height="80" viewBox="0 0 220 80">
  <rect width="220" height="80" rx="14" fill="#0d1117" stroke="#4493f8" stroke-width="2"/>
  <circle cx="38" cy="40" r="14" fill="#4493f8"/>
  <text x="66" y="46" fill="#f0f6fc" font-family="monospace" font-size="20" font-weight="bold">Atlas</text>
</svg>
`;
  virtualFs.set("assets/atlas-badge.svg", {
    path: "assets/atlas-badge.svg",
    headContent: badgeSvg,
    indexContent: badgeSvg,
    workingContent: badgeSvg,
    imageMime: "image/svg+xml",
    imageDataUrl: `data:image/svg+xml;base64,${btoa(badgeSvg)}`,
  });
  virtualFs.set("dist/raw-archive.bin", {
    path: "dist/raw-archive.bin",
    headContent: "BIN",
    indexContent: "BIN",
    workingContent: "BIN",
    ignored: true,
    binary: true,
  });

  // 1) Simulate an agent updating `.spec/git.json` (bumping GIT-1 to v2, adding GIT-9, and lowering GIT-8 to `should` so weakened-promise warnings light up!).
  const gitSpecEntry = virtualFs.get(".spec/git.json");
  if (gitSpecEntry && gitSpecEntry.headContent !== null) {
    const parsed = JSON.parse(gitSpecEntry.headContent) as SpecItem;
    const nextReqs: SpecRequirement[] = (parsed.requirements ?? []).map((req) => {
      if (req.id === "GIT-1") {
        return {
          ...req,
          text: "A watcher monitors the workspace and `.git` state and pushes refreshed Git status, active diffs and changed paths to the UI within `git.watch-debounce`.",
          version: 2,
          history: [
            {
              version: 1,
              text: req.text,
              reason: "Include the list of changed paths in the live pulse indicator so the operator sees which file an agent just touched.",
              date: "2026-12-27",
            },
          ],
        };
      }
      if (req.id === "GIT-8") {
        return {
          ...req,
          level: "should",
        };
      }
      return req;
    });
    nextReqs.push({
      id: "GIT-9",
      text: "Untracked text files created by an agent appear in the working-tree diff as all-added hunks before they are staged.",
      level: "must",
    });
    const updatedSpec = `${JSON.stringify({ ...parsed, requirements: nextReqs }, null, 2)}\n`;
    gitSpecEntry.workingContent = updatedSpec;
    gitSpecEntry.indexContent = updatedSpec; // Staged!
  }

  // 2) Simulate an agent modifying `src-tauri/src/watcher.rs` (unstaged working-tree edit).
  const watcherFile = virtualFs.get("src-tauri/src/watcher.rs");
  if (watcherFile) {
    watcherFile.workingContent = watcherFile.workingContent
      .replace(
        "let paths: Vec<String> = pending.iter().take(40).cloned().collect();",
        "let paths: Vec<String> = pending.iter().take(64).cloned().collect();",
      )
      .replace(
        'pub const REPO_UPDATED_EVENT: &str = "atlas://repo-updated";',
        '// Emitted after coalescing rapid agent file writes.\npub const REPO_UPDATED_EVENT: &str = "atlas://repo-updated";',
      );
  }

  // 3) Simulate a brand-new untracked Rust module created by a coding agent.
  virtualFs.set("src-tauri/src/agent_activity.rs", {
    path: "src-tauri/src/agent_activity.rs",
    headContent: null,
    indexContent: null,
    workingContent: `// Tracks burst edits from concurrent coding agents in the workspace.
// Spec: GIT-1, GIT-4

#[derive(Debug, Clone)]
pub struct AgentBurstSummary {
    pub touched_files: usize,
    pub added_lines: usize,
    pub deleted_lines: usize,
}

impl AgentBurstSummary {
    pub fn total_churn(&self) -> usize {
        self.added_lines.saturating_add(self.deleted_lines)
    }
}
`,
  });
}

function detectLanguage(path: string): string {
  const ext = path.split(".").pop()?.toLowerCase() ?? "";
  switch (ext) {
    case "rs":
      return "rust";
    case "elm":
      return "elm";
    case "ts":
    case "tsx":
      return "typescript";
    case "js":
    case "mjs":
      return "javascript";
    case "json":
      return "json";
    case "md":
      return "markdown";
    case "css":
      return "css";
    case "html":
      return "html";
    default:
      return "plain";
  }
}

function hashVersion(content: string): string {
  let h = 2166136261;
  for (let i = 0; i < content.length; i++) {
    h ^= content.charCodeAt(i);
    h = Math.imul(h, 16777619);
  }
  return `${(h >>> 0).toString(16)}:${content.length}`;
}

function fileGitStatus(f: DemoFile, mode = "working"): string | null {
  if (f.ignored) return null;
  if (mode === "staged") {
    if (f.headContent === null && f.indexContent !== null) return "added";
    if (f.headContent !== null && f.indexContent === null) return "deleted";
    if (f.headContent !== f.indexContent) return "modified";
    return null;
  }
  if (mode === "unstaged") {
    if (f.headContent === null && f.indexContent === null) return "untracked";
    if (f.indexContent !== f.workingContent) return "modified";
    return null;
  }
  if (f.headContent === null && f.indexContent === null) return "untracked";
  if (f.headContent === null && f.indexContent !== null) return "added";
  if (f.headContent !== f.workingContent) return "modified";
  return null;
}

// ------------------------------------------------------------ Line & Word Diff

interface WordSegment {
  text: string;
  changed: boolean;
}

interface DiffLine {
  kind: "add" | "del" | "ctx" | "meta";
  text: string;
  oldNo: number | null;
  newNo: number | null;
  segments: WordSegment[];
}

interface SplitRow {
  left: number | null;
  right: number | null;
}

interface Hunk {
  header: string;
  oldStart: number;
  oldCount: number;
  newStart: number;
  newCount: number;
  section: string;
  lines: DiffLine[];
  splitRows: SplitRow[];
}

function tokenizeWords(line: string): string[] {
  return line.match(/[A-Za-z0-9_]+|\s+|[^A-Za-z0-9_\s]/g) ?? [];
}

function computeWordDiff(oldText: string, newText: string): [WordSegment[], WordSegment[]] | null {
  const a = tokenizeWords(oldText);
  const b = tokenizeWords(newText);
  if (a.length === 0 || b.length === 0 || a.length > 200 || b.length > 200) return null;

  const dp: number[][] = Array.from({ length: a.length + 1 }, () =>
    Array.from({ length: b.length + 1 }, () => 0),
  );
  for (let i = a.length - 1; i >= 0; i--) {
    for (let j = b.length - 1; j >= 0; j--) {
      const row = dp[i];
      if (!row) continue;
      if (a[i] === b[j]) {
        row[j] = (dp[i + 1]?.[j + 1] ?? 0) + 1;
      } else {
        row[j] = Math.max(dp[i + 1]?.[j] ?? 0, dp[i]?.[j + 1] ?? 0);
      }
    }
  }

  const aChanged = Array.from({ length: a.length }, () => true);
  const bChanged = Array.from({ length: b.length }, () => true);
  let i = 0;
  let j = 0;
  let common = 0;
  while (i < a.length && j < b.length) {
    if (a[i] === b[j]) {
      aChanged[i] = false;
      bChanged[j] = false;
      i++;
      j++;
      common++;
    } else if ((dp[i + 1]?.[j] ?? 0) >= (dp[i]?.[j + 1] ?? 0)) {
      i++;
    } else {
      j++;
    }
  }
  if (common === 0) return null;

  const merge = (toks: string[], flags: boolean[]): WordSegment[] => {
    const out: WordSegment[] = [];
    toks.forEach((t, idx) => {
      const flag = flags[idx] ?? false;
      const last = out[out.length - 1];
      if (last && last.changed === flag) last.text += t;
      else out.push({ text: t, changed: flag });
    });
    return out;
  };
  return [merge(a, aChanged), merge(b, bChanged)];
}

function inlineProseDiff(
  oldText: string,
  newText: string,
): { text: string; kind: "same" | "del" | "ins" }[] | null {
  const pair = computeWordDiff(oldText, newText);
  if (!pair) return null;
  const a = tokenizeWords(oldText);
  const b = tokenizeWords(newText);
  const dp: number[][] = Array.from({ length: a.length + 1 }, () =>
    Array.from({ length: b.length + 1 }, () => 0),
  );
  for (let i = a.length - 1; i >= 0; i--) {
    for (let j = b.length - 1; j >= 0; j--) {
      const row = dp[i];
      if (!row) continue;
      row[j] =
        a[i] === b[j]
          ? (dp[i + 1]?.[j + 1] ?? 0) + 1
          : Math.max(dp[i + 1]?.[j] ?? 0, dp[i]?.[j + 1] ?? 0);
    }
  }
  const parts: { text: string; kind: "same" | "del" | "ins" }[] = [];
  const push = (kind: "same" | "del" | "ins", text: string) => {
    const last = parts[parts.length - 1];
    if (last && last.kind === kind) last.text += text;
    else parts.push({ text, kind });
  };
  let i = 0;
  let j = 0;
  while (i < a.length && j < b.length) {
    if (a[i] === b[j]) {
      push("same", a[i] ?? "");
      i++;
      j++;
    } else if ((dp[i + 1]?.[j] ?? 0) >= (dp[i]?.[j + 1] ?? 0)) {
      push("del", a[i] ?? "");
      i++;
    } else {
      push("ins", b[j] ?? "");
      j++;
    }
  }
  while (i < a.length) push("del", a[i++] ?? "");
  while (j < b.length) push("ins", b[j++] ?? "");
  return parts;
}

function buildSplitRows(lines: DiffLine[]): SplitRow[] {
  const rows: SplitRow[] = [];
  let i = 0;
  while (i < lines.length) {
    const cur = lines[i];
    if (!cur || (cur.kind !== "del" && cur.kind !== "add")) {
      rows.push({ left: i, right: i });
      i++;
      continue;
    }
    const dels: number[] = [];
    const adds: number[] = [];
    while (lines[i]?.kind === "del") dels.push(i++);
    while (lines[i]?.kind === "add") adds.push(i++);
    const count = Math.max(dels.length, adds.length);
    for (let k = 0; k < count; k++) {
      rows.push({ left: dels[k] ?? null, right: adds[k] ?? null });
    }
  }
  return rows;
}

function diffTextContents(
  oldContent: string | null,
  newContent: string | null,
): { hunks: Hunk[]; additions: number; deletions: number; gutter: GutterMarker[] } {
  const oldLines = oldContent === null || oldContent === "" ? [] : oldContent.replace(/\n$/, "").split("\n");
  const newLines = newContent === null || newContent === "" ? [] : newContent.replace(/\n$/, "").split("\n");

  if (oldContent === null) {
    const lines: DiffLine[] = newLines.map((t, idx) => ({
      kind: "add",
      text: t,
      oldNo: null,
      newNo: idx + 1,
      segments: [],
    }));
    const gutter: GutterMarker[] = newLines.map((_, idx) => ({
      line: idx + 1,
      kind: "added",
    }));
    return {
      additions: newLines.length,
      deletions: 0,
      gutter,
      hunks:
        lines.length === 0
          ? []
          : [
              {
                header: `@@ -0,0 +1,${lines.length} @@`,
                oldStart: 0,
                oldCount: 0,
                newStart: 1,
                newCount: lines.length,
                section: "",
                lines,
                splitRows: buildSplitRows(lines),
              },
            ],
    };
  }

  // LCS over lines for clean demo hunks with 3 lines of context.
  const n = oldLines.length;
  const m = newLines.length;
  const dp: Uint16Array[] = Array.from({ length: n + 1 }, () => new Uint16Array(m + 1));
  for (let i = n - 1; i >= 0; i--) {
    for (let j = m - 1; j >= 0; j--) {
      const row = dp[i];
      if (!row) continue;
      row[j] =
        oldLines[i] === newLines[j]
          ? (dp[i + 1]?.[j + 1] ?? 0) + 1
          : Math.max(dp[i + 1]?.[j] ?? 0, dp[i]?.[j + 1] ?? 0);
    }
  }

  const allOps: DiffLine[] = [];
  let i = 0;
  let j = 0;
  let additions = 0;
  let deletions = 0;
  const gutter: GutterMarker[] = [];

  while (i < n && j < m) {
    if (oldLines[i] === newLines[j]) {
      allOps.push({
        kind: "ctx",
        text: oldLines[i] ?? "",
        oldNo: i + 1,
        newNo: j + 1,
        segments: [],
      });
      i++;
      j++;
    } else if ((dp[i + 1]?.[j] ?? 0) >= (dp[i]?.[j + 1] ?? 0)) {
      allOps.push({
        kind: "del",
        text: oldLines[i] ?? "",
        oldNo: i + 1,
        newNo: null,
        segments: [],
      });
      deletions++;
      i++;
    } else {
      allOps.push({
        kind: "add",
        text: newLines[j] ?? "",
        oldNo: null,
        newNo: j + 1,
        segments: [],
      });
      gutter.push({ line: j + 1, kind: "added" });
      additions++;
      j++;
    }
  }
  while (i < n) {
    allOps.push({ kind: "del", text: oldLines[i] ?? "", oldNo: i + 1, newNo: null, segments: [] });
    deletions++;
    i++;
  }
  while (j < m) {
    allOps.push({ kind: "add", text: newLines[j] ?? "", oldNo: null, newNo: j + 1, segments: [] });
    gutter.push({ line: j + 1, kind: "added" });
    additions++;
    j++;
  }

  // Pair adjacent del/add runs for word-level segments & modified gutter markers.
  let idx = 0;
  while (idx < allOps.length) {
    if (allOps[idx]?.kind !== "del") {
      idx++;
      continue;
    }
    const delStart = idx;
    while (allOps[idx]?.kind === "del") idx++;
    const addStart = idx;
    while (allOps[idx]?.kind === "add") idx++;
    const pairs = Math.min(addStart - delStart, idx - addStart);
    for (let k = 0; k < pairs; k++) {
      const delLine = allOps[delStart + k];
      const addLine = allOps[addStart + k];
      if (!delLine || !addLine) continue;
      const wd = computeWordDiff(delLine.text, addLine.text);
      if (wd) {
        delLine.segments = wd[0];
        addLine.segments = wd[1];
      }
      if (addLine.newNo !== null) {
        const g = gutter.find((gm) => gm.line === addLine.newNo);
        if (g) g.kind = "modified";
      }
    }
  }

  // Slice into 3-line context hunks.
  const changedIndexes = allOps
    .map((op, k) => (op.kind !== "ctx" ? k : -1))
    .filter((k) => k >= 0);
  if (changedIndexes.length === 0) {
    return { hunks: [], additions: 0, deletions: 0, gutter: [] };
  }

  const ranges: [number, number][] = [];
  for (const ci of changedIndexes) {
    const start = Math.max(0, ci - 3);
    const end = Math.min(allOps.length - 1, ci + 3);
    const last = ranges[ranges.length - 1];
    if (last && start <= last[1] + 1) {
      last[1] = Math.max(last[1], end);
    } else {
      ranges.push([start, end]);
    }
  }

  const hunks: Hunk[] = ranges.map(([start, end]) => {
    const slice = allOps.slice(start, end + 1);
    const oldStart = slice.find((l) => l.oldNo !== null)?.oldNo ?? 1;
    const newStart = slice.find((l) => l.newNo !== null)?.newNo ?? 1;
    const oldCount = slice.filter((l) => l.kind !== "add").length;
    const newCount = slice.filter((l) => l.kind !== "del").length;
    return {
      header: `@@ -${oldStart},${oldCount} +${newStart},${newCount} @@`,
      oldStart,
      oldCount,
      newStart,
      newCount,
      section: "",
      lines: slice,
      splitRows: buildSplitRows(slice),
    };
  });

  return { hunks, additions, deletions, gutter };
}

// ------------------------------------------------------------ File Tree

interface TreeNode {
  name: string;
  path: string;
  isDir: boolean;
  gitStatus: string | null;
  hasChanges: boolean;
  ignored: boolean;
  sizeBytes: number;
  children: TreeNode[];
}

function buildDemoFileTree(includeIgnored: boolean) {
  const flatFiles: {
    path: string;
    name: string;
    gitStatus: string | null;
    ignored: boolean;
    sizeBytes: number;
  }[] = [];

  const dirMap = new Map<string, TreeNode>();
  const rootChildren: TreeNode[] = [];

  const ensureDir = (dirPath: string, ignored: boolean): TreeNode => {
    const existing = dirMap.get(dirPath);
    if (existing) return existing;
    const parts = dirPath.split("/");
    const name = parts[parts.length - 1] ?? dirPath;
    const node: TreeNode = {
      name,
      path: dirPath,
      isDir: true,
      gitStatus: null,
      hasChanges: false,
      ignored,
      sizeBytes: 0,
      children: [],
    };
    dirMap.set(dirPath, node);
    if (parts.length === 1) {
      rootChildren.push(node);
    } else {
      const parent = ensureDir(parts.slice(0, -1).join("/"), false);
      parent.children.push(node);
    }
    return node;
  };

  for (const f of [...virtualFs.values()].sort((a, b) => a.path.localeCompare(b.path))) {
    const ignored = Boolean(f.ignored);
    if (ignored && !includeIgnored) continue;
    const parts = f.path.split("/");
    const name = parts[parts.length - 1] ?? f.path;
    const gitStatus = fileGitStatus(f);
    const sizeBytes = f.workingContent.length;

    flatFiles.push({ path: f.path, name, gitStatus, ignored, sizeBytes });

    const fileNode: TreeNode = {
      name,
      path: f.path,
      isDir: false,
      gitStatus,
      hasChanges: gitStatus !== null,
      ignored,
      sizeBytes,
      children: [],
    };

    if (parts.length === 1) {
      rootChildren.push(fileNode);
    } else {
      const parent = ensureDir(parts.slice(0, -1).join("/"), ignored);
      parent.children.push(fileNode);
    }
  }

  const sortAndBubble = (nodes: TreeNode[]): boolean => {
    nodes.sort((a, b) => {
      if (a.isDir !== b.isDir) return a.isDir ? -1 : 1;
      return a.name.localeCompare(b.name);
    });
    let anyChanged = false;
    for (const n of nodes) {
      if (n.isDir) {
        n.hasChanges = sortAndBubble(n.children);
      }
      if (n.hasChanges || n.gitStatus !== null) anyChanged = true;
    }
    return anyChanged;
  };
  sortAndBubble(rootChildren);

  return {
    rootName: "atlas",
    includeIgnored,
    totalFiles: flatFiles.length,
    tree: rootChildren,
    flatFiles,
  };
}

// ------------------------------------------------------------ Spec & Spec Diff

function specIdFromRel(rel: string): string {
  const withoutPrefix = rel.replace(/^\.spec\//, "").replace(/\.json$/, "");
  if (withoutPrefix === "index") return "";
  if (withoutPrefix.endsWith("/index")) return withoutPrefix.slice(0, -"/index".length);
  return withoutPrefix;
}

function loadSpecMapForSource(source: string): Map<string, { file: string; item: SpecItem }> {
  const out = new Map<string, { file: string; item: SpecItem }>();
  for (const f of virtualFs.values()) {
    if (!f.path.startsWith(".spec/") || !f.path.endsWith(".json")) continue;
    const raw = source === "HEAD" || source === "main" ? f.headContent : f.workingContent;
    if (raw === null) continue;
    try {
      const parsed = JSON.parse(raw) as SpecItem;
      out.set(specIdFromRel(f.path), { file: f.path, item: parsed });
    } catch {
      // handled in problems if invalid
    }
  }

  if ((source === "working" && reworkActive) || source === "rework") {
    for (const [itemId, rwItem] of reworkItems.entries()) {
      const existingFile =
        out.get(itemId)?.file ?? (itemId === "" ? ".spec/index.json" : `.spec/${itemId}.json`);
      out.set(itemId, { file: existingFile, item: rwItem });
    }
  }

  return out;
}

function buildLoadedSpecPayload(source: string) {
  const map = loadSpecMapForSource(source);
  if (map.size === 0) {
    return {
      hasSpec: false,
      source,
      reworkActive: reworkActive && source === "working",
      reworkedIds: [...reworkItems.keys()],
      nodes: [],
      rootChildrenShared: [],
      rootChildrenOwn: [],
      relations: {},
      assets: {},
      problems: [] as SpecProblem[],
      counts: { items: 0, requirements: 0, deprecated: 0, stories: 0, values: 0, figures: 0 },
    };
  }

  const nodes = new Map<string, BuiltNode>();
  const ensureNode = (id: string): BuiltNode => {
    const found = nodes.get(id);
    if (found) return found;
    const slash = id.lastIndexOf("/");
    const parentId = id === "" ? null : slash === -1 ? "" : id.slice(0, slash);
    const name = slash === -1 ? id : id.slice(slash + 1);
    if (parentId !== null) ensureNode(parentId);
    const created: BuiltNode = {
      id,
      name,
      title: id === "" ? "Spec" : name,
      file: null,
      error: null,
      item: null,
      children: [],
      parent: parentId,
      isReworked: reworkItems.has(id),
    };
    nodes.set(id, created);
    if (parentId !== null) {
      const p = nodes.get(parentId);
      if (p && !p.children.includes(id)) p.children.push(id);
    }
    return created;
  };

  ensureNode("");
  for (const [id, entry] of map.entries()) {
    const n = ensureNode(id);
    n.file = entry.file;
    n.title = entry.item.title;
    n.item = entry.item;
  }

  for (const n of nodes.values()) {
    n.children.sort((a, b) => {
      const na = nodes.get(a);
      const nb = nodes.get(b);
      const oa = na?.item?.order ?? Number.POSITIVE_INFINITY;
      const ob = nb?.item?.order ?? Number.POSITIVE_INFINITY;
      if (oa !== ob) return oa - ob;
      return (na?.title ?? a).localeCompare(nb?.title ?? b);
    });
  }

  const relations: Record<string, string[]> = {};
  const addRel = (a: string, b: string) => {
    if (a === b) return;
    relations[a] = [...new Set([...(relations[a] ?? []), b])];
    relations[b] = [...new Set([...(relations[b] ?? []), a])];
  };

  let reqCount = 0;
  let depCount = 0;
  let storyCount = 0;
  let valCount = 0;
  let figCount = 0;
  let itemCount = 0;

  for (const n of nodes.values()) {
    if (n.id !== "" && n.file !== null) itemCount++;
    const it = n.item;
    if (!it) continue;
    for (const r of it.related ?? []) addRel(n.id, r);
    for (const st of it.stories ?? []) {
      if (st.deprecation || it.deprecation) depCount++;
      else storyCount++;
      for (const rr of st.requirements ?? []) addRel(`#${st.id}`, rr);
      for (const rl of st.related ?? []) addRel(`#${st.id}`, rl);
    }
    for (const rq of it.requirements ?? []) {
      if (rq.deprecation || it.deprecation) depCount++;
      else reqCount++;
      for (const rl of rq.related ?? []) addRel(`#${rq.id}`, rl);
    }
    for (const vl of it.values ?? []) {
      if (vl.deprecation || it.deprecation) depCount++;
      else valCount++;
      for (const rl of vl.related ?? []) addRel(`#${vl.id}`, rl);
    }
    for (const fg of it.figures ?? []) {
      if (fg.deprecation || it.deprecation) depCount++;
      else figCount++;
      const fKey = fg.id ? `#${fg.id}` : n.id;
      for (const rl of fg.related ?? []) addRel(fKey, rl);
    }
  }

  const rootChildren = nodes.get("")?.children ?? [];
  const rootChildrenShared = rootChildren.filter((cid) => Boolean(nodes.get(cid)?.item?.shared));
  const rootChildrenOwn = rootChildren.filter((cid) => !nodes.get(cid)?.item?.shared);
  return {
    hasSpec: true,
    source,
    reworkActive: reworkActive && source === "working",
    reworkedIds: [...reworkItems.keys()],
    nodes: [...nodes.values()],
    rootChildrenShared,
    rootChildrenOwn,
    relations,
    assets: {
      "charter/logo.png": charterLogoUrl,
    },
    problems: [] as SpecProblem[],
    counts: {
      items: itemCount,
      requirements: reqCount,
      deprecated: depCount,
      stories: storyCount,
      values: valCount,
      figures: figCount,
    },
  };
}

const LEVEL_RANK: Record<string, number> = { may: 0, should: 1, must: 2 };

function compareDemoSpecs(baseSource: string, targetSource: string) {
  const oldMap = loadSpecMapForSource(baseSource);
  const newMap = loadSpecMapForSource(targetSource);
  const allIds = [...new Set([...newMap.keys(), ...oldMap.keys()])];

  const items = [];
  const weakenedNotices: {
    itemId: string;
    itemTitle: string;
    entryId: string | null;
    message: string;
  }[] = [];

  const counts = {
    items: { added: 0, changed: 0, moved: 0, removed: 0 },
    requirements: { added: 0, changed: 0, moved: 0, removed: 0 },
    stories: { added: 0, changed: 0, moved: 0, removed: 0 },
    values: { added: 0, changed: 0, moved: 0, removed: 0 },
    weakened: 0,
  };

  for (const id of allIds) {
    const oldEntry = oldMap.get(id);
    const newEntry = newMap.get(id);
    if (!oldEntry && !newEntry) continue;

    const oldItem = oldEntry?.item ?? null;
    const newItem = newEntry?.item ?? null;
    const title = newItem?.title ?? oldItem?.title ?? id;
    const file = newEntry?.file ?? oldEntry?.file ?? null;
    const kind = !oldItem ? "added" : !newItem ? "removed" : "changed";

    const fields = [];
    if (oldItem && newItem) {
      for (const f of ["title", "summary", "description"] as const) {
        if ((oldItem[f] ?? null) !== (newItem[f] ?? null)) {
          fields.push({
            field: f,
            before: oldItem[f] ?? null,
            after: newItem[f] ?? null,
            inline:
              oldItem[f] && newItem[f] ? inlineProseDiff(oldItem[f] ?? "", newItem[f] ?? "") : null,
          });
        }
      }
    }

    const oldReqs = new Map((oldItem?.requirements ?? []).map((r) => [r.id, r]));
    const newReqs = new Map((newItem?.requirements ?? []).map((r) => [r.id, r]));
    const reqChanges = [];
    const unchangedRequirements: SpecRequirement[] = [];

    for (const [rid, nr] of newReqs.entries()) {
      const or = oldReqs.get(rid);
      if (!or) {
        counts.requirements.added++;
        reqChanges.push({
          id: rid,
          kind: "added",
          before: null,
          after: nr,
          inlineText: null,
          weakened: null,
          version: null,
          moved: null,
        });
        continue;
      }
      const oldLvl = or.level ?? "must";
      const newLvl = nr.level ?? "must";
      const oldVer = or.version ?? 1;
      const newVer = nr.version ?? 1;
      let weakened: string | null = null;
      if (!or.deprecation && nr.deprecation) {
        weakened = `Deprecated: ${nr.deprecation.reason}`;
      } else if ((LEVEL_RANK[newLvl] ?? 2) < (LEVEL_RANK[oldLvl] ?? 2)) {
        weakened = `Lowered from ${oldLvl} to ${newLvl}.`;
      }

      if (
        or.text === nr.text &&
        oldLvl === newLvl &&
        oldVer === newVer &&
        JSON.stringify(or.deprecation) === JSON.stringify(nr.deprecation) &&
        weakened === null
      ) {
        unchangedRequirements.push(nr);
        continue;
      }

      counts.requirements.changed++;
      const version =
        newVer !== oldVer
          ? {
              kind: "bumped",
              from: oldVer,
              to: newVer,
              reason: nr.history?.find((h) => h.version === oldVer)?.reason ?? null,
            }
          : or.text !== nr.text || oldLvl !== newLvl
            ? { kind: "same", at: newVer }
            : null;

      if (weakened !== null) {
        counts.weakened++;
        weakenedNotices.push({ itemId: id, itemTitle: title, entryId: rid, message: weakened });
      }

      reqChanges.push({
        id: rid,
        kind: "changed",
        before: or,
        after: nr,
        inlineText: or.text !== nr.text ? inlineProseDiff(or.text, nr.text) : null,
        weakened,
        version,
        moved: null,
      });
    }

    for (const [rid, or] of oldReqs.entries()) {
      if (!newReqs.has(rid)) {
        counts.requirements.removed++;
        const msg = `A ${or.level ?? "must"} requirement is deleted. Deprecate it instead, with the reason, so the record stays.`;
        counts.weakened++;
        weakenedNotices.push({ itemId: id, itemTitle: title, entryId: rid, message: msg });
        reqChanges.push({
          id: rid,
          kind: "removed",
          before: or,
          after: null,
          inlineText: null,
          weakened: msg,
          version: null,
          moved: null,
        });
      }
    }

    if (kind === "changed" && fields.length === 0 && reqChanges.length === 0) continue;
    if (kind === "added") counts.items.added++;
    else if (kind === "removed") counts.items.removed++;
    else counts.items.changed++;

    items.push({
      id,
      title,
      file,
      kind,
      movedFrom: null,
      weakened: null,
      fields,
      stories: [],
      requirements: reqChanges,
      values: [],
      figures: [],
      unchangedRequirements,
    });
  }

  return {
    baseLabel: baseSource === "working-disk" ? "Disk (.spec)" : baseSource,
    targetLabel: targetSource === "rework" ? "Rework draft" : targetSource,
    items,
    counts,
    weakenedNotices,
  };
}

// ------------------------------------------------------------ Commit Fixtures

const DEMO_COMMITS = [
  {
    hash: "8f3c91a2e4b01d7c6a5e4f3b2a19081726354455",
    shortHash: "8f3c91a",
    subject: "Enforce hard dev/prod isolation and Fedora RPM dependencies",
    author: "Mads Buch",
    relativeTime: "11 minutes ago",
  },
  {
    hash: "4a1d72b9c3e80f112233445566778899aabbccdd",
    shortHash: "4a1d72b",
    subject: "Wire CodeMirror 6 <atlas-editor> custom element with Git gutter markers",
    author: "Atlas Agent",
    relativeTime: "34 minutes ago",
  },
  {
    hash: "1c9e05f4a8b72d3e4f5a6b7c8d9e0f1a2b3c4d5e",
    shortHash: "1c9e05f",
    subject: "Add Better GitHub .spec validator, semantic diff, and rework engine",
    author: "Atlas Agent",
    relativeTime: "1 hour ago",
  },
];

// ------------------------------------------------------------ Demo PTY Engine

interface DemoPtySession {
  id: string;
  kind: "agent" | "terminal";
  title: string;
  cliId: string;
  command: string;
  workspace: string;
  cwd: string;
  worktreeBranch: string | null;
  running: boolean;
  exitCode: number | null;
  lineBuffer: string;
  scrollbackText: string;
}

type DemoPtyListener = (sessionId: string, text: string) => void;
type DemoPtyExitListener = (sessionId: string, exitCode: number | null) => void;

const demoPtySessions = new Map<string, DemoPtySession>();
let demoPtyCounter = 0;
let ptyOutputListener: DemoPtyListener | null = null;
let ptyExitListener: DemoPtyExitListener | null = null;

export function onDemoPtyEvents(
  onOutput: DemoPtyListener,
  onExit: DemoPtyExitListener,
): void {
  ptyOutputListener = onOutput;
  ptyExitListener = onExit;
}

type DemoExtListener = (payload: { event: string; data: unknown }) => void;
let extEventListener: DemoExtListener | null = null;

export function onDemoExtEvents(listener: DemoExtListener): void {
  extEventListener = listener;
}

interface DemoInstalledExt {
  id: string;
  publisher: string;
  name: string;
  displayName: string;
  version: string;
  description: string;
  enabled: boolean;
  hasRuntime: boolean;
  activeInHost: boolean;
  activationError: string | null;
  entrypoint: string | null;
  installPath: string;
  iconDataUrl: string | null;
  categories: string[];
  themes: {
    id: string;
    label: string;
    extensionId: string;
    isDark: boolean;
    tokens: Record<string, string>;
  }[];
  commands: {
    command: string;
    title: string;
    category: string | null;
    extensionId: string;
  }[];
  languages: {
    id: string;
    aliases: string[];
    extensions: string[];
    extensionId: string;
  }[];
  settings: {
    key: string;
    title: string;
    description: string;
    valueType: string;
    defaultValue: unknown;
    currentValue: unknown;
    enumValues: string[];
    extensionId: string;
  }[];
  snippetsCount: number;
}

const demoExtSettings: Record<string, unknown> = {
  "specCompanion.highlightTodos": true,
  "specCompanion.defaultPrefix": "APP-1",
};

const demoExtensions = new Map<string, DemoInstalledExt>([
  [
    "atlas-labs.spec-companion",
    {
      id: "atlas-labs.spec-companion",
      publisher: "atlas-labs",
      name: "spec-companion",
      displayName: "Tokyo Night & Spec Companion",
      version: "1.0.0",
      description:
        "VS Code extension providing the Tokyo Night color theme, Rust & Elm snippets, live TODO/Spec diagnostics, hover tooltips, status bar summary, and Spec report webview.",
      enabled: true,
      hasRuntime: true,
      activeInHost: true,
      activationError: null,
      entrypoint: "./extension.js",
      installPath: "/home/mads/.config/com.madsbuch.atlas.dev/dev/extensions/atlas-labs.spec-companion-1.0.0",
      iconDataUrl: atlasIconPngUrl,
      categories: ["Themes", "Linters", "Snippets"],
      themes: [
        {
          id: "ext:atlas-labs.spec-companion:Tokyo Night",
          label: "Tokyo Night",
          extensionId: "atlas-labs.spec-companion",
          isDark: true,
          tokens: {
            bg: "#1a1b26",
            "bg-subtle": "#16161e",
            "bg-inset": "#13131a",
            "bg-overlay": "#1f2335",
            fg: "#c0caf5",
            "fg-muted": "#7aa2f7",
            border: "#292e42",
            "border-muted": "#292e42",
            accent: "#7aa2f7",
            "accent-emphasis": "#3d59a1",
            "btn-primary-bg": "#3d59a1",
            "btn-primary-fg": "#ffffff",
            "selection-bg": "#33467c99",
            "syntax-keyword": "#bb9af7",
            "syntax-string": "#9ece6a",
            "syntax-number": "#ff9e64",
            "syntax-comment": "#565f89",
            "syntax-type": "#2ac3de",
            "syntax-function": "#7aa2f7",
            "syntax-property": "#7dcfff",
          },
        },
      ],
      commands: [
        {
          command: "specCompanion.showReport",
          title: "Open Spec & TODO Webview Report",
          category: "Spec Companion",
          extensionId: "atlas-labs.spec-companion",
        },
        {
          command: "specCompanion.insertSpecHeader",
          title: "Insert Spec Citation Comment",
          category: "Spec Companion",
          extensionId: "atlas-labs.spec-companion",
        },
      ],
      languages: [],
      settings: [
        {
          key: "specCompanion.highlightTodos",
          title: "specCompanion.highlightTodos",
          description: "Report inline warning diagnostics on TODO and FIXME comments.",
          valueType: "boolean",
          defaultValue: true,
          currentValue: true,
          enumValues: [],
          extensionId: "atlas-labs.spec-companion",
        },
        {
          key: "specCompanion.defaultPrefix",
          title: "specCompanion.defaultPrefix",
          description: "Default requirement ID inserted by Insert Spec Citation Comment.",
          valueType: "string",
          defaultValue: "APP-1",
          currentValue: "APP-1",
          enumValues: [],
          extensionId: "atlas-labs.spec-companion",
        },
      ],
      snippetsCount: 3,
    },
  ],
]);

const DEMO_MARKETPLACE = [
  {
    id: "dracula-theme.theme-dracula",
    namespace: "dracula-theme",
    name: "theme-dracula",
    displayName: "Dracula Official",
    version: "2.25.1",
    description: "Official Dracula Theme. A dark theme for many editors, shells, and more.",
    downloadCount: 4820190,
    iconUrl: null,
    downloadUrl: "demo://dracula",
  },
  {
    id: "usernamehw.errorlens",
    namespace: "usernamehw",
    name: "errorlens",
    displayName: "Error Lens",
    version: "3.20.0",
    description: "Improve highlighting of errors, warnings and other language diagnostics.",
    downloadCount: 3510420,
    iconUrl: null,
    downloadUrl: "demo://errorlens",
  },
  {
    id: "elmTooling.elm-ls-vscode",
    namespace: "elmTooling",
    name: "elm-ls-vscode",
    displayName: "Elm",
    version: "2.9.0",
    description: "Elm language support, snippets, diagnostics and formatting for VS Code.",
    downloadCount: 412890,
    iconUrl: null,
    downloadUrl: "demo://elm",
  },
  {
    id: "rust-lang.rust-analyzer",
    namespace: "rust-lang",
    name: "rust-analyzer",
    displayName: "rust-analyzer",
    version: "0.3.2240",
    description: "Rust language support for Visual Studio Code.",
    downloadCount: 6180300,
    iconUrl: null,
    downloadUrl: "demo://rust-analyzer",
  },
];

function buildDemoExtensionsSnapshot() {
  const list = [...demoExtensions.values()].map((ext) => ({
    ...ext,
    activeInHost: ext.enabled && ext.hasRuntime,
    settings: ext.settings.map((s) => ({
      ...s,
      currentValue: demoExtSettings[s.key] ?? s.defaultValue,
    })),
  }));
  const enabled = list.filter((e) => e.enabled);
  return {
    extensions: list,
    themes: enabled.flatMap((e) => e.themes),
    snippets: enabled.some((e) => e.id === "atlas-labs.spec-companion")
      ? [
          {
            language: "rust",
            prefix: "tauricmd",
            label: "Tauri Async Command",
            body: "#[tauri::command]\nasync fn ${1:cmd}() -> AtlasResult<String> {\n    $0\n}",
            description: "Create an async Tauri command handler",
            extensionId: "atlas-labs.spec-companion",
          },
          {
            language: "elm",
            prefix: "elmview",
            label: "Elm View Function",
            body: "${1:viewPart} : Model -> Html Msg\n${1:viewPart} model =\n    div [] [ text \"${0:Hello}\" ]",
            description: "Create a typed Elm Html view function",
            extensionId: "atlas-labs.spec-companion",
          },
        ]
      : [],
    commands: enabled.flatMap((e) => e.commands),
    languages: enabled.flatMap((e) => e.languages),
    settings: demoExtSettings,
    hostRuntime: "bun",
  };
}

function emitDemoPty(session: DemoPtySession, text: string): void {
  session.scrollbackText += text;
  ptyOutputListener?.(session.id, text);
}

const DEMO_AGENT_CLIS = [
  {
    id: "agy",
    name: "Antigravity",
    command: "agy",
    description: "Google Antigravity interactive CLI agent",
    installed: true,
    resolvedPath: "/home/mads/.local/bin/agy",
  },
  {
    id: "pi",
    name: "Pi",
    command: "pi",
    description: "Pi terminal coding agent CLI",
    installed: true,
    resolvedPath: "/home/mads/.bun/bin/pi",
  },
  {
    id: "claude",
    name: "Claude Code",
    command: "claude",
    description: "Anthropic Claude Code interactive terminal agent",
    installed: true,
    resolvedPath: "/home/mads/.local/bin/claude",
  },
  {
    id: "opencode",
    name: "OpenCode",
    command: "opencode",
    description: "OpenCode terminal coding agent",
    installed: true,
    resolvedPath: "/home/mads/.local/bin/opencode",
  },
  {
    id: "codex",
    name: "Codex",
    command: "codex",
    description: "OpenAI Codex terminal coding agent",
    installed: false,
    resolvedPath: null,
  },
  {
    id: "custom",
    name: "Custom CLI",
    command: "",
    description: "Run any custom agent CLI command or flags",
    installed: true,
    resolvedPath: null,
  },
];

function agentBanner(cliId: string, command: string, cwd: string, wtBranch: string | null): string {
  const accent =
    cliId === "agy"
      ? "\x1b[1;36m"
      : cliId === "claude"
        ? "\x1b[1;33m"
        : cliId === "pi"
          ? "\x1b[1;35m"
          : "\x1b[1;32m";
  const wtLine = wtBranch
    ? `\r\n  \x1b[90mworktree:\x1b[0m \x1b[35m${wtBranch}\x1b[0m (${cwd})`
    : `\r\n  \x1b[90mworkspace:\x1b[0m ${cwd}`;
  return (
    `${accent}╭──────────────────────────────────────────────────────────────╮\x1b[0m\r\n` +
    `${accent}│\x1b[0m  \x1b[1m${command}\x1b[0m · interactive PTY session (browser preview)        ${accent}│\x1b[0m\r\n` +
    `${accent}╰──────────────────────────────────────────────────────────────╯\x1b[0m` +
    `${wtLine}\r\n` +
    `  \x1b[90mTip: In \`bun run app\` (Tauri), this attaches directly to the real OS PTY.\x1b[0m\r\n\r\n` +
    `${accent}❯\x1b[0m `
  );
}

function shellPrompt(): string {
  return `\x1b[1;32mmads@fedora\x1b[0m \x1b[1;34m~/my-apps/atlas\x1b[0m \x1b[33m(feat/agent-watcher)\x1b[0m % `;
}

function ensureInitialDemoAgent(): void {
  if (demoPtySessions.size > 0) return;
  demoPtyCounter = 1;
  const initial: DemoPtySession = {
    id: "agent-1",
    kind: "agent",
    title: "Antigravity · watcher spec",
    cliId: "agy",
    command: "agy",
    workspace: DEMO_WORKSPACE,
    cwd: DEMO_WORKSPACE,
    worktreeBranch: null,
    running: true,
    exitCode: null,
    lineBuffer: "",
    scrollbackText: "",
  };
  initial.scrollbackText =
    agentBanner("agy", "agy", DEMO_WORKSPACE, null) +
    "Update GIT-1 in .spec/git.json and watcher.rs to report touched file paths\r\n" +
    "\x1b[90m  ✓ Read .spec/git.json (8 requirements)\r\n" +
    "  ✓ Bumped GIT-1 to v2 with history reason\r\n" +
    "  ✓ Updated src-tauri/src/watcher.rs (+2 -1)\x1b[0m\r\n\r\n" +
    "\x1b[1;36m❯\x1b[0m ";
  demoPtySessions.set(initial.id, initial);
}

function handleDemoPtyInput(session: DemoPtySession, rawData: string): void {
  if (!session.running) return;
  // Strip bracketed paste markers in demo echo.
  const cleaned = rawData.replace(/\x1b\[200~/g, "").replace(/\x1b\[201~/g, "");

  for (const ch of cleaned) {
    if (ch === "\r" || ch === "\n") {
      emitDemoPty(session, "\r\n");
      const line = session.lineBuffer.trim();
      session.lineBuffer = "";
      if (session.kind === "terminal") {
        runDemoShellCommand(session, line);
      } else {
        runDemoAgentTurn(session, line);
      }
    } else if (ch === "\x7f" || ch === "\b") {
      if (session.lineBuffer.length > 0) {
        session.lineBuffer = session.lineBuffer.slice(0, -1);
        emitDemoPty(session, "\b \b");
      }
    } else if (ch === "\x03") {
      session.lineBuffer = "";
      emitDemoPty(
        session,
        "^C\r\n" + (session.kind === "terminal" ? shellPrompt() : "\x1b[1;36m❯\x1b[0m "),
      );
    } else {
      session.lineBuffer += ch;
      emitDemoPty(session, ch);
    }
  }
}

function runDemoShellCommand(session: DemoPtySession, cmd: string): void {
  if (cmd === "") {
    emitDemoPty(session, shellPrompt());
    return;
  }
  if (cmd === "clear") {
    session.scrollbackText = "";
    emitDemoPty(session, "\x1b[2J\x1b[H" + shellPrompt());
    return;
  }
  if (cmd === "exit") {
    session.running = false;
    session.exitCode = 0;
    emitDemoPty(session, "\x1b[90m[process exited with code 0]\x1b[0m\r\n");
    ptyExitListener?.(session.id, 0);
    return;
  }
  if (cmd === "ls" || cmd === "ls -la") {
    emitDemoPty(
      session,
      "\x1b[1;34m.spec/\x1b[0m  \x1b[1;34msrc/\x1b[0m  \x1b[1;34msrc-tauri/\x1b[0m  \x1b[1;34mtests/\x1b[0m  CLAUDE.md  README.md  elm.json  package.json\r\n" +
        shellPrompt(),
    );
    return;
  }
  if (cmd.startsWith("git status")) {
    emitDemoPty(
      session,
      "On branch feat/agent-watcher\r\nChanges to be committed:\r\n  \x1b[32mmodified:   .spec/git.json\x1b[0m\r\nChanges not staged for commit:\r\n  \x1b[33mmodified:   src-tauri/src/watcher.rs\x1b[0m\r\nUntracked files:\r\n  \x1b[31msrc-tauri/src/agent_activity.rs\x1b[0m\r\n" +
        shellPrompt(),
    );
    return;
  }
  if (cmd.startsWith("bun test")) {
    emitDemoPty(
      session,
      "\x1b[32m✓\x1b[0m Atlas .spec conformance (4 pass, 0 fail)\r\n" + shellPrompt(),
    );
    return;
  }
  emitDemoPty(
    session,
    `\x1b[90m[demo shell]\x1b[0m executed: ${cmd}\r\n` + shellPrompt(),
  );
}

function runDemoAgentTurn(session: DemoPtySession, prompt: string): void {
  if (prompt === "") {
    emitDemoPty(session, "\x1b[1;36m❯\x1b[0m ");
    return;
  }
  if (prompt === "/exit" || prompt === "exit") {
    session.running = false;
    session.exitCode = 0;
    emitDemoPty(session, "\x1b[90m[agent session ended]\x1b[0m\r\n");
    ptyExitListener?.(session.id, 0);
    return;
  }
  const preview = prompt.length > 90 ? `${prompt.slice(0, 90)}…` : prompt;
  emitDemoPty(
    session,
    `\x1b[90m  ● ${session.command} received (${prompt.length} chars): "${preview}"\x1b[0m\r\n` +
      `  \x1b[32m✓\x1b[0m Ready in ${session.cwd}. (Run \`bun run app\` for live OS PTY execution.)\r\n\r\n` +
      `\x1b[1;36m❯\x1b[0m `,
  );
}

// ------------------------------------------------------------ Public Dispatch

export function handleDemoCommand(cmd: string, args: Record<string, unknown>): unknown {
  initDemoFilesystem();

  switch (cmd) {
    case "get_bootstrap":
    case "open_workspace":
      return {
        workspace: {
          path: typeof args.path === "string" && args.path !== "" ? args.path : DEMO_WORKSPACE,
          name: "atlas",
          isGitRepo: true,
          hasSpec: true,
        },
        recentWorkspaces: [DEMO_WORKSPACE, "/home/mads/my-apps/better-github"],
        theme: activeTheme,
        isDev: true,
      };

    case "browse_directories":
      return {
        currentPath: "/home/mads/my-apps",
        parentPath: "/home/mads",
        canOpenCurrent: true,
        entries: [
          { name: "atlas", path: DEMO_WORKSPACE, isGitRepo: true, hasSpec: true },
          {
            name: "better-github",
            path: "/home/mads/my-apps/better-github",
            isGitRepo: true,
            hasSpec: true,
          },
          {
            name: "commonplace",
            path: "/home/mads/my-apps/commonplace",
            isGitRepo: true,
            hasSpec: true,
          },
          {
            name: "wallstreet",
            path: "/home/mads/my-apps/wallstreet",
            isGitRepo: true,
            hasSpec: true,
          },
        ],
      };

    case "set_theme":
      activeTheme = typeof args.theme === "string" ? args.theme : "system";
      return activeTheme;

    case "list_files":
      return buildDemoFileTree(Boolean(args.includeIgnored));

    case "read_file": {
      const path = typeof args.path === "string" ? args.path : "README.md";
      const file = virtualFs.get(path);
      if (!file) throw new Error(`File "${path}" not found in demo workspace.`);
      const name = path.split("/").pop() ?? path;
      if (file.imageDataUrl && file.imageMime) {
        const isSvg = file.imageMime === "image/svg+xml";
        const diff = isSvg
          ? diffTextContents(file.headContent, file.workingContent)
          : { gutter: [] };
        return {
          path,
          name,
          language: isSvg ? "html" : "image",
          sizeBytes: isSvg ? file.workingContent.length : 3811,
          editable: isSvg,
          uneditableReason: null,
          isImage: true,
          imageMime: file.imageMime,
          imageDataUrl: file.imageDataUrl,
          content: isSvg ? file.workingContent : "",
          diskVersion: hashVersion(file.workingContent),
          gutter: diff.gutter,
        };
      }
      if (file.binary) {
        return {
          path,
          name,
          language: "plain",
          sizeBytes: 4182,
          editable: false,
          uneditableReason: "Binary file cannot be opened as editable text.",
          isImage: false,
          imageMime: null,
          imageDataUrl: null,
          content: "",
          diskVersion: "binary:1",
          gutter: [],
        };
      }
      const diff = diffTextContents(file.headContent, file.workingContent);
      return {
        path,
        name,
        language: detectLanguage(path),
        sizeBytes: file.workingContent.length,
        editable: true,
        uneditableReason: null,
        isImage: false,
        imageMime: null,
        imageDataUrl: null,
        content: file.workingContent,
        diskVersion: hashVersion(file.workingContent),
        gutter: diff.gutter,
      };
    }

    case "write_file": {
      const path = typeof args.path === "string" ? args.path : "README.md";
      const content = typeof args.content === "string" ? args.content : "";
      const existing = virtualFs.get(path);
      if (existing) {
        existing.workingContent = content;
      } else {
        virtualFs.set(path, {
          path,
          headContent: null,
          indexContent: null,
          workingContent: content,
        });
      }
      return handleDemoCommand("read_file", { path });
    }

    case "create_file": {
      const path = typeof args.path === "string" ? args.path.trim() : "";
      if (path === "") throw new Error("File path cannot be empty.");
      if (virtualFs.has(path)) throw new Error(`"${path}" already exists.`);
      virtualFs.set(path, {
        path,
        headContent: null,
        indexContent: null,
        workingContent: "",
      });
      return handleDemoCommand("read_file", { path });
    }

    case "git_overview": {
      const mode = typeof args.mode === "string" ? args.mode : "working";
      const target = typeof args.target === "string" ? args.target : "";
      const changedFiles = [];
      const folderTotals = new Map<
        string,
        { folder: string; fileCount: number; additions: number; deletions: number }
      >();
      let totalAdditions = 0;
      let totalDeletions = 0;

      for (const f of [...virtualFs.values()].sort((a, b) => a.path.localeCompare(b.path))) {
        if (f.ignored) continue;
        const status =
          mode === "commit"
            ? f.path === "src-tauri/src/watcher.rs" || f.path === ".spec/dev-builds.json"
              ? "modified"
              : null
            : fileGitStatus(f, mode);
        if (!status) continue;

        const baseText = mode === "unstaged" ? f.indexContent : f.headContent;
        const targetText = mode === "staged" ? f.indexContent : f.workingContent;
        const stats = f.binary
          ? { additions: 0, deletions: 0 }
          : diffTextContents(baseText, targetText);

        totalAdditions += stats.additions;
        totalDeletions += stats.deletions;

        const slash = f.path.lastIndexOf("/");
        const folder = slash === -1 ? "(root)" : f.path.slice(0, slash);
        const curFolder = folderTotals.get(folder) ?? {
          folder,
          fileCount: 0,
          additions: 0,
          deletions: 0,
        };
        curFolder.fileCount += 1;
        curFolder.additions += stats.additions;
        curFolder.deletions += stats.deletions;
        folderTotals.set(folder, curFolder);

        changedFiles.push({
          path: f.path,
          oldPath: null,
          folder,
          status,
          staged: f.headContent !== f.indexContent,
          unstaged: f.indexContent !== f.workingContent || (f.headContent === null && f.indexContent === null),
          additions: stats.additions,
          deletions: stats.deletions,
          isSpec: f.path.startsWith(".spec/"),
          isBinary: Boolean(f.binary),
        });
      }

      const folders = [...folderTotals.values()].sort(
        (a, b) => b.additions + b.deletions - (a.additions + a.deletions),
      );
      const hasSpecChange = changedFiles.some((cf) => cf.isSpec);

      const compareLabel =
        mode === "staged"
          ? "Staged changes vs HEAD"
          : mode === "unstaged"
            ? "Unstaged working tree vs Index"
            : mode === "branch" && target !== ""
              ? `Working tree vs ${target}`
              : mode === "commit" && target !== ""
                ? `Commit ${target.slice(0, 7)}`
                : "Working tree + staged vs HEAD";

      return {
        isRepo: true,
        branch: "feat/agent-watcher",
        headShort: "8f3c91a",
        upstream: "origin/feat/agent-watcher",
        ahead: 2,
        behind: 0,
        mode,
        target,
        compareLabel,
        branches: ["main", "feat/agent-watcher", "spec/live-telemetry"],
        recentCommits: DEMO_COMMITS,
        files: changedFiles,
        folders,
        totalAdditions,
        totalDeletions,
        specDiff: hasSpecChange ? compareDemoSpecs("HEAD", "working") : null,
      };
    }

    case "git_file_diff": {
      const mode = typeof args.mode === "string" ? args.mode : "working";
      const path = typeof args.path === "string" ? args.path : "";
      const f = virtualFs.get(path);
      if (!f) throw new Error(`Changed file "${path}" not found.`);
      const baseText = mode === "unstaged" ? f.indexContent : f.headContent;
      const targetText = mode === "staged" ? f.indexContent : f.workingContent;
      const diff = diffTextContents(baseText, targetText);
      const isSpec = path.startsWith(".spec/") && path.endsWith(".json");
      const specItemChange = isSpec
        ? (compareDemoSpecs("HEAD", "working").items.find(
            (it) => it.id === specIdFromRel(path),
          ) ?? null)
        : null;

      return {
        path,
        oldPath: null,
        status: fileGitStatus(f, mode) ?? "modified",
        additions: diff.additions,
        deletions: diff.deletions,
        isBinary: Boolean(f.binary),
        isSpec,
        hunks: diff.hunks,
        specItemChange,
      };
    }

    case "load_spec": {
      const source = typeof args.source === "string" && args.source !== "" ? args.source : "working";
      return buildLoadedSpecPayload(source);
    }

    case "compare_specs": {
      const baseSource = typeof args.baseSource === "string" ? args.baseSource : "HEAD";
      const targetSource = typeof args.targetSource === "string" ? args.targetSource : "working";
      return compareDemoSpecs(baseSource, targetSource);
    }

    case "set_rework_active": {
      reworkActive = Boolean(args.active);
      return buildLoadedSpecPayload("working");
    }

    case "save_rework_item": {
      const itemId = typeof args.itemId === "string" ? args.itemId : "";
      const item = args.item as SpecItem;
      reworkActive = true;
      reworkItems.set(itemId, item);
      return buildLoadedSpecPayload("working");
    }

    case "revert_rework_item": {
      const itemId = typeof args.itemId === "string" ? args.itemId : "";
      reworkItems.delete(itemId);
      return buildLoadedSpecPayload("working");
    }

    case "discard_rework": {
      reworkActive = false;
      reworkItems = new Map();
      return buildLoadedSpecPayload("working");
    }

    case "review_rework": {
      const note = typeof args.note === "string" ? args.note : "";
      const diff = compareDemoSpecs("working-disk", "rework");
      const changedFiles = [...reworkItems.keys()].map((id) =>
        id === "" ? ".spec/index.json" : `.spec/${id}.json`,
      );
      const handoverPrompt = [
        "Update the spec of atlas, and the code to match it.",
        "",
        `Changed files: ${changedFiles.join(", ")}`,
        ...(note.trim() !== "" ? ["", `Note: ${note.trim()}`] : []),
        "",
        ...[...reworkItems.entries()].map(
          ([id, item]) =>
            `### ${id === "" ? ".spec/index.json" : `.spec/${id}.json`}\n\n${JSON.stringify(item, null, 2)}`,
        ),
      ].join("\n");

      return {
        diff,
        reconcile: [],
        handoverPrompt,
        changedFiles,
      };
    }

    case "prepare_spec_task": {
      const kind = typeof args.kind === "string" ? args.kind : "write";
      const isConsistency = kind === "consistency";
      const briefPath = isConsistency
        ? "/tmp/atlas-spec-prompts/atlas-spec-consistency.md"
        : "/tmp/atlas-spec-prompts/atlas-improve-spec.md";
      return {
        title: isConsistency ? "Check .spec consistency" : "Improve .spec",
        briefPath,
        prompt: isConsistency
          ? `Check that the \`.spec/\` specification of \`atlas\` agrees with itself.\n\n1. Read the complete standalone consistency-check briefing, \`.spec\` format guide (\`spec-llms.txt\`), current outline, and JSON Schema prepared on disk at \`${briefPath}\` (upstream nexus: https://github.com/madsbuch/specs).\n2. Read every \`.json\` item in \`.spec/\` (deprecated entries included), bring \`related\` pointers up to date, report contradictions without settling them silently, and validate against \`/tmp/atlas-spec-prompts/spec.schema.json\`.`
          : `Improve the spec of \`atlas\`: the \`.spec/\` folder at its root.\n\n1. Read the complete standalone \`.spec\` briefing and JSON Schema prepared on disk at \`${briefPath}\` and \`/tmp/atlas-spec-prompts/spec.schema.json\` (upstream nexus: https://github.com/madsbuch/specs, local nexus: \`/home/mads/my-apps/specs\`).\n2. Reconcile \`.spec/\` following "Write little", keep existing IDs, never delete entries, and cite live requirement IDs on standalone \`Spec: <ID>\` comment lines.`,
      };
    }

    case "apply_rework_to_disk": {
      for (const [id, item] of reworkItems.entries()) {
        const relPath = id === "" ? ".spec/index.json" : `.spec/${id}.json`;
        const formatted = `${JSON.stringify(item, null, 2)}\n`;
        const existing = virtualFs.get(relPath);
        if (existing) {
          existing.workingContent = formatted;
        } else {
          virtualFs.set(relPath, {
            path: relPath,
            headContent: null,
            indexContent: null,
            workingContent: formatted,
          });
        }
      }
      reworkActive = false;
      reworkItems = new Map();
      return buildLoadedSpecPayload("working");
    }

    case "list_agent_clis":
      return DEMO_AGENT_CLIS;

    case "list_pty_sessions": {
      ensureInitialDemoAgent();
      return [...demoPtySessions.values()].map(({ lineBuffer: _lb, scrollbackText: _sb, ...s }) => s);
    }

    case "spawn_agent_session": {
      ensureInitialDemoAgent();
      const req = (args.request ?? {}) as Record<string, unknown>;
      const cliId = typeof req.cliId === "string" ? req.cliId : "agy";
      const command = typeof req.command === "string" && req.command.trim() !== "" ? req.command.trim() : cliId;
      const useWorktree = Boolean(req.useWorktree);
      const wtBranch =
        useWorktree && typeof req.worktreeBranch === "string" && req.worktreeBranch.trim() !== ""
          ? req.worktreeBranch.trim()
          : null;
      const cwd = wtBranch
        ? `/home/mads/my-apps/.atlas-worktrees/atlas-${wtBranch.replace(/[^a-zA-Z0-9_-]/g, "-")}`
        : DEMO_WORKSPACE;

      demoPtyCounter += 1;
      const id = `agent-${demoPtyCounter}`;
      const rawTitle = typeof req.title === "string" ? req.title.trim() : "";
      const title = rawTitle !== "" ? rawTitle : `${command} #${demoPtyCounter}`;

      const session: DemoPtySession = {
        id,
        kind: "agent",
        title,
        cliId,
        command,
        workspace: DEMO_WORKSPACE,
        cwd,
        worktreeBranch: wtBranch,
        running: true,
        exitCode: null,
        lineBuffer: "",
        scrollbackText: "",
      };
      demoPtySessions.set(id, session);
      emitDemoPty(session, agentBanner(cliId, command, cwd, wtBranch));

      if (typeof req.initialPrompt === "string" && req.initialPrompt.trim() !== "") {
        const p = req.initialPrompt.trim();
        setTimeout(() => {
          handleDemoPtyInput(session, `${p}\r`);
        }, 120);
      }

      const { lineBuffer: _lb, scrollbackText: _sb, ...summary } = session;
      return summary;
    }

    case "spawn_shell_session": {
      ensureInitialDemoAgent();
      demoPtyCounter += 1;
      const id = `term-${demoPtyCounter}`;
      const title =
        typeof args.title === "string" && args.title.trim() !== ""
          ? args.title.trim()
          : `zsh #${demoPtyCounter}`;
      const session: DemoPtySession = {
        id,
        kind: "terminal",
        title,
        cliId: "shell",
        command: "/bin/zsh",
        workspace: DEMO_WORKSPACE,
        cwd: DEMO_WORKSPACE,
        worktreeBranch: null,
        running: true,
        exitCode: null,
        lineBuffer: "",
        scrollbackText: "",
      };
      demoPtySessions.set(id, session);
      emitDemoPty(
        session,
        `\x1b[90mAtlas built-in terminal (demo zsh) — try \`ls\`, \`git status\`, \`bun test\`, or \`clear\`\x1b[0m\r\n` +
          shellPrompt(),
      );
      const { lineBuffer: _lb, scrollbackText: _sb, ...summary } = session;
      return summary;
    }

    case "pty_scrollback": {
      ensureInitialDemoAgent();
      const sid = typeof args.sessionId === "string" ? args.sessionId : "";
      const found = demoPtySessions.get(sid);
      if (!found || found.scrollbackText === "") return "";
      const bytes = new TextEncoder().encode(found.scrollbackText);
      let bin = "";
      for (const b of bytes) bin += String.fromCharCode(b);
      return btoa(bin);
    }

    case "pty_write": {
      const sid = typeof args.sessionId === "string" ? args.sessionId : "";
      const data = typeof args.data === "string" ? args.data : "";
      const found = demoPtySessions.get(sid);
      if (found) handleDemoPtyInput(found, data);
      return null;
    }

    case "pty_send_prompt": {
      const sid = typeof args.sessionId === "string" ? args.sessionId : "";
      const prompt = typeof args.prompt === "string" ? args.prompt : "";
      const submit = Boolean(args.submit);
      const found = demoPtySessions.get(sid);
      if (found) {
        handleDemoPtyInput(found, submit ? `${prompt}\r` : prompt);
      }
      return null;
    }

    case "pty_resize":
      return null;

    case "pty_stop": {
      const sid = typeof args.sessionId === "string" ? args.sessionId : "";
      const found = demoPtySessions.get(sid);
      if (found && found.running) {
        found.running = false;
        found.exitCode = 130;
        emitDemoPty(found, "\r\n\x1b[31m[terminated]\x1b[0m\r\n");
        ptyExitListener?.(sid, 130);
      }
      return null;
    }

    case "pty_close": {
      const sid = typeof args.sessionId === "string" ? args.sessionId : "";
      demoPtySessions.delete(sid);
      return null;
    }

    case "list_extensions": {
      setTimeout(() => {
        const companionOn = demoExtensions.get("atlas-labs.spec-companion")?.enabled;
        extEventListener?.({
          event: "statusBar",
          data: {
            items: companionOn
              ? [
                  {
                    id: "sb-1",
                    text: "◈ Spec Companion: active",
                    tooltip: "Click to open Spec Companion Webview Report",
                    command: "specCompanion.showReport",
                  },
                ]
              : [],
          },
        });
      }, 40);
      return buildDemoExtensionsSnapshot();
    }

    case "search_marketplace": {
      const q = (typeof args.query === "string" ? args.query : "").trim().toLowerCase();
      if (q === "") return DEMO_MARKETPLACE;
      return DEMO_MARKETPLACE.filter(
        (m) =>
          m.id.toLowerCase().includes(q) ||
          m.displayName.toLowerCase().includes(q) ||
          m.description.toLowerCase().includes(q),
      );
    }

    case "install_marketplace_extension": {
      const ns = typeof args.namespace === "string" ? args.namespace : "demo";
      const nm = typeof args.name === "string" ? args.name : "ext";
      const id = `${ns}.${nm}`;
      const found = DEMO_MARKETPLACE.find((m) => m.id === id);
      const themes =
        id === "dracula-theme.theme-dracula"
          ? [
              {
                id: "ext:dracula-theme.theme-dracula:Dracula",
                label: "Dracula",
                extensionId: id,
                isDark: true,
                tokens: {
                  bg: "#282a36",
                  "bg-subtle": "#21222c",
                  "bg-inset": "#191a21",
                  "bg-overlay": "#343746",
                  fg: "#f8f8f2",
                  "fg-muted": "#bd93f9",
                  border: "#44475a",
                  "border-muted": "#44475a",
                  accent: "#bd93f9",
                  "accent-emphasis": "#ff79c6",
                  "syntax-keyword": "#ff79c6",
                  "syntax-string": "#f1fa8c",
                  "syntax-number": "#bd93f9",
                  "syntax-comment": "#6272a4",
                  "syntax-type": "#8be9fd",
                  "syntax-function": "#50fa7b",
                  "syntax-property": "#ffb86c",
                },
              },
            ]
          : [];
      demoExtensions.set(id, {
        id,
        publisher: ns,
        name: nm,
        displayName: found?.displayName ?? nm,
        version: found?.version ?? "1.0.0",
        description: found?.description ?? "Installed from Open VSX.",
        enabled: true,
        hasRuntime: themes.length === 0,
        activeInHost: themes.length === 0,
        activationError: null,
        entrypoint: themes.length === 0 ? "./extension.js" : null,
        installPath: `/home/mads/.config/com.madsbuch.atlas.dev/dev/extensions/${id}`,
        iconDataUrl: null,
        categories: themes.length > 0 ? ["Themes"] : ["Programming Languages"],
        themes,
        commands: [],
        languages: [],
        settings: [],
        snippetsCount: 0,
      });
      extEventListener?.({
        event: "output",
        data: { channel: "Extension Host", line: `Installed & activated ${id}` },
      });
      return buildDemoExtensionsSnapshot();
    }

    case "install_starter_pack":
    case "import_vscode_extensions":
    case "install_vsix_path":
      return buildDemoExtensionsSnapshot();

    case "toggle_extension": {
      const extId = typeof args.extensionId === "string" ? args.extensionId : "";
      const en = Boolean(args.enabled);
      const ext = demoExtensions.get(extId);
      if (ext) ext.enabled = en;
      return buildDemoExtensionsSnapshot();
    }

    case "remove_extension": {
      const extId = typeof args.extensionId === "string" ? args.extensionId : "";
      demoExtensions.delete(extId);
      return buildDemoExtensionsSnapshot();
    }

    case "update_extension_setting": {
      const key = typeof args.key === "string" ? args.key : "";
      if (key !== "") demoExtSettings[key] = args.value;
      return buildDemoExtensionsSnapshot();
    }

    case "ext_sync_document": {
      const path = typeof args.path === "string" ? args.path : "";
      const content = typeof args.content === "string" ? args.content : "";
      const lines = content.split("\n");
      const diags = [];
      let specRefs = 0;
      for (let i = 0; i < lines.length; i++) {
        const line = lines[i] ?? "";
        const m = line.match(/Spec:\s*([A-Z]+-\d+(?:,\s*[A-Z]+-\d+)*)/);
        if (m?.[1]) specRefs += m[1].split(",").length;
        if (demoExtSettings["specCompanion.highlightTodos"] !== false) {
          const idx = line.search(/\b(TODO|FIXME)\b/);
          if (idx >= 0) {
            diags.push({
              line: i + 1,
              col: idx + 1,
              endLine: i + 1,
              endCol: line.length + 1,
              message: "Pending TODO/FIXME tracked by Spec Companion",
              severity: "warning",
              source: "spec-companion",
            });
          }
        }
      }
      extEventListener?.({ event: "diagnostics", data: { path, diagnostics: diags } });
      extEventListener?.({
        event: "statusBar",
        data: {
          items: [
            {
              id: "sb-1",
              text: `◈ Specs cited: ${specRefs} · TODOs: ${diags.length}`,
              tooltip: "Click to open Spec Companion Webview Report",
              command: "specCompanion.showReport",
            },
          ],
        },
      });
      return null;
    }

    case "ext_execute_command": {
      const cmd = typeof args.command === "string" ? args.command : "";
      if (cmd === "specCompanion.showReport") {
        extEventListener?.({
          event: "webview",
          data: {
            id: "wv-1",
            viewType: "specCompanionReport",
            title: "Spec Companion — Live Extension Webview",
            html: `<div style="font-family:system-ui,sans-serif;padding:18px;line-height:1.5">
              <h2 style="margin-top:0">Spec Companion (Running in Atlas Extension Host)</h2>
              <p>Active workspace: <code>${DEMO_WORKSPACE}</code></p>
              <p>Tokyo Night theme, Rust/Elm snippets, live diagnostics, and hover tooltips are active.</p>
            </div>`,
          },
        });
      } else if (cmd === "specCompanion.insertSpecHeader") {
        const prefix = String(demoExtSettings["specCompanion.defaultPrefix"] ?? "APP-1");
        extEventListener?.({
          event: "message",
          data: { level: "info", message: `Spec Companion ready to cite // Spec: ${prefix}` },
        });
      }
      return { result: null };
    }

    case "ext_complete":
      return {
        items: [
          {
            label: "Spec: citation header",
            detail: "Spec Companion (VS Code Extension Host)",
            documentation: "Insert a Spec: requirement citation comment",
            insertText: `// Spec: \${1:${String(demoExtSettings["specCompanion.defaultPrefix"] ?? "APP-1")}}`,
            isSnippet: true,
          },
        ],
      };

    case "ext_hover": {
      const path = typeof args.path === "string" ? args.path : "";
      const lineNo = typeof args.line === "number" ? args.line : 1;
      const f = virtualFs.get(path);
      const line = f?.workingContent.split("\n")[lineNo - 1] ?? "";
      const m = line.match(/[A-Z]{2,5}-\d+/);
      if (m) {
        return {
          contents: [
            `Spec Requirement ${m[0]} — verified live by Spec Companion in the Atlas VS Code Extension Host.`,
          ],
        };
      }
      return { contents: [] };
    }

    case "ext_definition":
      return { location: null };

    case "ext_format_document":
      return { edits: [] };

    default:
      return null;
  }
}
