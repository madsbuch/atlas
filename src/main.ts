// Frontend entrypoint mounting Elm, registering `<atlas-editor>`, `<atlas-terminal>`,
// and `<atlas-pane-resizer>`, forwarding Elm port requests to Tauri commands,
// applying VS Code color themes, and streaming filesystem, PTY, and Extension Host events.
// Spec: APP-1, APP-3, APP-4, APP-5, GIT-1, AGT-2, EXT-2, EXT-4, EXT-5, TRM-1, ENG-1, ENG-2, DEV-4

import "./styles/theme.css";
import "./styles/app.css";

import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { registerAtlasAudio } from "./audio";
import { handleDemoCommand, onDemoExtEvents, onDemoPtyEvents } from "./demo";
import {
  applyExternalEditsToOpenEditor,
  configureEditorExtensionBridge,
  type EditorRangeEdit,
  type EditorSnippetEntry,
  formatOpenEditor,
  notifyEditorThemesChanged,
  registerAtlasEditor,
  setContributedSnippets,
} from "./editor";
import { Elm } from "./elm/Main.elm";
import { registerAtlasResizers } from "./resizer";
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

interface ExtensionThemeRecord {
  id: string;
  isDark: boolean;
  tokens: Record<string, string>;
}

const EXTENSION_THEME_VARS = [
  "bg",
  "bg-subtle",
  "bg-inset",
  "bg-overlay",
  "fg",
  "fg-muted",
  "border",
  "border-muted",
  "accent",
  "accent-emphasis",
  "btn-primary-bg",
  "btn-primary-fg",
  "selection-bg",
  "syntax-keyword",
  "syntax-string",
  "syntax-number",
  "syntax-comment",
  "syntax-type",
  "syntax-function",
  "syntax-property",
];

registerAtlasResizers();
registerAtlasEditor();
registerAtlasTerminal();
registerAtlasAudio();

let activeThemeChoice = "system";
const contributedThemes = new Map<string, ExtensionThemeRecord>();
const darkQuery = window.matchMedia("(prefers-color-scheme: dark)");

function clearExtensionThemeOverrides(): void {
  const rootStyle = document.documentElement.style;
  for (const name of EXTENSION_THEME_VARS) {
    rootStyle.removeProperty(`--${name}`);
  }
}

// Spec: APP-4, EXT-2
function applyThemeChoice(choice: string): void {
  activeThemeChoice = choice;
  clearExtensionThemeOverrides();

  const extTheme = contributedThemes.get(choice);
  if (extTheme) {
    document.documentElement.setAttribute("data-theme", extTheme.isDark ? "dark" : "light");
    const rootStyle = document.documentElement.style;
    for (const [key, val] of Object.entries(extTheme.tokens)) {
      if (typeof val === "string" && val !== "") {
        rootStyle.setProperty(`--${key}`, val);
      }
    }
    notifyEditorThemesChanged();
    return;
  }

  const resolved =
    choice === "dark" || (choice === "system" && darkQuery.matches) ? "dark" : "light";
  document.documentElement.setAttribute("data-theme", resolved);
  notifyEditorThemesChanged();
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

// Spec: EXT-4
configureEditorExtensionBridge({
  syncDocument: (path, language, content, saved) => {
    void callBackend("ext_sync_document", { path, language, content, saved });
  },
  complete: async (path, line, col) => {
    const res = (await callBackend("ext_complete", { path, line, col })) as {
      items?: {
        label: string;
        detail: string;
        documentation: string;
        insertText: string;
        isSnippet: boolean;
      }[];
    } | null;
    return Array.isArray(res?.items) ? res.items : [];
  },
  hover: async (path, line, col) => {
    const res = (await callBackend("ext_hover", { path, line, col })) as {
      contents?: string[];
    } | null;
    return Array.isArray(res?.contents) ? res.contents : [];
  },
  definition: async (path, line, col) => {
    const res = (await callBackend("ext_definition", { path, line, col })) as {
      location?: { path: string; line: number; col: number } | null;
    } | null;
    return res?.location ?? null;
  },
  formatDocument: async (path) => {
    const res = (await callBackend("ext_format_document", { path })) as {
      edits?: EditorRangeEdit[];
    } | null;
    return Array.isArray(res?.edits) ? res.edits : [];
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

function handleIncomingExtEvent(payload: { event: string; data: unknown }): void {
  if (payload.event === "applyEdit" && typeof payload.data === "object" && payload.data !== null) {
    const editObj = payload.data as { path?: string; edits?: EditorRangeEdit[] };
    if (typeof editObj.path === "string" && Array.isArray(editObj.edits)) {
      applyExternalEditsToOpenEditor(editObj.path, editObj.edits);
    }
  }
  sendToElm({
    tag: "extEvent",
    ok: true,
    data: payload,
    error: null,
  });
}

function ingestExtensionsSnapshot(data: unknown): void {
  if (typeof data !== "object" || data === null) return;
  const snap = data as {
    themes?: ExtensionThemeRecord[];
    snippets?: EditorSnippetEntry[];
  };
  contributedThemes.clear();
  if (Array.isArray(snap.themes)) {
    for (const t of snap.themes) {
      if (t && typeof t.id === "string") {
        contributedThemes.set(t.id, t);
      }
    }
  }
  if (Array.isArray(snap.snippets)) {
    setContributedSnippets(snap.snippets);
  }
  // Re-apply active theme in case an extension theme was loaded or toggled.
  applyThemeChoice(activeThemeChoice);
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
  onDemoExtEvents((payload) => {
    handleIncomingExtEvent(payload);
  });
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

  if (cmd === "format_active_editor") {
    const path = typeof payload.path === "string" ? payload.path : "";
    if (path !== "") {
      const formatted = await formatOpenEditor(path);
      if (!formatted) {
        sendToElm({
          tag: "extEvent",
          ok: true,
          data: {
            event: "message",
            data: {
              level: "info",
              message: "No active VS Code formatter extension registered edits for this file.",
            },
          },
          error: null,
        });
      }
    }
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
    prepare_spec_task: "specTaskPrepared",
    apply_rework_to_disk: "reworkApplied",
    list_extensions: "extensionsLoaded",
    search_marketplace: "marketplaceResults",
    install_marketplace_extension: "extensionsLoaded",
    install_vsix_path: "extensionsLoaded",
    import_vscode_extensions: "extensionsLoaded",
    install_starter_pack: "extensionsLoaded",
    toggle_extension: "extensionsLoaded",
    remove_extension: "extensionsLoaded",
    update_extension_setting: "extensionsLoaded",
    ext_execute_command: "extCommandExecuted",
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
    if (responseTag === "extensionsLoaded") {
      ingestExtensionsSnapshot(data);
    }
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
    if (cmd === "write_file" && typeof payload.path === "string" && typeof payload.content === "string") {
      void callBackend("ext_sync_document", {
        path: payload.path,
        language: "plain",
        content: payload.content,
        saved: true,
      });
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

  void listen<{ event: string; data: unknown }>("atlas://ext-event", (event) => {
    handleIncomingExtEvent(event.payload);
  });
}

// Global keyboard shortcuts forwarded cleanly to Elm.
// Spec: APP-3, TRM-1, EXT-5
window.addEventListener("keydown", (event) => {
  const mod = event.metaKey || event.ctrlKey;
  if (mod && !event.altKey && event.shiftKey && event.key.toLowerCase() === "p") {
    event.preventDefault();
    sendToElm({ tag: "shortcut", ok: true, data: "commandPalette", error: null });
    return;
  }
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
    } else if (key === "5") {
      event.preventDefault();
      sendToElm({ tag: "shortcut", ok: true, data: "surface:extensions", error: null });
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
  } else if (
    !mod &&
    !event.altKey &&
    (event.key === "ArrowLeft" || event.key === "ArrowRight")
  ) {
    const target = event.target as HTMLElement | null;
    const tag = target?.tagName?.toLowerCase() ?? "";
    const inEditable =
      tag === "input" ||
      tag === "textarea" ||
      tag === "select" ||
      Boolean(target?.isContentEditable) ||
      Boolean(target?.closest(".cm-editor, .xterm, atlas-editor"));
    if (!inEditable) {
      sendToElm({
        tag: "shortcut",
        ok: true,
        data: event.key === "ArrowLeft" ? "arrowLeft" : "arrowRight",
        error: null,
      });
    }
  }
});
