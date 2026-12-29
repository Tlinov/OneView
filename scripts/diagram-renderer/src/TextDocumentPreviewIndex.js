import { RangeSet, RangeValue, StateField } from "@codemirror/state";

const display = /\$\$|\\(?:[\[\]]|(?:begin|end)\{(?:equation|align|gather|multline|displaymath)\*?\})/u;
const diagram = /(?:`{3,}|~{3,})\s*mermaid(?:\s|`|$)/iu;
const marker = new RangeValue();

// Mark whole lines so an edit can create or destroy a delimiter on either
// side of the insertion, including when a newline is removed.
function scan(doc, from, to, result) {
  const first = doc.lineAt(from);
  let offset = first.from;
  for (const text of doc.iterLines(first.number, doc.lineAt(to).number + 1)) {
    if (display.test(text)) result.math.push(marker.range(offset, offset + text.length));
    if (text.includes("|") && text.includes("-")) result.tables.push(marker.range(offset, offset + text.length));
    if (diagram.test(text)) result.diagrams.push(marker.range(offset, offset + text.length));
    offset += text.length + 1;
  }
}

export const previewMarkers = StateField.define({
  create({ doc }) {
    const found = { math: [], diagrams: [], tables: [] };
    scan(doc, 0, doc.length, found);
    return { math: RangeSet.of(found.math), diagrams: RangeSet.of(found.diagrams), tables: RangeSet.of(found.tables) };
  },
  update(previous, tr) {
    if (!tr.docChanged) return previous;
    const doc = tr.newDoc;
    const additions = { math: [], diagrams: [], tables: [] };
    const touched = [];
    tr.changes.iterChangedRanges((_a, _b, start, end) => {
      const from = doc.lineAt(start).from, to = doc.lineAt(end).to;
      const last = touched.at(-1);
      if (last && last.to >= from) last.to = to;
      else touched.push({ from, to });
    });
    for (const { from, to } of touched) scan(doc, from, to, additions);
    function update(ranges, add) {
      if (!ranges.size) return add.length ? RangeSet.of(add) : ranges;
      ranges = ranges.map(tr.changes);
      for (const { from, to } of touched) {
        ranges = ranges.update({ filterFrom: from, filterTo: to, filter: (a, b) => b < from || a > to });
      }
      return add.length ? ranges.update({ add }) : ranges;
    }
    return {
      math: update(previous.math, additions.math),
      diagrams: update(previous.diagrams, additions.diagrams),
      tables: update(previous.tables, additions.tables),
    };
  },
});

export function hasDiagramFence(state) {
  return Boolean(state.field(previewMarkers, false)?.diagrams.size);
}
