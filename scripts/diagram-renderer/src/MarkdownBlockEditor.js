import { compactRenderedReferences } from "./MarkdownReferencePresentation.js";
import { MarkdownLiveEditorLoader } from "./MarkdownLiveEditorLoader.js";

export class MarkdownBlockEditor {
  constructor({
    root,
    marked,
    sanitize,
    onSourceChange,
    onFinish,
    onReferenceAction,
    onEditorError,
    liveEditorURL,
  }) {
    this.root = root;
    this.marked = marked;
    this.sanitize = sanitize;
    this.onSourceChange = onSourceChange;
    this.onFinish = onFinish;
    this.onReferenceAction = onReferenceAction;
    this.onEditorError = onEditorError;
    this.liveEditorLoader = new MarkdownLiveEditorLoader(liveEditorURL);
    this.blocks = [];
    this.source = "";
    this.active = null;
    this.referenceSource = "";
    this.lineSeparator = "\n";
    this.renderContext = null;
    this.isEditable = true;
    this.editingProfile = { kind: "markdown" };
    this.beginRequest = 0;
    this.root.addEventListener("click", (event) => this.handleClick(event));
  }

  buildDocument(source, renderContext = this.renderContext) {
    const template = document.createElement("template");
    const { blocks, referenceSource, lineSeparator } = this.markdownBlocks(source);
    for (const [index, block] of blocks.entries()) {
      const section = document.createElement("section");
      section.className = "imagen-block";
      section.dataset.blockIndex = String(index);
      section.dataset.blockType = block.type;
      section.innerHTML = this.marked.parse(
        this.renderSource(block.source, referenceSource),
        { gfm: true, breaks: false }
      );
      if (!section.hasChildNodes()) section.hidden = true;
      template.content.append(section);
    }
    this.sanitize(template.content, renderContext);
    compactRenderedReferences(template.content);
    return { template, blocks, referenceSource, lineSeparator, renderContext };
  }

  acceptDocument(
    source,
    blocks,
    editingProfile = { kind: "markdown" },
    referenceSource = "",
    lineSeparator = "\n",
    renderContext = null
  ) {
    this.beginRequest += 1;
    this.destroyActive({ render: false });
    this.source = source;
    this.blocks = blocks;
    this.referenceSource = referenceSource;
    this.lineSeparator = lineSeparator;
    this.renderContext = renderContext;
    this.editingProfile = editingProfile;
  }

  prewarm() {
    if (!this.isEditable) return;
    this.liveEditorLoader.load().catch(() => {});
  }

  async begin(blockIndex, selectionOffset = null, point = null) {
    const request = ++this.beginRequest;
    if (!this.isEditable) return { status: "disabled", blockIndex };
    if (!Number.isSafeInteger(blockIndex) || blockIndex < 0 || blockIndex >= this.blocks.length) {
      return { status: "missing", blockIndex };
    }
    if (this.active?.blockIndex === blockIndex) {
      this.active.editor.focus(selectionOffset, point);
      return this.inspect();
    }
    if (this.active && this.requiresDetachedCommit(this.active.blockIndex)) {
      await this.finish();
      if (this.active) return this.inspect();
      return this.begin(blockIndex, selectionOffset, point);
    }

    const MarkdownLiveEditor = await this.liveEditorLoader.load();
    if (request !== this.beginRequest || !this.isEditable) {
      return { status: "stale", blockIndex };
    }
    this.destroyActive({ render: true });

    const block = this.blockElement(blockIndex);
    if (!block) return { status: "missing", blockIndex };
    const editableBlock = this.editableBlock(blockIndex);
    const documentScope = this.documentScope(blockIndex, editableBlock);
    const blockSource = this.blocks[blockIndex].source;
    const blockType = this.blockType(blockSource);
    const headingLevel = this.headingLevel(blockSource);
    const followingBlock = this.followingVisibleBlock(block);
    let editor;
    editor = new MarkdownLiveEditor({
      block,
      source: editableBlock.source,
      blockType,
      headingLevel,
      ownsBlankLine: editableBlock.ownsBlankLine,
      documentBefore: documentScope.before,
      documentAfter: documentScope.after,
      lineSeparator: this.lineSeparator,
      referenceSource: this.referenceSource,
      selectionOffset,
      point,
      onChange: (source) => {
        if (this.active?.editor === editor) this.handleInput(source);
      },
      onDocumentChange: (source) => {
        if (this.active?.editor === editor) this.handleDocumentInput(source);
      },
      onBlur: () => {
        if (this.active?.editor === editor) this.finish().catch(() => {});
      },
      onReferenceAction: this.onReferenceAction,
    });
    if (editableBlock.ownsBlankLine) followingBlock?.classList.add("is-after-live-blank-line");
    block.classList.add("is-editing");
    this.active = {
      blockIndex,
      block,
      editor,
      envelope: editableBlock.envelope,
      separatorRemainder: editableBlock.separatorRemainder,
      followingBlock,
      finishPromise: null,
      scopeBefore: documentScope.before,
      scopeAfterBlocks: documentScope.afterBlocks,
    };
    this.style(editor, blockSource);
    return this.inspect();
  }

  replaceActiveSource(source) {
    if (!this.active || typeof source !== "string") return this.inspect();
    const separator = this.editableSeparator(this.blocks[this.active.blockIndex].separator).source;
    this.active.editor.replaceSource(source + separator);
    return this.inspect();
  }

  selectAll() {
    return this.active?.editor.selectDocument() ?? false;
  }

  finish() {
    if (!this.active) return Promise.resolve({ status: "idle" });
    if (this.active.finishPromise) return this.active.finishPromise;
    const active = this.active;
    active.finishPromise = this.onFinish(this.source).finally(() => {
      if (this.active === active) active.finishPromise = null;
    });
    return active.finishPromise;
  }

  setEditable(isEditable) {
    const nextValue = Boolean(isEditable);
    if (nextValue === this.isEditable) return this.inspect();
    this.isEditable = nextValue;
    if (!nextValue) {
      this.beginRequest += 1;
      this.destroyActive({ render: true });
    }
    return this.inspect();
  }

  async revealDiagramSource(
    diagramIndex,
    rejectedSource,
    editingProfile = this.editingProfile,
    renderContext = this.renderContext
  ) {
    if (typeof rejectedSource === "string") {
      if (this.isEditable) {
        const request = ++this.beginRequest;
        await this.liveEditorLoader.load();
        if (request !== this.beginRequest || !this.isEditable) {
          return { status: "stale", blockIndex: diagramIndex };
        }
      }

      const documentBuild = this.buildDocument(rejectedSource, renderContext);
      this.root.replaceChildren(documentBuild.template.content);
      this.acceptDocument(
        rejectedSource,
        documentBuild.blocks,
        editingProfile,
        documentBuild.referenceSource,
        documentBuild.lineSeparator,
        documentBuild.renderContext
      );
      const mermaidBlocks = this.blocks
        .map((block, index) => ({ block, index }))
        .filter(({ block }) => {
          const token = this.marked.lexer(block.source, { gfm: true })[0];
          return token?.type === "code" && token.lang === "mermaid";
        });
      return this.begin(mermaidBlocks[diagramIndex]?.index ?? 0);
    }

    const diagram = this.root.querySelector(`.imagen-diagram[data-block-index="${diagramIndex}"]`);
    const documentBlock = diagram?.closest(".imagen-block");
    return documentBlock
      ? this.begin(Number(documentBlock.dataset.blockIndex))
      : { status: "missing", blockIndex: diagramIndex };
  }

  inspect() {
    const state = this.active
      ? {
          status: "editing",
          mode: "live",
          blockIndex: this.active.blockIndex,
          source: this.active.editor.source,
          blockType: this.active.editor.element.dataset.blockType,
          headingLevel: Number(this.active.editor.element.dataset.headingLevel) || null,
        }
      : {
          status: "idle",
          mode: null,
          blockIndex: null,
          source: null,
          blockType: null,
          headingLevel: null,
        };
    return {
      ...state,
      isEditable: this.isEditable,
      asset: this.liveEditorLoader.inspect(),
    };
  }

  markdownBlocks(source) {
    const tokens = this.marked.lexer(source, { gfm: true });
    const lexicalSource = this.lexicalSourceMap(source);
    const lineSeparator = source.includes("\r\n") ? "\r\n" : "\n";
    const blocks = [];
    const references = [];
    let cursor = 0;
    let lexicalCursor = 0;
    const absorbUnlexedSource = (unlexed) => {
      if (!unlexed) return;
      if (/\S/u.test(unlexed)) references.push(unlexed);
      if (blocks.length > 0) blocks[blocks.length - 1].separator += unlexed;
      else blocks.push({ source: unlexed, separator: "", type: "source" });
    };
    for (const token of tokens) {
      const tokenSource = token.raw || "";
      const lexicalStart = lexicalSource.text.indexOf(tokenSource, lexicalCursor);
      if (lexicalStart < 0) return this.unsplitDocument(source, tokens, lineSeparator);
      const lexicalEnd = lexicalStart + tokenSource.length;
      const start = lexicalSource.offsets[lexicalStart];
      const end = lexicalSource.offsets[lexicalEnd];
      const raw = source.slice(start, end);
      absorbUnlexedSource(source.slice(cursor, start));
      if (token.type === "space" && blocks.length > 0) {
        blocks[blocks.length - 1].separator += raw;
      } else {
        const match = raw.match(/(?:\r?\n)+$/u);
        const separator = match?.[0] || "";
        blocks.push({
          source: separator ? raw.slice(0, -separator.length) : raw,
          separator,
          type: this.tokenBlockType(token),
        });
      }
      cursor = end;
      lexicalCursor = lexicalEnd;
    }
    absorbUnlexedSource(source.slice(cursor));
    if (blocks.length === 0) blocks.push({ source, separator: "", type: "paragraph" });
    const consumed = blocks.map((block) => block.source + block.separator).join("");
    if (consumed !== source) return this.unsplitDocument(source, tokens, lineSeparator);
    return { blocks, referenceSource: references.join("\n"), lineSeparator };
  }

  unsplitDocument(source, tokens, lineSeparator) {
    return {
      blocks: [{ source, separator: "", type: this.tokenBlockType(tokens[0]) }],
      referenceSource: "",
      lineSeparator,
    };
  }

  lexicalSourceMap(source) {
    let text = "";
    const offsets = [0];
    for (let index = 0; index < source.length;) {
      if (source[index] === "\r") {
        index += source[index + 1] === "\n" ? 2 : 1;
        text += "\n";
      } else {
        text += source[index];
        index += 1;
      }
      offsets.push(index);
    }
    return { text, offsets };
  }

  handleClick(event) {
    const target = event.target instanceof Element ? event.target : null;
    if (event.button !== 0 || event.defaultPrevented || target?.closest("button")) {
      return;
    }
    const reference = target?.closest("a");
    const selection = globalThis.getSelection();
    if (selection && !selection.isCollapsed) {
      if (reference) event.preventDefault();
      return;
    }
    const href = reference?.getAttribute("href") ?? "";
    if (reference && href.startsWith("#") && !event.metaKey) return;
    if (reference && href && !href.startsWith("#")) {
      event.preventDefault();
      if (!event.metaKey) {
        const path = reference.dataset.imagenPath;
        this.onReferenceAction(path
          ? { kind: "path", value: path }
          : { kind: "url", value: reference.href });
        return;
      }
    }
    if (!this.isEditable) return;
    const directBlock = target?.closest(".imagen-block");
    const block = directBlock ?? this.separatorBlockAt(event.clientY);
    if (!block) return;
    const blockIndex = Number(block.dataset.blockIndex);
    const point = { x: event.clientX, y: event.clientY };
    if (this.active?.blockIndex === blockIndex) {
      if (!directBlock) {
        event.preventDefault();
        this.active.editor.focus(null, point);
      }
      return;
    }
    event.preventDefault();
    this.begin(blockIndex, null, point)
      .catch((error) => this.onEditorError(error, blockIndex));
  }

  separatorBlockAt(clientY) {
    const elements = [...this.root.querySelectorAll(":scope > .imagen-block:not([hidden])")];
    for (let index = 0; index < elements.length - 1; index += 1) {
      const blockIndex = Number(elements[index].dataset.blockIndex);
      if (!this.editableSeparator(this.blocks[blockIndex]?.separator ?? "").hasBlankLine) continue;
      const current = elements[index].getBoundingClientRect();
      const next = elements[index + 1].getBoundingClientRect();
      if (clientY >= current.bottom && clientY <= next.top) return elements[index];
    }
    return null;
  }

  followingVisibleBlock(block) {
    for (let candidate = block.nextElementSibling; candidate; candidate = candidate.nextElementSibling) {
      if (candidate.matches(".imagen-block:not([hidden])")) return candidate;
    }
    return null;
  }

  handleInput(editorSource) {
    if (!this.active) return;
    const {
      blockIndex, editor, envelope, separatorRemainder, scopeBefore, scopeAfterBlocks,
    } = this.active;
    const edited = this.splitTrailingSeparator(editorSource);
    const documentSource = envelope
      ? envelope.prefix + edited.source + envelope.suffix
      : edited.source;
    this.blocks[blockIndex].source = documentSource;
    this.blocks[blockIndex].separator = edited.separator + separatorRemainder;
    this.blocks[blockIndex].type = this.liveBlockType(documentSource);
    this.source = scopeBefore
      + documentSource + edited.separator + separatorRemainder
      + scopeAfterBlocks;
    this.style(editor, documentSource);
    this.onSourceChange(this.source);
  }

  handleDocumentInput(source) {
    if (!this.active) return;
    this.source = source;
    this.style(this.active.editor, source);
    this.onSourceChange(source);
  }

  style(editor, documentSource) {
    editor.setPresentation(this.liveBlockType(documentSource), this.headingLevel(documentSource));
  }

  /// Живой тип блока для стилей ввода: префикс первой строки без полного
  /// лексера — точный тип пересчитывается при принятии документа.
  liveBlockType(source) {
    const first = source.trimStart();
    if (/^#{1,6}(?:\s|$)/u.test(first)) return "heading";
    if (/^(?:```|~~~)/u.test(first)) return "code";
    if (/^>/u.test(first)) return "blockquote";
    if (/^(?:[-*+]\s|\d+[.)]\s)/u.test(first)) return "list";
    return "paragraph";
  }

  blockType(source) {
    return this.tokenBlockType(this.marked.lexer(source, { gfm: true })[0]);
  }

  tokenBlockType(token) {
    if (token?.type === "paragraph" && token.tokens?.some((child) => child.type === "html")) {
      return "html";
    }
    return token?.type || "paragraph";
  }

  headingLevel(source) {
    const heading = /^(#{1,6})(?:\s|$)/u.exec(source);
    return heading ? heading[1].length : null;
  }

  requiresDetachedCommit(blockIndex) {
    return !["paragraph", "heading", "list", "blockquote"].includes(this.blocks[blockIndex]?.type);
  }

  editableBlock(blockIndex) {
    const block = this.blocks[blockIndex];
    const source = block.source;
    const separator = this.editableSeparator(block.separator);
    const profile = this.editingProfile;
    if (
      this.blocks.length === 1
      && profile?.kind === "standaloneMermaid"
      && source.startsWith(profile.documentPrefix)
      && source.endsWith(profile.documentSuffix)
    ) {
      return {
        source: source.slice(profile.documentPrefix.length, -profile.documentSuffix.length)
          + separator.source,
        envelope: { prefix: profile.documentPrefix, suffix: profile.documentSuffix },
        ownsBlankLine: separator.hasBlankLine,
        separatorRemainder: separator.remainder,
      };
    }
    return {
      source: source + separator.source,
      envelope: null,
      ownsBlankLine: separator.hasBlankLine,
      separatorRemainder: separator.remainder,
    };
  }

  documentScope(blockIndex, editableBlock) {
    if (this.editingProfile?.kind !== "markdown") {
      return { before: "", after: "", afterBlocks: "" };
    }
    const before = this.blocks
      .slice(0, blockIndex)
      .map((block) => block.source + block.separator)
      .join("");
    const afterBlocks = this.blocks
      .slice(blockIndex + 1)
      .map((block) => block.source + block.separator)
      .join("");
    return {
      before,
      after: editableBlock.separatorRemainder + afterBlocks,
      afterBlocks,
    };
  }

  editableSeparator(separator) {
    const source = separator.match(/^(?:\r\n|\r|\n)+/u)?.[0] ?? "";
    return {
      source,
      remainder: separator.slice(source.length),
      hasBlankLine: /^(?:\r\n|\r|\n){2}/u.test(source),
    };
  }

  splitTrailingSeparator(source) {
    const separator = source.match(/(?:\r\n|\r|\n)+$/u)?.[0] ?? "";
    return {
      source: separator ? source.slice(0, -separator.length) : source,
      separator,
    };
  }

  destroyActive({ render }) {
    if (!this.active) return;
    const active = this.active;
    this.active = null;
    this.root.classList.remove("is-document-editing");
    active.block.classList.remove("is-editing");
    active.followingBlock?.classList.remove("is-after-live-blank-line");
    const restoreOriginal = render && !active.editor.hasChanges;
    const rebuildDocument = render && active.editor.documentScoped && active.editor.hasChanges;
    active.editor.destroy({ restoreOriginal });
    if (rebuildDocument) {
      const build = this.buildDocument(this.source, this.renderContext);
      this.root.replaceChildren(build.template.content);
      this.blocks = build.blocks;
      this.referenceSource = build.referenceSource;
      this.lineSeparator = build.lineSeparator;
      return;
    }
    if (render && !restoreOriginal) this.renderBlock(active.block, this.blocks[active.blockIndex].source);
  }

  renderBlock(block, source) {
    const template = document.createElement("template");
    template.innerHTML = this.marked.parse(
      this.renderSource(source, this.referenceSource),
      { gfm: true, breaks: false }
    );
    this.sanitize(template.content, this.renderContext);
    compactRenderedReferences(template.content);
    block.dataset.blockType = this.blockType(source);
    block.replaceChildren(template.content);
  }

  blockElement(blockIndex) {
    return this.root.querySelector(`:scope > .imagen-block[data-block-index="${blockIndex}"]`);
  }

  renderSource(source, referenceSource) {
    if (!referenceSource || !this.mayUseReferenceDefinitions(source)) return source;
    return `${source}\n\n${referenceSource}`;
  }

  mayUseReferenceDefinitions(source) {
    return /(?:^|[^\\])\[[^\]\n]+\](?:\[[^\]\n]*\])?(?!\()/u.test(source);
  }
}
