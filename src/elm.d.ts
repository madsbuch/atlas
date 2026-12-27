// TypeScript declaration for compiled Elm application modules via `vite-elm.ts`.
// Spec: ENG-1

/// <reference types="vite/client" />

declare module "*.elm" {
  export interface ElmPorts {
    toBackend: {
      subscribe: (callback: (msg: { cmd: string; payload: Record<string, unknown> }) => void) => void;
    };
    fromBackend: {
      send: (envelope: {
        tag: string;
        ok: boolean;
        data: unknown;
        error: string | null;
      }) => void;
    };
  }

  export interface ElmApp {
    ports: ElmPorts;
  }

  export const Elm: {
    Main: {
      init: (options: { node: HTMLElement; flags: { isTauri: boolean; isDev: boolean } }) => ElmApp;
    };
  };
}
