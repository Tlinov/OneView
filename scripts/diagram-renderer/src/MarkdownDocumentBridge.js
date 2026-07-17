import { MarkdownBlockEditor } from "./MarkdownBlockEditor.js";

(() => {
  "use strict";

  const BRIDGE_VERSION = 1;
  const root = document.getElementById("document");
  const errorRegion = document.getElementById("document-error");
  const renderer = new globalThis.MermaidDiagramRenderer(globalThis.__ImagenRendererAssets);
  let pendingRevision = 0;
  let committedRevision = 0;
  let commitCount = 0;
  let committedSource = "";
  let committedBlocks = [];
  let rejectedSource = null;
  let lastError = null;
  const blockEditor = new MarkdownBlockEditor({
    root,
    marked,
    sanitize,
    onSourceChange: (source) => {
      committedSource = source;
      globalThis.webkit?.messageHandlers?.imagenDocument?.postMessage({ kind: "sourceChanged", source });
    },
    onFinish: (source) => update({
      version: BRIDGE_VERSION,
      revision: Math.max(pendingRevision, committedRevision) + 1,
      source,
    }),
  });

  async function update(payload) {
    validate(payload);
    if (payload.revision <= committedRevision || payload.revision < pendingRevision) {
      return { status: "stale", committedRevision };
    }

    pendingRevision = payload.revision;
    renderer.beginRevision(payload.revision);
    clearError();

    try {
      const documentBuild = buildDetachedDocument(payload.source);
      const codeBlocks = [...documentBuild.template.content.querySelectorAll("pre > code.language-mermaid")];
      const blockResults = new Array(codeBlocks.length);
      const renderErrors = [];

      await Promise.all(codeBlocks.map(async (code, index) => {
        const source = code.textContent || "";
        const host = document.createElement("div");
        host.className = "mermaid imagen-diagram";
        host.dataset.blockIndex = String(index);
        host.setAttribute("aria-busy", "true");
        code.parentElement.replaceWith(host);
        try {
          const result = await renderer.render(source, {
            revision: payload.revision,
            index,
            nonce: `${payload.revision}-${index}`,
          });
          if (payload.revision !== pendingRevision) return;
          renderer.mount(host, result);
          wireDiagramActions(host, index);
          host.removeAttribute("aria-busy");
          blockResults[index] = { ...result, source };
        } catch (error) {
          if (isStale(error) || payload.revision !== pendingRevision) return;
          renderer.mountError(host, source, error, () => requestSource(index));
          host.removeAttribute("aria-busy");
          renderErrors.push({ index, source, error });
          blockResults[index] = {
            engine: "error",
            svg: null,
            source,
            diagnostics: error?.diagnostics || [],
          };
        }
      }));

      if (payload.revision !== pendingRevision) {
        return { status: "stale", committedRevision };
      }
      if (renderErrors.length > 0 && committedRevision > 0) {
        const failure = renderErrors[0];
        showError(failure.error, failure.index);
        throw failure.error;
      }

      root.replaceChildren(documentBuild.template.content);
      committedBlocks = blockResults;
      committedSource = payload.source;
      committedRevision = payload.revision;
      commitCount += 1;
      rejectedSource = null;
      lastError = renderErrors.length > 0 ? errorText(renderErrors[0].error) : null;
      blockEditor.acceptDocument(payload.source, documentBuild.blocks);
      return { status: "committed", committedRevision, commitCount, engines: engines() };
    } catch (error) {
      if (payload.revision === pendingRevision) {
        rejectedSource = payload.source;
        lastError = errorText(error);
        showError(error, null);
      }
      throw error;
    }
  }

  function buildDetachedDocument(source) {
    return blockEditor.buildDocument(source);
  }

  function sanitize(fragment) {
    fragment.querySelectorAll("script,iframe,object,embed,link,base,meta").forEach((node) => node.remove());
    fragment.querySelectorAll("*").forEach((node) => {
      for (const attribute of [...node.attributes]) {
        const name = attribute.name.toLowerCase();
        const value = attribute.value.trim();
        const lower = value.toLowerCase();
        const fetchAttribute = name === "src" || name === "srcset" || name === "poster" || name === "data";
        if (
          name.startsWith("on") ||
          name === "style" ||
          lower.startsWith("javascript:") ||
          (fetchAttribute && /^https?:\/\//i.test(value))
        ) {
          node.removeAttribute(attribute.name);
        }
      }
    });
  }

  function inspect() {
    const hosts = [...root.querySelectorAll(".imagen-diagram")];
    const diagrams = hosts.map((host, index) => {
      const svg = host.shadowRoot?.querySelector("svg") || null;
      return {
        index,
        engine: host.dataset.engine || "pending",
        hasShadowRoot: host.shadowRoot !== null,
        svgPresent: svg !== null,
        ids: svg ? [...svg.querySelectorAll("[id]")].map((node) => node.id) : [],
        labels: svg ? [...svg.querySelectorAll("text,tspan")].map((node) => node.textContent?.trim()).filter(Boolean) : [],
        role: svg?.getAttribute("role") || null,
        ariaLabelledBy: svg?.getAttribute("aria-labelledby") || null,
      };
    });
    const rendererState = renderer.inspect();
    return {
      version: BRIDGE_VERSION,
      shellLoadCount: 1,
      navigationCount: 1,
      revision: pendingRevision,
      pendingRevision,
      committedRevision,
      commitCount,
      source: committedSource,
      pending: pendingRevision !== committedRevision,
      engines: engines(),
      diagrams,
      officialLoaded: rendererState.officialLoaded,
      renderer: rendererState,
      editor: blockEditor.inspect(),
      lastError,
      resourceURLs: performance.getEntriesByType("resource").map((entry) => entry.name),
    };
  }

  function svgForBlock(index) {
    return committedBlocks[index]?.svg || null;
  }

  function engines() {
    return committedBlocks.map((block) => block?.engine || "pending");
  }

  function validate(payload) {
    if (!payload || payload.version !== BRIDGE_VERSION) {
      throw new TypeError(`Unsupported ImagenDocumentBridge version; expected ${BRIDGE_VERSION}`);
    }
    if (!Number.isSafeInteger(payload.revision) || payload.revision <= 0) {
      throw new TypeError("Document revision must be a positive safe integer");
    }
    if (typeof payload.source !== "string") {
      throw new TypeError("Document source must be a string");
    }
  }

  function requestSource(blockIndex) {
    blockEditor.revealDiagramSource(blockIndex, rejectedSource);
  }

  function wireDiagramActions(host, blockIndex) {
    host.tabIndex = 0;
    host.addEventListener("contextmenu", (event) => {
      event.preventDefault();
      requestDiagramMenu(blockIndex, event.clientX, event.clientY);
    });
    host.addEventListener("keydown", (event) => {
      if (!(event.key === "ContextMenu" || (event.shiftKey && event.key === "F10"))) return;
      event.preventDefault();
      const bounds = host.getBoundingClientRect();
      requestDiagramMenu(blockIndex, bounds.left + 24, bounds.top + 24);
    });
  }

  function requestDiagramMenu(blockIndex, x, y) {
    globalThis.webkit?.messageHandlers?.imagenDocument?.postMessage({
      kind: "diagramMenu",
      blockIndex,
      x,
      y,
    });
  }

  function showError(error, blockIndex) {
    errorRegion.replaceChildren();
    const text = document.createElement("span");
    text.textContent = `Новая версия документа не показана: ${errorText(error)}`;
    const button = document.createElement("button");
    button.type = "button";
    button.textContent = "Редактировать блок";
    button.addEventListener("click", () => requestSource(blockIndex));
    errorRegion.append(text, button);
    errorRegion.hidden = false;
  }

  function clearError() {
    errorRegion.hidden = true;
    errorRegion.replaceChildren();
  }

  function isStale(error) {
    return Array.isArray(error?.diagnostics) && error.diagnostics.some((item) => item.code === "stale_revision");
  }

  function errorText(error) {
    return error instanceof Error ? error.message : String(error);
  }

  Object.defineProperty(globalThis, "ImagenDocumentBridge", {
    value: Object.freeze({
      version: BRIDGE_VERSION,
      update,
      inspect,
      beginEditing: (blockIndex, selectionOffset) => blockEditor.begin(blockIndex, selectionOffset),
      replaceActiveSource: (source) => blockEditor.replaceActiveSource(source),
      finishEditing: () => blockEditor.finish(),
      svgForBlock,
      analyzeDiagram: (source) => renderer.analyze(source),
    }),
    configurable: false,
    enumerable: true,
    writable: false,
  });
})();
