(() => {
  "use strict";

  const RENDERER_VERSION = "oneview-hybrid-2";
  const BEAUTIFUL_VERSION = "beautiful-mermaid@1.1.3+65f4e0ab";
  const OFFICIAL_VERSION = "mermaid@11.12.0";
  const FONT = "-apple-system, BlinkMacSystemFont, 'SF Pro Text', sans-serif";
  const LAYOUT_PROFILE = "oneview-document-v1";
  const CACHE_LIMIT_BYTES = 16 * 1024 * 1024;
  const WORKER_TIMEOUT_MS = 8_000;
  const BEAUTIFUL_WORKER_SOURCE_GLOBAL = "__OneViewBeautifulMermaidWorkerSource";

  class MermaidRenderError extends Error {
    constructor(message, diagnostics = []) {
      super(message);
      this.name = "MermaidRenderError";
      this.diagnostics = diagnostics;
    }
  }

  class SVGCache {
    constructor(limitBytes) {
      this.limitBytes = limitBytes;
      this.entries = new Map();
      this.totalBytes = 0;
      this.hits = 0;
      this.misses = 0;
    }

    get(key) {
      const entry = this.entries.get(key);
      if (!entry) {
        this.misses += 1;
        return null;
      }
      this.entries.delete(key);
      this.entries.set(key, entry);
      this.hits += 1;
      return entry.value;
    }

    set(key, value) {
      const bytes = new TextEncoder().encode(value.svg).byteLength;
      if (bytes > this.limitBytes) return;
      const prior = this.entries.get(key);
      if (prior) {
        this.totalBytes -= prior.bytes;
        this.entries.delete(key);
      }
      this.entries.set(key, { bytes, value });
      this.totalBytes += bytes;
      while (this.totalBytes > this.limitBytes) {
        const oldestKey = this.entries.keys().next().value;
        const oldest = this.entries.get(oldestKey);
        this.entries.delete(oldestKey);
        this.totalBytes -= oldest.bytes;
      }
    }

    inspect() {
      return {
        entries: this.entries.size,
        bytes: this.totalBytes,
        limitBytes: this.limitBytes,
        hits: this.hits,
        misses: this.misses,
      };
    }
  }

  class BeautifulMermaidWorkerHost {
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

  class MermaidDiagramRenderer {
    constructor(assets) {
      if (!assets || typeof assets.officialMermaidURL !== "string") {
        throw new Error("MermaidDiagramRenderer requires local renderer assets");
      }
      this.assets = assets;
      this.cache = new SVGCache(CACHE_LIMIT_BYTES);
      const workerTimeout = Number.isFinite(assets.workerTimeoutMS) && assets.workerTimeoutMS > 0
        ? assets.workerTimeoutMS
        : WORKER_TIMEOUT_MS;
      this.worker = new BeautifulMermaidWorkerHost(
        assets.beautifulWorkerSource,
        assets.beautifulWorkerURL,
        workerTimeout
      );
      this.officialPromise = null;
      this.inflight = new Map();
      this.coalescedRenders = 0;
      this.officialBundleLoads = 0;
      this.renderCount = 0;
      this.lastBeautifulFailureCode = null;
    }

    beginRevision(revision) {
      this.worker.setActiveRevision(revision);
    }

    analyze(source) {
      return analyzeCompatibility(source);
    }

    async render(source, context) {
      if (!context?.vocabulary) {
        throw new MermaidRenderError("Text renderer vocabulary is unavailable", [
          diagnostic("vocabulary_missing", "Text renderer vocabulary is unavailable"),
        ]);
      }
      const startedAt = performance.now();
      const analysis = this.analyze(source);
      const preferredEngine = analysis.supported && analysis.fullyConsumed ? "beautiful" : "official";
      const sourceHash = await hashSource(source);
      this.renderCount += 1;

      try {
        const result = await this.renderWithEngine(preferredEngine, source, sourceHash, context, analysis);
        return { ...result, durationMS: performance.now() - startedAt };
      } catch (error) {
        if (preferredEngine !== "beautiful" || isStaleError(error)) throw error;
        this.lastBeautifulFailureCode = firstDiagnosticCode(
          error,
          "beautiful_render_failed"
        );
        const fallbackDiagnostic = diagnostic(
          "beautiful_runtime_fallback",
          `Beautiful Mermaid failed after compatibility analysis: ${errorMessage(error)}`
        );
        const fallbackAnalysis = {
          ...analysis,
          diagnostics: [...analysis.diagnostics, fallbackDiagnostic],
        };
        try {
          const result = await this.renderWithEngine("official", source, sourceHash, context, fallbackAnalysis);
          return { ...result, durationMS: performance.now() - startedAt };
        } catch (officialError) {
          throw new MermaidRenderError(
            `Beautiful Mermaid: ${errorMessage(error)}; official Mermaid: ${errorMessage(officialError)}`,
            [...(error?.diagnostics || []), ...(officialError?.diagnostics || [])]
          );
        }
      }
    }

    async renderWithEngine(engine, source, sourceHash, context, analysis) {
      const version = engine === "beautiful" ? BEAUTIFUL_VERSION : OFFICIAL_VERSION;
      const accessibilityProfile = JSON.stringify([
        context.vocabulary.diagramTitle,
        context.vocabulary.diagramDescriptionBeautiful,
        context.vocabulary.diagramDescriptionOfficial,
      ]);
      const cacheKey = `${RENDERER_VERSION}|${version}|${sourceHash}|${FONT}|${LAYOUT_PROFILE}|${accessibilityProfile}`;
      const cached = this.cache.get(cacheKey);
      if (cached) {
        return {
          ...cached,
          diagnostics: analysis.diagnostics,
          analysis,
          cacheHit: true,
          sourceHash,
        };
      }

      const inflightKey = `${cacheKey}|revision:${context.revision}`;
      const existing = this.inflight.get(inflightKey);
      if (existing) {
        this.coalescedRenders += 1;
        const value = await existing;
        return {
          ...value,
          diagnostics: analysis.diagnostics,
          analysis,
          cacheHit: false,
          coalesced: true,
          sourceHash,
        };
      }

      const work = (async () => {
        const rawSVG = engine === "beautiful"
          ? await this.worker.render(source, OneViewDiagramTheme.workerOptions, context.revision)
          : await this.renderOfficial(source, context);
        const svg = prepareAccessibleSVG(
          rawSVG,
          engine,
          sourceHash,
          context.vocabulary
        );
        const value = { engine, svg };
        this.cache.set(cacheKey, value);
        return value;
      })();
      this.inflight.set(inflightKey, work);
      let value;
      try {
        value = await work;
      } finally {
        this.inflight.delete(inflightKey);
      }
      return {
        ...value,
        diagnostics: analysis.diagnostics,
        analysis,
        cacheHit: false,
        coalesced: false,
        sourceHash,
      };
    }

    async renderOfficial(source, context) {
      const mermaid = await this.loadOfficial();
      const renderID = `oneview-mermaid-${context.revision}-${context.index}-${context.nonce}`;
      const detachedContainer = document.createElement("div");
      detachedContainer.style.cssText = "position:fixed;left:-100000px;top:0;visibility:hidden;pointer-events:none;contain:layout style paint";
      document.body.append(detachedContainer);
      try {
        const result = await mermaid.render(renderID, source, detachedContainer);
        if (!result || typeof result.svg !== "string" || result.svg.length === 0) {
          throw new Error("Official Mermaid returned an empty SVG");
        }
        return result.svg;
      } catch (error) {
        throw new MermaidRenderError(errorMessage(error), [
          diagnostic("official_render_failed", errorMessage(error)),
        ]);
      } finally {
        detachedContainer.remove();
      }
    }

    loadOfficial() {
      if (this.officialPromise) return this.officialPromise;
      this.officialBundleLoads += 1;
      this.officialPromise = new Promise((resolve, reject) => {
        const script = document.createElement("script");
        script.src = this.assets.officialMermaidURL;
        script.async = true;
        script.onload = () => {
          script.remove();
          const mermaid = globalThis.mermaid;
          if (!mermaid || typeof mermaid.render !== "function") {
            reject(new Error("Local official Mermaid bundle did not expose its renderer"));
            return;
          }
          mermaid.initialize(OneViewDiagramTheme.officialOptions);
          resolve(mermaid);
        };
        script.onerror = () => {
          script.remove();
          reject(new Error("Could not load the local official Mermaid fallback"));
        };
        document.head.append(script);
      }).catch((error) => {
        this.officialPromise = null;
        throw new MermaidRenderError(errorMessage(error), [
          diagnostic("official_bundle_failed", errorMessage(error)),
        ]);
      });
      return this.officialPromise;
    }

    mount(host, result) {
      const shadow = host.attachShadow({ mode: "open" });
      const style = document.createElement("style");
      style.textContent = OneViewDiagramTheme.shadowStyle;
      const canvas = document.createElement("div");
      canvas.className = "diagram-canvas";
      canvas.innerHTML = result.svg;
      shadow.append(style, canvas);
      host.dataset.engine = result.engine;
      host.dataset.sourceHash = result.sourceHash;
      host.dataset.cacheHit = String(result.cacheHit);
      return shadow;
    }

    failure(error, fallbackCode = "diagram_render_failed") {
      return Object.freeze({
        diagnosticCodes: Object.freeze(diagnosticCodes(error, fallbackCode)),
      });
    }

    mountError(host, source, failure, openSource, vocabulary) {
      const shadow = host.attachShadow({ mode: "open" });
      const style = document.createElement("style");
      style.textContent = OneViewDiagramTheme.shadowStyle;
      const panel = document.createElement("section");
      panel.className = "diagram-error";
      panel.setAttribute("role", "alert");
      const title = document.createElement("strong");
      title.textContent = vocabulary.diagramFailureTitle;
      const message = document.createElement("p");
      message.textContent = vocabulary.diagramFailureMessage;
      const button = document.createElement("button");
      button.type = "button";
      button.textContent = vocabulary.diagramOpenSource;
      button.addEventListener("click", openSource);
      const details = document.createElement("details");
      const summary = document.createElement("summary");
      summary.textContent = vocabulary.diagramShowSource;
      const code = document.createElement("pre");
      code.textContent = source;
      details.append(summary, code);
      panel.append(title, message, button, details);
      shadow.append(style, panel);
      host.dataset.engine = "error";
      host.dataset.diagnosticCodes = failure.diagnosticCodes.join(",");
      return shadow;
    }

    inspect() {
      return {
        version: RENDERER_VERSION,
        beautifulVersion: BEAUTIFUL_VERSION,
        officialVersion: OFFICIAL_VERSION,
        officialLoaded: this.officialPromise !== null && Boolean(globalThis.mermaid),
        officialBundleLoads: this.officialBundleLoads,
        renderCount: this.renderCount,
        inflight: this.inflight.size,
        coalescedRenders: this.coalescedRenders,
        lastBeautifulFailureCode: this.lastBeautifulFailureCode,
        worker: this.worker.inspect(),
        cache: this.cache.inspect(),
      };
    }
  }

  const OneViewDiagramTheme = Object.freeze({
    workerOptions: Object.freeze({
      bg: "var(--oneview-diagram-paper, #f7f7f5)",
      fg: "var(--oneview-diagram-ink, #202124)",
      muted: "var(--oneview-diagram-muted, #6c7076)",
      line: "var(--oneview-diagram-muted, #6c7076)",
      surface: "var(--oneview-diagram-soft, rgba(30,32,36,.055))",
      border: "var(--oneview-diagram-line, rgba(30,32,36,.12))",
      accent: "var(--oneview-diagram-accent, #317d98)",
      font: "SF Pro Text",
      transparent: true,
      padding: 32,
      nodeSpacing: 28,
      layerSpacing: 46,
      componentSpacing: 34,
      interactive: true,
    }),
    officialOptions: Object.freeze({
      startOnLoad: false,
      securityLevel: "strict",
      suppressErrorRendering: true,
      theme: "base",
      fontFamily: FONT,
      flowchart: { htmlLabels: false, useMaxWidth: true },
      sequence: { useMaxWidth: true },
      gantt: { useMaxWidth: true },
      themeVariables: {
        fontFamily: FONT,
        background: "#f7f7f5",
        primaryColor: "#f0f0ed",
        primaryTextColor: "#202124",
        primaryBorderColor: "#cfd1d2",
        secondaryColor: "#eceeec",
        secondaryTextColor: "#202124",
        secondaryBorderColor: "#cfd1d2",
        tertiaryColor: "#f7f7f5",
        tertiaryTextColor: "#202124",
        tertiaryBorderColor: "#cfd1d2",
        lineColor: "#6c7076",
        textColor: "#202124",
        mainBkg: "#f0f0ed",
        nodeBorder: "#cfd1d2",
        clusterBkg: "#f7f7f5",
        clusterBorder: "#cfd1d2",
        edgeLabelBackground: "#f7f7f5",
        taskBkgColor: "#e4ecef",
        taskBorderColor: "#317d98",
        taskTextColor: "#202124",
        activeTaskBkgColor: "#d9e7ec",
        activeTaskBorderColor: "#317d98",
        gridColor: "#cfd1d2",
      },
    }),
    shadowStyle: `
      :host { display:block; color:var(--ink); --diagram-font:${FONT};
        --oneview-diagram-paper:var(--paper,#f7f7f5); --oneview-diagram-ink:var(--ink,#202124);
        --oneview-diagram-muted:var(--muted,#6c7076); --oneview-diagram-line:var(--line,rgba(30,32,36,.12));
        --oneview-diagram-soft:var(--soft,rgba(30,32,36,.055)); --oneview-diagram-accent:var(--accent,#317d98); }
      * { box-sizing:border-box; }
      .diagram-canvas { width:100%; overflow:auto; padding:4px; }
      svg { display:block; width:max(100%,var(--oneview-svg-width,100%)); max-width:none; height:auto; margin:auto; overflow:visible;
        background:transparent !important; font-family:var(--diagram-font); }
      :where(svg text,svg tspan,svg .label,svg .nodeLabel,svg .messageText,svg .loopText,
      svg .titleText,svg .sectionTitle,svg .taskText,svg .grid .tick text) {
        fill:var(--oneview-diagram-ink); color:var(--oneview-diagram-ink);
        font-family:var(--diagram-font); }
      :where(svg .labelBkg,svg .edgeLabel rect) {
        fill:var(--oneview-diagram-paper); background:var(--oneview-diagram-paper); }
      :where(svg .node rect,svg .node circle,svg .node ellipse,svg .node polygon,svg .node path,
      svg .cluster rect,svg .actor,svg .entityBox,svg .classGroup rect) {
        fill:var(--oneview-diagram-soft); stroke:var(--oneview-diagram-line); stroke-width:1px; }
      :where(svg .node[data-shape="rectangle"] rect,svg .node[data-shape="rounded"] rect,
      svg .actor,svg .entityBox,svg .classGroup rect) { rx:8px; ry:8px; }
      :where(svg .node[data-shape="diamond"] polygon) {
        fill:var(--oneview-diagram-soft); stroke:var(--oneview-diagram-accent); }
      :where(svg .subgraph > rect,svg .cluster > rect) { rx:12px; ry:12px; }
      :where(svg .subgraph > rect:first-of-type,svg .cluster > rect:first-of-type) { fill:transparent; }
      :where(svg .node text,svg .node tspan) { font-weight:560; letter-spacing:-.01em; }
      :where(svg .edgePath path,svg .flowchart-link,svg .messageLine0,svg .messageLine1,
      svg .relationshipLine,svg .transition,svg .grid .tick line,svg .edge) {
        stroke:var(--oneview-diagram-muted); stroke-width:1.2px;
        stroke-linecap:round; stroke-linejoin:round; }
      :where(svg polyline.edge) { fill:none; }
      :where(svg marker path,svg marker polygon,svg .arrowheadPath) {
        fill:var(--oneview-diagram-accent); stroke:var(--oneview-diagram-accent); }
      :where(svg .task,svg .task0,svg .task1,svg .task2,svg .task3) {
        fill:color-mix(in srgb,var(--oneview-diagram-accent) 18%,var(--oneview-diagram-soft));
        stroke:var(--oneview-diagram-accent); }
      :where(svg .done0,svg .done1,svg .done2,svg .done3) { opacity:.62; }
      .diagram-error { padding:18px 20px; border:1px solid var(--line); border-radius:12px;
        background:var(--soft); color:var(--ink); font:14px/1.5 var(--diagram-font); }
      .diagram-error strong { font-size:15px; }
      .diagram-error p { margin:.45rem 0 .8rem; color:var(--muted); }
      .diagram-error button { border:1px solid var(--line); border-radius:999px; padding:7px 12px;
        color:var(--ink); background:var(--paper); font:inherit; cursor:pointer; }
      .diagram-error details { margin-top:12px; color:var(--muted); }
      .diagram-error summary { cursor:pointer; }
      .diagram-error pre { overflow:auto; white-space:pre-wrap; color:var(--ink); }
    `,
  });

  function analyzeCompatibility(source) {
    const tokens = tokenize(source);
    const content = tokens.filter((token) => token.kind === "content");
    const consumedTokens = tokens.filter((token) => token.kind === "comment");
    const diagnostics = tokens
      .filter((token) => token.kind === "directive")
      .map((token) => diagnostic(
        "unsupported_directive",
        `Mermaid directive on line ${token.line} requires official Mermaid`,
        token.line,
        token.column
      ));
    if (content.length === 0) {
      diagnostics.push(diagnostic("empty_source", "The Mermaid block is empty", 1));
      return analysisResult("unknown", false, tokens, consumedTokens, diagnostics);
    }

    const header = content[0];
    const headerType = detectHeader(header.text);
    if (!headerType.supported) {
      diagnostics.push(diagnostic(
        "unsupported_diagram_type",
        `Diagram type “${headerType.type}” requires official Mermaid`,
        header.line
      ));
      return {
        diagramType: headerType.type,
        supported: false,
        fullyConsumed: false,
        tokenCount: tokens.length,
        consumedTokens: consumedTokens.map(publicToken),
        diagnostics,
      };
    }

    consumedTokens.push(header);
    const body = content.slice(1);
    const state = {
      stack: [],
      namespaceOpen: false,
      classBody: false,
      entityBody: false,
      stateReferences: new Set(),
      stateAliases: new Set(),
      flowNodes: new Map(),
      sequenceActors: new Map(),
    };
    for (const token of body) {
      const consumption = consumeLine(headerType.type, token.text, state);
      const kind = typeof consumption === "string" ? consumption : null;
      if (kind) {
        consumedTokens.push({ ...token, syntax: kind });
      } else {
        const issue = consumption?.diagnostic;
        diagnostics.push(diagnostic(
          issue?.code || "unconsumed_syntax",
          issue?.message || `Beautiful Mermaid does not fully consume line ${token.line}; using official Mermaid`,
          token.line,
          token.column
        ));
      }
    }

    if (state.stack.length > 0 || state.namespaceOpen || state.classBody || state.entityBody) {
      diagnostics.push(diagnostic(
        "unclosed_construct",
        "Beautiful Mermaid input contains an unclosed block; using official Mermaid",
        content[content.length - 1].line
      ));
    }
    const fullyConsumed = diagnostics.length === 0 && consumedTokens.length === tokens.filter((t) => t.kind !== "blank").length;
    return {
      diagramType: headerType.type,
      supported: true,
      fullyConsumed,
      tokenCount: tokens.length,
      consumedTokens: consumedTokens.sort((a, b) => a.index - b.index).map(publicToken),
      diagnostics,
    };
  }

  function tokenize(source) {
    const lines = String(source).replace(/\r\n?/g, "\n").split("\n");
    let offset = 0;
    return lines.map((raw, index) => {
      const leading = raw.match(/^\s*/)[0].length;
      const text = raw.trim();
      const kind = text.length === 0
        ? "blank"
        : text.startsWith("%%{")
          ? "directive"
          : text.startsWith("%%")
            ? "comment"
            : "content";
      const token = {
        index,
        line: index + 1,
        column: leading + 1,
        start: offset + leading,
        end: offset + raw.length,
        text,
        kind,
      };
      offset += raw.length + 1;
      return token;
    });
  }

  function detectHeader(header) {
    if (/^(?:graph|flowchart)\s+(?:TD|TB|LR|BT|RL)$/i.test(header)) return { type: "flowchart", supported: true };
    if (/^stateDiagram(?:-v2)?$/i.test(header)) return { type: "state", supported: true };
    if (/^sequenceDiagram$/i.test(header)) return { type: "sequence", supported: true };
    if (/^classDiagram$/i.test(header)) return { type: "class", supported: true };
    if (/^erDiagram$/i.test(header)) return { type: "er", supported: true };
    if (/^xychart(?:-beta)?(?:\s+horizontal)?$/i.test(header)) return { type: "xychart", supported: true };
    return { type: header.split(/[\s;]/, 1)[0] || "unknown", supported: false };
  }

  function consumeLine(type, line, state) {
    const metadata = consumeAccessibilityMetadata(line);
    if (metadata) return metadata;
    switch (type) {
      case "flowchart": return consumeFlowchartLine(line, state);
      case "state": return consumeStateLine(line, state);
      case "sequence": return consumeSequenceLine(line, state);
      case "class": return consumeClassLine(line, state);
      case "er": return consumeERLine(line, state);
      case "xychart": return consumeXYLine(line);
      default: return null;
    }
  }

  function consumeAccessibilityMetadata(line) {
    if (!/^acc(?:Title|Descr)(?:\s*:|\s*\{)/.test(line)) return null;
    return incompatible(
      "unsupported_accessibility_metadata",
      "Mermaid accessibility metadata requires official Mermaid"
    );
  }

  function consumeFlowchartLine(line, state) {
    if (/^direction\s+(?:TD|TB|LR|BT|RL)$/i.test(line) && state.stack.length > 0) return "direction";
    if (/^subgraph\s+.+$/.test(line)) {
      state.stack.push("subgraph");
      return "subgraph_start";
    }
    if (line === "end" && state.stack.at(-1) === "subgraph") {
      state.stack.pop();
      return "subgraph_end";
    }
    if (line === "end") {
      return incompatible(
        "unconsumed_syntax",
        "Flowchart end does not close an open subgraph; using official Mermaid"
      );
    }
    return consumeFlowNodeLine(line, state);
  }

  function consumeFlowNodeLine(line, state) {
    let group = consumeNodeGroup(line, 0);
    if (!group) return null;
    const nodes = [...group.nodes];
    let cursor = skipSpace(line, group.cursor);
    if (cursor === line.length) return consumeFlowNodeSemantics(nodes, state);
    let edgeCount = 0;
    while (cursor < line.length) {
      cursor = consumeArrow(line, cursor);
      if (cursor < 0) return null;
      group = consumeNodeGroup(line, cursor);
      if (!group) return null;
      nodes.push(...group.nodes);
      cursor = skipSpace(line, group.cursor);
      edgeCount += 1;
    }
    return edgeCount > 0 ? consumeFlowNodeSemantics(nodes, state) : null;
  }

  function consumeNodeGroup(line, start) {
    let node = consumeNode(line, start);
    if (!node) return null;
    const nodes = [node];
    let cursor = node.cursor;
    while (true) {
      cursor = skipSpace(line, cursor);
      if (line[cursor] !== "&") return { cursor, nodes };
      node = consumeNode(line, skipSpace(line, cursor + 1));
      if (!node) return null;
      nodes.push(node);
      cursor = node.cursor;
    }
  }

  function consumeNode(line, start) {
    let cursor = skipSpace(line, start);
    const nodeStart = cursor;
    const id = line.slice(cursor).match(/^[A-Za-z0-9_-]+/);
    if (!id) return null;
    cursor += id[0].length;
    const pairs = [
      ["(((", ")))"], ["([", "])"], ["((", "))"], ["[[", "]]"], ["[(", ")]"],
      ["[/", "\\]"], ["[\\", "/]"], [">", "]"], ["{{", "}}"], ["[", "]"], ["(", ")"], ["{", "}"],
    ];
    let explicit = false;
    for (const [open, close] of pairs) {
      if (!line.startsWith(open, cursor)) continue;
      const closeAt = line.indexOf(close, cursor + open.length);
      if (closeAt < 0) return null;
      cursor = closeAt + close.length;
      explicit = true;
      break;
    }
    return {
      cursor,
      id: id[0],
      explicit,
      definition: explicit ? line.slice(nodeStart, cursor) : null,
    };
  }

  function consumeFlowNodeSemantics(nodes, state) {
    for (const node of nodes) {
      const hasPriorDefinition = state.flowNodes.has(node.id);
      const priorDefinition = state.flowNodes.get(node.id);
      if (
        node.explicit &&
        hasPriorDefinition &&
        (priorDefinition === null || priorDefinition !== node.definition)
      ) {
        return incompatible(
          "semantic_node_redefinition",
          `Node “${node.id}” is defined after Beautiful Mermaid already created it; using official Mermaid`
        );
      }
      if (!hasPriorDefinition) state.flowNodes.set(node.id, node.definition);
    }
    return "node_or_edge";
  }

  function consumeArrow(line, start) {
    let cursor = skipSpace(line, start);
    const direct = line.slice(cursor).match(/^(?:<)?(?:-->|-\.->|==>|---|-\.-|===)/);
    if (direct) {
      cursor += direct[0].length;
      if (line[cursor] === "|") {
        const close = line.indexOf("|", cursor + 1);
        if (close < 0) return -1;
        cursor = close + 1;
      }
      return skipSpace(line, cursor);
    }
    const embedded = line.slice(cursor).match(/^(?:<)?(?:--|-\.|==)\s+.+?\s+(?:-->|---|\.->|-\.-|==>|===)/);
    return embedded ? skipSpace(line, cursor + embedded[0].length) : -1;
  }

  function consumeStateLine(line, state) {
    if (/^direction\s+(?:TD|TB|LR|BT|RL)$/i.test(line)) return "direction";
    const group = line.match(/^state\s+(?:"[^"]+"\s+as\s+)?([\w\p{L}]+)\s*\{$/u);
    if (group) {
      const hasAlias = /^state\s+"/.test(line);
      if (hasAlias && !consumeStateAlias(group[1], state)) return null;
      state.stack.push("state");
      return "state_start";
    }
    if (line === "}" && state.stack.at(-1) === "state") {
      state.stack.pop();
      return "state_end";
    }
    const alias = line.match(/^state\s+"[^"]+"\s+as\s+([\w\p{L}]+)$/u);
    if (alias) return consumeStateAlias(alias[1], state) ? "state_alias" : null;
    const transition = line.match(/^(\[\*\]|[\w\p{L}-]+)\s*-->\s*(\[\*\]|[\w\p{L}-]+)(?:\s*:\s*.+)?$/u);
    if (transition) {
      for (const identifier of transition.slice(1)) {
        if (identifier !== "[*]") state.stateReferences.add(identifier);
      }
      return "transition";
    }
    return null;
  }

  function consumeStateAlias(identifier, state) {
    if (state.stateReferences.has(identifier) || state.stateAliases.has(identifier)) return false;
    state.stateAliases.add(identifier);
    return true;
  }

  function consumeSequenceLine(line, state) {
    const actor = line.match(/^(?:participant|actor)\s+(\S+?)(?:\s+as\s+.+)?$/);
    if (actor) {
      const existing = state.sequenceActors.get(actor[1]);
      if (existing && !(existing.origin === "declared" && existing.signature === line)) {
        return incompatible(
          "semantic_late_actor_declaration",
          `Actor “${actor[1]}” is declared after Beautiful Mermaid already created it; using official Mermaid`
        );
      }
      state.sequenceActors.set(actor[1], { origin: "declared", signature: line });
      return "actor";
    }
    const note = line.match(/^Note\s+(?:left of|right of|over)\s+([^:]+):\s*.+$/i);
    if (note) {
      for (const identifier of note[1].split(",").map((item) => item.trim()).filter(Boolean)) {
        consumeSequenceActorReference(identifier, state);
      }
      return "note";
    }
    const block = line.match(/^(loop|alt|opt|par|critical|break)(?:\s+.*)?$/);
    if (block) {
      state.stack.push("sequence");
      return "block_start";
    }
    if (/^(?:else|and)(?:\s+.*)?$/.test(line) && state.stack.at(-1) === "sequence") return "block_divider";
    if (line === "end" && state.stack.at(-1) === "sequence") {
      state.stack.pop();
      return "block_end";
    }
    const message = line.match(/^(\S+?)\s*(?:->>|-->>|-\)|--\)|-x|--x|->|-->)\s*[+-]?(\S+?)\s*:\s*.+$/);
    if (message) {
      consumeSequenceActorReference(message[1], state);
      consumeSequenceActorReference(message[2], state);
      return "message";
    }
    return null;
  }

  function consumeSequenceActorReference(identifier, state) {
    if (!state.sequenceActors.has(identifier)) {
      state.sequenceActors.set(identifier, { origin: "inferred", signature: null });
    }
  }

  function consumeClassLine(line, state) {
    if (state.classBody) {
      if (line === "}") {
        state.classBody = false;
        return "class_end";
      }
      return fullyConsumesClassMember(line) ? "class_member" : null;
    }
    const namespace = line.match(/^namespace\s+(\S+)\s*\{$/);
    if (namespace && !isPlainClassIdentifier(namespace[1])) {
      return incompatibleClassIdentifier(namespace[1]);
    }
    if (namespace && !state.namespaceOpen) {
      state.namespaceOpen = true;
      return "namespace_start";
    }
    if (line === "}" && state.namespaceOpen) {
      state.namespaceOpen = false;
      return "namespace_end";
    }
    const classBlock = line.match(/^class\s+(\S+?)(?:\s*~\w+~)?\s*\{$/);
    if (classBlock && !isPlainClassIdentifier(classBlock[1])) {
      return incompatibleClassIdentifier(classBlock[1]);
    }
    if (classBlock) {
      state.classBody = true;
      return "class_start";
    }
    const annotation = line.match(/^class\s+(\S+?)\s*\{\s*<<\w+>>\s*\}$/);
    if (annotation && !isPlainClassIdentifier(annotation[1])) {
      return incompatibleClassIdentifier(annotation[1]);
    }
    if (annotation) return "class_annotation";
    const declaration = line.match(/^class\s+(\S+?)(?:\s*~\w+~)?$/);
    if (declaration && !isPlainClassIdentifier(declaration[1])) {
      return incompatibleClassIdentifier(declaration[1]);
    }
    if (declaration) return "class";
    const relationship = consumeClassRelationship(line);
    if (relationship) return relationship;
    const inlineMember = line.match(/^(\S+?)\s*:\s*(.+)$/);
    if (inlineMember && fullyConsumesClassMember(inlineMember[2])) {
      return isPlainClassIdentifier(inlineMember[1])
        ? "class_member_inline"
        : incompatibleClassIdentifier(inlineMember[1]);
    }
    return null;
  }

  function isPlainClassIdentifier(identifier) {
    return /^[\p{L}_][\p{L}\p{N}_-]*$/u.test(identifier);
  }

  function incompatibleClassIdentifier(identifier) {
    return incompatible(
      "semantic_class_display_label",
      `Class identifier “${identifier}” carries syntax Beautiful Mermaid renders as literal text; using official Mermaid`
    );
  }

  function consumeERLine(line, state) {
    if (state.entityBody) {
      if (line === "}") {
        state.entityBody = false;
        return "entity_end";
      }
      return fullyConsumesERAttribute(line) ? "attribute" : null;
    }
    if (/^\S+\s*\{$/.test(line)) {
      state.entityBody = true;
      return "entity_start";
    }
    if (fullyConsumesERRelationship(line)) return "relationship";
    return null;
  }

  function fullyConsumesClassMember(line) {
    if (/^<<\w+>>$/.test(line)) return true;
    const member = line.trim().replace(/;$/, "");
    if (member.length === 0) return false;
    if (/^[+\-#~]?[\w\p{L}.$*<>-]+\([^)]*\)(?:\s+\S.*)?$/u.test(member)) return true;
    return /^[+\-#~]?(?:[\w\p{L}.$*<>-]+\s+)?[\w\p{L}.$*<>-]+$/u.test(member);
  }

  function consumeClassRelationship(line) {
    const relationship = line.match(/^(\S+?)\s+(?:"[^"]*"\s+)?(?:<\|--|<\|\.\.|\*--|o--|-->|--\*|--o|--\|>|\.\.>|\.\.\|>|<--|<\.\.|--)\s+(?:"[^"]*"\s+)?(\S+?)(?:\s*:\s*.+)?$/);
    if (!relationship) return null;
    const incompatibleIdentifier = relationship.slice(1).find((identifier) => !isPlainClassIdentifier(identifier));
    return incompatibleIdentifier
      ? incompatibleClassIdentifier(incompatibleIdentifier)
      : "relationship";
  }

  function fullyConsumesERAttribute(line) {
    const match = line.match(/^\S+\s+\S+(?:\s+(.+))?$/);
    if (!match) return false;
    if (!match[1]) return true;
    const rest = match[1].trim();
    const comment = rest.match(/(?:^|\s)"[^"]*"$/);
    const constraints = (comment ? rest.slice(0, comment.index).trim() : rest).split(/\s+/).filter(Boolean);
    const quoteCount = (rest.match(/"/g) || []).length;
    if (quoteCount !== (comment ? 2 : 0)) return false;
    return constraints.every((item) => /^(?:PK|FK|UK)$/i.test(item));
  }

  function fullyConsumesERRelationship(line) {
    const cardinality = "(?:\\|\\||o\\||\\|o|\\}\\||\\|\\{|o\\{|\\{o)";
    return new RegExp(`^\\S+\\s+${cardinality}(?:--|\\.\\.)${cardinality}\\s+\\S+\\s*:\\s*.+$`).test(line);
  }

  function consumeXYLine(line) {
    if (/^title\s+"[^"]+"$/.test(line)) return "title";
    const categories = line.match(/^x-axis\s+(?:"[^"]*"\s*)?\[([^\]]+)\]$/);
    if (categories) {
      const items = parseXYCategories(categories[1]);
      if (!items) return null;
      if (items.some((item) => item.quoted)) {
        return incompatible(
          "semantic_quoted_xy_category",
          "Beautiful Mermaid preserves Mermaid category quotes as visible text; using official Mermaid"
        );
      }
      return "x_categories";
    }
    if (/^[xy]-axis\s+(?:"[^"]*"\s+)?-?\d+(?:\.\d+)?\s*-->\s*-?\d+(?:\.\d+)?$/.test(line)) return "axis_range";
    if (/^y-axis\s+"[^"]+"$/.test(line)) return "axis_title";
    const series = line.match(/^(?:bar|line)\s+\[([^\]]+)\]$/);
    if (series && series[1].split(",").every((value) => Number.isFinite(Number(value.trim())))) return "series";
    return null;
  }

  function parseXYCategories(source) {
    const items = [];
    let start = 0;
    let quoted = false;
    for (let index = 0; index <= source.length; index += 1) {
      const character = source[index];
      if (character === '"' && source[index - 1] !== "\\") quoted = !quoted;
      if (index < source.length && (character !== "," || quoted)) continue;
      if (quoted) return null;
      const value = source.slice(start, index).trim();
      if (!value) return null;
      items.push({ value, quoted: value.startsWith('"') && value.endsWith('"') });
      start = index + 1;
    }
    return items.length > 0 ? items : null;
  }

  function incompatible(code, message) {
    return { diagnostic: { code, message } };
  }

  function analysisResult(type, supported, tokens, consumedTokens, diagnostics) {
    return {
      diagramType: type,
      supported,
      fullyConsumed: false,
      tokenCount: tokens.length,
      consumedTokens: consumedTokens.map(publicToken),
      diagnostics,
    };
  }

  function publicToken(token) {
    return {
      line: token.line,
      column: token.column,
      start: token.start,
      end: token.end,
      kind: token.syntax || token.kind,
    };
  }

  function diagnostic(code, _message, line = null, column = null) {
    return { severity: "warning", code, line, column };
  }

  function staleRevisionError() {
    return new MermaidRenderError("Discarded stale diagram revision", [
      diagnostic("stale_revision", "Diagram work belongs to an obsolete document revision"),
    ]);
  }

  function prepareAccessibleSVG(rawSVG, engine, hash, vocabulary) {
    const documentNode = new DOMParser().parseFromString(rawSVG, "image/svg+xml");
    if (documentNode.querySelector("parsererror")) {
      throw new MermaidRenderError("Renderer returned malformed SVG", [
        diagnostic("invalid_svg", "Renderer returned malformed SVG"),
      ]);
    }
    const svg = documentNode.documentElement;
    if (svg.localName !== "svg") throw new MermaidRenderError("Renderer returned no SVG root");
    if (engine === "official") normalizeOfficialPalette(svg);
    svg.querySelectorAll("script,iframe,object,embed").forEach((node) => node.remove());
    svg.querySelectorAll("style").forEach((node) => {
      if (hasUnsafeStyleURL(node.textContent) || /@import\b/i.test(node.textContent)) node.remove();
    });
    [svg, ...svg.querySelectorAll("*")].forEach((node) => {
      for (const attribute of [...node.attributes]) {
        const name = attribute.name.toLowerCase();
        const value = attribute.value.trim();
        const lower = value.toLowerCase();
        const linkAttribute = name === "href" || name === "xlink:href" || name === "src";
        const paintAttribute = [
          "fill", "stroke", "filter", "clip-path", "mask",
          "marker", "marker-start", "marker-mid", "marker-end",
        ].includes(name);
        if (
          name.startsWith("on") ||
          lower.startsWith("javascript:") ||
          (linkAttribute && value !== "" && !value.startsWith("#")) ||
          ((paintAttribute || name === "style") && hasUnsafeStyleURL(value))
        ) {
          node.removeAttribute(attribute.name);
        }
      }
    });
    const titleID = `oneview-title-${hash.slice(0, 12)}`;
    const descID = `oneview-desc-${hash.slice(0, 12)}`;
    const directChildren = [...svg.children];
    const authoredTitle = directChildren
      .find((node) => node.localName === "title" && node.textContent.trim())
      ?.textContent.trim();
    const authoredDescription = directChildren
      .find((node) => node.localName === "desc" && node.textContent.trim())
      ?.textContent.trim();
    directChildren
      .filter((node) => node.localName === "title" || node.localName === "desc")
      .forEach((node) => node.remove());
    const title = documentNode.createElementNS("http://www.w3.org/2000/svg", "title");
    title.id = titleID;
    title.textContent = authoredTitle || vocabulary.diagramTitle;
    const desc = documentNode.createElementNS("http://www.w3.org/2000/svg", "desc");
    desc.id = descID;
    desc.textContent = authoredDescription
      || (engine === "beautiful"
        ? vocabulary.diagramDescriptionBeautiful
        : vocabulary.diagramDescriptionOfficial);
    svg.prepend(desc);
    svg.prepend(title);
    svg.setAttribute("role", "img");
    svg.setAttribute("aria-labelledby", `${titleID} ${descID}`);
    svg.setAttribute("data-oneview-engine", engine);
    const viewBox = (svg.getAttribute("viewBox") || "").trim().split(/[\s,]+/).map(Number);
    if (viewBox.length === 4 && Number.isFinite(viewBox[2]) && viewBox[2] > 0 && viewBox[2] <= 1200) {
      svg.style.setProperty("--oneview-svg-width", `${Math.ceil(viewBox[2])}px`);
    }
    svg.removeAttribute("height");
    svg.removeAttribute("width");
    return new XMLSerializer().serializeToString(svg);
  }

  function hasUnsafeStyleURL(value) {
    const source = String(value || "");
    const urls = source.matchAll(/url\(\s*(['"]?)(.*?)\1\s*\)/gi);
    for (const match of urls) {
      if (!match[2].trim().startsWith("#")) return true;
    }
    return false;
  }

  function normalizeOfficialPalette(svg) {
    const palette = new Map([
      ["#202124", "var(--ink, #202124)"],
      ["#000", "var(--ink, #202124)"],
      ["#f7f7f5", "var(--paper, #f7f7f5)"],
      ["#eeeeee", "var(--soft, rgba(30,32,36,.055))"],
      ["#f0f0ed", "var(--soft, rgba(30,32,36,.055))"],
      ["#cfd1d2", "var(--line, rgba(30,32,36,.12))"],
      ["#6c7076", "var(--muted, #6c7076)"],
      ["#003163", "var(--ink, #202124)"],
      ["#317d98", "var(--accent, #317d98)"],
      ["#e4ecef", "color-mix(in srgb,var(--accent, #317d98) 18%,var(--soft, rgba(30,32,36,.055)))"],
      ["#d9e7ec", "color-mix(in srgb,var(--accent, #317d98) 24%,var(--soft, rgba(30,32,36,.055)))"],
      ["#ff8888", "color-mix(in srgb,var(--accent, #317d98) 42%,var(--soft, rgba(30,32,36,.055)))"],
    ]);
    const colorPattern = /#(?:202124|f7f7f5|6c7076|eeeeee|f0f0ed|cfd1d2|003163|e4ecef|317d98|d9e7ec|ff8888|000)(?![0-9a-f])/gi;
    const replace = (value) => value.replace(colorPattern, (color) => palette.get(color.toLowerCase()) || color);
    for (const node of [svg, ...svg.querySelectorAll("*")]) {
      for (const attribute of [...node.attributes]) {
        const normalized = replace(attribute.value);
        if (normalized !== attribute.value) node.setAttribute(attribute.name, normalized);
      }
      if (node.localName === "style" && node.textContent) node.textContent = replace(node.textContent);
    }
  }

  async function hashSource(source) {
    const data = new TextEncoder().encode(source);
    if (globalThis.crypto?.subtle) {
      const digest = await globalThis.crypto.subtle.digest("SHA-256", data);
      return [...new Uint8Array(digest)].map((byte) => byte.toString(16).padStart(2, "0")).join("");
    }
    let hash = 2166136261;
    for (const byte of data) {
      hash ^= byte;
      hash = Math.imul(hash, 16777619);
    }
    return `fnv1a-${(hash >>> 0).toString(16).padStart(8, "0")}`;
  }

  function skipSpace(text, cursor) {
    while (cursor < text.length && /\s/.test(text[cursor])) cursor += 1;
    return cursor;
  }

  function isStaleError(error) {
    return error instanceof MermaidRenderError && error.diagnostics.some((item) => item.code === "stale_revision");
  }

  function errorMessage(error) {
    return error instanceof Error ? error.message : String(error);
  }

  function diagnosticCodes(error, fallbackCode) {
    const codes = Array.isArray(error?.diagnostics)
      ? error.diagnostics.map((item) => item?.code)
      : [];
    const stable = [...new Set(codes.filter((code) => (
      typeof code === "string" && /^[a-z][a-z0-9_]*$/u.test(code)
    )))];
    return stable.length > 0 ? stable : [fallbackCode];
  }

  function firstDiagnosticCode(error, fallbackCode) {
    return diagnosticCodes(error, fallbackCode)[0];
  }

  Object.defineProperty(globalThis, "MermaidDiagramRenderer", {
    value: MermaidDiagramRenderer,
    configurable: false,
    enumerable: false,
    writable: false,
  });
})();
