// Vite plugin compiling Elm 0.19.1 modules via `@lydell/elm` into ESM exports.
// Spec: ENG-1

import { spawnSync } from "node:child_process";
import { existsSync, mkdtempSync, readdirSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import type { Plugin } from "vite";

function resolveElmBinary(rootDir: string): string {
  const exe = process.platform === "win32" ? "elm.exe" : "elm";
  const nativeCandidate = resolve(
    rootDir,
    "node_modules",
    `@lydell/elm_${process.platform}_${process.arch}`,
    exe,
  );
  if (existsSync(nativeCandidate)) return nativeCandidate;
  return resolve(rootDir, "node_modules/.bin", exe);
}

function collectElmFiles(dir: string): string[] {
  const found: string[] = [];
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    const full = join(dir, entry.name);
    if (entry.isDirectory()) {
      found.push(...collectElmFiles(full));
    } else if (entry.name.endsWith(".elm")) {
      found.push(full);
    }
  }
  return found;
}

export function elmPlugin(): Plugin {
  let isBuild = false;
  let rootDir = process.cwd();

  return {
    name: "atlas-vite-elm",
    configResolved(config) {
      isBuild = config.command === "build";
      rootDir = config.root;
    },
    load(id) {
      const cleanId = id.split("?")[0] ?? id;
      if (!cleanId.endsWith(".elm")) return null;

      for (const elmFile of collectElmFiles(resolve(rootDir, "src/elm"))) {
        this.addWatchFile(elmFile);
      }

      const tempDir = mkdtempSync(join(tmpdir(), "atlas-elm-"));
      const outPath = join(tempDir, "elm.js");
      const elmBin = resolveElmBinary(rootDir);
      const args = ["make", cleanId, `--output=${outPath}`];
      if (isBuild) args.push("--optimize");

      try {
        const result = spawnSync(elmBin, args, {
          cwd: rootDir,
          encoding: "utf8",
          env: {
            ...process.env,
            ELM_HOME: process.env.ELM_HOME ?? resolve(rootDir, ".elm"),
          },
        });

        if (result.status !== 0) {
          const details = [result.stderr, result.stdout].filter(Boolean).join("\n");
          this.error(`Elm compilation failed:\n${details}`);
        }

        const compiled = readFileSync(outPath, "utf8");
        const esm = `const __elmScope = {};\n(function() {\n${compiled}\n}).call(__elmScope);\nexport const Elm = __elmScope.Elm;\nexport default __elmScope.Elm;\n`;
        return { code: esm, map: null };
      } finally {
        rmSync(tempDir, { recursive: true, force: true });
      }
    },
    handleHotUpdate({ file, server }) {
      if (file.endsWith(".elm")) {
        server.ws.send({ type: "full-reload" });
        return [];
      }
      return undefined;
    },
  };
}
