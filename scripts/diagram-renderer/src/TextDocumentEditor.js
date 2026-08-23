import {
  defaultKeymap,
  history,
  historyKeymap,
  redo,
  undo,
} from "@codemirror/commands";
import { defaultHighlightStyle, ensureSyntaxTree, syntaxHighlighting } from "@codemirror/language";
import { markdown } from "@codemirror/lang-markdown";
import {
  Compartment,
  EditorSelection,
  EditorState,
  StateEffect,
} from "@codemirror/state";
import {
  findNext,
  findPrevious,
  search,
  SearchQuery,
  setSearchQuery,
} from "@codemirror/search";
import {
  drawSelection,
  dropCursor,
  EditorView,
  highlightActiveLine,
  keymap,
} from "@codemirror/view";
import { GFM } from "@lezer/markdown";
import { TextLanguageRegistry } from "./TextLanguageRegistry.js";
import { livePreviewExtension, mermaidBlocks } from "./TextDocumentLivePreview.js";

export class TextDocumentEditor {
  constructor({ parent, diagramRenderer, postMessage }) {
    this.parent = parent;
    this.diagramRenderer = diagramRenderer;
    this.postMessage = postMessage;
    this.languageRegistry = new TextLanguageRegistry();
    this.editableCompartment = new Compartment();
    this.readOnlyCompartment = new Compartment();
    this.wrapCompartment = new Compartment();
    this.refreshPreviewEffect = StateEffect.define();
    this.profile = { kind: "markdown" };
    this.vocabulary = emptyVocabulary;
    this.context = null;
    this.diagramBlocks = [];
    this.diagramResults = new Map();
    this.isEditable = false;
    this.applyingNativeState = false;
    this.suppressedNativeSource = null;
    this.pendingRevision = 0;
    this.committedRevision = 0;
    this.preparationRevision = 0;
    this.preparedDocument = null;
    this.installedDocument = null;
    this.commitCount = 0;
    this.visibleGeneration = 0;
    this.localRenderToken = 0;
    this.lastError = null;
    this.standaloneMermaidSourceRevealed = false;
    this.view = new EditorView({
      parent,
      state: this.createState("", this.profile, [], false, this.vocabulary),
    });
    this.preparedViewport = null;
    this.appliedViewportRevision = 0;
    this.cameraRemainder = { x: 0, y: 0 };
    this.initializeViewport();
  }

  async prepareDocument(payload) {
    this.finalizeAcknowledgedCommit();
    if (payload.revision < this.preparationRevision) {
      return this.result("stale");
    }
    this.preparationRevision = payload.revision;
    this.pendingRevision = Math.max(this.pendingRevision, payload.revision);
    const profile = validateProfile(payload.presentationProfile);
    const vocabulary = payload.vocabulary;
    const requestRevision = payload.revision;
    const languageExtension = await this.languageExtension(profile);
    if (requestRevision !== this.preparationRevision) return this.result("stale");

    const nextState = this.createState(
      payload.source,
      profile,
      languageExtension,
      false,
      vocabulary
    );
    if (profile.kind === "markdown") {
      ensureSyntaxTree(nextState, nextState.doc.length, 250);
    }
    const blocks = mermaidBlocks(nextState, profile);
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
    const installed = this.requireInstalled(revision);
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
      vocabulary: this.vocabulary,
      state: this.view.state,
      diagramBlocks: this.diagramBlocks,
      diagramResults: this.diagramResults,
      lastError: this.lastError,
      isEditable: this.isEditable,
      standaloneMermaidSourceRevealed: this.standaloneMermaidSourceRevealed,
      visibleGeneration: this.visibleGeneration,
      pendingRevision: this.pendingRevision,
      committedRevision: this.committedRevision,
      commitCount: this.commitCount,
    };
  }

  applyCandidate(candidate) {
    this.context = candidate.payload;
    this.profile = candidate.profile;
    this.vocabulary = candidate.vocabulary;
    this.standaloneMermaidSourceRevealed = false;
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
    this.vocabulary = previous.vocabulary;
    this.diagramBlocks = previous.diagramBlocks;
    this.diagramResults = previous.diagramResults;
    this.lastError = previous.lastError;
    this.isEditable = previous.isEditable;
    this.standaloneMermaidSourceRevealed = previous.standaloneMermaidSourceRevealed;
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
        keymap.of([...defaultKeymap, ...historyKeymap]),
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

  prepareViewport(rawPayload) {
    const payload = validateViewportPayload(rawPayload);
    if (payload.revision <= this.appliedViewportRevision) {
      return { status: "stale", ...this.viewportState() };
    }
    if (this.preparedViewport?.revision > payload.revision) {
      return { status: "stale", ...this.viewportState() };
    }
    this.discardPreparedViewport();

    const scroller = this.view.scrollDOM;
    const content = this.view.contentDOM;
    const scrollerRect = scroller.getBoundingClientRect();
    const contentRect = content.getBoundingClientRect();
    const visualViewport = globalThis.visualViewport;
    const viewportWidth = visualViewport?.width || scrollerRect.width;
    const viewportHeight = visualViewport?.height || scrollerRect.height;
    const contentLeft = contentRect.left - scrollerRect.left + scroller.scrollLeft;
    const contentTop = contentRect.top - scrollerRect.top + scroller.scrollTop;
    const prepared = {
      ...payload,
      contentX: scroller.scrollLeft + payload.anchorX * viewportWidth - contentLeft,
      contentY: scroller.scrollTop + payload.anchorY * viewportHeight - contentTop,
      started: false,
      measureCompleted: false,
      resolve: null,
      promise: null,
    };
    prepared.promise = new Promise((resolve) => { prepared.resolve = resolve; });
    this.preparedViewport = prepared;
    return { status: "prepared", ...this.viewportState() };
  }

  async commitViewport(revision) {
    if (!Number.isSafeInteger(revision) || revision <= 0) {
      throw new TypeError("Viewport revision must be a positive safe integer");
    }
    if (revision <= this.appliedViewportRevision) {
      return { status: "applied", ...this.viewportState() };
    }
    const prepared = this.preparedViewport;
    if (!prepared || prepared.revision !== revision) {
      return { status: "stale", ...this.viewportState() };
    }
    this.applyPreparedViewport(prepared);
    return prepared.promise;
  }

  viewportState() {
    const scroller = this.view.scrollDOM;
    const content = this.view.contentDOM;
    const visualViewport = globalThis.visualViewport;
    return {
      appliedRevision: this.appliedViewportRevision,
      preparedRevision: this.preparedViewport?.revision || 0,
      viewportWidth: scroller.clientWidth,
      viewportHeight: scroller.clientHeight,
      pageWidth: content.offsetWidth,
      scrollLeft: scroller.scrollLeft,
      scrollTop: scroller.scrollTop,
      scrollWidth: scroller.scrollWidth,
      scrollHeight: scroller.scrollHeight,
      visualWidth: visualViewport?.width || this.parent.clientWidth,
      visualHeight: visualViewport?.height || this.parent.clientHeight,
      scrollRemainderX: this.cameraRemainder.x,
      scrollRemainderY: this.cameraRemainder.y,
    };
  }

  initializeViewport() {
    const width = Math.max(1, globalThis.visualViewport?.width || this.parent.clientWidth || 1);
    const height = Math.max(1, globalThis.visualViewport?.height || this.parent.clientHeight || 1);
    document.documentElement.style.setProperty("--oneview-page-width", `${width}px`);
    this.setViewportSurfaceSize(width, height);
  }

  applyPreparedViewport(prepared) {
    if (prepared.started || this.preparedViewport !== prepared) return;
    prepared.started = true;
    const root = document.documentElement;
    root.style.setProperty("--oneview-page-width", `${prepared.pageWidth}px`);
    root.classList.toggle("oneview-compact-page", prepared.pageWidth <= 620);
    this.setViewportSurfaceSize(prepared.viewportWidth, prepared.viewportHeight);
    if (prepared.resetsCamera) this.setCameraRemainder(0, 0);

    const measureRequest = {
      read: () => {
        const scroller = this.view.scrollDOM;
        const content = this.view.contentDOM;
        const scrollerRect = scroller.getBoundingClientRect();
        const contentRect = content.getBoundingClientRect();
        const contentLeft = contentRect.left - scrollerRect.left + scroller.scrollLeft;
        const contentTop = contentRect.top - scrollerRect.top + scroller.scrollTop;
        if (prepared.resetsCamera) {
          return {
            left: contentLeft + content.offsetWidth / 2 - scrollerRect.width / 2,
            top: prepared.restoredScrollTop || 0,
          };
        }
        return {
          left: contentLeft + prepared.contentX - prepared.anchorX * prepared.viewportWidth,
          top: contentTop + prepared.contentY - prepared.anchorY * prepared.viewportHeight,
        };
      },
      write: ({ left, top }) => {
        if (this.preparedViewport !== prepared) return;
        prepared.measureCompleted = true;
        const scroller = this.view.scrollDOM;
        scroller.scrollLeft = clamp(left, 0, Math.max(0, scroller.scrollWidth - scroller.clientWidth));
        scroller.scrollTop = clamp(top, 0, Math.max(0, scroller.scrollHeight - scroller.clientHeight));
        setTimeout(() => {
          if (this.preparedViewport !== prepared) return;
          if (!prepared.resetsCamera) this.correctViewportCamera(prepared);
          this.appliedViewportRevision = prepared.revision;
          this.preparedViewport = null;
          prepared.resolve({ status: "applied", ...this.viewportState() });
        }, 0);
      },
    };
    this.scheduleViewportMeasure(prepared, measureRequest);
  }

  setViewportSurfaceSize(width, height) {
    this.parent.style.width = `${width}px`;
    this.parent.style.height = `${height}px`;
  }

  scheduleViewportMeasure(prepared, measureRequest, attempt = 0) {
    if (this.preparedViewport !== prepared) return;
    this.view.requestMeasure(measureRequest);
    this.view.elementAtHeight(0);
    queueMicrotask(() => {
      if (this.preparedViewport !== prepared || prepared.measureCompleted) return;
      if (attempt < 7) {
        this.scheduleViewportMeasure(prepared, measureRequest, attempt + 1);
        return;
      }
      this.preparedViewport = null;
      prepared.resolve({ status: "failed", ...this.viewportState() });
    });
  }

  correctViewportCamera(prepared) {
    const scroller = this.view.scrollDOM;
    for (let pass = 0; pass < 2; pass += 1) {
      const scrollerRect = scroller.getBoundingClientRect();
      const contentRect = this.view.contentDOM.getBoundingClientRect();
      const correctionX = contentRect.left - scrollerRect.left + prepared.contentX
        - prepared.anchorX * prepared.viewportWidth;
      const correctionY = contentRect.top - scrollerRect.top + prepared.contentY
        - prepared.anchorY * prepared.viewportHeight;
      scroller.scrollLeft = clamp(
        scroller.scrollLeft + correctionX,
        0,
        Math.max(0, scroller.scrollWidth - scroller.clientWidth),
      );
      scroller.scrollTop = clamp(
        scroller.scrollTop + correctionY,
        0,
        Math.max(0, scroller.scrollHeight - scroller.clientHeight),
      );
    }
    const scrollerRect = scroller.getBoundingClientRect();
    const contentRect = this.view.contentDOM.getBoundingClientRect();
    const remainderX = contentRect.left - scrollerRect.left + prepared.contentX
      - prepared.anchorX * prepared.viewportWidth;
    const remainderY = contentRect.top - scrollerRect.top + prepared.contentY
      - prepared.anchorY * prepared.viewportHeight;
    const candidateX = this.cameraRemainder.x - remainderX;
    const candidateY = this.cameraRemainder.y - remainderY;
    const previousScrollLeft = scroller.scrollLeft;
    const previousScrollTop = scroller.scrollTop;
    scroller.scrollLeft = clamp(
      previousScrollLeft - Math.round(candidateX),
      0,
      Math.max(0, scroller.scrollWidth - scroller.clientWidth),
    );
    scroller.scrollTop = clamp(
      previousScrollTop - Math.round(candidateY),
      0,
      Math.max(0, scroller.scrollHeight - scroller.clientHeight),
    );
    this.setCameraRemainder(
      candidateX + scroller.scrollLeft - previousScrollLeft,
      candidateY + scroller.scrollTop - previousScrollTop,
    );
  }

  setCameraRemainder(x, y) {
    this.cameraRemainder = {
      x: Number.isFinite(x) ? x : 0,
      y: Number.isFinite(y) ? y : 0,
    };
    this.view.dom.style.setProperty("--oneview-camera-x", `${this.cameraRemainder.x}px`);
    this.view.dom.style.setProperty("--oneview-camera-y", `${this.cameraRemainder.y}px`);
  }

  discardPreparedViewport() {
    const prepared = this.preparedViewport;
    if (!prepared) return;
    this.preparedViewport = null;
    prepared.resolve({ status: "stale", ...this.viewportState() });
  }

  async languageExtension(profile) {
    if (profile.kind === "markdown") return markdown({ extensions: [GFM] });
    if (profile.kind !== "source") return [];
    return this.languageRegistry.extension(profile.language);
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
    if (this.suppressedNativeSource !== null) {
      const nativeSource = this.suppressedNativeSource;
      this.suppressedNativeSource = null;
      if (nativeSource === this.source) return;
    }
    this.pendingRevision = Math.max(this.pendingRevision, this.committedRevision) + 1;
    this.committedRevision = this.pendingRevision;
    this.diagramRenderer.beginRevision(this.committedRevision);
    this.postMessage({
      kind: "sourceChanged",
      documentID: this.context.documentID,
      revision: this.committedRevision,
      source: this.source,
      ...this.visibleState(),
    });
    this.scheduleLocalDiagramRender();
  }

  scheduleLocalDiagramRender() {
    const token = ++this.localRenderToken;
    const revision = this.committedRevision;
    setTimeout(async () => {
      if (token !== this.localRenderToken || revision !== this.committedRevision) return;
      if (this.profile.kind === "markdown") {
        ensureSyntaxTree(this.view.state, this.view.state.doc.length, 100);
      }
      const blocks = mermaidBlocks(this.view.state, this.profile);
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
    if (this.profile.kind === "mermaid") this.standaloneMermaidSourceRevealed = true;
    const head = Math.max(0, Math.min(Number(position) || 0, this.view.state.doc.length));
    this.view.focus();
    this.view.dispatch({
      selection: EditorSelection.cursor(head),
      effects: [
        EditorView.scrollIntoView(head, { y: "center" }),
        this.refreshPreviewEffect.of(null),
      ],
    });
  }

  refreshPreviewForFocusChange() {
    queueMicrotask(() => this.refreshPreview());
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
    this.view.dispatch({ selection: EditorSelection.range(0, this.view.state.doc.length) });
    this.view.focus();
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
    this.view.dispatch({ effects: this.refreshPreviewEffect.of(null) });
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

  get source() {
    return this.view.state.sliceDoc(0, this.view.state.doc.length);
  }

  get engines() {
    return this.diagramBlocks.map((block) => {
      const prepared = this.diagramResults.get(`${block.from}:${block.to}`);
      return prepared?.result?.engine || (prepared?.failure ? "error" : "pending");
    });
  }
}

const editorTheme = EditorView.theme({
  "&": {
    height: "100%",
    color: "var(--ink)",
    backgroundColor: "transparent",
    fontSize: "16px",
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
      "clamp(72px, calc(var(--oneview-page-width, 680px) * 0.1556), 118px)",
      "clamp(24px, calc(var(--oneview-page-width, 680px) * 0.08), 72px)",
      "clamp(88px, calc(var(--oneview-page-width, 680px) * 0.1697), 112px)",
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
  ".oneview-heading-1": { fontSize: "2.45rem", paddingTop: ".45em", paddingBottom: ".22em" },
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

function validateProfile(profile) {
  if (!profile || typeof profile !== "object") throw new TypeError("Document presentation profile is required");
  if (profile.kind === "markdown" || profile.kind === "mermaid") return { kind: profile.kind };
  if (profile.kind === "source" && typeof profile.language === "string") {
    return {
      kind: "source",
      language: profile.language,
      wrapsLines: profile.wrapsLines === true || profile.wrapsLines === "true",
    };
  }
  throw new TypeError("Document presentation profile is invalid");
}

function validateViewportPayload(payload) {
  if (!payload || payload.version !== 6) {
    throw new TypeError("Unsupported viewport protocol version");
  }
  const numbers = [
    payload.revision,
    payload.pageWidth,
    payload.viewportWidth,
    payload.viewportHeight,
    payload.anchorX,
    payload.anchorY,
  ];
  if (!Number.isSafeInteger(payload.revision) || payload.revision <= 0
      || numbers.slice(1).some((value) => !Number.isFinite(value))
      || payload.pageWidth <= 0 || payload.viewportWidth <= 0 || payload.viewportHeight <= 0
      || payload.anchorX < 0 || payload.anchorX > 1
      || payload.anchorY < 0 || payload.anchorY > 1
      || (payload.restoredScrollTop !== undefined
          && (!Number.isFinite(payload.restoredScrollTop) || payload.restoredScrollTop < 0))) {
    throw new TypeError("Viewport payload is invalid");
  }
  return {
    revision: payload.revision,
    pageWidth: payload.pageWidth,
    viewportWidth: payload.viewportWidth,
    viewportHeight: payload.viewportHeight,
    anchorX: payload.anchorX,
    anchorY: payload.anchorY,
    resetsCamera: payload.resetsCamera === true,
    restoredScrollTop: payload.restoredScrollTop,
  };
}

function clamp(value, minimum, maximum) {
  return Math.min(Math.max(Number.isFinite(value) ? value : minimum, minimum), maximum);
}

function profileWrapsLines(profile) {
  return profile.kind !== "source" || profile.wrapsLines;
}

function bridgeError(code, message) {
  const error = new Error(message);
  error.code = code;
  return error;
}

function preferredLineSeparator(source) {
  const crlf = (source.match(/\r\n/gu) || []).length;
  const lf = (source.match(/(?<!\r)\n/gu) || []).length;
  return crlf > lf ? "\r\n" : "\n";
}

function firstDiagramFailureCode(results) {
  for (const prepared of results.values()) {
    if (prepared.failure) return prepared.failure.diagnosticCodes[0];
  }
  return null;
}

const emptyVocabulary = Object.freeze({
  version: 1,
  taskMarkComplete: "",
  taskMarkIncomplete: "",
  imageUnavailable: "",
  diagramFailureTitle: "",
  diagramFailureMessage: "",
  diagramOpenSource: "",
  diagramShowSource: "",
  diagramTitle: "",
  diagramDescriptionBeautiful: "",
  diagramDescriptionOfficial: "",
  codeMirrorPhrases: Object.freeze({}),
});
