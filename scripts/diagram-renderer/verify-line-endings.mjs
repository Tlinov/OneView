import assert from 'node:assert/strict'
import { history, redo, undo } from '@codemirror/commands'
import { EditorState, RangeSet } from '@codemirror/state'
import { documentText, fileOffset } from './src/TextDocumentLineEndings.js'
import { storedChanges, storedText } from './src/TextDocumentProse.js'

function open(original) {
  const { doc, extensions } = documentText(original)
  let state = EditorState.create({ doc, extensions: [extensions, history()] })
  let file = original
  return {
    get state() { return state },
    dispatch(tr) {
      for (const { from, to, insert } of storedChanges(state, tr.state, tr.changes).reverse()) {
        file = file.slice(0, from) + insert + file.slice(to)
      }
      state = tr.state
    },
    verify(expected) {
      assert.deepEqual(Buffer.from(file), Buffer.from(expected))
      assert.deepEqual(Buffer.from(storedText(state)), Buffer.from(expected))
      // CodeMirror uses UTF-16 positions, with one slot even for CRLF.
      let pos = 0
      for (const match of expected.matchAll(/\r\n|[\s\S]/g)) {
        assert.equal(fileOffset(state, pos++), match.index)
      }
      assert.equal(pos, state.doc.length)
      assert.equal(fileOffset(state, pos), expected.length)
    },
  }
}

function verifyHistory(preferred, other, last) {
  const original = '🙂' + preferred + 'b' + other + 'c' + last + 'd' + preferred + 'e'
  const target = open(original)
  target.verify(original)
  const { doc } = target.state
  const edited = preferred + '🙂' + preferred + 'bc' + last + 'd' + preferred + 'e!'
  target.dispatch(target.state.update({ changes: [
    { from: 0, insert: preferred },
    { from: doc.line(2).to, to: doc.line(3).from },
    { from: doc.length, insert: '!' },
  ] }))
  target.verify(edited)
  assert.ok(undo(target))
  target.verify(original)
  assert.ok(redo(target))
  target.verify(edited)
  assert.ok(undo(target))
  target.verify(original)
}

function verifyBoundedWork() {
  const count = 4096
  const original = 'a\nb\r\n'.repeat(count)
  const target = open(original)
  const { state } = target
  const edits = Array.from({ length: 100 }, (_, i) => ({ from: state.doc.length - 99 + i, insert: 'x' }))
  let expected = original
  for (const { from, insert } of edits.slice().reverse()) {
    const at = from + Math.floor(from / 4)
    expected = expected.slice(0, at) + insert + expected.slice(at)
  }
  // Count visits instead of timing a particular machine. Measure only the
  // delta conversion, excluding the full snapshot used as the test oracle.
  const tr = state.update({ changes: edits })
  const { iter, between } = RangeSet.prototype
  let visits = 0
  RangeSet.prototype.iter = function (...args) {
    const cursor = iter.apply(this, args)
    const next = cursor.next
    cursor.next = function () { visits++; next.call(this) }
    return cursor
  }
  RangeSet.prototype.between = function (from, to, callback) {
    return between.call(this, from, to, (...args) => { visits++; return callback(...args) })
  }
  try {
    assert.equal(fileOffset(state, 4), 5)
    assert.ok(visits <= 1, 'a lookup at the beginning scanned later separators')
    target.dispatch(tr)
    assert.ok(visits <= count, 'a batch of edits repeatedly scanned the same prefix')
    const first = visits
    assert.equal(fileOffset(target.state, target.state.doc.length), expected.length)
    assert.equal(fileOffset(target.state, 4), 5)
    assert.equal(visits, first, 'ordinary typing discarded the index')
  } finally {
    Object.assign(RangeSet.prototype, { iter, between })
  }
  target.verify(expected)
  assert.ok(undo(target))
  target.verify(original)
  assert.ok(redo(target))
  target.verify(expected)
}

export function verifyLineEndings() {
  verifyHistory('\n', '\r\n', '\r')
  verifyHistory('\r\n', '\r', '\n')
  verifyHistory('\r', '\n', '\r\n')
  verifyHistory('\n', '\r', '\n')
  verifyBoundedWork()
}
