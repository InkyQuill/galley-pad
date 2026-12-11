import { EditorView } from "@codemirror/view";
import type { Extension } from "@codemirror/state";

export function editorStyleNonceExtensions(): Extension[] {
  const nonce = document.querySelector<HTMLStyleElement>("style#galley-editor-style-nonce")?.nonce;
  return nonce ? [EditorView.cspNonce.of(nonce)] : [];
}
