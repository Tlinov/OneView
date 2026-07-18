# Bundled document renderer

All renderer code is local; the document shell denies network connections.

- `marked.min.js`: Marked 4.3.0, MIT.
- `mermaid.min.js`: official Mermaid 11.12.0, MIT; loaded only on the first
  per-block fallback through `imagen-renderer://assets/mermaid.min.js`.
- `beautiful-mermaid-worker.min.js`: Beautiful Mermaid 1.1.3 at commit
  `65f4e0ab8c289e9691a9e5bc4f9eac7108cf449b`, with ELK, minified for a
  persistent Web Worker. ASCII, Shiki, demo and editor code are excluded.
- `mermaid-diagram-renderer.min.js`: engine selection, compatibility analysis,
  diagnostics, worker lifecycle and byte-bounded SVG cache.
- `markdown-document-bridge.min.js`: versioned detached-document rendering and
  atomic DOM commit.
- `markdown-live-editor.min.js`: versioned CodeMirror live editor, loaded once
  from the local renderer scheme only when editing first begins.

Rebuild and verify the pinned artifacts:

```sh
cd scripts/diagram-renderer
npm ci
npm run build
npm run verify
```

The generated metadata records versions, byte sizes and SHA-256 checksums.
Licenses for Beautiful Mermaid (MIT), CodeMirror and Lezer (MIT), ELK
(EPL-2.0), and Entities (BSD-2-Clause) are preserved in `Licenses/` alongside
the existing Marked and Mermaid texts.
