// Validates Atlas's own `.spec/` against the Better GitHub spec schema, verifies
// design tokens and constants against named values, and checks all `Spec:`
// citations across Rust, Elm, TypeScript, scripts, workflows, Cargo.toml, and CSS.
// Spec: DSN-1, DSN-2, DEV-1, DEV-5, ENG-4

import { describe, expect, it } from "bun:test";
import { readdirSync, readFileSync } from "node:fs";
import { join, relative } from "node:path";
import { z } from "zod";

const ROOT = join(import.meta.dir, "..");
const SPEC_DIR = join(ROOT, ".spec");

const SpecLevel = z.enum(["must", "should", "may"]);

const SpecDeprecation = z.strictObject({
  reason: z.string().min(1),
  replacedBy: z.array(z.string().min(1)).optional(),
});

const SpecRequirementVersion = z.strictObject({
  version: z.number().int().min(1),
  text: z.string().min(1),
  level: SpecLevel.optional(),
  reason: z.string().min(1),
  date: z.string().regex(/^\d{4}-\d{2}-\d{2}$/).optional(),
});

const SpecRequirement = z.strictObject({
  id: z.string().regex(/^[A-Za-z0-9][A-Za-z0-9._-]*$/),
  text: z.string().min(1),
  level: SpecLevel.optional(),
  version: z.number().int().min(1).optional(),
  history: z.array(SpecRequirementVersion).optional(),
  related: z.array(z.string().min(1)).optional(),
  deprecation: SpecDeprecation.optional(),
});

const SpecStory = z.strictObject({
  id: z.string().regex(/^[A-Za-z0-9][A-Za-z0-9._-]*$/),
  as: z.string().min(1),
  want: z.string().min(1),
  soThat: z.string().min(1).optional(),
  requirements: z.array(z.string().min(1)).optional(),
  related: z.array(z.string().min(1)).optional(),
  deprecation: SpecDeprecation.optional(),
});

const SpecValueChange = z.strictObject({
  value: z.union([z.string(), z.number(), z.array(z.string())]),
  dark: z.string().optional(),
  reason: z.string().min(1),
  date: z.string().regex(/^\d{4}-\d{2}-\d{2}$/).optional(),
});

const valueCommon = {
  id: z.string().regex(/^[A-Za-z0-9][A-Za-z0-9._-]*$/),
  description: z.string().optional(),
  related: z.array(z.string().min(1)).optional(),
  deprecation: SpecDeprecation.optional(),
  history: z.array(SpecValueChange).optional(),
};

const HEX_COLOR = /^#(?:[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$/;
const DIMENSION = /^-?\d+(?:\.\d+)?(?:px|rem|em|%|pt|dp|vw|vh)$/;
const DURATION = /^\d+(?:\.\d+)?(?:ms|s|min|h|d)$/;

const SpecValue = z.discriminatedUnion("type", [
  z.strictObject({
    ...valueCommon,
    type: z.literal("color"),
    value: z.string().regex(HEX_COLOR),
    dark: z.string().regex(HEX_COLOR).optional(),
  }),
  z.strictObject({
    ...valueCommon,
    type: z.literal("dimension"),
    value: z.string().regex(DIMENSION),
  }),
  z.strictObject({
    ...valueCommon,
    type: z.literal("duration"),
    value: z.string().regex(DURATION),
  }),
  z.strictObject({
    ...valueCommon,
    type: z.literal("number"),
    value: z.number(),
    unit: z.string().min(1).optional(),
  }),
  z.strictObject({
    ...valueCommon,
    type: z.literal("text"),
    value: z.string(),
  }),
  z.strictObject({
    ...valueCommon,
    type: z.literal("font"),
    value: z.string().min(1),
  }),
  z.strictObject({
    ...valueCommon,
    type: z.literal("list"),
    value: z.array(z.string().min(1)),
  }),
]);

const SpecFigure = z.strictObject({
  src: z.string().min(1),
  alt: z.string().optional(),
  caption: z.string().optional(),
});

const SpecItem = z.strictObject({
  $schema: z.string().optional(),
  title: z.string().min(1),
  summary: z.string().optional(),
  deprecation: SpecDeprecation.optional(),
  order: z.number().optional(),
  description: z.string().optional(),
  stories: z.array(SpecStory).optional(),
  requirements: z.array(SpecRequirement).optional(),
  values: z.array(SpecValue).optional(),
  figures: z.array(SpecFigure).optional(),
  related: z.array(z.string().min(1)).optional(),
});

type ParsedItem = z.infer<typeof SpecItem>;
type ParsedValue = z.infer<typeof SpecValue>;

function walkFiles(dir: string): string[] {
  const out: string[] = [];
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    const full = join(dir, entry.name);
    if (entry.isDirectory()) {
      out.push(...walkFiles(full));
    } else {
      out.push(full);
    }
  }
  return out.sort();
}

function itemIdFromSpecPath(rel: string): string {
  const noExt = rel.slice(0, -".json".length);
  if (noExt === "index") return "";
  if (noExt.endsWith("/index")) return noExt.slice(0, -"/index".length);
  return noExt;
}

function loadRepositorySpec() {
  const files = walkFiles(SPEC_DIR);
  const items = new Map<string, { file: string; item: ParsedItem }>();
  const requirements = new Map<string, { file: string; deprecated: boolean }>();
  const stories = new Map<string, { file: string; deprecated: boolean }>();
  const values = new Map<string, ParsedValue>();
  const allEntryIds = new Map<string, string>();

  for (const full of files) {
    const rel = relative(SPEC_DIR, full).replaceAll("\\", "/");
    if (!rel.endsWith(".json")) continue;
    const raw = JSON.parse(readFileSync(full, "utf8")) as unknown;
    const parsed = SpecItem.parse(raw);
    const id = itemIdFromSpecPath(rel);
    expect(items.has(id)).toBe(false);
    items.set(id, { file: `.spec/${rel}`, item: parsed });

    const itemDep = parsed.deprecation !== undefined;
    for (const st of parsed.stories ?? []) {
      expect(allEntryIds.has(st.id)).toBe(false);
      allEntryIds.set(st.id, `.spec/${rel}`);
      stories.set(st.id, { file: `.spec/${rel}`, deprecated: itemDep || st.deprecation !== undefined });
    }
    for (const req of parsed.requirements ?? []) {
      expect(allEntryIds.has(req.id)).toBe(false);
      allEntryIds.set(req.id, `.spec/${rel}`);
      const ver = req.version ?? 1;
      const hist = req.history ?? [];
      expect(ver).toBe(hist.length + 1);
      hist.forEach((h, idx) => expect(h.version).toBe(idx + 1));
      requirements.set(req.id, {
        file: `.spec/${rel}`,
        deprecated: itemDep || req.deprecation !== undefined,
      });
    }
    for (const val of parsed.values ?? []) {
      expect(allEntryIds.has(val.id)).toBe(false);
      allEntryIds.set(val.id, `.spec/${rel}`);
      values.set(val.id, val);
    }
  }

  // Ensure every folder node is reachable as a valid part reference too.
  const validNodeIds = new Set<string>(["", ...items.keys()]);
  for (const id of [...items.keys()]) {
    const parts = id.split("/");
    for (let i = 1; i < parts.length; i++) {
      validNodeIds.add(parts.slice(0, i).join("/"));
    }
  }

  const checkRef = (ref: string, where: string) => {
    if (ref.includes("#")) {
      const [partId = "", frag = ""] = ref.split("#");
      const entryId = frag.split("@")[0] ?? "";
      if (partId !== "") expect([where, validNodeIds.has(partId)]).toEqual([where, true]);
      expect([where, ref, allEntryIds.has(entryId)]).toEqual([where, ref, true]);
    } else {
      expect([where, ref, validNodeIds.has(ref)]).toEqual([where, ref, true]);
    }
  };

  for (const { file, item } of items.values()) {
    for (const r of item.related ?? []) checkRef(r, file);
    for (const st of item.stories ?? []) {
      for (const reqRef of st.requirements ?? []) {
        checkRef(reqRef, `${file}#${st.id}`);
        const reqId = reqRef.replace(/^#/, "");
        const target = requirements.get(reqId);
        expect(target).toBeDefined();
        if (st.deprecation === undefined && item.deprecation === undefined) {
          expect(target?.deprecated).toBe(false);
        }
      }
      for (const r of st.related ?? []) checkRef(r, `${file}#${st.id}`);
    }
    for (const req of item.requirements ?? []) {
      for (const r of req.related ?? []) checkRef(r, `${file}#${req.id}`);
      for (const r of req.deprecation?.replacedBy ?? []) checkRef(r, `${file}#${req.id}`);
    }
    for (const val of item.values ?? []) {
      for (const r of val.related ?? []) checkRef(r, `${file}#${val.id}`);
    }
  }

  return { items, requirements, stories, values };
}

function parseCssProperties(block: string): Map<string, string> {
  const props = new Map<string, string>();
  for (const match of block.matchAll(/--([a-z0-9-]+):\s*([^;]+);/g)) {
    const name = match[1] ?? "";
    const val = (match[2] ?? "").replace(/\s+/g, " ").trim();
    props.set(name, val);
  }
  return props;
}

describe("Atlas .spec conformance", () => {
  const spec = loadRepositorySpec();

  it("parses all .spec items with unique ids and valid references", () => {
    expect(spec.items.size).toBeGreaterThanOrEqual(8);
    expect(spec.requirements.size).toBeGreaterThanOrEqual(30);
  });

  it("matches every color.* named value against light and dark tokens in src/styles/theme.css", () => {
    const themeCss = readFileSync(join(ROOT, "src/styles/theme.css"), "utf8");
    const splitAt = themeCss.indexOf(':root[data-theme="dark"]');
    expect(splitAt).toBeGreaterThan(0);

    const light = parseCssProperties(themeCss.slice(0, splitAt));
    const dark = parseCssProperties(themeCss.slice(splitAt));

    const colors = [...spec.values.values()].filter((v) => v.type === "color");
    expect(colors.length).toBeGreaterThanOrEqual(30);

    for (const color of colors) {
      if (color.type !== "color") continue;
      const cssVar = color.id.replace(/^color\./, "");
      expect([color.id, light.get(cssVar)?.toLowerCase()]).toEqual([
        color.id,
        color.value.toLowerCase(),
      ]);
      const expectedDark = (color.dark ?? color.value).toLowerCase();
      expect([color.id, (dark.get(cssVar) ?? light.get(cssVar))?.toLowerCase()]).toEqual([
        color.id,
        expectedDark,
      ]);
    }
  });

  it("matches font.*, shape.*, bar.*, and operational constants against .spec named values", () => {
    const themeCss = readFileSync(join(ROOT, "src/styles/theme.css"), "utf8");
    const splitAt = themeCss.indexOf(':root[data-theme="dark"]');
    const light = parseCssProperties(themeCss.slice(0, splitAt));

    const tokenPairs = [
      ["font.body", "font"],
      ["font.mono", "mono"],
      ["shape.radius", "radius"],
      ["shape.radius-lg", "radius-lg"],
      ["bar.top-height", "appbar-h"],
      ["bar.rail-width", "rail-w"],
      ["bar.sidebar-width", "sidebar-w"],
      ["bar.terminal-height", "terminal-h"],
    ] as const;

    for (const [valId, cssName] of tokenPairs) {
      expect([valId, light.get(cssName)]).toEqual([valId, String(spec.values.get(valId)?.value)]);
    }

    const filesRs = readFileSync(join(ROOT, "src-tauri/src/files.rs"), "utf8").replaceAll("_", "");
    expect(
      filesRs.includes(`MAXEDITORFILEBYTES: u64 = ${String(spec.values.get("editor.max-file-bytes")?.value)};`),
    ).toBe(true);
    expect(
      filesRs.includes(`MAXIMAGEFILEBYTES: u64 = ${String(spec.values.get("editor.max-image-bytes")?.value)};`),
    ).toBe(true);

    const watcherRs = readFileSync(join(ROOT, "src-tauri/src/watcher.rs"), "utf8");
    const debounceMs = String(spec.values.get("git.watch-debounce")?.value).replace("ms", "");
    expect(watcherRs.includes(`WATCH_DEBOUNCE_MS: u64 = ${debounceMs};`)).toBe(true);

    const gitRs = readFileSync(join(ROOT, "src-tauri/src/git.rs"), "utf8");
    expect(
      gitRs.includes(`RECENT_COMMITS_LIMIT: usize = ${String(spec.values.get("git.recent-commits")?.value)};`),
    ).toBe(true);

    const devSuffix = String(spec.values.get("dev.id-suffix")?.value);
    const tauriScript = readFileSync(join(ROOT, "scripts/tauri.mjs"), "utf8");
    const tauriProdConf = JSON.parse(
      readFileSync(join(ROOT, "src-tauri/tauri.conf.json"), "utf8"),
    ) as {
      productName: string;
      identifier: string;
      bundle?: { linux?: { rpm?: { depends?: string[] } } };
    };
    const tauriDevConf = JSON.parse(
      readFileSync(join(ROOT, "src-tauri/tauri.dev.conf.json"), "utf8"),
    ) as {
      productName: string;
      identifier: string;
      app?: { windows?: { title?: string }[] };
    };

    expect(tauriScript.includes(`DEV_SUFFIX = "${devSuffix}"`)).toBe(true);
    expect(tauriProdConf.productName).toBe("Atlas");
    expect(tauriProdConf.identifier).toBe("com.madsbuch.atlas");
    expect(tauriProdConf.bundle?.linux?.rpm?.depends).toEqual(["webkit2gtk4.1", "gtk3"]);
    expect(tauriDevConf.productName).toBe("Atlas Dev");
    expect(tauriDevConf.identifier).toBe(`com.madsbuch.atlas${devSuffix}`);
    expect(tauriDevConf.app?.windows?.[0]?.title).toBe("Atlas Dev");
  });

  it("verifies every Spec: citation across Rust, Elm, TypeScript, scripts, workflows, and CSS names a live requirement", () => {
    const sourceDirs = ["src", "src-tauri/src", "scripts", "tests", ".github/workflows"];
    const sourceFiles = [
      join(ROOT, "vite-elm.ts"),
      join(ROOT, "src-tauri/Cargo.toml"),
      ...sourceDirs.flatMap((d) => walkFiles(join(ROOT, d))),
    ].filter((f) => /\.(rs|elm|ts|mjs|css|toml|yml)$/.test(f));

    const invalid: string[] = [];
    const citedIds = new Set<string>();
    let totalCitations = 0;

    const citationPattern =
      /^\s*(?:\/\/|--|#|\/\*|\*)\s*Spec:\s*([A-Za-z0-9._-]+(?:,\s*[A-Za-z0-9._-]+)*)\s*(?:\*\/)?$/gm;

    for (const full of sourceFiles) {
      const rel = relative(ROOT, full).replaceAll("\\", "/");
      const content = readFileSync(full, "utf8");
      for (const match of content.matchAll(citationPattern)) {
        const list = (match[1] ?? "").split(",").map((s) => s.trim());
        for (const id of list) {
          totalCitations++;
          citedIds.add(id);
          const req = spec.requirements.get(id);
          if (!req) {
            invalid.push(`${rel}: "${id}" is not a requirement in .spec`);
          } else if (req.deprecated) {
            invalid.push(`${rel}: "${id}" is deprecated`);
          }
        }
      }
    }

    expect(invalid).toEqual([]);
    expect(totalCitations).toBeGreaterThanOrEqual(40);

    // Every live requirement in Atlas's .spec/ should be cited at least once.
    const uncited = [...spec.requirements.entries()]
      .filter(([, meta]) => !meta.deprecated)
      .map(([id]) => id)
      .filter((id) => !citedIds.has(id));
    expect(uncited).toEqual([]);
  });
});
