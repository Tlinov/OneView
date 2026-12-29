import { clamp, validateViewportPayload } from "./TextDocumentEditorSupport.js";

const VIEWPORT_MEASURE_RETRY_INTERVAL_MS = 16;
const VIEWPORT_MEASURE_RETRY_LIMIT = 119;

export class TextDocumentViewport {
  constructor(view, parent) {
    this.view = view;
    this.parent = parent;
    this.preparedViewport = null;
    this.appliedViewportRevision = 0;
    this.cameraRemainder = { x: 0, y: 0 };
    this.initializeViewport();
  }

  prepareViewport(rawPayload) {
    const payload = validateViewportPayload(rawPayload);
    if (payload.revision <= this.appliedViewportRevision) {
      return { status: "stale", ...this.viewportState() };
    }
    if (this.preparedViewport?.revision > payload.revision) {
      return { status: "stale", ...this.viewportState() };
    }
    this.discardPreparedViewport();

    const scroller = this.view.scrollDOM;
    const content = this.view.contentDOM;
    const scrollerRect = scroller.getBoundingClientRect();
    const contentRect = content.getBoundingClientRect();
    const viewportWidth = scrollerRect.width;
    const viewportHeight = scrollerRect.height;
    const contentLeft = contentRect.left - scrollerRect.left + scroller.scrollLeft;
    const contentTop = contentRect.top - scrollerRect.top + scroller.scrollTop;
    const prepared = {
      ...payload,
      contentX: scroller.scrollLeft + payload.anchorX * viewportWidth - contentLeft,
      contentY: scroller.scrollTop + payload.anchorY * viewportHeight - contentTop,
      started: false,
      measureCompleted: false,
      measureRetryTimer: null,
      resolve: null,
      promise: null,
    };
    prepared.promise = new Promise((resolve) => { prepared.resolve = resolve; });
    this.preparedViewport = prepared;
    return { status: "prepared", ...this.viewportState() };
  }

  async commitViewport(revision) {
    if (!Number.isSafeInteger(revision) || revision <= 0) {
      throw new TypeError("Viewport revision must be a positive safe integer");
    }
    if (revision <= this.appliedViewportRevision) {
      return { status: "applied", ...this.viewportState() };
    }
    const prepared = this.preparedViewport;
    if (!prepared || prepared.revision !== revision) {
      return { status: "stale", ...this.viewportState() };
    }
    this.stagePreparedViewport(prepared);
    if (!this.parent.ownerDocument.hidden) await this.waitForNativeViewportTurn();
    if (this.preparedViewport !== prepared) {
      return { status: "stale", ...this.viewportState() };
    }
    this.measurePreparedViewport(prepared);
    return prepared.promise;
  }

  waitForDocumentLayout() {
    // A hidden staging view has no reliable display ticks. Flush CodeMirror's
    // pending layout now. The host still proves the painted frame after sizing.
    if (!this.parent.ownerDocument.hidden) return this.waitForNativeViewportTurn();
    this.view.requestMeasure();
    this.view.elementAtHeight(0);
    return Promise.resolve();
  }

  waitForNativeViewportTurn() {
    return new Promise(resolve => {
      const frame = requestAnimationFrame(() => { clearTimeout(timeout); resolve(); });
      const timeout = setTimeout(() => { cancelAnimationFrame(frame); resolve(); }, 50);
    });
  }

  viewportState() {
    const scroller = this.view.scrollDOM;
    const content = this.view.contentDOM;
    const scrollerRect = scroller.getBoundingClientRect();
    const visualViewport = globalThis.visualViewport;
    return {
      appliedRevision: this.appliedViewportRevision,
      preparedRevision: this.preparedViewport?.revision || 0,
      viewportWidth: scrollerRect.width,
      viewportHeight: scrollerRect.height,
      pageWidth: content.offsetWidth,
      scrollLeft: scroller.scrollLeft,
      scrollTop: scroller.scrollTop,
      scrollWidth: scroller.scrollWidth,
      scrollHeight: scroller.scrollHeight,
      visualWidth: visualViewport?.width || this.parent.clientWidth,
      visualHeight: visualViewport?.height || this.parent.clientHeight,
      scrollRemainderX: this.cameraRemainder.x,
      scrollRemainderY: this.cameraRemainder.y,
    };
  }

  initializeViewport() {
    const width = Math.max(1, globalThis.visualViewport?.width || this.parent.clientWidth || 1);
    const height = Math.max(1, globalThis.visualViewport?.height || this.parent.clientHeight || 1);
    document.documentElement.style.setProperty("--oneview-page-width", `${width}px`);
    this.setViewportSurfaceSize(width, height);
  }

  stagePreparedViewport(prepared) {
    if (prepared.started || this.preparedViewport !== prepared) return;
    prepared.started = true;
    const root = document.documentElement;
    root.style.setProperty("--oneview-page-width", `${prepared.pageWidth}px`);
    root.classList.toggle("oneview-compact-page", prepared.pageWidth <= 620);
    this.setViewportSurfaceSize(prepared.viewportWidth, prepared.viewportHeight);
    if (prepared.resetsCamera) {
      this.setCameraRemainder(
        prepared.restoredCameraX ?? 0,
        prepared.restoredCameraY ?? 0,
      );
    }
  }

  measurePreparedViewport(prepared) {
    if (!prepared.started || this.preparedViewport !== prepared) return;
    const measureRequest = {
      read: () => {
        const scroller = this.view.scrollDOM;
        const content = this.view.contentDOM;
        const scrollerRect = scroller.getBoundingClientRect();
        const contentRect = content.getBoundingClientRect();
        const contentLeft = contentRect.left - scrollerRect.left + scroller.scrollLeft;
        const contentTop = contentRect.top - scrollerRect.top + scroller.scrollTop;
        if (prepared.resetsCamera) {
          return {
            left: prepared.restoredScrollLeft
              ?? contentLeft + content.offsetWidth / 2 - scrollerRect.width / 2,
            top: prepared.restoredScrollTop ?? 0,
          };
        }
        return {
          left: contentLeft + prepared.contentX - prepared.anchorX * prepared.viewportWidth,
          top: contentTop + prepared.contentY - prepared.anchorY * prepared.viewportHeight,
        };
      },
      write: ({ left, top }) => {
        if (this.preparedViewport !== prepared) return;
        prepared.measureCompleted = true;
        this.clearViewportMeasureRetry(prepared);
        const scroller = this.view.scrollDOM;
        this.setScrollOffset(scroller, left, top);
        setTimeout(() => {
          if (this.preparedViewport !== prepared) return;
          if (prepared.resetsCamera && top > 0) {
            // Moving away from the top exposes virtual lines. CodeMirror may
            // adjust scrollTop after measuring them to preserve its old anchor.
            // Settle that layout before accepting an absolute saved position.
            this.view.requestMeasure();
            this.view.elementAtHeight(0);
            if (this.preparedViewport !== prepared) return;
            this.setScrollOffset(scroller, left, top);
          } else if (!prepared.resetsCamera) this.correctViewportCamera(prepared);
          this.appliedViewportRevision = prepared.revision;
          this.preparedViewport = null;
          prepared.resolve({ status: "applied", ...this.viewportState() });
        }, 0);
      },
    };
    this.scheduleViewportMeasure(prepared, measureRequest);
  }

  setScrollOffset(scroller, left, top) {
    scroller.scrollLeft = clamp(left, 0, Math.max(0, scroller.scrollWidth - scroller.clientWidth));
    scroller.scrollTop = clamp(top, 0, Math.max(0, scroller.scrollHeight - scroller.clientHeight));
  }

  setViewportSurfaceSize(width, height) {
    const viewportWidth = `${width}px`;
    const viewportHeight = `${height}px`;
    const rendererDocument = this.parent.ownerDocument;
    const viewportSurfaces = [rendererDocument.documentElement, rendererDocument.body, this.parent];
    for (const surface of viewportSurfaces) {
      surface.style.width = viewportWidth;
      surface.style.height = viewportHeight;
    }
  }

  scheduleViewportMeasure(prepared, measureRequest, attempt = 0) {
    if (this.preparedViewport !== prepared) return;
    this.clearViewportMeasureRetry(prepared);
    this.view.requestMeasure(measureRequest);
    this.view.elementAtHeight(0);
    if (this.preparedViewport !== prepared || prepared.measureCompleted) return;
    prepared.measureRetryTimer = setTimeout(() => {
      prepared.measureRetryTimer = null;
      if (this.preparedViewport !== prepared || prepared.measureCompleted) return;
      if (attempt < VIEWPORT_MEASURE_RETRY_LIMIT) {
        this.scheduleViewportMeasure(prepared, measureRequest, attempt + 1);
        return;
      }
      this.preparedViewport = null;
      prepared.resolve({ status: "failed", ...this.viewportState() });
    }, VIEWPORT_MEASURE_RETRY_INTERVAL_MS);
  }

  clearViewportMeasureRetry(prepared) {
    if (prepared.measureRetryTimer === null) return;
    clearTimeout(prepared.measureRetryTimer);
    prepared.measureRetryTimer = null;
  }

  correctViewportCamera(prepared) {
    const scroller = this.view.scrollDOM;
    for (let pass = 0; pass < 2; pass += 1) {
      const scrollerRect = scroller.getBoundingClientRect();
      const contentRect = this.view.contentDOM.getBoundingClientRect();
      const correctionX = contentRect.left - scrollerRect.left + prepared.contentX
        - prepared.anchorX * prepared.viewportWidth;
      const correctionY = contentRect.top - scrollerRect.top + prepared.contentY
        - prepared.anchorY * prepared.viewportHeight;
      scroller.scrollLeft = clamp(
        scroller.scrollLeft + correctionX,
        0,
        Math.max(0, scroller.scrollWidth - scroller.clientWidth),
      );
      scroller.scrollTop = clamp(
        scroller.scrollTop + correctionY,
        0,
        Math.max(0, scroller.scrollHeight - scroller.clientHeight),
      );
    }
    const scrollerRect = scroller.getBoundingClientRect();
    const contentRect = this.view.contentDOM.getBoundingClientRect();
    const remainderX = contentRect.left - scrollerRect.left + prepared.contentX
      - prepared.anchorX * prepared.viewportWidth;
    const remainderY = contentRect.top - scrollerRect.top + prepared.contentY
      - prepared.anchorY * prepared.viewportHeight;
    const candidateX = this.cameraRemainder.x - remainderX;
    const candidateY = this.cameraRemainder.y - remainderY;
    const previousScrollLeft = scroller.scrollLeft;
    const previousScrollTop = scroller.scrollTop;
    scroller.scrollLeft = clamp(
      previousScrollLeft - Math.round(candidateX),
      0,
      Math.max(0, scroller.scrollWidth - scroller.clientWidth),
    );
    scroller.scrollTop = clamp(
      previousScrollTop - Math.round(candidateY),
      0,
      Math.max(0, scroller.scrollHeight - scroller.clientHeight),
    );
    this.setCameraRemainder(
      subpixelRemainder(candidateX + scroller.scrollLeft - previousScrollLeft),
      subpixelRemainder(candidateY + scroller.scrollTop - previousScrollTop),
    );
  }

  setCameraRemainder(x, y) {
    this.cameraRemainder = {
      x: Number.isFinite(x) ? x : 0,
      y: Number.isFinite(y) ? y : 0,
    };
    this.view.dom.style.setProperty("--oneview-camera-x", `${this.cameraRemainder.x}px`);
    this.view.dom.style.setProperty("--oneview-camera-y", `${this.cameraRemainder.y}px`);
  }

  discardPreparedViewport() {
    const prepared = this.preparedViewport;
    if (!prepared) return;
    this.clearViewportMeasureRetry(prepared);
    this.preparedViewport = null;
    prepared.resolve({ status: "stale", ...this.viewportState() });
  }
}

function subpixelRemainder(value) {
  // A content edge can make the requested anchor displacement impossible.
  // Scroll owns every reachable whole pixel; CSS retains only quantization.
  return Number.isFinite(value) ? value - Math.round(value) : 0;
}
