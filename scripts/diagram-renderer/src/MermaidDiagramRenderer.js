import { BeautifulMermaidWorkerHost } from "./BeautifulMermaidWorkerHost.js";
import { analyzeCompatibility } from "./MermaidCompatibility.js";
import { SVGCache } from "./MermaidSVGCache.js";
import { prepareAccessibleSVG } from "./MermaidSVGPolicy.js";
import {
  BEAUTIFUL_VERSION,
  CACHE_LIMIT_BYTES,
  FONT,
  LAYOUT_PROFILE,
  MermaidRenderError,
  OFFICIAL_VERSION,
  RENDERER_VERSION,
  WORKER_TIMEOUT_MS,
  diagnostic,
  diagnosticCodes,
  errorMessage,
  firstDiagnosticCode,
  hashSource,
  isStaleError,
} from "./MermaidRenderSupport.js";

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
    * { box-sizing:border-box; scrollbar-width:none; }
    *::-webkit-scrollbar { display:none; width:0; height:0; }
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


Object.defineProperty(globalThis, "MermaidDiagramRenderer", {
  value: MermaidDiagramRenderer,
  configurable: false,
  enumerable: false,
  writable: false,
});
