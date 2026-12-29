import assert from 'node:assert/strict'
import { validateVocabulary } from './src/TextDocumentEditorSupport.js'
import { TextDocumentViewport } from './src/TextDocumentViewportLifecycle.js'
import { createHash } from 'node:crypto'
import { readFile, readdir } from 'node:fs/promises'
import { dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { compactReferenceLabel } from './src/MarkdownReferencePresentation.js'
import { verifyLineEndings } from './verify-line-endings.mjs'
import { verifyProseEditing } from './verify-prose.mjs'
import { verifyFormattingCommands } from './verify-formatting.mjs'
import { verifyDiagramTransactions } from './verify-diagram-transactions.mjs'
import { verifyMathRendering } from './verify-math.mjs'

const here = dirname(fileURLToPath(import.meta.url))
const repoRoot = resolve(here, '../..')
const outDir = resolve(repoRoot, 'Sources/OneView/Resources/DocumentRenderer')
const metadata = JSON.parse(await readFile(resolve(outDir, 'document-renderer.metadata.json'), 'utf8'))
const packageLock = JSON.parse(await readFile(resolve(here, 'package-lock.json'), 'utf8'))
const packageManifest = JSON.parse(await readFile(resolve(here, 'package.json'), 'utf8'))
const expectedUpstream = {
  version: '1.1.3',
  commit: '65f4e0ab8c289e9691a9e5bc4f9eac7108cf449b',
}
const expectedSources = [
  'package.json',
  'package-lock.json',
  ...(await readdir(here)).filter(name => name.endsWith('.mjs')),
  ...(await readdir(resolve(here, 'src'))).map(name => `src/${name}`),
].map(name => `scripts/diagram-renderer/${name}`)

requireValue(metadata.schemaVersion === 2, 'document renderer metadata schema is not version 2')
requireValue(metadata.upstream?.version === expectedUpstream.version, 'beautiful-mermaid version drifted')
requireValue(metadata.upstream?.commit === expectedUpstream.commit, 'beautiful-mermaid commit drifted')
requireValue(metadata.upstream?.resolved?.includes(expectedUpstream.commit), 'pinned upstream URL drifted')
requireValue(Boolean(metadata.upstream?.integrity), 'pinned upstream integrity is missing')
requireValue(metadata.runtime?.protocolVersion === 9, 'text bridge protocol is not version 9')
requireValue(metadata.runtime?.entry === 'text-document-runtime.min.js', 'runtime entry is wrong')
requireValue(metadata.runtime?.format === 'esm' && metadata.runtime?.splitting === true, 'runtime is not split ESM')
requireValue(metadata.runtime?.target === 'es2022', 'runtime browser target drifted')

const runtimeArtifacts = uniqueReceipts(metadata.runtime?.artifacts, 'runtime')
const rendererArtifacts = uniqueReceipts(metadata.rendererArtifacts, 'renderer')
const sourceArtifacts = uniqueReceipts(metadata.sourceArtifacts, 'source')
const runtimeByName = new Map(runtimeArtifacts.map(item => [item.artifact, item]))
const allGenerated = [...runtimeArtifacts, ...rendererArtifacts]
const generatedByName = new Map(allGenerated.map(item => [item.artifact, item]))

requireExactNames(sourceArtifacts, expectedSources, 'source')
requireExactNames(rendererArtifacts, [
  'beautiful-mermaid-worker.min.js',
  'mermaid-diagram-renderer.min.js',
  'mermaid.min.js',
  'text-document-shell.html',
], 'renderer')
requireValue(runtimeArtifacts.length >= 2, 'split runtime emitted no chunks')
for (const artifact of runtimeArtifacts) {
  if (!artifact.entryPoint) continue
  requireValue(
    !artifact.entryPoint.startsWith('/')
      && !artifact.entryPoint.split('/').includes('..')
      && artifact.entryPoint.startsWith('scripts/diagram-renderer/'),
    `runtime entry point leaked a machine path: ${artifact.entryPoint}`,
  )
}
requireValue(runtimeByName.has(metadata.runtime.entry), 'runtime entry receipt is missing')

await verifyReceipts(runtimeArtifacts, outDir)
await verifyReceipts(rendererArtifacts, outDir)
await verifyReceipts(sourceArtifacts, repoRoot)
await verifyAggregateChecksum(allGenerated)
await verifyStandaloneChecksum('beautiful-mermaid-worker.min.js')
await verifyStandaloneChecksum('mermaid.min.js')
verifyDependencyVersions()
verifyRuntimeGraph()
await verifyLicenses()
await verifyGeneratedFiles()
verifyVocabularyBoundary()
await verifyViewportSchedulingBoundary()
await verifyStagedReadingPosition()
verifyReferenceLabels()
verifyFormattingCommands()
verifyProseEditing()
verifyLineEndings()
await verifyMathRendering()

const rendererText = await readFile(resolve(outDir, 'mermaid-diagram-renderer.min.js'), 'utf8')
;(0, eval)(rendererText)
const analyzer = new globalThis.MermaidDiagramRenderer({
  beautifulWorkerSource: '',
  officialMermaidURL: 'oneview-renderer://assets/mermaid.min.js',
})
verifyCompatibilityAnalyzer(analyzer)
await verifyDiagramTransactions()
const workerReceipt = await verifyWorker()

const runtimeBudget = runtimeBudgetReceipt()
console.log(JSON.stringify({
  ok: true,
  protocolVersion: metadata.runtime.protocolVersion,
  runtime: runtimeBudget,
  worker: workerReceipt,
  artifacts: allGenerated.length,
}, null, 2))

function requireValue(condition, message) {
  if (!condition) throw new Error(message)
}

function uniqueReceipts(receipts, label) {
  requireValue(Array.isArray(receipts) && receipts.length > 0, `${label} receipts are missing`)
  const names = receipts.map(item => item.artifact)
  requireValue(names.every(name => typeof name === 'string' && name.length > 0), `${label} receipt has no name`)
  requireValue(new Set(names).size === names.length, `${label} receipts contain duplicate names`)
  return receipts
}

function requireExactNames(receipts, expected, label) {
  const actual = receipts.map(item => item.artifact).sort()
  const wanted = [...expected].sort()
  requireValue(JSON.stringify(actual) === JSON.stringify(wanted), `${label} artifact set mismatch: ${actual.join(', ')}`)
}

async function verifyReceipts(receipts, root) {
  for (const receipt of receipts) {
    const data = await readFile(resolve(root, receipt.artifact))
    requireValue(receipt.bytes === data.length, `${receipt.artifact} byte count mismatch`)
    requireValue(receipt.sha256 === hash(data), `${receipt.artifact} checksum mismatch`)
  }
}

async function verifyAggregateChecksum(receipts) {
  const checksumText = await readFile(resolve(outDir, 'document-renderer.sha256'), 'utf8')
  const actual = checksumText.trim().split('\n').filter(Boolean).sort()
  const expected = receipts
    .map(item => `${item.sha256}  ${item.artifact}`)
    .sort()
  requireValue(JSON.stringify(actual) === JSON.stringify(expected), 'aggregate checksum receipt does not match metadata')
}

async function verifyStandaloneChecksum(name) {
  const receipt = generatedByName.get(name)
  requireValue(Boolean(receipt), `${name} receipt is missing`)
  const text = await readFile(resolve(outDir, `${name}.sha256`), 'utf8')
  requireValue(text === `${receipt.sha256}  ${name}\n`, `${name} standalone checksum mismatch`)
}

function verifyDependencyVersions() {
  for (const name of Object.keys(packageManifest.dependencies ?? {})) {
    const locked = packageLock.packages?.[`node_modules/${name}`]?.version
    requireValue(Boolean(locked), `lockfile version missing for ${name}`)
    if (name !== 'esbuild') {
      requireValue(metadata.packageVersions?.[name] === locked, `metadata package version mismatch for ${name}`)
    }
  }
  for (const [name, version] of Object.entries(metadata.packageVersions ?? {})) {
    requireValue(packageLock.packages?.[`node_modules/${name}`]?.version === version,
      `metadata contains an unlocked package version for ${name}`)
  }
  requireValue(metadata.packageVersions?.['beautiful-mermaid'] === expectedUpstream.version, 'beautiful-mermaid package receipt drifted')
}

function verifyRuntimeGraph() {
  for (const artifact of runtimeArtifacts) {
    requireValue(artifact.artifact.endsWith('.js'), `non-JavaScript runtime artifact: ${artifact.artifact}`)
    for (const dependency of [...(artifact.imports ?? []), ...(artifact.dynamicImports ?? [])]) {
      requireValue(runtimeByName.has(dependency), `${artifact.artifact} imports missing artifact ${dependency}`)
      requireValue(!dependency.includes('/') && !dependency.includes(':'), `${artifact.artifact} imports a non-local path`)
    }
  }
  const entry = runtimeByName.get(metadata.runtime.entry)
  requireValue((entry.dynamicImports ?? []).length >= 20, 'language modes are not split into lazy imports')
  requireValue(!(entry.imports ?? []).some(name => runtimeByName.get(name)?.entryPoint?.includes('/lang-')), 'language package was linked eagerly')
}

function runtimeBudgetReceipt() {
  const eager = closureFor([metadata.runtime.entry])
  const eagerBytes = bytesFor(eager)
  const mainLimit = 650 * 1024
  requireValue(eagerBytes <= mainLimit, `eager runtime exceeds 650 KiB: ${eagerBytes}`)
  const entry = runtimeByName.get(metadata.runtime.entry)
  const languageReceipts = [...new Set(entry.dynamicImports ?? [])].map(name => {
    const loaded = closureFor([name])
    const incremental = new Set([...loaded].filter(item => !eager.has(item)))
    return { artifact: name, bytes: bytesFor(incremental) }
  })
  const largestLanguage = languageReceipts.sort((a, b) => b.bytes - a.bytes)[0]
  const languageLimit = 350 * 1024
  requireValue(largestLanguage && largestLanguage.bytes <= languageLimit,
    `largest lazy language exceeds 350 KiB: ${largestLanguage?.artifact} ${largestLanguage?.bytes}`)
  return {
    eagerBytes,
    eagerLimitBytes: mainLimit,
    lazyArtifacts: languageReceipts.length,
    largestLanguage,
    languageLimitBytes: languageLimit,
  }
}

function closureFor(roots) {
  const visited = new Set()
  const visit = name => {
    if (visited.has(name)) return
    const artifact = runtimeByName.get(name)
    requireValue(Boolean(artifact), `runtime graph points to missing ${name}`)
    visited.add(name)
    for (const dependency of artifact.imports ?? []) visit(dependency)
  }
  roots.forEach(visit)
  return visited
}

function bytesFor(names) {
  return [...names].reduce((sum, name) => sum + runtimeByName.get(name).bytes, 0)
}

async function verifyLicenses() {
  const licenses = [
    'BeautifulMermaid-LICENSE',
    'ELK-LICENSE.md',
    'Entities-LICENSE',
    'Mermaid-LICENSE',
    'TextDocumentRuntime-LICENSES.md',
  ]
  for (const license of licenses) {
    const text = await readFile(resolve(outDir, 'Licenses', license), 'utf8')
    requireValue(text.trim().length > 0, `empty license: ${license}`)
  }
  const runtimeLicenses = await readFile(resolve(outDir, 'Licenses/TextDocumentRuntime-LICENSES.md'), 'utf8')
  for (const [name, version] of Object.entries(metadata.packageVersions ?? {})) {
    requireValue(runtimeLicenses.includes(`# ${name} ${version}`), `runtime license receipt missing ${name} ${version}`)
  }
}

async function verifyGeneratedFiles() {
  const names = (await readdir(outDir)).map(artifact => ({ artifact }))
  requireExactNames(names, [
    ...generatedByName.keys(), 'document-renderer.metadata.json', 'document-renderer.sha256',
    'mermaid.min.js.sha256', 'beautiful-mermaid-worker.min.js.sha256', 'Licenses', 'README.md',
  ], 'renderer directory')
}

function verifyVocabularyBoundary() {
  const vocabulary = {
    version: 1,
    taskMarkComplete: 'Done', taskMarkIncomplete: 'Reopen', imageUnavailable: 'Missing image',
    diagramFailureTitle: 'Diagram', diagramFailureMessage: 'Invalid source',
    diagramOpenSource: 'Open', diagramShowSource: 'Show', diagramTitle: 'Graph',
    diagramDescriptionBeautiful: 'Local', diagramDescriptionOfficial: 'Official',
    codeMirrorPhrases: {
      'Control character': 'Control', 'Selection deleted': 'Deleted',
      'current match': 'Match', 'on line': 'Line',
    },
  }
  const validated = validateVocabulary(vocabulary)
  assert.deepEqual(validated, vocabulary)
  for (const key of Object.keys(vocabulary)) {
    assert.throws(() => validateVocabulary({ ...vocabulary, [key]: null }), { code: 'invalid_vocabulary' })
  }
  for (const key of Object.keys(vocabulary.codeMirrorPhrases)) {
    const codeMirrorPhrases = { ...vocabulary.codeMirrorPhrases, [key]: '' }
    assert.throws(() => validateVocabulary({ ...vocabulary, codeMirrorPhrases }), { code: 'invalid_vocabulary' })
  }
}

async function verifyStagedReadingPosition() {
  const viewport = Object.create(TextDocumentViewport.prototype)
  const rect = () => ({ top: 0, left: 0, width: 400 })
  const scrollDOM = { getBoundingClientRect: rect, scrollTop: 0, scrollLeft: 0,
    clientWidth: 400, scrollWidth: 400, clientHeight: 400, scrollHeight: 3000 }
  let pending
  viewport.view = {
    scrollDOM, contentDOM: { getBoundingClientRect: rect, offsetWidth: 400 },
    requestMeasure(request) { pending = request },
    elementAtHeight() {
      if (pending) pending.write(pending.read())
      // The first pass shifts the old anchor, the next measures virtual lines.
      scrollDOM.scrollTop += 51
    },
  }
  viewport.viewportState = () => ({ scrollTop: scrollDOM.scrollTop })
  const stage = resolve => {
    const prepared = { started: true, revision: 1, resetsCamera: true, restoredScrollTop: 900,
      measureRetryTimer: null, resolve }
    viewport.preparedViewport = prepared
    viewport.measurePreparedViewport(prepared)
  }
  const receipt = await new Promise(stage)
  assert.equal(receipt.status, 'applied')
  assert.equal(receipt.scrollTop, 900)
  const interrupted = new Promise(stage)
  viewport.discardPreparedViewport()
  scrollDOM.scrollTop = 13
  assert.equal((await interrupted).status, 'stale')
  await new Promise(resolve => setTimeout(resolve, 0))
  assert.equal(scrollDOM.scrollTop, 13)
}

async function verifyViewportSchedulingBoundary() {
  let measurements = 0
  const viewport = Object.create(TextDocumentViewport.prototype)
  viewport.view = { requestMeasure() { measurements++ }, elementAtHeight() { return 0 } }
  const transaction = { measureRetryTimer: null }
  viewport.preparedViewport = transaction
  viewport.scheduleViewportMeasure(transaction, {})
  await Promise.resolve()
  assert.equal(measurements, 1)
  await new Promise(resolve => setTimeout(resolve, 32))
  assert.ok(measurements > 1)
  viewport.clearViewportMeasureRetry(transaction)
  const stopped = measurements
  await new Promise(resolve => setTimeout(resolve, 32))
  assert.equal(measurements, stopped)
  assert.equal(transaction.measureRetryTimer, null)

  let layouts = 0
  let turns = 0
  viewport.parent = { ownerDocument: { hidden: true } }
  viewport.view.elementAtHeight = () => { layouts++ }
  viewport.waitForNativeViewportTurn = async () => { turns++ }
  await viewport.waitForDocumentLayout()
  assert.deepEqual([layouts, turns], [1, 0])
  viewport.parent.ownerDocument.hidden = false
  await viewport.waitForDocumentLayout()
  assert.deepEqual([layouts, turns], [1, 1])

  viewport.view.elementAtHeight = () => { transaction.measureCompleted = true }
  viewport.scheduleViewportMeasure(transaction, {})
  assert.equal(transaction.measureRetryTimer, null)
}

function verifyReferenceLabels() {
  const longLink = 'https://myaccount.google.com/google-account-email?pli=1&rapt=opaque-token'
  requireValue(compactReferenceLabel(longLink) === 'myaccount.google.com › google-account-email', 'long URL label is not compact')
  requireValue(compactReferenceLabel('https://example.com/') === 'example.com', 'root URL label is not compact')
  requireValue(compactReferenceLabel('/Users/example/Documents/projects/OneView/README.md') === 'OneView › README.md', 'path label is not compact')
}

function verifyCompatibilityAnalyzer(renderer) {
  const compatible = [
    'flowchart LR\n A[Start] --> B[Done]',
    'stateDiagram-v2\n [*] --> Ready\n Ready --> [*]',
    'sequenceDiagram\n participant A as Alice\n A->>B: Hello',
    'classDiagram\n class Animal\n Animal <|-- Dog',
    'erDiagram\n CUSTOMER ||--o{ ORDER : places',
    'xychart-beta\n x-axis [A, B]\n bar [1, 2]',
  ]
  for (const source of compatible) {
    const analysis = renderer.analyze(source)
    requireValue(analysis.supported && analysis.fullyConsumed && analysis.consumedTokens.length >= 2,
      `compatibility analyzer rejected supported source: ${source}`)
  }
  for (const source of [
    'flowchart LR\n A --> B\n click A callback',
    '%%{init: {"flowchart": {"curve": "basis"}}}%%\nflowchart LR\n A --> B',
    'sequenceDiagram\n rect rgb(240, 240, 240)\n A->>B: shaded\n end',
    'classDiagram\n class A {\n A --> B\n }',
    'erDiagram\n A {\n string name UNKNOWN\n }',
    'flowchart LR\n A:::hot --> B\n classDef hot invalid-style-token',
    'stateDiagram-v2\n state Parent {\n [*] --> Ready\n state "Nested label" as Ready\n }',
    'flowchart LR\n A --> B\n end',
  ]) {
    const analysis = renderer.analyze(source)
    requireValue(!analysis.fullyConsumed && analysis.diagnostics.length > 0,
      `lossy syntax did not select fallback: ${source}`)
  }
  requireValue(!renderer.analyze('gantt\n title Fallback').supported, 'unsupported diagram did not select fallback')
}

async function verifyWorker() {
  const workerArtifact = generatedByName.get('beautiful-mermaid-worker.min.js')
  const bytes = await readFile(resolve(outDir, workerArtifact.artifact))
  const loaderKey = '__OneViewBeautifulMermaidWorkerSource'
  ;(0, eval)(bytes.toString('utf8'))
  const workerSource = globalThis[loaderKey]
  requireValue(typeof workerSource === 'string' && workerSource.length > 0, 'worker loader exposed no source')
  requireValue(metadata.workerPayloadBytes === new TextEncoder().encode(workerSource).length, 'worker payload size mismatch')
  for (const token of [
    'renderMermaidASCII', 'renderMermaidAscii', 'diagramColorsToAsciiTheme',
    'createHighlighter', 'samples-data', 'editor.ts', 'editor.html', 'shiki',
  ]) {
    requireValue(!workerSource.includes(token), `unexpected worker feature: ${token}`)
  }

  const messages = []
  const previous = {
    onmessage: globalThis.onmessage,
    postMessage: globalThis.postMessage,
    atob: globalThis.atob,
  }
  globalThis.postMessage = message => messages.push(message)
  globalThis.atob = previous.atob ?? (value => Buffer.from(value, 'base64').toString('binary'))
  ;(0, eval)(workerSource)
  await globalThis.onmessage({
    data: {
      requestID: 'verify',
      revision: 1,
      source: 'graph LR\n A --> B',
      options: { transparent: true },
    },
  })
  restoreGlobal('onmessage', previous.onmessage)
  restoreGlobal('postMessage', previous.postMessage)
  restoreGlobal('atob', previous.atob)
  delete globalThis[loaderKey]

  const message = messages[0]
  requireValue(message?.ok === true && message.svg?.startsWith('<svg'), `worker smoke test failed: ${JSON.stringify(message)}`)
  requireValue(!/@import|fonts\.googleapis\.com/iu.test(message.svg), 'worker SVG contains an external stylesheet')
  return {
    loaderBytes: bytes.length,
    payloadBytes: metadata.workerPayloadBytes,
    svgBytes: message.svg.length,
  }
}

function restoreGlobal(name, value) {
  if (value === undefined) delete globalThis[name]
  else globalThis[name] = value
}

function hash(data) {
  return createHash('sha256').update(data).digest('hex')
}
