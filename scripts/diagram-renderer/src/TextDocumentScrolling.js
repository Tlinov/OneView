import { ViewPlugin } from "@codemirror/view";

// Continuous-time exponential decay matching Swift SmoothWheelScrollPhysics (k = 11.0 s⁻¹).
const SMOOTH_DECAY_RATE = 11.0;
const SMOOTH_MIN_REMAINING = 0.15;
const SMOOTH_MIN_DT = 1 / 240;
const SMOOTH_MAX_DT = 1 / 20;

const controllers = new WeakMap();

export function smoothScrollDocument(view, deltaY, clientX, clientY) {
  const controller = controllers.get(view);
  if (controller) {
    controller.enqueue(deltaY, clientX, clientY);
  }
}

export function cancelSmoothDocumentScroll(view) {
  controllers.get(view)?.cancel();
}

// WebKit can scroll its composited layer ahead of CodeMirror's virtual lines.
// Move the editor's scroll offset on the rendering thread for each wheel delta,
// including the momentum deltas that macOS sends after the fingers lift.
export const documentScrolling = ViewPlugin.define(view => {
  const scroller = view.scrollDOM;
  const owner = scroller.ownerDocument.defaultView;
  let fractionX = 0, fractionY = 0;
  let smoothTarget = scroller;
  let smoothRemaining = 0;
  let smoothFrame = 0;
  let smoothLastTimestamp = 0;

  function cancelSmooth() {
    smoothRemaining = 0;
    smoothLastTimestamp = 0;
    if (smoothFrame) {
      owner.cancelAnimationFrame(smoothFrame);
      smoothFrame = 0;
    }
  }

  function applySmoothDelta(target, dy) {
    const maxTop = target.scrollHeight - target.clientHeight;
    if (maxTop <= 0) return false;
    const before = target.scrollTop;
    if ((dy < 0 && before <= 0) || (dy > 0 && before >= maxTop)) {
      fractionY = 0;
      return false;
    }
    const y = fractionY + dy;
    const step = Math.round(y);
    fractionY = y - step;
    if (step !== 0) {
      target.scrollBy({ left: 0, top: step, behavior: "instant" });
      if (target.scrollTop === before) {
        fractionY = 0;
        return false;
      }
    }
    return true;
  }

  function smoothStep(timestamp) {
    smoothFrame = 0;
    if (Math.abs(smoothRemaining) <= 0) {
      cancelSmooth();
      return;
    }
    const dt = smoothLastTimestamp
      ? Math.min(Math.max((timestamp - smoothLastTimestamp) / 1000, SMOOTH_MIN_DT), SMOOTH_MAX_DT)
      : 1 / 120;
    smoothLastTimestamp = timestamp;
    let delta;
    if (Math.abs(smoothRemaining) <= SMOOTH_MIN_REMAINING) {
      delta = smoothRemaining;
      smoothRemaining = 0;
    } else {
      delta = smoothRemaining * (1 - Math.exp(-SMOOTH_DECAY_RATE * dt));
      smoothRemaining -= delta;
      if (Math.abs(smoothRemaining) <= SMOOTH_MIN_REMAINING) {
        delta += smoothRemaining;
        smoothRemaining = 0;
      }
    }
    if (!applySmoothDelta(smoothTarget, delta) || Math.abs(smoothRemaining) <= 0) {
      cancelSmooth();
      return;
    }
    smoothFrame = owner.requestAnimationFrame(smoothStep);
  }

  function resolveSmoothTarget(clientX, clientY, dy) {
    if (typeof clientX === "number" && typeof clientY === "number") {
      const hit = scroller.ownerDocument.elementFromPoint(clientX, clientY);
      for (let node = hit; node && node !== scroller; node = node.parentElement) {
        if (!(node instanceof HTMLElement)) continue;
        const canY = dy < 0 ? node.scrollTop > 0 : node.scrollTop + node.clientHeight < node.scrollHeight;
        if (!canY) continue;
        const style = getComputedStyle(node);
        if (scrollable.has(style.overflowY)) return node;
      }
    }
    return scroller;
  }

  function enqueue(deltaY, clientX, clientY) {
    if (!Number.isFinite(deltaY) || Math.abs(deltaY) < 1e-4) return;
    const nextTarget = resolveSmoothTarget(clientX, clientY, deltaY);
    if (nextTarget !== smoothTarget) {
      cancelSmooth();
      fractionY = 0;
      smoothTarget = nextTarget;
    }
    if (smoothRemaining !== 0 && (deltaY > 0) !== (smoothRemaining > 0)) {
      smoothRemaining = 0;
      fractionY = 0;
    }
    const wasIdle = smoothRemaining === 0 && !smoothFrame;
    smoothRemaining += deltaY;
    if (wasIdle) {
      // Immediate first-frame slice matches Swift SmoothWheelScrollAnimator.
      const firstFraction = 1 - Math.exp(-SMOOTH_DECAY_RATE / 120);
      const firstDelta = smoothRemaining * firstFraction;
      smoothRemaining -= firstDelta;
      if (!applySmoothDelta(smoothTarget, firstDelta)) {
        cancelSmooth();
        return;
      }
    }
    if (Math.abs(smoothRemaining) > 0 && !smoothFrame) {
      smoothLastTimestamp = 0;
      smoothFrame = owner.requestAnimationFrame(smoothStep);
    }
  }

  function wheel(event) {
    cancelSmooth();
    const { deltaX, deltaY, deltaMode } = event;
    if (!event.cancelable || event.defaultPrevented || event.ctrlKey || event.metaKey || event.shiftKey ||
        !deltaY || Math.abs(deltaX) > Math.abs(deltaY)) return;
    const path = event.composedPath();
    if (!path.includes(scroller) || inLineNumbers(path) || nestedScrollerCanMove(path, view, deltaX, deltaY)) return;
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

  function cancelOnInput() {
    cancelSmooth();
  }

  controllers.set(view, { enqueue, cancel: cancelSmooth });

  // Keep the non-passive region on the stationary window. A listener on
  // scrolling content can leave newly exposed WebKit tiles on its fast path.
  owner.addEventListener("wheel", wheel, { capture: true, passive: false });
  owner.addEventListener("keydown", cancelOnInput, { capture: true });
  owner.addEventListener("pointerdown", cancelOnInput, { capture: true });
  return {
    destroy() {
      cancelSmooth();
      controllers.delete(view);
      owner.removeEventListener("wheel", wheel, true);
      owner.removeEventListener("keydown", cancelOnInput, true);
      owner.removeEventListener("pointerdown", cancelOnInput, true);
    },
  };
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

function inLineNumbers(path) {
  return path.some(node => node instanceof HTMLElement && node.classList.contains("cm-lineNumbers"));
}

const scrollable = new Set(["auto", "scroll", "overlay"]);
