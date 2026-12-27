import { defineConfig } from "vite";
import { elmPlugin } from "./vite-elm.ts";

const host = process.env.TAURI_DEV_HOST;

export default defineConfig({
  plugins: [elmPlugin()],
  clearScreen: false,
  build: {
    chunkSizeWarningLimit: 1000,
  },
  server: {
    port: 1420,
    strictPort: true,
    host: host !== undefined && host !== "" ? host : false,
    hmr:
      host !== undefined && host !== ""
        ? {
            protocol: "ws",
            host,
            port: 1421,
          }
        : undefined,
    watch: {
      ignored: ["**/src-tauri/**", "**/.elm/**", "**/elm-stuff/**"],
    },
  },
});
