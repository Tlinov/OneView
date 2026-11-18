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

export const secondaryCarets = layer({
  above: true,
  class: "oneview-secondary-carets",
  markers(view) {
    if (!view.hasFocus) return [];
    return view.state.selection.ranges.filter(range => range.empty && range !== view.state.selection.main)
      .flatMap(range => RectangleMarker.forRange(view, "cm-cursor", range));
  },
  update(update) { return update.selectionSet || update.docChanged || update.focusChanged || update.viewportChanged; },
});

export function clickAndDrag(editor) {
  return ViewPlugin.fromClass(class {
    constructor(view) {
      this.events = new AbortController();
      const options = { capture: true, signal: this.events.signal };
      const window = view.dom.ownerDocument.defaultView;
      let origin, dragged = false;
      view.dom.addEventListener("pointerdown", event => {
        editor.readingScrollRequest++;
        if (event.button !== 0) return;
        origin = event;
        dragged = false;
        view.dispatch({ effects: pointerSelection.of(true) });
        if (view.hasFocus || !view.state.selection.main.empty || event.shiftKey || event.metaKey) return;
        const caret = view.dom.ownerDocument.caretRangeFromPoint(event.clientX, event.clientY);
        const node = caret?.startContainer;
        if (node?.nodeType !== Node.TEXT_NODE || !view.contentDOM.contains(node) ||
            node.parentElement.closest("[contenteditable=false]")) return;
        // A reader can scroll far away from the parked caret. Place it under
        // the pointer before WebKit focuses the editable element.
        const { scrollTop, scrollLeft } = view.scrollDOM;
        view.dispatch({ selection: EditorSelection.cursor(view.posAtDOM(node, caret.startOffset)) });
        view.focus();
        view.scrollDOM.scrollTo(scrollLeft, scrollTop);
      }, options);
      view.dom.addEventListener("wheel", () => { editor.readingScrollRequest++; }, { ...options, passive: true });
      window.addEventListener("pointermove", event => {
        if (origin?.pointerId === event.pointerId &&
            Math.hypot(event.clientX - origin.clientX, event.clientY - origin.clientY) >= 3) dragged = true;
      }, options);
      const finish = event => {
        if (origin?.pointerId !== event.pointerId) return;
        origin = null;
        window.requestAnimationFrame(() => {
          if (!this.events.signal.aborted && !origin) view.dispatch({ effects: pointerSelection.of(false) });
        });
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
