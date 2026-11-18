import { defaultKeymap, history, historyKeymap } from "@codemirror/commands";
import { HighlightStyle, syntaxHighlighting } from "@codemirror/language";
import { markdown } from "@codemirror/lang-markdown";
import { EditorSelection, EditorState } from "@codemirror/state";
import { search } from "@codemirror/search";
import { dropCursor, EditorView, highlightActiveLine, keymap } from "@codemirror/view";
import { tags } from "@lezer/highlight";
import { GFM } from "@lezer/markdown";
import { livePreviewExtension } from "./TextDocumentLivePreview.js";
import { wikiLinks } from "./MarkdownWikiLinks.js";
import { tableEditing } from "./TextDocumentTables.js";
import { literalProse, proseDocument, storedText } from "./TextDocumentProse.js";
import { activeSourceBlocks, sourceInteraction } from "./TextDocumentSourceBlocks.js";
import { textSelection, secondaryCarets, clickAndDrag } from "./TextDocumentSelection.js";
import { documentText, exactText } from "./TextDocumentLineEndings.js";
import { plainProse, readsMarkdown, profileWrapsLines } from "./TextDocumentEditorSupport.js";

class TextDocumentConfigurationMethods {
  createState(source, profile, languageExtension, editable, vocabulary) {
    const text = documentText(source, plainProse(profile) ? proseDocument : undefined);
    return EditorState.create({
      doc: text.doc,
      selection: EditorSelection.cursor(0),
      extensions: [
        ...text.extensions,
        EditorState.allowMultipleSelections.of(true),
        EditorState.phrases.of(vocabulary.codeMirrorPhrases),
        history(),
        textSelection,
        secondaryCarets,
        sourceInteraction,
        clickAndDrag(this),
        dropCursor(),
        highlightActiveLine(),
        syntaxHighlighting(documentHighlight, { fallback: true }),
        EditorView.clipboardInputFilter.of((value, state) => value.replace(/\r\n?|\n/gu, state.lineBreak)),
        EditorView.clipboardOutputFilter.of((text, state) => {
          const ranges = state.selection.ranges.filter(range => !range.empty);
          const editing = state.field(activeSourceBlocks, false) ?? [];
          return ranges.length ? ranges.map(r => editing.some(block => r.from >= block.from && r.to <= block.to)
            ? exactText(state, r.from, r.to) : storedText(state, r.from, r.to)).join(state.lineBreak) : text;
        }),
        keymap.of([{ key: "Escape", run: (view) => {
          view.contentDOM.blur();
          this.publishDocumentFocus();
          return true;
        } }, ...defaultKeymap, ...historyKeymap]),
        search(),
        this.editableCompartment.of(EditorView.editable.of(editable)),
        this.readOnlyCompartment.of(EditorState.readOnly.of(!editable)),
        this.wrapCompartment.of(profileWrapsLines(profile) ? EditorView.lineWrapping : []),
        this.presentationCompartment.of(this.presentationExtensions(profile, languageExtension, vocabulary, "automatic")),
        EditorView.updateListener.of((update) => this.receiveViewUpdate(update)),
        EditorView.domEventHandlers({
          contextmenu: event => this.showReferenceMenu(event),
          keydown: event => {
            if (event.key !== "Enter" || !event.target.matches?.("[role=link][data-oneview-reference-kind]")) return false;
            event.target.click();
            return true;
          },
          click: (event, view) => this.handleClick(event, view),
          compositionend: () => {
            queueMicrotask(() => this.context && this.postMessage({ kind: "compositionEnded", documentID: this.context.documentID }));
            return false;
          },
          focus: () => this.refreshPreviewForFocusChange(),
          blur: () => this.refreshPreviewForFocusChange(),
        }),
        editorTheme,
      ],
    });
  }

  presentationExtensions(profile, language, vocabulary, mode) {
    const isMarkdown = readsMarkdown(profile) && mode !== "source";
    const extensions = [EditorView.editorAttributes.of({ "data-oneview-typography": isMarkdown ? "prose" : "code" }), language];
    if (mode === "source") return plainProse(profile) ? [...extensions, literalProse] : extensions;
    if (isMarkdown) return [...extensions, activeSourceBlocks, tableEditing, livePreviewExtension(this, vocabulary)];
    if (profile.kind === "mermaid") return [...extensions, livePreviewExtension(this, vocabulary, true)];
    return extensions;
  }

  async languageExtension(profile) {
    if (readsMarkdown(profile)) return markdown({ extensions: [GFM, wikiLinks] });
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

const documentHighlight = HighlightStyle.define([
  { tag: [tags.keyword, tags.modifier, tags.controlKeyword], color: "#ff9ed0" },
  { tag: [tags.string, tags.regexp, tags.special(tags.string)], color: "#a6dba0" },
  { tag: [tags.number, tags.bool, tags.null], color: "#efbc86" },
  { tag: [tags.typeName, tags.className, tags.tagName], color: "#82c9f4" },
  { tag: [tags.comment, tags.meta], color: "#acb4c4" },
  { tag: [tags.propertyName, tags.attributeName], color: "#c2bcf5" },
  { tag: tags.link, textDecoration: "underline" },
]);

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
  },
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
  "&[data-oneview-typography=code] .cm-scroller": { fontFamily: "'SFMono-Regular', Menlo, monospace", lineHeight: "1.5" },
  "&[data-oneview-typography=code] .cm-content": { tabSize: "4" },
  ".oneview-source-block": { fontFamily: "'SFMono-Regular', Menlo, monospace", fontVariantLigatures: "none" },
  ".oneview-heading": {
    color: "var(--ink)",
    fontWeight: "700",
    lineHeight: "1.2",
    letterSpacing: "-0.025em",
  },
  ".oneview-source-block.oneview-heading": { fontFamily: "inherit" },
  ".oneview-source-marker": { color: "var(--muted)" },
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
