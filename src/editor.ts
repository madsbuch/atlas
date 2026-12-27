// `<atlas-editor>` Custom Element wrapping CodeMirror 6 for Elm.
// Keeps document buffer, undo/redo stack, theme-synchronized syntax highlighting
// and Git gutter markers inside CodeMirror while Elm controls document identity and saves.
// Spec: FIL-4, FIL-6, FIL-7, GIT-7, DSN-1, ENG-1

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
import { highlightSelectionMatches, searchKeymap } from "@codemirror/search";
import { Compartment, EditorState, type Extension, RangeSetBuilder } from "@codemirror/state";
import {
  drawSelection,
  EditorView,
  gutter,
  GutterMarker,
  highlightActiveLine,
  highlightActiveLineGutter,
  keymap,
  lineNumbers,
} from "@codemirror/view";
import { tags } from "@lezer/highlight";

export interface GitGutterEntry {
  line: number;
  kind: "added" | "modified" | "deleted";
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

// Syntax highlighting backed directly by `.spec/design.json` CSS custom properties
// (`--syntax-*`) so both light and dark modes maintain high contrast.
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

export class AtlasEditorElement extends HTMLElement {
  private view: EditorView | null = null;
  private languageCompartment = new Compartment();
  private gutterCompartment = new Compartment();
  private readOnlyCompartment = new Compartment();
  private themeCompartment = new Compartment();
  private themeObserver: MutationObserver | null = null;

  private _docKey = "";
  private _appliedDocKey = "";
  private _resetScheduled = false;
  private _initialValue = "";
  private _language = "plain";
  private _gutterMarkers: GitGutterEntry[] = [];
  private _jumpToLine = 0;
  private _appliedJumpKey = "";
  private _readOnly = false;
  private _suppressChange = false;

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
    // Elm sets `docKey` before `initialValue` during the same VDOM patch; deferring
    // reset via microtask ensures `initialValue` is always up to date on file switch.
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
    if (this.view === null) {
      this._appliedDocKey = this._docKey;
      this.view = new EditorView({
        state: this.createEditorState(this._initialValue),
        parent: this,
      });
      this.applyJumpIfNeeded();
    }
    this.themeObserver = new MutationObserver(() => {
      if (this.view !== null) {
        this.view.dispatch({
          effects: this.themeCompartment.reconfigure(
            buildEditorChromeTheme(isDarkThemeActive()),
          ),
        });
      }
    });
    this.themeObserver.observe(document.documentElement, {
      attributes: true,
      attributeFilter: ["data-theme"],
    });
  }

  disconnectedCallback(): void {
    if (this.themeObserver !== null) {
      this.themeObserver.disconnect();
      this.themeObserver = null;
    }
    if (this.view !== null) {
      this.view.destroy();
      this.view = null;
    }
  }

  private scheduleReset(): void {
    if (this._resetScheduled || this.view === null) return;
    this._resetScheduled = true;
    queueMicrotask(() => {
      this._resetScheduled = false;
      this.resetDocument();
    });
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
        this.languageCompartment.of(languageExtension(this._language)),
        this.readOnlyCompartment.of(EditorState.readOnly.of(this._readOnly)),
        keymap.of([
          {
            key: "Mod-s",
            run: () => {
              this.dispatchEvent(new CustomEvent("editor-save", { bubbles: true }));
              return true;
            },
          },
          indentWithTab,
          ...defaultKeymap,
          ...historyKeymap,
          ...searchKeymap,
        ]),
        EditorView.updateListener.of((update) => {
          if (this._suppressChange) return;
          const pos = update.state.selection.main.head;
          const lineObj = update.state.doc.lineAt(pos);
          const line = lineObj.number;
          const col = pos - lineObj.from + 1;
          if (update.docChanged) {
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
      this._appliedJumpKey = "";
      this.applyJumpIfNeeded();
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
}

export function registerAtlasEditor(): void {
  if (!customElements.get("atlas-editor")) {
    customElements.define("atlas-editor", AtlasEditorElement);
  }
}
