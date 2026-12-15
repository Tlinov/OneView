# Bundled document renderer

All renderer code is local; the document shell denies network connections.

- `text-document-shell.html`: the constant renderer page. It loads once and
  owns the CSP, shared document tokens and runtime diagnostics.
- `text-document-runtime.min.js`: version 9 ESM entry for the one persistent
  CodeMirror editor. Its hashed sibling chunks contain shared code and lazy
  language modes.
- `mermaid.min.js`: official Mermaid 11.12.0, MIT; loaded only on the first
  per-block fallback from the local renderer directory.
- `beautiful-mermaid-worker.min.js`: Beautiful Mermaid 1.1.3 at commit
  `65f4e0ab8c289e9691a9e5bc4f9eac7108cf449b`, with ELK, minified for a
  persistent Web Worker. ASCII, Shiki, demo and editor code are excluded.
- `mermaid-diagram-renderer.min.js`: engine selection, compatibility analysis,
  diagnostics, worker lifecycle and byte-bounded SVG cache.

The shell creates one `EditorView`. File changes replace its `EditorState`
atomically after the selected language and every diagram widget are ready.
Markdown, Mermaid, plain text and source code all use this same editor.

Rebuild and verify the pinned artifacts:

```sh
cd scripts/diagram-renderer
npm ci
npm run build
npm run verify
```

`document-renderer.metadata.json` records the protocol, versions, split-module
graph, byte sizes and SHA-256 checksums. `document-renderer.sha256` covers every
generated renderer artifact. Verification also enforces the eager-runtime and
per-language bundle budgets.

Licenses for Beautiful Mermaid (MIT), CodeMirror and Lezer (MIT), ELK
(EPL-2.0), Entities (BSD-2-Clause), Mermaid and all bundled editor dependencies
are preserved in `Licenses/`.
