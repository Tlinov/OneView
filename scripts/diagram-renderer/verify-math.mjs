import { displayMathBlocks, latexDisplayMath, markdownDisplayMath } from './src/TextDocumentMathIndex.js'
import assert from 'node:assert/strict'
import { markdown } from '@codemirror/lang-markdown'
import { sourceInteraction, activeSourceBlocks } from './src/TextDocumentSourceBlocks.js'
import { livePreviewExtension, mermaidBlocks } from './src/TextDocumentLivePreview.js'
import { hasDiagramFence, previewMarkers } from './src/TextDocumentPreviewIndex.js'
import { EditorState, StateEffect } from '@codemirror/state'
import {
  ensureMathEngine,
  hasMathSyntax,
  isMathEngineLoaded,
  renderMathToHTML,
  scanInlineMathInLine,
} from './src/TextDocumentMath.js'

function requireCondition(condition, message) {
  if (!condition) throw new Error(message)
}

export async function verifyMathRendering() {
  verifyPreviewIndex()
  requireCondition(!hasMathSyntax('Plain prose without equations or LaTeX markers.'),
    'plain prose falsely triggered math loading')
  await ensureMathEngine('Plain prose without equations.')
  requireCondition(!isMathEngineLoaded(),
    'math engine loaded eagerly on plain prose')

  const currency = scanInlineMathInLine('Prices range from $5 to $10 today, or $100 total.', 0, [], false)
  requireCondition(currency.length === 0,
    `currency tokens falsely parsed as math: ${JSON.stringify(currency)}`)

  const inline = scanInlineMathInLine(
    'Coordinates $x_1, y_2, z_3$, black hole ($-n$), vacuum $\\frac{+1}{-1}$ and \\(L = R\\).',
    0,
    [],
    false,
  )
  requireCondition(inline.length === 4, `expected 4 inline formulas, got ${inline.length}`)
  requireCondition(inline[0].tex === 'x_1, y_2, z_3', 'subscript inline formula drifted')
  requireCondition(inline[1].tex === '-n', 'parenthesized signed formula drifted')
  requireCondition(inline[2].tex === '\\frac{+1}{-1}', 'fraction inline formula drifted')
  requireCondition(inline[3].tex === 'L = R', 'escaped paren formula drifted')

  const texCommented = scanInlineMathInLine('Active $a + b$ % ignored $c + d$', 0, [], true)
  requireCondition(texCommented.length === 1 && texCommented[0].tex === 'a + b',
    'LaTeX comment tail was not excluded from math scanning')

  const docSource = [
    'Intro paragraph.',
    '$$',
    '\\begin{array}{|c|c|}',
    '\\hline',
    '+1 & -1 \\\\',
    '\\hline',
    '\\end{array}',
    '$$',
    '\\begin{equation}',
    'W_R = \\dfrac{+1}{-1}',
    '\\end{equation}',
  ].join('\n')
  const state = EditorState.create({ doc: docSource, extensions: [previewMarkers, markdownDisplayMath] })
  const blocks = [...displayMathBlocks(state.field(markdownDisplayMath))]
  requireCondition(blocks.length === 2, `expected 2 display math blocks, got ${blocks.length}`)

  const loaded = await ensureMathEngine(docSource)
  requireCondition(loaded && isMathEngineLoaded(), 'temml failed to load lazily')
  const arrayMathML = renderMathToHTML(blocks[0].tex, true)
  const eqnMathML = renderMathToHTML(blocks[1].tex, true)
  const fracMathML = renderMathToHTML('\\frac{+1}{-1}', false)
  requireCondition(arrayMathML?.includes('<math') && arrayMathML.includes('<mtable'),
    'array with hline did not compile to MathML mtable')
  requireCondition(eqnMathML?.includes('<math') && eqnMathML.includes('<mfrac'),
    'equation environment did not compile to MathML mfrac')
  requireCondition(fracMathML?.includes('<math') && fracMathML.includes('<mfrac'),
    'inline fraction did not compile to MathML')
  await verifyFormulaUpdates()
}

function verifyPreviewIndex() {
  const extensions = [markdown(), previewMarkers, markdownDisplayMath]
  let state = EditorState.create({ doc: '$a$$\n\n$$b$$\n', extensions })
  function edit(changes) {
    state = state.update({ changes }).state
    const fresh = EditorState.create({ doc: state.doc, extensions })
    assert.deepEqual([...displayMathBlocks(state.field(markdownDisplayMath))],
      [...displayMathBlocks(fresh.field(markdownDisplayMath))])
    assert.equal(hasDiagramFence(state), hasDiagramFence(fresh))
    return [...displayMathBlocks(state.field(markdownDisplayMath))].map(block => block.tex)
  }
  assert.deepEqual(edit({ from: 0, insert: '$' }), ['a', 'b'])
  const blocks = state.field(markdownDisplayMath)
  state = state.update({ selection: { anchor: 2 } }).state
  assert.equal(state.field(markdownDisplayMath), blocks)
  assert.deepEqual(edit([{ from: 0, insert: '~~~\n' }, { from: 6, insert: '~~~\n' }]), ['b'])
  assert.deepEqual(edit({ from: 0, to: 4 }), ['a'])
  assert.deepEqual(edit({ from: 6, to: 10 }), ['a', 'b'])
  assert.deepEqual(edit([{ from: 1, to: 2 }, { from: 3, to: 4 }]), ['b'])
  edit({ from: 0, to: state.doc.length, insert: '~~~mermai\ngraph TD\nA-->B' })
  assert.equal(hasDiagramFence(state), false)
  edit({ from: 9, insert: 'd' })
  assert.equal(hasDiagramFence(state), true)
  const diagrams = () => mermaidBlocks(state, { kind: 'markdown' })
  assert.equal(diagrams()[0].source, 'graph TD\nA-->B')
  edit({ from: state.doc.length, insert: '\n~~~' })
  assert.equal(diagrams()[0].source, 'graph TD\nA-->B')
  edit({ from: 2, to: 4 })
  assert.deepEqual(diagrams(), [])

  const latex = EditorState.create({
    doc: '% \\[x\\]\n\\[y\\]\n\\begin{align}\na=b\n\\end{align}',
    extensions: [previewMarkers, latexDisplayMath],
  })
  assert.deepEqual([...displayMathBlocks(latex.field(latexDisplayMath))].map(block => block.tex), ['y', '\\begin{align}\na=b\n\\end{align}'])
  const commented = latex.update({ changes: { from: 8, insert: '%' } }).state
  assert.equal(commented.field(latexDisplayMath).blocks.size, 1)
}

async function verifyFormulaUpdates() {
  const temml = (await import('temml')).default
  const render = temml.renderToString
  let calls = 0
  temml.renderToString = function (...args) { calls++; return render.apply(this, args) }
  try {
    const editor = { diagramBlocks: [], refreshPreviewEffect: StateEffect.define() }
    const extensions = [sourceInteraction, activeSourceBlocks, livePreviewExtension(editor, {}, false, true)]
    for (const count of [512, 513, 3000]) {
      const doc = 'before\n\n' + Array.from({ length: count }, (_, i) => '$$x_{' + i + '}=a+b$$\n\n').join('') + 'after'
      let state = EditorState.create({ doc, extensions })
      state = state.update({ effects: editor.refreshPreviewEffect.of(null) }).state
      const generation = state.field(latexDisplayMath).generation
      calls = 0
      for (const from of [doc.length, doc.indexOf('\n\n', doc.length / 2) + 1, 0]) {
        state = state.update({ changes: { from, insert: 'x' } }).state
        assert.equal(state.field(latexDisplayMath).generation, generation)
      }
      assert.equal(calls, 0, 'editing prose recompiled unchanged formulas')
      const first = [...displayMathBlocks(state.field(latexDisplayMath))]
      assert.equal(first.length, count)
      assert.equal(first[0].from, doc.indexOf('$$') + 1)
      const pos = first[0].from + 2, variable = 'z_{' + count + '}'
      state = state.update({ changes: { from: pos, to: pos + 5, insert: variable } }).state
      const next = [...displayMathBlocks(state.field(latexDisplayMath))]
      assert.equal(next[0].tex, variable + '=a+b')
      const shift = variable.length - 5
      assert.deepEqual(next.slice(1), first.slice(1).map(({ from, to, tex }) => ({ from: from + shift, to: to + shift, tex })))
      assert.equal(calls, 0, 'offscreen widgets should not render before mounting')
      assert.ok(renderMathToHTML(next[0].tex, true).includes('<math'))
      assert.equal(calls, 1)
    }
  } finally { temml.renderToString = render }

  const extensions = [previewMarkers, latexDisplayMath]
  let state = EditorState.create({ doc: '$$\nx\n$$\n\n\\begin{align}\na=b\n\\end{align}', extensions })
  for (const changes of [{ from: 3, insert: '%' }, { from: 3, to: 4 },
    { from: 0, to: 1 }, { from: 0, insert: '$' }, { from: 5, to: 7 }, { from: 5, insert: '$$' }]) {
    state = state.update({ changes }).state
    const fresh = EditorState.create({ doc: state.doc, extensions })
    assert.deepEqual([...displayMathBlocks(state.field(latexDisplayMath))],
      [...displayMathBlocks(fresh.field(latexDisplayMath))])
  }
}
