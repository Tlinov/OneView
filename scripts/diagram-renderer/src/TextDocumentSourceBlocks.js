import { syntaxTree } from "@codemirror/language";
import { StateEffect, StateField } from "@codemirror/state";

export const sourceFocus = StateEffect.define();
export const pointerSelection = StateEffect.define();

export const sourceInteraction = StateField.define({
  create: () => ({ focused: false, pointing: false }),
  update(value, tr) {
    let { focused, pointing } = value;
    for (const effect of tr.effects) {
      if (effect.is(sourceFocus)) focused = effect.value;
      if (effect.is(pointerSelection)) pointing = effect.value;
    }
    return focused === value.focused && pointing === value.pointing ? value : { focused, pointing };
  },
});

function sourceBlockAt(state, head) {
  const line = state.doc.lineAt(head);
  // Indentation and container markers are part of the authored block too.
  const first = line.text.search(/\S/u);
  const pos = Math.max(head, line.from + Math.max(0, first));
  let node = syntaxTree(state).resolve(pos, pos === line.to ? -1 : 1);
  let block;
  for (; node && !node.type.isTop; node = node.parent) {
    if (!node.type.is("Block")) continue;
    if (node.name === "BulletList" || node.name === "OrderedList") continue;
    block = node;
    if (node.name !== "Paragraph" && node.name !== "Task") break;
  }
  return block ? { from: state.doc.lineAt(block.from).from, to: state.doc.lineAt(block.to).to }
    : { from: line.from, to: line.to };
}

export function showsSource(blocks, from, to = from) {
  return blocks.some(block => from >= block.from && to <= block.to);
}

const empty = [];
export const activeSourceBlocks = StateField.define({
  create: () => empty,
  update(previous, tr) {
    const state = tr.state;
    const interaction = state.field(sourceInteraction);
    if (state.readOnly || !interaction.focused) return empty;
    // Keep the presentation under the mouse stable until WebKit has placed
    // the caret or completed the selection and delivered the click.
    if (interaction.pointing && !tr.docChanged) return previous;
    if (!tr.reconfigured && !tr.selection && !tr.docChanged && interaction === tr.startState.field(sourceInteraction)
        && syntaxTree(state) === syntaxTree(tr.startState)) return previous;
    const blocks = [];
    for (const range of state.selection.ranges) {
      const block = sourceBlockAt(state, range.head);
      if (!range.empty) {
        if (range.from < block.from || range.to > block.to) continue;
        if (!tr.docChanged && !showsSource(previous, range.from, range.to)) continue;
      }
      if (!showsSource(blocks, block.from, block.to)) blocks.push(block);
    }
    if (blocks.length === previous.length &&
        blocks.every((block, i) => block.from === previous[i].from && block.to === previous[i].to)) {
      return previous;
    }
    return blocks.length ? blocks : empty;
  },
});
