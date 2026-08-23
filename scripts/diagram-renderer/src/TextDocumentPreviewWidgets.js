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
    checkbox.addEventListener("mousedown", (event) => event.stopPropagation());
    checkbox.addEventListener("change", (event) => {
      event.stopPropagation();
      this.editor.replaceRange(this.from, this.to, checkbox.checked ? "[x]" : "[ ]");
    });
    return checkbox;
  }

  ignoreEvent() { return false; }
}

export class TableWidget extends WidgetType {
  constructor(source, from, editor) {
    super();
    this.source = source;
    this.from = from;
    this.editor = editor;
  }

  eq(other) { return other.source === this.source && other.from === this.from; }

  toDOM() {
    const host = document.createElement("div");
    host.className = "oneview-table-widget";
    host.tabIndex = 0;
    const rows = this.source.split(/\r?\n/u).filter((line) => line.trim());
    if (rows.length < 2) {
      host.textContent = this.source;
      return host;
    }
    const table = document.createElement("table");
    const bodyRows = rows.filter((_, index) => index !== 1);
    bodyRows.forEach((row, index) => {
      const tr = document.createElement("tr");
      splitTableRow(row).forEach((cell) => {
        const element = document.createElement(index === 0 ? "th" : "td");
        element.textContent = cell;
        tr.append(element);
      });
      table.append(tr);
    });
    host.append(table);
    host.addEventListener("click", () => this.editor.revealSource(this.from));
    host.addEventListener("keydown", (event) => {
      if (event.key === "Enter") this.editor.revealSource(this.from);
    });
    return host;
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
    return other.block.from === this.block.from
      && other.block.source === this.block.source
      && other.prepared === this.prepared
      && other.vocabulary === this.vocabulary;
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
        () => this.editor.revealSource(this.block.from),
        this.vocabulary
      );
    }
    host.addEventListener("click", (event) => {
      if (event.metaKey) this.editor.revealSource(this.block.from);
    });
    host.addEventListener("contextmenu", (event) => {
      event.preventDefault();
      this.editor.presentDiagramMenu(this.block.index, event.clientX, event.clientY);
    });
    return host;
  }

  ignoreEvent() { return false; }
}

function splitTableRow(row) {
  return row.trim().replace(/^\||\|$/gu, "").split(/(?<!\\)\|/u).map((cell) => cell.trim());
}
