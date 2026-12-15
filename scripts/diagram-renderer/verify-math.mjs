import assert from 'node:assert/strict'
import { markdown } from '@codemirror/lang-markdown'
import { mermaidBlocks } from './src/TextDocumentLivePreview.js'
import { hasDiagramFence, previewMarkers } from './src/TextDocumentPreviewIndex.js'
import { EditorState } from '@codemirror/state'
import {
  ensureMathEngine,
  hasMathSyntax,
  isMathEngineLoaded,
  renderMathToHTML,
  markdownDisplayMath,
  latexDisplayMath,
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
  const blocks = state.field(markdownDisplayMath)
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
}

function verifyPreviewIndex() {
  const extensions = [markdown(), previewMarkers, markdownDisplayMath]
  let state = EditorState.create({ doc: '$a$$\n\n$$b$$\n', extensions })
  function edit(changes) {
    state = state.update({ changes }).state
    const fresh = EditorState.create({ doc: state.doc, extensions })
    assert.deepEqual(state.field(markdownDisplayMath), fresh.field(markdownDisplayMath))
    assert.equal(hasDiagramFence(state), hasDiagramFence(fresh))
    return state.field(markdownDisplayMath).map(block => block.tex)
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
  assert.deepEqual(latex.field(latexDisplayMath).map(block => block.tex), ['y', '\\begin{align}\na=b\n\\end{align}'])
  const commented = latex.update({ changes: { from: 8, insert: '%' } }).state
  assert.equal(commented.field(latexDisplayMath).length, 1)
}
