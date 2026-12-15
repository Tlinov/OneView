import { ensureSyntaxTree } from "@codemirror/language";
import { mermaidBlocks } from "./TextDocumentLivePreview.js";
import { ensureMathEngine } from "./TextDocumentMath.js";
import { bridgeError, firstDiagramFailureCode, readsLatex, readsMarkdown, validateProfile } from "./TextDocumentEditorSupport.js";

class TextDocumentTransactionMethods {
  async prepareDocument(payload) {
    this.finalizeAcknowledgedCommit();
    if (payload.revision < this.preparationRevision) {
      return this.result("stale");
    }
    this.preparationRevision = payload.revision;
    this.pendingRevision = Math.max(this.pendingRevision, payload.revision);
    const profile = validateProfile(payload.presentationProfile);
    const mode = payload.viewMode;
    const vocabulary = payload.vocabulary;
    const requestRevision = payload.revision;
    const languageExtension = await this.languageExtension(profile, mode);
    if (requestRevision !== this.preparationRevision) return this.result("stale");
    if (mode !== "source" && (readsMarkdown(profile) || readsLatex(profile))) {
      await ensureMathEngine(payload.source);
      if (requestRevision !== this.preparationRevision) return this.result("stale");
    }

    const nextState = this.createState(
      payload.source,
      profile,
      languageExtension,
      false,
      vocabulary,
      mode
    );
    if (mode === "automatic" && readsMarkdown(profile)) {
      ensureSyntaxTree(nextState, nextState.doc.length, 250);
    }
    const blocks = mode === "source" ? [] : mermaidBlocks(nextState, readsMarkdown(profile) ? { kind: "markdown" } : profile);
    const diagramResults = await this.renderDiagrams(blocks, requestRevision, vocabulary);
    if (requestRevision !== this.preparationRevision) return this.result("stale");

    this.preparedDocument = {
      payload,
      profile,
      vocabulary,
      state: nextState,
      blocks,
      diagramResults,
      lastError: firstDiagramFailureCode(diagramResults),
    };
    return this.result("prepared");
  }

  async installPreparedDocument(revision) {
    const candidate = this.preparedDocument;
    if (!candidate || candidate.payload.revision !== revision) {
      throw bridgeError("candidate_missing", "Prepared document is unavailable");
    }
    if (this.installedDocument?.candidate === candidate) return this.result("installed");
    if (this.installedDocument) {
      throw bridgeError("install_in_progress", "Another document is already installed");
    }
    this.installedDocument = {
      candidate,
      previous: this.capturePresentation(),
      acknowledged: false,
    };
    this.preparedDocument = null;
    this.applyCandidate(candidate);
    await this.waitForInstalledFrame(revision);
    return this.result("installed");
  }

  acknowledgeCommit(revision) {
    const installed = this.requireInstalled(revision);
    if (installed.acknowledged) return this.result("committed");
    this.committedRevision = Math.max(this.committedRevision, revision);
    this.pendingRevision = this.committedRevision;
    this.commitCount += 1;
    installed.acknowledged = true;
    this.setEditingEnabled(installed.candidate.payload.isEditable === true);
    this.postVisibleDocument();
    return this.result("committed");
  }

  finalizeCommit(revision) {
    const installed = this.installedDocument;
    if (!installed) {
      if (revision === this.committedRevision) return this.result("finalized");
      throw bridgeError("install_missing", "Installed document is unavailable");
    }
    if (installed.candidate.payload.revision !== revision) {
      throw bridgeError("install_missing", "Installed document is unavailable");
    }
    if (!installed.acknowledged) {
      throw bridgeError("commit_unacknowledged", "Installed document has no commit receipt");
    }
    this.installedDocument = null;
    return this.result("finalized");
  }

  async rollbackCommit(revision) {
    const installed = this.requireInstalled(revision);
    this.restorePresentation(installed.previous);
    this.installedDocument = null;
    this.preparationRevision = Math.max(this.preparationRevision, revision + 1);
    this.pendingRevision = this.committedRevision;
    await this.waitForVisibleFrame();
    this.postVisibleDocument();
    return this.result("rolledBack");
  }

  async discardPreparedDocument(revision) {
    if (this.installedDocument?.candidate.payload.revision === revision) {
      const installed = this.installedDocument;
      this.restorePresentation(installed.previous);
      this.installedDocument = null;
      this.preparationRevision = Math.max(this.preparationRevision, revision + 1);
      this.pendingRevision = this.committedRevision;
      await this.waitForVisibleFrame();
      this.postVisibleDocument();
      return this.result("rolledBack");
    }
    if (this.preparedDocument?.payload.revision === revision) {
      this.preparedDocument = null;
    }
    // Invalidating the preparation high-water mark also catches a document
    // that is still awaiting syntax or diagram work. Its late continuation
    // observes a different revision and can no longer populate the prepared
    // slot after native cancellation has completed.
    this.preparationRevision = Math.max(this.preparationRevision, revision + 1);
    this.pendingRevision = this.committedRevision;
    return this.result("discarded");
  }

  requireInstalled(revision) {
    const installed = this.installedDocument;
    if (!installed || installed.candidate.payload.revision !== revision) {
      throw bridgeError("install_missing", "Installed document is unavailable");
    }
    return installed;
  }

  async waitForInstalledFrame(revision) {
    await this.waitForVisibleFrame();
    if (this.installedDocument?.candidate.payload.revision !== revision) {
      throw bridgeError("installed_revision_changed", "Installed document changed before its frame");
    }
  }

  async waitForVisibleFrame() {
    await new Promise((resolve) => {
      let completed = false;
      const finish = () => {
        if (completed) return;
        completed = true;
        resolve();
      };
      const frame = requestAnimationFrame(finish);
      setTimeout(() => {
        cancelAnimationFrame(frame);
        finish();
      }, 50);
    });
  }

  capturePresentation() {
    return {
      context: this.context,
      profile: this.profile,
      displayMode: this.displayMode,
      vocabulary: this.vocabulary,
      state: this.view.state,
      diagramBlocks: this.diagramBlocks,
      diagramResults: this.diagramResults,
      lastError: this.lastError,
      isEditable: this.isEditable,
      visibleGeneration: this.visibleGeneration,
      pendingRevision: this.pendingRevision,
      committedRevision: this.committedRevision,
      commitCount: this.commitCount,
    };
  }

  applyCandidate(candidate) {
    if (this.context?.documentID !== candidate.payload.documentID) this.view.contentDOM.blur();
    this.context = candidate.payload;
    this.profile = candidate.profile;
    this.displayMode = candidate.payload.viewMode;
    this.vocabulary = candidate.vocabulary;
    this.diagramBlocks = candidate.blocks;
    this.diagramResults = candidate.diagramResults;
    this.lastError = candidate.lastError;
    this.isEditable = false;
    this.applyingNativeState = true;
    this.suppressedNativeSource = candidate.payload.source;
    this.view.setState(candidate.state);
    this.applyingNativeState = false;
    this.refreshPreview();
    this.visibleGeneration += 1;
  }

  restorePresentation(previous) {
    this.context = previous.context;
    this.profile = previous.profile;
    this.displayMode = previous.displayMode;
    this.vocabulary = previous.vocabulary;
    this.diagramBlocks = previous.diagramBlocks;
    this.diagramResults = previous.diagramResults;
    this.lastError = previous.lastError;
    this.isEditable = previous.isEditable;
    this.visibleGeneration = previous.visibleGeneration;
    this.pendingRevision = previous.pendingRevision;
    this.committedRevision = previous.committedRevision;
    this.commitCount = previous.commitCount;
    this.applyingNativeState = true;
    this.suppressedNativeSource = previous.context?.source || "";
    this.view.setState(previous.state);
    this.applyingNativeState = false;
    this.refreshPreview();
  }

  finalizeAcknowledgedCommit() {
    if (this.installedDocument?.acknowledged) this.installedDocument = null;
  }

}

export const textDocumentTransactionMethods = extensionMethods(TextDocumentTransactionMethods);

function extensionMethods(type) {
  const descriptors = Object.getOwnPropertyDescriptors(type.prototype);
  delete descriptors.constructor;
  return descriptors;
}
