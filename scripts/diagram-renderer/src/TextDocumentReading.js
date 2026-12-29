import { languageExtension, presentationExtensions } from "./TextDocumentEditorConfiguration.js";
import { markdownMarkerEnd } from "./TextDocumentLivePreview.js";
import { ensureSyntaxTree, syntaxTree } from "@codemirror/language";
import { EditorView } from "@codemirror/view";
import { editorPosition, prepareProseView, sourcePosition, storedText } from "./TextDocumentProse.js";
import { Transaction } from "@codemirror/state";
import { plainProse, readsLatex, readsMarkdown } from "./TextDocumentEditorSupport.js";
import { ensureMathEngine } from "./TextDocumentMath.js";
import { exactText } from "./TextDocumentLineEndings.js";
import { compactReferenceLabel, referenceRanges } from "./MarkdownReferencePresentation.js";
import { linkLabelRange } from "./MarkdownReferenceResolver.js";

export async function setDocumentView(editor, mode, id) {
  if (!["automatic", "source"].includes(mode) || id !== editor.context?.documentID) return false;
  const request = ++editor.viewModeRequest;
  const isMounted = () => editor.view.dom.dataset.oneviewView === mode;
  if (mode === editor.displayMode && isMounted()) return true;
  const language = await languageExtension(editor, editor.profile, mode);
  if (mode === "automatic" && (readsMarkdown(editor.profile) || readsLatex(editor.profile))) {
    await ensureMathEngine(editor.view.state.doc.toString());
  }
  if (request !== editor.viewModeRequest || id !== editor.context?.documentID) return false;
  const state = editor.view.state;
  const prose = mode === "automatic" && plainProse(editor.profile) ? prepareProseView(state) : {};
  const doc = prose.changes?.apply(state.doc) ?? state.doc;
  const scroll = editor.view.scrollSnapshot();
  const effects = [editor.presentationCompartment.reconfigure(
    presentationExtensions(editor, editor.profile, language, editor.vocabulary, mode, doc)
  ), prose.changes ? scroll.map(prose.changes) : scroll];
  if (prose.effects) effects.push(...prose.effects);
  editor.view.dispatch({ changes: prose.changes, effects, annotations: Transaction.addToHistory.of(false) });
  if (!isMounted()) return false;
  editor.displayMode = mode;
  if (mode === "automatic") {
    editor.refreshPreview();
    editor.scheduleLocalDiagramRender();
  } else editor.cancelLocalDiagramRender();
  return true;
}

function mountedLine(view, position) {
  const { node } = view.domAtPos(position);
  const line = (node.nodeType === Node.ELEMENT_NODE ? node : node.parentElement)?.closest(".cm-line");
  return line && view.state.doc.lineAt(view.posAtDOM(line)).from === position ? line : null;
}

export function readingPosition(editor) {
  const view = editor.view, scroller = view.scrollDOM;
  const top = scroller.getBoundingClientRect().top;
  for (const line of view.contentDOM.querySelectorAll(".cm-line")) {
    const rect = line.getBoundingClientRect();
    if (!rect.height || rect.bottom <= top) continue;
    return { position: sourcePosition(view.state, view.state.doc.lineAt(view.posAtDOM(line)).from),
      top: (top - rect.top) / view.scaleY, left: scroller.scrollLeft };
  }
  const block = view.lineBlockAtHeight(Math.max(0, top - view.documentTop));
  return { position: sourcePosition(view.state, block.from), top: (top - view.documentTop - block.top) / view.scaleY, left: scroller.scrollLeft };
}

export async function restoreReadingPosition(editor, location) {
  const view = editor.view, id = editor.context?.documentID;
  const scroller = view.scrollDOM, token = ++editor.readingScrollRequest;
  const position = view.state.doc.lineAt(editorPosition(view.state, location.position)).from;
  view.dispatch({ effects: EditorView.scrollIntoView(position, { y: "start", yMargin: 0 }) });
  // The first scroll virtualizes the target into the DOM. Its measured line
  // can be taller than the estimate, particularly for a formatted heading.
  let stable = 0;
  for (let frame = 0; frame < 12; frame++) {
    await editor.viewport.waitForNativeViewportTurn();
    if (id !== editor.context?.documentID || token !== editor.readingScrollRequest) return false;
    const line = mountedLine(view, position);
    if (!line) continue;
    const delta = (line.getBoundingClientRect().top - scroller.getBoundingClientRect().top) / view.scaleY + location.top;
    const target = Math.max(0, Math.min(scroller.scrollHeight - scroller.clientHeight, scroller.scrollTop + delta));
    if (Math.abs(target - scroller.scrollTop) <= 1 && ++stable >= 2) return true;
    if (Math.abs(target - scroller.scrollTop) > 1) stable = 0;
    scroller.scrollTo(location.left, target);
  }
  return true;
}

function headingID(text) {
  return text.normalize("NFC").trim().toLocaleLowerCase().replace(/[^\p{L}\p{N}\s_-]/gu, "").replace(/\s+/gu, "-");
}

export async function jumpToHeading(editor, target) {
  const state = editor.view.state;
  let name = target;
  try { name = decodeURIComponent(target); } catch { /* Authored literal percent. */ }
  const slug = headingID(name);
  const tree = ensureSyntaxTree(state, state.doc.length, 250) || syntaxTree(state);
  let position;
  const seen = new Map();
  tree.iterate({ enter(node) {
    if (position !== undefined || !/^(?:ATX|Setext)Heading[1-6]$/u.test(node.name)) return;
    const line = state.doc.lineAt(node.from);
    const title = line.text.replace(/^\s*#{1,6}\s+|\s+#+\s*$/gu, "");
    const base = headingID(title), count = seen.get(base) || 0;
    seen.set(base, count + 1);
    if ((count ? `${base}-${count}` : base) === slug) position = line.from;
  }});
  if (position === undefined) return false;
  await restoreReadingPosition(editor, { position: sourcePosition(state, position), top: -18, left: editor.view.scrollDOM.scrollLeft });
  return true;
}

function shownText(state, selection, markdown) {
  if (!markdown) return storedText(state, selection.from, selection.to);
  const replacements = [];
  function replace(from, to, label = "") {
    if (to <= selection.from || from >= selection.to || from >= to) return;
    replacements.push({ from: Math.max(selection.from, from), to: Math.min(selection.to, to), label });
  }
  const tree = ensureSyntaxTree(state, selection.to, 250) || syntaxTree(state);
  tree.iterate({ from: selection.from, to: selection.to, enter(ref) {
    const node = ref.node;
    switch (node.name) {
      case "WikiLink": {
        const source = state.sliceDoc(node.from + 2, node.to - 2);
        const bar = source.indexOf("|");
        replace(node.from, node.from + 2 + (bar < 0 ? 0 : bar + 1));
        replace(node.to - 2, node.to);
        return false;
      }
      case "Autolink": {
        const address = state.sliceDoc(node.from, node.to).replace(/^<|>$/gu, "");
        replace(node.from, node.to, compactReferenceLabel(address) || address);
        return false;
      }
      case "Link": {
        const label = linkLabelRange(state, node);
        if (label) {
          replace(node.from, label.from);
          replace(label.to, node.to);
          const compact = compactReferenceLabel(state.sliceDoc(label.from, label.to));
          if (compact) replace(label.from, label.to, compact);
        }
        break;
      }
      case "Image": {
        const alt = node.getChildren("LinkMark");
        const close = alt.find(mark => state.sliceDoc(mark.from, mark.to) === "]");
        if (close) replace(node.from, node.to, state.sliceDoc(node.from + 2, close.from));
        return false;
      }
      case "TaskMarker": replace(node.from, node.to, state.sliceDoc(node.from, node.to) === "[ ]" ? "☐" : "☑"); return false;
      case "TableDelimiter":
        if (node.parent.name === "Table") replace(node.from, Math.min(state.doc.length, node.to + 1));
        else if (node.from > node.parent.from && node.to < node.parent.to) replace(node.from, node.to, "\t");
        else replace(node.from, node.to);
        return false;
      case "HeaderMark": case "EmphasisMark": case "StrikethroughMark": case "QuoteMark": case "CodeMark":
        replace(node.from, markdownMarkerEnd(state, node)); return false;
    }
  }});
  const authored = new Set(["InlineCode", "CodeBlock", "FencedCode", "LinkReference",
    "Link", "Image", "WikiLink", "Autolink"]);
  for (let i = state.doc.lineAt(selection.from).number; i <= state.doc.lineAt(selection.to).number; i++) {
    const line = state.doc.line(i);
    for (const reference of referenceRanges(line.text)) {
      const from = line.from + reference.from, to = line.from + reference.to;
      let context = tree.resolveInner(from, 1);
      while (context && !authored.has(context.name)) context = context.parent;
      if (!context) replace(from, to, reference.label);
    }
  }
  let pos = selection.from, output = "";
  for (const range of replacements.sort((a, b) => a.from - b.from || b.to - a.to)) {
    if (range.from < pos) continue;
    output += exactText(state, pos, range.from) + range.label; pos = range.to;
  }
  return output + exactText(state, pos, selection.to);
}

export function displayedSelection(editor) {
  const state = editor.view.state;
  return state.selection.ranges.filter(range => !range.empty)
    .map(range => shownText(state, range, editor.isMarkdown)).join(state.lineBreak);
}
