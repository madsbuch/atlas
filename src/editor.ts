// `<atlas-editor>` Custom Element wrapping CodeMirror 6 for Elm, equipped with:
// 1. Theme-synchronized syntax highlighting (`--syntax-*` tokens & VS Code themes)
// 2. Per-line Git gutter markers (`added`, `modified`, `deleted`)
// 3. Toggleable VS Code-style right-hand Canvas Minimap with viewport slider
// 4. Live VS Code Extension Host bridge (snippets & runtime completions, inline
//    lint diagnostics, hover tooltips, F12 / Mod+Click Go-to-Definition, and
//    document formatting / WorkspaceEdit application).
// Spec: FIL-4, FIL-6, FIL-7, FIL-11, EXT-2, EXT-4, GIT-7, DSN-1, ENG-1

import {
  autocompletion,
  type Completion,
  type CompletionContext,
  type CompletionResult,
  snippetCompletion,
} from "@codemirror/autocomplete";
import { defaultKeymap, history, historyKeymap, indentWithTab } from "@codemirror/commands";
import { css } from "@codemirror/lang-css";
import { html } from "@codemirror/lang-html";
import { javascript } from "@codemirror/lang-javascript";
import { json } from "@codemirror/lang-json";
import { markdown } from "@codemirror/lang-markdown";
import { python } from "@codemirror/lang-python";
import { rust } from "@codemirror/lang-rust";
import {
  bracketMatching,
  HighlightStyle,
  indentOnInput,
  syntaxHighlighting,
} from "@codemirror/language";
import { type Diagnostic as CmDiagnostic, setDiagnostics } from "@codemirror/lint";
import { highlightSelectionMatches, searchKeymap } from "@codemirror/search";
import { Compartment, EditorState, type Extension, RangeSetBuilder } from "@codemirror/state";
import {
  drawSelection,
  EditorView,
  gutter,
  GutterMarker,
  highlightActiveLine,
  highlightActiveLineGutter,
  hoverTooltip,
  keymap,
  lineNumbers,
} from "@codemirror/view";
import { tags } from "@lezer/highlight";

export interface GitGutterEntry {
  line: number;
  kind: "added" | "modified" | "deleted";
}

export interface EditorDiagnosticEntry {
  line: number;
  col: number;
  endLine: number;
  endCol: number;
  message: string;
  severity: "error" | "warning" | "info";
  source: string;
}

export interface EditorSnippetEntry {
  language: string;
  prefix: string;
  label: string;
  body: string;
  description: string;
  extensionId: string;
}

export interface EditorRangeEdit {
  startLine: number;
  startCol: number;
  endLine: number;
  endCol: number;
  newText: string;
}

export interface EditorExtensionTransport {
  syncDocument: (path: string, language: string, content: string, saved: boolean) => void;
  complete: (
    path: string,
    line: number,
    col: number,
  ) => Promise<
    {
      label: string;
      detail: string;
      documentation: string;
      insertText: string;
      isSnippet: boolean;
    }[]
  >;
  hover: (path: string, line: number, col: number) => Promise<string[]>;
  definition: (
    path: string,
    line: number,
    col: number,
  ) => Promise<{ path: string; line: number; col: number } | null>;
  formatDocument: (path: string) => Promise<EditorRangeEdit[]>;
}

let extTransport: EditorExtensionTransport | null = null;
let globalSnippets: EditorSnippetEntry[] = [];
const activeEditors = new Set<AtlasEditorElement>();

export function configureEditorExtensionBridge(transport: EditorExtensionTransport): void {
  extTransport = transport;
}

export function setContributedSnippets(snippets: EditorSnippetEntry[]): void {
  globalSnippets = Array.isArray(snippets) ? snippets : [];
}

export function applyExternalEditsToOpenEditor(path: string, edits: EditorRangeEdit[]): boolean {
  for (const ed of activeEditors) {
    if (ed.filePath === path) {
      return ed.applyRangeEdits(edits);
    }
  }
  return false;
}

export async function formatOpenEditor(path: string): Promise<boolean> {
  if (!extTransport) return false;
  const edits = await extTransport.formatDocument(path);
  if (!Array.isArray(edits) || edits.length === 0) return false;
  return applyExternalEditsToOpenEditor(path, edits);
}

export function notifyEditorThemesChanged(): void {
  for (const ed of activeEditors) {
    ed.refreshThemeAndMinimap();
  }
}

/** Converts VS Code snippet syntax (`$1`, `${1:name}`, `$0`) to CodeMirror snippet syntax. */
function toCodeMirrorSnippet(vscodeBody: string): string {
  return vscodeBody
    .replace(/\$\{0(?::([^}]*))?\}/g, "${}")
    .replace(/\$0\b/g, "${}")
    .replace(/\$(\d+)\b/g, (_m, idx: string) => `\${${idx}}`);
}

class GitLineMarker extends GutterMarker {
  readonly kind: GitGutterEntry["kind"];

  constructor(kind: GitGutterEntry["kind"]) {
    super();
    this.kind = kind;
  }

  override toDOM(): HTMLElement {
    const el = document.createElement("div");
    el.className = `cm-git-marker cm-git-${this.kind}`;
    return el;
  }
}

const ADDED_MARKER = new GitLineMarker("added");
const MODIFIED_MARKER = new GitLineMarker("modified");
const DELETED_MARKER = new GitLineMarker("deleted");

const atlasHighlightStyle = HighlightStyle.define([
  {
    tag: [
      tags.keyword,
      tags.controlKeyword,
      tags.operatorKeyword,
      tags.definitionKeyword,
      tags.moduleKeyword,
      tags.modifier,
    ],
    color: "var(--syntax-keyword)",
    fontWeight: "600",
  },
  {
    tag: [tags.operator, tags.compareOperator, tags.arithmeticOperator, tags.logicOperator],
    color: "var(--syntax-keyword)",
  },
  {
    tag: [tags.string, tags.special(tags.string), tags.character, tags.regexp],
    color: "var(--syntax-string)",
  },
  {
    tag: [tags.number, tags.integer, tags.float, tags.bool, tags.null, tags.atom],
    color: "var(--syntax-number)",
  },
  {
    tag: [tags.propertyName, tags.attributeName, tags.labelName],
    color: "var(--syntax-property)",
  },
  {
    tag: [
      tags.typeName,
      tags.className,
      tags.namespace,
      tags.tagName,
      tags.annotation,
      tags.self,
    ],
    color: "var(--syntax-type)",
  },
  {
    tag: [
      tags.function(tags.variableName),
      tags.function(tags.propertyName),
      tags.macroName,
      tags.special(tags.variableName),
    ],
    color: "var(--syntax-function)",
  },
  {
    tag: [tags.comment, tags.lineComment, tags.blockComment, tags.docComment],
    color: "var(--syntax-comment)",
    fontStyle: "italic",
  },
  {
    tag: [tags.heading],
    color: "var(--accent)",
    fontWeight: "700",
  },
  {
    tag: [tags.emphasis],
    fontStyle: "italic",
  },
  {
    tag: [tags.strong],
    fontWeight: "700",
  },
  {
    tag: [tags.link, tags.url],
    color: "var(--accent)",
    textDecoration: "underline",
  },
  {
    tag: [tags.punctuation, tags.separator, tags.bracket, tags.brace, tags.squareBracket],
    color: "var(--fg-muted)",
  },
]);

function isDarkThemeActive(): boolean {
  return document.documentElement.getAttribute("data-theme") === "dark";
}

function buildEditorChromeTheme(dark: boolean): Extension {
  return EditorView.theme(
    {
      "&": {
        backgroundColor: "var(--bg)",
        color: "var(--fg)",
      },
      ".cm-content": {
        caretColor: "var(--accent)",
      },
      ".cm-cursor, .cm-dropCursor": {
        borderLeftColor: "var(--accent)",
        borderLeftWidth: "2px",
      },
      "&.cm-focused > .cm-scroller > .cm-selectionLayer .cm-selectionBackground, .cm-selectionBackground, .cm-content ::selection":
        {
          backgroundColor: "var(--selection-bg)",
        },
      ".cm-gutters": {
        backgroundColor: "var(--bg-subtle)",
        color: "var(--fg-subtle)",
        borderRight: "1px solid var(--border-muted)",
      },
      ".cm-activeLine": {
        backgroundColor: "var(--bg-hover)",
      },
      ".cm-activeLineGutter": {
        backgroundColor: "var(--bg-active)",
        color: "var(--fg)",
      },
      ".cm-selectionMatch": {
        backgroundColor: "var(--attention-bg)",
      },
      ".cm-matchingBracket": {
        backgroundColor: "var(--accent-bg)",
        color: "var(--accent)",
        outline: "1px solid var(--border)",
      },
      ".cm-tooltip": {
        backgroundColor: "var(--bg-overlay)",
        color: "var(--fg)",
        border: "1px solid var(--border)",
        borderRadius: "var(--radius)",
      },
      ".cm-tooltip-autocomplete > ul > li[aria-selected]": {
        backgroundColor: "var(--accent-bg)",
        color: "var(--fg)",
      },
    },
    { dark },
  );
}

function languageExtension(lang: string): Extension {
  switch (lang) {
    case "rust":
      return rust();
    case "typescript":
      return javascript({ typescript: true, jsx: true });
    case "javascript":
      return javascript({ jsx: true });
    case "json":
      return json();
    case "markdown":
      return markdown();
    case "css":
      return css();
    case "html":
      return html();
    case "python":
      return python();
    default:
      return [];
  }
}

function buildGitGutterExtension(entries: readonly GitGutterEntry[]): Extension {
  return gutter({
    class: "cm-git-gutter",
    markers(view) {
      const builder = new RangeSetBuilder<GutterMarker>();
      const doc = view.state.doc;
      const sorted = [...entries]
        .filter((e) => e.line >= 1 && e.line <= doc.lines)
        .sort((a, b) => a.line - b.line);
      let lastLine = 0;
      for (const entry of sorted) {
        if (entry.line === lastLine) continue;
        lastLine = entry.line;
        const lineInfo = doc.line(entry.line);
        const marker =
          entry.kind === "added"
            ? ADDED_MARKER
            : entry.kind === "deleted"
              ? DELETED_MARKER
              : MODIFIED_MARKER;
        builder.add(lineInfo.from, lineInfo.from, marker);
      }
      return builder.finish();
    },
  });
}

const MINIMAP_KEYWORDS = new Set([
  "fn",
  "pub",
  "let",
  "mut",
  "const",
  "use",
  "mod",
  "struct",
  "enum",
  "impl",
  "match",
  "if",
  "else",
  "for",
  "while",
  "loop",
  "return",
  "async",
  "await",
  "import",
  "export",
  "from",
  "function",
  "class",
  "interface",
  "type",
  "case",
  "of",
  "in",
  "module",
  "exposing",
  "def",
]);

function readCssColor(style: CSSStyleDeclaration, name: string, fallback: string): string {
  const v = style.getPropertyValue(name).trim();
  return v !== "" ? v : fallback;
}

export class AtlasEditorElement extends HTMLElement {
  private view: EditorView | null = null;
  private minimapWrapEl: HTMLDivElement | null = null;
  private minimapCanvasEl: HTMLCanvasElement | null = null;
  private minimapSliderEl: HTMLDivElement | null = null;
  private resizeObserver: ResizeObserver | null = null;
  private themeObserver: MutationObserver | null = null;
  private minimapDragging = false;
  private minimapRaf = 0;
  private syncTimer: ReturnType<typeof setTimeout> | null = null;

  private languageCompartment = new Compartment();
  private gutterCompartment = new Compartment();
  private readOnlyCompartment = new Compartment();
  private themeCompartment = new Compartment();

  private _docKey = "";
  private _appliedDocKey = "";
  private _resetScheduled = false;
  private _initialValue = "";
  private _language = "plain";
  private _gutterMarkers: GitGutterEntry[] = [];
  private _diagnostics: EditorDiagnosticEntry[] = [];
  private _jumpToLine = 0;
  private _appliedJumpKey = "";
  private _readOnly = false;
  private _showMinimap = true;
  private _suppressChange = false;

  get filePath(): string {
    const idx = this._docKey.indexOf("::");
    return idx >= 0 ? this._docKey.slice(0, idx) : this._docKey;
  }

  get docKey(): string {
    return this._docKey;
  }

  set docKey(next: string) {
    if (this._docKey === next) return;
    this._docKey = next;
    this.scheduleReset();
  }

  get initialValue(): string {
    return this._initialValue;
  }

  set initialValue(next: string) {
    if (this._initialValue === next) return;
    this._initialValue = next;
    if (this._docKey !== this._appliedDocKey) {
      this.scheduleReset();
    }
  }

  get language(): string {
    return this._language;
  }

  set language(next: string) {
    if (this._language === next) return;
    this._language = next;
    if (this.view !== null && !this._resetScheduled) {
      this.view.dispatch({
        effects: this.languageCompartment.reconfigure(languageExtension(next)),
      });
      this.scheduleMinimapDraw();
    }
  }

  get gutterMarkers(): GitGutterEntry[] {
    return this._gutterMarkers;
  }

  set gutterMarkers(next: GitGutterEntry[]) {
    const safe = Array.isArray(next) ? next : [];
    this._gutterMarkers = safe;
    if (this.view !== null && !this._resetScheduled) {
      this.view.dispatch({
        effects: this.gutterCompartment.reconfigure(buildGitGutterExtension(safe)),
      });
      this.scheduleMinimapDraw();
    }
  }

  get diagnostics(): EditorDiagnosticEntry[] {
    return this._diagnostics;
  }

  set diagnostics(next: EditorDiagnosticEntry[]) {
    this._diagnostics = Array.isArray(next) ? next : [];
    this.applyDiagnosticsToView();
    this.scheduleMinimapDraw();
  }

  get showMinimap(): boolean {
    return this._showMinimap;
  }

  set showMinimap(next: boolean) {
    const flag = Boolean(next);
    if (this._showMinimap === flag) return;
    this._showMinimap = flag;
    if (this.minimapWrapEl) {
      this.minimapWrapEl.style.display = flag ? "block" : "none";
    }
    if (flag) {
      this.scheduleMinimapDraw();
    }
  }

  get jumpToLine(): number {
    return this._jumpToLine;
  }

  set jumpToLine(next: number) {
    this._jumpToLine = typeof next === "number" ? next : 0;
    if (!this._resetScheduled) {
      this.applyJumpIfNeeded();
    }
  }

  get readOnly(): boolean {
    return this._readOnly;
  }

  set readOnly(next: boolean) {
    const flag = Boolean(next);
    if (this._readOnly === flag) return;
    this._readOnly = flag;
    if (this.view !== null && !this._resetScheduled) {
      this.view.dispatch({
        effects: this.readOnlyCompartment.reconfigure(EditorState.readOnly.of(flag)),
      });
    }
  }

  connectedCallback(): void {
    activeEditors.add(this);
    if (this.view === null) {
      this.innerHTML = "";
      const cmHost = document.createElement("div");
      cmHost.className = "atlas-cm-host";

      const minimapWrap = document.createElement("div");
      minimapWrap.className = "atlas-minimap";
      minimapWrap.style.display = this._showMinimap ? "block" : "none";

      const canvas = document.createElement("canvas");
      canvas.className = "atlas-minimap-canvas";
      const slider = document.createElement("div");
      slider.className = "atlas-minimap-slider";

      minimapWrap.appendChild(canvas);
      minimapWrap.appendChild(slider);
      this.appendChild(cmHost);
      this.appendChild(minimapWrap);

      this.minimapWrapEl = minimapWrap;
      this.minimapCanvasEl = canvas;
      this.minimapSliderEl = slider;

      minimapWrap.addEventListener("pointerdown", this.onMinimapPointerDown);
      minimapWrap.addEventListener("pointermove", this.onMinimapPointerMove);
      minimapWrap.addEventListener("pointerup", this.onMinimapPointerUp);
      minimapWrap.addEventListener("pointercancel", this.onMinimapPointerUp);

      this._appliedDocKey = this._docKey;
      this.view = new EditorView({
        state: this.createEditorState(this._initialValue),
        parent: cmHost,
      });
      this.view.scrollDOM.addEventListener("scroll", this.onEditorScroll, { passive: true });
      this.applyDiagnosticsToView();
      this.applyJumpIfNeeded();
      this.pushDocSyncToExtHost(false);
      this.scheduleMinimapDraw();
    }

    this.resizeObserver = new ResizeObserver(() => {
      this.scheduleMinimapDraw();
    });
    this.resizeObserver.observe(this);

    this.themeObserver = new MutationObserver(() => {
      this.refreshThemeAndMinimap();
    });
    this.themeObserver.observe(document.documentElement, {
      attributes: true,
      attributeFilter: ["data-theme", "style"],
    });
  }

  disconnectedCallback(): void {
    activeEditors.delete(this);
    if (this.syncTimer !== null) {
      clearTimeout(this.syncTimer);
      this.syncTimer = null;
    }
    if (this.minimapRaf !== 0) {
      cancelAnimationFrame(this.minimapRaf);
      this.minimapRaf = 0;
    }
    if (this.resizeObserver !== null) {
      this.resizeObserver.disconnect();
      this.resizeObserver = null;
    }
    if (this.themeObserver !== null) {
      this.themeObserver.disconnect();
      this.themeObserver = null;
    }
    if (this.view !== null) {
      this.view.scrollDOM.removeEventListener("scroll", this.onEditorScroll);
      this.view.destroy();
      this.view = null;
    }
  }

  refreshThemeAndMinimap(): void {
    if (this.view !== null) {
      this.view.dispatch({
        effects: this.themeCompartment.reconfigure(buildEditorChromeTheme(isDarkThemeActive())),
      });
    }
    this.scheduleMinimapDraw();
  }

  applyRangeEdits(edits: EditorRangeEdit[]): boolean {
    if (!this.view || edits.length === 0) return false;
    const doc = this.view.state.doc;
    const toOffset = (line: number, col: number): number => {
      const clampedLine = Math.max(1, Math.min(line, doc.lines));
      const info = doc.line(clampedLine);
      return Math.min(info.to, info.from + Math.max(0, col - 1));
    };
    const changes = edits
      .map((e) => ({
        from: toOffset(e.startLine, e.startCol),
        to: toOffset(e.endLine, e.endCol),
        insert: e.newText,
      }))
      .sort((a, b) => a.from - b.from);
    this.view.dispatch({ changes });
    return true;
  }

  private applyDiagnosticsToView(): void {
    if (!this.view) return;
    const doc = this.view.state.doc;
    const cmDiags: CmDiagnostic[] = [];
    for (const d of this._diagnostics) {
      const startLine = Math.max(1, Math.min(d.line, doc.lines));
      const endLine = Math.max(startLine, Math.min(d.endLine || d.line, doc.lines));
      const sInfo = doc.line(startLine);
      const eInfo = doc.line(endLine);
      const from = Math.min(sInfo.to, sInfo.from + Math.max(0, (d.col || 1) - 1));
      const rawTo = Math.min(eInfo.to, eInfo.from + Math.max(0, (d.endCol || d.col + 1) - 1));
      const to = Math.max(from, rawTo === from ? Math.min(sInfo.to, from + 1) : rawTo);
      cmDiags.push({
        from,
        to,
        severity: d.severity,
        source: d.source,
        message: d.message,
      });
    }
    this.view.dispatch(setDiagnostics(this.view.state, cmDiags));
  }

  private pushDocSyncToExtHost(immediate: boolean): void {
    if (!extTransport || !this.view || !this.filePath) return;
    if (this.syncTimer !== null) {
      clearTimeout(this.syncTimer);
      this.syncTimer = null;
    }
    const send = () => {
      if (!this.view || !extTransport) return;
      extTransport.syncDocument(
        this.filePath,
        this._language,
        this.view.state.doc.toString(),
        false,
      );
    };
    if (immediate) send();
    else this.syncTimer = setTimeout(send, 180);
  }

  private scheduleReset(): void {
    if (this._resetScheduled || this.view === null) return;
    this._resetScheduled = true;
    queueMicrotask(() => {
      this._resetScheduled = false;
      this.resetDocument();
    });
  }

  private completionSource = async (
    context: CompletionContext,
  ): Promise<CompletionResult | null> => {
    const word = context.matchBefore(/[\w@.$#-]+/);
    if (!word && !context.explicit) return null;
    const from = word ? word.from : context.pos;
    const options: Completion[] = [];

    for (const snip of globalSnippets) {
      if (
        snip.language === this._language ||
        snip.language === "*" ||
        snip.language === "plain" ||
        snip.language === "plaintext"
      ) {
        options.push(
          snippetCompletion(toCodeMirrorSnippet(snip.body), {
            label: snip.prefix,
            detail: `${snip.label} (${snip.extensionId})`,
            info: snip.description,
            type: "keyword",
          }),
        );
      }
    }

    if (extTransport && this.filePath) {
      const lineObj = context.state.doc.lineAt(context.pos);
      const col = context.pos - lineObj.from + 1;
      try {
        const items = await extTransport.complete(this.filePath, lineObj.number, col);
        for (const item of items) {
          if (item.isSnippet) {
            options.push(
              snippetCompletion(toCodeMirrorSnippet(item.insertText), {
                label: item.label,
                detail: item.detail,
                info: item.documentation || undefined,
                type: "function",
              }),
            );
          } else {
            options.push({
              label: item.label,
              apply: item.insertText,
              detail: item.detail || undefined,
              info: item.documentation || undefined,
              type: "variable",
            });
          }
        }
      } catch {
        // Ignore completion transport errors.
      }
    }

    if (options.length === 0) return null;
    return { from, options };
  };

  private hoverExtension(): Extension {
    return hoverTooltip(async (view, pos) => {
      if (!extTransport || !this.filePath) return null;
      const lineObj = view.state.doc.lineAt(pos);
      const col = pos - lineObj.from + 1;
      const contents = await extTransport.hover(this.filePath, lineObj.number, col);
      if (!contents || contents.length === 0) return null;
      return {
        pos,
        above: true,
        create() {
          const dom = document.createElement("div");
          dom.className = "atlas-ext-hover";
          dom.textContent = contents.join("\n\n");
          return { dom };
        },
      };
    });
  }

  private async triggerGoToDefinition(pos: number): Promise<boolean> {
    if (!extTransport || !this.view || !this.filePath) return false;
    const lineObj = this.view.state.doc.lineAt(pos);
    const col = pos - lineObj.from + 1;
    const loc = await extTransport.definition(this.filePath, lineObj.number, col);
    if (!loc) return false;
    this.dispatchEvent(
      new CustomEvent("editor-goto-def", {
        bubbles: true,
        detail: { path: loc.path, line: loc.line },
      }),
    );
    return true;
  }

  private createEditorState(doc: string): EditorState {
    return EditorState.create({
      doc,
      extensions: [
        this.themeCompartment.of(buildEditorChromeTheme(isDarkThemeActive())),
        this.gutterCompartment.of(buildGitGutterExtension(this._gutterMarkers)),
        lineNumbers(),
        highlightActiveLineGutter(),
        history(),
        drawSelection(),
        indentOnInput(),
        bracketMatching(),
        highlightActiveLine(),
        highlightSelectionMatches(),
        syntaxHighlighting(atlasHighlightStyle),
        autocompletion({ override: [this.completionSource] }),
        this.hoverExtension(),
        this.languageCompartment.of(languageExtension(this._language)),
        this.readOnlyCompartment.of(EditorState.readOnly.of(this._readOnly)),
        EditorView.domEventHandlers({
          mousedown: (event, view) => {
            if ((event.ctrlKey || event.metaKey) && event.button === 0) {
              const pos = view.posAtCoords({ x: event.clientX, y: event.clientY });
              if (pos !== null) {
                void this.triggerGoToDefinition(pos);
              }
            }
            return false;
          },
        }),
        keymap.of([
          {
            key: "Mod-s",
            run: () => {
              this.dispatchEvent(new CustomEvent("editor-save", { bubbles: true }));
              return true;
            },
          },
          {
            key: "F12",
            run: (view) => {
              void this.triggerGoToDefinition(view.state.selection.main.head);
              return true;
            },
          },
          {
            key: "Shift-Alt-f",
            run: () => {
              if (this.filePath) {
                void formatOpenEditor(this.filePath);
              }
              return true;
            },
          },
          indentWithTab,
          ...defaultKeymap,
          ...historyKeymap,
          ...searchKeymap,
        ]),
        EditorView.updateListener.of((update) => {
          if (update.docChanged || update.selectionSet) {
            this.scheduleMinimapDraw();
          }
          if (this._suppressChange) return;
          const pos = update.state.selection.main.head;
          const lineObj = update.state.doc.lineAt(pos);
          const line = lineObj.number;
          const col = pos - lineObj.from + 1;
          if (update.docChanged) {
            this.pushDocSyncToExtHost(false);
            this.dispatchEvent(
              new CustomEvent("editor-change", {
                detail: {
                  value: update.state.doc.toString(),
                  line,
                  col,
                },
              }),
            );
          } else if (update.selectionSet) {
            this.dispatchEvent(
              new CustomEvent("editor-cursor", {
                detail: { line, col },
              }),
            );
          }
        }),
      ],
    });
  }

  private resetDocument(): void {
    if (this.view === null) return;
    this._suppressChange = true;
    try {
      this._appliedDocKey = this._docKey;
      this.view.setState(this.createEditorState(this._initialValue));
      this.applyDiagnosticsToView();
      this._appliedJumpKey = "";
      this.applyJumpIfNeeded();
      this.pushDocSyncToExtHost(true);
      this.scheduleMinimapDraw();
    } finally {
      this._suppressChange = false;
    }
  }

  private applyJumpIfNeeded(): void {
    if (this.view === null || this._jumpToLine <= 0) return;
    const jumpKey = `${this._docKey}@${this._jumpToLine}`;
    if (this._appliedJumpKey === jumpKey) return;
    this._appliedJumpKey = jumpKey;
    const clamped = Math.min(Math.max(1, this._jumpToLine), this.view.state.doc.lines);
    const lineInfo = this.view.state.doc.line(clamped);
    this.view.dispatch({
      selection: { anchor: lineInfo.from },
      effects: EditorView.scrollIntoView(lineInfo.from, { y: "center" }),
    });
  }

  // ------------------------------------------------ VS Code Right File Minimap
  // Spec: FIL-11

  private onEditorScroll = (): void => {
    this.updateMinimapSlider();
  };

  private scheduleMinimapDraw(): void {
    if (!this._showMinimap || this.minimapRaf !== 0) return;
    this.minimapRaf = requestAnimationFrame(() => {
      this.minimapRaf = 0;
      this.drawMinimap();
      this.updateMinimapSlider();
    });
  }

  private getMinimapPitch(totalLines: number, height: number): number {
    if (totalLines <= 0 || height <= 0) return 3;
    const natural = 3;
    if (totalLines * natural <= height) return natural;
    return Math.max(0.35, height / totalLines);
  }

  private drawMinimap(): void {
    if (!this._showMinimap || !this.view || !this.minimapCanvasEl || !this.minimapWrapEl) return;
    const rect = this.minimapWrapEl.getBoundingClientRect();
    const w = Math.max(1, Math.floor(rect.width));
    const h = Math.max(1, Math.floor(rect.height));
    const dpr = Math.max(1, window.devicePixelRatio || 1);

    const canvas = this.minimapCanvasEl;
    const targetW = Math.floor(w * dpr);
    const targetH = Math.floor(h * dpr);
    if (canvas.width !== targetW || canvas.height !== targetH) {
      canvas.width = targetW;
      canvas.height = targetH;
    }

    const ctx = canvas.getContext("2d");
    if (!ctx) return;
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, w, h);

    const style = getComputedStyle(document.documentElement);
    const bgSubtle = readCssColor(style, "--bg-subtle", "#151b23");
    const fgMuted = readCssColor(style, "--fg-muted", "#8b949e");
    const kwColor = readCssColor(style, "--syntax-keyword", "#ff7b72");
    const strColor = readCssColor(style, "--syntax-string", "#a5d6ff");
    const numColor = readCssColor(style, "--syntax-number", "#79c0ff");
    const cmtColor = readCssColor(style, "--syntax-comment", "#656c76");
    const typColor = readCssColor(style, "--syntax-type", "#ffa657");
    const accColor = readCssColor(style, "--accent", "#4493f8");
    const addColor = readCssColor(style, "--success", "#3fb950");
    const modColor = readCssColor(style, "--attention", "#d29922");
    const delColor = readCssColor(style, "--danger", "#f85149");
    const activeBg = readCssColor(style, "--accent-bg", "rgba(56,139,253,0.2)");

    ctx.fillStyle = bgSubtle;
    ctx.fillRect(0, 0, w, h);

    const doc = this.view.state.doc;
    const totalLines = doc.lines;
    const pitch = this.getMinimapPitch(totalLines, h);
    const barH = Math.max(1, Math.min(2, pitch * 0.68));
    const cursorLine = doc.lineAt(this.view.state.selection.main.head).number;

    // Highlight active cursor line across the minimap.
    const cursorY = (cursorLine - 1) * pitch;
    ctx.fillStyle = activeBg;
    ctx.fillRect(0, cursorY, w, Math.max(2, pitch));

    // Step lines (coalescing when >2500 lines so drawing always stays < 1.5ms).
    const step = totalLines > 2500 ? Math.ceil(totalLines / 1600) : 1;
    const maxCols = 76;
    const xBase = 6;
    const colScale = Math.max(0.65, (w - 14) / maxCols);

    ctx.globalAlpha = 0.82;
    for (let lineNo = 1; lineNo <= totalLines; lineNo += step) {
      const text = doc.line(lineNo).text;
      if (text.length === 0) continue;
      const y = (lineNo - 1) * pitch;
      if (y > h) break;

      const trimmed = text.trimStart();
      if (trimmed.length === 0) continue;
      const isComment =
        trimmed.startsWith("//") ||
        trimmed.startsWith("#") ||
        trimmed.startsWith("--") ||
        trimmed.startsWith("/*") ||
        trimmed.startsWith("*");

      let col = 0;
      const limit = Math.min(text.length, maxCols);
      while (col < limit) {
        const ch = text.charCodeAt(col);
        if (ch <= 32) {
          col += ch === 9 ? 2 : 1;
          continue;
        }
        const runStart = col;
        while (col < limit && text.charCodeAt(col) > 32) {
          col += 1;
        }
        const token = text.slice(runStart, col);
        if (isComment) {
          ctx.fillStyle = cmtColor;
        } else if (token.startsWith('"') || token.startsWith("'") || token.startsWith("`")) {
          ctx.fillStyle = strColor;
        } else if (MINIMAP_KEYWORDS.has(token)) {
          ctx.fillStyle = kwColor;
        } else if (token.charCodeAt(0) >= 65 && token.charCodeAt(0) <= 90) {
          ctx.fillStyle = typColor;
        } else if (token.charCodeAt(0) >= 48 && token.charCodeAt(0) <= 57) {
          ctx.fillStyle = numColor;
        } else {
          ctx.fillStyle = fgMuted;
        }
        const x = xBase + runStart * colScale;
        const runW = Math.max(1.5, (col - runStart) * colScale - 0.5);
        ctx.fillRect(x, y, runW, barH);
      }
    }
    ctx.globalAlpha = 1;

    // Git gutter change indicators along the left edge of the minimap.
    for (const gm of this._gutterMarkers) {
      if (gm.line < 1 || gm.line > totalLines) continue;
      const y = (gm.line - 1) * pitch;
      ctx.fillStyle =
        gm.kind === "added" ? addColor : gm.kind === "deleted" ? delColor : modColor;
      ctx.fillRect(1, y, 2.5, Math.max(2, pitch));
    }

    // Extension diagnostic ticks along the right edge of the minimap.
    for (const d of this._diagnostics) {
      if (d.line < 1 || d.line > totalLines) continue;
      const y = (d.line - 1) * pitch;
      ctx.fillStyle =
        d.severity === "error" ? delColor : d.severity === "warning" ? modColor : accColor;
      ctx.fillRect(w - 4, y, 3, Math.max(3, pitch + 1));
    }
  }

  private updateMinimapSlider(): void {
    if (!this._showMinimap || !this.view || !this.minimapWrapEl || !this.minimapSliderEl) return;
    const scroller = this.view.scrollDOM;
    const wrapH = this.minimapWrapEl.clientHeight;
    if (wrapH <= 0) return;

    const docLines = this.view.state.doc.lines;
    const pitch = this.getMinimapPitch(docLines, wrapH);
    const renderedContentH = Math.min(wrapH, Math.max(24, docLines * pitch));

    const maxScroll = Math.max(1, scroller.scrollHeight - scroller.clientHeight);
    const visibleRatio = Math.min(1, scroller.clientHeight / Math.max(1, scroller.scrollHeight));
    const sliderH = Math.max(22, Math.round(renderedContentH * visibleRatio));
    const scrollFraction =
      scroller.scrollHeight <= scroller.clientHeight
        ? 0
        : Math.min(1, Math.max(0, scroller.scrollTop / maxScroll));
    const sliderTop = Math.round(scrollFraction * Math.max(0, renderedContentH - sliderH));

    this.minimapSliderEl.style.height = `${sliderH}px`;
    this.minimapSliderEl.style.transform = `translateY(${sliderTop}px)`;
  }

  private scrollEditorToMinimapY(clientY: number): void {
    if (!this.view || !this.minimapWrapEl) return;
    const rect = this.minimapWrapEl.getBoundingClientRect();
    const wrapH = Math.max(1, rect.height);
    const pitch = this.getMinimapPitch(this.view.state.doc.lines, wrapH);
    const renderedH = Math.min(wrapH, Math.max(24, this.view.state.doc.lines * pitch));
    const relY = Math.max(0, Math.min(renderedH, clientY - rect.top));
    const ratio = relY / Math.max(1, renderedH);

    const scroller = this.view.scrollDOM;
    const targetTop =
      ratio * scroller.scrollHeight - scroller.clientHeight * 0.5;
    scroller.scrollTop = Math.max(
      0,
      Math.min(scroller.scrollHeight - scroller.clientHeight, targetTop),
    );
  }

  private onMinimapPointerDown = (event: PointerEvent): void => {
    if (event.button !== 0) return;
    event.preventDefault();
    this.minimapDragging = true;
    this.minimapWrapEl?.classList.add("dragging");
    try {
      this.minimapWrapEl?.setPointerCapture(event.pointerId);
    } catch {
      // Ignore synthetic events.
    }
    this.scrollEditorToMinimapY(event.clientY);
  };

  private onMinimapPointerMove = (event: PointerEvent): void => {
    if (!this.minimapDragging) return;
    this.scrollEditorToMinimapY(event.clientY);
  };

  private onMinimapPointerUp = (event: PointerEvent): void => {
    if (!this.minimapDragging) return;
    this.minimapDragging = false;
    this.minimapWrapEl?.classList.remove("dragging");
    try {
      if (this.minimapWrapEl?.hasPointerCapture(event.pointerId)) {
        this.minimapWrapEl.releasePointerCapture(event.pointerId);
      }
    } catch {
      // Ignore synthetic events.
    }
  };
}

export function registerAtlasEditor(): void {
  if (!customElements.get("atlas-editor")) {
    customElements.define("atlas-editor", AtlasEditorElement);
  }
}
