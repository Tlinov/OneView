import { ViewPlugin } from "@codemirror/view";

// WebKit can scroll its composited layer ahead of CodeMirror's virtual lines.
// Move the editor's scroll offset on the rendering thread for each wheel delta,
// including the momentum deltas that macOS sends after the fingers lift.
export const documentScrolling = ViewPlugin.define(view => {
  const scroller = view.scrollDOM;
  const owner = scroller.ownerDocument.defaultView;
  let fractionX = 0, fractionY = 0;

  function wheel(event) {
    const { deltaX, deltaY, deltaMode } = event;
    if (!event.cancelable || event.defaultPrevented || event.ctrlKey || event.metaKey || event.shiftKey ||
        !deltaY || Math.abs(deltaX) > Math.abs(deltaY)) return;
    const path = event.composedPath();
    if (!path.includes(scroller) || nestedScrollerCanMove(path, view, deltaX, deltaY)) return;
    const maxTop = scroller.scrollHeight - scroller.clientHeight;
    if (deltaY < 0 ? scroller.scrollTop <= 0 : scroller.scrollTop >= maxTop) {
      fractionX = fractionY = 0;
      return;
    }

    event.preventDefault();
    const lines = deltaMode === WheelEvent.DOM_DELTA_LINE;
    const pages = deltaMode === WheelEvent.DOM_DELTA_PAGE;
    const x = fractionX + deltaX * (lines ? view.defaultCharacterWidth : pages ? scroller.clientWidth : 1);
    const y = fractionY + deltaY * (lines ? view.defaultLineHeight : pages ? scroller.clientHeight : 1);
    // WebKit rounds programmatic scrolling to whole CSS pixels. Keep slow
    // trackpad motion instead of rounding away every individual event.
    const left = Math.round(x), top = Math.round(y);
    fractionX = x - left;
    fractionY = y - top;
    scroller.scrollBy({ left, top, behavior: "instant" });
  }

  // Keep the non-passive region on the stationary window. A listener on
  // scrolling content can leave newly exposed WebKit tiles on its fast path.
  owner.addEventListener("wheel", wheel, { capture: true, passive: false });
  return { destroy() { owner.removeEventListener("wheel", wheel, true); } };
});

function nestedScrollerCanMove(path, view, dx, dy) {
  for (const node of path) {
    if (node === view.contentDOM || node === view.scrollDOM) break;
    if (!(node instanceof HTMLElement)) continue;
    const canY = dy < 0 ? node.scrollTop > 0 : node.scrollTop + node.clientHeight < node.scrollHeight;
    const canX = dx < 0 ? node.scrollLeft > 0 : dx > 0 && node.scrollLeft + node.clientWidth < node.scrollWidth;
    if (!canY && !canX) continue;
    const style = getComputedStyle(node);
    if ((canY && scrollable.has(style.overflowY)) || (canX && scrollable.has(style.overflowX))) return true;
  }
  return false;
}

const scrollable = new Set(["auto", "scroll", "overlay"]);
