import { MarkdownBlockEditor } from "./MarkdownBlockEditor.js";

(() => {
  "use strict";

  const BRIDGE_VERSION = 3;
  const root = document.getElementById("document");
  const errorRegion = document.getElementById("document-error");
  const renderer = new globalThis.MermaidDiagramRenderer(globalThis.__ImagenRendererAssets);
  let pendingRevision = 0;
  let pendingDocumentID = "";
  let committedRevision = 0;
  let committedDocumentID = "test-document";
  let visibleDocumentID = committedDocumentID;
  let visibleGeneration = 0;
  let committedContext = defaultDocumentContext();
  let editorContext = committedContext;
  let commitCount = 0;
  let committedSource = "";
  let committedBlocks = [];
  let rejectedSource = null;
  let rejectedContext = null;
  let pendingEditorRequest = null;
  let lastError = null;
  const blockEditor = new MarkdownBlockEditor({
    root,
    marked,
    sanitize,
    onSourceChange: (source) => {
      committedSource = source;
      if (pendingDocumentID === editorContext.documentID) {
        pendingRevision = Math.max(pendingRevision, committedRevision) + 1;
        pendingDocumentID = editorContext.documentID;
        renderer.beginRevision(pendingRevision);
      }
      globalThis.webkit?.messageHandlers?.imagenDocument?.postMessage({
        kind: "sourceChanged",
        documentID: editorContext.documentID,
        revision: Math.max(pendingRevision, committedRevision),
        source,
        ...visibleState(),
      });
    },
    onFinish: finishEditor,
    onReferenceAction: (reference) => {
      globalThis.webkit?.messageHandlers?.imagenDocument?.postMessage({
        kind: "referenceActivated",
        documentID: editorContext.documentID,
        reference,
      });
    },
    onEditorError: (error, blockIndex) => showEditorError(error, blockIndex),
    liveEditorURL: globalThis.__ImagenRendererAssets.markdownLiveEditorURL,
  });

  function finishEditor(source) {
    const context = editorContext;
    const revision = Math.max(pendingRevision, committedRevision) + 1;
    if (pendingDocumentID && pendingDocumentID !== editorContext.documentID) {
      const result = { status: "stale", committedRevision, ...visibleState() };
      reportEditorUpdate("editorUpdateComplete", context, revision, source, result);
      return Promise.resolve(result);
    }
    return update({
      version: BRIDGE_VERSION,
      documentID: context.documentID,
      revision,
      source,
      editingProfile: context.editingProfile,
      documentBaseURL: context.documentBaseURL,
      resourceBaseURL: context.resourceBaseURL,
    }).then((result) => {
      reportEditorUpdate("editorUpdateComplete", context, revision, source, result);
      return result;
    }).catch((error) => {
      reportEditorUpdate("editorUpdateFailed", context, revision, source, {
        status: "failed",
        error: errorText(error),
        ...visibleState(),
      });
      throw error;
    });
  }

  async function update(rawPayload) {
    const payload = validate(rawPayload);
    if (payload.revision <= committedRevision || payload.revision < pendingRevision) {
      return { status: "stale", committedRevision, ...visibleState() };
    }

    pendingRevision = payload.revision;
    pendingDocumentID = payload.documentID;
    renderer.beginRevision(payload.revision);
    clearError();
    let failedBlockIndex = null;

    try {
      const documentBuild = buildDetachedDocument(payload.source, payload);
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
          if (isObsolete(payload)) return;
          renderer.mount(host, result);
          wireDiagramActions(host, index);
          host.removeAttribute("aria-busy");
          blockResults[index] = { ...result, source };
        } catch (error) {
          if (isStale(error) || isObsolete(payload)) return;
          renderer.mountError(host, source, error, () => activateSource(index));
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

      if (isObsolete(payload)) {
        return { status: "stale", committedRevision, ...visibleState() };
      }
      if (renderErrors.length > 0 && committedRevision > 0) {
        const failure = renderErrors[0];
        failedBlockIndex = failure.index;
        throw failure.error;
      }

      root.replaceChildren(documentBuild.template.content);
      committedBlocks = blockResults;
      committedSource = payload.source;
      committedRevision = payload.revision;
      committedDocumentID = payload.documentID;
      setVisibleDocument(payload);
      committedContext = payload;
      editorContext = payload;
      commitCount += 1;
      rejectedSource = null;
      rejectedContext = null;
      lastError = renderErrors.length > 0 ? errorText(renderErrors[0].error) : null;
      blockEditor.acceptDocument(
        payload.source,
        documentBuild.blocks,
        payload.editingProfile,
        documentBuild.referenceSource,
        documentBuild.lineSeparator,
        documentBuild.renderContext
      );
      blockEditor.prewarm();
      return {
        status: "committed",
        committedRevision,
        commitCount,
        engines: engines(),
        ...visibleState(),
      };
    } catch (error) {
      if (!isObsolete(payload)) {
        rejectedSource = payload.source;
        rejectedContext = payload;
        lastError = errorText(error);
        showError(error, failedBlockIndex);
      }
      throw error;
    }
  }

  function buildDetachedDocument(source, context) {
    return blockEditor.buildDocument(source, context);
  }

  function sanitize(fragment, context = committedContext) {
    fragment.querySelectorAll("script,iframe,object,embed,link,base,meta,form").forEach((node) => node.remove());
    fragment.querySelectorAll("*").forEach((node) => {
      for (const attribute of [...node.attributes]) {
        const name = attribute.name.toLowerCase();
        const value = attribute.value.trim();
        const lower = value.toLowerCase();
        if (name.startsWith("on") || name === "style" || name === "ping" || lower.startsWith("javascript:")) {
          node.removeAttribute(attribute.name);
        } else if (name === "srcset") {
          const rewritten = rewriteSourceSet(value, context);
          if (rewritten) node.setAttribute(attribute.name, rewritten);
          else node.removeAttribute(attribute.name);
        } else if (["src", "poster", "data"].includes(name)) {
          const rewritten = rewriteFetchURL(value, context);
          if (rewritten) node.setAttribute(attribute.name, rewritten);
          else node.removeAttribute(attribute.name);
        } else if (name === "href") {
          const rewritten = rewriteLinkURL(value, context);
          if (rewritten) node.setAttribute(attribute.name, rewritten);
          else node.removeAttribute(attribute.name);
        }
      }
    });
  }

  function rewriteFetchURL(value, context) {
    if (!value || value.startsWith("#") || /^(?:data|blob):/i.test(value)) return value;
    try {
      const resolved = new URL(value, context.documentBaseURL);
      if (resolved.protocol === "file:") {
        const resource = new URL(context.resourceBaseURL);
        resource.searchParams.set("url", resolved.href);
        return resource.href;
      }
      if (resolved.protocol === "imagen-document:" && resolved.href.startsWith(context.resourceBaseURL)) {
        return resolved.href;
      }
    } catch {
      return null;
    }
    return null;
  }

  function rewriteSourceSet(value, context) {
    if (/^data:/i.test(value)) return value;
    const candidates = value.split(",").map((candidate) => {
      const match = candidate.trim().match(/^(\S+)(?:\s+(.+))?$/);
      if (!match) return null;
      const url = rewriteFetchURL(match[1], context);
      return url ? `${url}${match[2] ? ` ${match[2]}` : ""}` : null;
    });
    return candidates.every(Boolean) ? candidates.join(", ") : null;
  }

  function rewriteLinkURL(value, context) {
    if (!value || value.startsWith("#")) return value;
    try {
      const resolved = new URL(value, context.documentBaseURL);
      return ["file:", "http:", "https:", "mailto:"].includes(resolved.protocol)
        ? resolved.href
        : null;
    } catch {
      return null;
    }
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
      documentID: committedDocumentID,
      visibleDocumentID,
      visibleGeneration,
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
    const fallback = committedContext || defaultDocumentContext();
    const context = {
      ...payload,
      documentID: typeof payload.documentID === "string" && payload.documentID
        ? payload.documentID
        : fallback.documentID,
      documentBaseURL: typeof payload.documentBaseURL === "string"
        ? payload.documentBaseURL
        : fallback.documentBaseURL,
      resourceBaseURL: typeof payload.resourceBaseURL === "string"
        ? payload.resourceBaseURL
        : fallback.resourceBaseURL,
      editingProfile: validateEditingProfile(payload.editingProfile),
    };
    let documentBase;
    let resourceBase;
    try {
      documentBase = new URL(context.documentBaseURL);
      resourceBase = new URL(context.resourceBaseURL);
    } catch {
      throw new TypeError("Document resource context contains an invalid URL");
    }
    if (documentBase.protocol !== "file:" || resourceBase.protocol !== "imagen-document:") {
      throw new TypeError("Document resource context uses an unsupported scheme");
    }
    return context;
  }

  function validateEditingProfile(profile) {
    if (!profile || typeof profile !== "object") {
      throw new TypeError("Document editing profile is required");
    }
    if (profile.kind === "markdown") return { kind: "markdown" };
    if (
      profile.kind === "standaloneMermaid" &&
      typeof profile.documentPrefix === "string" &&
      profile.documentPrefix.length > 0 &&
      typeof profile.documentSuffix === "string" &&
      profile.documentSuffix.length > 0
    ) {
      return {
        kind: profile.kind,
        documentPrefix: profile.documentPrefix,
        documentSuffix: profile.documentSuffix,
      };
    }
    throw new TypeError("Document editing profile is invalid");
  }

  async function requestSource(blockIndex) {
    const source = rejectedSource;
    const context = typeof source === "string" && rejectedContext
      ? rejectedContext
      : committedContext;
    const previousEditorContext = editorContext;
    editorContext = context;
    let editorState;
    try {
      editorState = await blockEditor.revealDiagramSource(
        blockIndex,
        source,
        context.editingProfile,
        context
      );
    } catch (error) {
      editorContext = previousEditorContext;
      throw error;
    }
    if (!["editing", "disabled"].includes(editorState.status)) {
      editorContext = previousEditorContext;
    }
    pendingEditorRequest = editorState.status === "disabled"
      ? { documentID: context.documentID, blockIndex: editorState.blockIndex }
      : null;
    if (typeof source === "string" && rejectedContext) {
      setVisibleDocument(rejectedContext, true);
    }
  }

  function activateSource(blockIndex) {
    requestSource(blockIndex).catch((error) => showEditorError(error, blockIndex));
  }

  function showEditorError(error, blockIndex) {
    showError(error, blockIndex, "Редактор исходника недоступен");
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
      documentID: committedDocumentID,
      revision: committedRevision,
      blockIndex,
      x,
      y,
    });
  }

  function setVisibleDocument(context, report = false) {
    visibleDocumentID = context.documentID;
    visibleGeneration += 1;
    if (!report) return;
    globalThis.webkit?.messageHandlers?.imagenDocument?.postMessage({
      kind: "visibleDocumentChanged",
      documentID: context.documentID,
      revision: context.revision || committedRevision,
      ...visibleState(),
    });
  }

  function visibleState() {
    return { visibleDocumentID, visibleGeneration };
  }

  function reportEditorUpdate(kind, context, revision, source, result) {
    globalThis.webkit?.messageHandlers?.imagenDocument?.postMessage({
      kind,
      documentID: context.documentID,
      revision,
      source,
      status: result.status,
      error: result.error || null,
      visibleDocumentID: result.visibleDocumentID,
      visibleGeneration: result.visibleGeneration,
    });
  }

  async function setEditingEnabled(isEnabled) {
    const state = blockEditor.setEditable(isEnabled);
    if (!isEnabled || !pendingEditorRequest) return state;
    const request = pendingEditorRequest;
    pendingEditorRequest = null;
    if (request.documentID !== visibleDocumentID) return state;
    return blockEditor.begin(request.blockIndex);
  }

  function showError(error, blockIndex, prefix = "Новая версия документа не показана") {
    errorRegion.replaceChildren();
    const text = document.createElement("span");
    text.textContent = `${prefix}: ${errorText(error)}`;
    const button = document.createElement("button");
    button.type = "button";
    button.textContent = "Редактировать блок";
    button.addEventListener("click", () => activateSource(blockIndex));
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

  function isObsolete(payload) {
    return payload.revision !== pendingRevision || payload.documentID !== pendingDocumentID;
  }

  function defaultDocumentContext() {
    return {
      documentID: "test-document",
      editingProfile: { kind: "markdown" },
      documentBaseURL: "file:///tmp/",
      resourceBaseURL: "imagen-document://resource/test-document/",
    };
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
      selectAll: () => blockEditor.selectAll(),
      finishEditing: () => blockEditor.finish(),
      setEditingEnabled,
      svgForBlock,
      analyzeDiagram: (source) => renderer.analyze(source),
    }),
    configurable: false,
    enumerable: true,
    writable: false,
  });
})();
