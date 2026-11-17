import { Compartment, StateEffect } from "@codemirror/state";
import { EditorView } from "@codemirror/view";
import { TextLanguageRegistry } from "./TextLanguageRegistry.js";
import { textDocumentConfigurationMethods } from "./TextDocumentEditorConfiguration.js";
import { textDocumentEditingMethods } from "./TextDocumentEditingLifecycle.js";
import { exactText } from "./TextDocumentLineEndings.js";
import { emptyVocabulary } from "./TextDocumentEditorSupport.js";
import { textDocumentFormattingMethods } from "./TextDocumentFormatting.js";
import { textDocumentTransactionMethods } from "./TextDocumentTransactionLifecycle.js";
import { textDocumentViewportMethods } from "./TextDocumentViewportLifecycle.js";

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
  get source() {
    return exactText(this.view.state);
  }

  get isMarkdown() {
    return this.displayMode === "markdown" || (this.displayMode !== "source" && this.profile.kind === "markdown");
  }

  get engines() {
    return this.diagramBlocks.map((block) => {
      const prepared = this.diagramResults.get(`${block.from}:${block.to}`);
      return prepared?.result?.engine || (prepared?.failure ? "error" : "pending");
    });
  }
}

Object.defineProperties(TextDocumentEditor.prototype, {
  ...textDocumentConfigurationMethods,
  ...textDocumentTransactionMethods,
  ...textDocumentViewportMethods,
  ...textDocumentEditingMethods,
  ...textDocumentFormattingMethods,
});
