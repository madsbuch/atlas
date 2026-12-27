// `bun run tauri ...` wrapper ensuring desktop `dev` never runs as the installed
// production app (`com.madsbuch.atlas`), always selecting `tauri.dev.conf.json`.
// Spec: DEV-1, DEV-2

import { spawnSync } from "node:child_process";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const args = process.argv.slice(2);
const PROD_ID = "com.madsbuch.atlas";
const DEV_SUFFIX = ".dev";
const DEV_CONFIG = "src-tauri/tauri.dev.conf.json";

const desktopDev = args[0] === "dev";
const configArgIndex = args.findIndex(
  (arg) => arg === "--config" || arg === "-c" || arg.startsWith("--config="),
);

if (desktopDev) {
  if (configArgIndex === -1) {
    args.push("--config", join(root, DEV_CONFIG));
    console.error(
      `tauri dev: running as "Atlas Dev" (${PROD_ID}${DEV_SUFFIX}) via ${DEV_CONFIG}.`,
    );
  } else {
    const explicit =
      args[configArgIndex]?.startsWith("--config=")
        ? (args[configArgIndex]?.slice("--config=".length) ?? "")
        : (args[configArgIndex + 1] ?? "");
    if (explicit.endsWith("tauri.conf.json") && !explicit.endsWith("tauri.dev.conf.json")) {
      console.error(
        `Refusing to run 'tauri dev' with production config (${explicit}). Use ${DEV_CONFIG} so development never collides with the installed Atlas RPM.`,
      );
      process.exit(1);
    }
  }
}

const cli = join(root, "node_modules", "@tauri-apps", "cli", "tauri.js");
const result = spawnSync(process.execPath, [cli, ...args], {
  stdio: "inherit",
  cwd: process.cwd(),
});
process.exit(result.status ?? 1);
