import { sourceFocus } from "./TextDocumentSourceBlocks.js";
import { exactText, fileOffset } from "./TextDocumentLineEndings.js";
import { redo, undo } from "@codemirror/commands";
import { ensureSyntaxTree } from "@codemirror/language";
import { EditorSelection, EditorState } from "@codemirror/state";
import { findNext, findPrevious, SearchQuery, setSearchQuery } from "@codemirror/search";
import { EditorView } from "@codemirror/view";
import { mermaidBlocks } from "./TextDocumentLivePreview.js";
import { firstDiagramFailureCode } from "./TextDocumentEditorSupport.js";

class TextDocumentEditingMethods {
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
    if (this.suppressedNativeSource !== null) {
      this.suppressedNativeSource = null;
    }
    const baseRevision = this.committedRevision;
    const changes = [];
    update.changes.iterChanges((from, to, nextFrom, nextTo) => {
      changes.push({ from: fileOffset(update.startState, from), to: fileOffset(update.startState, to), insert: exactText(update.state, nextFrom, nextTo) });
    });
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

  scheduleLocalDiagramRender() {
    const token = ++this.localRenderToken;
    if (!this.isMarkdown && (this.profile.kind !== "mermaid" || this.displayMode === "source")) return;
    const revision = this.committedRevision;
    setTimeout(async () => {
      if (token !== this.localRenderToken || revision !== this.committedRevision) return;
      if (this.isMarkdown) {
        ensureSyntaxTree(this.view.state, this.view.state.doc.length, 100);
      }
      const blocks = mermaidBlocks(this.view.state, this.isMarkdown ? { kind: "markdown" } : this.profile);
      if (samePreparedDiagramBlocks(blocks, this.diagramBlocks, this.diagramResults)) {
        this.diagramBlocks = blocks;
        return;
      }
      const results = await this.renderDiagrams(blocks, revision, this.vocabulary);
      if (token !== this.localRenderToken || revision !== this.committedRevision) return;
      this.diagramBlocks = blocks;
      this.diagramResults = results;
      this.lastError = firstDiagramFailureCode(results);
      this.refreshPreview();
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
    this.view.focus();
    this.view.dispatch({
      selection: EditorSelection.cursor(head),
      effects: [
        sourceFocus.of(this.view.contentDOM === this.view.root.activeElement),
        EditorView.scrollIntoView(head, { y: "center" }),
        this.refreshPreviewEffect.of(null),
      ],
    });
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
    if (this.isEditable === next) return this.inspect();
    this.isEditable = next;
    this.view.dispatch({ effects: [
      this.editableCompartment.reconfigure(EditorView.editable.of(next)),
      this.readOnlyCompartment.reconfigure(EditorState.readOnly.of(!next)),
    ] });
    for (const checkbox of this.parent.querySelectorAll(".oneview-task-checkbox")) {
      checkbox.disabled = !next;
    }
    return this.inspect();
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
    this.view.dispatch({ effects: setSearchQuery.of(new SearchQuery({ search: query })) });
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
      source: this.source,
      sourceLength: this.view.state.doc.length,
      selection: { from: selection.from, to: selection.to, head: selection.head },
      selectedText: this.view.state.sliceDoc(selection.from, selection.to),
      editorCount: this.parent.querySelectorAll(".cm-editor").length,
      editable: this.isEditable,
      profile: this.profile,
      viewport: this.viewportState(),
    };
  }
}

export const textDocumentEditingMethods = extensionMethods(TextDocumentEditingMethods);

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

function extensionMethods(type) {
  const descriptors = Object.getOwnPropertyDescriptors(type.prototype);
  delete descriptors.constructor;
  return descriptors;
}
