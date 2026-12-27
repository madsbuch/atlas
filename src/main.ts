// Frontend entrypoint mounting Elm, registering `<atlas-editor>` and
// `<atlas-terminal>`, forwarding Elm port requests to Tauri commands, and
// streaming filesystem watcher and PTY events.
// Spec: APP-1, APP-3, APP-4, GIT-1, AGT-2, TRM-1, ENG-1, ENG-2, DEV-4

import "./styles/theme.css";
import "./styles/app.css";

import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { handleDemoCommand, onDemoPtyEvents } from "./demo";
import { registerAtlasEditor } from "./editor";
import { Elm } from "./elm/Main.elm";
import {
  clearPooledTerminal,
  configureTerminalTransport,
  disposePooledTerminal,
  pushPtyOutputBase64,
  pushPtyOutputText,
  registerAtlasTerminal,
} from "./terminal";

interface OutboundPortMessage {
  cmd: string;
  payload: Record<string, unknown>;
}

interface InboundEnvelope {
  tag: string;
  ok: boolean;
  data: unknown;
  error: string | null;
}

registerAtlasEditor();
registerAtlasTerminal();

let activeThemeChoice = "system";
const darkQuery = window.matchMedia("(prefers-color-scheme: dark)");

function applyThemeChoice(choice: string): void {
  activeThemeChoice = choice;
  const resolved =
    choice === "dark" || (choice === "system" && darkQuery.matches) ? "dark" : "light";
  document.documentElement.setAttribute("data-theme", resolved);
}

applyThemeChoice("system");
darkQuery.addEventListener("change", () => {
  if (activeThemeChoice === "system") {
    applyThemeChoice("system");
  }
});

const isTauriRuntime = "__TAURI_INTERNALS__" in window;
// Spec: DEV-4
const isDevBuild = import.meta.env.DEV;
if (isDevBuild) {
  document.title = "Atlas Dev";
}

async function callBackend(cmd: string, args: Record<string, unknown>): Promise<unknown> {
  if (!isTauriRuntime) {
    return handleDemoCommand(cmd, args);
  }
  return invoke(cmd, args);
}

configureTerminalTransport({
  isTauri: isTauriRuntime,
  fetchScrollbackBase64: async (sessionId: string) => {
    const res = await callBackend("pty_scrollback", { sessionId });
    return typeof res === "string" ? res : "";
  },
  writeInput: (sessionId: string, data: string) => {
    void callBackend("pty_write", { sessionId, data });
  },
  resizePty: (sessionId: string, rows: number, cols: number) => {
    void callBackend("pty_resize", { sessionId, rows, cols });
  },
});

const mountNode = document.getElementById("app");
if (!mountNode) {
  throw new Error("Missing #app mount container");
}

const app = Elm.Main.init({
  node: mountNode,
  flags: {
    isTauri: isTauriRuntime,
    isDev: isDevBuild,
  },
});

function sendToElm(envelope: InboundEnvelope): void {
  app.ports.fromBackend.send(envelope);
}

if (!isTauriRuntime) {
  onDemoPtyEvents(
    (sessionId, text) => {
      pushPtyOutputText(sessionId, text);
    },
    (sessionId, exitCode) => {
      sendToElm({
        tag: "ptyExited",
        ok: true,
        data: { sessionId, exitCode },
        error: null,
      });
    },
  );
}

app.ports.toBackend.subscribe(async (msg: OutboundPortMessage) => {
  const { cmd, payload } = msg;

  if (cmd === "apply_theme_dom") {
    const theme = typeof payload.theme === "string" ? payload.theme : "system";
    applyThemeChoice(theme);
    return;
  }

  if (cmd === "clear_terminal_dom") {
    const sid = typeof payload.sessionId === "string" ? payload.sessionId : "";
    if (sid !== "") clearPooledTerminal(sid);
    return;
  }

  if (cmd === "pty_close") {
    const sid = typeof payload.sessionId === "string" ? payload.sessionId : "";
    if (sid !== "") disposePooledTerminal(sid);
  }

  const tagMap: Record<string, string> = {
    get_bootstrap: "bootstrap",
    open_workspace: "bootstrap",
    browse_directories: "directoryListing",
    set_theme: "themeSaved",
    list_files: "fileTree",
    read_file: "fileOpened",
    write_file: "fileSaved",
    create_file: "fileCreated",
    git_overview: "gitOverview",
    git_file_diff: "gitFileDiff",
    load_spec: "specLoaded",
    compare_specs: "specCompared",
    set_rework_active: "specLoaded",
    save_rework_item: "specLoaded",
    revert_rework_item: "specLoaded",
    discard_rework: "specLoaded",
    review_rework: "reworkReviewed",
    apply_rework_to_disk: "reworkApplied",
    list_agent_clis: "agentClis",
    list_pty_sessions: "ptySessions",
    spawn_agent_session: "agentSpawned",
    spawn_shell_session: "shellSpawned",
    pty_send_prompt: "promptSentToAgent",
    pty_stop: "ptyStopped",
    pty_close: "ptyClosed",
  };

  const responseTag = tagMap[cmd] ?? cmd;

  try {
    const data = await callBackend(cmd, payload);
    if (cmd === "get_bootstrap" || cmd === "open_workspace") {
      const themeField =
        typeof data === "object" && data !== null && "theme" in data
          ? (data as { theme?: unknown }).theme
          : undefined;
      if (typeof themeField === "string") {
        applyThemeChoice(themeField);
      }
    }
    if (cmd === "set_theme" && typeof data === "string") {
      applyThemeChoice(data);
    }
    sendToElm({ tag: responseTag, ok: true, data, error: null });
  } catch (err) {
    sendToElm({
      tag: responseTag,
      ok: false,
      data: null,
      error: err instanceof Error ? err.message : String(err),
    });
  }
});

if (isTauriRuntime) {
  void listen("atlas://repo-updated", (event) => {
    sendToElm({
      tag: "repoUpdated",
      ok: true,
      data: event.payload,
      error: null,
    });
  });

  void listen<{ sessionId: string; dataBase64: string }>("atlas://pty-output", (event) => {
    pushPtyOutputBase64(event.payload.sessionId, event.payload.dataBase64);
  });

  void listen<{ sessionId: string; exitCode: number | null }>("atlas://pty-exit", (event) => {
    sendToElm({
      tag: "ptyExited",
      ok: true,
      data: event.payload,
      error: null,
    });
  });
}

// Global keyboard shortcuts forwarded cleanly to Elm.
// Spec: APP-3, TRM-1
window.addEventListener("keydown", (event) => {
  const mod = event.metaKey || event.ctrlKey;
  if (mod && !event.altKey && !event.shiftKey) {
    const key = event.key.toLowerCase();
    if (key === "1") {
      event.preventDefault();
      sendToElm({ tag: "shortcut", ok: true, data: "surface:files", error: null });
    } else if (key === "2") {
      event.preventDefault();
      sendToElm({ tag: "shortcut", ok: true, data: "surface:git", error: null });
    } else if (key === "3") {
      event.preventDefault();
      sendToElm({ tag: "shortcut", ok: true, data: "surface:spec", error: null });
    } else if (key === "4") {
      event.preventDefault();
      sendToElm({ tag: "shortcut", ok: true, data: "surface:agents", error: null });
    } else if (event.key === "`" || event.code === "Backquote") {
      event.preventDefault();
      sendToElm({ tag: "shortcut", ok: true, data: "toggleTerminal", error: null });
    } else if (key === "p") {
      event.preventDefault();
      sendToElm({ tag: "shortcut", ok: true, data: "quickJump", error: null });
    } else if (key === "s") {
      event.preventDefault();
      sendToElm({ tag: "shortcut", ok: true, data: "saveFile", error: null });
    } else if (key === "r") {
      event.preventDefault();
      sendToElm({ tag: "shortcut", ok: true, data: "refresh", error: null });
    }
  } else if (event.key === "Escape") {
    sendToElm({ tag: "shortcut", ok: true, data: "escape", error: null });
  }
});
