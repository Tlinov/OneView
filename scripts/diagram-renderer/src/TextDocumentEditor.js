import { hasDiagramFence } from "./TextDocumentPreviewIndex.js";
import { sourceFocus } from "./TextDocumentSourceBlocks.js";
import { editorPosition, literalDocument, sourcePosition, storedChanges, storedText } from "./TextDocumentProse.js";
import { redo, undo } from "@codemirror/commands";
import { ensureSyntaxTree } from "@codemirror/language";
import { Compartment, EditorSelection, EditorState, StateEffect } from "@codemirror/state";
import { findNext, findPrevious, SearchQuery, setSearchQuery } from "@codemirror/search";
import { EditorView } from "@codemirror/view";
import { mermaidBlocks } from "./TextDocumentLivePreview.js";
import { emptyVocabulary, firstDiagramFailureCode, readsMarkdown } from "./TextDocumentEditorSupport.js";
import { TextLanguageRegistry } from "./TextLanguageRegistry.js";
import { createState } from "./TextDocumentEditorConfiguration.js";
import { TextDocumentViewport } from "./TextDocumentViewportLifecycle.js";
import { TextDocumentTransactions } from "./TextDocumentTransactionLifecycle.js";

export class TextDocumentEditor {
  constructor({ parent, diagramRenderer, postMessage }) {
    this.parent = parent;
    this.diagramRenderer = diagramRenderer;
    this.postMessage = postMessage;
    this.languageRegistry = new TextLanguageRegistry();
    this.editableCompartment = new Compartment();
    this.readOnlyCompartment = new Compartment();
    this.wrapCompartment = new Compartment();
    this.presentationCompartment = new Compartment();
    this.displayMode = "automatic";
    this.viewModeRequest = 0;
    this.readingScrollRequest = 0;
    this.refreshPreviewEffect = StateEffect.define();
    this.profile = { kind: "markdown" };
    this.vocabulary = emptyVocabulary;
    this.context = null;
    this.diagramBlocks = [];
    this.diagramResults = new Map();
    this.isEditable = false;
    this.applyingNativeState = false;
    this.pendingRevision = 0;
    this.committedRevision = 0;
    this.transactions = new TextDocumentTransactions(this);
    this.commitCount = 0;
    this.visibleGeneration = 0;
    this.localRender = null;
    this.lastError = null;
    this.view = new EditorView({
      parent,
      state: createState(this, "", this.profile, [], false, this.vocabulary),
    });
    this.viewport = new TextDocumentViewport(this.view, parent);
  }

  get source() {
    return storedText(this.view.state);
  }

  get isMarkdown() {
    return this.displayMode !== "source" && readsMarkdown(this.profile);
  }

  get engines() {
    return this.diagramBlocks.map((block) => {
      const prepared = this.diagramResults.get(`${block.from}:${block.to}`);
      return prepared?.result?.engine || (prepared?.failure ? "error" : "pending");
    });
  }

  async renderDiagrams(blocks, revision, vocabulary) {
    this.diagramRenderer.beginRevision(revision);
    const results = new Map();
    await Promise.all(blocks.map(async (block) => {
      const key = `${block.from}:${block.to}`;
      try {
        const result = await this.diagramRenderer.render(block.source, {
          revision,
          index: block.index,
          nonce: `${revision}-${block.index}`,
          vocabulary,
        });
        results.set(key, { result });
      } catch (error) {
        results.set(key, { failure: this.diagramRenderer.failure(error) });
      }
    }));
    return results;
  }

  receiveViewUpdate(update) {
    if (!update.docChanged || this.applyingNativeState || !this.context) return;
    const changes = storedChanges(update.startState, update.state, update.changes);
    if (!changes.length) return;
    const baseRevision = this.committedRevision;
    this.pendingRevision = Math.max(this.pendingRevision, this.committedRevision) + 1;
    this.committedRevision = this.pendingRevision;
    this.postMessage({
      kind: "sourceChanged",
      documentID: this.context.documentID,
      revision: this.committedRevision,
      baseRevision, changes, composing: this.view.composing,
      ...this.visibleState(),
    });
    this.scheduleLocalDiagramRender();
  }

  cancelLocalDiagramRender() {
    if (!this.localRender) return false;
    clearTimeout(this.localRender.timer);
    this.localRender = null;
    return true;
  }

  scheduleLocalDiagramRender() {
    this.cancelLocalDiagramRender();
    if (!this.isMarkdown && (this.profile.kind !== "mermaid" || this.displayMode === "source")) return;
    if (this.isMarkdown && !this.diagramBlocks.length && !hasDiagramFence(this.view.state)) return;
    if (this.transactions.deferLocalDiagramRender()) return;
    const revision = this.committedRevision;
    const context = this.context;
    const job = this.localRender = {};
    const current = () => this.localRender === job && context === this.context && revision === this.committedRevision;
    job.timer = setTimeout(async () => {
      job.timer = null;
      try {
        if (!current()) return;
        if (this.isMarkdown && hasDiagramFence(this.view.state)) {
          ensureSyntaxTree(this.view.state, this.view.state.doc.length, 100);
        }
        const blocks = mermaidBlocks(this.view.state, this.isMarkdown ? { kind: "markdown" } : this.profile);
        if (samePreparedDiagramBlocks(blocks, this.diagramBlocks, this.diagramResults)) {
          this.diagramBlocks = blocks;
          return;
        }
        const results = await this.renderDiagrams(blocks, revision, this.vocabulary);
        if (!current()) return;
        this.diagramBlocks = blocks;
        this.diagramResults = results;
        this.lastError = firstDiagramFailureCode(results);
        this.refreshPreview();
      } finally {
        if (this.localRender === job) this.localRender = null;
      }
    }, 120);
  }

  handleClick(event, view) {
    const target = event.target instanceof Element
      ? event.target.closest(".oneview-reference[data-oneview-reference-kind]")
      : null;
    if (!target) return false;
    event.preventDefault();
    if (event.metaKey) {
      const from = Number(target.dataset.oneviewSourceFrom);
      this.revealSource(Number.isFinite(from) ? from : view.posAtCoords({ x: event.clientX, y: event.clientY }));
    } else {
      this.activateReference({
        kind: target.dataset.oneviewReferenceKind,
        value: target.dataset.oneviewReferenceValue,
      });
    }
    return true;
  }

  showReferenceMenu(event) {
    const link = event.target.closest?.("[data-oneview-reference-kind]");
    if (!link || !this.context) return false;
    const { oneviewReferenceKind: kind, oneviewReferenceValue: value } = link.dataset;
    if (kind !== "document" && kind !== "wiki" && !(kind === "url" && value.startsWith("file:"))) return false;
    this.postMessage({ kind: "referenceMenu", documentID: this.context.documentID, reference: { kind, value } });
    event.preventDefault();
    return true;
  }

  activateReference(reference) {
    if (!reference?.kind || !reference?.value || !this.context) return;
    this.postMessage({
      kind: "referenceActivated",
      documentID: this.context.documentID,
      reference,
    });
  }

  presentDiagramMenu(blockIndex, x, y) {
    if (!this.context) return;
    this.postMessage({
      kind: "diagramMenu",
      documentID: this.context.documentID,
      revision: this.committedRevision,
      blockIndex,
      x,
      y,
    });
  }

  resourceURL(authored) {
    if (!this.context) return null;
    if (/^(?:data|blob):/iu.test(authored)) return authored;
    try {
      const resolved = new URL(authored, this.context.documentBaseURL);
      if (resolved.protocol !== "file:") return null;
      const resource = new URL(this.context.resourceBaseURL);
      resource.searchParams.set("url", resolved.href);
      return resource.href;
    } catch {
      return null;
    }
  }

  replaceRange(from, to, insert) {
    if (!this.isEditable) return;
    this.view.dispatch({ changes: { from, to, insert } });
    this.view.focus();
  }

  revealSource(position) {
    const head = Math.max(0, Math.min(Number(position) || 0, this.view.state.doc.length));
    this.view.dispatch({
      selection: EditorSelection.cursor(head),
      effects: EditorView.scrollIntoView(head, { y: "center" }),
    });
    this.view.focus();
    this.refreshPreview();
  }

  publishDocumentFocus() {
    if (!this.context) return;
    this.postMessage({ kind: "documentFocusChanged", documentID: this.context.documentID, focused: this.view.contentDOM.contains(this.view.contentDOM.ownerDocument.activeElement) });
  }

  refreshPreviewForFocusChange() {
    queueMicrotask(() => { this.publishDocumentFocus(); this.refreshPreview(); });
    return false;
  }

  setEditingEnabled(enabled) {
    const next = Boolean(enabled);
    if (this.isEditable === next) return this.isEditable;
    this.isEditable = next;
    this.view.dispatch({ effects: [
      this.editableCompartment.reconfigure(EditorView.editable.of(next)),
      this.readOnlyCompartment.reconfigure(EditorState.readOnly.of(!next)),
    ] });
    for (const checkbox of this.parent.querySelectorAll(".oneview-task-checkbox")) {
      checkbox.disabled = !next;
    }
    return this.isEditable;
  }

  selectAll() {
    this.view.focus();
    this.view.dispatch({ selection: EditorSelection.range(0, this.view.state.doc.length) });
    return true;
  }

  undo() {
    return undo(this.view);
  }

  redo() {
    return redo(this.view);
  }

  find(query, backwards = false) {
    if (typeof query !== "string" || query.length === 0) return false;
    const state = this.view.state;
    const search = new SearchQuery({ search: query, literal: this.displayMode === "source" });
    const doc = this.displayMode === "source" ? literalDocument(state) : state.doc;
    // A TXT that has already been formatted can carry inferred prefixes in
    // editor coordinates. Search the file exactly as the source view displays it.
    if (doc !== state.doc) {
      const selected = state.selection.main;
      const start = sourcePosition(state, backwards ? selected.from : selected.to);
      const ranges = backwards
        ? [[0, start], [Math.max(0, start - query.length), doc.length]]
        : [[start, doc.length], [0, Math.min(doc.length, start + query.length)]];
      for (const [from, to] of ranges) {
        let match;
        for (const result of search.getCursor(doc, from, to)) {
          match = result;
          if (!backwards) break;
        }
        if (match) {
          this.view.dispatch({ selection: EditorSelection.range(editorPosition(state, match.from), editorPosition(state, match.to)),
            scrollIntoView: true, userEvent: "select.search" });
          return true;
        }
      }
      return false;
    }
    this.view.dispatch({ effects: setSearchQuery.of(search) });
    return backwards ? findPrevious(this.view) : findNext(this.view);
  }

  refreshPreview() {
    this.view.dispatch({ effects: [
      sourceFocus.of(this.view.contentDOM === this.view.root.activeElement),
      this.refreshPreviewEffect.of(null),
    ] });
  }

  postVisibleDocument() {
    this.postMessage({
      kind: "visibleDocumentChanged",
      documentID: this.context?.documentID,
      revision: this.committedRevision,
      ...this.visibleState(),
    });
  }

  result(status) {
    return {
      status,
      committedRevision: this.committedRevision,
      commitCount: this.commitCount,
      engines: this.engines,
      ...this.visibleState(),
    };
  }

  visibleState() {
    return {
      visibleDocumentID: this.context?.documentID || "",
      visibleGeneration: this.visibleGeneration,
    };
  }

  inspect() {
    const selection = this.view.state.selection.main;
    return {
      status: this.context ? (this.isEditable ? "editing" : "disabled") : "idle",
      sourceLength: sourcePosition(this.view.state, this.view.state.doc.length),
      selection: Object.fromEntries(["from", "to", "head"].map(key => [key, sourcePosition(this.view.state, selection[key])])),
      selectedText: this.displayMode === "source" ? storedText(this.view.state, selection.from, selection.to)
        : this.view.state.sliceDoc(selection.from, selection.to),
      editorCount: this.parent.querySelectorAll(".cm-editor").length,
      editable: this.isEditable,
      profile: this.profile,
      viewport: this.viewport.viewportState(),
    };
  }
}

function samePreparedDiagramBlocks(nextBlocks, currentBlocks, currentResults) {
  if (nextBlocks.length !== currentBlocks.length) return false;
  return nextBlocks.every((block, index) => {
    const current = currentBlocks[index];
    return current
      && block.from === current.from
      && block.to === current.to
      && block.source === current.source
      && currentResults.has(`${block.from}:${block.to}`);
  });
}
