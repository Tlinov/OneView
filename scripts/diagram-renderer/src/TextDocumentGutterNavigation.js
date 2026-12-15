import { EditorSelection, RangeSet, StateEffect, StateField, Transaction } from "@codemirror/state";
import { Decoration, EditorView, GutterMarker, gutterLineClass, ViewPlugin } from "@codemirror/view";

const setHoveredGutterLine = StateEffect.define();
const hoveredLineDecoration = Decoration.line({ class: "oneview-gutter-hover-line" });

const currentGutterFocusMarker = new class extends GutterMarker {
  elementClass = "oneview-gutter-focus-current";
}();

const nearGutterFocusMarker = new class extends GutterMarker {
  elementClass = "oneview-gutter-focus-near";
}();

const hoveredGutterLine = StateField.define({
  create: () => null,
  update(value, tr) {
    let next = value;
    for (const effect of tr.effects) {
      if (effect.is(setHoveredGutterLine)) next = effect.value;
    }
    if (next == null || tr.state.doc.lines < 1) return null;
    return Math.max(1, Math.min(tr.state.doc.lines, next));
  },
});

const hoveredGutterLineDecorations = EditorView.decorations.compute([hoveredGutterLine], state => {
  const number = state.field(hoveredGutterLine);
  if (number == null || number < 1 || number > state.doc.lines) return Decoration.none;
  return Decoration.set([hoveredLineDecoration.range(state.doc.line(number).from)]);
});

const hoveredGutterMarkers = gutterLineClass.compute([hoveredGutterLine], state => {
  const number = state.field(hoveredGutterLine);
  if (number == null || number < 1 || number > state.doc.lines) return RangeSet.empty;
  const marks = [];
  if (number > 1) marks.push(nearGutterFocusMarker.range(state.doc.line(number - 1).from));
  marks.push(currentGutterFocusMarker.range(state.doc.line(number).from));
  if (number < state.doc.lines) marks.push(nearGutterFocusMarker.range(state.doc.line(number + 1).from));
  return RangeSet.of(marks);
});

const hoveredGutterAttribute = EditorView.editorAttributes.compute([hoveredGutterLine], state => (
  state.field(hoveredGutterLine) != null ? { "data-oneview-gutter-hover": "" } : null
));

const WHEEL_IDLE_RESET_MS = 350;
const CONTINUOUS_WHEEL_STEP_PX = 14;

function postGutterGeometry(rect) {
  globalThis.webkit?.messageHandlers?.oneviewDocument?.postMessage({
    kind: "gutterGeometry",
    rect,
  });
}

function findLineNumbers(path) {
  for (const node of path) {
    if (node instanceof HTMLElement && node.classList.contains("cm-lineNumbers")) return node;
  }
  return null;
}

function visibleGutterElement(target) {
  if (!(target instanceof Element)) return null;
  const element = target.closest(".cm-lineNumbers .cm-gutterElement");
  if (!(element instanceof HTMLElement) || element.style.visibility === "hidden") return null;
  return element;
}

function parsedLineNumber(element, maxLine) {
  if (!element) return null;
  const value = Number.parseInt(element.textContent?.trim() ?? "", 10);
  return Number.isInteger(value) && value >= 1 && value <= maxLine ? value : null;
}

function lineNumberAtClientY(view, clientY) {
  const scaleY = view.scaleY || 1;
  const docY = (clientY - view.documentTop) / scaleY;
  if (docY < 0 || docY > view.contentHeight) return null;
  const clamped = Math.max(0, Math.min(view.contentHeight, docY));
  const block = view.lineBlockAtHeight(clamped);
  return view.state.doc.lineAt(block.from).number;
}

function topVisibleLineNumber(view) {
  const scrollerTop = view.scrollDOM.getBoundingClientRect().top;
  const scaleY = view.scaleY || 1;
  const docY = Math.max(0, Math.min(view.contentHeight, (scrollerTop - view.documentTop) / scaleY));
  return view.state.doc.lineAt(view.lineBlockAtHeight(docY).from).number;
}

const gutterLineController = ViewPlugin.fromClass(class {
  constructor(view) {
    this.view = view;
    this.events = new AbortController();
    this.lastPointerY = null;
    this.wheelRemainder = 0;
    this.steppedInWheelStream = false;
    this.lastWheelTime = 0;
    this.lastSteppedScrollTop = null;
    this.lastPublishedRectKey = "";
    this.observedGutter = null;
    this.resizeObserver = typeof ResizeObserver === "function"
      ? new ResizeObserver(() => this.publishGutterGeometry())
      : null;

    const { signal } = this.events;
    const scroller = view.scrollDOM;
    const owner = scroller.ownerDocument.defaultView;

    view.dom.addEventListener("pointermove", event => this.handlePointerMove(event), { signal, passive: true });
    view.dom.addEventListener("pointerleave", () => this.clearFocus(), { signal, passive: true });
    view.dom.addEventListener("pointerdown", event => this.handlePointerDown(event), { capture: true, signal });
    scroller.addEventListener("scroll", () => this.handleScroll(), { signal, passive: true });
    owner.addEventListener("wheel", event => this.handleWheel(event), { capture: true, passive: false, signal });
    owner.addEventListener("resize", () => this.publishGutterGeometry(), { signal, passive: true });
    this.publishGutterGeometry();
  }

  get focusedLine() {
    return this.view.state.field(hoveredGutterLine, false) ?? null;
  }

  update(update) {
    if (update.geometryChanged || update.viewportChanged || update.docChanged) {
      this.publishGutterGeometry();
    }
  }

  destroy() {
    this.events.abort();
    this.resizeObserver?.disconnect();
    this.observedGutter = null;
    postGutterGeometry(null);
  }

  publishGutterGeometry() {
    const gutter = this.view.dom.querySelector(".cm-lineNumbers");
    if (gutter !== this.observedGutter) {
      if (this.observedGutter) this.resizeObserver?.unobserve(this.observedGutter);
      this.observedGutter = gutter;
      if (gutter) this.resizeObserver?.observe(gutter);
    }
    if (!(gutter instanceof HTMLElement)) {
      if (this.lastPublishedRectKey !== "null") {
        this.lastPublishedRectKey = "null";
        postGutterGeometry(null);
      }
      return;
    }
    const gutterRect = gutter.getBoundingClientRect();
    const scrollerRect = this.view.scrollDOM.getBoundingClientRect();
    const left = Math.max(0, gutterRect.left);
    const width = Math.max(0, gutterRect.width);
    const top = Math.max(0, scrollerRect.top);
    const height = Math.max(0, scrollerRect.height);
    const key = `${Math.round(left)}:${Math.round(top)}:${Math.round(width)}:${Math.round(height)}`;
    if (key === this.lastPublishedRectKey) return;
    this.lastPublishedRectKey = key;
    postGutterGeometry(width > 0 && height > 0 ? { left, top, width, height } : null);
  }

  lineNumberForEvent(event) {
    const direct = parsedLineNumber(visibleGutterElement(event.target), this.view.state.doc.lines);
    if (direct != null) return direct;
    return lineNumberAtClientY(this.view, event.clientY);
  }

  handlePointerMove(event) {
    if (!findLineNumbers(event.composedPath())) {
      this.clearFocus();
      return;
    }
    this.publishGutterGeometry();
    this.lastPointerY = event.clientY;
    this.setFocus(this.lineNumberForEvent(event));
  }

  handlePointerDown(event) {
    if (event.button !== 0 || event.shiftKey || event.metaKey || event.altKey || event.ctrlKey) return;
    if (!findLineNumbers(event.composedPath())) return;
    const lineNumber = this.focusedLine ?? this.lineNumberForEvent(event);
    if (lineNumber == null) return;
    const view = this.view;
    if (view.state.readOnly) return;
    const line = view.state.doc.line(lineNumber);
    const { scrollTop, scrollLeft } = view.scrollDOM;
    event.preventDefault();
    view.dispatch({
      selection: EditorSelection.cursor(line.from),
      userEvent: "select.pointer",
    });
    if (!view.hasFocus) view.focus();
    view.scrollDOM.scrollTo(scrollLeft, scrollTop);
  }

  handleScroll() {
    if (this.lastSteppedScrollTop != null &&
        Math.abs(this.view.scrollDOM.scrollTop - this.lastSteppedScrollTop) <= 1) {
      this.lastSteppedScrollTop = null;
      return;
    }
    this.lastSteppedScrollTop = null;
    if (this.focusedLine == null || this.lastPointerY == null) return;
    const hovered = lineNumberAtClientY(this.view, this.lastPointerY);
    if (hovered != null) this.setFocus(hovered);
  }

  handleWheel(event) {
    const { deltaX, deltaY, deltaMode } = event;
    if (!event.cancelable || event.defaultPrevented || event.ctrlKey || event.metaKey || event.shiftKey ||
        !deltaY || Math.abs(deltaX) > Math.abs(deltaY)) return;
    const path = event.composedPath();
    if (!path.includes(this.view.scrollDOM) || !findLineNumbers(path)) return;

    event.preventDefault();
    const scroller = this.view.scrollDOM;
    const now = performance.now();
    if (now - this.lastWheelTime > WHEEL_IDLE_RESET_MS) {
      this.wheelRemainder = 0;
      this.steppedInWheelStream = false;
    }
    this.lastWheelTime = now;

    const normalized = deltaMode === WheelEvent.DOM_DELTA_LINE
      ? deltaY * CONTINUOUS_WHEEL_STEP_PX
      : deltaMode === WheelEvent.DOM_DELTA_PAGE
        ? deltaY * Math.max(CONTINUOUS_WHEEL_STEP_PX, scroller.clientHeight)
        : deltaY;
    if (this.wheelRemainder !== 0 && Math.sign(normalized) !== Math.sign(this.wheelRemainder)) {
      this.wheelRemainder = 0;
      this.steppedInWheelStream = false;
    }
    this.wheelRemainder += normalized;

    let steps = 0;
    while (true) {
      const threshold = this.steppedInWheelStream ? CONTINUOUS_WHEEL_STEP_PX : 1;
      if (Math.abs(this.wheelRemainder) < threshold) break;
      const sign = this.wheelRemainder > 0 ? 1 : -1;
      steps += sign;
      this.steppedInWheelStream = true;
      const remaining = Math.max(0, Math.abs(this.wheelRemainder) - CONTINUOUS_WHEEL_STEP_PX);
      this.wheelRemainder = sign * remaining;
    }

    this.applyLineStep(steps, event.clientX, event.clientY, event);
  }

  stepFromNative(steps, clientX, clientY) {
    this.wheelRemainder = 0;
    this.steppedInWheelStream = false;
    if (!Number.isInteger(steps) || steps === 0) return false;
    this.applyLineStep(steps, clientX, clientY, null);
    return true;
  }

  applyLineStep(steps, clientX, clientY, domEvent) {
    const view = this.view;
    const scroller = view.scrollDOM;
    const lineHeight = Math.max(16, view.defaultLineHeight || 20);
    const scrollerRect = scroller.getBoundingClientRect();
    const hasPointer = (clientX !== 0 || clientY !== 0)
      && clientY >= scrollerRect.top && clientY <= scrollerRect.bottom;
    if (hasPointer) this.lastPointerY = clientY;

    const currentLine = this.focusedLine
      ?? (domEvent && hasPointer ? this.lineNumberForEvent(domEvent) : null)
      ?? (hasPointer ? lineNumberAtClientY(view, clientY) : null)
      ?? topVisibleLineNumber(view);
    if (steps === 0) {
      this.setFocus(currentLine);
      return;
    }

    const maxLine = view.state.doc.lines;
    const targetLine = Math.max(1, Math.min(maxLine, currentLine + steps));
    const maxScrollTop = Math.max(0, scroller.scrollHeight - scroller.clientHeight);
    let nextScrollTop = scroller.scrollTop;

    if (targetLine === currentLine) {
      this.wheelRemainder = 0;
      if (steps < 0 && targetLine === 1 && scroller.scrollTop > 0) nextScrollTop = 0;
      else if (steps > 0 && targetLine === maxLine && scroller.scrollTop < maxScrollTop) nextScrollTop = maxScrollTop;
    } else {
      const currentBlock = view.lineBlockAt(view.state.doc.line(currentLine).from);
      const targetBlock = view.lineBlockAt(view.state.doc.line(targetLine).from);
      const scaleY = view.scaleY || 1;
      let delta;
      if (hasPointer) {
        const anchorY = Math.max(
          scrollerRect.top + lineHeight * 0.5 * scaleY,
          Math.min(scrollerRect.bottom - lineHeight * 0.5 * scaleY, clientY),
        );
        const targetCenterY = view.documentTop + (targetBlock.top + lineHeight * 0.5) * scaleY;
        const aligned = (targetCenterY - anchorY) / scaleY;
        delta = steps > 0 ? Math.max(0, aligned) : Math.min(0, aligned);
      } else {
        delta = targetBlock.top - currentBlock.top;
      }
      nextScrollTop = Math.max(0, Math.min(maxScrollTop, Math.round(scroller.scrollTop + delta)));
    }

    if (nextScrollTop !== scroller.scrollTop) {
      this.lastSteppedScrollTop = nextScrollTop;
      scroller.scrollTop = nextScrollTop;
    }
    this.setFocus(targetLine);
  }

  setFocus(lineNumber) {
    const clamped = lineNumber == null
      ? null
      : Math.max(1, Math.min(this.view.state.doc.lines, lineNumber));
    if (this.focusedLine === clamped) return;
    this.view.dispatch({
      effects: setHoveredGutterLine.of(clamped),
      annotations: Transaction.addToHistory.of(false),
    });
  }

  clearFocus() {
    this.lastPointerY = null;
    this.wheelRemainder = 0;
    this.steppedInWheelStream = false;
    this.lastSteppedScrollTop = null;
    this.setFocus(null);
  }
});

export function stepGutterLines(view, steps, clientX, clientY) {
  return view.plugin(gutterLineController)?.stepFromNative(steps, clientX, clientY) ?? false;
}

export const gutterLineNavigation = [
  hoveredGutterLine,
  hoveredGutterLineDecorations,
  hoveredGutterMarkers,
  hoveredGutterAttribute,
  gutterLineController,
];
