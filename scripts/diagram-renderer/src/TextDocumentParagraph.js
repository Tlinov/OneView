import { Tree } from "@lezer/common";

// Lezer's Markdown parser normally walks all reusable top-level blocks again.
// For an isolated, unformatted paragraph, reuse the balanced tree itself.
// Any change that could alter block structure or markup uses the normal parser.
export const reuseProseParagraph = {
  wrap(inner, input, fragments, ranges) {
    if (fragments.length !== 2 || ranges.length !== 1 || ranges[0].from || ranges[0].to !== input.length) return inner;
    const [prefix, suffix] = fragments;
    if (prefix.tree !== suffix.tree || prefix.from || prefix.offset || prefix.openStart || suffix.openEnd ||
        suffix.to !== input.length || suffix.to + suffix.offset !== prefix.tree.length) return inner;
    const from = prefix.to, to = suffix.from + suffix.offset, delta = -suffix.offset;
    const block = prefix.tree.resolve(from, -1);
    if (block.name !== "Paragraph" || !block.parent?.type.isTop || block.firstChild || to > block.to) return inner;
    const end = block.to + delta;
    if ((block.from > 0 && (block.from < 2 || input.read(block.from - 2, block.from) !== "\n\n")) ||
        (end < input.length && input.read(end, Math.min(end + 2, input.length)) !== "\n\n")) return inner;
    const text = input.read(block.from, end);
    if (!/^\p{L}[\p{L}\p{M}\p{N} .,!?;…'—-]*$/u.test(text) || text.endsWith(" ") || /www\./iu.test(text)) return inner;
    const tree = resizeParagraph(prefix.tree, block.from, delta);
    if (!tree) return inner;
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
