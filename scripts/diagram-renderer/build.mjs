import { build } from 'esbuild'
import { createHash } from 'node:crypto'
import { copyFile, mkdir, readFile, readdir, rm, writeFile } from 'node:fs/promises'
import { dirname, relative, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const repoRoot = resolve(here, '../..')
const outDir = resolve(repoRoot, 'Sources/OneView/Resources/DocumentRenderer')
const metadataFile = resolve(outDir, 'document-renderer.metadata.json')
const workerFile = resolve(outDir, 'beautiful-mermaid-worker.min.js')
const controllerFile = resolve(outDir, 'mermaid-diagram-renderer.min.js')
const runtimeEntry = resolve(outDir, 'text-document-runtime.min.js')
const shellSourceFile = resolve(here, 'src/TextDocumentShell.html')
const shellFile = resolve(outDir, 'text-document-shell.html')
const officialMermaidFile = resolve(outDir, 'mermaid.min.js')
const sourceFiles = [
  'build.mjs',
  'verify.mjs',
  'package.json',
  'package-lock.json',
  'src/BeautifulMermaidWorker.js',
  'src/MarkdownReferencePresentation.js',
  'src/MarkdownReferenceResolver.js',
  'src/MermaidDiagramRenderer.js',
  'src/BeautifulMermaidWorkerHost.js',
  'src/MermaidCompatibility.js',
  'src/MermaidCompatibilityDialects.js',
  'src/MermaidRenderSupport.js',
  'src/MermaidSVGCache.js',
  'src/MermaidSVGPolicy.js',
  'src/TextDocumentEditor.js',
  'src/TextDocumentEditorConfiguration.js',
  'src/TextDocumentEditorSupport.js',
  'src/TextDocumentEditingLifecycle.js',
  'src/TextDocumentFormatting.js',
  'src/TextDocumentGutterNavigation.js',
  'src/TextDocumentHighlighting.js',
  'src/TextDocumentLivePreview.js',
  'src/TextDocumentMath.js',
  'src/TextDocumentPreviewWidgets.js',
  'src/MarkdownWikiLinks.js',
  'src/TextDocumentLineEndings.js',
  'src/TextDocumentProse.js',
  'src/TextDocumentReading.js',
  'src/TextDocumentScrolling.js',
  'src/TextDocumentSelection.js',
  'src/TextDocumentTables.js',
  'src/TextDocumentRuntime.js',
  'src/TextDocumentShell.html',
  'src/TextDocumentTransactionLifecycle.js',
  'src/TextDocumentViewportLifecycle.js',
  'src/TextLanguageRegistry.js',
  'src/TextStructuredLanguages.js',
]

const packageLock = JSON.parse(await readFile(resolve(here, 'package-lock.json'), 'utf8'))
const beautifulPkg = JSON.parse(await readFile(resolve(here, 'node_modules/beautiful-mermaid/package.json'), 'utf8'))
const beautifulLock = packageLock.packages?.['node_modules/beautiful-mermaid']
const upstream = {
  repository: 'https://github.com/lukilabs/beautiful-mermaid',
  version: '1.1.3',
  commit: '65f4e0ab8c289e9691a9e5bc4f9eac7108cf449b',
  resolved: beautifulLock?.resolved,
  integrity: beautifulLock?.integrity,
}
if (beautifulPkg.version !== upstream.version) {
  throw new Error(`beautiful-mermaid version mismatch: ${beautifulPkg.version} != ${upstream.version}`)
}
if (!upstream.resolved?.includes(upstream.commit) || !upstream.integrity) {
  throw new Error('beautiful-mermaid lockfile does not match the pinned commit with integrity')
}

await mkdir(outDir, { recursive: true })
await mkdir(resolve(outDir, 'Licenses'), { recursive: true })
await copyFile(shellSourceFile, shellFile)
for (const name of await readdir(outDir)) {
  if (name.startsWith('text-document-') && name.endsWith('.js')) await rm(resolve(outDir, name))
}
for (const obsolete of [
  'markdown-document-bridge.min.js',
  'markdown-live-editor.min.js',
  'markdown-live-editor.min.js.sha256',
  'marked.min.js',
  'marked.min.js.sha256',
  'beautiful-mermaid-worker.metadata.json',
]) {
  await rm(resolve(outDir, obsolete), { force: true })
}

const controllerBuild = await build({
  entryPoints: [resolve(here, 'src/MermaidDiagramRenderer.js')],
  outfile: controllerFile,
  bundle: true,
  minify: true,
  format: 'iife',
  platform: 'browser',
  target: 'es2022',
  legalComments: 'none',
  sourcemap: false,
  logLevel: 'info',
  metafile: true,
})

const workerBuild = await build({
  entryPoints: [resolve(here, 'src/BeautifulMermaidWorker.js')],
  bundle: true,
  minify: true,
  format: 'iife',
  platform: 'browser',
  target: 'es2022',
  legalComments: 'none',
  sourcemap: false,
  logLevel: 'info',
  treeShaking: true,
  write: false,
  conditions: ['bun'],
  define: { self: 'undefined', global: 'globalThis' },
  metafile: true,
})
const workerSource = new TextDecoder().decode(workerBuild.outputFiles[0].contents)
const workerLoader = `(()=>{const key="__OneViewBeautifulMermaidWorkerSource";if(typeof globalThis[key]!=="string")Object.defineProperty(globalThis,key,{value:${JSON.stringify(workerSource)},configurable:true,enumerable:false,writable:false})})();\n`
await writeFile(workerFile, workerLoader)

const runtimeBuild = await build({
  entryPoints: { 'text-document-runtime.min': resolve(here, 'src/TextDocumentRuntime.js') },
  outdir: outDir,
  bundle: true,
  splitting: true,
  minify: true,
  format: 'esm',
  platform: 'browser',
  target: 'es2022',
  supported: { 'template-literal': false },
  entryNames: '[name]',
  chunkNames: 'text-document-[name]-[hash]',
  legalComments: 'none',
  sourcemap: false,
  logLevel: 'info',
  treeShaking: true,
  metafile: true,
})

const runtimeOutputs = Object.entries(runtimeBuild.metafile.outputs)
  .filter(([path]) => path.endsWith('.js'))
  .map(([path, output]) => ({ path: resolve(path), output }))
const runtimeArtifacts = await Promise.all(runtimeOutputs.map(async ({ path, output }) => {
  const data = await readFile(path)
  return {
    artifact: relative(outDir, path),
    bytes: data.length,
    sha256: hash(data),
    entryPoint: output.entryPoint ? canonicalInputPath(output.entryPoint) : null,
    imports: output.imports.filter(item => item.kind !== 'dynamic-import')
      .map(item => relative(outDir, resolve(item.path))),
    dynamicImports: output.imports.filter(item => item.kind === 'dynamic-import')
      .map(item => relative(outDir, resolve(item.path))),
  }
}))
if (!runtimeArtifacts.some(item => resolve(outDir, item.artifact) === runtimeEntry)) {
  throw new Error('text document runtime entry was not generated')
}

const allInputs = new Set([
  ...Object.keys(controllerBuild.metafile.inputs),
  ...Object.keys(workerBuild.metafile.inputs),
  ...Object.keys(runtimeBuild.metafile.inputs),
])
const packageNames = [...new Set([...allInputs].map(packageNameForInput).filter(Boolean))].sort()
const packageVersions = Object.fromEntries(packageNames.map(name => {
  const item = packageLock.packages?.[`node_modules/${name}`]
  if (!item?.version) throw new Error(`locked package version missing: ${name}`)
  return [name, item.version]
}))
await writeLicenseReceipt(packageNames)

const sourceArtifacts = await Promise.all(sourceFiles.map(async artifact => {
  const data = await readFile(resolve(here, artifact))
  return { artifact: `scripts/diagram-renderer/${artifact}`, bytes: data.length, sha256: hash(data) }
}))
const workerData = await readFile(workerFile)
const controllerData = await readFile(controllerFile)
const officialData = await readFile(officialMermaidFile)
const shellData = await readFile(shellFile)
const metadata = {
  schemaVersion: 2,
  upstream,
  packageVersions,
  runtime: {
    protocolVersion: 8,
    entry: 'text-document-runtime.min.js',
    format: 'esm',
    splitting: true,
    target: 'es2022',
    artifacts: runtimeArtifacts,
  },
  rendererArtifacts: [
    receipt('text-document-shell.html', shellData),
    receipt('mermaid-diagram-renderer.min.js', controllerData),
    receipt('beautiful-mermaid-worker.min.js', workerData),
    { ...receipt('mermaid.min.js', officialData), version: '11.12.0' },
  ],
  workerPayloadBytes: new TextEncoder().encode(workerSource).length,
  sourceArtifacts,
}
await writeFile(metadataFile, JSON.stringify(metadata, null, 2) + '\n')
await writeFile(
  resolve(outDir, 'document-renderer.sha256'),
  [...runtimeArtifacts, ...metadata.rendererArtifacts]
    .sort((a, b) => a.artifact.localeCompare(b.artifact))
    .map(item => `${item.sha256}  ${item.artifact}`)
    .join('\n') + '\n'
)
await writeFile(
  resolve(outDir, 'beautiful-mermaid-worker.min.js.sha256'),
  `${hash(workerData)}  beautiful-mermaid-worker.min.js\n`
)
await writeFile(
  resolve(outDir, 'mermaid.min.js.sha256'),
  `${hash(officialData)}  mermaid.min.js\n`
)
await copyFile(resolve(here, 'node_modules/beautiful-mermaid/LICENSE'), resolve(outDir, 'Licenses/BeautifulMermaid-LICENSE'))
await copyFile(resolve(here, 'node_modules/elkjs/LICENSE.md'), resolve(outDir, 'Licenses/ELK-LICENSE.md'))
await copyFile(resolve(here, 'node_modules/entities/LICENSE'), resolve(outDir, 'Licenses/Entities-LICENSE'))

const eagerBytes = eagerRuntimeBytes(runtimeArtifacts)
console.log(JSON.stringify({
  runtimeEntry,
  eagerRuntimeBytes: eagerBytes,
  runtimeArtifacts: runtimeArtifacts.length,
  workerBytes: workerData.length,
}, null, 2))

function receipt(artifact, data) {
  return { artifact, bytes: data.length, sha256: hash(data) }
}

function hash(data) {
  return createHash('sha256').update(data).digest('hex')
}

function packageNameForInput(input) {
  const marker = 'node_modules/'
  const index = input.lastIndexOf(marker)
  if (index < 0) return null
  const rest = input.slice(index + marker.length).split('/')
  return rest[0]?.startsWith('@') ? `${rest[0]}/${rest[1]}` : rest[0]
}

function canonicalInputPath(input) {
  const normalized = resolve(input).replaceAll('\\', '/')
  const dependencyMarker = '/node_modules/'
  const dependencyIndex = normalized.lastIndexOf(dependencyMarker)
  if (dependencyIndex >= 0) {
    return `scripts/diagram-renderer/node_modules/${normalized.slice(dependencyIndex + dependencyMarker.length)}`
  }
  const repositoryPath = relative(repoRoot, normalized).replaceAll('\\', '/')
  if (repositoryPath === '..' || repositoryPath.startsWith('../')) {
    throw new Error(`renderer input escaped the repository: ${input}`)
  }
  return repositoryPath
}

async function writeLicenseReceipt(names) {
  const sections = []
  for (const name of names) {
    const root = resolve(here, 'node_modules', name)
    const manifest = JSON.parse(await readFile(resolve(root, 'package.json'), 'utf8'))
    let license = ''
    for (const candidate of ['LICENSE', 'LICENSE.md', 'LICENSE.txt']) {
      try {
        license = await readFile(resolve(root, candidate), 'utf8')
        break
      } catch {}
    }
    if (!license.trim()) throw new Error(`license file missing for ${name}`)
    sections.push(`# ${name} ${manifest.version}\n\n${license.trim()}\n`)
  }
  await writeFile(resolve(outDir, 'Licenses/TextDocumentRuntime-LICENSES.md'), sections.join('\n'))
  await rm(resolve(outDir, 'Licenses/CodeMirror-LICENSES.md'), { force: true })
  await rm(resolve(outDir, 'Licenses/Marked-LICENSE.md'), { force: true })
}

function eagerRuntimeBytes(artifacts) {
  const byName = new Map(artifacts.map(item => [item.artifact, item]))
  const visited = new Set()
  const visit = name => {
    if (visited.has(name)) return 0
    visited.add(name)
    const item = byName.get(name)
    if (!item) return 0
    return item.bytes + item.imports.reduce((sum, child) => sum + visit(child), 0)
  }
  return visit('text-document-runtime.min.js')
}
