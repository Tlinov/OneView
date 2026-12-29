import assert from 'node:assert/strict'
import { classHighlighter, highlightTree } from '@lezer/highlight'
import { TreeFragment } from '@lezer/common'
import { GFM, parser } from '@lezer/markdown'
import { EditorView } from '@codemirror/view'
import { sourceInteraction, activeSourceBlocks } from './src/TextDocumentSourceBlocks.js'
import { tableEditing } from './src/TextDocumentTables.js'
import { visibleMarkdownTree } from './src/TextDocumentHighlighting.js'
import { reuseProseParagraph } from './src/TextDocumentParagraph.js'
import { markdown } from '@codemirror/lang-markdown'
import { language, syntaxTree } from '@codemirror/language'
import { proseMarkdownLanguage } from './src/TextDocumentEditorConfiguration.js'
import { history, redo, undo } from '@codemirror/commands'
import { Compartment, EditorState, Transaction } from '@codemirror/state'
import { documentText } from './src/TextDocumentLineEndings.js'
import { editorPosition, literalProse, prepareProseView, proseDocument, sourcePosition, storedChanges, storedText } from './src/TextDocumentProse.js'

export function verifyProseEditing() {
  verifyReadingModeUndo()
  verifyLargeProseEdits()
  verifyParagraphAndTableUpdates()
  const literal = documentText('Текст без разметки.\nЕщё текст.')
  const grammar = markdown()
  let plain = EditorState.create({ doc: literal.doc, extensions: proseMarkdownLanguage(literal.doc, grammar) })
  assert.equal(plain.facet(language), null)
  plain = plain.update({ changes: { from: 0, insert: 'Ещё ' } }).state
  assert.equal(plain.facet(language), null)
  plain = plain.update({ changes: { from: 0, insert: '## ' } }).state
  assert.equal(syntaxTree(plain).topNode.firstChild.name, 'ATXHeading2')

  const original = 'ЗАГОЛОВОК\r\nПодзаголовок 🙂\nАбзац.\r\n\r\nНазначение\r\n\r\n1. ОБЩАЯ ЦЕЛЬ\n'
  const presentation = new Compartment()
  function open(source) {
    const { doc, extensions } = documentText(source, proseDocument)
    return EditorState.create({ doc, extensions: [extensions, history(), presentation.of([])] })
  }
  let state = open(original), file = original
  const target = { get state() { return state }, dispatch(tr) {
    const changes = storedChanges(state, tr.state, tr.changes)
    for (const { from, to, insert } of changes.reverse()) file = file.slice(0, from) + insert + file.slice(to)
    state = tr.state
    assert.equal(file, storedText(state), 'native deltas disagree with the full file snapshot')
  } }
  const edit = changes => target.dispatch(state.update({ changes }))
  assert.equal(state.doc.line(1).text, '# ЗАГОЛОВОК')
  assert.equal(state.doc.line(5).text, '### Назначение')
  assert.equal(state.doc.line(7).text, '## 1. ОБЩАЯ ЦЕЛЬ')
  assert.equal(storedText(state), original)
  for (let pos = 0; pos <= sourcePosition(state, state.doc.length); pos++)
    assert.equal(sourcePosition(state, editorPosition(state, pos)), pos)

  edit({ from: state.doc.line(3).to, insert: '字' })
  assert.equal(file, original.replace('Абзац.', 'Абзац.字'))
  assert.ok(undo(target))
  assert.equal(file, original)

  edit({ from: 1, insert: '#' })
  assert.equal(file, '## ' + original)
  assert.equal(open(file).doc.line(1).text, '## ЗАГОЛОВОК')
  assert.equal(storedText(open(file)), file)
  assert.ok(undo(target))
  assert.equal(file, original)
  target.dispatch(state.update({ effects: presentation.reconfigure(literalProse) }))
  assert.ok(redo(target))
  assert.equal(file, '## ' + original)
  target.dispatch(state.update({ effects: presentation.reconfigure([]) }))
  assert.ok(undo(target))

  edit({ from: state.doc.line(5).to, insert: ' проекта' })
  const renamed = original.replace('Назначение', '### Назначение проекта')
  assert.equal(file, renamed)
  target.dispatch(state.update({ effects: presentation.reconfigure(literalProse) }))
  assert.ok(undo(target))
  assert.equal(file, original)
  assert.ok(redo(target))
  assert.equal(file, renamed)
  assert.ok(undo(target))
  target.dispatch(state.update({ effects: presentation.reconfigure([]) }))

  edit({ from: state.doc.line(3).to, to: state.doc.line(5).from })
  assert.equal(file, original.replace('Абзац.\r\n\r\nНазначение', 'Абзац.Назначение'))
  assert.ok(undo(target))
  assert.equal(file, original)
  edit({ from: state.doc.line(1).to, insert: state.lineBreak })
  assert.equal(file, original.replace('ЗАГОЛОВОК', 'ЗАГОЛОВОК\r\n'))
  assert.ok(undo(target))
  assert.equal(file, original)

  target.dispatch(state.update({ effects: presentation.reconfigure(literalProse) }))
  edit({ from: state.doc.line(5).to, insert: ' проекта' })
  assert.equal(file, original.replace('Назначение', 'Назначение проекта'))
  assert.ok(undo(target))
  assert.equal(file, original)
  assert.ok(redo(target))
  assert.equal(file, original.replace('Назначение', 'Назначение проекта'))

  const joined = state.doc.line(2).to
  edit({ from: joined, to: joined + 1, insert: ' — ' })
  assert.equal(file, original.replace('Назначение', 'Назначение проекта').replace('🙂\n', '🙂 — '))
  assert.ok(undo(target))
  assert.equal(file, original.replace('Назначение', 'Назначение проекта'))

  const authored = '# TITLE\n\n~~~\n\n1. EXAMPLE\n\n~~~\n\nSetext\n------\n'
  assert.equal(open(authored).doc.toString(), authored, 'existing Markdown structures must stay literal')
}

function verifyReadingModeUndo() {
  const original = 'TITLE\nbody\r\n'
  const { doc, extensions } = documentText(original)
  const presentation = new Compartment()
  let state = EditorState.create({ doc, extensions: [extensions, history(), presentation.of(literalProse)] })
  const target = { get state() { return state }, dispatch(tr) { state = tr.state } }
  target.dispatch(state.update({ changes: { from: doc.length - 1, to: doc.length } }))
  const prose = prepareProseView(state)
  const tr = state.update({
    changes: prose.changes,
    effects: [presentation.reconfigure([]), ...prose.effects],
    annotations: Transaction.addToHistory.of(false),
  })
  assert.deepEqual(storedChanges(state, tr.state, tr.changes), [])
  target.dispatch(tr)
  assert.equal(state.doc.line(1).text, '# TITLE')
  assert.ok(undo(target))
  assert.equal(storedText(state), original)
  assert.ok(redo(target))
  assert.equal(storedText(state), 'TITLE\nbody')
}

function verifyLargeProseEdits() {
  const count = 4096
  const original = 'intro.\n\n' + '1. ГЛАВА\r\n\r\nтекст.\r\n\r\n'.repeat(count)
  const { doc, extensions } = documentText(original, proseDocument)
  assert.equal(doc.line(3).text, '## 1. ГЛАВА')
  const mode = new Compartment()
  let state = EditorState.create({ doc, extensions: [extensions, history(), mode.of([])] })
  let file = original
  const target = { get state() { return state }, dispatch(tr) {
    for (const { from, to, insert } of storedChanges(state, tr.state, tr.changes).reverse()) {
      file = file.slice(0, from) + insert + file.slice(to)
    }
    state = tr.state
  } }
  const separators = Array.from(original.matchAll(/\r?\n/gu), match => match.index)
  for (const line of [1, count * 2 + 1, count * 4 + 1]) {
    const pos = state.doc.line(line).to
    const literal = sourcePosition(state, pos)
    assert.equal(editorPosition(state, literal), pos)
    // Count document lookups instead of asserting a machine-dependent time.
    // Previously every insertion read each of the 4096 heading lines twice.
    const input = state.doc
    let reads = 0
    const lineAt = input.lineAt
    input.lineAt = function (at) { reads++; return lineAt.call(this, at) }
    try {
      target.dispatch(state.update({ changes: { from: pos, insert: '🙂' } }))
    } finally { delete input.lineAt }
    assert.ok(reads < 128, 'local typing walked unrelated headings')
    const offset = separators[line - 1]
    assert.equal(file, original.slice(0, offset) + '🙂' + original.slice(offset))
    assert.equal(storedText(state), file)
    assert.ok(undo(target))
    assert.equal(file, original)
  }
  const heading = state.doc.line(count * 2 + 3)
  target.dispatch(state.update({ changes: { from: heading.to, insert: '!' } }))
  const renamed = file
  assert.ok(renamed.includes('## 1. ГЛАВА!\r\n'))
  assert.equal(storedText(state), renamed)
  target.dispatch(state.update({ effects: mode.reconfigure(literalProse) }))
  assert.ok(undo(target))
  assert.equal(file, original)
  assert.ok(redo(target))
  assert.equal(file, renamed)
  assert.equal(storedText(state), renamed)
}

function verifyParagraphAndTableUpdates() {
  const grammar = parser.configure([GFM, reuseProseParagraph])
  const source = '1. ГЛАВА\n\nтекст.\n\n'.repeat(300)
  const tree = grammar.parse(source)
  const at = source.lastIndexOf('текст.') + 6
  for (const insert of ['абв', ' **важно**', '\n\n# Новый', '\n\nA | B\n--|--', ' www.test.net']) {
    const fragments = TreeFragment.applyChanges(TreeFragment.addTree(tree),
      [{ fromA: at, toA: at, fromB: at, toB: at + insert.length }])
    const next = source.slice(0, at) + insert + source.slice(at)
    const incremental = grammar.parse(next, fragments)
    if (insert === 'абв') assert.equal(incremental.children[0], tree.children[0])
    const nodes = result => {
      const all = []
      result.iterate({ enter(node) { all.push([node.name, node.from, node.to]) } })
      return all
    }
    assert.deepEqual(nodes(incremental), nodes(grammar.parse(next)))
  }

  const sample = source + '> ### Тема\n> **выделение** и [ссылка](some.md)\n\n- item\n'
  const full = grammar.parse(sample)
  const from = sample.indexOf('Тема'), to = sample.length - 2
  const clipped = visibleMarkdownTree(full, from, to)
  assert.ok(clipped.children.length < 5)
  function colors(tree) {
    const found = []
    highlightTree(tree, classHighlighter, (a, b, cls) => found.push([a, b, cls]), from, to)
    return found
  }
  assert.ok(colors(full).length > 2)
  assert.deepEqual(colors(clipped), colors(full))

  const extensions = [markdown({ extensions: [GFM] }), sourceInteraction, activeSourceBlocks, tableEditing]
  let state = EditorState.create({ doc: '', extensions })
  for (const source of ['a | b\n---|---\nc | d', 'a | b\n------\nc | d',
    '> a | b\n> ---|---\n> c | d', '- a | b\n  ---|---\n  c | d', '~~~\n---|---\n~~~']) {
    state = state.update({ changes: { from: 0, to: state.doc.length, insert: source } }).state
    let expected = 0
    syntaxTree(state).iterate({ enter(node) { if (node.name === 'Table') expected++ } })
    assert.equal(state.facet(EditorView.blockWrappers)[0].size, expected)
  }
}
