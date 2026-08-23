import { syntaxTree } from "@codemirror/language";
import { StateField } from "@codemirror/state";
import { Decoration, EditorView, ViewPlugin, WidgetType } from "@codemirror/view";
import {
  compactReferenceLabel,
  referenceRanges,
} from "./MarkdownReferencePresentation.js";
import {
  linkLabelRange,
  markdownReferenceAtPosition,
} from "./MarkdownReferenceResolver.js";

class ReferenceWidget extends WidgetType {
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

class TaskWidget extends WidgetType {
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

class TableWidget extends WidgetType {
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

class ImageWidget extends WidgetType {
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

class MermaidWidget extends WidgetType {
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

export function livePreviewExtension(editor, vocabulary) {
  const blockDecorations = StateField.define({
    create(state) {
      return buildBlockDecorations(state, editor, vocabulary);
    },
    update(value, transaction) {
      if (
        transaction.docChanged
        || !transaction.startState.selection.eq(transaction.state.selection)
        || transaction.effects.some((effect) => effect.is(editor.refreshPreviewEffect))
      ) {
        return buildBlockDecorations(transaction.state, editor, vocabulary);
      }
      return value;
    },
    provide: (field) => EditorView.decorations.from(field),
  });
  const inlineDecorations = ViewPlugin.fromClass(class {
    constructor(view) {
      this.decorations = buildDecorations(view, editor, vocabulary);
    }

    update(update) {
      if (
        update.docChanged
        || update.selectionSet
        || update.viewportChanged
        || update.geometryChanged
        || update.transactions.some((transaction) => transaction.effects.some(
          (effect) => effect.is(editor.refreshPreviewEffect)
        ))
      ) {
        this.decorations = buildDecorations(update.view, editor, vocabulary);
      }
    }
  }, { decorations: (plugin) => plugin.decorations });
  return [blockDecorations, inlineDecorations];
}

export function mermaidBlocks(state, profile) {
  if (profile.kind === "mermaid") {
    return [{ index: 0, from: 0, to: state.doc.length, source: state.doc.toString() }];
  }
  if (profile.kind !== "markdown") return [];

  const blocks = [];
  syntaxTree(state).iterate({
    enter(node) {
      if (node.name !== "FencedCode") return;
      const authored = state.sliceDoc(node.from, node.to);
      const lines = authored.split(/\r?\n/u);
      const opening = lines[0]?.match(/^\s*(`{3,}|~{3,})\s*([^\s`]*)/u);
      if (opening?.[2]?.toLocaleLowerCase() !== "mermaid") return;
      const source = lines.slice(1, lines.length > 1 ? -1 : undefined).join("\n");
      blocks.push({ index: blocks.length, from: node.from, to: node.to, source });
    },
  });
  return blocks;
}

function buildDecorations(view, editor, vocabulary) {
  if (editor.profile.kind !== "markdown" && editor.profile.kind !== "mermaid") {
    return Decoration.none;
  }
  const state = view.state;
  const activeLines = new Set();
  if (view.hasFocus) {
    for (const range of state.selection.ranges) {
      const fromLine = state.doc.lineAt(range.from).number;
      const toLine = state.doc.lineAt(range.to).number;
      for (let number = fromLine; number <= toLine; number += 1) activeLines.add(number);
    }
  }
  const decorations = [];
  const covered = [];
  const visible = mergedVisibleRanges(view);
  const diagramByRange = new Map(editor.diagramBlocks.map((block) => [`${block.from}:${block.to}`, block]));

  for (const viewport of visible) {
    syntaxTree(state).iterate({
      from: viewport.from,
      to: viewport.to,
      enter(node) {
        const line = state.doc.lineAt(node.from);
        const active = activeLines.has(line.number);
        const diagram = diagramByRange.get(`${node.from}:${node.to}`);
        if (diagram) {
          covered.push({ from: node.from, to: node.to });
          return false;
        }
        if (node.name === "Table") {
          covered.push({ from: node.from, to: node.to });
          return false;
        }
        if (node.name === "Image" && !active) {
          decorations.push(Decoration.replace({
            widget: new ImageWidget(
              state.sliceDoc(node.from, node.to),
              node.from,
              editor,
              vocabulary
            ),
          }).range(node.from, node.to));
          covered.push({ from: node.from, to: node.to });
          return false;
        }
        if (headingLevel(node.name)) {
          decorations.push(Decoration.line({ class: `oneview-heading oneview-heading-${headingLevel(node.name)}` }).range(line.from));
        } else if (node.name === "Blockquote") {
          decorations.push(Decoration.line({ class: "oneview-blockquote" }).range(line.from));
        } else if (node.name === "BulletList" || node.name === "OrderedList") {
          decorations.push(Decoration.line({ class: "oneview-list-line" }).range(line.from));
        } else if (node.name === "FencedCode") {
          for (let number = line.number; number <= state.doc.lineAt(node.to).number; number += 1) {
            decorations.push(Decoration.line({ class: "oneview-code-line" }).range(state.doc.line(number).from));
          }
        }

        if (node.name === "StrongEmphasis") {
          decorations.push(Decoration.mark({ class: "oneview-strong" }).range(node.from, node.to));
        } else if (node.name === "Emphasis") {
          decorations.push(Decoration.mark({ class: "oneview-emphasis" }).range(node.from, node.to));
        } else if (node.name === "InlineCode") {
          decorations.push(Decoration.mark({ class: "oneview-inline-code" }).range(node.from, node.to));
        } else if (node.name === "Strikethrough") {
          decorations.push(Decoration.mark({ class: "oneview-strikethrough" }).range(node.from, node.to));
        }

        if (node.name === "Link" || node.name === "Autolink") {
          if (active) decorateActiveLink(node.node, state, decorations);
          else decorateLink(node.node, state, editor, decorations, covered);
          return false;
        }
        if (isMarkdownMarker(node.name) && !active && node.from < node.to) {
          decorations.push(Decoration.replace({}).range(node.from, node.to));
        }
      },
    });

    for (let number = state.doc.lineAt(viewport.from).number; number <= state.doc.lineAt(viewport.to).number; number += 1) {
      const line = state.doc.line(number);
      if (activeLines.has(number) || covered.some((range) => overlaps(range, line))) continue;
      for (const match of line.text.matchAll(/\[( |x|X)\]/gu)) {
        const from = line.from + match.index;
        decorations.push(Decoration.replace({
          widget: new TaskWidget(
            match[1].toLocaleLowerCase() === "x",
            from,
            from + 3,
            editor,
            vocabulary
          ),
        }).range(from, from + 3));
      }
      for (const reference of referenceRanges(line.text)) {
        const from = line.from + reference.from;
        const to = line.from + reference.to;
        if (covered.some((range) => overlaps(range, { from, to }))) continue;
        const action = reference.kind === "url"
          ? { kind: "url", value: normalizedURL(reference.source) }
          : { kind: "path", value: reference.source };
        decorations.push(Decoration.replace({
          widget: new ReferenceWidget(reference.label, action, reference.source, from, editor),
        }).range(from, to));
        covered.push({ from, to });
      }
    }
  }
  return Decoration.set(decorations, true);
}

function buildBlockDecorations(state, editor, vocabulary) {
  if (editor.profile.kind !== "markdown" && editor.profile.kind !== "mermaid") {
    return Decoration.none;
  }
  if (editor.profile.kind === "mermaid") {
    const diagram = editor.diagramBlocks[0];
    if (!diagram || editor.standaloneMermaidSourceRevealed || diagram.from === diagram.to) {
      return Decoration.none;
    }
    const prepared = editor.diagramResults.get(`${diagram.from}:${diagram.to}`);
    return Decoration.set([
      Decoration.replace({
        block: true,
        widget: new MermaidWidget(diagram, prepared, editor, vocabulary),
      }).range(diagram.from, diagram.to),
    ], true);
  }
  const decorations = [];
  const diagramByRange = new Map(editor.diagramBlocks.map((block) => [`${block.from}:${block.to}`, block]));
  syntaxTree(state).iterate({
    enter(node) {
      const key = `${node.from}:${node.to}`;
      const diagram = diagramByRange.get(key);
      const selectionRevealsSource = editor.view?.hasFocus
        && rangeTouchesSelection(state, node.from, node.to);
      if (diagram && !selectionRevealsSource) {
        decorations.push(Decoration.replace({
          block: true,
          widget: new MermaidWidget(
            diagram,
            editor.diagramResults.get(key),
            editor,
            vocabulary
          ),
        }).range(node.from, node.to));
        return false;
      }
      if (node.name === "Table" && !selectionRevealsSource) {
        decorations.push(Decoration.replace({
          block: true,
          widget: new TableWidget(state.sliceDoc(node.from, node.to), node.from, editor),
        }).range(node.from, node.to));
        return false;
      }
    },
  });
  return Decoration.set(decorations, true);
}

function decorateLink(node, state, editor, decorations, covered) {
  const action = markdownReferenceAtPosition(state, Math.min(node.from + 1, node.to), undefined)?.action;
  if (!action) return;
  const label = linkLabelRange(state, node);
  const source = state.sliceDoc(node.from, node.to);
  if (!label) {
    const authored = source.replace(/^<|>$/gu, "");
    decorations.push(Decoration.replace({
      widget: new ReferenceWidget(
        compactReferenceLabel(authored) || authored,
        action,
        authored,
        node.from,
        editor
      ),
    }).range(node.from, node.to));
    covered.push({ from: node.from, to: node.to });
    return;
  }
  const authoredLabel = state.sliceDoc(label.from, label.to);
  const compact = compactReferenceLabel(authoredLabel);
  if (node.from < label.from) decorations.push(Decoration.replace({}).range(node.from, label.from));
  if (compact && compact !== authoredLabel) {
    decorations.push(Decoration.replace({
      widget: new ReferenceWidget(compact, action, source, node.from, editor),
    }).range(label.from, label.to));
  } else {
    decorations.push(Decoration.mark({
      class: "oneview-reference",
      attributes: {
        "data-oneview-reference-kind": action.kind,
        "data-oneview-reference-value": action.value,
        "data-oneview-source-from": String(node.from),
        title: action.value,
      },
    }).range(label.from, label.to));
  }
  if (label.to < node.to) decorations.push(Decoration.replace({}).range(label.to, node.to));
  covered.push({ from: node.from, to: node.to });
}

function decorateActiveLink(node, state, decorations) {
  const resolved = markdownReferenceAtPosition(state, Math.min(node.from + 1, node.to), undefined);
  if (!resolved?.action) return;
  const label = linkLabelRange(state, node);
  const range = label || { from: node.from, to: node.to };
  decorations.push(Decoration.mark({
    class: "oneview-reference",
    attributes: {
      "data-oneview-reference-kind": resolved.action.kind,
      "data-oneview-reference-value": resolved.action.value,
      "data-oneview-source-from": String(node.from),
      title: resolved.action.value,
    },
  }).range(range.from, range.to));
}

function mergedVisibleRanges(view) {
  return view.visibleRanges.map((range) => ({
    from: view.state.doc.lineAt(range.from).from,
    to: view.state.doc.lineAt(range.to).to,
  }));
}

function rangeTouchesSelection(state, from, to) {
  return state.selection.ranges.some((range) => range.from <= to && range.to >= from);
}

function splitTableRow(row) {
  return row.trim().replace(/^\||\|$/gu, "").split(/(?<!\\)\|/u).map((cell) => cell.trim());
}

function headingLevel(name) {
  const match = name.match(/^ATXHeading([1-6])$/u);
  return match ? Number(match[1]) : 0;
}

function isMarkdownMarker(name) {
  return [
    "HeaderMark", "EmphasisMark", "CodeMark", "QuoteMark", "ListMark",
    "LinkMark", "URL", "LabelMark", "StrikethroughMark",
  ].includes(name);
}

function overlaps(first, second) {
  return first.from < second.to && second.from < first.to;
}

function normalizedURL(source) {
  try {
    return new URL(source.startsWith("www.") ? `https://${source}` : source).href;
  } catch {
    return source;
  }
}
