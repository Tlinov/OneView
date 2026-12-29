import assert from 'node:assert/strict'
import { EditorState } from '@codemirror/state'
import { history, undo, redo } from '@codemirror/commands'
import { documentText, exactText, fileOffset } from './src/TextDocumentLineEndings.js'
import { markdownFormattingTransaction } from './src/TextDocumentFormatting.js'
import { storedChanges } from './src/TextDocumentProse.js'

export function verifyFormattingCommands() {
  verifyMixedLineEndings()
  const selected = (source, anchor, head, command) => {
    const state = EditorState.create({ ...documentText(source), selection: { anchor, head } })
    const format = markdownFormattingTransaction(state, command)
    if (!format) return { applied: false, source }
    const tr = state.update(format)
    return { applied: true, source: exactText(tr.state), selection: tr.state.selection.main,
      edits: storedChanges(state, tr.state, tr.changes) }
  }
  const inlineCases = [
    ['bold', '**Alpha**'],
    ['italic', '*Alpha*'],
    ['strikethrough', '~~Alpha~~'],
    ['inline-code', '`Alpha`'],
  ]
  for (const [command, expected] of inlineCases) {
    const result = selected('Alpha', 0, 5, command)
    requireValue(result.source === expected, `${command} formatting changed the wrong source`)
  }

  const bold = selected('Alpha', 0, 5, 'bold')
  requireValue(bold.selection.anchor === 2 && bold.selection.head === 7,
    'bold formatting lost the selected text')
  const unbold = selected(bold.source, bold.selection.anchor, bold.selection.head, 'bold')
  requireValue(unbold.source === 'Alpha', 'bold formatting did not toggle')
  const boldItalic = selected(
    bold.source,
    bold.selection.anchor,
    bold.selection.head,
    'italic',
  )
  requireValue(boldItalic.source === '***Alpha***',
    'italic formatting removed an adjacent bold marker')
  const boldAgain = selected(
    boldItalic.source,
    boldItalic.selection.anchor,
    boldItalic.selection.head,
    'italic',
  )
  requireValue(boldAgain.source === '**Alpha**',
    'italic formatting did not toggle independently from bold')

  const heading = selected('Title', 3, 3, 'heading-2')
  requireValue(heading.source === '## Title' && heading.selection.head === 6,
    'heading formatting lost the caret')
  requireValue(selected('## Title', 0, 8, 'paragraph').source === 'Title',
    'paragraph formatting did not remove the heading')

  const lineCases = [
    ['blockquote', '> Alpha'],
    ['unordered-list', '- Alpha'],
    ['task-list', '- [ ] Alpha'],
  ]
  for (const [command, expected] of lineCases) {
    requireValue(selected('Alpha', 0, 5, command).source === expected,
      `${command} formatting changed the wrong line`)
  }
  const list = selected('One\nTwo', 0, 7, 'ordered-list')
  requireValue(list.source === '1. One\n2. Two', 'ordered list formatting is not sequential')

  const code = selected('let value = 1', 0, 13, 'code-block')
  requireValue(code.source === '```\nlet value = 1\n```',
    'code block formatting changed the payload')
  const uncode = selected(code.source, 0, code.source.length, 'code-block')
  requireValue(uncode.source === 'let value = 1', 'code block formatting did not toggle')

  const unknown = selected('Alpha', 0, 5, 'unknown')
  requireValue(!unknown.applied && unknown.source === 'Alpha',
    'unknown formatting command mutated source')

  assert.deepEqual(selected('Header\r\nAlpha\r\nFooter', 7, 12, 'bold').edits,
    [{ from: 8, to: 8, insert: '**' }, { from: 13, to: 13, insert: '**' }])
  assert.deepEqual(selected('One\r\nTwo', 0, 7, 'ordered-list').edits,
    [{ from: 0, to: 0, insert: '1. ' }, { from: 5, to: 5, insert: '2. ' }])
  for (const [command, expected] of [
    ['bold', '**a\nb\r\nc\rd**'],
    ['code-block', '```\na\nb\r\nc\rd\n```'],
    ['blockquote', '> a\n> b\r\n> c\r> d'],
    ['ordered-list', '1. a\n2. b\r\n3. c\r4. d'],
  ]) {
    const original = 'a\nb\r\nc\rd'
    const { doc, extensions } = documentText(original)
    let state = EditorState.create({ doc, extensions: [extensions, history()], selection: { anchor: doc.length, head: 0 } })
    let file = original
    const target = { get state() { return state }, dispatch(tr) {
      for (const { from, to, insert } of storedChanges(state, tr.state, tr.changes).reverse()) {
        file = file.slice(0, from) + insert + file.slice(to)
      }
      state = tr.state
      assert.equal(file, exactText(state))
    } }
    target.dispatch(state.update(markdownFormattingTransaction(state, command)))
    assert.equal(file, expected)
    assert.ok(undo(target))
    assert.equal(file, original)
    assert.ok(redo(target))
    assert.equal(file, expected)
  }
}

function requireValue(condition, message) {
  if (!condition) throw new Error(message)
}

function verifyMixedLineEndings() {
  const source = 'a\r\nb\nc\r\nd\rZ'
  const { doc, extensions } = documentText(source)
  let state = EditorState.create({ doc, extensions: [...extensions, history()] })
  const target = { get state() { return state }, dispatch(transaction) { state = transaction.state } }
  state = state.update({ changes: { from: 1, to: 7, insert: '新' } }).state
  requireValue(exactText(state) === 'a新\rZ', 'editing changed an untouched line ending')
  undo(target)
  requireValue(exactText(state) === source, 'undo lost a mixed line ending')
  for (let at = 0; at <= state.doc.length; ++at)
    requireValue(fileOffset(state, at) === exactText(state, 0, at).length, 'incorrect physical text offset')
  redo(target)
  requireValue(exactText(state) === 'a新\rZ', 'redo changed line endings')
}
