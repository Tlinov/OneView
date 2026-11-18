import { EditorSelection } from "@codemirror/state";
import { layer, RectangleMarker, ViewPlugin } from "@codemirror/view";
import { pointerSelection } from "./TextDocumentSourceBlocks.js";

const highlightName = "oneview-selected-text";

export const textSelection = ViewPlugin.fromClass(class {
  constructor(view) {
    this.view = view;
    this.highlight = new Highlight();
    CSS.highlights.set(highlightName, this.highlight);
    this.measure = { read: () => this.ranges(), write: (ranges) => {
      this.highlight.clear();
      for (const range of ranges) this.highlight.add(range);
    }};
    view.requestMeasure(this.measure);
  }

  update(update) {
    if (update.selectionSet || update.viewportChanged || update.docChanged || update.geometryChanged
      || update.focusChanged || update.transactions.some(tr => tr.effects.length)) {
      this.view.requestMeasure(this.measure);
    }
  }

  ranges() {
    const view = this.view;
    const selected = view.state.selection.ranges.filter(range => !range.empty);
    if (!selected.length) return [];
    const output = [];
    const owner = view.contentDOM.ownerDocument;
    const walker = owner.createTreeWalker(view.contentDOM, NodeFilter.SHOW_TEXT);
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      if (!node.length || !node.parentElement.closest(".cm-line")) continue;
      const boundary = node.parentElement.closest("[contenteditable=false]");
      const widget = boundary !== view.contentDOM ? boundary : null;
      if (widget && !widget.dataset.oneviewSourceFrom) continue;
      const start = widget ? Number(widget.dataset.oneviewSourceFrom) : view.posAtDOM(node, 0);
      const end = widget ? Number(widget.dataset.oneviewSourceTo) : start + node.length;
      for (const selection of selected) {
        if (selection.from >= end || selection.to <= start) continue;
        const range = owner.createRange();
        range.setStart(node, widget ? 0 : Math.max(0, selection.from - start));
        range.setEnd(node, widget ? node.length : Math.min(node.length, selection.to - start));
        output.push(range);
      }
    }
    return output;
  }

  destroy() {
    if (CSS.highlights.get(highlightName) === this.highlight) CSS.highlights.delete(highlightName);
  }
});

// Keep WebKit's real DOM selection for input, accessibility and the IME.
// Paint the insertion point from that same editor selection on the layout frame.
export const documentCarets = layer({
  above: true,
  class: "cm-cursorLayer",
  markers(view) {
    if (view.state.readOnly) return [];
    const { main, ranges } = view.state.selection;
    return ranges.filter(range => range.empty).flatMap(range => RectangleMarker.forRange(
      view, range === main ? "cm-cursor cm-cursor-primary" : "cm-cursor cm-cursor-secondary", range
    ));
  },
  update(update, dom) {
    if (update.selectionSet || update.focusChanged) {
      dom.style.animationName = dom.style.animationName === "cm-blink" ? "cm-blink2" : "cm-blink";
    }
    return update.selectionSet || update.docChanged || update.focusChanged || update.viewportChanged ||
      update.startState.readOnly !== update.state.readOnly;
  },
});

// One logical line can wrap for several screens. Mark just the row containing the caret.
export const sourceActiveRow = layer({
  above: false,
  markers(view) {
    const range = view.state.selection.main;
    if (!view.hasFocus || !range.empty) return [];
    const [caret] = RectangleMarker.forRange(view, "oneview-source-row", range);
    if (!caret) return [];
    const height = view.defaultLineHeight;
    const width = (view.contentDOM.offsetLeft + view.contentDOM.scrollWidth) * view.scaleX;
    return [new RectangleMarker(caret.className, 0, caret.top + (caret.height - height) / 2, width, height)];
  },
  update(update) {
    return update.selectionSet || update.focusChanged || update.docChanged || update.viewportChanged;
  },
});

function pressedCaret(view, event) {
  if (event.pointerType !== "mouse" || event.shiftKey || event.metaKey || event.altKey || event.ctrlKey ||
      view.state.readOnly || view.compositionStarted || !view.contentDOM.contains(event.target) ||
      event.target.closest("[contenteditable=false], button, input, select, textarea")) return null;
  const hit = view.posAndSideAtCoords({ x: event.clientX, y: event.clientY });
  if (!hit) return null;
  const selection = view.state.selection.main;
  // Preserve native dragging of existing selected text.
  if (!selection.empty && hit.pos >= selection.from && hit.pos <= selection.to) return null;
  return EditorSelection.cursor(hit.pos, hit.assoc);
}

export function clickAndDrag(editor) {
  return ViewPlugin.fromClass(class {
    constructor(view) {
      this.events = new AbortController();
      const options = { capture: true, signal: this.events.signal };
      const window = view.dom.ownerDocument.defaultView;
      let origin, pressedText = false, dragged = false;
      view.dom.addEventListener("pointerdown", event => {
        editor.readingScrollRequest++;
        if (event.button !== 0) return;
        origin = event;
        dragged = false;
        const caret = pressedCaret(view, event);
        pressedText = caret !== null && !event.target.closest("[role=link]");
        if (!caret) {
          view.dispatch({ effects: pointerSelection.of(true) });
          return;
        }
        // Hit-test the displayed glyph before focus or Markdown can change its layout.
        // select.pointer also synchronizes the DOM selection before WebKit takes focus.
        const { scrollTop, scrollLeft } = view.scrollDOM;
        view.dispatch({ selection: caret, effects: pointerSelection.of(true), userEvent: "select.pointer" });
        if (!view.hasFocus) {
          view.focus();
          view.scrollDOM.scrollTo(scrollLeft, scrollTop);
        }
      }, options);
      view.dom.addEventListener("wheel", () => { editor.readingScrollRequest++; }, { ...options, passive: true });
      window.addEventListener("pointermove", event => {
        if (origin?.pointerId === event.pointerId &&
            Math.hypot(event.clientX - origin.clientX, event.clientY - origin.clientY) >= 3) dragged = true;
      }, options);
      const finish = event => {
        if (origin?.pointerId !== event.pointerId) return;
        origin = null;
        const release = () => {
          if (!this.events.signal.aborted && !origin) view.dispatch({ effects: pointerSelection.of(false) });
        };
        if (pressedText) release();
        else window.requestAnimationFrame(release); // Interactive widgets handle their click before the preview changes.
      };
      window.addEventListener("pointerup", finish, options);
      window.addEventListener("pointercancel", finish, options);
      view.dom.addEventListener("click", event => {
        if (event.detail && dragged) {
          event.preventDefault();
          event.stopImmediatePropagation();
        }
        dragged = false;
      }, options);
    }

    destroy() {
      this.events.abort();
    }
  });
}
