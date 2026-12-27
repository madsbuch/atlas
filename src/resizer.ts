// `<atlas-pane-resizer>` Custom Element providing smooth pointer-captured drag
// resizing for all left sidebars (`axis="x"`, CSS `--sidebar-w`) and the bottom
// terminal dock (`axis="y"`, CSS `--terminal-h`), with double-click reset and
// localStorage persistence across restarts.
// Spec: APP-5, TRM-1, DSN-2

const SIDEBAR_STORAGE_KEY = "atlas.layout.sidebarWidth";
const TERMINAL_STORAGE_KEY = "atlas.layout.terminalHeight";

const DEFAULT_SIDEBAR_W = 310;
const MIN_SIDEBAR_W = 190;
const MAX_SIDEBAR_W = 720;

const DEFAULT_TERMINAL_H = 260;
const MIN_TERMINAL_H = 130;

function clamp(val: number, min: number, max: number): number {
  return Math.max(min, Math.min(max, val));
}

function restorePersistedSizes(): void {
  try {
    const savedW = Number(localStorage.getItem(SIDEBAR_STORAGE_KEY));
    if (Number.isFinite(savedW) && savedW >= MIN_SIDEBAR_W && savedW <= MAX_SIDEBAR_W) {
      document.documentElement.style.setProperty("--sidebar-w", `${Math.round(savedW)}px`);
    }
    const savedH = Number(localStorage.getItem(TERMINAL_STORAGE_KEY));
    if (Number.isFinite(savedH) && savedH >= MIN_TERMINAL_H && savedH <= 900) {
      document.documentElement.style.setProperty("--terminal-h", `${Math.round(savedH)}px`);
    }
  } catch {
    // Ignore storage errors in restricted contexts.
  }
}

export class AtlasPaneResizerElement extends HTMLElement {
  private dragging = false;

  connectedCallback(): void {
    this.setAttribute("role", "separator");
    this.tabIndex = 0;
    this.syncAria();

    this.addEventListener("pointerdown", this.onPointerDown);
    this.addEventListener("pointermove", this.onPointerMove);
    this.addEventListener("pointerup", this.onPointerUp);
    this.addEventListener("pointercancel", this.onPointerUp);
    this.addEventListener("dblclick", this.onDoubleClick);
  }

  disconnectedCallback(): void {
    this.removeEventListener("pointerdown", this.onPointerDown);
    this.removeEventListener("pointermove", this.onPointerMove);
    this.removeEventListener("pointerup", this.onPointerUp);
    this.removeEventListener("pointercancel", this.onPointerUp);
    this.removeEventListener("dblclick", this.onDoubleClick);
  }

  static get observedAttributes(): string[] {
    return ["axis"];
  }

  attributeChangedCallback(): void {
    this.syncAria();
  }

  private get axis(): "x" | "y" {
    return this.getAttribute("axis") === "y" ? "y" : "x";
  }

  private syncAria(): void {
    this.setAttribute("aria-orientation", this.axis === "y" ? "horizontal" : "vertical");
    this.title =
      this.axis === "y"
        ? "Drag to resize terminal height (double-click to reset)"
        : "Drag to resize sidebar width (double-click to reset)";
  }

  private onPointerDown = (event: PointerEvent): void => {
    if (event.button !== 0) return;
    event.preventDefault();
    this.dragging = true;
    this.classList.add("dragging");
    document.body.classList.add(this.axis === "y" ? "atlas-resizing-y" : "atlas-resizing-x");
    try {
      this.setPointerCapture(event.pointerId);
    } catch {
      // Ignore synthetic pointer events without active pointerId.
    }
  };

  private onPointerMove = (event: PointerEvent): void => {
    if (!this.dragging) return;
    if (this.axis === "x") {
      const prev = this.previousElementSibling as HTMLElement | null;
      const leftEdge = prev ? prev.getBoundingClientRect().left : 60;
      const maxAllowed = Math.max(MIN_SIDEBAR_W, Math.min(MAX_SIDEBAR_W, window.innerWidth - 260));
      const nextW = Math.round(clamp(event.clientX - leftEdge, MIN_SIDEBAR_W, maxAllowed));
      document.documentElement.style.setProperty("--sidebar-w", `${nextW}px`);
      try {
        localStorage.setItem(SIDEBAR_STORAGE_KEY, String(nextW));
      } catch {
        // Ignore storage write error.
      }
    } else {
      const dock = this.closest(".terminal-dock") as HTMLElement | null;
      const bottomEdge = dock ? dock.getBoundingClientRect().bottom : window.innerHeight;
      const maxAllowed = Math.max(MIN_TERMINAL_H, Math.round(window.innerHeight * 0.78));
      const nextH = Math.round(clamp(bottomEdge - event.clientY, MIN_TERMINAL_H, maxAllowed));
      document.documentElement.style.setProperty("--terminal-h", `${nextH}px`);
      try {
        localStorage.setItem(TERMINAL_STORAGE_KEY, String(nextH));
      } catch {
        // Ignore storage write error.
      }
    }
  };

  private onPointerUp = (event: PointerEvent): void => {
    if (!this.dragging) return;
    this.dragging = false;
    this.classList.remove("dragging");
    document.body.classList.remove("atlas-resizing-x", "atlas-resizing-y");
    try {
      if (this.hasPointerCapture(event.pointerId)) {
        this.releasePointerCapture(event.pointerId);
      }
    } catch {
      // Ignore synthetic pointer events.
    }
  };

  private onDoubleClick = (): void => {
    if (this.axis === "x") {
      document.documentElement.style.setProperty("--sidebar-w", `${DEFAULT_SIDEBAR_W}px`);
      try {
        localStorage.removeItem(SIDEBAR_STORAGE_KEY);
      } catch {
        // Ignore.
      }
    } else {
      document.documentElement.style.setProperty("--terminal-h", `${DEFAULT_TERMINAL_H}px`);
      try {
        localStorage.removeItem(TERMINAL_STORAGE_KEY);
      } catch {
        // Ignore.
      }
    }
  };
}

export function registerAtlasResizers(): void {
  restorePersistedSizes();
  if (!customElements.get("atlas-pane-resizer")) {
    customElements.define("atlas-pane-resizer", AtlasPaneResizerElement);
  }
}
