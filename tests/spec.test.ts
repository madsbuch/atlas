// Validates Atlas's own `.spec/` against the `madsbuch/specs` canonical schema,
// checks imported shared parts (`Charter`) for byte-for-byte git tree integrity,
// verifies design tokens and constants against named values, and checks all
// `Spec:` citations across Rust, Elm, TypeScript, scripts, workflows, Cargo.toml,
// and CSS.
// Spec: charter.SPC-1, charter.SPC-2, charter.SPC-14, charter.SPC-15, charter.SPC-19, charter.SPC-20, charter.SPC-21, charter.SPC-28, charter.SPC-29, DSN-1, DSN-2, DEV-1, DEV-5, ENG-4

import { describe, expect, it } from "bun:test";
import { execFileSync } from "node:child_process";
import { existsSync, mkdtempSync, readdirSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, relative } from "node:path";
import { z } from "zod";
import { parseDataUrlBytes, tryDecodePcmWav } from "../src/audio";

const ROOT = join(import.meta.dir, "..");
const SPEC_DIR = join(ROOT, ".spec");
const CANONICAL_SCHEMA_URL =
  "https://raw.githubusercontent.com/madsbuch/specs/main/schema/spec.schema.json";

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
  dependsOn: z.array(z.string().min(1)).optional(),
  related: z.array(z.string().min(1)).optional(),
  deprecation: SpecDeprecation.optional(),
});

const SpecStory = z.union([
  z.strictObject({
    id: z.string().regex(/^[A-Za-z0-9][A-Za-z0-9._-]*$/),
    as: z.string().min(1),
    want: z.string().min(1),
    soThat: z.string().min(1).optional(),
    requirements: z.array(z.string().min(1)).optional(),
    related: z.array(z.string().min(1)).optional(),
    deprecation: SpecDeprecation.optional(),
  }),
  z.strictObject({
    id: z.string().regex(/^[A-Za-z0-9][A-Za-z0-9._-]*$/),
    text: z.string().min(1),
    requirements: z.array(z.string().min(1)).optional(),
    related: z.array(z.string().min(1)).optional(),
    deprecation: SpecDeprecation.optional(),
  }),
]);

const SpecValueChange = z.strictObject({
  value: z.union([z.string(), z.number(), z.array(z.string())]),
  dark: z.union([z.string(), z.array(z.string())]).optional(),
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
    type: z.literal("palette"),
    value: z.array(z.string().regex(HEX_COLOR)).min(1),
    dark: z.array(z.string().regex(HEX_COLOR)).min(1).optional(),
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
  id: z.string().regex(/^[A-Za-z0-9][A-Za-z0-9._-]*$/).optional(),
  src: z.string().min(1),
  alt: z.string().optional(),
  caption: z.string().optional(),
  dependsOn: z.array(z.string().min(1)).optional(),
  related: z.array(z.string().min(1)).optional(),
  deprecation: SpecDeprecation.optional(),
});

const SpecShared = z.strictObject({
  id: z.string().regex(/^[a-z][a-z0-9-]{1,30}$/),
  logo: z.string().min(1).optional(),
});

const SpecGroundwork = z.union([
  z.string().min(1),
  z.strictObject({
    text: z.string().min(1),
    ways: z.array(z.string().min(1)).min(1).optional(),
  }),
]);

const SpecImport = z.strictObject({
  id: z.string().regex(/^[a-z][a-z0-9-]{1,30}$/),
  at: z.string().min(1),
  from: z.string().min(1),
  commit: z.string().regex(/^[0-9a-f]{40}$/),
  tree: z.string().regex(/^[0-9a-f]{40}$/),
  order: z.number().optional(),
  values: z
    .array(
      z.strictObject({
        id: z.string().min(1),
        value: z.union([z.string(), z.number(), z.array(z.string())]),
        dark: z.union([z.string(), z.array(z.string())]).optional(),
        reason: z.string().min(1),
      }),
    )
    .optional(),
  waived: z
    .array(
      z.strictObject({
        ref: z.string().min(1),
        reason: z.string().min(1),
      }),
    )
    .optional(),
});

const SpecItem = z.strictObject({
  $schema: z.string().optional(),
  title: z.string().min(1),
  summary: z.string().optional(),
  deprecation: SpecDeprecation.optional(),
  order: z.number().optional(),
  layout: z.enum(["document", "board"]).optional(),
  description: z.string().optional(),
  stories: z.array(SpecStory).optional(),
  requirements: z.array(SpecRequirement).optional(),
  values: z.array(SpecValue).optional(),
  figures: z.array(SpecFigure).optional(),
  dependsOn: z.array(z.string().min(1)).optional(),
  related: z.array(z.string().min(1)).optional(),
  imports: z.array(SpecImport).optional(),
  shared: SpecShared.optional(),
  groundwork: z.array(SpecGroundwork).min(1).optional(),
});

type ParsedItem = z.infer<typeof SpecItem>;
type ParsedValue = z.infer<typeof SpecValue>;

function computeGitFolderTreeId(repo: string, folder: string): string {
  const scratch = mkdtempSync(join(tmpdir(), "atlas-spec-tree-"));
  const env = { ...process.env, GIT_INDEX_FILE: join(scratch, "index") };
  try {
    execFileSync("git", ["add", "--all", "--force", "--", folder], { cwd: repo, env });
    return execFileSync("git", ["write-tree", `--prefix=${folder.replace(/\/?$/, "/")}`], {
      cwd: repo,
      env,
      encoding: "utf8",
    }).trim();
  } finally {
    rmSync(scratch, { recursive: true, force: true });
  }
}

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
  const items = new Map<string, { id: string; file: string; item: ParsedItem }>();
  const requirements = new Map<string, { itemId: string; file: string; deprecated: boolean }>();
  const stories = new Map<string, { itemId: string; file: string; deprecated: boolean }>();
  const values = new Map<string, ParsedValue>();
  const allEntryIds = new Map<string, string>();

  for (const full of files) {
    const rel = relative(SPEC_DIR, full).replaceAll("\\", "/");
    if (!rel.endsWith(".json")) continue;
    const raw = JSON.parse(readFileSync(full, "utf8")) as unknown;
    const parsed = SpecItem.parse(raw);
    const id = itemIdFromSpecPath(rel);
    expect(items.has(id)).toBe(false);
    items.set(id, { id, file: `.spec/${rel}`, item: parsed });

    if (id !== "") {
      expect(parsed.imports).toBeUndefined();
    }

    const itemDep = parsed.deprecation !== undefined;
    for (const st of parsed.stories ?? []) {
      expect(allEntryIds.has(st.id)).toBe(false);
      allEntryIds.set(st.id, `.spec/${rel}`);
      stories.set(st.id, {
        itemId: id,
        file: `.spec/${rel}`,
        deprecated: itemDep || st.deprecation !== undefined,
      });
    }
    for (const req of parsed.requirements ?? []) {
      expect(allEntryIds.has(req.id)).toBe(false);
      allEntryIds.set(req.id, `.spec/${rel}`);
      const ver = req.version ?? 1;
      const hist = req.history ?? [];
      expect(ver).toBe(hist.length + 1);
      hist.forEach((h, idx) => expect(h.version).toBe(idx + 1));
      requirements.set(req.id, {
        itemId: id,
        file: `.spec/${rel}`,
        deprecated: itemDep || req.deprecation !== undefined,
      });
    }
    for (const val of parsed.values ?? []) {
      expect(allEntryIds.has(val.id)).toBe(false);
      allEntryIds.set(val.id, `.spec/${rel}`);
      values.set(val.id, val);
    }
    for (const fig of parsed.figures ?? []) {
      if (fig.id !== undefined) {
        expect(allEntryIds.has(fig.id)).toBe(false);
        allEntryIds.set(fig.id, `.spec/${rel}`);
      }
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
    for (const r of item.dependsOn ?? []) checkRef(r, file);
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
      for (const r of st.deprecation?.replacedBy ?? []) checkRef(r, `${file}#${st.id}`);
    }
    for (const req of item.requirements ?? []) {
      for (const r of req.dependsOn ?? []) checkRef(r, `${file}#${req.id}`);
      for (const r of req.related ?? []) checkRef(r, `${file}#${req.id}`);
      for (const r of req.deprecation?.replacedBy ?? []) checkRef(r, `${file}#${req.id}`);
    }
    for (const val of item.values ?? []) {
      for (const r of val.related ?? []) checkRef(r, `${file}#${val.id}`);
    }
    for (const fig of item.figures ?? []) {
      const fLabel = `${file}#${fig.id ?? fig.src}`;
      for (const r of fig.dependsOn ?? []) checkRef(r, fLabel);
      for (const r of fig.related ?? []) checkRef(r, fLabel);
      for (const r of fig.deprecation?.replacedBy ?? []) checkRef(r, fLabel);
    }
  }

  // Collect waived requirements & waived sub-parts from root `imports`, and verify tree hashes.
  const waivedReqIds = new Set<string>();
  const rootImports = items.get("")?.item.imports ?? [];
  for (const imp of rootImports) {
    const folderRel = `.spec/${imp.at}`;
    expect(existsSync(join(ROOT, folderRel))).toBe(true);
    const actualTree = computeGitFolderTreeId(ROOT, folderRel);
    expect([folderRel, actualTree]).toEqual([folderRel, imp.tree]);

    for (const w of imp.waived ?? []) {
      checkRef(w.ref, `.spec/index.json#imports(${imp.id})`);
      if (w.ref.startsWith("#")) {
        waivedReqIds.add(w.ref.slice(1));
      } else {
        for (const [reqId, meta] of requirements.entries()) {
          if (meta.itemId === w.ref || meta.itemId.startsWith(`${w.ref}/`)) {
            waivedReqIds.add(reqId);
          }
        }
      }
    }
  }

  return { items, requirements, stories, values, waivedReqIds };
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

  it("parses all .spec items, matches madsbuch/specs schema & spec-llms.txt, and verifies imported shared trees", () => {
    expect(spec.items.size).toBeGreaterThanOrEqual(12);
    expect(spec.requirements.size).toBeGreaterThanOrEqual(60);

    const schemaRaw = readFileSync(join(ROOT, "schema/spec.schema.json"), "utf8");
    const schemaJson = JSON.parse(schemaRaw) as { $id?: string };
    expect(schemaJson.$id).toBe(CANONICAL_SCHEMA_URL);

    const llmsRaw = readFileSync(join(ROOT, "spec-llms.txt"), "utf8");
    expect(llmsRaw).toContain(CANONICAL_SCHEMA_URL);

    const siblingSpecsDir = join(ROOT, "../specs");
    if (existsSync(join(siblingSpecsDir, "schema/spec.schema.json"))) {
      expect(schemaRaw).toBe(readFileSync(join(siblingSpecsDir, "schema/spec.schema.json"), "utf8"));
      expect(llmsRaw).toBe(readFileSync(join(siblingSpecsDir, "spec-llms.txt"), "utf8"));
    }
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
      app?: { security?: { csp?: Record<string, string> } };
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
    expect(tauriProdConf.app?.security?.csp?.["media-src"]).toContain("data:");
    expect(tauriProdConf.app?.security?.csp?.["media-src"]).toContain("blob:");
    expect(tauriProdConf.bundle?.linux?.rpm?.depends).toEqual(["webkit2gtk4.1", "gtk3"]);
    expect(tauriDevConf.productName).toBe("Atlas Dev");
    expect(tauriDevConf.identifier).toBe(`com.madsbuch.atlas${devSuffix}`);
    expect(tauriDevConf.app?.windows?.[0]?.title).toBe("Atlas Dev");
  });

  it("validates storyboard, mood-board, palette, experiential-intent, and dependsOn items against SpecItem", () => {
    const sample = SpecItem.parse({
      title: "Opening Cutscene",
      layout: "board",
      stories: [
        {
          id: "EXP-open-1",
          text: "The player senses the foundry's scale before taking control.",
          requirements: ["#CUT-1", "#CUT-2"],
        },
      ],
      requirements: [
        {
          id: "CUT-1",
          text: "Camera tilts down the aqueduct in `palette.ashlands`.",
          related: ["#FIG-panel-1"],
        },
        {
          id: "CUT-2",
          text: "Warning horn sounds as the gate locks.",
          dependsOn: ["#CUT-1"],
          related: ["#FIG-panel-2"],
        },
      ],
      values: [
        {
          id: "palette.ashlands",
          type: "palette",
          value: ["#181619", "#7a6a63", "#e05a2b"],
          dark: ["#100e11", "#6b5b55", "#ff6b3d"],
        },
      ],
      figures: [
        {
          id: "FIG-panel-1",
          src: "assets/panel-1.webp",
          caption: "Wide establishing shot",
        },
        {
          id: "FIG-panel-2",
          src: "assets/horn-cue.ogg",
          dependsOn: ["#FIG-panel-1"],
          caption: "Low brass horn cue",
        },
      ],
    });
    expect(sample.layout).toBe("board");
    expect(sample.figures?.length).toBe(2);

    // Verify base64 data-URL decoding and pure-TS RIFF/WAVE PCM decoding for `<atlas-audio>`.
    const wavBytes = new Uint8Array(44 + 8);
    const view = new DataView(wavBytes.buffer);
    wavBytes.set([0x52, 0x49, 0x46, 0x46], 0); // "RIFF"
    view.setUint32(4, 36 + 8, true);
    wavBytes.set([0x57, 0x41, 0x56, 0x45], 8); // "WAVE"
    wavBytes.set([0x66, 0x6d, 0x74, 0x20], 12); // "fmt "
    view.setUint32(16, 16, true);
    view.setUint16(20, 1, true); // PCM
    view.setUint16(22, 1, true); // mono
    view.setUint32(24, 44100, true);
    view.setUint32(28, 88200, true);
    view.setUint16(32, 2, true);
    view.setUint16(34, 16, true);
    wavBytes.set([0x64, 0x61, 0x74, 0x61], 36); // "data"
    view.setUint32(40, 8, true);
    view.setInt16(44, 16384, true);
    view.setInt16(46, -16384, true);
    view.setInt16(48, 8192, true);
    view.setInt16(50, -8192, true);

    const b64 = Buffer.from(wavBytes).toString("base64");
    const parsed = parseDataUrlBytes(`data:audio/wav;base64,${b64}`);
    expect(parsed?.mime).toBe("audio/wav");
    expect(parsed?.bytes.byteLength).toBe(52);

    const fakeCtx = {
      createBuffer(channels: number, length: number, sampleRate: number) {
        const chData = Array.from({ length: channels }, () => new Float32Array(length));
        return {
          numberOfChannels: channels,
          length,
          sampleRate,
          duration: length / sampleRate,
          getChannelData: (c: number) => chData[c] ?? new Float32Array(0),
        } as unknown as AudioBuffer;
      },
    };
    const decoded = tryDecodePcmWav(fakeCtx, parsed!.buffer);
    expect(decoded?.sampleRate).toBe(44100);
    expect(decoded?.length).toBe(4);
    expect(decoded?.getChannelData(0)[0]).toBeCloseTo(0.5, 4);
    expect(decoded?.getChannelData(0)[1]).toBeCloseTo(-0.5, 4);
  });

  it("verifies every Spec: citation across Rust, Elm, TypeScript, scripts, workflows, and CSS names a live non-waived requirement", () => {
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
          } else if (spec.waivedReqIds.has(id)) {
            invalid.push(`${rel}: "${id}" is waived in .spec/index.json`);
          }
        }
      }
    }

    expect(invalid).toEqual([]);
    expect(totalCitations).toBeGreaterThanOrEqual(40);

    // Every non-deprecated, non-waived requirement in Atlas's .spec/ should be cited at least once.
    const uncited = [...spec.requirements.entries()]
      .filter(([id, meta]) => !meta.deprecated && !spec.waivedReqIds.has(id))
      .map(([id]) => id)
      .filter((id) => !citedIds.has(id));
    expect(uncited).toEqual([]);
  });
});
