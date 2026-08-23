export const RENDERER_VERSION = "oneview-hybrid-2";
export const BEAUTIFUL_VERSION = "beautiful-mermaid@1.1.3+65f4e0ab";
export const OFFICIAL_VERSION = "mermaid@11.12.0";
export const FONT = "-apple-system, BlinkMacSystemFont, 'SF Pro Text', sans-serif";
export const LAYOUT_PROFILE = "oneview-document-v1";
export const CACHE_LIMIT_BYTES = 16 * 1024 * 1024;
export const WORKER_TIMEOUT_MS = 8_000;
export const BEAUTIFUL_WORKER_SOURCE_GLOBAL = "__OneViewBeautifulMermaidWorkerSource";

export class MermaidRenderError extends Error {
  constructor(message, diagnostics = []) {
    super(message);
    this.name = "MermaidRenderError";
    this.diagnostics = diagnostics;
  }
}

export function incompatible(code, message) {
  return { diagnostic: { code, message } };
}

export function analysisResult(type, supported, tokens, consumedTokens, diagnostics) {
  return {
    diagramType: type,
    supported,
    fullyConsumed: false,
    tokenCount: tokens.length,
    consumedTokens: consumedTokens.map(publicToken),
    diagnostics,
  };
}

export function publicToken(token) {
  return {
    line: token.line,
    column: token.column,
    start: token.start,
    end: token.end,
    kind: token.syntax || token.kind,
  };
}

export function diagnostic(code, _message, line = null, column = null) {
  return { severity: "warning", code, line, column };
}

export function staleRevisionError() {
  return new MermaidRenderError("Discarded stale diagram revision", [
    diagnostic("stale_revision", "Diagram work belongs to an obsolete document revision"),
  ]);
}

export async function hashSource(source) {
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

export function skipSpace(text, cursor) {
  while (cursor < text.length && /\s/.test(text[cursor])) cursor += 1;
  return cursor;
}

export function isStaleError(error) {
  return error instanceof MermaidRenderError && error.diagnostics.some((item) => item.code === "stale_revision");
}

export function errorMessage(error) {
  return error instanceof Error ? error.message : String(error);
}

export function diagnosticCodes(error, fallbackCode) {
  const codes = Array.isArray(error?.diagnostics)
    ? error.diagnostics.map((item) => item?.code)
    : [];
  const stable = [...new Set(codes.filter((code) => (
    typeof code === "string" && /^[a-z][a-z0-9_]*$/u.test(code)
  )))];
  return stable.length > 0 ? stable : [fallbackCode];
}

export function firstDiagnosticCode(error, fallbackCode) {
  return diagnosticCodes(error, fallbackCode)[0];
}
