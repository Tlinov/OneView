import { createState, languageExtension } from "./TextDocumentEditorConfiguration.js";
import { hasDiagramFence } from "./TextDocumentPreviewIndex.js";
import { ensureSyntaxTree } from "@codemirror/language";
import { mermaidBlocks } from "./TextDocumentLivePreview.js";
import { ensureMathEngine } from "./TextDocumentMath.js";
import { bridgeError, firstDiagramFailureCode, readsLatex, readsMarkdown, validateProfile } from "./TextDocumentEditorSupport.js";

export class TextDocumentTransactions {
  constructor(editor) {
    this.editor = editor;
    this.preparationRevision = 0;
    this.diagramPreparation = null;
    this.preparedDocument = null;
    this.installedDocument = null;
  }

  async prepareDocument(payload) {
    this.finalizeAcknowledgedCommit();
    if (payload.revision < this.preparationRevision) {
      return this.editor.result("stale");
    }
    this.preparationRevision = payload.revision;
    this.editor.pendingRevision = Math.max(this.editor.pendingRevision, payload.revision);
    // Both documents share one worker. A local render of the visible document
    // would otherwise switch it back and cancel the candidate's layout.
    const deferred = this.editor.cancelLocalDiagramRender() || !!this.diagramPreparation?.deferred;
    this.diagramPreparation = { revision: payload.revision, deferred };
    try {
      const result = await this.buildCandidate(payload);
      if (result.status === "stale") this.resumeLocalDiagramRender(payload.revision);
      return result;
    } catch (error) {
      this.resumeLocalDiagramRender(payload.revision);
      throw error;
    }
  }

  deferLocalDiagramRender() {
    if (!this.diagramPreparation) return false;
    this.diagramPreparation.deferred = true;
    return true;
  }

  resumeLocalDiagramRender(revision) {
    if (this.diagramPreparation?.revision !== revision) return;
    const { deferred } = this.diagramPreparation;
    this.diagramPreparation = null;
    this.editor.diagramRenderer.beginRevision(this.editor.committedRevision);
    if (deferred) this.editor.scheduleLocalDiagramRender();
  }

  async buildCandidate(payload) {
    const profile = validateProfile(payload.presentationProfile);
    const mode = payload.viewMode;
    const vocabulary = payload.vocabulary;
    const requestRevision = payload.revision;
    const language = await languageExtension(this.editor, profile, mode);
    if (requestRevision !== this.preparationRevision) return this.editor.result("stale");
    if (mode !== "source" && (readsMarkdown(profile) || readsLatex(profile))) {
      await ensureMathEngine(payload.source);
      if (requestRevision !== this.preparationRevision) return this.editor.result("stale");
    }

    const nextState = createState(
      this.editor,
      payload.source,
      profile,
      language,
      false,
      vocabulary,
      mode
    );
    if (hasDiagramFence(nextState)) {
      ensureSyntaxTree(nextState, nextState.doc.length, 250);
    }
    const blocks = mode === "source" ? [] : mermaidBlocks(nextState, readsMarkdown(profile) ? { kind: "markdown" } : profile);
    const diagramResults = await this.editor.renderDiagrams(blocks, requestRevision, vocabulary);
    if (requestRevision !== this.preparationRevision) return this.editor.result("stale");

    this.preparedDocument = {
      payload: {
        documentID: payload.documentID,
        documentBaseURL: payload.documentBaseURL,
        resourceBaseURL: payload.resourceBaseURL,
        revision: payload.revision,
        viewMode: mode,
        isEditable: payload.isEditable,
      },
      profile,
      vocabulary,
      state: nextState,
      blocks,
      diagramResults,
      lastError: firstDiagramFailureCode(diagramResults),
    };
    return this.editor.result("prepared");
  }

  async installPreparedDocument(revision) {
    const candidate = this.preparedDocument;
    if (!candidate || candidate.payload.revision !== revision || this.preparationRevision !== revision) {
      throw bridgeError("candidate_missing", "Prepared document is unavailable");
    }
    if (this.installedDocument?.candidate === candidate) return this.editor.result("installed");
    if (this.installedDocument) {
      throw bridgeError("install_in_progress", "Another document is already installed");
    }
    this.installedDocument = {
      candidate,
      previous: this.capturePresentation(),
      acknowledged: false,
    };
    this.preparedDocument = null;
    this.diagramPreparation = null;
    this.applyCandidate(candidate);
    await this.waitForInstalledLayout(revision);
    return this.editor.result("installed");
  }

  acknowledgeCommit(revision) {
    const installed = this.requireInstalled(revision);
    if (installed.acknowledged) return this.editor.result("committed");
    this.editor.committedRevision = Math.max(this.editor.committedRevision, revision);
    this.editor.pendingRevision = this.editor.committedRevision;
    this.editor.commitCount += 1;
    installed.acknowledged = true;
    this.editor.setEditingEnabled(installed.candidate.payload.isEditable === true);
    this.editor.postVisibleDocument();
    return this.editor.result("committed");
  }

  finalizeCommit(revision) {
    const installed = this.installedDocument;
    if (!installed) {
      if (revision === this.editor.committedRevision) return this.editor.result("finalized");
      throw bridgeError("install_missing", "Installed document is unavailable");
    }
    if (installed.candidate.payload.revision !== revision) {
      throw bridgeError("install_missing", "Installed document is unavailable");
    }
    if (!installed.acknowledged) {
      throw bridgeError("commit_unacknowledged", "Installed document has no commit receipt");
    }
    this.installedDocument = null;
    return this.editor.result("finalized");
  }

  async rollbackCommit(revision) {
    const installed = this.requireInstalled(revision);
    this.restorePresentation(installed.previous);
    this.installedDocument = null;
    this.preparationRevision = Math.max(this.preparationRevision, revision + 1);
    this.editor.pendingRevision = this.editor.committedRevision;
    await this.editor.viewport.waitForDocumentLayout();
    this.editor.postVisibleDocument();
    return this.editor.result("rolledBack");
  }

  async discardPreparedDocument(revision) {
    if (this.installedDocument?.candidate.payload.revision === revision) {
      return this.rollbackCommit(revision);
    }
    if (this.preparedDocument?.payload.revision === revision) {
      this.preparedDocument = null;
    }
    // Invalidating the preparation high-water mark also catches a document
    // that is still awaiting syntax or diagram work. Its late continuation
    // observes a different revision and can no longer populate the prepared
    // slot after native cancellation has completed.
    this.preparationRevision = Math.max(this.preparationRevision, revision + 1);
    if (this.editor.pendingRevision === revision) this.editor.pendingRevision = this.editor.committedRevision;
    this.resumeLocalDiagramRender(revision);
    return this.editor.result("discarded");
  }

  requireInstalled(revision) {
    const installed = this.installedDocument;
    if (!installed || installed.candidate.payload.revision !== revision) {
      throw bridgeError("install_missing", "Installed document is unavailable");
    }
    return installed;
  }

  async waitForInstalledLayout(revision) {
    await this.editor.viewport.waitForDocumentLayout();
    if (this.installedDocument?.candidate.payload.revision !== revision) {
      throw bridgeError("installed_revision_changed", "Installed document changed before its frame");
    }
  }

  capturePresentation() {
    return {
      context: this.editor.context,
      profile: this.editor.profile,
      displayMode: this.editor.displayMode,
      vocabulary: this.editor.vocabulary,
      state: this.editor.view.state,
      diagramBlocks: this.editor.diagramBlocks,
      diagramResults: this.editor.diagramResults,
      deferredDiagramRender: this.diagramPreparation?.deferred,
      lastError: this.editor.lastError,
      isEditable: this.editor.isEditable,
      visibleGeneration: this.editor.visibleGeneration,
      pendingRevision: this.editor.pendingRevision,
      committedRevision: this.editor.committedRevision,
      commitCount: this.editor.commitCount,
    };
  }

  applyCandidate(candidate) {
    if (this.editor.context?.documentID !== candidate.payload.documentID) this.editor.view.contentDOM.blur();
    this.editor.context = candidate.payload;
    this.editor.profile = candidate.profile;
    this.editor.displayMode = candidate.payload.viewMode;
    this.editor.vocabulary = candidate.vocabulary;
    this.editor.diagramBlocks = candidate.blocks;
    this.editor.diagramResults = candidate.diagramResults;
    this.editor.lastError = candidate.lastError;
    this.editor.isEditable = false;
    this.installState(candidate.state);
    this.editor.visibleGeneration += 1;
  }

  restorePresentation(previous) {
    this.editor.cancelLocalDiagramRender();
    this.editor.context = previous.context;
    this.editor.profile = previous.profile;
    this.editor.displayMode = previous.displayMode;
    this.editor.vocabulary = previous.vocabulary;
    this.editor.diagramBlocks = previous.diagramBlocks;
    this.editor.diagramResults = previous.diagramResults;
    this.editor.lastError = previous.lastError;
    this.editor.isEditable = previous.isEditable;
    this.editor.visibleGeneration = previous.visibleGeneration;
    this.editor.pendingRevision = previous.pendingRevision;
    this.editor.committedRevision = previous.committedRevision;
    this.editor.commitCount = previous.commitCount;
    this.installState(previous.state);
    if (previous.deferredDiagramRender) this.editor.scheduleLocalDiagramRender();
  }

  installState(state) {
    this.editor.viewport.discardPreparedViewport();
    this.editor.applyingNativeState = true;
    try {
      this.editor.view.setState(state);
    } finally {
      this.editor.applyingNativeState = false;
    }
    this.editor.refreshPreview();
  }

  finalizeAcknowledgedCommit() {
    if (this.installedDocument?.acknowledged) this.installedDocument = null;
  }
}
