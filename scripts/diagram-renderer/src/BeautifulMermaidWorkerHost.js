import {
  BEAUTIFUL_WORKER_SOURCE_GLOBAL,
  MermaidRenderError,
  diagnostic,
  errorMessage,
  staleRevisionError,
} from "./MermaidRenderSupport.js";

export class BeautifulMermaidWorkerHost {
  constructor(source, sourceURL, timeoutMS) {
    this.source = source;
    this.sourceURL = sourceURL;
    this.timeoutMS = timeoutMS;
    this.sourcePromise = null;
    this.assetLoads = 0;
    this.worker = null;
    this.workerURL = null;
    this.generation = 0;
    this.nextRequestID = 1;
    this.activeRevision = 0;
    this.pending = new Map();
    this.restartCount = 0;
  }

  setActiveRevision(revision) {
    this.activeRevision = revision;
    const staleRequests = [...this.pending.entries()]
      .filter(([, pending]) => pending.revision !== revision);
    if (staleRequests.length === 0) return;

    this.restartCount += 1;
    this.stopWorker();
    for (const [requestID, pending] of staleRequests) {
      this.pending.delete(requestID);
      clearTimeout(pending.timer);
      pending.reject(staleRevisionError());
    }

    // A revision change normally leaves only stale work. If a caller has
    // already queued current-revision work, move it to the fresh worker too.
    for (const [requestID, pending] of this.pending) {
      clearTimeout(pending.timer);
      pending.timer = this.watchdog(requestID);
      this.startWorker();
      this.worker.postMessage({
        requestID,
        revision: pending.revision,
        source: pending.source,
        options: pending.options,
      });
    }
  }

  async render(source, options, revision) {
    if (revision !== this.activeRevision) return Promise.reject(staleRevisionError());
    await this.ensureWorker();
    if (revision !== this.activeRevision) throw staleRevisionError();
    const requestID = this.nextRequestID++;
    return new Promise((resolve, reject) => {
      const timer = this.watchdog(requestID);
      this.pending.set(requestID, { revision, source, options, resolve, reject, timer });
      this.worker.postMessage({ requestID, revision, source, options });
    });
  }

  watchdog(requestID) {
    return setTimeout(() => {
      if (!this.pending.has(requestID)) return;
      this.restart(`Beautiful Mermaid layout exceeded ${this.timeoutMS} ms`);
    }, this.timeoutMS);
  }

  async ensureWorker() {
    if (this.worker) return;
    if (typeof this.source !== "string" || this.source.length === 0) {
      await this.loadSource();
    }
    if (!this.worker) this.startWorker();
  }

  startWorker() {
    if (this.worker) return;
    if (typeof this.source !== "string" || this.source.length === 0) {
      throw new MermaidRenderError("Beautiful Mermaid worker resource is unavailable", [
        diagnostic("worker_unavailable", "Beautiful Mermaid worker resource is unavailable"),
      ]);
    }
    const blob = new Blob([this.source], { type: "text/javascript" });
    this.workerURL = URL.createObjectURL(blob);
    this.worker = new Worker(this.workerURL);
    this.generation += 1;
    this.worker.addEventListener("message", (event) => this.receive(event.data));
    this.worker.addEventListener("error", (event) => {
      this.restart(event.message || "Beautiful Mermaid worker failed");
    });
  }

  loadSource() {
    if (typeof globalThis[BEAUTIFUL_WORKER_SOURCE_GLOBAL] === "string") {
      this.source = globalThis[BEAUTIFUL_WORKER_SOURCE_GLOBAL];
      return Promise.resolve();
    }
    if (this.sourcePromise) return this.sourcePromise;
    if (typeof this.sourceURL !== "string" || this.sourceURL.length === 0) {
      return Promise.reject(new MermaidRenderError(
        "Beautiful Mermaid worker resource is unavailable",
        [diagnostic("worker_unavailable", "Beautiful Mermaid worker resource is unavailable")]
      ));
    }

    this.assetLoads += 1;
    this.sourcePromise = new Promise((resolve, reject) => {
      const script = document.createElement("script");
      script.src = this.sourceURL;
      script.async = true;
      script.onload = () => {
        script.remove();
        const source = globalThis[BEAUTIFUL_WORKER_SOURCE_GLOBAL];
        if (typeof source !== "string" || source.length === 0) {
          reject(new Error("Local Beautiful Mermaid worker bundle exposed no source"));
          return;
        }
        this.source = source;
        resolve();
      };
      script.onerror = () => {
        script.remove();
        reject(new Error("Could not load the local Beautiful Mermaid worker bundle"));
      };
      document.head.append(script);
    }).catch((error) => {
      this.sourcePromise = null;
      throw new MermaidRenderError(errorMessage(error), [
        diagnostic("worker_bundle_failed", errorMessage(error)),
      ]);
    });
    return this.sourcePromise;
  }

  receive(message) {
    if (!message || !Number.isInteger(message.requestID)) return;
    const pending = this.pending.get(message.requestID);
    if (!pending) return;
    this.pending.delete(message.requestID);
    clearTimeout(pending.timer);
    if (message.revision !== pending.revision || message.revision !== this.activeRevision) {
      pending.reject(staleRevisionError());
      return;
    }
    if (message.ok && typeof message.svg === "string") {
      pending.resolve(message.svg);
    } else {
      pending.reject(new MermaidRenderError(message.error || "Beautiful Mermaid could not render the diagram", [
        diagnostic("beautiful_render_failed", message.error || "Beautiful Mermaid could not render the diagram"),
      ]));
    }
  }

  restart(reason) {
    this.restartCount += 1;
    this.stopWorker();
    for (const pending of this.pending.values()) {
      clearTimeout(pending.timer);
      pending.reject(new MermaidRenderError(reason, [diagnostic("worker_restarted", reason)]));
    }
    this.pending.clear();
  }

  stopWorker() {
    if (this.worker) this.worker.terminate();
    if (this.workerURL) URL.revokeObjectURL(this.workerURL);
    this.worker = null;
    this.workerURL = null;
  }

  inspect() {
    return {
      running: this.worker !== null,
      generation: this.generation,
      restarts: this.restartCount,
      pending: this.pending.size,
      activeRevision: this.activeRevision,
      sourceLoaded: typeof this.source === "string" && this.source.length > 0,
      assetLoads: this.assetLoads,
    };
  }
}
