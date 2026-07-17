export class MarkdownBlockEditor {
  constructor({ root, marked, sanitize, onSourceChange, onFinish }) {
    this.root = root;
    this.marked = marked;
    this.sanitize = sanitize;
    this.onSourceChange = onSourceChange;
    this.onFinish = onFinish;
    this.blocks = [];
    this.source = "";
    this.active = null;
  }

  buildDocument(source) {
    const template = document.createElement("template");
    const blocks = this.markdownBlocks(source);
    for (const [index, block] of blocks.entries()) {
      const section = document.createElement("section");
      section.className = "imagen-block";
      section.dataset.blockIndex = String(index);
      section.dataset.blockType = block.type;
      section.innerHTML = this.marked.parse(block.source, { gfm: true, breaks: false });
      template.content.append(section);
    }
    this.sanitize(template.content);
    return { template, blocks };
  }

  acceptDocument(source, blocks) {
    this.source = source;
    this.blocks = blocks;
    this.active = null;
    this.wireBlocks();
  }

  begin(blockIndex, selectionOffset = null) {
    if (!Number.isSafeInteger(blockIndex) || blockIndex < 0 || blockIndex >= this.blocks.length) {
      return { status: "missing", blockIndex };
    }
    if (this.active?.blockIndex === blockIndex) return this.inspect();
    if (this.active) {
      return this.finish().then(() => this.begin(blockIndex, selectionOffset));
    }

    const block = this.root.querySelector(`:scope > .imagen-block[data-block-index="${blockIndex}"]`);
    if (!block) return { status: "missing", blockIndex };
    const editor = document.createElement("textarea");
    editor.className = "imagen-block-editor";
    editor.value = this.blocks[blockIndex].source;
    editor.setAttribute("aria-label", "Редактирование блока Markdown");
    block.replaceChildren(editor);
    block.classList.add("is-editing");
    this.active = { blockIndex, block, editor };
    this.style(editor);
    this.resize(editor);

    editor.addEventListener("input", () => this.handleInput());
    editor.addEventListener("blur", () => this.finish());
    editor.addEventListener("keydown", (event) => {
      if (event.key === "Escape" || (event.key === "Enter" && event.metaKey)) {
        event.preventDefault();
        editor.blur();
      }
    });
    editor.focus({ preventScroll: true });
    const offset = Number.isSafeInteger(selectionOffset)
      ? Math.min(Math.max(selectionOffset, 0), editor.value.length)
      : editor.value.length;
    editor.setSelectionRange(offset, offset);
    block.scrollIntoView({ block: "nearest" });
    return this.inspect();
  }

  replaceActiveSource(source) {
    if (!this.active || typeof source !== "string") return this.inspect();
    this.active.editor.value = source;
    this.handleInput();
    this.active.editor.setSelectionRange(source.length, source.length);
    return this.inspect();
  }

  finish() {
    if (!this.active) return Promise.resolve({ status: "idle" });
    this.active = null;
    return this.onFinish(this.source);
  }

  revealDiagramSource(diagramIndex, rejectedSource) {
    const diagram = this.root.querySelector(`.imagen-diagram[data-block-index="${diagramIndex}"]`);
    const documentBlock = diagram?.closest(".imagen-block");
    if (documentBlock) return this.begin(Number(documentBlock.dataset.blockIndex));
    if (typeof rejectedSource !== "string") return { status: "missing", blockIndex: diagramIndex };

    const documentBuild = this.buildDocument(rejectedSource);
    this.root.replaceChildren(documentBuild.template.content);
    this.acceptDocument(rejectedSource, documentBuild.blocks);
    const mermaidBlocks = this.blocks
      .map((block, index) => ({ block, index }))
      .filter(({ block }) => {
        const token = this.marked.lexer(block.source, { gfm: true })[0];
        return token?.type === "code" && token.lang === "mermaid";
      });
    return this.begin(mermaidBlocks[diagramIndex]?.index ?? 0);
  }

  inspect() {
    return this.active
      ? {
          status: "editing",
          blockIndex: this.active.blockIndex,
          source: this.active.editor.value,
          blockType: this.active.editor.dataset.blockType,
          headingLevel: Number(this.active.editor.dataset.headingLevel) || null,
        }
      : { status: "idle", blockIndex: null, source: null, blockType: null, headingLevel: null };
  }

  markdownBlocks(source) {
    const tokens = this.marked.lexer(source, { gfm: true });
    const blocks = [];
    for (const token of tokens) {
      const raw = token.raw || "";
      if (token.type === "space" && blocks.length > 0) {
        blocks[blocks.length - 1].source += raw;
      } else {
        blocks.push({ source: raw, type: token.type || "paragraph" });
      }
    }
    if (blocks.length === 0) blocks.push({ source, type: "paragraph" });
    const consumed = blocks.map((block) => block.source).join("");
    if (consumed !== source) {
      return [{ source, type: tokens[0]?.type || "paragraph" }];
    }
    return blocks;
  }

  wireBlocks() {
    for (const block of this.root.querySelectorAll(":scope > .imagen-block")) {
      block.addEventListener("pointerdown", (event) => {
        if (event.button !== 0 || event.defaultPrevented || event.target.closest("a,button")) return;
        event.preventDefault();
        const offset = this.sourceOffsetAtPoint(block, event.clientX, event.clientY);
        this.begin(Number(block.dataset.blockIndex), offset);
      });
    }
  }

  handleInput() {
    if (!this.active) return;
    const { blockIndex, editor } = this.active;
    this.blocks[blockIndex].source = editor.value;
    this.blocks[blockIndex].type = this.blockType(editor.value);
    this.source = this.blocks.map((block) => block.source).join("");
    this.style(editor);
    this.resize(editor);
    this.onSourceChange(this.source);
  }

  style(editor) {
    editor.dataset.blockType = this.blockType(editor.value);
    const heading = /^(#{1,6})(?:\s|$)/.exec(editor.value);
    editor.dataset.headingLevel = heading ? String(heading[1].length) : "";
  }

  blockType(source) {
    return this.marked.lexer(source, { gfm: true })[0]?.type || "paragraph";
  }

  resize(editor) {
    editor.style.height = "0";
    editor.style.height = `${Math.max(editor.scrollHeight, 32)}px`;
  }

  sourceOffsetAtPoint(block, x, y) {
    const range = document.caretRangeFromPoint?.(x, y);
    if (!range || !block.contains(range.startContainer)) return null;
    const prefix = document.createRange();
    prefix.selectNodeContents(block);
    prefix.setEnd(range.startContainer, range.startOffset);
    const visiblePrefix = prefix.toString();
    const source = this.blocks[Number(block.dataset.blockIndex)]?.source || "";
    const needle = visiblePrefix.slice(-24);
    if (!needle) return 0;
    const index = source.lastIndexOf(needle);
    return index < 0 ? source.length : index + needle.length;
  }
}
