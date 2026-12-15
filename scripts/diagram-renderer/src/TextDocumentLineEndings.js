import { invertedEffects } from "@codemirror/commands";
import { EditorState, StateEffect, MapMode, RangeSet, RangeValue, StateField, Text } from "@codemirror/state";

class LineEnding extends RangeValue {
  constructor(value) { super(); this.value = value; }
  eq(other) { return this.value === other.value; }
  get startSide() { return 1; }
  get endSide() { return -1; }
  get mapMode() { return MapMode.TrackDel; }
}

// History stores logical CodeMirror text. Keep the original separator when undo
// reintroduces a removed newline in a document with mixed line endings.
const restoreEnding = StateEffect.define({
  map(range, changes) {
    const from = changes.mapPos(range.from, 1), to = changes.mapPos(range.to, -1);
    return to > from ? range.value.range(from, to) : undefined;
  },
});

const exceptions = StateField.define({
  create() { return RangeSet.empty; },
  update(previous, tr) {
    let ranges = previous;
    if (ranges.size) tr.changes.iterChangedRanges((from, to) => {
      if (to > from) ranges = ranges.update({
        filterFrom: from, filterTo: to, filter: (at, end) => at < from || end > to,
      });
    });
    ranges = ranges.map(tr.changes);
    const restored = tr.effects.filter(effect => effect.is(restoreEnding)).map(effect => effect.value);
    if (restored.length) ranges = ranges.update({ add: restored, sort: true });
    return ranges;
  },
});

const rememberRemovedEndings = invertedEffects.of(tr => {
  const ranges = tr.startState.field(exceptions);
  if (!tr.docChanged || !ranges.size) return [];
  const restore = [];
  tr.changes.iterChangedRanges((from, to) => {
    if (from === to) return;
    ranges.between(from, to, (at, end, value) => {
      if (at >= from && end <= to) restore.push(restoreEnding.of(value.range(at, end)));
    });
  });
  return restore;
});

export function documentText(source, present) {
  const { lines, preferred, initial } = source.includes("\r") ? splitLineEndings(source)
    : { lines: source.split("\n"), preferred: "\n", initial: RangeSet.empty };
  const original = Text.of(lines);
  const presentation = present?.(original);
  const changes = presentation?.changes;
  return {
    doc: changes ? changes.apply(original) : original,
    extensions: [EditorState.lineSeparator.of(preferred), exceptions.init(() => changes ? initial.map(changes) : initial),
      rememberRemovedEndings, presentation?.extensions ?? []],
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
  let offset = 0, last = 0;
  for (const match of source.matchAll(/\r\n?|\n/gu)) {
    const line = source.slice(last, match.index);
    lines.push(line);
    offset += line.length;
    if (match[0] !== preferred) ranges.push(new LineEnding(match[0]).range(offset, offset + 1));
    offset++;
    last = match.index + match[0].length;
  }
  lines.push(source.slice(last));
  return { lines, preferred, initial: RangeSet.of(ranges) };
}

export function exactText(state, from = 0, to = state.doc.length) {
  const ranges = state.field(exceptions, false);
  if (!ranges?.size) return state.sliceDoc(from, to);
  let start = from, output = "";
  ranges.between(from, to, (at, end, marker) => {
    if (at < from || end > to) return;
    output += state.sliceDoc(start, at) + marker.value;
    start = end;
  });
  return output + state.sliceDoc(start, to);
}

export function fileOffset(state, pos) {
  const lineBreak = state.lineBreak;
  let offset = lineBreak.length === 1 ? pos : pos + state.doc.lineAt(pos).number - 1;
  state.field(exceptions, false)?.between(0, pos, (_at, end, marker) => {
    if (end <= pos) offset += marker.value.length - lineBreak.length;
  });
  return offset;
}
