import { readFile } from 'node:fs/promises'
import { createHash } from 'node:crypto'
import { resolve, dirname } from 'node:path'
import { fileURLToPath } from 'node:url'
import { compactReferenceLabel } from './src/MarkdownReferencePresentation.js'

const here = dirname(fileURLToPath(import.meta.url))
const repoRoot = resolve(here, '../..')
const outDir = resolve(repoRoot, 'Sources/Imagen/Resources/DocumentRenderer')
const outFile = resolve(outDir, 'beautiful-mermaid-worker.min.js')
const metadataFile = resolve(outDir, 'beautiful-mermaid-worker.metadata.json')
const checksumFile = resolve(outDir, 'beautiful-mermaid-worker.min.js.sha256')
const editorChecksumFile = resolve(outDir, 'markdown-live-editor.min.js.sha256')
const markedChecksumFile = resolve(outDir, 'marked.min.js.sha256')
const officialMermaidChecksumFile = resolve(outDir, 'mermaid.min.js.sha256')

const bytes = await readFile(outFile)
const metadata = JSON.parse(await readFile(metadataFile, 'utf8'))
const checksum = await readFile(checksumFile, 'utf8')
const editorChecksum = await readFile(editorChecksumFile, 'utf8')
const markedChecksum = await readFile(markedChecksumFile, 'utf8')
const officialMermaidChecksum = await readFile(officialMermaidChecksumFile, 'utf8')
const sha256 = createHash('sha256').update(bytes).digest('hex')
const expectedUpstream = {
  version: '1.1.3',
  commit: '65f4e0ab8c289e9691a9e5bc4f9eac7108cf449b',
}
const expectedShellArtifacts = [
  'markdown-document-bridge.min.js',
  'mermaid-diagram-renderer.min.js',
]
const expectedLazyArtifacts = ['markdown-live-editor.min.js']
const expectedStaticArtifacts = ['marked.min.js', 'mermaid.min.js']
const expectedSourceArtifacts = [
  'scripts/diagram-renderer/build.mjs',
  'scripts/diagram-renderer/package-lock.json',
  'scripts/diagram-renderer/package.json',
  'scripts/diagram-renderer/src/BeautifulMermaidWorker.js',
  'scripts/diagram-renderer/src/MarkdownBlockEditor.js',
  'scripts/diagram-renderer/src/MarkdownDocumentBridge.js',
  'scripts/diagram-renderer/src/MarkdownLiveEditor.js',
  'scripts/diagram-renderer/src/MarkdownLiveEditorAsset.js',
  'scripts/diagram-renderer/src/MarkdownLiveEditorLoader.js',
  'scripts/diagram-renderer/src/MarkdownReferencePresentation.js',
  'scripts/diagram-renderer/src/MarkdownReferenceResolver.js',
  'scripts/diagram-renderer/src/MermaidDiagramRenderer.js',
  'scripts/diagram-renderer/verify.mjs',
]

function requireExactArtifacts(actual, expected, label) {
  const names = (actual ?? []).map((item) => item.artifact)
  const uniqueNames = [...new Set(names)].sort()
  const expectedNames = [...expected].sort()
  if (names.length !== uniqueNames.length || JSON.stringify(uniqueNames) !== JSON.stringify(expectedNames)) {
    throw new Error(`${label} artifact set mismatch: ${names.join(', ')}`)
  }
}

const longLink = 'https://myaccount.google.com/google-account-email?pli=1&rapt=opaque-token'
if (compactReferenceLabel(longLink) !== 'myaccount.google.com › google-account-email') {
  throw new Error('long Markdown link did not receive its compact destination label')
}
if (compactReferenceLabel('https://example.com/') !== 'example.com') {
  throw new Error('root Markdown link did not receive its compact host label')
}
if (compactReferenceLabel('/Users/amir/Documents/projects/Imagen/README.md') !== 'Imagen › README.md') {
  throw new Error('document path did not receive its compact destination label')
}

if (metadata.sha256 !== sha256) throw new Error('metadata sha256 mismatch: ' + metadata.sha256 + ' != ' + sha256)
if (metadata.bytes !== bytes.length) throw new Error('metadata bytes mismatch: ' + metadata.bytes + ' != ' + bytes.length)
if (!checksum.startsWith(sha256 + '  beautiful-mermaid-worker.min.js')) throw new Error('checksum file mismatch')
if (metadata.upstream?.version !== expectedUpstream.version) throw new Error('upstream version mismatch')
if (metadata.upstream?.commit !== expectedUpstream.commit) throw new Error('upstream commit mismatch')
if (!metadata.upstream?.resolved?.includes(expectedUpstream.commit)) throw new Error('upstream resolved URL mismatch')
if (!metadata.upstream?.integrity) throw new Error('upstream lockfile integrity is missing')

requireExactArtifacts(metadata.shellArtifacts, expectedShellArtifacts, 'shell')
requireExactArtifacts(metadata.lazyArtifacts, expectedLazyArtifacts, 'lazy')
requireExactArtifacts(metadata.staticArtifacts, expectedStaticArtifacts, 'static')
requireExactArtifacts(metadata.sourceArtifacts, expectedSourceArtifacts, 'source')

for (const artifact of metadata.shellArtifacts ?? []) {
  const artifactBytes = await readFile(resolve(outDir, artifact.artifact))
  const artifactHash = createHash('sha256').update(artifactBytes).digest('hex')
  if (artifact.bytes !== artifactBytes.length) throw new Error(`${artifact.artifact} byte count mismatch`)
  if (artifact.sha256 !== artifactHash) throw new Error(`${artifact.artifact} checksum mismatch`)
}
for (const artifact of metadata.lazyArtifacts ?? []) {
  const artifactBytes = await readFile(resolve(outDir, artifact.artifact))
  const artifactHash = createHash('sha256').update(artifactBytes).digest('hex')
  if (artifact.bytes !== artifactBytes.length) throw new Error(`${artifact.artifact} byte count mismatch`)
  if (artifact.sha256 !== artifactHash) throw new Error(`${artifact.artifact} checksum mismatch`)
  if (artifact.artifact === 'markdown-live-editor.min.js'
      && !editorChecksum.startsWith(`${artifactHash}  ${artifact.artifact}`)) {
    throw new Error('Markdown live editor checksum file mismatch')
  }
}
for (const artifact of metadata.staticArtifacts ?? []) {
  const artifactBytes = await readFile(resolve(outDir, artifact.artifact))
  const artifactHash = createHash('sha256').update(artifactBytes).digest('hex')
  if (artifact.bytes !== artifactBytes.length) throw new Error(`${artifact.artifact} byte count mismatch`)
  if (artifact.sha256 !== artifactHash) throw new Error(`${artifact.artifact} checksum mismatch`)
  const checksum = artifact.artifact === 'marked.min.js'
    ? markedChecksum
    : officialMermaidChecksum
  if (!checksum.startsWith(`${artifactHash}  ${artifact.artifact}`)) {
    throw new Error(`${artifact.artifact} checksum file mismatch`)
  }
}
for (const artifact of metadata.sourceArtifacts ?? []) {
  const artifactBytes = await readFile(resolve(repoRoot, artifact.artifact))
  const artifactHash = createHash('sha256').update(artifactBytes).digest('hex')
  if (artifact.bytes !== artifactBytes.length) throw new Error(`${artifact.artifact} source byte count mismatch`)
  if (artifact.sha256 !== artifactHash) throw new Error(`${artifact.artifact} source checksum mismatch`)
}
for (const license of [
  'BeautifulMermaid-LICENSE',
  'CodeMirror-LICENSES.md',
  'ELK-LICENSE.md',
  'Entities-LICENSE',
]) {
  const licenseText = await readFile(resolve(outDir, 'Licenses', license), 'utf8')
  if (licenseText.trim().length === 0) throw new Error(`empty license: ${license}`)
}

const controllerText = await readFile(resolve(outDir, 'mermaid-diagram-renderer.min.js'), 'utf8')
;(0, eval)(controllerText)
const analyzer = new globalThis.MermaidDiagramRenderer({
  beautifulWorkerSource: '',
  officialMermaidURL: 'imagen-renderer://assets/mermaid.min.js',
})
const compatible = [
  'flowchart LR\n A[Start] --> B[Done]',
  'stateDiagram-v2\n [*] --> Ready\n Ready --> [*]',
  'sequenceDiagram\n participant A as Alice\n A->>B: Hello',
  'classDiagram\n class Animal\n Animal <|-- Dog',
  'erDiagram\n CUSTOMER ||--o{ ORDER : places',
  'xychart-beta\n x-axis [A, B]\n bar [1, 2]',
]
for (const source of compatible) {
  const analysis = analyzer.analyze(source)
  if (!analysis.supported || !analysis.fullyConsumed || analysis.consumedTokens.length < 2) {
    throw new Error(`compatibility analyzer rejected supported source: ${source}`)
  }
}
const unknown = analyzer.analyze('flowchart LR\n A --> B\n click A callback')
if (unknown.fullyConsumed || !unknown.diagnostics.some(item => item.code === 'unconsumed_syntax')) {
  throw new Error('unknown supported-type construction did not select fallback')
}
const directive = analyzer.analyze('%%{init: {"flowchart": {"curve": "basis"}}}%%\nflowchart LR\n A --> B')
if (directive.fullyConsumed || !directive.diagnostics.some(item => item.code === 'unsupported_directive')) {
  throw new Error('Mermaid directive did not select official fallback')
}
for (const source of [
  'sequenceDiagram\n rect rgb(240, 240, 240)\n A->>B: shaded\n end',
  'classDiagram\n class A {\n A --> B\n }',
  'classDiagram\n A <. B',
  'erDiagram\n A oo--|| B : invalid',
  'erDiagram\n A {\n string name UNKNOWN\n }',
  'flowchart LR\n A:::hot --> B\n classDef hot invalid-style-token',
  'flowchart LR\n A --> B\n style A fill:#ff0000\n linkStyle 0 stroke:#ff00ff',
  'sequenceDiagram\n looping is not a Mermaid block\n A->>B: message',
  'stateDiagram-v2\n Idle : silently dropped description',
  'stateDiagram-v2\n [*] --> Ready\n state "Ready label" as Ready',
  'stateDiagram-v2\n state Parent {\n [*] --> Ready\n state "Nested label" as Ready\n }',
  'flowchart LR\n A --> B\n end',
]) {
  const analysis = analyzer.analyze(source)
  if (analysis.fullyConsumed || !analysis.diagnostics.some(item => item.code === 'unconsumed_syntax')) {
    throw new Error(`silently lossy syntax did not select fallback: ${source}`)
  }
}
if (analyzer.analyze('gantt\n title Fallback').supported) {
  throw new Error('unsupported diagram type did not select official fallback')
}

for (const [source, code] of [
  ['flowchart LR\n A --> B\n A[Start]\n B[End]', 'semantic_node_redefinition'],
  ['sequenceDiagram\n A->>B: hello\n participant A as Alice', 'semantic_late_actor_declaration'],
  ['xychart-beta\n x-axis ["cold", "warm", "cache"]\n bar [1, 2, 3]', 'semantic_quoted_xy_category'],
  ['classDiagram\n class Animal["Pet"]', 'semantic_class_display_label'],
  ['classDiagram\n accTitle: Official\n class Animal', 'unsupported_accessibility_metadata'],
]) {
  const analysis = analyzer.analyze(source)
  if (analysis.fullyConsumed || !analysis.diagnostics.some(item => item.code === code)) {
    throw new Error(`semantic compatibility gap did not select fallback: ${source}`)
  }
}

const workerGlobal = '__ImagenBeautifulMermaidWorkerSource'
;(0, eval)(bytes.toString('utf8'))
const text = globalThis[workerGlobal]
if (typeof text !== 'string' || text.length === 0) {
  throw new Error('worker loader did not expose its bundled source')
}
if (metadata.workerPayloadBytes !== new TextEncoder().encode(text).length) {
  throw new Error('worker payload byte count mismatch')
}
const banned = [
  'renderMermaidASCII',
  'renderMermaidAscii',
  'diagramColorsToAsciiTheme',
  'createHighlighter',
  'samples-data',
  'editor.ts',
  'editor.html',
  'shiki',
]
for (const token of banned) {
  if (text.includes(token)) throw new Error('unexpected token in worker bundle: ' + token)
}


const messages = []
const previousOnMessage = globalThis.onmessage
const previousPostMessage = globalThis.postMessage
const previousAtob = globalThis.atob
globalThis.postMessage = (message) => messages.push(message)
globalThis.atob = previousAtob ?? ((value) => Buffer.from(value, 'base64').toString('binary'))

;(0, eval)(text)
await globalThis.onmessage({
  data: {
    requestID: 'verify',
    revision: 1,
    source: 'graph LR\n A --> B',
    options: { transparent: true },
  },
})

if (previousOnMessage === undefined) {
  delete globalThis.onmessage
} else {
  globalThis.onmessage = previousOnMessage
}
if (previousPostMessage === undefined) {
  delete globalThis.postMessage
} else {
  globalThis.postMessage = previousPostMessage
}
if (previousAtob === undefined) {
  delete globalThis.atob
} else {
  globalThis.atob = previousAtob
}
delete globalThis[workerGlobal]

const message = messages[0]
if (!message || message.ok !== true || typeof message.svg !== 'string' || !message.svg.startsWith('<svg')) {
  throw new Error('worker smoke test failed: ' + JSON.stringify(message))
}
if (/@import|fonts\.googleapis\.com/i.test(message.svg)) {
  throw new Error('worker SVG contains an external stylesheet')
}

console.log(JSON.stringify({ ok: true, bytes: bytes.length, sha256, smoke: { requestID: message.requestID, revision: message.revision, svgBytes: message.svg.length } }, null, 2))
