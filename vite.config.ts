import tailwindcss from "@tailwindcss/vite";
import react from "@vitejs/plugin-react";
import { defineConfig } from "vite";

export default defineConfig({
  plugins: [react(), tailwindcss()],
  clearScreen: false,
  // Prebundle both together so consumer extensions use Galley's CodeMirror instance.
  optimizeDeps: { include: ["@codemirror/view", "@inkyquill/galley-editor"] },
  resolve: {
    dedupe: [
      "react",
      "react-dom",
      "react/jsx-runtime",
      "@codemirror/commands",
      "@codemirror/lang-markdown",
      "@codemirror/language",
      "@codemirror/search",
      "@codemirror/state",
      "@codemirror/view",
      "@lezer/highlight",
      "@lezer/markdown",
    ],
  },
  server: {
    host: "127.0.0.1",
    strictPort: true,
    port: 1420,
  },
  envPrefix: ["VITE_", "TAURI_ENV_"],
  test: {
    environment: "jsdom",
    setupFiles: ["./src/test/setup.ts"],
    globals: true,
    include: ["src/**/*.test.{ts,tsx}"],
    coverage: {
      provider: "v8",
      include: [
        "src/document/diff.ts",
        "src/document/lifecycle.ts",
        "src/document/recovery.ts",
        "src/document/session.ts",
        "src/document/workspace.ts",
      ],
      reporter: ["text", "lcov"],
      thresholds: {
        perFile: true,
        statements: 90,
        branches: 77,
        functions: 95,
        lines: 90,
      },
    },
  },
});
