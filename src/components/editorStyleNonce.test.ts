import { EditorState } from "@codemirror/state";
import { EditorView } from "@codemirror/view";
import { afterEach, describe, expect, it } from "vitest";
import { editorStyleNonceExtensions } from "./editorStyleNonce";

describe("editorStyleNonceExtensions", () => {
  afterEach(() => {
    document.getElementById("galley-editor-style-nonce")?.remove();
  });

  it("uses the nonce Tauri adds to the style marker", () => {
    const marker = document.createElement("style");
    marker.id = "galley-editor-style-nonce";
    marker.nonce = "page-style-nonce";
    document.head.append(marker);

    const state = EditorState.create({ extensions: editorStyleNonceExtensions() });
    expect(state.facet(EditorView.cspNonce)).toBe("page-style-nonce");
  });

  it("does not configure a nonce in the browser or Vite dev page", () => {
    const state = EditorState.create({ extensions: editorStyleNonceExtensions() });
    expect(state.facet(EditorView.cspNonce)).toBe("");
  });
});
