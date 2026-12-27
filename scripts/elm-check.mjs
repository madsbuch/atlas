// Compiles the Elm application with `--optimize` to verify type-safety and ensure
// no Debug.* calls remain.
// Spec: ENG-1

import { spawnSync } from "node:child_process";
import { existsSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const tempDir = mkdtempSync(join(tmpdir(), "atlas-elm-check-"));
const outPath = join(tempDir, "elm.js");

function resolveElmBinary(rootDir) {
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

const elmBin = resolveElmBinary(root);

try {
  const result = spawnSync(
    elmBin,
    ["make", "src/elm/Main.elm", "--optimize", `--output=${outPath}`],
    {
      cwd: root,
      stdio: "inherit",
      env: {
        ...process.env,
        ELM_HOME: process.env.ELM_HOME ?? resolve(root, ".elm"),
      },
    },
  );
  process.exit(result.status ?? 1);
} finally {
  rmSync(tempDir, { recursive: true, force: true });
}
