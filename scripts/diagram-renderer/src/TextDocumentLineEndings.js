import { invertedEffects } from "@codemirror/commands";
import { ChangeSet, EditorState, StateEffect, MapMode, RangeSet, RangeValue, StateField, Text } from "@codemirror/state";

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
    if (!tr.docChanged || !previous.size) return previous;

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
  const { lines, preferred, initial } = source.includes("\r") ? splitLineEndings(source)
    : { lines: source.split("\n"), preferred: "\n", initial: RangeSet.empty };
  const original = Text.of(lines);
  const presentation = present?.(original);
  const changes = presentation?.changes;
  return {
    doc: changes ? changes.apply(original) : original,
    extensions: [EditorState.lineSeparator.of(preferred), exceptions.init(() => initial),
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
  return { lines, preferred, initial: RangeSet.of(ranges) };
}

export function exactText(state, from = 0, to = state.doc.length) {
  const ranges = state.field(exceptions, false);
  if (!ranges?.size) return state.sliceDoc(from, to);
  let start = from, output = "";
  const first = state.doc.lineAt(from).number - 1, last = state.doc.lineAt(to).number - 1;
  ranges.between(first, last, (line, end, marker) => {
    if (line < first || end > last) return;
    const at = state.doc.line(end).to;
    output += state.sliceDoc(start, at) + marker.value;
    start = at + 1;
  });
  return output + state.sliceDoc(start, to);
}

export function fileOffset(state, pos) {
  const width = state.lineBreak.length, ranges = state.field(exceptions, false);
  if (width === 1 && !ranges?.size) return pos;
  const count = state.doc.lineAt(pos).number - 1;
  let offset = pos + count * (width - 1);
  ranges?.between(0, count, (_at, end, marker) => {
    if (end <= count) offset += marker.value.length - width;
  });
  return offset;
}
