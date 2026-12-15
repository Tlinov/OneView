import { defaultKeymap, history, historyKeymap } from "@codemirror/commands";
import { markdown } from "@codemirror/lang-markdown";
import { Compartment, EditorSelection, EditorState } from "@codemirror/state";
import { search } from "@codemirror/search";
import { dropCursor, EditorView, highlightActiveLineGutter, keymap, lineNumbers } from "@codemirror/view";
import { GFM } from "@lezer/markdown";
import { livePreviewExtension } from "./TextDocumentLivePreview.js";
import { wikiLinks } from "./MarkdownWikiLinks.js";
import { documentHighlighting, markdownSourceStyles, sourceMarkup } from "./TextDocumentHighlighting.js";
import { tableEditing } from "./TextDocumentTables.js";
import { literalProse, proseDocument, storedText } from "./TextDocumentProse.js";
import { activeSourceBlocks, sourceInteraction } from "./TextDocumentSourceBlocks.js";
import { textSelection, documentCarets, sourceActiveRow, clickAndDrag } from "./TextDocumentSelection.js";
import { documentScrolling } from "./TextDocumentScrolling.js";
import { gutterLineNavigation } from "./TextDocumentGutterNavigation.js";
import { documentText, exactText } from "./TextDocumentLineEndings.js";
import { plainProse, readsLatex, readsMarkdown, profileWrapsLines } from "./TextDocumentEditorSupport.js";

class TextDocumentConfigurationMethods {
  createState(source, profile, languageExtension, editable, vocabulary, mode = "automatic") {
    const text = documentText(source, plainProse(profile) && mode === "automatic" ? proseDocument : undefined);
    return EditorState.create({
      doc: text.doc,
      selection: EditorSelection.cursor(0),
      extensions: [
        ...text.extensions,
        EditorState.allowMultipleSelections.of(true),
        EditorState.phrases.of(vocabulary.codeMirrorPhrases),
        history(),
        documentScrolling,
        textSelection,
        documentCarets,
        sourceInteraction,
        clickAndDrag(this),
        dropCursor(),
        documentHighlighting,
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
        this.presentationCompartment.of(this.presentationExtensions(profile, languageExtension, vocabulary, mode, text.doc)),
        EditorView.updateListener.of((update) => this.receiveViewUpdate(update)),
        EditorView.domEventHandlers({
          contextmenu: event => this.showReferenceMenu(event),
          keydown: event => {
            if (event.key !== "Enter" || !event.target.matches?.("[role=link][data-oneview-reference-kind]")) return false;
            event.target.click();
            return true;
          },
          click: (event, view) => this.handleClick(event, view),
          compositionstart: (_event, view) => {
            view.dom.setAttribute("data-oneview-composing", "");
            return false;
          },
          compositionend: (_event, view) => {
            view.dom.removeAttribute("data-oneview-composing");
            queueMicrotask(() => this.context && this.postMessage({ kind: "compositionEnded", documentID: this.context.documentID }));
            return false;
          },
          focus: () => this.refreshPreviewForFocusChange(),
          blur: (_event, view) => {
            view.dom.removeAttribute("data-oneview-composing");
            return this.refreshPreviewForFocusChange();
          },
        }),
        editorTheme,
      ],
    });
  }

  presentationExtensions(profile, language, vocabulary, mode, doc) {
    const isMarkdown = readsMarkdown(profile) && mode !== "source";
    const isLatexReading = readsLatex(profile) && mode !== "source";
    const grammar = plainProse(profile) ? proseMarkdownLanguage(doc, language) : language;
    const extensions = [EditorView.editorAttributes.of({
      "data-oneview-typography": (isMarkdown || isLatexReading) ? "prose" : "code", "data-oneview-view": mode,
    }), grammar];
    if (mode === "source") return [...extensions, sourceMarkup, lineNumbers(), highlightActiveLineGutter(), sourceActiveRow,
      gutterLineNavigation, plainProse(profile) ? literalProse : []];
    if (isMarkdown) return [...extensions, activeSourceBlocks, tableEditing, livePreviewExtension(this, vocabulary)];
    if (isLatexReading) return [...extensions, activeSourceBlocks, livePreviewExtension(this, vocabulary, false, true)];
    if (profile.kind === "mermaid") return [...extensions, livePreviewExtension(this, vocabulary, true)];
    return [...extensions, sourceMarkup];
  }

  async languageExtension(profile, mode = "automatic") {
    if (readsMarkdown(profile)) {
      const support = markdown({
        extensions: [GFM, wikiLinks, markdownSourceStyles],
        codeLanguages: name => this.languageRegistry.find(name),
      });
      // A literal TXT needs the parser for color, but Enter and paste must stay plain text.
      return mode === "source" && plainProse(profile) ? support.language : support;
    }
    if (profile.kind === "mermaid" && mode === "source") return this.languageRegistry.extension("mermaid");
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

// A TXT can be a single paragraph many thousands of lines long. Parsing it
// after each keystroke costs time even when every character is literal. Load
// the full grammar on the first possible Markdown token, including on paste.
export function proseMarkdownLanguage(doc, grammar) {
  const parser = new Compartment();
  function hasSyntax(text, first, last) {
    for (const line of text.iterLines(first, last + 1)) {
      if (/[#*_~\x60[\]<>|\\&@:]|\bwww\.|^(?:[ \t]*[-+=]| {0,3}\d{1,9}[.)](?:\s|$)| {4}|\t)| {2}$/u.test(line)) return true;
    }
    return false;
  }
  return [
    parser.of(hasSyntax(doc, 1, doc.lines) ? grammar : []),
    EditorState.transactionExtender.of(tr => {
      if (!tr.docChanged || parser.get(tr.startState) === grammar) return null;
      let activate = false;
      tr.changes.iterChangedRanges((_from, _to, from, to) => {
        if (!activate) activate = hasSyntax(tr.newDoc, tr.newDoc.lineAt(from).number, tr.newDoc.lineAt(to).number);
      });
      return activate ? { effects: parser.reconfigure(grammar) } : null;
    }),
  ];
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
    caretColor: "var(--oneview-caret-color, transparent) !important",
  },
  ".cm-line": {
    padding: "0",
  },
  "&[data-oneview-composing]": { "--oneview-caret-color": "var(--accent)" },
  "&[data-oneview-composing] .cm-cursor-primary": { visibility: "hidden" },
  ".cm-cursor, .cm-dropCursor": {
    borderLeftColor: "var(--accent)",
  },
  "&[data-oneview-typography=code] .cm-scroller": { fontFamily: "'SFMono-Regular', Menlo, monospace", lineHeight: "1.5" },
  "&[data-oneview-typography=code] .cm-content": { tabSize: "4" },
  "&[data-oneview-view=source]": { fontSize: "15px", backgroundColor: "var(--paper)" },
  "&[data-oneview-view=source] .cm-scroller": { lineHeight: "20px" },
  "&[data-oneview-view=source] .cm-content": {
    flexGrow: "1 !important", flexBasis: "0 !important", width: "auto !important", minWidth: "0",
    margin: "0", padding: "56px 16px 48px 10px",
  },
  "&[data-oneview-view=source] .cm-gutters": {
    backgroundColor: "var(--paper)", color: "var(--muted)", border: "0", fontVariantNumeric: "tabular-nums",
  },
  "&[data-oneview-view=source] .cm-lineNumbers": { cursor: "default", userSelect: "none" },
  "&[data-oneview-view=source] .cm-lineNumbers .cm-gutterElement": {
    padding: "0 8px 0 12px",
    transformOrigin: "right 10px",
    transition: "transform 130ms cubic-bezier(0.22, 1, 0.36, 1), color 130ms ease, opacity 130ms ease",
  },
  "&[data-oneview-view=source][data-oneview-gutter-hover] .cm-lineNumbers .cm-gutterElement": { opacity: "0.72" },
  "&[data-oneview-view=source] .cm-lineNumbers .cm-gutterElement.oneview-gutter-focus-near": {
    transform: "scale(1.08)", color: "#c5cfd9", opacity: "0.9",
  },
  "&[data-oneview-view=source] .cm-lineNumbers .cm-gutterElement.oneview-gutter-focus-current": {
    transform: "scale(1.24)", color: "#f5f7fa", opacity: "1",
  },
  "&[data-oneview-view=source] .oneview-gutter-hover-line": {
    backgroundColor: "rgba(255, 255, 255, 0.05)",
    borderRadius: "4px",
    boxShadow: "-5px 0 0 0 rgba(255, 255, 255, 0.05), 6px 0 0 0 rgba(255, 255, 255, 0.05)",
  },
  "&[data-oneview-view=source] .cm-activeLineGutter": { backgroundColor: "transparent" },
  "&.cm-focused[data-oneview-view=source] .cm-activeLineGutter": { color: "var(--ink)" },
  ".oneview-source-row": { backgroundColor: "#404b57", pointerEvents: "none" },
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
