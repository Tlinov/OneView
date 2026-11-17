import { EditorState } from '@codemirror/state'
import { history, undo, redo } from '@codemirror/commands'
import { documentText, exactText, fileOffset } from './src/TextDocumentLineEndings.js'
import { formatMarkdownSelection, minimalTextChange } from './src/TextDocumentFormatting.js'

export function verifyFormattingCommands() {
  verifyMixedLineEndings()
  const selected = (source, from, to, command) => formatMarkdownSelection(
    source,
    { anchor: from, head: to },
    command,
  )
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

  const diff = minimalTextChange('Header\nAlpha\nFooter', 'Header\n**Alpha**\nFooter', '\r\n')
  requireValue(
    diff.from === 7 && diff.to === 12 && diff.insert === '**Alpha**',
    'minimalTextChange did not isolate the formatted span',
  )
  const multilineDiff = minimalTextChange('One\nTwo', '1. One\n2. Two', '\r\n')
  requireValue(
    multilineDiff.from === 0 && multilineDiff.to === 4 && multilineDiff.insert === '1. One\r\n2. ',
    'minimalTextChange did not preserve configured CRLF line breaks',
  )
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
