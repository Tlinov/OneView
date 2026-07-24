import { defaultKeymap, history, historyKeymap, selectAll } from "@codemirror/commands";
import { syntaxTree } from "@codemirror/language";
import { markdown, markdownKeymap } from "@codemirror/lang-markdown";
import {
  Annotation,
  Compartment,
  EditorSelection,
  EditorState,
  Prec,
  StateField,
  Transaction,
} from "@codemirror/state";
import { Decoration, EditorView, keymap, WidgetType } from "@codemirror/view";
import { GFM } from "@lezer/markdown";
import {
  compactReferenceLabel,
  referenceRanges,
} from "./MarkdownReferencePresentation.js";
import {
  activeMarkdownLinkRange,
  linkLabelRange,
  markdownReferenceAtPosition,
  markdownReferenceDefinitions,
} from "./MarkdownReferenceResolver.js";

const projectedBlockTypes = new Set(["paragraph", "heading", "list", "blockquote"]);
const documentScopeTransition = Annotation.define();

class CompactReferenceWidget extends WidgetType {
  constructor(source, from, to) {
    super();
    this.source = source;
    this.from = from;
    this.to = to;
    this.label = compactReferenceLabel(source) ?? source;
  }

  eq(other) {
    return other.source === this.source && other.from === this.from && other.to === this.to;
  }

  toDOM() {
    const link = document.createElement("span");
    link.className = "imagen-live-link imagen-live-reference-compact";
    link.title = this.source;
    link.textContent = this.label;
    link.dataset.referenceFrom = String(this.from);
    link.dataset.referenceTo = String(this.to);
    return link;
  }

  ignoreEvent(event) {
    return event.type !== "pointerdown";
  }
}

const projectionField = StateField.define({
  create: buildProjection,
  update(value, transaction) {
    if (transaction.docChanged) return buildProjection(transaction.state);
    if (!transaction.selection) return value;
    // Каретка пересобирает проекцию только пересекая границы
    // caret-чувствительных диапазонов (ссылки и компактные референсы) —
    // обычные стрелки не платят полный обход дерева.
    const head = transaction.state.selection.main.head;
    const previousHead = transaction.startState.selection.main.head;
    const crossesBoundary = value.caretSensitive.some((range) => {
      const wasInside = previousHead >= range.from && previousHead <= range.to;
      const isInside = head >= range.from && head <= range.to;
      return wasInside !== isInside;
    });
    return crossesBoundary ? buildProjection(transaction.state) : value;
  },
  provide: (field) => [
    EditorView.decorations.from(field, (value) => value.decorations),
    EditorView.atomicRanges.of((view) => view.state.field(field).atomic),
  ],
});

const separatorField = StateField.define({
  create: buildSeparatorLines,
  update(value, transaction) {
    return transaction.docChanged ? buildSeparatorLines(transaction.state) : value;
  },
  provide: (field) => EditorView.decorations.from(field),
});

function buildSeparatorLines(state) {
  const boundary = state.doc.line(state.doc.lines);
  if (boundary.length > 0) return Decoration.none;
  const decorations = [];
  for (let lineNumber = state.doc.lines - 1; lineNumber > 0; lineNumber -= 1) {
    const line = state.doc.line(lineNumber);
    if (line.length > 0) break;
    decorations.push(Decoration.line({
      attributes: { class: "imagen-live-separator-line" },
    }).range(line.from));
  }
  decorations.push(Decoration.line({
    attributes: { class: "imagen-live-boundary-line" },
  }).range(boundary.from));
  return Decoration.set(decorations);
}

function buildProjection(state) {
  const decorations = [];
  const atomic = [];
  const referenceExclusions = [];
  const presentedReferences = [];
  const authoredPrefixLines = new Set();
  const replace = (from, to, spec = {}) => {
    const range = Decoration.replace(spec).range(from, to);
    decorations.push(range);
    atomic.push(range);
  };
  const caretSensitive = [];
  const activeLink = activeMarkdownLinkRange(state);
  const presentAuthoredPrefix = (node, to, prefixClass, lineClass, attributes = {}) => {
    decorations.push(Decoration.mark({ class: prefixClass, attributes }).range(node.from, to));
    const lineFrom = state.doc.lineAt(node.from).from;
    const lineKey = `${lineFrom}:${lineClass}`;
    if (authoredPrefixLines.has(lineKey)) return;
    authoredPrefixLines.add(lineKey);
    decorations.push(Decoration.line({ attributes: { class: lineClass } }).range(lineFrom));
  };
  const presentReference = (from, to, source) => {
    caretSensitive.push({ from, to });
    const label = compactReferenceLabel(source);
    if (!label || label === source) return false;
    const caret = state.selection.main;
    if (caret.empty && caret.head >= from && caret.head <= to) {
      decorations.push(Decoration.mark({ class: "imagen-live-link" }).range(from, to));
    } else {
      replace(from, to, { widget: new CompactReferenceWidget(source, from, to) });
    }
    presentedReferences.push({ from, to });
    return true;
  };
  syntaxTree(state).iterate({
    enter(node) {
      const name = node.name;
      if (["InlineCode", "FencedCode", "CodeBlock", "HTMLBlock"].includes(name)) {
        referenceExclusions.push({ from: node.from, to: node.to });
      }
      if (
        activeLink
        && contains(activeLink, node)
        && (node.from !== activeLink.from || node.to !== activeLink.to)
      ) {
        if (["LinkMark", "LinkLabel", "LinkTitle", "URL"].includes(name)) return;
      }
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
      } else if (name === "Link" || name === "Autolink") {
        caretSensitive.push({ from: node.from, to: node.to });
        decorations.push(Decoration.mark({ class: "imagen-live-link" }).range(node.from, node.to));
        referenceExclusions.push({ from: node.from, to: node.to });
        if (activeLink && node.from === activeLink.from && node.to === activeLink.to) return;
        const label = linkLabelRange(state, node.node);
        if (label) presentReference(label.from, label.to, state.sliceDoc(label.from, label.to));
      } else if (name === "URL") {
        const latestReference = presentedReferences.at(-1);
        if (latestReference && contains(latestReference, node)) return;
        referenceExclusions.push({ from: node.from, to: node.to });
        if (isLinkDestinationURL(state, node.node)) replace(node.from, node.to);
        else presentReference(node.from, node.to, state.sliceDoc(node.from, node.to));
      } else if (name === "LinkMark" || name === "LinkLabel") {
        replace(node.from, node.to);
      } else if (name === "ListMark") {
        let to = node.to;
        if (state.sliceDoc(to, to + 1) === " ") to += 1;
        presentAuthoredPrefix(
          node,
          to,
          "imagen-live-list-prefix",
          "imagen-live-authored-list-line",
          { "data-ordered": String(/^\d/u.test(state.sliceDoc(node.from, node.to))) }
        );
      } else if (name === "QuoteMark") {
        let to = node.to;
        if (state.sliceDoc(to, to + 1) === " ") to += 1;
        presentAuthoredPrefix(
          node,
          to,
          "imagen-live-quote-prefix",
          "imagen-live-authored-quote-line"
        );
      }
    },
  });
  const exclusions = mergedRanges(referenceExclusions);
  let exclusionIndex = 0;
  for (const reference of referenceRanges(state.sliceDoc(0))) {
    while (
      exclusionIndex < exclusions.length
      && exclusions[exclusionIndex].to <= reference.from
    ) {
      exclusionIndex += 1;
    }
    if (
      exclusionIndex < exclusions.length
      && overlaps(exclusions[exclusionIndex], reference)
    ) continue;
    presentReference(reference.from, reference.to, reference.source);
  }
  return {
    decorations: Decoration.set(decorations, true),
    atomic: Decoration.set(atomic, true),
    caretSensitive,
  };
}

function compactReferenceFromEvent(event) {
  const target = event.target instanceof Element
    ? event.target.closest(".imagen-live-reference-compact")
    : null;
  if (!target) return null;
  const from = Number(target.dataset.referenceFrom);
  const to = Number(target.dataset.referenceTo);
  if (!Number.isSafeInteger(from) || !Number.isSafeInteger(to)) return null;
  const bounds = target.getBoundingClientRect();
  const ratio = bounds.width > 0
    ? Math.min(Math.max((event.clientX - bounds.left) / bounds.width, 0), 1)
    : 0;
  return {
    from,
    to,
    position: Math.min(from + Math.round(ratio * (to - from)), to),
  };
}

function isLinkDestinationURL(state, url) {
  if (url.parent?.name !== "Link") return false;
  for (let sibling = url.prevSibling; sibling; sibling = sibling.prevSibling) {
    if (sibling.name !== "LinkMark") continue;
    const mark = state.sliceDoc(sibling.from, sibling.to);
    if (mark === "(") return true;
    if (mark === "[") return false;
  }
  return false;
}

function contains(range, node) {
  return range.from <= node.from && range.to >= node.to;
}

function overlaps(first, second) {
  return first.from < second.to && second.from < first.to;
}

function mergedRanges(ranges) {
  if (ranges.length < 2) return ranges;
  const sorted = [...ranges].sort((first, second) =>
    first.from - second.from || first.to - second.to
  );
  const merged = [{ ...sorted[0] }];
  for (let index = 1; index < sorted.length; index += 1) {
    const range = sorted[index];
    const previous = merged.at(-1);
    if (range.from > previous.to) {
      merged.push({ ...range });
    } else {
      previous.to = Math.max(previous.to, range.to);
    }
  }
  return merged;
}

function sourceWithoutTrailingLineEndings(source) {
  return source.replace(/(?:\r\n|\r|\n)+$/u, "");
}

function normalizeLineEndings(source, lineSeparator) {
  return source.replace(/\r\n|\r|\n/gu, lineSeparator);
}

function trailingSeparatorStart(state) {
  if (state.doc.lines < 2 || state.doc.line(state.doc.lines).length > 0) return null;
  let lineNumber = state.doc.lines - 1;
  while (lineNumber > 1 && state.doc.line(lineNumber).length === 0) lineNumber -= 1;
  return state.doc.line(lineNumber).to;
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
  ".imagen-live-reference-compact": { cursor: "pointer" },
  ".imagen-live-code": {
    fontFamily: '"SFMono-Regular",Menlo,monospace',
    fontSize: ".9em",
    lineHeight: "1.5",
    background: "var(--soft)",
    border: "1px solid var(--line)",
    borderRadius: "5px",
    padding: ".12em .36em",
  },
  ".imagen-live-list-prefix": {
    display: "inline-block",
    boxSizing: "border-box",
    width: "2em",
    paddingRight: ".55em",
    textAlign: "right",
    color: "var(--muted)",
  },
  ".imagen-live-quote-prefix": {
    display: "inline-block",
    boxSizing: "border-box",
    width: "1.2em",
    color: "var(--muted)",
  },
});

export class MarkdownLiveEditor {
  constructor({
    block,
    source,
    blockType,
    headingLevel,
    ownsBlankLine,
    documentBefore,
    documentAfter,
    lineSeparator,
    referenceSource,
    selectionOffset,
    point,
    onChange,
    onDocumentChange,
    onBlur,
    onReferenceAction,
  }) {
    this.block = block;
    this.documentSource = source;
    this.source = sourceWithoutTrailingLineEndings(source);
    this.blockType = blockType;
    this.ownsBlankLine = ownsBlankLine;
    this.lineSeparator = lineSeparator;
    this.documentBefore = documentBefore;
    this.documentAfter = documentAfter;
    this.documentScoped = false;
    this.documentHiddenBlocks = [];
    this.projected = projectedBlockTypes.has(blockType);
    this.projectionCompartment = new Compartment();
    this.onChange = onChange;
    this.onDocumentChange = onDocumentChange;
    this.onBlur = onBlur;
    this.onReferenceAction = onReferenceAction;
    this.referenceDefinitions = markdownReferenceDefinitions(referenceSource);
    this.pendingSeparatorEnter = null;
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
        { key: "Mod-a", run: (view) => this.selectDocument(view) },
        { key: "Ctrl-a", run: (view) => this.selectDocument(view) },
        { key: "Escape", run: () => this.requestFinish() },
        { key: "Mod-Enter", run: () => this.requestFinish() },
        { key: "Enter", run: (view) => this.prepareSeparatorEnter(view) },
      ])),
      editorTheme,
      EditorView.lineWrapping,
      separatorField,
      this.projectionCompartment.of(this.projected ? projectionField : []),
      EditorView.domEventHandlers({
        pointerdown: (event, view) => this.handleReferencePointerDown(event, view),
      }),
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
      get: () => this.view.state.selection.main.from,
    });
    Object.defineProperty(this.element, "selectionEnd", {
      configurable: true,
      get: () => this.view.state.selection.main.to,
    });
    this.stage.addEventListener("focusout", () => this.scheduleBlur());
    this.focus(selectionOffset, point);
  }

  receiveUpdate(update) {
    if (update.transactions.some((transaction) => transaction.annotation(documentScopeTransition))) {
      return;
    }
    if (!update.docChanged) return;
    if (this.documentScoped) {
      this.documentSource = normalizeLineEndings(update.state.sliceDoc(0), this.lineSeparator);
      this.source = sourceWithoutTrailingLineEndings(this.documentSource);
      this.hasChanges = true;
      this.onDocumentChange(this.documentSource);
      return;
    }
    this.documentSource = normalizeLineEndings(update.state.sliceDoc(0), this.lineSeparator);
    if (this.pendingSeparatorEnter) {
      this.pendingSeparatorEnter = null;
      if (this.documentSource.endsWith(this.lineSeparator)) {
        this.documentSource = this.documentSource.slice(0, -this.lineSeparator.length);
      }
    }
    this.source = sourceWithoutTrailingLineEndings(this.documentSource);
    this.hasChanges = true;
    this.onChange(this.documentSource);
  }

  handleReferencePointerDown(event, view) {
    if (event.button !== 0) return false;
    const compact = compactReferenceFromEvent(event);
    const position = compact?.position ?? view.posAtCoords({ x: event.clientX, y: event.clientY });
    if (position === null) return false;
    const reference = markdownReferenceAtPosition(
      view.state,
      position,
      this.referenceDefinitions
    );
    if (!reference?.action) return false;

    event.preventDefault();
    event.stopPropagation();
    if (event.metaKey) {
      view.dispatch({ selection: EditorSelection.cursor(position) });
      view.focus();
    } else {
      this.onReferenceAction(reference.action);
    }
    return true;
  }

  replaceSource(source) {
    this.view.dispatch({
      changes: { from: 0, to: this.view.state.doc.length, insert: source },
      selection: EditorSelection.cursor(source.length),
    });
  }

  selectDocument(view = this.view) {
    if (!view) return false;
    if (this.documentScoped) return selectAll(view);
    if (!this.documentBefore && !this.documentAfter) return selectAll(view);
    const activeLength = view.state.doc.length;
    const fullSource = this.documentBefore + view.state.sliceDoc(0) + this.documentAfter;
    const fullDocument = view.state.toText(fullSource);
    this.documentScoped = true;
    this.block.parentElement?.classList.add("is-document-editing");
    for (const block of this.block.parentElement?.querySelectorAll(":scope > .imagen-block") ?? []) {
      if (block !== this.block && !block.hidden) {
        block.hidden = true;
        this.documentHiddenBlocks.push(block);
      }
    }
    view.dispatch({
      changes: { from: 0, to: activeLength, insert: fullDocument },
      selection: EditorSelection.range(0, fullDocument.length),
      annotations: [
        documentScopeTransition.of(true),
        Transaction.addToHistory.of(false),
      ],
    });
    return true;
  }

  prepareSeparatorEnter(view) {
    const selection = view.state.selection.main;
    if (!selection.empty || trailingSeparatorStart(view.state) !== selection.head) return false;
    const request = {};
    this.pendingSeparatorEnter = request;
    setTimeout(() => {
      if (this.pendingSeparatorEnter === request) this.pendingSeparatorEnter = null;
    }, 0);
    return false;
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
    for (const block of this.documentHiddenBlocks) block.hidden = false;
    this.documentHiddenBlocks = [];
    this.view.destroy();
    this.view = null;
    if (this.originalBlockStyle === null) this.block.removeAttribute("style");
    else this.block.setAttribute("style", this.originalBlockStyle);
    if (restoreOriginal) this.block.replaceChildren(...this.originalNodes);
    else this.block.replaceChildren();
  }

  captureOuterGeometry(blockRect, outerGeometry) {
    if (!outerGeometry) return;
    const marginBottom = this.ownsBlankLine ? "0px" : outerGeometry.marginBottom;
    this.block.style.margin = `${outerGeometry.marginTop} ${outerGeometry.marginRight} ${marginBottom} ${outerGeometry.marginLeft}`;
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
