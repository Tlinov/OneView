// Inferred markers are installed once. Editing can retire them and undo can
// restore them, but their order never changes. Keep one leaf per original ID.
// Subtrees share their children across revisions, even after a position shift.
function leaf(id, range) {
  const from = range?.from ?? Infinity, to = range?.to ?? -Infinity;
  return { id, from, to, width: range ? to - from : 0 };
}

function branch(left, right) {
  return {
    id: right.id, left, right, shift: 0,
    from: Math.min(left.from, right.from), to: Math.max(left.to, right.to),
    width: left.width + right.width,
  };
}

function shift(node, distance) {
  if (!distance || !node.width) return node;
  return { ...node, from: node.from + distance, to: node.to + distance, shift: (node.shift ?? 0) + distance };
}

function left(node) { return shift(node.left, node.shift); }
function right(node) { return shift(node.right, node.shift); }
function range({ id, from, to }) { return { id, from, to }; }

export function headingIndex(ranges, from = 0, to = ranges.length) {
  if (from === to) return null;
  if (from + 1 === to) return leaf(from, ranges[from]);
  const middle = (from + to) >>> 1;
  return branch(headingIndex(ranges, from, middle), headingIndex(ranges, middle, to));
}

export function setHeading(node, id, value) {
  if (!node.left) return leaf(id, value);
  return id <= node.left.id ? branch(setHeading(left(node), id, value), right(node))
    : branch(left(node), setHeading(right(node), id, value));
}

export function mapHeadings(node, tr, keep) {
  if (!node?.width || !tr.docChanged) return node;
  // Editing the title itself also makes its entire marker authored.
  if (!tr.changes.touchesRange(node.from, tr.startState.doc.lineAt(node.to).to)) {
    return shift(node, tr.changes.mapPos(node.from, 1) - node.from);
  }
  if (node.left) return branch(mapHeadings(left(node), tr, keep), mapHeadings(right(node), tr, keep));
  const from = tr.changes.mapPos(node.from, 1), to = tr.changes.mapPos(node.to, -1);
  return leaf(node.id, from < to && keep(node) ? { from, to } : null);
}

export function* headings(node, from = 0, to = Infinity) {
  if (!node?.width || node.to < from || node.from > to) return;
  if (!node.left) yield range(node);
  else {
    yield* headings(left(node), from, to);
    yield* headings(right(node), from, to);
  }
}

// Compare membership only. A shared subtree shifted by ordinary typing has
// no history effects and needs no changes to the projected text.
export function changedHeadings(before, after, removed = [], added = []) {
  if (before === after) return { removed, added };
  if (!before) { for (const marker of headings(after)) added.push(marker); }
  else if (!after) { for (const marker of headings(before)) removed.push(marker); }
  else if (before.left !== after.left || before.right !== after.right) {
    changedHeadings(left(before), left(after), removed, added);
    changedHeadings(right(before), right(after), removed, added);
  } else if (before.width !== after.width) {
    if (before.width) removed.push(range(before));
    if (after.width) added.push(range(after));
  }
  return { removed, added };
}

export function sourceOffset(node, pos) {
  if (!node?.width || pos <= node.from) return pos;
  if (pos >= node.to) return pos - node.width;
  if (!node.left) return node.from;
  if (pos < node.right.from + node.shift) return sourceOffset(left(node), pos);
  return sourceOffset(right(node), pos) - node.left.width;
}

export function editorOffset(node, pos) {
  if (!node?.width || pos < node.from) return pos;
  if (pos >= node.to - node.width) return pos + node.width;
  if (pos < node.right.from + node.shift - node.left.width) return editorOffset(left(node), pos);
  return editorOffset(right(node), pos + node.left.width);
}
