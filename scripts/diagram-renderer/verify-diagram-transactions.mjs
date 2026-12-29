import assert from 'node:assert/strict'
import { Compartment, EditorState, StateEffect } from '@codemirror/state'
import { TextDocumentEditor } from './src/TextDocumentEditor.js'
import { emptyVocabulary } from './src/TextDocumentEditorSupport.js'
import { TextDocumentTransactions } from './src/TextDocumentTransactionLifecycle.js'

// Keep the real editor, transaction lifecycle and generated worker host. Only
// the browser worker, the SVG DOM conversion and the clock are absent in Node.
function makeEditor() {
  const renderer = new globalThis.MermaidDiagramRenderer({ officialMermaidURL: '' })
  const worker = renderer.worker
  const requests = []
  worker.ensureWorker = async () => {
    worker.worker ??= { postMessage(message) { requests.push(message) }, terminate() {} }
  }
  renderer.render = async (source, { revision }) => ({
    engine: 'beautiful', svg: await worker.render(source, {}, revision),
  })
  const editor = Object.assign(Object.create(TextDocumentEditor.prototype), {
    diagramRenderer: renderer, diagramBlocks: [], diagramResults: new Map(),
    editableCompartment: new Compartment(), readOnlyCompartment: new Compartment(),
    wrapCompartment: new Compartment(), presentationCompartment: new Compartment(),
    refreshPreviewEffect: StateEffect.define(), refreshPreview() {}, postMessage() {},
    view: {
      state: EditorState.create({ doc: 'flowchart TD\nA --> B' }),
      setState(state) { this.state = state }, contentDOM: { blur() {} },
    },
    viewport: { waitForDocumentLayout() {}, discardPreparedViewport() {} },
    context: { documentID: 'A' }, committedRevision: 12, pendingRevision: 12,
    visibleGeneration: 1, commitCount: 1, displayMode: 'automatic',
    profile: { kind: 'mermaid' }, vocabulary: emptyVocabulary,
  })
  const transactions = editor.transactions = new TextDocumentTransactions(editor)
  const prepare = revision => transactions.prepareDocument({
    source: 'flowchart TD\nC --> D', revision, documentID: 'B',
    presentationProfile: editor.profile, viewMode: 'automatic', vocabulary: emptyVocabulary,
  })
  function finish(revision) {
    const request = requests.at(-1)
    assert.equal(request?.revision, revision)
    assert.equal(worker.inspect().activeRevision, revision)
    assert.equal(worker.inspect().pending, 1)
    worker.receive({ ...request, ok: true, svg: '<svg/>' })
  }
  return { editor, transactions, worker, prepare, finish }
}

const turn = () => new Promise(resolve => setImmediate(resolve))

export async function verifyDiagramTransactions() {
  const timers = new Map()
  const { setTimeout, clearTimeout } = globalThis
  globalThis.setTimeout = (callback, delay) => {
    const handle = {}
    timers.set(handle, { callback, delay })
    return handle
  }
  globalThis.clearTimeout = handle => timers.delete(handle)
  const localTimers = () => [...timers].filter(([, timer]) => timer.delay === 120)
  const runLocal = () => {
    const list = localTimers()
    assert.equal(list.length, 1)
    const [[handle, timer]] = list
    timers.delete(handle)
    return timer.callback()
  }
  try {
    for (const outcome of ['discard', 'rollback', 'commit']) {
      const { editor, transactions, worker, prepare, finish } = makeEditor()
      editor.scheduleLocalDiagramRender()
      editor.scheduleLocalDiagramRender()
      assert.equal(localTimers().length, 1, 'typing must clear the previous timeout')
      const oldTimer = localTimers()[0][1]
      const running = outcome === 'rollback' ? runLocal() : null
      await turn()
      const candidate = prepare(13)
      await turn()
      assert.equal(localTimers().length, 0, 'preparation must clear any pending local timeout')
      if (running) await running
      else await oldTimer.callback() // already queued when the timer was cleared
      if (outcome === 'commit') {
        editor.scheduleLocalDiagramRender()
        assert.equal(localTimers().length, 0, 'local edits must not take over a busy worker')
      }
      assert.equal(worker.inspect().activeRevision, 13)
      assert.equal(worker.inspect().pending, 1)
      if (outcome === 'discard') {
        await transactions.discardPreparedDocument(13)
        assert.equal(worker.inspect().pending, 0)
        assert.equal((await candidate).status, 'stale')
      } else {
        finish(13)
        assert.equal((await candidate).status, 'prepared')
        assert.equal(transactions.preparedDocument.lastError, null)
        await transactions.installPreparedDocument(13)
        if (outcome === 'commit') {
          transactions.acknowledgeCommit(13)
          transactions.finalizeCommit(13)
          assert.deepEqual(editor.engines, ['beautiful'])
          assert.equal(editor.context.documentID, 'B')
          assert.equal(timers.size, 0)
          continue
        }
        await transactions.rollbackCommit(13)
      }
      assert.equal(editor.context.documentID, 'A')
      assert.equal(editor.committedRevision, 12)
      const restored = runLocal()
      await turn()
      finish(12)
      await restored
      assert.deepEqual(editor.engines, ['beautiful'])
      assert.equal(editor.lastError, null)
      assert.equal(timers.size, 0)
    }
    // A late discard for B must leave the newer candidate in charge.
    const { editor, transactions, worker, prepare, finish } = makeEditor()
    editor.scheduleLocalDiagramRender()
    const first = prepare(13)
    await turn()
    const second = prepare(14)
    await turn()
    await transactions.discardPreparedDocument(13)
    assert.equal((await first).status, 'stale')
    assert.equal(editor.pendingRevision, 14)
    assert.equal(worker.inspect().activeRevision, 14)
    assert.equal(localTimers().length, 0)
    finish(14)
    assert.equal((await second).status, 'prepared')
    await transactions.discardPreparedDocument(14)
    const restored = runLocal()
    await turn()
    finish(12)
    await restored
    assert.deepEqual(editor.engines, ['beautiful'])
    assert.equal(timers.size, 0)
  } finally {
    Object.assign(globalThis, { setTimeout, clearTimeout })
  }
}
