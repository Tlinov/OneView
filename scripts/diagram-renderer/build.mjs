import { build } from 'esbuild'
import { createHash } from 'node:crypto'
import { mkdir, readFile, writeFile, copyFile } from 'node:fs/promises'
import { dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const repoRoot = resolve(here, '../..')
const outDir = resolve(repoRoot, 'Sources/Imagen/Resources/DocumentRenderer')
const outFile = resolve(outDir, 'beautiful-mermaid-worker.min.js')
const controllerFile = resolve(outDir, 'mermaid-diagram-renderer.min.js')
const bridgeFile = resolve(outDir, 'markdown-document-bridge.min.js')
const editorFile = resolve(outDir, 'markdown-live-editor.min.js')
const markedFile = resolve(outDir, 'marked.min.js')
const officialMermaidFile = resolve(outDir, 'mermaid.min.js')
const metadataFile = resolve(outDir, 'beautiful-mermaid-worker.metadata.json')
const checksumFile = resolve(outDir, 'beautiful-mermaid-worker.min.js.sha256')
const editorChecksumFile = resolve(outDir, 'markdown-live-editor.min.js.sha256')
const markedChecksumFile = resolve(outDir, 'marked.min.js.sha256')
const officialMermaidChecksumFile = resolve(outDir, 'mermaid.min.js.sha256')
const licenseFile = resolve(outDir, 'Licenses/BeautifulMermaid-LICENSE')
const editorLicenseFile = resolve(outDir, 'Licenses/CodeMirror-LICENSES.md')

const editorPackageNames = [
  '@codemirror/autocomplete',
  '@codemirror/commands',
  '@codemirror/lang-css',
  '@codemirror/lang-html',
  '@codemirror/lang-javascript',
  '@codemirror/lang-markdown',
  '@codemirror/language',
  '@codemirror/lint',
  '@codemirror/state',
  '@codemirror/view',
  '@lezer/common',
  '@lezer/css',
  '@lezer/highlight',
  '@lezer/html',
  '@lezer/javascript',
  '@lezer/lr',
  '@lezer/markdown',
  '@marijn/find-cluster-break',
  'crelt',
  'style-mod',
  'w3c-keyname',
]

const esbuildPkg = JSON.parse(await readFile(resolve(here, 'node_modules/esbuild/package.json'), 'utf8'))
const beautifulPkg = JSON.parse(await readFile(resolve(here, 'node_modules/beautiful-mermaid/package.json'), 'utf8'))
const elkPkg = JSON.parse(await readFile(resolve(here, 'node_modules/elkjs/package.json'), 'utf8'))
const entitiesPkg = JSON.parse(await readFile(resolve(here, 'node_modules/entities/package.json'), 'utf8'))
const packageLock = JSON.parse(await readFile(resolve(here, 'package-lock.json'), 'utf8'))
const beautifulLock = packageLock.packages?.['node_modules/beautiful-mermaid']
const editorPackages = await Promise.all(editorPackageNames.map(async name => {
  const packageRoot = resolve(here, 'node_modules', name)
  const manifest = JSON.parse(await readFile(resolve(packageRoot, 'package.json'), 'utf8'))
  const license = await readFile(resolve(packageRoot, 'LICENSE'), 'utf8')
  return { name, version: manifest.version, license }
}))
const sourceArtifacts = await Promise.all([
  'build.mjs',
  'verify.mjs',
  'package.json',
  'package-lock.json',
  'src/BeautifulMermaidWorker.js',
  'src/MarkdownBlockEditor.js',
  'src/MarkdownReferencePresentation.js',
  'src/MarkdownReferenceResolver.js',
  'src/MarkdownLiveEditor.js',
  'src/MarkdownLiveEditorAsset.js',
  'src/MarkdownLiveEditorLoader.js',
  'src/MarkdownDocumentBridge.js',
  'src/MermaidDiagramRenderer.js',
].map(async artifact => {
  const buffer = await readFile(resolve(here, artifact))
  return {
    artifact: `scripts/diagram-renderer/${artifact}`,
    bytes: buffer.length,
    sha256: createHash('sha256').update(buffer).digest('hex'),
  }
}))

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

for (const [entry, outfile] of [
  ['src/MermaidDiagramRenderer.js', controllerFile],
  ['src/MarkdownDocumentBridge.js', bridgeFile],
  ['src/MarkdownLiveEditorAsset.js', editorFile],
]) {
  const result = await build({
    entryPoints: [resolve(here, entry)],
    outfile,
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
  const inputs = Object.keys(result.metafile.inputs)
  if (entry === 'src/MarkdownDocumentBridge.js') {
    const eagerEditorInput = inputs.find(input =>
      input.includes('/node_modules/@codemirror/') || input.endsWith('/src/MarkdownLiveEditor.js')
    )
    if (eagerEditorInput) {
      throw new Error(`Markdown document bridge eagerly bundles the live editor: ${eagerEditorInput}`)
    }
  }
}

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
  // elk-worker.min.js otherwise mistakes the outer Web Worker for its own
  // dispatcher and exports no FakeWorker constructor. The vendored upstream
  // sync layout needs that in-process FakeWorker so ELK stays in this worker.
  define: { self: 'undefined', global: 'globalThis' },
})

const workerSource = new TextDecoder().decode(workerBuild.outputFiles[0].contents)
const workerLoader = `(()=>{const key="__ImagenBeautifulMermaidWorkerSource";if(typeof globalThis[key]!=="string")Object.defineProperty(globalThis,key,{value:${JSON.stringify(workerSource)},configurable:true,enumerable:false,writable:false})})();\n`
await writeFile(outFile, workerLoader)

const bytesBuffer = await readFile(outFile)
const controllerBuffer = await readFile(controllerFile)
const bridgeBuffer = await readFile(bridgeFile)
const editorBuffer = await readFile(editorFile)
const markedBuffer = await readFile(markedFile)
const officialMermaidBuffer = await readFile(officialMermaidFile)
const sha256 = createHash('sha256').update(bytesBuffer).digest('hex')
const editorSHA256 = createHash('sha256').update(editorBuffer).digest('hex')
const metadata = {
  artifact: 'beautiful-mermaid-worker.min.js',
  upstream,
  packageVersions: {
    'beautiful-mermaid': beautifulPkg.version,
    elkjs: elkPkg.version,
    entities: entitiesPkg.version,
    esbuild: esbuildPkg.version,
    ...Object.fromEntries(editorPackages.map(pkg => [pkg.name, pkg.version])),
  },
  build: {
    entry: 'scripts/diagram-renderer/src/BeautifulMermaidWorker.js',
    command: 'npm ci && npm run build',
    format: 'lazy source loader + iife worker',
    platform: 'browser',
    target: 'es2022',
    minify: true,
    legalComments: 'none',
  },
  workerProtocol: {
    input: {
      requestID: 'string | number',
      revision: 'string | number',
      source: 'string',
      options: 'RenderOptions',
    },
    outputSuccess: {
      requestID: 'string | number',
      revision: 'string | number',
      ok: true,
      svg: 'string',
    },
    outputFailure: {
      requestID: 'string | number | null',
      revision: 'string | number | null',
      ok: false,
      error: 'string',
    },
  },
  renderOptions: {
    bg: 'string?',
    fg: 'string?',
    line: 'string?',
    accent: 'string?',
    muted: 'string?',
    surface: 'string?',
    border: 'string?',
    font: 'string?',
    padding: 'number?',
    nodeSpacing: 'number?',
    layerSpacing: 'number?',
    componentSpacing: 'number?',
    transparent: 'boolean?',
    interactive: 'boolean?',
  },
  bytes: bytesBuffer.length,
  workerPayloadBytes: new TextEncoder().encode(workerSource).length,
  sha256,
  shellArtifacts: [
    {
      artifact: 'mermaid-diagram-renderer.min.js',
      entry: 'scripts/diagram-renderer/src/MermaidDiagramRenderer.js',
      bytes: controllerBuffer.length,
      sha256: createHash('sha256').update(controllerBuffer).digest('hex'),
    },
    {
      artifact: 'markdown-document-bridge.min.js',
      entry: 'scripts/diagram-renderer/src/MarkdownDocumentBridge.js',
      bytes: bridgeBuffer.length,
      sha256: createHash('sha256').update(bridgeBuffer).digest('hex'),
    },
  ],
  lazyArtifacts: [
    {
      artifact: 'markdown-live-editor.min.js',
      entry: 'scripts/diagram-renderer/src/MarkdownLiveEditorAsset.js',
      protocolVersion: 1,
      bytes: editorBuffer.length,
      sha256: editorSHA256,
    },
  ],
  staticArtifacts: [
    {
      artifact: 'marked.min.js',
      version: '4.3.0',
      bytes: markedBuffer.length,
      sha256: createHash('sha256').update(markedBuffer).digest('hex'),
    },
    {
      artifact: 'mermaid.min.js',
      version: '11.12.0',
      bytes: officialMermaidBuffer.length,
      sha256: createHash('sha256').update(officialMermaidBuffer).digest('hex'),
    },
  ],
  sourceArtifacts,
}

await writeFile(metadataFile, JSON.stringify(metadata, null, 2) + '\n')
await writeFile(checksumFile, sha256 + '  beautiful-mermaid-worker.min.js\n')
await writeFile(editorChecksumFile, editorSHA256 + '  markdown-live-editor.min.js\n')
await writeFile(
  markedChecksumFile,
  createHash('sha256').update(markedBuffer).digest('hex') + '  marked.min.js\n'
)
await writeFile(
  officialMermaidChecksumFile,
  createHash('sha256').update(officialMermaidBuffer).digest('hex') + '  mermaid.min.js\n'
)
await copyFile(resolve(here, 'node_modules/beautiful-mermaid/LICENSE'), licenseFile)
await copyFile(
  resolve(here, 'node_modules/elkjs/LICENSE.md'),
  resolve(outDir, 'Licenses/ELK-LICENSE.md')
)
await copyFile(
  resolve(here, 'node_modules/entities/LICENSE'),
  resolve(outDir, 'Licenses/Entities-LICENSE')
)
await writeFile(
  editorLicenseFile,
  editorPackages.map(pkg => `# ${pkg.name} ${pkg.version}\n\n${pkg.license.trim()}\n`).join('\n')
)

console.log(JSON.stringify({ outFile, bytes: bytesBuffer.length, sha256 }, null, 2))
