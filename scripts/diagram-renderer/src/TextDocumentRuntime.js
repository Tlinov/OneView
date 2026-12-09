import { editorPosition } from "./TextDocumentProse.js";
import { stepGutterLines } from "./TextDocumentGutterNavigation.js";
import { smoothScrollDocument, cancelSmoothDocumentScroll } from "./TextDocumentScrolling.js";
import { displayedSelection, setDocumentView, jumpToHeading, readingPosition, restoreReadingPosition } from "./TextDocumentReading.js";
import { TextDocumentEditor } from "./TextDocumentEditor.js";

import { bridgeVersion as BRIDGE_VERSION } from "./TextDocumentEditorSupport.js";
const root = document.getElementById("document-editor");
const assets = Object.freeze({
  beautifulWorkerURL: new URL("./beautiful-mermaid-worker.min.js", import.meta.url).href,
  officialMermaidURL: new URL("./mermaid.min.js", import.meta.url).href,
});

if (!root || !globalThis.MermaidDiagramRenderer || !assets) {
  throw new Error("OneView text runtime shell is incomplete");
}

const postMessage = (message) => {
  globalThis.webkit?.messageHandlers?.oneviewDocument?.postMessage(message);
};
const renderer = new globalThis.MermaidDiagramRenderer(assets);
const editor = new TextDocumentEditor({ parent: root, diagramRenderer: renderer, postMessage });

async function prepareDocument(rawPayload) {
  const payload = validate(rawPayload);
  return editor.prepareDocument(payload);
}

function validate(payload) {
  if (!payload || payload.version !== BRIDGE_VERSION) {
    throw new TypeError(`Unsupported OneViewDocumentBridge version; expected ${BRIDGE_VERSION}`);
  }
  if (!Number.isSafeInteger(payload.revision) || payload.revision <= 0) {
    throw new TypeError("Document revision must be a positive safe integer");
  }
  if (typeof payload.documentID !== "string" || payload.documentID.length === 0) {
    throw new TypeError("Document ID is required");
  }
  if (typeof payload.source !== "string") {
    throw new TypeError("Document source must be a string");
  }
  if (typeof payload.isEditable !== "boolean") {
    throw new TypeError("Document editing state is required");
  }
  let documentBase;
  let resourceBase;
  try {
    documentBase = new URL(payload.documentBaseURL);
    resourceBase = new URL(payload.resourceBaseURL);
  } catch {
    throw new TypeError("Document resource context contains an invalid URL");
  }
  if (documentBase.protocol !== "file:" || resourceBase.protocol !== "oneview-document:") {
    throw new TypeError("Document resource context uses an unsupported scheme");
  }
  const viewMode = payload.viewMode ?? "automatic";
  if (viewMode !== "automatic" && viewMode !== "source") throw new TypeError("Invalid text view mode");
  return { ...payload, viewMode, vocabulary: validateVocabulary(payload.vocabulary) };
}

function validateVocabulary(raw) {
  const keys = [
    "taskMarkComplete",
    "taskMarkIncomplete",
    "imageUnavailable",
    "diagramFailureTitle",
    "diagramFailureMessage",
    "diagramOpenSource",
    "diagramShowSource",
    "diagramTitle",
    "diagramDescriptionBeautiful",
    "diagramDescriptionOfficial",
  ];
  const phraseKeys = [
    "Control character",
    "Selection deleted",
    "current match",
    "on line",
  ];
  if (!raw || raw.version !== 1
      || keys.some((key) => typeof raw[key] !== "string" || raw[key].length === 0)
      || !raw.codeMirrorPhrases
      || phraseKeys.some((key) => typeof raw.codeMirrorPhrases[key] !== "string"
        || raw.codeMirrorPhrases[key].length === 0)) {
    const error = new TypeError("Text renderer vocabulary is invalid");
    error.code = "invalid_vocabulary";
    throw error;
  }
  const vocabulary = Object.fromEntries(keys.map((key) => [key, raw[key]]));
  vocabulary.version = raw.version;
  vocabulary.codeMirrorPhrases = Object.freeze(Object.fromEntries(
    phraseKeys.map((key) => [key, raw.codeMirrorPhrases[key]])
  ));
  return Object.freeze(vocabulary);
}

function inspect() {
  const editorState = editor.inspect();
  const rendererState = renderer.inspect();
  return {
    version: BRIDGE_VERSION,
    shellLoadCount: 1,
    navigationCount: performance.getEntriesByType("navigation").length,
    documentID: editor.context?.documentID || "",
    documentBaseURL: editor.context?.documentBaseURL || "",
    resourceBaseURL: editor.context?.resourceBaseURL || "",
    visibleDocumentID: editor.context?.documentID || "",
    visibleGeneration: editor.visibleGeneration,
    revision: editor.pendingRevision,
    pendingRevision: editor.pendingRevision,
    committedRevision: editor.committedRevision,
    preparedDocumentID: editor.preparedDocument?.payload.documentID || "",
    installedDocumentID: editor.installedDocument?.candidate.payload.documentID || "",
    commitCount: editor.commitCount,
    source: editor.source,
    pending: editor.pendingRevision !== editor.committedRevision,
    engines: editor.engines,
    diagrams: editor.diagramBlocks.map((block) => {
      const host = root.querySelector(`.oneview-diagram[data-block-index="${block.index}"]`);
      const entry = editor.diagramResults.get(`${block.from}:${block.to}`);
      const prepared = entry?.result;
      const detached = prepared?.svg
        ? new DOMParser().parseFromString(prepared.svg, "image/svg+xml").documentElement
        : null;
      const svg = host?.shadowRoot?.querySelector("svg") || detached;
      return {
        index: block.index,
        from: block.from,
        to: block.to,
        engine: prepared?.engine || "error",
        hasShadowRoot: Boolean(host?.shadowRoot || prepared || editor.diagramResults.get(`${block.from}:${block.to}`)?.failure),
        svgPresent: Boolean(svg),
        ids: svg ? [...svg.querySelectorAll("[id]")].map((node) => node.id) : [],
        labels: svg ? [...svg.querySelectorAll("text")].map((node) => node.textContent || "") : [],
        role: svg?.getAttribute("role") || null,
        ariaLabelledBy: svg?.getAttribute("aria-labelledby") || null,
        diagnosticCodes: entry?.failure?.diagnosticCodes || [],
      };
    }),
    officialLoaded: rendererState.officialLoaded,
    renderer: rendererState,
    editor: editorState,
    language: editor.languageRegistry.inspect(),
    cmEditorCount: root.querySelectorAll(".cm-editor").length,
    lastError: editor.lastError,
    vocabulary: editor.vocabulary,
    resourceURLs: performance.getEntriesByType("resource").map((entry) => entry.name),
  };
}

function svgForBlock(index) {
  const block = editor.diagramBlocks[index];
  return block
    ? editor.diagramResults.get(`${block.from}:${block.to}`)?.result?.svg || null
    : null;
}

const bridge = Object.freeze({
  version: BRIDGE_VERSION,
  prepareDocument,
  installPreparedDocument: (revision) => editor.installPreparedDocument(revision),
  acknowledgeCommit: (revision) => editor.acknowledgeCommit(revision),
  finalizeCommit: (revision) => editor.finalizeCommit(revision),
  rollbackCommit: (revision) => editor.rollbackCommit(revision),
  discardPreparedDocument: (revision) => editor.discardPreparedDocument(revision),
  inspect,
  activeDocumentID: () => editor.context?.documentID,
  snapshot: (id, freezing) => {
    if (id !== editor.context?.documentID) return null;
    if (freezing) editor.setEditingEnabled(false);
    return { documentID: id, revision: editor.committedRevision, source: editor.source, composing: editor.view.composing };
  },
  setDocumentView: (mode, id) => setDocumentView(editor, mode, id),
  displayedSelection: () => displayedSelection(editor),
  readingPosition: () => readingPosition(editor),
  restoreReadingPosition: value => restoreReadingPosition(editor, value),
  jumpToHeading: name => jumpToHeading(editor, name),
  selectAll: () => editor.selectAll(),
  undo: () => editor.undo(),
  redo: () => editor.redo(),
  prepareViewport: (payload) => editor.prepareViewport(payload),
  commitViewport: (revision) => editor.commitViewport(revision),
  viewportState: () => editor.viewportState(),
  setEditingEnabled: (enabled) => editor.setEditingEnabled(enabled),
  find: (query, backwards = false) => editor.find(query, backwards),
  applyFormatting: (command, documentID) => editor.applyFormatting(command, documentID),
  revealSource: (position) => editor.revealSource(editorPosition(editor.view.state, position)),
  stepGutterLines: (steps, clientX, clientY) => stepGutterLines(editor.view, steps, clientX, clientY),
  smoothScrollBy: (deltaY, clientX, clientY) => smoothScrollDocument(editor.view, deltaY, clientX, clientY),
  cancelSmoothScroll: () => cancelSmoothDocumentScroll(editor.view),
  svgForBlock,
  analyzeDiagram: (source) => renderer.analyze(source),
});

Object.defineProperty(globalThis, "OneViewDocumentBridge", {
  value: bridge,
  configurable: false,
  enumerable: true,
  writable: false,
});

postMessage({ kind: "runtimeReady", version: BRIDGE_VERSION });
