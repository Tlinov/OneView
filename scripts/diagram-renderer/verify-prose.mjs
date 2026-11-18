import assert from 'node:assert/strict'
import { history, redo, undo } from '@codemirror/commands'
import { Compartment, EditorState } from '@codemirror/state'
import { documentText } from './src/TextDocumentLineEndings.js'
import { editorPosition, literalProse, proseDocument, sourcePosition, storedChanges, storedText } from './src/TextDocumentProse.js'

export function verifyProseEditing() {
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

  const markdown = '# TITLE\n\n~~~\n\n1. EXAMPLE\n\n~~~\n\nSetext\n------\n'
  assert.equal(open(markdown).doc.toString(), markdown, 'existing Markdown structures must stay literal')
}
