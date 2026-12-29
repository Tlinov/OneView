import { invertedEffects } from "@codemirror/commands";
import { ChangeSet, EditorState, Facet, StateEffect, MapMode, RangeSet, RangeValue, StateField, Text } from "@codemirror/state";

class LineEnding extends RangeValue {
  constructor(value) { super(); this.value = value; }
  eq(other) { return this.value === other.value; }
  get startSide() { return 1; }
  get endSide() { return -1; }
  get mapMode() { return MapMode.TrackDel; }
}

// Index exceptions by logical newline, independent of character positions.
// Switching to reading mode inserts inferred headings outside the undo history.
// It changes offsets, but never the number or order of line separators.
const restoreEndings = StateEffect.define();
const exceptions = StateField.define({
  create() { return RangeSet.empty; },
  update(previous, tr) {
    // CodeMirror groups adjacent edits in reverse order for undo. The final
    // snapshot is the persistent RangeSet before the whole group.
    const restored = tr.effects.findLast(effect => effect.is(restoreEndings));
    if (restored) return restored.value;
    if (!tr.docChanged || previous === RangeSet.empty) return previous;

    const doc = tr.startState.doc, edits = [];
    let remaining = previous;
    tr.changes.iterChanges((start, end, _from, _to, inserted) => {
      const from = doc.lineAt(start).number - 1, to = doc.lineAt(end).number - 1;
      if (from === to && inserted.lines === 1) return;
      if (from < to) remaining = remaining.update({
        filterFrom: from, filterTo: to, filter: (at, end) => at < from || end > to,
      });
      // One slot per newline. Newly inserted slots use the preferred ending.
      edits.push({ from, to, insert: " ".repeat(inserted.lines - 1) });
    });
    if (!edits.length) return previous;
    return remaining.map(ChangeSet.of(edits, doc.lines - 1));
  },
});

const rememberEndings = invertedEffects.of(tr => {
  const before = tr.startState.field(exceptions);
  return before === tr.state.field(exceptions) ? [] : [restoreEndings.of(before)];
});

export function documentText(source, present) {
  const { lines, preferred, initial, differentWidths } = source.includes("\r") ? splitLineEndings(source)
    : { lines: source.split("\n"), preferred: "\n", initial: RangeSet.empty };
  const original = Text.of(lines);
  const presentation = present?.(original);
  return {
    doc: presentation?.doc ?? original,
    extensions: [EditorState.lineSeparator.of(preferred), exceptions.init(() => initial),
      differentWidths ? widthAdjustment.of(indexWidths(preferred.length, differentWidths)) : [],
      rememberEndings, presentation?.extensions ?? []],
  };
}

function splitLineEndings(source) {
  const counts = new Map();
  for (const [ending] of source.matchAll(/\r\n?|\n/gu)) {
    counts.set(ending, (counts.get(ending) || 0) + 1);
  }
  let preferred, most = 0;
  for (const [ending, count] of counts) if (count > most) { preferred = ending; most = count; }
  if (counts.size === 1) return { lines: source.split(preferred), preferred, initial: RangeSet.empty };

  const lines = [], ranges = [];
  let last = 0;
  for (const match of source.matchAll(/\r\n?|\n/gu)) {
    const line = source.slice(last, match.index);
    lines.push(line);
    if (match[0] !== preferred) ranges.push(new LineEnding(match[0]).range(lines.length - 1, lines.length));
    last = match.index + match[0].length;
  }
  lines.push(source.slice(last));
  const differentWidths = preferred.length === 2 ? ranges.length : counts.get("\r\n");
  return { lines, preferred, initial: RangeSet.of(ranges), differentWidths };
}

export function exactText(state, from = 0, to = state.doc.length) {
  const ranges = state.field(exceptions, false);
  if (!ranges || ranges === RangeSet.empty || from === to) return state.sliceDoc(from, to);
  let start = from, output = "";
  const first = state.doc.lineAt(from).number - 1, last = state.doc.lineAt(to).number - 1;
  if (first === last) return state.sliceDoc(from, to);
  ranges.between(first, last, (line, end, marker) => {
    if (line < first || end > last) return;
    const at = state.doc.line(end).to;
    output += state.sliceDoc(start, at) + marker.value;
    start = at + 1;
  });
  return output + state.sliceDoc(start, to);
}

// One buffer per document, shared across history. Only the original separators
// can differ in width, since inserted newlines always use the preferred ending.
const widthAdjustment = Facet.define({ combine: values => values[0] });

function indexWidths(width, capacity) {
  let ends, active = new WeakMap();
  return (ranges, count) => {
    if (!count || ranges === RangeSet.empty) return 0;
    let index = active.get(ranges);
    if (!index) {
      // Rewind after a newline change or undo. Never pin a discarded RangeSet
      // through its iterator, or keep a separate buffer for older revisions.
      index = { cursor: ranges.iter(), size: 0 };
      active = new WeakMap([[ranges, index]]);
      ends ??= new Uint32Array(capacity);
    }
    const { cursor } = index;
    while (cursor.value && cursor.to <= count) {
      if (cursor.value.value.length !== width) ends[index.size++] = cursor.to;
      cursor.next();
    }
    let low = 0, high = index.size;
    while (low < high) {
      const middle = (low + high) >>> 1;
      if (ends[middle] <= count) low = middle + 1;
      else high = middle;
    }
    return width === 1 ? low : -low;
  };
}

export function fileOffset(state, pos) {
  const width = state.lineBreak.length, adjust = state.facet(widthAdjustment);
  if (width === 1 && !adjust) return pos;
  const count = state.doc.lineAt(pos).number - 1;
  return pos + count * (width - 1) + (adjust ? adjust(state.field(exceptions), count) : 0);
}
