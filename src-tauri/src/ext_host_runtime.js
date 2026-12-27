// Atlas VS Code Extension Host runtime (executed under Bun or Node).
// Speaks newline-delimited JSON-RPC over stdio with Atlas's Rust backend and
// provides the `vscode` API module (`Module._load` hook) so real `.vsix`
// extensions can activate and drive editor completions, diagnostics, hovers,
// definitions, document formatting, commands, status-bar items, output logs,
// terminals, and webviews.
// Spec: EXT-3, EXT-4, EXT-5

"use strict";

const fs = require("node:fs");
const path = require("node:path");
const Module = require("node:module");
const readline = require("node:readline");

function sendRpc(payload) {
  try {
    process.stdout.write(`${JSON.stringify(payload)}\n`);
  } catch {
    // Ignore serialization errors on closed pipe.
  }
}

function sendEvent(event, data) {
  sendRpc({ type: "event", event, data });
}

class Disposable {
  constructor(callOnDispose) {
    this._fn = typeof callOnDispose === "function" ? callOnDispose : () => {};
    this._disposed = false;
  }
  static from(...items) {
    return new Disposable(() => {
      for (const item of items) {
        if (item && typeof item.dispose === "function") item.dispose();
      }
    });
  }
  dispose() {
    if (!this._disposed) {
      this._disposed = true;
      try {
        this._fn();
      } catch {
        // Ignore disposal errors.
      }
    }
  }
}

class EventEmitter {
  constructor() {
    this._listeners = new Set();
    this.event = (listener, thisArgs, disposables) => {
      const bound = thisArgs ? listener.bind(thisArgs) : listener;
      this._listeners.add(bound);
      const disp = new Disposable(() => this._listeners.delete(bound));
      if (Array.isArray(disposables)) disposables.push(disp);
      return disp;
    };
  }
  fire(data) {
    for (const fn of [...this._listeners]) {
      try {
        fn(data);
      } catch (err) {
        sendEvent("output", {
          channel: "Extension Host",
          line: `[event error] ${err && err.stack ? err.stack : String(err)}`,
        });
      }
    }
  }
  dispose() {
    this._listeners.clear();
  }
}

class CancellationTokenSource {
  constructor() {
    this._emitter = new EventEmitter();
    this.token = {
      isCancellationRequested: false,
      onCancellationRequested: this._emitter.event,
    };
  }
  cancel() {
    if (!this.token.isCancellationRequested) {
      this.token.isCancellationRequested = true;
      this._emitter.fire();
    }
  }
  dispose() {
    this._emitter.dispose();
  }
}

class Uri {
  constructor(scheme, authority, fsPathVal, query, fragment) {
    this.scheme = scheme || "file";
    this.authority = authority || "";
    this.path = (fsPathVal || "").replace(/\\/g, "/");
    this.fsPath = fsPathVal || "";
    this.query = query || "";
    this.fragment = fragment || "";
  }
  static file(p) {
    const resolved = path.resolve(String(p || ""));
    return new Uri("file", "", resolved, "", "");
  }
  static parse(value) {
    const raw = String(value || "");
    if (raw.startsWith("file://")) {
      return Uri.file(decodeURIComponent(raw.slice("file://".length)));
    }
    const idx = raw.indexOf("://");
    if (idx > 0) {
      return new Uri(raw.slice(0, idx), "", raw.slice(idx + 3), "", "");
    }
    return Uri.file(raw);
  }
  static joinPath(base, ...segments) {
    return Uri.file(path.join(base.fsPath || base.path, ...segments));
  }
  static from(components) {
    return new Uri(
      components.scheme || "file",
      components.authority || "",
      components.path || "",
      components.query || "",
      components.fragment || "",
    );
  }
  with(change) {
    return new Uri(
      change.scheme !== undefined ? change.scheme : this.scheme,
      change.authority !== undefined ? change.authority : this.authority,
      change.path !== undefined ? change.path : this.fsPath,
      change.query !== undefined ? change.query : this.query,
      change.fragment !== undefined ? change.fragment : this.fragment,
    );
  }
  toString() {
    if (this.scheme === "file") {
      return `file://${this.path}`;
    }
    return `${this.scheme}://${this.authority}${this.path}`;
  }
  toJSON() {
    return {
      scheme: this.scheme,
      authority: this.authority,
      path: this.path,
      fsPath: this.fsPath,
      query: this.query,
      fragment: this.fragment,
    };
  }
}

class Position {
  constructor(line, character) {
    this.line = Math.max(0, Number(line) || 0);
    this.character = Math.max(0, Number(character) || 0);
  }
  compareTo(other) {
    if (this.line !== other.line) return this.line - other.line;
    return this.character - other.character;
  }
  isEqual(other) {
    return this.compareTo(other) === 0;
  }
  isBefore(other) {
    return this.compareTo(other) < 0;
  }
  isAfter(other) {
    return this.compareTo(other) > 0;
  }
  translate(lineDelta = 0, charDelta = 0) {
    const deltaObj =
      typeof lineDelta === "object" && lineDelta !== null
        ? lineDelta
        : { lineDelta, characterDelta: charDelta };
    return new Position(
      this.line + (deltaObj.lineDelta || 0),
      this.character + (deltaObj.characterDelta || 0),
    );
  }
  with(line, character) {
    const l = typeof line === "object" && line !== null ? line.line : line;
    const c = typeof line === "object" && line !== null ? line.character : character;
    return new Position(l !== undefined ? l : this.line, c !== undefined ? c : this.character);
  }
}

class Range {
  constructor(a, b, c, d) {
    if (a instanceof Position || (a && typeof a.line === "number")) {
      this.start = new Position(a.line, a.character);
      this.end = new Position(b.line, b.character);
    } else {
      this.start = new Position(a, b);
      this.end = new Position(c, d);
    }
  }
  get isEmpty() {
    return this.start.isEqual(this.end);
  }
  get isSingleLine() {
    return this.start.line === this.end.line;
  }
  contains(posOrRange) {
    if (posOrRange instanceof Range || (posOrRange && posOrRange.start)) {
      return this.contains(posOrRange.start) && this.contains(posOrRange.end);
    }
    return !posOrRange.isBefore(this.start) && !posOrRange.isAfter(this.end);
  }
}

class Selection extends Range {
  constructor(a, b, c, d) {
    super(a, b, c, d);
    this.anchor = this.start;
    this.active = this.end;
    this.isReversed = false;
  }
}

class Location {
  constructor(uri, rangeOrPos) {
    this.uri = uri instanceof Uri ? uri : Uri.parse(String(uri));
    this.range =
      rangeOrPos instanceof Range
        ? rangeOrPos
        : rangeOrPos && rangeOrPos.start
          ? new Range(rangeOrPos.start, rangeOrPos.end)
          : new Range(rangeOrPos || new Position(0, 0), rangeOrPos || new Position(0, 0));
  }
}

class TextEdit {
  constructor(range, newText) {
    this.range = range;
    this.newText = String(newText ?? "");
  }
  static replace(range, newText) {
    return new TextEdit(range, newText);
  }
  static insert(pos, newText) {
    return new TextEdit(new Range(pos, pos), newText);
  }
  static delete(range) {
    return new TextEdit(range, "");
  }
}

class WorkspaceEdit {
  constructor() {
    this._edits = new Map();
  }
  _list(uri) {
    const key = uri.fsPath || uri.path || String(uri);
    if (!this._edits.has(key)) this._edits.set(key, { uri, edits: [] });
    return this._edits.get(key).edits;
  }
  replace(uri, range, newText) {
    this._list(uri).push(TextEdit.replace(range, newText));
  }
  insert(uri, pos, newText) {
    this._list(uri).push(TextEdit.insert(pos, newText));
  }
  delete(uri, range) {
    this._list(uri).push(TextEdit.delete(range));
  }
  set(uri, edits) {
    const key = uri.fsPath || uri.path || String(uri);
    this._edits.set(key, { uri, edits: Array.isArray(edits) ? edits : [] });
  }
  entries() {
    return [...this._edits.values()].map((item) => [item.uri, item.edits]);
  }
}

class SnippetString {
  constructor(value = "") {
    this.value = String(value);
  }
  appendText(str) {
    this.value += String(str);
    return this;
  }
  appendTabstop(num = 0) {
    this.value += `$${num}`;
    return this;
  }
  appendPlaceholder(val, num = 1) {
    this.value += `\${${num}:${val}}`;
    return this;
  }
}

class MarkdownString {
  constructor(value = "", supportThemeIcons = false) {
    this.value = String(value);
    this.isTrusted = false;
    this.supportThemeIcons = supportThemeIcons;
  }
  appendText(value) {
    this.value += String(value);
    return this;
  }
  appendMarkdown(value) {
    this.value += String(value);
    return this;
  }
  appendCodeblock(value, language = "") {
    this.value += `\n\`\`\`${language}\n${value}\n\`\`\`\n`;
    return this;
  }
}

class Hover {
  constructor(contents, range) {
    this.contents = Array.isArray(contents) ? contents : [contents];
    this.range = range;
  }
}

class CompletionItem {
  constructor(label, kind) {
    this.label = typeof label === "object" && label !== null ? label.label : String(label);
    this.kind = kind ?? 0;
    this.detail = "";
    this.documentation = "";
    this.insertText = undefined;
    this.sortText = undefined;
    this.filterText = undefined;
  }
}

class CompletionList {
  constructor(items = [], isIncomplete = false) {
    this.items = items;
    this.isIncomplete = isIncomplete;
  }
}

const DiagnosticSeverity = { Error: 0, Warning: 1, Information: 2, Hint: 3 };
const CompletionItemKind = {
  Text: 0,
  Method: 1,
  Function: 2,
  Constructor: 3,
  Field: 4,
  Variable: 5,
  Class: 6,
  Interface: 7,
  Module: 8,
  Property: 9,
  Unit: 10,
  Value: 11,
  Enum: 12,
  Keyword: 13,
  Snippet: 14,
  Color: 15,
  File: 16,
  Reference: 17,
  Folder: 18,
  EnumMember: 19,
  Constant: 20,
  Struct: 21,
  Event: 22,
  Operator: 23,
  TypeParameter: 24,
};

class Diagnostic {
  constructor(range, message, severity = DiagnosticSeverity.Error) {
    this.range = range;
    this.message = String(message || "");
    this.severity = severity;
    this.source = "";
    this.code = undefined;
  }
}

class CodeAction {
  constructor(title, kind) {
    this.title = title;
    this.kind = kind;
    this.edit = undefined;
    this.command = undefined;
  }
}

const CodeActionKind = {
  Empty: "",
  QuickFix: "quickfix",
  Refactor: "refactor",
  Source: "source",
  SourceOrganizeImports: "source.organizeImports",
};

class ThemeColor {
  constructor(id) {
    this.id = id;
  }
}

class ThemeIcon {
  constructor(id, color) {
    this.id = id;
    this.color = color;
  }
}

class TreeItem {
  constructor(label, collapsibleState = 0) {
    this.label = label;
    this.collapsibleState = collapsibleState;
  }
}

// ----------------------------------------------------------------- Host State

let workspaceRoot = "";
let extensionSettings = {};
const documents = new Map(); // relPath -> TextDocument
let activeRelPath = null;

const registeredCommands = new Map();
const completionProviders = [];
const hoverProviders = [];
const definitionProviders = [];
const formattingProviders = [];
const codeActionProviders = [];
const diagnosticCollections = new Map();
const statusBarItems = new Map();
let statusBarSeq = 0;
let webviewSeq = 0;
const loadedExtensions = new Map();

const didOpenDocEmitter = new EventEmitter();
const didChangeDocEmitter = new EventEmitter();
const didSaveDocEmitter = new EventEmitter();
const didCloseDocEmitter = new EventEmitter();
const didChangeConfigEmitter = new EventEmitter();
const didChangeActiveEditorEmitter = new EventEmitter();
const didChangeSelectionEmitter = new EventEmitter();
const didChangeWorkspaceFoldersEmitter = new EventEmitter();

function toAbsPath(relOrAbs) {
  if (!relOrAbs) return workspaceRoot;
  if (path.isAbsolute(relOrAbs)) return relOrAbs;
  return workspaceRoot ? path.join(workspaceRoot, relOrAbs) : path.resolve(relOrAbs);
}

function toRelPath(absOrRel) {
  if (!workspaceRoot) return absOrRel;
  const rel = path.relative(workspaceRoot, absOrRel).replace(/\\/g, "/");
  return rel.startsWith("..") ? absOrRel : rel;
}

function buildTextDocument(relPath, languageId, content, version = 1) {
  const abs = toAbsPath(relPath);
  const uri = Uri.file(abs);
  const lines = String(content ?? "").split("\n");

  function offsetAt(pos) {
    const l = Math.max(0, Math.min(pos.line, lines.length - 1));
    let off = 0;
    for (let i = 0; i < l; i++) off += lines[i].length + 1;
    return off + Math.max(0, Math.min(pos.character, lines[l].length));
  }

  function positionAt(offset) {
    const clamped = Math.max(0, Math.min(Number(offset) || 0, content.length));
    let rem = clamped;
    for (let i = 0; i < lines.length; i++) {
      if (rem <= lines[i].length || i === lines.length - 1) {
        return new Position(i, Math.min(rem, lines[i].length));
      }
      rem -= lines[i].length + 1;
    }
    return new Position(0, 0);
  }

  function lineAt(lineOrPos) {
    const idx =
      typeof lineOrPos === "number"
        ? lineOrPos
        : lineOrPos && typeof lineOrPos.line === "number"
          ? lineOrPos.line
          : 0;
    const clamped = Math.max(0, Math.min(idx, lines.length - 1));
    const text = lines[clamped] ?? "";
    const firstNonWs = text.search(/\S/);
    return {
      lineNumber: clamped,
      text,
      range: new Range(clamped, 0, clamped, text.length),
      rangeIncludingLineBreak: new Range(clamped, 0, clamped + 1, 0),
      firstNonWhitespaceCharacterIndex: firstNonWs === -1 ? text.length : firstNonWs,
      isEmptyOrWhitespace: firstNonWs === -1,
    };
  }

  function getText(range) {
    if (!range) return content;
    const start = offsetAt(range.start);
    const end = offsetAt(range.end);
    return content.slice(start, end);
  }

  function getWordRangeAtPosition(pos, regex = /[A-Za-z0-9_.$#-]+/) {
    const lineText = lineAt(pos).text;
    const flags = regex.flags.includes("g") ? regex.flags : `${regex.flags}g`;
    const re = new RegExp(regex.source, flags);
    let m;
    while ((m = re.exec(lineText)) !== null) {
      const start = m.index;
      const end = start + m[0].length;
      if (pos.character >= start && pos.character <= end) {
        return new Range(pos.line, start, pos.line, end);
      }
    }
    return undefined;
  }

  return {
    uri,
    fileName: abs,
    relPath,
    isUntitled: false,
    languageId: languageId || "plaintext",
    version,
    isDirty: false,
    isClosed: false,
    eol: 1,
    lineCount: lines.length,
    lineAt,
    offsetAt,
    positionAt,
    getText,
    getWordRangeAtPosition,
    validateRange: (r) => r,
    validatePosition: (p) => p,
    save: async () => true,
  };
}

function makeTextEditor(doc) {
  if (!doc) return undefined;
  const sel = new Selection(0, 0, 0, 0);
  return {
    document: doc,
    selection: sel,
    selections: [sel],
    visibleRanges: [new Range(0, 0, Math.max(0, doc.lineCount - 1), 0)],
    options: { tabSize: 2, insertSpaces: true },
    viewColumn: 1,
    edit: async (callback) => {
      const wsEdit = new WorkspaceEdit();
      callback({
        replace: (loc, val) => {
          const range = loc instanceof Position ? new Range(loc, loc) : loc;
          wsEdit.replace(doc.uri, range, val);
        },
        insert: (pos, val) => wsEdit.insert(doc.uri, pos, val),
        delete: (range) => wsEdit.delete(doc.uri, range),
      });
      await vscodeApi.workspace.applyEdit(wsEdit);
      return true;
    },
    setDecorations: () => {},
    revealRange: () => {},
  };
}

function matchesSelector(selector, doc) {
  if (!selector || !doc) return false;
  if (typeof selector === "string") {
    return selector === "*" || selector === doc.languageId;
  }
  if (Array.isArray(selector)) {
    return selector.some((s) => matchesSelector(s, doc));
  }
  if (typeof selector === "object") {
    if (selector.language && selector.language !== "*" && selector.language !== doc.languageId) {
      return false;
    }
    if (selector.scheme && selector.scheme !== "*" && selector.scheme !== doc.uri.scheme) {
      return false;
    }
    return true;
  }
  return true;
}

function publishMergedDiagnostics(relPath) {
  const merged = [];
  for (const [colName, byPath] of diagnosticCollections.entries()) {
    const list = byPath.get(relPath);
    if (Array.isArray(list)) {
      for (const d of list) {
        merged.push({
          line: (d.range?.start?.line ?? 0) + 1,
          col: (d.range?.start?.character ?? 0) + 1,
          endLine: (d.range?.end?.line ?? 0) + 1,
          endCol: (d.range?.end?.character ?? 0) + 1,
          message: d.message || "",
          severity:
            d.severity === 0
              ? "error"
              : d.severity === 1
                ? "warning"
                : "info",
          source: d.source || colName,
        });
      }
    }
  }
  sendEvent("diagnostics", { path: relPath, diagnostics: merged });
}

function broadcastStatusBar() {
  const items = [...statusBarItems.values()]
    .filter((i) => i._visible && i.text)
    .sort((a, b) => (b.priority || 0) - (a.priority || 0))
    .map((i) => ({
      id: i._id,
      text: String(i.text || ""),
      tooltip: typeof i.tooltip === "string" ? i.tooltip : i.tooltip?.value || "",
      command: typeof i.command === "string" ? i.command : i.command?.command || null,
    }));
  sendEvent("statusBar", { items });
}

// ----------------------------------------------------------------- vscode API

const vscodeApi = {
  version: "1.96.0",
  Disposable,
  EventEmitter,
  CancellationTokenSource,
  Uri,
  Position,
  Range,
  Selection,
  Location,
  TextEdit,
  WorkspaceEdit,
  SnippetString,
  MarkdownString,
  Hover,
  CompletionItem,
  CompletionList,
  CompletionItemKind,
  Diagnostic,
  DiagnosticSeverity,
  CodeAction,
  CodeActionKind,
  ThemeColor,
  ThemeIcon,
  TreeItem,
  TreeItemCollapsibleState: { None: 0, Collapsed: 1, Expanded: 2 },
  StatusBarAlignment: { Left: 1, Right: 2 },
  ViewColumn: { Active: -1, Beside: -2, One: 1, Two: 2, Three: 3 },
  ConfigurationTarget: { Global: 1, Workspace: 2, WorkspaceFolder: 3 },
  ProgressLocation: { SourceControl: 1, Window: 10, Notification: 15 },
  EndOfLine: { LF: 1, CRLF: 2 },
  FileType: { Unknown: 0, File: 1, Directory: 2, SymbolicLink: 64 },

  env: {
    appName: "Atlas",
    appRoot: process.cwd(),
    language: "en",
    uriScheme: "atlas",
    machineId: "atlas-local",
    sessionId: `atlas-${process.pid}`,
    clipboard: {
      readText: async () => "",
      writeText: async (text) => {
        sendEvent("message", { level: "info", message: `Clipboard: ${String(text).slice(0, 80)}` });
      },
    },
    openExternal: async () => true,
  },

  commands: {
    registerCommand(command, callback, thisArg) {
      const fn = thisArg ? callback.bind(thisArg) : callback;
      registeredCommands.set(command, fn);
      sendEvent("commands", { commands: [...registeredCommands.keys()] });
      return new Disposable(() => {
        registeredCommands.delete(command);
        sendEvent("commands", { commands: [...registeredCommands.keys()] });
      });
    },
    registerTextEditorCommand(command, callback, thisArg) {
      return vscodeApi.commands.registerCommand(command, (...args) => {
        const editor = makeTextEditor(activeRelPath ? documents.get(activeRelPath) : undefined);
        if (!editor) return undefined;
        const fn = thisArg ? callback.bind(thisArg) : callback;
        return fn(editor, {}, ...args);
      });
    },
    async executeCommand(command, ...args) {
      const handler = registeredCommands.get(command);
      if (!handler) {
        throw new Error(`Command "${command}" is not registered in the Extension Host.`);
      }
      return await handler(...args);
    },
    async getCommands() {
      return [...registeredCommands.keys()];
    },
  },

  workspace: {
    get rootPath() {
      return workspaceRoot || undefined;
    },
    get name() {
      return workspaceRoot ? path.basename(workspaceRoot) : undefined;
    },
    get workspaceFolders() {
      if (!workspaceRoot) return undefined;
      return [{ uri: Uri.file(workspaceRoot), name: path.basename(workspaceRoot), index: 0 }];
    },
    get textDocuments() {
      return [...documents.values()];
    },
    onDidOpenTextDocument: didOpenDocEmitter.event,
    onDidChangeTextDocument: didChangeDocEmitter.event,
    onDidSaveTextDocument: didSaveDocEmitter.event,
    onDidCloseTextDocument: didCloseDocEmitter.event,
    onDidChangeConfiguration: didChangeConfigEmitter.event,
    onDidChangeWorkspaceFolders: didChangeWorkspaceFoldersEmitter.event,
    asRelativePath(pathOrUri) {
      const p = pathOrUri instanceof Uri ? pathOrUri.fsPath : String(pathOrUri);
      return toRelPath(p);
    },
    getConfiguration(section) {
      const prefix = section ? `${section}.` : "";
      return {
        get(key, defaultValue) {
          const fullKey = `${prefix}${key}`;
          if (Object.prototype.hasOwnProperty.call(extensionSettings, fullKey)) {
            return extensionSettings[fullKey];
          }
          return defaultValue;
        },
        has(key) {
          return Object.prototype.hasOwnProperty.call(extensionSettings, `${prefix}${key}`);
        },
        inspect(key) {
          const val = extensionSettings[`${prefix}${key}`];
          return { key: `${prefix}${key}`, globalValue: val, workspaceValue: val };
        },
        async update(key, value) {
          const fullKey = `${prefix}${key}`;
          extensionSettings[fullKey] = value;
          sendEvent("settingUpdated", { key: fullKey, value });
        },
      };
    },
    async openTextDocument(uriOrPath) {
      const uri =
        typeof uriOrPath === "string"
          ? Uri.file(toAbsPath(uriOrPath))
          : uriOrPath instanceof Uri
            ? uriOrPath
            : Uri.file(toAbsPath("untitled"));
      const rel = toRelPath(uri.fsPath);
      if (documents.has(rel)) return documents.get(rel);
      const content = fs.existsSync(uri.fsPath) ? fs.readFileSync(uri.fsPath, "utf8") : "";
      const doc = buildTextDocument(rel, "plaintext", content, 1);
      documents.set(rel, doc);
      return doc;
    },
    async applyEdit(wsEdit) {
      if (!wsEdit || typeof wsEdit.entries !== "function") return false;
      for (const [uri, edits] of wsEdit.entries()) {
        const rel = toRelPath(uri.fsPath || uri.path);
        sendEvent("applyEdit", {
          path: rel,
          edits: edits.map((e) => ({
            startLine: e.range.start.line + 1,
            startCol: e.range.start.character + 1,
            endLine: e.range.end.line + 1,
            endCol: e.range.end.character + 1,
            newText: e.newText,
          })),
        });
      }
      return true;
    },
    createFileSystemWatcher() {
      const em = new EventEmitter();
      return {
        onDidCreate: em.event,
        onDidChange: em.event,
        onDidDelete: em.event,
        dispose: () => em.dispose(),
      };
    },
    async findFiles() {
      return [...documents.values()].map((d) => d.uri);
    },
    fs: {
      async readFile(uri) {
        return new Uint8Array(await fs.promises.readFile(uri.fsPath));
      },
      async writeFile(uri, bytes) {
        await fs.promises.mkdir(path.dirname(uri.fsPath), { recursive: true });
        await fs.promises.writeFile(uri.fsPath, Buffer.from(bytes));
      },
      async stat(uri) {
        const s = await fs.promises.stat(uri.fsPath);
        return {
          type: s.isDirectory() ? 2 : 1,
          ctime: s.ctimeMs,
          mtime: s.mtimeMs,
          size: s.size,
        };
      },
      async readDirectory(uri) {
        const entries = await fs.promises.readdir(uri.fsPath, { withFileTypes: true });
        return entries.map((e) => [e.name, e.isDirectory() ? 2 : 1]);
      },
      async createDirectory(uri) {
        await fs.promises.mkdir(uri.fsPath, { recursive: true });
      },
      async delete(uri) {
        await fs.promises.rm(uri.fsPath, { recursive: true, force: true });
      },
    },
  },

  languages: {
    match(selector, doc) {
      return matchesSelector(selector, doc) ? 10 : 0;
    },
    async getLanguages() {
      return ["rust", "elm", "typescript", "javascript", "json", "markdown", "css", "html", "python", "toml"];
    },
    setLanguageConfiguration() {
      return new Disposable();
    },
    createDiagnosticCollection(name = "extension") {
      const byPath = new Map();
      diagnosticCollections.set(name, byPath);
      return {
        name,
        set(uri, diagnostics) {
          if (Array.isArray(uri)) {
            for (const [u, diags] of uri) {
              const rel = toRelPath(u.fsPath || u.path);
              byPath.set(rel, Array.isArray(diags) ? diags : []);
              publishMergedDiagnostics(rel);
            }
            return;
          }
          const rel = toRelPath(uri.fsPath || uri.path);
          byPath.set(rel, Array.isArray(diagnostics) ? diagnostics : []);
          publishMergedDiagnostics(rel);
        },
        delete(uri) {
          const rel = toRelPath(uri.fsPath || uri.path);
          byPath.delete(rel);
          publishMergedDiagnostics(rel);
        },
        clear() {
          const keys = [...byPath.keys()];
          byPath.clear();
          for (const rel of keys) publishMergedDiagnostics(rel);
        },
        forEach(cb) {
          for (const [rel, diags] of byPath.entries()) {
            cb(Uri.file(toAbsPath(rel)), diags, this);
          }
        },
        get(uri) {
          return byPath.get(toRelPath(uri.fsPath || uri.path)) || [];
        },
        has(uri) {
          return byPath.has(toRelPath(uri.fsPath || uri.path));
        },
        dispose() {
          const keys = [...byPath.keys()];
          diagnosticCollections.delete(name);
          for (const rel of keys) publishMergedDiagnostics(rel);
        },
      };
    },
    registerCompletionItemProvider(selector, provider, ...triggerCharacters) {
      const entry = { selector, provider, triggerCharacters };
      completionProviders.push(entry);
      return new Disposable(() => {
        const idx = completionProviders.indexOf(entry);
        if (idx >= 0) completionProviders.splice(idx, 1);
      });
    },
    registerHoverProvider(selector, provider) {
      const entry = { selector, provider };
      hoverProviders.push(entry);
      return new Disposable(() => {
        const idx = hoverProviders.indexOf(entry);
        if (idx >= 0) hoverProviders.splice(idx, 1);
      });
    },
    registerDefinitionProvider(selector, provider) {
      const entry = { selector, provider };
      definitionProviders.push(entry);
      return new Disposable(() => {
        const idx = definitionProviders.indexOf(entry);
        if (idx >= 0) definitionProviders.splice(idx, 1);
      });
    },
    registerDocumentFormattingEditProvider(selector, provider) {
      const entry = { selector, provider };
      formattingProviders.push(entry);
      return new Disposable(() => {
        const idx = formattingProviders.indexOf(entry);
        if (idx >= 0) formattingProviders.splice(idx, 1);
      });
    },
    registerDocumentRangeFormattingEditProvider(selector, provider) {
      const entry = {
        selector,
        provider: {
          provideDocumentFormattingEdits(doc, options, token) {
            const fullRange = new Range(0, 0, Math.max(0, doc.lineCount - 1), doc.lineAt(Math.max(0, doc.lineCount - 1)).text.length);
            return provider.provideDocumentRangeFormattingEdits(doc, fullRange, options, token);
          },
        },
      };
      formattingProviders.push(entry);
      return new Disposable(() => {
        const idx = formattingProviders.indexOf(entry);
        if (idx >= 0) formattingProviders.splice(idx, 1);
      });
    },
    registerCodeActionsProvider(selector, provider) {
      const entry = { selector, provider };
      codeActionProviders.push(entry);
      return new Disposable(() => {
        const idx = codeActionProviders.indexOf(entry);
        if (idx >= 0) codeActionProviders.splice(idx, 1);
      });
    },
  },

  window: {
    get activeTextEditor() {
      return activeRelPath ? makeTextEditor(documents.get(activeRelPath)) : undefined;
    },
    get visibleTextEditors() {
      const ed = vscodeApi.window.activeTextEditor;
      return ed ? [ed] : [];
    },
    onDidChangeActiveTextEditor: didChangeActiveEditorEmitter.event,
    onDidChangeTextEditorSelection: didChangeSelectionEmitter.event,
    async showInformationMessage(message, ...items) {
      sendEvent("message", { level: "info", message: String(message) });
      const first = items.find((i) => typeof i === "string" || (i && i.title));
      return first;
    },
    async showWarningMessage(message, ...items) {
      sendEvent("message", { level: "warning", message: String(message) });
      return items[0];
    },
    async showErrorMessage(message, ...items) {
      sendEvent("message", { level: "error", message: String(message) });
      return items[0];
    },
    async showQuickPick(items) {
      const resolved = await Promise.resolve(items);
      return Array.isArray(resolved) ? resolved[0] : undefined;
    },
    async showInputBox(options) {
      return options?.value || "";
    },
    setStatusBarMessage(text) {
      sendEvent("message", { level: "info", message: String(text) });
      return new Disposable();
    },
    async withProgress(_options, task) {
      return await task({ report: () => {} }, new CancellationTokenSource().token);
    },
    createOutputChannel(name) {
      return {
        name,
        append(val) {
          sendEvent("output", { channel: name, line: String(val) });
        },
        appendLine(val) {
          sendEvent("output", { channel: name, line: String(val) });
        },
        info(val) {
          sendEvent("output", { channel: name, line: `[info] ${val}` });
        },
        warn(val) {
          sendEvent("output", { channel: name, line: `[warn] ${val}` });
        },
        error(val) {
          sendEvent("output", { channel: name, line: `[error] ${val}` });
        },
        clear() {},
        show() {},
        hide() {},
        dispose() {},
      };
    },
    createStatusBarItem(alignment = 1, priority = 0) {
      statusBarSeq += 1;
      const id = `sb-${statusBarSeq}`;
      const item = {
        _id: id,
        _visible: false,
        alignment,
        priority,
        text: "",
        tooltip: "",
        command: undefined,
        show() {
          this._visible = true;
          broadcastStatusBar();
        },
        hide() {
          this._visible = false;
          broadcastStatusBar();
        },
        dispose() {
          statusBarItems.delete(id);
          broadcastStatusBar();
        },
      };
      statusBarItems.set(id, item);
      return item;
    },
    createWebviewPanel(viewType, title) {
      webviewSeq += 1;
      const panelId = `wv-${webviewSeq}`;
      let htmlVal = "";
      const msgEmitter = new EventEmitter();
      const disposeEmitter = new EventEmitter();
      const webview = {
        get html() {
          return htmlVal;
        },
        set html(next) {
          htmlVal = String(next || "");
          sendEvent("webview", { id: panelId, viewType, title, html: htmlVal });
        },
        onDidReceiveMessage: msgEmitter.event,
        postMessage: async () => true,
        asWebviewUri: (u) => u,
        cspSource: "'self'",
      };
      return {
        viewType,
        title,
        webview,
        visible: true,
        active: true,
        onDidDispose: disposeEmitter.event,
        reveal() {
          sendEvent("webview", { id: panelId, viewType, title, html: htmlVal });
        },
        dispose() {
          disposeEmitter.fire();
        },
      };
    },
    registerWebviewViewProvider() {
      return new Disposable();
    },
    registerTreeDataProvider() {
      return new Disposable();
    },
    createTerminal(options) {
      const name = typeof options === "string" ? options : options?.name || "Extension Terminal";
      sendEvent("createTerminal", { title: name });
      return {
        name,
        show() {},
        sendText(text) {
          sendEvent("output", { channel: name, line: `$ ${text}` });
        },
        dispose() {},
      };
    },
  },

  extensions: {
    get all() {
      return [...loadedExtensions.values()];
    },
    getExtension(id) {
      const lower = String(id || "").toLowerCase();
      for (const [k, ext] of loadedExtensions.entries()) {
        if (k.toLowerCase() === lower) return ext;
      }
      return undefined;
    },
  },
};

// Expose `vscode` API for both Node's `Module._load` hook and Bun's `NODE_PATH` shim.
globalThis.__ATLAS_VSCODE_API__ = vscodeApi;

const origLoad = Module._load;
Module._load = function patchedLoad(request, parent, isMain) {
  if (request === "vscode") {
    return vscodeApi;
  }
  return origLoad.call(this, request, parent, isMain);
};

// ------------------------------------------------------------ Extension Loader

function createMemento() {
  const map = new Map();
  return {
    keys: () => [...map.keys()],
    get: (k, def) => (map.has(k) ? map.get(k) : def),
    update: async (k, v) => {
      map.set(k, v);
    },
    setKeysForSync: () => {},
  };
}

async function activateExtensions(extDescriptors, storageRoot) {
  const activated = [];
  const errors = {};
  for (const desc of extDescriptors) {
    if (!desc.enabled || !desc.entrypoint) continue;
    if (loadedExtensions.has(desc.id) && loadedExtensions.get(desc.id).isActive) {
      activated.push(desc.id);
      continue;
    }
    const entryFull = path.resolve(desc.installPath, desc.entrypoint);
    if (!fs.existsSync(entryFull)) {
      errors[desc.id] = `Entrypoint not found: ${desc.entrypoint}`;
      continue;
    }
    try {
      const extStorage = path.join(storageRoot, desc.id.replace(/[^a-zA-Z0-9._-]/g, "_"));
      fs.mkdirSync(extStorage, { recursive: true });
      const subscriptions = [];
      const context = {
        subscriptions,
        extensionPath: desc.installPath,
        extensionUri: Uri.file(desc.installPath),
        storagePath: extStorage,
        globalStoragePath: extStorage,
        storageUri: Uri.file(extStorage),
        globalStorageUri: Uri.file(extStorage),
        logPath: extStorage,
        logUri: Uri.file(extStorage),
        extensionMode: 1,
        globalState: createMemento(),
        workspaceState: createMemento(),
        secrets: {
          get: async () => undefined,
          store: async () => {},
          delete: async () => {},
          onDidChange: new EventEmitter().event,
        },
        asAbsolutePath: (rel) => path.join(desc.installPath, rel),
      };
      const mod = require(entryFull);
      let exportsVal = {};
      if (mod && typeof mod.activate === "function") {
        exportsVal = (await mod.activate(context)) || {};
      } else if (mod && mod.default && typeof mod.default.activate === "function") {
        exportsVal = (await mod.default.activate(context)) || {};
      }
      loadedExtensions.set(desc.id, {
        id: desc.id,
        extensionUri: Uri.file(desc.installPath),
        extensionPath: desc.installPath,
        isActive: true,
        packageJSON: desc.packageJson || {},
        exports: exportsVal,
        activate: async () => exportsVal,
      });
      activated.push(desc.id);
      sendEvent("output", {
        channel: "Extension Host",
        line: `Activated ${desc.id}@${desc.version}`,
      });
    } catch (err) {
      const msg = err && err.stack ? err.stack : String(err);
      errors[desc.id] = String(err && err.message ? err.message : err);
      sendEvent("output", {
        channel: "Extension Host",
        line: `Failed to activate ${desc.id}: ${msg}`,
      });
    }
  }
  return { activated, errors, commands: [...registeredCommands.keys()] };
}

// ------------------------------------------------------------ RPC Dispatcher

async function handleRequest(method, params) {
  switch (method) {
    case "host/sync": {
      workspaceRoot = params.workspace || workspaceRoot;
      extensionSettings = params.settings || extensionSettings;
      didChangeConfigEmitter.fire({
        affectsConfiguration: () => true,
      });
      return await activateExtensions(params.extensions || [], params.storageDir || process.cwd());
    }

    case "doc/sync": {
      const rel = params.path;
      const lang = params.language || "plaintext";
      const content = String(params.content ?? "");
      const prev = documents.get(rel);
      const nextVersion = prev ? prev.version + 1 : 1;
      const doc = buildTextDocument(rel, lang, content, nextVersion);
      documents.set(rel, doc);
      activeRelPath = rel;
      if (!prev) {
        didOpenDocEmitter.fire(doc);
      } else {
        didChangeDocEmitter.fire({ document: doc, contentChanges: [] });
      }
      if (params.saved) {
        didSaveDocEmitter.fire(doc);
      }
      didChangeActiveEditorEmitter.fire(makeTextEditor(doc));
      return { ok: true };
    }

    case "commands/execute": {
      const cmd = params.command;
      const args = Array.isArray(params.args) ? params.args : [];
      const res = await vscodeApi.commands.executeCommand(cmd, ...args);
      return { result: res ?? null };
    }

    case "languages/complete": {
      const doc = documents.get(params.path);
      if (!doc) return { items: [] };
      const pos = new Position(Math.max(0, (params.line || 1) - 1), Math.max(0, (params.col || 1) - 1));
      const token = new CancellationTokenSource().token;
      const out = [];
      for (const entry of completionProviders) {
        if (!matchesSelector(entry.selector, doc)) continue;
        try {
          const res = await entry.provider.provideCompletionItems(
            doc,
            pos,
            token,
            { triggerKind: 0, triggerCharacter: undefined },
          );
          const list = Array.isArray(res) ? res : res && Array.isArray(res.items) ? res.items : [];
          for (const item of list) {
            const label =
              typeof item.label === "object" && item.label !== null
                ? item.label.label
                : String(item.label || "");
            if (!label) continue;
            const insertRaw = item.insertText;
            const isSnippet = insertRaw instanceof SnippetString;
            const insertText = isSnippet
              ? insertRaw.value
              : typeof insertRaw === "string"
                ? insertRaw
                : label;
            const docText =
              typeof item.documentation === "string"
                ? item.documentation
                : item.documentation?.value || "";
            out.push({
              label,
              detail: String(item.detail || ""),
              documentation: docText,
              insertText,
              isSnippet,
            });
          }
        } catch {
          // Ignore individual provider failure.
        }
      }
      return { items: out.slice(0, 120) };
    }

    case "languages/hover": {
      const doc = documents.get(params.path);
      if (!doc) return { contents: [] };
      const pos = new Position(Math.max(0, (params.line || 1) - 1), Math.max(0, (params.col || 1) - 1));
      const token = new CancellationTokenSource().token;
      const parts = [];
      for (const entry of hoverProviders) {
        if (!matchesSelector(entry.selector, doc)) continue;
        try {
          const res = await entry.provider.provideHover(doc, pos, token);
          if (!res) continue;
          const items = Array.isArray(res.contents) ? res.contents : [res.contents];
          for (const c of items) {
            if (typeof c === "string") parts.push(c);
            else if (c && typeof c.value === "string") parts.push(c.value);
          }
        } catch {
          // Ignore individual provider failure.
        }
      }
      return { contents: parts.filter(Boolean) };
    }

    case "languages/definition": {
      const doc = documents.get(params.path);
      if (!doc) return { location: null };
      const pos = new Position(Math.max(0, (params.line || 1) - 1), Math.max(0, (params.col || 1) - 1));
      const token = new CancellationTokenSource().token;
      for (const entry of definitionProviders) {
        if (!matchesSelector(entry.selector, doc)) continue;
        try {
          const res = await entry.provider.provideDefinition(doc, pos, token);
          const first = Array.isArray(res) ? res[0] : res;
          if (!first) continue;
          const targetUri = first.targetUri || first.uri;
          const targetRange = first.targetSelectionRange || first.targetRange || first.range;
          if (targetUri) {
            return {
              location: {
                path: toRelPath(targetUri.fsPath || targetUri.path),
                line: (targetRange?.start?.line ?? 0) + 1,
                col: (targetRange?.start?.character ?? 0) + 1,
              },
            };
          }
        } catch {
          // Ignore individual provider failure.
        }
      }
      return { location: null };
    }

    case "languages/format": {
      const doc = documents.get(params.path);
      if (!doc) return { edits: [] };
      const token = new CancellationTokenSource().token;
      for (const entry of formattingProviders) {
        if (!matchesSelector(entry.selector, doc)) continue;
        try {
          const edits = await entry.provider.provideDocumentFormattingEdits(
            doc,
            { tabSize: 2, insertSpaces: true },
            token,
          );
          if (Array.isArray(edits) && edits.length > 0) {
            return {
              edits: edits.map((e) => ({
                startLine: e.range.start.line + 1,
                startCol: e.range.start.character + 1,
                endLine: e.range.end.line + 1,
                endCol: e.range.end.character + 1,
                newText: e.newText,
              })),
            };
          }
        } catch {
          // Ignore individual provider failure.
        }
      }
      return { edits: [] };
    }

    default:
      return null;
  }
}

const rl = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });
rl.on("line", async (line) => {
  const trimmed = line.trim();
  if (!trimmed) return;
  let msg;
  try {
    msg = JSON.parse(trimmed);
  } catch {
    return;
  }
  const { id, method, params } = msg;
  try {
    const result = await handleRequest(method, params || {});
    if (id !== undefined) {
      sendRpc({ type: "response", id, ok: true, result });
    }
  } catch (err) {
    if (id !== undefined) {
      sendRpc({
        type: "response",
        id,
        ok: false,
        error: err && err.message ? err.message : String(err),
      });
    }
  }
});
