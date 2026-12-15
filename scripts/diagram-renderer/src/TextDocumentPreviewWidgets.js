import { WidgetType } from "@codemirror/view";

export class ReferenceWidget extends WidgetType {
  constructor(label, action, source, from, editor) {
    super();
    this.label = label;
    this.action = action;
    this.source = source;
    this.from = from;
    this.editor = editor;
  }

  eq(other) {
    return other.label === this.label && other.source === this.source && other.from === this.from;
  }

  toDOM() {
    const link = document.createElement("span");
    link.className = "oneview-reference";
    link.setAttribute("role", "link");
    link.tabIndex = 0;
    link.dataset.oneviewReferenceKind = this.action.kind;
    link.dataset.oneviewReferenceValue = this.action.value;
    link.dataset.oneviewSourceFrom = String(this.from);
    link.dataset.oneviewSourceTo = String(this.from + this.source.length);
    link.textContent = this.label;
    link.title = this.source;
    link.addEventListener("click", (event) => {
      event.preventDefault();
      event.stopPropagation();
      if (event.metaKey) this.editor.revealSource(this.from);
      else this.editor.activateReference(this.action);
    });
    link.addEventListener("keydown", (event) => {
      if (event.key !== "Enter" && event.key !== " ") return;
      event.preventDefault();
      this.editor.activateReference(this.action);
    });
    return link;
  }

  ignoreEvent() { return false; }
}

export class TaskWidget extends WidgetType {
  constructor(checked, from, to, editor, vocabulary) {
    super();
    this.checked = checked;
    this.from = from;
    this.to = to;
    this.editor = editor;
    this.vocabulary = vocabulary;
  }

  eq(other) {
    return other.checked === this.checked
      && other.from === this.from
      && other.vocabulary === this.vocabulary;
  }

  toDOM() {
    const checkbox = document.createElement("input");
    checkbox.className = "oneview-task-checkbox";
    checkbox.type = "checkbox";
    checkbox.checked = this.checked;
    checkbox.disabled = !this.editor.isEditable;
    checkbox.setAttribute(
      "aria-label",
      this.checked
        ? this.vocabulary.taskMarkIncomplete
        : this.vocabulary.taskMarkComplete
    );
    checkbox.addEventListener("change", (event) => {
      event.stopPropagation();
      this.editor.replaceRange(this.from, this.to, checkbox.checked ? "[x]" : "[ ]");
    });
    return checkbox;
  }

  ignoreEvent() { return false; }
}

export class ImageWidget extends WidgetType {
  constructor(source, from, editor, vocabulary) {
    super();
    this.source = source;
    this.from = from;
    this.editor = editor;
    this.vocabulary = vocabulary;
  }

  eq(other) {
    return other.source === this.source
      && other.from === this.from
      && other.vocabulary === this.vocabulary;
  }

  toDOM() {
    const host = document.createElement("figure");
    host.className = "oneview-image-widget";
    const parsed = this.source.match(/^!\[([^\]]*)\]\((\S+?)(?:\s+["']([^"']*)["'])?\)$/su);
    const url = parsed ? this.editor.resourceURL(parsed[2]) : null;
    const showFailure = () => {
      host.replaceChildren();
      host.classList.add("is-error");
      host.setAttribute("role", "button");
      host.setAttribute("aria-label", this.vocabulary.imageUnavailable);
      host.textContent = this.vocabulary.imageUnavailable;
    };
    if (!parsed || !url) {
      showFailure();
    } else {
      const image = document.createElement("img");
      image.alt = parsed[1];
      image.src = url;
      image.addEventListener("error", showFailure, { once: true });
      if (parsed[3]) image.title = parsed[3];
      host.append(image);
      if (parsed[1]) {
        const caption = document.createElement("figcaption");
        caption.textContent = parsed[1];
        host.append(caption);
      }
    }
    host.tabIndex = 0;
    host.addEventListener("click", () => this.editor.revealSource(this.from));
    host.addEventListener("keydown", (event) => {
      if (event.key !== "Enter" && event.key !== " ") return;
      event.preventDefault();
      this.editor.revealSource(this.from);
    });
    return host;
  }

  ignoreEvent() { return false; }
}

export class MermaidWidget extends WidgetType {
  constructor(block, prepared, editor, vocabulary) {
    super();
    this.block = block;
    this.prepared = prepared;
    this.editor = editor;
    this.vocabulary = vocabulary;
  }

  eq(other) {
    return other.block.index === this.block.index
      && other.block.source === this.block.source
      && other.prepared === this.prepared
      && other.vocabulary === this.vocabulary;
  }

  revealPosition() {
    return this.editor.diagramBlocks[this.block.index]?.from ?? this.block.from;
  }

  toDOM() {
    const host = document.createElement("div");
    host.className = "oneview-diagram";
    host.dataset.blockIndex = String(this.block.index);
    host.tabIndex = 0;
    if (this.prepared?.result) {
      this.editor.diagramRenderer.mount(host, this.prepared.result);
    } else {
      const failure = this.prepared?.failure
        || this.editor.diagramRenderer.failure(null, "diagram_not_ready");
      this.editor.diagramRenderer.mountError(
        host,
        this.block.source,
        failure,
        () => this.editor.revealSource(this.revealPosition()),
        this.vocabulary
      );
    }
    host.addEventListener("click", (event) => {
      if (event.metaKey) this.editor.revealSource(this.revealPosition());
    });
    host.addEventListener("contextmenu", (event) => {
      event.preventDefault();
      this.editor.presentDiagramMenu(this.block.index, event.clientX, event.clientY);
    });
    return host;
  }

  ignoreEvent() { return false; }
}
