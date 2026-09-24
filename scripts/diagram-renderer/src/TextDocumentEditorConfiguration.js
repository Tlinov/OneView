import { defaultKeymap, history, historyKeymap } from "@codemirror/commands";
import { defaultHighlightStyle, syntaxHighlighting } from "@codemirror/language";
import { markdown } from "@codemirror/lang-markdown";
import { EditorSelection, EditorState } from "@codemirror/state";
import { search } from "@codemirror/search";
import { drawSelection, dropCursor, EditorView, highlightActiveLine, keymap } from "@codemirror/view";
import { GFM } from "@lezer/markdown";
import { livePreviewExtension } from "./TextDocumentLivePreview.js";
import { preferredLineSeparator, profileWrapsLines } from "./TextDocumentEditorSupport.js";

class TextDocumentConfigurationMethods {
  createState(source, profile, languageExtension, editable, vocabulary) {
    const lineSeparator = preferredLineSeparator(source);
    return EditorState.create({
      doc: source,
      selection: EditorSelection.cursor(0),
      extensions: [
        EditorState.lineSeparator.of(lineSeparator),
        EditorState.allowMultipleSelections.of(true),
        EditorState.phrases.of(vocabulary.codeMirrorPhrases),
        history(),
        drawSelection(),
        dropCursor(),
        highlightActiveLine(),
        syntaxHighlighting(defaultHighlightStyle, { fallback: true }),
        keymap.of([{ key: "Escape", run: (view) => {
          view.contentDOM.blur();
          this.publishDocumentFocus();
          return true;
        } }, ...defaultKeymap, ...historyKeymap]),
        search(),
        this.editableCompartment.of(EditorView.editable.of(editable)),
        this.readOnlyCompartment.of(EditorState.readOnly.of(!editable)),
        this.wrapCompartment.of(profileWrapsLines(profile) ? EditorView.lineWrapping : []),
        languageExtension,
        livePreviewExtension(this, vocabulary),
        EditorView.updateListener.of((update) => this.receiveViewUpdate(update)),
        EditorView.domEventHandlers({
          click: (event, view) => this.handleClick(event, view),
          focus: () => this.refreshPreviewForFocusChange(),
          blur: () => this.refreshPreviewForFocusChange(),
        }),
        editorTheme,
      ],
    });
  }

  async languageExtension(profile) {
    if (profile.kind === "markdown") return markdown({ extensions: [GFM] });
    if (profile.kind !== "source") return [];
    return this.languageRegistry.extension(profile.language);
  }

}

export const textDocumentConfigurationMethods = extensionMethods(TextDocumentConfigurationMethods);

function extensionMethods(type) {
  const descriptors = Object.getOwnPropertyDescriptors(type.prototype);
  delete descriptors.constructor;
  return descriptors;
}

const editorTheme = EditorView.theme({
  "&": {
    height: "100%",
    color: "var(--ink)",
    backgroundColor: "transparent",
    fontSize: "17px",
  },
  ".cm-scroller": {
    fontFamily: "-apple-system, BlinkMacSystemFont, 'SF Pro Text', sans-serif",
    lineHeight: "1.65",
    overflow: "auto",
    scrollbarWidth: "none",
  },
  ".cm-scroller::-webkit-scrollbar": { width: "0", height: "0" },
  ".cm-content": {
    flexGrow: "0 !important",
    flexShrink: "0 !important",
    flexBasis: "min(var(--oneview-page-width, 100%), 844px) !important",
    width: "min(var(--oneview-page-width, 100%), 844px) !important",
    maxWidth: "none",
    minHeight: "100%",
    margin: "0 auto",
    transform: "translate3d(var(--oneview-camera-x, 0px), var(--oneview-camera-y, 0px), 0)",
    padding: [
      "clamp(70px, calc(var(--oneview-page-width, 680px) * 0.12), 94px)",
      "clamp(38px, calc(var(--oneview-page-width, 680px) * 0.075), 68px)",
      "clamp(132px, calc(var(--oneview-page-width, 680px) * 0.2), 154px)",
    ].join(" "),
    caretColor: "var(--accent)",
  },
  ".cm-line": {
    padding: "0",
  },
  ".cm-cursor, .cm-dropCursor": {
    borderLeftColor: "var(--accent)",
  },
  ".cm-activeLine": {
    backgroundColor: "transparent",
  },
  ".cm-selectionBackground, &.cm-focused .cm-selectionBackground, ::selection": {
    backgroundColor: "color-mix(in srgb, var(--accent) 24%, transparent) !important",
  },
  ".oneview-heading": {
    color: "var(--ink)",
    fontWeight: "700",
    lineHeight: "1.2",
    letterSpacing: "-0.025em",
  },
  ".oneview-heading span": { textDecoration: "none !important" },
  ".oneview-heading .oneview-reference": { textDecoration: "underline !important" },
  ".oneview-heading-1": { fontSize: "2.55rem", paddingTop: ".48em", paddingBottom: ".24em" },
  ".oneview-heading-2": { fontSize: "1.72rem", paddingTop: ".75em", paddingBottom: ".25em", borderBottom: "1px solid var(--line)" },
  ".oneview-heading-3": { fontSize: "1.3rem", paddingTop: ".6em" },
  ".oneview-heading-4, .oneview-heading-5, .oneview-heading-6": { fontSize: "1.08rem", paddingTop: ".45em" },
  ".oneview-strong": { fontWeight: "680" },
  ".oneview-emphasis": { fontStyle: "italic" },
  ".oneview-strikethrough": { textDecoration: "line-through" },
  ".oneview-inline-code": {
    fontFamily: "'SFMono-Regular', Menlo, monospace",
    fontSize: ".9em",
    backgroundColor: "var(--soft)",
    border: "1px solid var(--line)",
    borderRadius: "5px",
    padding: ".1em .28em",
  },
  ".oneview-blockquote": {
    color: "var(--muted)",
    borderLeft: "3px solid color-mix(in srgb, var(--accent), transparent 35%)",
    backgroundColor: "var(--soft)",
    paddingLeft: "1em",
  },
  ".oneview-list-line": { paddingLeft: ".25em" },
  ".oneview-code-line": {
    fontFamily: "'SFMono-Regular', Menlo, monospace",
    fontSize: ".9em",
    lineHeight: "1.5",
    backgroundColor: "var(--soft)",
    paddingLeft: "16px",
    paddingRight: "16px",
  },
});
