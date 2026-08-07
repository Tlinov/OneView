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
  searchKeymap,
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
    this.context = null;
    this.diagramBlocks = [];
    this.diagramResults = new Map();
    this.isEditable = false;
    this.applyingNativeState = false;
    this.suppressedNativeSource = null;
    this.pendingRevision = 0;
    this.committedRevision = 0;
    this.commitCount = 0;
    this.visibleGeneration = 0;
    this.localRenderToken = 0;
    this.lastError = null;
    this.standaloneMermaidSourceRevealed = false;
    this.view = new EditorView({
      parent,
      state: this.createState("", this.profile, [], false),
    });
  }

  async update(payload) {
    if (payload.revision <= this.committedRevision || payload.revision < this.pendingRevision) {
      return this.result("stale");
    }
    this.pendingRevision = payload.revision;
    const profile = validateProfile(payload.presentationProfile);
    const requestRevision = payload.revision;
    const languageExtension = await this.languageExtension(profile);
    if (requestRevision !== this.pendingRevision) return this.result("stale");

    const nextState = this.createState(payload.source, profile, languageExtension, this.isEditable);
    if (profile.kind === "markdown") {
      ensureSyntaxTree(nextState, nextState.doc.length, 250);
    }
    const blocks = mermaidBlocks(nextState, profile);
    const diagramResults = await this.renderDiagrams(blocks, requestRevision);
    if (requestRevision !== this.pendingRevision) return this.result("stale");

    const sameDocument = this.context?.documentID === payload.documentID;
    const sameSource = sameDocument
      && this.source === payload.source
      && profilesEqual(this.profile, profile);
    this.context = payload;
    this.profile = profile;
    this.standaloneMermaidSourceRevealed = false;
    this.diagramBlocks = blocks;
    this.diagramResults = diagramResults;
    this.lastError = firstDiagramError(diagramResults);
    if (!sameSource) {
      this.applyingNativeState = true;
      this.suppressedNativeSource = payload.source;
      this.view.setState(nextState);
      this.applyingNativeState = false;
      // The detached state is created before its asynchronous diagram results
      // become current. Rebuild both decoration fields synchronously after the
      // one visible EditorView adopts that state, before the browser can paint.
      this.refreshPreview();
      this.commitCount += 1;
      this.visibleGeneration += 1;
    } else {
      this.refreshPreview();
    }
    this.committedRevision = requestRevision;
    this.postVisibleDocument();
    return this.result("committed");
  }

  createState(source, profile, languageExtension, editable) {
    const lineSeparator = preferredLineSeparator(source);
    return EditorState.create({
      doc: source,
      selection: EditorSelection.cursor(0),
      extensions: [
        EditorState.lineSeparator.of(lineSeparator),
        EditorState.allowMultipleSelections.of(true),
        history(),
        drawSelection(),
        dropCursor(),
        highlightActiveLine(),
        syntaxHighlighting(defaultHighlightStyle, { fallback: true }),
        keymap.of([...defaultKeymap, ...historyKeymap, ...searchKeymap]),
        search({ top: true }),
        this.editableCompartment.of(EditorView.editable.of(editable)),
        this.readOnlyCompartment.of(EditorState.readOnly.of(!editable)),
        this.wrapCompartment.of(profileWrapsLines(profile) ? EditorView.lineWrapping : []),
        languageExtension,
        livePreviewExtension(this),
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

  async renderDiagrams(blocks, revision) {
    this.diagramRenderer.beginRevision(revision);
    const results = new Map();
    await Promise.all(blocks.map(async (block) => {
      const key = `${block.from}:${block.to}`;
      try {
        const result = await this.diagramRenderer.render(block.source, {
          revision,
          index: block.index,
          nonce: `${revision}-${block.index}`,
        });
        results.set(key, { result });
      } catch (error) {
        results.set(key, { error });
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
      const results = await this.renderDiagrams(blocks, revision);
      if (token !== this.localRenderToken || revision !== this.committedRevision) return;
      this.diagramBlocks = blocks;
      this.diagramResults = results;
      this.lastError = firstDiagramError(results);
      this.refreshPreview();
    }, 120);
  }

  handleClick(event, view) {
    const target = event.target instanceof Element
      ? event.target.closest(".imagen-reference[data-imagen-reference-kind]")
      : null;
    if (!target) return false;
    event.preventDefault();
    if (event.metaKey) {
      const from = Number(target.dataset.imagenSourceFrom);
      this.revealSource(Number.isFinite(from) ? from : view.posAtCoords({ x: event.clientX, y: event.clientY }));
    } else {
      this.activateReference({
        kind: target.dataset.imagenReferenceKind,
        value: target.dataset.imagenReferenceValue,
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
    for (const checkbox of this.parent.querySelectorAll(".imagen-task-checkbox")) {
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
    };
  }

  get source() {
    return this.view.state.sliceDoc(0, this.view.state.doc.length);
  }

  get engines() {
    return this.diagramBlocks.map((block) => {
      const prepared = this.diagramResults.get(`${block.from}:${block.to}`);
      return prepared?.result?.engine || (prepared?.error ? "error" : "pending");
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
    width: "var(--imagen-page-width, 100%)",
    maxWidth: "none",
    minHeight: "100%",
    margin: "0 auto",
    padding: [
      "clamp(72px, calc(var(--imagen-page-width, 680px) * 0.1556), 118px)",
      "clamp(24px, calc(var(--imagen-page-width, 680px) * 0.08), 72px)",
      "clamp(88px, calc(var(--imagen-page-width, 680px) * 0.1697), 112px)",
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
  ".imagen-heading": {
    color: "var(--ink)",
    fontWeight: "700",
    lineHeight: "1.2",
    letterSpacing: "-0.025em",
  },
  ".imagen-heading-1": { fontSize: "2.45rem", paddingTop: ".45em", paddingBottom: ".22em" },
  ".imagen-heading-2": { fontSize: "1.72rem", paddingTop: ".75em", paddingBottom: ".25em", borderBottom: "1px solid var(--line)" },
  ".imagen-heading-3": { fontSize: "1.3rem", paddingTop: ".6em" },
  ".imagen-heading-4, .imagen-heading-5, .imagen-heading-6": { fontSize: "1.08rem", paddingTop: ".45em" },
  ".imagen-strong": { fontWeight: "680" },
  ".imagen-emphasis": { fontStyle: "italic" },
  ".imagen-strikethrough": { textDecoration: "line-through" },
  ".imagen-inline-code": {
    fontFamily: "'SFMono-Regular', Menlo, monospace",
    fontSize: ".9em",
    backgroundColor: "var(--soft)",
    border: "1px solid var(--line)",
    borderRadius: "5px",
    padding: ".1em .28em",
  },
  ".imagen-blockquote": {
    color: "var(--muted)",
    borderLeft: "3px solid color-mix(in srgb, var(--accent), transparent 35%)",
    backgroundColor: "var(--soft)",
    paddingLeft: "1em",
  },
  ".imagen-list-line": { paddingLeft: ".25em" },
  ".imagen-code-line": {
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

function profileWrapsLines(profile) {
  return profile.kind !== "source" || profile.wrapsLines;
}

function profilesEqual(first, second) {
  return first.kind === second.kind
    && first.language === second.language
    && first.wrapsLines === second.wrapsLines;
}

function preferredLineSeparator(source) {
  const crlf = (source.match(/\r\n/gu) || []).length;
  const lf = (source.match(/(?<!\r)\n/gu) || []).length;
  return crlf > lf ? "\r\n" : "\n";
}

function firstDiagramError(results) {
  for (const prepared of results.values()) {
    if (prepared.error) return String(prepared.error?.message || prepared.error);
  }
  return null;
}
