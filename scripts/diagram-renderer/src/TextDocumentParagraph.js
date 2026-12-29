import { Tree } from "@lezer/common";

// Fragments describe unchanged text. Near an edge Lezer may keep only
// the prefix or suffix. Treat the whole unrepresented region as changed,
// even if several edits were batched there.
function editedRange(fragments, length) {
  if (!fragments.length || fragments.length > 2) return null;
  const first = fragments[0], last = fragments.at(-1), tree = first.tree;
  const prefix = !first.openStart && !first.from && !first.offset;
  const suffix = !last.openEnd && last.to === length && last.to + last.offset === tree.length;
  if (last.tree !== tree || (!prefix && !suffix) || (fragments.length === 2 && !(prefix && suffix))) return null;
  const from = prefix ? first.to : 0, to = suffix ? last.from + last.offset : tree.length;
  const delta = length - tree.length;
  return from <= to && from <= to + delta ? { tree, from, to, delta } : null;
}

// Remember one validated paragraph per immutable tree. In a long line only
// the edited slice and possible new "www." boundaries need to be read again.
const checkedParagraph = new WeakMap();

function plainLine(input, start, end, change) {
  if (end <= start || !/^\p{L}/u.test(input.read(start, Math.min(end, start + 2)))) return false;
  const checked = checkedParagraph.get(change.tree);
  const known = checked?.start === start && checked.end === end - change.delta;
  if (!known && input.lineChunks && input.chunk(start).length < end - start) return false;
  const text = known
    ? input.read(Math.max(start, change.from - 3), Math.min(end, change.to + change.delta + 3))
    : input.read(start, end);
  return !/[^\p{L}\p{M}\p{N} .,!?;…'—-]/u.test(text) && !/www\./iu.test(text);
}

// Lezer's Markdown parser normally walks all reusable top-level blocks again.
// For an isolated, unformatted paragraph, reuse the balanced tree itself.
// Any change that could alter block structure or markup uses the normal parser.
export const reuseProseParagraph = {
  wrap(inner, input, fragments, ranges) {
    if (ranges.length !== 1 || ranges[0].from || ranges[0].to !== input.length) return inner;
    const change = editedRange(fragments, input.length);
    if (!change) return inner;
    const { tree: previous, from, to, delta } = change;
    const block = previous.resolve(from, from ? -1 : 1);
    if (block.name !== "Paragraph" || !block.parent?.type.isTop || block.firstChild ||
        from < block.from || to > block.to) return inner;
    const start = block.from, end = block.to + delta;
    // Trailing spaces can be a hard break only if another line continues
    // this paragraph. Require a blank line or the end of the document.
    if (start && (start < 2 || input.read(start - 2, start) !== "\n\n")) return inner;
    const after = input.read(end, Math.min(input.length, end + 2));
    if (after !== "" && after !== "\n" && after !== "\n\n") return inner;
    if (!plainLine(input, start, end, change)) return inner;
    const tree = resizeParagraph(previous, start, delta);
    if (!tree) return inner;
    if (tree !== previous) checkedParagraph.set(tree, { start, end });
    return {
      parsedPos: input.length, stoppedAt: null,
      stopAt(pos) { this.stoppedAt = pos; },
      advance() { return tree; },
    };
  },
};

function resizeParagraph(tree, pos, delta) {
  if (!delta) return tree;
  let children = tree.children, positions = tree.positions;
  if (children.length) {
    const index = positions.findLastIndex(offset => offset <= pos);
    if (index < 0 || !(children[index] instanceof Tree)) return null;
    const updated = resizeParagraph(children[index], pos - positions[index], delta);
    if (!updated) return null;
    children = children.with(index, updated);
    positions = positions.map((offset, i) => i <= index ? offset : offset + delta);
  } else if (pos || tree.type.name !== "Paragraph") return null;
  return new Tree(tree.type, children, positions, tree.length + delta, tree.propValues);
}
