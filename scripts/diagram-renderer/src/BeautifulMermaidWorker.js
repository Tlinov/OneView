import { renderMermaidSVG } from 'beautiful-mermaid'

/**
 * Worker request:
 * { requestID: string|number, revision: string|number, source: string, options?: RenderOptions }
 *
 * Worker response:
 * { requestID, revision, ok: true, svg } or { requestID, revision, ok: false, error }
 */

const ctx = globalThis

function isRequestID(value) {
  return typeof value === 'string' || typeof value === 'number'
}

function errorMessage(error) {
  return error instanceof Error ? error.message : String(error)
}

ctx.onmessage = async (event) => {
  const data = event.data ?? {}
  const requestID = isRequestID(data.requestID) ? data.requestID : null
  const revision = isRequestID(data.revision) ? data.revision : null

  try {
    if (!isRequestID(data.requestID)) {
      throw new Error('Invalid diagram render request: requestID must be string or number')
    }
    if (!isRequestID(data.revision)) {
      throw new Error('Invalid diagram render request: revision must be string or number')
    }
    if (typeof data.source !== 'string') {
      throw new Error('Invalid diagram render request: source must be a string')
    }

    const options = data.options ?? {}

    const svg = renderMermaidSVG(data.source, options)
      .replace(/^\s*@import\s+url\(.+$/gim, '')

    ctx.postMessage({
      requestID: data.requestID,
      revision: data.revision,
      ok: true,
      svg,
    })
  } catch (error) {
    ctx.postMessage({
      requestID,
      revision,
      ok: false,
      error: errorMessage(error),
    })
  }
}
