// `<atlas-terminal>` Custom Element wrapping xterm.js + FitAddon for Elm.
// Pools live xterm instances by `sessionId` so switching between Files, Git,
// Spec, and Agents — or collapsing the bottom Terminal dock — preserves the
// full TUI screen buffer, ANSI colors, and scrollback without flicker.
// Spec: APP-2, AGT-2, AGT-3, TRM-1, TRM-4, DSN-1, ENG-1

import "@xterm/xterm/css/xterm.css";

import { FitAddon } from "@xterm/addon-fit";
import { type ITheme, Terminal } from "@xterm/xterm";

export interface TerminalBackendTransport {
  isTauri: boolean;
  fetchScrollbackBase64: (sessionId: string) => Promise<string>;
  writeInput: (sessionId: string, data: string) => void;
  resizePty: (sessionId: string, rows: number, cols: number) => void;
}

interface PooledTerminal {
  sessionId: string;
  term: Terminal;
  fitAddon: FitAddon;
  hostEl: HTMLDivElement;
  hydrated: boolean;
  pendingChunks: Uint8Array[];
  lastRows: number;
  lastCols: number;
}

const terminalPool = new Map<string, PooledTerminal>();
let transport: TerminalBackendTransport | null = null;
let themeObserverInitialized = false;

function cssVar(style: CSSStyleDeclaration, name: string, fallback: string): string {
  const val = style.getPropertyValue(name).trim();
  return val !== "" ? val : fallback;
}

// Spec: TRM-4, DSN-1
function readTerminalTheme(): ITheme {
  const isDark = document.documentElement.getAttribute("data-theme") === "dark";
  const style = getComputedStyle(document.documentElement);
  const bg = cssVar(style, "--bg-inset", isDark ? "#010409" : "#eff2f5");
  const fg = cssVar(style, "--fg", isDark ? "#f0f6fc" : "#1f2328");
  const accent = cssVar(style, "--accent", isDark ? "#4493f8" : "#0969da");
  const selection = cssVar(style, "--selection-bg", isDark ? "#388bfd4d" : "#0969da33");
  const green = cssVar(style, "--success", isDark ? "#3fb950" : "#1a7f37");
  const red = cssVar(style, "--danger", isDark ? "#f85149" : "#d1242f");
  const yellow = cssVar(style, "--attention", isDark ? "#d29922" : "#9a6700");
  const magenta = cssVar(style, "--done", isDark ? "#ab7df8" : "#8250df");
  const muted = cssVar(style, "--fg-muted", isDark ? "#9198a1" : "#59636e");

  return {
    background: bg,
    foreground: fg,
    cursor: accent,
    cursorAccent: bg,
    selectionBackground: selection,
    black: isDark ? "#0d1117" : "#1f2328",
    red,
    green,
    yellow,
    blue: accent,
    magenta,
    cyan: isDark ? "#39c5cf" : "#0598bc",
    white: isDark ? "#e6edf3" : "#6e7781",
    brightBlack: muted,
    brightRed: red,
    brightGreen: green,
    brightYellow: yellow,
    brightBlue: accent,
    brightMagenta: magenta,
    brightCyan: isDark ? "#56d4dd" : "#0969da",
    brightWhite: isDark ? "#ffffff" : "#1f2328",
  };
}

function ensureGlobalThemeObserver(): void {
  if (themeObserverInitialized) return;
  themeObserverInitialized = true;
  const obs = new MutationObserver(() => {
    const nextTheme = readTerminalTheme();
    for (const entry of terminalPool.values()) {
      entry.term.options.theme = nextTheme;
    }
  });
  obs.observe(document.documentElement, {
    attributes: true,
    attributeFilter: ["data-theme"],
  });
}

function decodeBase64ToBytes(b64: string): Uint8Array {
  if (b64 === "") return new Uint8Array(0);
  const bin = atob(b64);
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) {
    bytes[i] = bin.charCodeAt(i);
  }
  return bytes;
}

function getOrCreatePooledTerminal(sessionId: string): PooledTerminal {
  ensureGlobalThemeObserver();
  const existing = terminalPool.get(sessionId);
  if (existing) return existing;

  const style = getComputedStyle(document.documentElement);
  const monoFont = cssVar(
    style,
    "--mono",
    'ui-monospace, SFMono-Regular, "SF Mono", "JetBrains Mono", Menlo, Consolas, monospace',
  );

  const hostEl = document.createElement("div");
  hostEl.className = "atlas-xterm-host";

  const term = new Terminal({
    cursorBlink: true,
    fontFamily: monoFont,
    fontSize: 12.5,
    lineHeight: 1.32,
    scrollback: 5000,
    convertEol: false,
    theme: readTerminalTheme(),
  });
  const fitAddon = new FitAddon();
  term.loadAddon(fitAddon);

  const entry: PooledTerminal = {
    sessionId,
    term,
    fitAddon,
    hostEl,
    hydrated: false,
    pendingChunks: [],
    lastRows: 24,
    lastCols: 80,
  };

  term.onData((data) => {
    transport?.writeInput(sessionId, data);
  });

  terminalPool.set(sessionId, entry);

  if (transport) {
    void transport
      .fetchScrollbackBase64(sessionId)
      .then((b64) => {
        if (entry.hydrated) return;
        entry.hydrated = true;
        const histBytes = decodeBase64ToBytes(b64);
        if (histBytes.length > 0 && entry.pendingChunks.length === 0) {
          entry.term.write(histBytes);
        } else {
          for (const chunk of entry.pendingChunks) {
            entry.term.write(chunk);
          }
        }
        entry.pendingChunks = [];
      })
      .catch(() => {
        entry.hydrated = true;
        for (const chunk of entry.pendingChunks) {
          entry.term.write(chunk);
        }
        entry.pendingChunks = [];
      });
  } else {
    entry.hydrated = true;
  }

  return entry;
}

export function configureTerminalTransport(next: TerminalBackendTransport): void {
  transport = next;
}

export function pushPtyOutputBase64(sessionId: string, dataBase64: string): void {
  if (!sessionId || !dataBase64) return;
  const entry = getOrCreatePooledTerminal(sessionId);
  const bytes = decodeBase64ToBytes(dataBase64);
  if (bytes.length === 0) return;
  if (!entry.hydrated) {
    entry.pendingChunks.push(bytes);
  } else {
    entry.term.write(bytes);
  }
}

export function pushPtyOutputText(sessionId: string, text: string): void {
  if (!sessionId || text === "") return;
  const entry = getOrCreatePooledTerminal(sessionId);
  const bytes = new TextEncoder().encode(text);
  entry.hydrated = true;
  entry.term.write(bytes);
}

export function clearPooledTerminal(sessionId: string): void {
  const entry = terminalPool.get(sessionId);
  if (entry) {
    entry.term.clear();
  }
}

export function disposePooledTerminal(sessionId: string): void {
  const entry = terminalPool.get(sessionId);
  if (!entry) return;
  terminalPool.delete(sessionId);
  entry.term.dispose();
  entry.hostEl.remove();
}

export class AtlasTerminalElement extends HTMLElement {
  private _sessionId = "";
  private resizeObserver: ResizeObserver | null = null;
  private openedTerminals = new WeakSet<Terminal>();

  get sessionId(): string {
    return this._sessionId;
  }

  set sessionId(next: string) {
    const clean = typeof next === "string" ? next : "";
    if (this._sessionId === clean) return;
    this._sessionId = clean;
    this.mountActiveSession();
  }

  connectedCallback(): void {
    this.mountActiveSession();
    this.resizeObserver = new ResizeObserver(() => {
      this.fitActiveSession();
    });
    this.resizeObserver.observe(this);
  }

  disconnectedCallback(): void {
    if (this.resizeObserver !== null) {
      this.resizeObserver.disconnect();
      this.resizeObserver = null;
    }
  }

  private mountActiveSession(): void {
    if (!this.isConnected || this._sessionId === "") {
      this.replaceChildren();
      return;
    }
    const pooled = getOrCreatePooledTerminal(this._sessionId);
    if (pooled.hostEl.parentElement !== this) {
      this.replaceChildren(pooled.hostEl);
    }
    if (!pooled.term.element && !this.openedTerminals.has(pooled.term)) {
      this.openedTerminals.add(pooled.term);
      pooled.term.open(pooled.hostEl);
    }
    pooled.term.options.theme = readTerminalTheme();
    requestAnimationFrame(() => {
      this.fitActiveSession();
      pooled.term.focus();
    });
  }

  private fitActiveSession(): void {
    if (this._sessionId === "" || this.clientWidth < 20 || this.clientHeight < 20) return;
    const pooled = terminalPool.get(this._sessionId);
    if (!pooled || !pooled.term.element) return;
    try {
      pooled.fitAddon.fit();
      const rows = pooled.term.rows;
      const cols = pooled.term.cols;
      if (rows !== pooled.lastRows || cols !== pooled.lastCols) {
        pooled.lastRows = rows;
        pooled.lastCols = cols;
        transport?.resizePty(this._sessionId, rows, cols);
      }
    } catch {
      // Ignore transient layout pass before DOM geometry settles.
    }
  }
}

export function registerAtlasTerminal(): void {
  if (!customElements.get("atlas-terminal")) {
    customElements.define("atlas-terminal", AtlasTerminalElement);
  }
}
