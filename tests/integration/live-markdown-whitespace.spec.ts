import type { EditorView } from "@codemirror/view";
import { expect, test, type Locator, type Page } from "@playwright/test";
import tauriConfig from "../../src-tauri/tauri.conf.json" with { type: "json" };

async function openWithDesktopStylePolicy(page: Page) {
  // The dev server doesn't inject the per-page style nonce that Tauri supplies.
  await page.route((url) => url.pathname === "/", async (route) => {
    const response = await route.fetch();
    const policy = tauriConfig.app.security.csp["style-src"];
    const body = (await response.text()).replace(
      '<style id="galley-editor-style-nonce">',
      '<style id="galley-editor-style-nonce" nonce="test-style">',
    );
    await route.fulfill({
      response,
      headers: {
        ...response.headers(),
        "content-security-policy": `style-src ${policy} 'nonce-test-style'`,
      },
      body,
    });
  });
  await page.goto("/");
}

async function readEditor(content: Locator) {
  return content.evaluate((element) => {
    // Look up the view belonging to the mounted editor, not another CM instance.
    const view = (element as Element & { cmTile?: { root: { view: EditorView } } })
      .cmTile?.root.view;
    if (!view) throw new Error("Missing mounted CodeMirror view");

    const selection = window.getSelection();
    const node = selection?.focusNode;
    return {
      markdown: view.state.doc.toString(),
      caret: view.state.selection.main.head,
      domCaret: selection && node && element.contains(node)
        ? view.posAtDOM(node, selection.focusOffset)
        : null,
    };
  });
}

const cases = [
  {
    initial: "1 2 3 4",
    steps: [
      ["Backspace", "1 2 3 "],
      ["5", "1 2 3 5"],
      ["Backspace", "1 2 3 "],
      ["Backspace", "1 2 3"],
    ],
  },
  {
    initial: "- one",
    steps: [
      ["Enter", "- one\n- "],
      ["x", "- one\n- x"],
      ["Enter", "- one\n- x\n- "],
      ["Enter", "- one\n- x\n"],
    ],
  },
] as const;

for (const wrap of [true, false]) {
  for (const { initial, steps } of cases) {
    test(`keeps spaces editing "${initial}" with wrapping ${wrap ? "on" : "off"}`, async ({ page }) => {
      await openWithDesktopStylePolicy(page);
      const content = page.locator(".cm-content");
      await expect(content).toBeFocused();
      if (!wrap) {
        await page.evaluate(() => {
          window.dispatchEvent(new CustomEvent("galley-pad-test-menu-command", {
            detail: "toggle-word-wrap",
          }));
        });
        await expect(page.locator(".cm-editor")).toHaveClass(/ge-horizontal-scroll/);
      }

      await expect(page.getByRole("combobox", { name: "Editor mode" })).toHaveValue("live");
      await expect(content).toHaveCSS("white-space", wrap ? "break-spaces" : "pre");
      await page.keyboard.type(initial);

      for (const [key, markdown] of steps) {
        await page.keyboard.press(key);
        await expect.poll(() => readEditor(content), { message: key }).toEqual({
          markdown,
          caret: markdown.length,
          domCaret: markdown.length,
        });
      }
    });
  }
}
