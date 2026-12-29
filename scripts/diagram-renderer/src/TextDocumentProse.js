import { invertedEffects } from "@codemirror/commands";
import { ChangeSet, EditorState, StateEffect, StateField, Text } from "@codemirror/state";
import { Decoration, EditorView, ViewPlugin } from "@codemirror/view";
import { DocInput, language, syntaxTree } from "@codemirror/language";
import { GFM, parser } from "@lezer/markdown";
import { exactText, fileOffset } from "./TextDocumentLineEndings.js";
import {
  headingIndex, headings, mapHeadings, setHeading, changedHeadings, sourceOffset, editorOffset,
} from "./TextDocumentHeadingIndex.js";

const proseParser = parser.configure(GFM);
const maxHeadingLength = 72;

function inferredLevel(doc, line, title = line.text) {
  if (!title || title.length > maxHeadingLength || !/^(?:\p{Lu}|\d)/u.test(title) ||
      title.trimEnd() !== title || /[.!?;:,]$/u.test(title)) return 0;
  const capitals = title === title.toLocaleUpperCase() && title !== title.toLocaleLowerCase();
  if (line.number === 1 && capitals) return 1;
  if (capitals && /^\d+(?:\.\d+)*[.)]\s/u.test(title)) return 2;
  if (line.number > 1 && line.number < doc.lines && /^\p{Lu}/u.test(title) &&
      title.split(/\s+/u).length <= 6 && !doc.line(line.number - 1).text.trim() &&
      !doc.line(line.number + 1).text.trim()) return 3;
  return 0;
}

// A numbered heading can be parsed as a list. Titles inside fences, quotes
// and tables belong to those blocks, even when they look like prose headings.
function isHeadingContext(tree, pos, level) {
  let node = tree.resolve(pos, 1);
  while (node.parent && !node.parent.type.isTop) node = node.parent;
  return node.name === "Paragraph" || (level === 2 && node.name === "OrderedList");
}

// Each range covers actual, editable characters in CodeMirror. Only its presence
// in this set distinguishes a suggested heading marker from bytes in the file.
const suggest = StateEffect.define({
  map(range, changes) {
    const from = changes.mapPos(range.from, 1), to = changes.mapPos(range.to, -1);
    return from < to ? { ...range, from, to } : undefined;
  },
});

const makeAuthored = StateEffect.define();
const installSuggestions = StateEffect.define();

const suggestions = StateField.define({
  create: () => null,
  update(previous, tr) {
    const installed = tr.effects.find(effect => effect.is(installSuggestions));
    if (installed) return headingIndex(installed.value);
    const history = tr.isUserEvent("undo") || tr.isUserEvent("redo");
    let index = mapHeadings(previous, tr, range => history || keepsSuggestion(tr, range));
    for (const effect of tr.effects) {
      if (effect.is(suggest)) index = setHeading(index, effect.value.id, effect.value);
      if (effect.is(makeAuthored)) index = setHeading(index, effect.value, null);
    }
    return index;
  },
});

function editsHeading(tr, range) {
  const line = tr.startState.doc.lineAt(range.from);
  if (!tr.changes.touchesRange(line.from, line.to)) return false;
  let edited = false;
  tr.changes.iterChanges((from, to, _nextFrom, _nextTo, inserted) => {
    if (from < line.to && to > line.from) edited = true;
    if (from === line.from && inserted.length && inserted.line(inserted.lines).length) edited = true;
    if (from === line.to && inserted.length && inserted.line(1).length) edited = true;
  });
  return edited;
}

function keepsSuggestion(tr, range) {
  if (!editsHeading(tr, range)) return true;
  if (!tr.startState.field(rawMarkers, false)) return false;
  const from = tr.changes.mapPos(range.from, 1), to = tr.changes.mapPos(range.to, -1);
  const line = tr.newDoc.lineAt(from), length = range.to - range.from;
  return line.from === from && to - from === length &&
    line.text.startsWith("#".repeat(length - 1) + " ") &&
    inferredLevel(tr.newDoc, line, line.text.slice(length)) === length - 1;
}

const rememberSuggestions = invertedEffects.of(tr => {
  if (!tr.docChanged) return [];
  const { removed, added } = changedHeadings(tr.startState.field(suggestions), tr.state.field(suggestions));
  return [...removed.map(range => suggest.of(range)), ...added.map(range => makeAuthored.of(range.id))];
});

// Isolated lines of words can only form paragraphs or numbered lists.
// In every other case (including indented, fenced or multi-line blocks)
// let the same Markdown grammar decide which titles are safe to infer.
function inferredMarkers(doc) {
  const candidates = [];
  let number = 1, from = 0, simple = true, previous = "";
  for (const text of doc.iterLines()) {
    if (simple && text && (previous || !/^[\p{L}\d]/u.test(text) ||
        /[^\p{L}\p{M}\p{N} .,!?:;()…'«»—-]/u.test(text))) simple = false;
    const level = inferredLevel(doc, { number, text });
    if (level) candidates.push({ number, from, level });
    previous = text;
    from += text.length + 1;
    number++;
  }
  if (!candidates.length) return null;
  const tree = simple ? null : proseParser.parse(new DocInput(doc));
  const insertions = [], ranges = [];
  let shift = 0;
  for (const { number, from, level } of candidates) {
    if (tree && !isHeadingContext(tree, from, level)) continue;
    // The first all-caps line is a level-one title only outside lists.
    if (!tree && level === 1 && !isHeadingContext(proseParser.parse(doc.line(1).text), 0, level)) continue;
    const insert = "#".repeat(level) + " ";
    insertions.push({ number, from, insert });
    ranges.push({ from: from + shift, to: from + shift + insert.length });
    shift += insert.length;
  }
  return ranges.length ? { insertions, ranges } : null;
}

export function proseDocument(doc) {
  const markers = inferredMarkers(doc);
  if (!markers) return {};
  // Cold opening has no selection or history to map. Build the presented
  // document once instead of applying thousands of individual insertions.
  const lines = doc.toJSON();
  for (const { number, insert } of markers.insertions) lines[number - 1] = insert + lines[number - 1];
  return { doc: Text.of(lines), extensions: [suggestions.init(() => headingIndex(markers.ranges)),
    rememberSuggestions, removeHiddenFragments] };
}

export function prepareProseView(state) {
  if (state.field(suggestions, false)) return {};
  const markers = inferredMarkers(state.doc);
  if (!markers) return {};
  // Newly installed fields are initialized against the old document. Record
  // each inferred range in the coordinates after the insertion.
  return { changes: ChangeSet.of(markers.insertions, state.doc.length), effects: [
    StateEffect.appendConfig.of([suggestions, rememberSuggestions, removeHiddenFragments]),
    installSuggestions.of(markers.ranges),
  ] };
}

export function literalDocument(state) {
  const index = state.field(suggestions, false);
  return index?.width ? ChangeSet.of([...headings(index)], state.doc.length).apply(state.doc) : state.doc;
}

export function sourcePosition(state, pos) {
  return sourceOffset(state.field(suggestions, false), pos);
}

export function editorPosition(state, pos) {
  const index = state.field(suggestions, false);
  const length = state.doc.length - (index?.width ?? 0);
  return editorOffset(index, Math.min(Math.max(0, Number(pos) || 0), length));
}

export function storedText(state, from = 0, to = state.doc.length) {
  const index = state.field(suggestions, false);
  if (!index?.width || from === to) return exactText(state, from, to);
  let start = from, text = "";
  for (const range of headings(index, from, to)) {
    if (range.from >= to || range.to <= from) continue;
    text += exactText(state, start, Math.max(start, range.from));
    start = Math.min(to, range.to);
  }
  return text + exactText(state, start, to);
}

export function storedChanges(before, after, edits) {
  // Only a marker that becomes authored (or is restored by undo) needs a
  // synthetic insertion/deletion. All other markers only shift offsets.
  const { removed, added } = changedHeadings(before.field(suggestions, false), after.field(suggestions, false));
  const old = removed.length ? ChangeSet.of(removed, before.doc.length) : null;
  const next = added.length ? ChangeSet.of(added, after.doc.length) : null;
  let delta = old ? old.invert(before.doc).compose(edits) : edits;
  if (next) delta = delta.compose(next);
  const result = [];
  function offset(pos) {
    const at = old ? old.invertedDesc.mapPos(pos, 1) : pos;
    return sourcePosition(before, at) + fileOffset(before, at) - at;
  }
  delta.iterChangedRanges((a, b, c, d) => {
    const from = offset(a), to = offset(b);
    const insert = storedText(after, next ? next.invertedDesc.mapPos(c, 1) : c, next ? next.invertedDesc.mapPos(d, 1) : d);
    if (from !== to || insert) result.push({ from, to, insert });
  });
  return result;
}

const hidden = Decoration.replace({});
const rawMarkers = StateField.define({
  create(state) {
    return Decoration.set([...headings(state.field(suggestions, false))].map(({ from, to }) => hidden.range(from, to)));
  },
  update(value, tr) {
    const old = tr.startState.field(suggestions, false), next = tr.state.field(suggestions, false);
    if (old === next) return value;
    const { removed, added } = changedHeadings(old, next);
    if (removed.length) {
      const retired = new Set(removed.map(range => range.from));
      value = value.update({
        filterFrom: removed[0].from, filterTo: removed.at(-1).to, filter: from => !retired.has(from),
      });
    }
    const mapped = value.map(tr.changes);
    return added.length ? mapped.update({ add: added.map(({ from, to }) => hidden.range(from, to)) }) : mapped;
  },
  provide: field => [EditorView.decorations.from(field), EditorView.atomicRanges.of(view => view.state.field(field))],
});

const headingInk = Decoration.mark({ class: "oneview-syntax-heading" });

function visibleHeadingInk(view) {
  const { state } = view, doc = state.doc, ranges = [];
  const tree = state.facet(language) ? syntaxTree(state) : null;
  let previousLine = 0;
  for (const { from, to } of view.visibleRanges) {
    const lastLine = doc.lineAt(to).number;
    for (let n = Math.max(previousLine + 1, doc.lineAt(from).number); n <= lastLine; n++) {
      const line = doc.line(n);
      if (line.length > maxHeadingLength) continue;
      const level = inferredLevel(doc, line);
      if (level && (!tree || isHeadingContext(tree, line.from, level))) {
        ranges.push(headingInk.range(line.from, line.to));
      }
    }
    previousLine = lastLine;
  }
  return Decoration.set(ranges);
}

const literalHeadings = ViewPlugin.fromClass(class {
  constructor(view) { this.decorations = visibleHeadingInk(view); }
  update({ view, docChanged, viewportChanged, startState, state }) {
    if (docChanged || viewportChanged || syntaxTree(startState) !== syntaxTree(state)) {
      this.decorations = visibleHeadingInk(view);
    }
  }
}, { decorations: plugin => plugin.decorations });

export const literalProse = [rawMarkers, literalHeadings];

// A join may move an untouched suggestion into the middle of a paragraph.
// Literal-source edits also consume only the real file text. Remove surviving
// pieces of those prefixes in the same undoable transaction as the edit.
const removeHiddenFragments = EditorState.transactionFilter.of(tr => {
  if (!tr.docChanged) return tr;
  const literal = !!tr.startState.field(rawMarkers, false);
  const deletions = [];
  const doc = tr.startState.doc, touched = new Map();
  tr.changes.iterChangedRanges((a, b) => {
    for (const marker of headings(tr.startState.field(suggestions), doc.lineAt(a).from, doc.lineAt(b).to)) {
      touched.set(marker.id, marker);
    }
  });
  for (const range of touched.values()) {
    const start = tr.changes.mapPos(range.from, 1);
    const joined = !editsHeading(tr, range) && tr.newDoc.lineAt(start).from !== start;
    if (!joined && (!literal || keepsSuggestion(tr, range))) continue;
    tr.changes.iterGaps((old, next, length) => {
      const from = Math.max(old, range.from), to = Math.min(old + length, range.to);
      if (from < to) deletions.push({ from: next + from - old, to: next + to - old });
    });
  }
  return deletions.length ? [tr, { changes: deletions, sequential: true }] : tr;
});
