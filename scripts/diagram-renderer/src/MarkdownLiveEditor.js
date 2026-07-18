import { defaultKeymap, history, historyKeymap } from "@codemirror/commands";
import { syntaxTree } from "@codemirror/language";
import { markdown, markdownKeymap } from "@codemirror/lang-markdown";
import { Compartment, EditorSelection, EditorState, Prec, StateField } from "@codemirror/state";
import { Decoration, EditorView, keymap, WidgetType } from "@codemirror/view";
import { GFM } from "@lezer/markdown";
import { compactLinkLabel } from "./MarkdownLinkPresentation.js";

const projectedBlockTypes = new Set(["paragraph", "heading", "list", "blockquote"]);

class ListMarkerWidget extends WidgetType {
  constructor(text, ordered) {
    super();
    this.text = text;
    this.ordered = ordered;
  }

  eq(other) {
    return other.text === this.text && other.ordered === this.ordered;
  }

  toDOM() {
    const marker = document.createElement("span");
    marker.className = "imagen-live-list-marker";
    marker.dataset.ordered = String(this.ordered);
    marker.setAttribute("aria-hidden", "true");
    marker.textContent = this.text;
    return marker;
  }
}

class CompactLinkWidget extends WidgetType {
  constructor(source, from, to) {
    super();
    this.source = source;
    this.from = from;
    this.to = to;
    this.label = compactLinkLabel(source) ?? source;
  }

  eq(other) {
    return other.source === this.source && other.from === this.from && other.to === this.to;
  }

  toDOM(view) {
    const link = document.createElement("span");
    link.className = "imagen-live-link imagen-live-link-compact";
    link.title = this.source;
    link.textContent = this.label;
    link.addEventListener("pointerdown", (event) => {
      event.preventDefault();
      event.stopPropagation();
      const bounds = link.getBoundingClientRect();
      const ratio = bounds.width > 0
        ? Math.min(Math.max((event.clientX - bounds.left) / bounds.width, 0), 1)
        : 0;
      const offset = Math.round(ratio * this.source.length);
      view.dispatch({ selection: EditorSelection.cursor(Math.min(this.from + offset, this.to)) });
      view.focus();
    });
    return link;
  }
}

const projectionField = StateField.define({
  create: buildProjection,
  update(value, transaction) {
    return transaction.docChanged || transaction.selection ? buildProjection(transaction.state) : value;
  },
  provide: (field) => [
    EditorView.decorations.from(field, (value) => value.decorations),
    EditorView.atomicRanges.of((view) => view.state.field(field).atomic),
  ],
});

function buildProjection(state) {
  const decorations = [];
  const atomic = [];
  const replace = (from, to, spec = {}) => {
    const range = Decoration.replace(spec).range(from, to);
    decorations.push(range);
    atomic.push(range);
  };
  syntaxTree(state).iterate({
    enter(node) {
      const name = node.name;
      if (name === "HeaderMark" || name === "EmphasisMark" || name === "CodeMark") {
        let to = node.to;
        if (name === "HeaderMark" && state.sliceDoc(to, to + 1) === " ") to += 1;
        replace(node.from, to);
      } else if (name === "StrongEmphasis") {
        decorations.push(Decoration.mark({ class: "imagen-live-strong" }).range(node.from, node.to));
      } else if (name === "Emphasis") {
        decorations.push(Decoration.mark({ class: "imagen-live-emphasis" }).range(node.from, node.to));
      } else if (name === "Strikethrough") {
        decorations.push(Decoration.mark({ class: "imagen-live-strike" }).range(node.from, node.to));
      } else if (name === "InlineCode") {
        decorations.push(Decoration.mark({ class: "imagen-live-code" }).range(node.from, node.to));
      } else if (name === "Link") {
        decorations.push(Decoration.mark({ class: "imagen-live-link" }).range(node.from, node.to));
      } else if (name === "URL" && node.node.parent?.name !== "Link") {
        const source = state.sliceDoc(node.from, node.to);
        const caret = state.selection.main;
        if (caret.empty && caret.head >= node.from && caret.head <= node.to) {
          decorations.push(Decoration.mark({ class: "imagen-live-link" }).range(node.from, node.to));
        } else {
          replace(node.from, node.to, { widget: new CompactLinkWidget(source, node.from, node.to) });
        }
      } else if (name === "LinkMark" || name === "LinkLabel" || name === "URL") {
        replace(node.from, node.to);
      } else if (name === "ListMark") {
        let to = node.to;
        if (state.sliceDoc(to, to + 1) === " ") to += 1;
        const source = state.sliceDoc(node.from, node.to);
        const ordered = /^\d/u.test(source);
        replace(node.from, to, {
          widget: new ListMarkerWidget(ordered ? source : "•", ordered),
        });
      } else if (name === "QuoteMark") {
        let to = node.to;
        if (state.sliceDoc(to, to + 1) === " ") to += 1;
        replace(node.from, to);
      }
    },
  });
  return {
    decorations: Decoration.set(decorations, true),
    atomic: Decoration.set(atomic, true),
  };
}

const editorTheme = EditorView.theme({
  "&": {
    backgroundColor: "transparent",
    color: "var(--ink)",
    font: "inherit",
  },
  "&.cm-focused": { outline: "none" },
  ".cm-scroller": {
    overflow: "visible",
    height: "auto",
    fontFamily: "inherit",
    lineHeight: "inherit",
  },
  ".cm-content": {
    minHeight: "0",
    width: "100%",
    flexGrow: "1",
    padding: "0",
    caretColor: "var(--accent)",
    fontFamily: "inherit",
  },
  ".cm-line": { padding: "0" },
  ".cm-cursor, .cm-dropCursor": { borderLeftColor: "var(--accent)" },
  ".cm-selectionBackground, ::selection": { backgroundColor: "color-mix(in srgb,var(--accent) 24%,transparent)" },
  ".imagen-live-strong": { fontWeight: "680" },
  ".imagen-live-emphasis": { fontStyle: "italic" },
  ".imagen-live-strike": { textDecoration: "line-through" },
  ".imagen-live-link": {
    color: "var(--accent)",
    textDecoration: "underline",
    textDecorationThickness: "1px",
    textUnderlineOffset: "3px",
  },
  ".imagen-live-link-compact": { cursor: "text" },
  ".imagen-live-code": {
    fontFamily: '"SFMono-Regular",Menlo,monospace',
    fontSize: ".9em",
    lineHeight: "1.5",
    background: "var(--soft)",
    border: "1px solid var(--line)",
    borderRadius: "5px",
    padding: ".12em .36em",
  },
  ".imagen-live-list-marker": {
    display: "inline-block",
    boxSizing: "border-box",
    width: "2em",
    marginLeft: "-2em",
    paddingRight: ".55em",
    textAlign: "right",
    color: "var(--muted)",
  },
});

export class MarkdownLiveEditor {
  constructor({
    block,
    source,
    blockType,
    headingLevel,
    lineSeparator,
    selectionOffset,
    point,
    onChange,
    onBlur,
  }) {
    this.block = block;
    this.source = source;
    this.blockType = blockType;
    this.projected = projectedBlockTypes.has(blockType);
    this.projectionCompartment = new Compartment();
    this.onChange = onChange;
    this.onBlur = onBlur;
    this.hasChanges = false;
    this.originalBlockStyle = block.getAttribute("style");
    const rendered = block.firstElementChild;
    const blockRect = block.getBoundingClientRect();
    const computedStyle = rendered ? getComputedStyle(rendered) : null;
    const outerGeometry = computedStyle ? {
      marginTop: computedStyle.marginTop,
      marginRight: computedStyle.marginRight,
      marginBottom: computedStyle.marginBottom,
      marginLeft: computedStyle.marginLeft,
    } : null;
    this.originalNodes = [...block.childNodes];
    this.stage = document.createElement("div");
    this.stage.className = "imagen-live-editor-stage";
    this.stage.dataset.blockType = blockType;
    this.stage.dataset.headingLevel = headingLevel ? String(headingLevel) : "";
    this.reserve = document.createElement("div");
    this.reserve.className = "imagen-live-editor-reserve";
    this.reserve.setAttribute("aria-hidden", "true");
    this.reserve.inert = true;
    this.reserve.append(...this.originalNodes);
    this.element = document.createElement("div");
    this.element.className = "imagen-block-editor imagen-live-editor-host";
    this.element.dataset.blockType = blockType;
    this.element.dataset.headingLevel = headingLevel ? String(headingLevel) : "";
    this.element.setAttribute("aria-label", "Редактирование блока Markdown");
    this.captureOuterGeometry(blockRect, outerGeometry);
    this.stage.append(this.reserve, this.element);
    block.replaceChildren(this.stage);

    const extensions = [
      EditorState.lineSeparator.of(lineSeparator),
      markdown({ extensions: [GFM] }),
      history(),
      keymap.of([...defaultKeymap, ...markdownKeymap, ...historyKeymap]),
      Prec.high(keymap.of([
        { key: "Escape", run: () => this.requestFinish() },
        { key: "Mod-Enter", run: () => this.requestFinish() },
      ])),
      editorTheme,
      EditorView.lineWrapping,
      this.projectionCompartment.of(this.projected ? projectionField : []),
      EditorView.updateListener.of((update) => this.receiveUpdate(update)),
    ];
    this.view = new EditorView({
      parent: this.element,
      state: EditorState.create({ doc: source, extensions }),
    });
    Object.defineProperty(this.element, "value", {
      configurable: true,
      get: () => this.source,
    });
    Object.defineProperty(this.element, "selectionStart", {
      configurable: true,
      get: () => this.view.state.selection.main.head,
    });
    this.stage.addEventListener("focusout", () => this.scheduleBlur());
    this.focus(selectionOffset, point);
  }

  receiveUpdate(update) {
    if (!update.docChanged) return;
    this.source = update.state.sliceDoc(0);
    this.hasChanges = true;
    this.onChange(this.source);
  }

  replaceSource(source) {
    this.view.dispatch({
      changes: { from: 0, to: this.view.state.doc.length, insert: source },
      selection: EditorSelection.cursor(source.length),
    });
  }

  setPresentation(blockType, headingLevel) {
    this.blockType = blockType;
    this.stage.dataset.blockType = blockType;
    this.stage.dataset.headingLevel = headingLevel ? String(headingLevel) : "";
    this.element.dataset.blockType = blockType;
    this.element.dataset.headingLevel = headingLevel ? String(headingLevel) : "";
    const projected = projectedBlockTypes.has(blockType);
    if (projected === this.projected) return;
    this.projected = projected;
    queueMicrotask(() => {
      if (!this.view) return;
      this.view.dispatch({
        effects: this.projectionCompartment.reconfigure(this.projected ? projectionField : []),
      });
    });
  }

  focus(selectionOffset = null, point = null) {
    this.view.contentDOM.focus({ preventScroll: true });
    let offset = Number.isSafeInteger(selectionOffset)
      ? Math.min(Math.max(selectionOffset, 0), this.view.state.doc.length)
      : this.view.state.doc.length;
    if (point) offset = this.view.posAtCoords(point) ?? offset;
    this.view.dispatch({ selection: EditorSelection.cursor(offset) });
  }

  destroy({ restoreOriginal = false } = {}) {
    this.view.destroy();
    this.view = null;
    if (this.originalBlockStyle === null) this.block.removeAttribute("style");
    else this.block.setAttribute("style", this.originalBlockStyle);
    if (restoreOriginal) this.block.replaceChildren(...this.originalNodes);
    else this.block.replaceChildren();
  }

  captureOuterGeometry(blockRect, outerGeometry) {
    if (!outerGeometry) return;
    this.block.style.margin = `${outerGeometry.marginTop} ${outerGeometry.marginRight} ${outerGeometry.marginBottom} ${outerGeometry.marginLeft}`;
    this.block.style.minHeight = `${blockRect.height}px`;
    this.stage.style.minHeight = `${blockRect.height}px`;
  }

  requestFinish() {
    this.view.contentDOM.blur();
    return true;
  }

  scheduleBlur() {
    queueMicrotask(() => {
      if (!this.stage.contains(document.activeElement)) this.onBlur();
    });
  }
}
