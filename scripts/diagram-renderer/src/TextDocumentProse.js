import { invertedEffects } from "@codemirror/commands";
import { ChangeSet, EditorState, StateEffect, StateField } from "@codemirror/state";
import { Decoration, EditorView, ViewPlugin } from "@codemirror/view";
import { DocInput, language, syntaxTree } from "@codemirror/language";
import { GFM, parser } from "@lezer/markdown";
import { exactText, fileOffset } from "./TextDocumentLineEndings.js";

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

function projection(ranges, length) {
  return { ranges, omit: ChangeSet.of(ranges, length) };
}

const suggestions = StateField.define({
  create: state => projection([], state.doc.length),
  update(previous, tr) {
    const installed = tr.effects.find(effect => effect.is(installSuggestions));
    if (installed) return projection(installed.value, tr.newDoc.length);
    if (!tr.docChanged && !tr.effects.some(effect => effect.is(suggest) || effect.is(makeAuthored))) return previous;
    const history = tr.isUserEvent("undo") || tr.isUserEvent("redo");
    const ranges = previous.ranges.filter(range => history || keepsSuggestion(tr, range)).map(range => ({
      ...range, from: tr.changes.mapPos(range.from, 1), to: tr.changes.mapPos(range.to, -1),
    })).filter(range => range.from < range.to);
    for (const effect of tr.effects) {
      if (!effect.is(suggest) && !effect.is(makeAuthored)) continue;
      const id = effect.is(suggest) ? effect.value.id : effect.value;
      const index = ranges.findIndex(range => range.id === id);
      if (index >= 0) ranges.splice(index, 1);
      if (effect.is(suggest)) ranges.push(effect.value);
    }
    ranges.sort((a, b) => a.from - b.from);
    return projection(ranges, tr.newDoc.length);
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
  const previous = tr.startState.field(suggestions).ranges, next = tr.state.field(suggestions).ranges;
  const before = new Set(previous.map(range => range.id)), after = new Set(next.map(range => range.id));
  return [
    ...previous.filter(range => !after.has(range.id)).map(range => suggest.of(range)),
    ...next.filter(range => !before.has(range.id)).map(range => makeAuthored.of(range.id)),
  ];
});

function inferredMarkers(doc) {
  const insertions = [];
  let tree;
  for (let number = 1; number <= doc.lines; number++) {
    const line = doc.line(number), level = inferredLevel(doc, line);
    if (!level) continue;
    tree ??= proseParser.parse(new DocInput(doc));
    if (isHeadingContext(tree, line.from, level)) {
      insertions.push({ from: line.from, insert: "#".repeat(level) + " " });
    }
  }
  if (!insertions.length) return null;
  const changes = ChangeSet.of(insertions, doc.length), ranges = [];
  changes.iterChangedRanges((_a, _b, from, to) => ranges.push({ from, to, id: from }));
  return { changes, ranges };
}

export function proseDocument(doc) {
  const markers = inferredMarkers(doc);
  if (!markers) return {};
  return { changes: markers.changes, extensions: [suggestions.init(state => projection(markers.ranges, state.doc.length)),
    rememberSuggestions, removeHiddenFragments] };
}

function omitted(state) { return state.field(suggestions, false)?.omit; }

export function prepareProseView(state) {
  if (state.field(suggestions, false)) return {};
  const markers = inferredMarkers(state.doc);
  if (!markers) return {};
  // Newly installed fields are initialized against the old document. Record
  // each inferred range in the coordinates after the insertion.
  return { changes: markers.changes, effects: [
    StateEffect.appendConfig.of([suggestions, rememberSuggestions, removeHiddenFragments]),
    installSuggestions.of(markers.ranges),
  ] };
}

export function literalDocument(state) {
  const omit = omitted(state);
  return omit && !omit.empty ? omit.apply(state.doc) : state.doc;
}

export function sourcePosition(state, pos) {
  return omitted(state)?.mapPos(pos) ?? pos;
}

export function editorPosition(state, pos) {
  const omit = omitted(state);
  const clamped = Math.min(Math.max(0, Number(pos) || 0), omit?.newLength ?? state.doc.length);
  return omit ? omit.invertedDesc.mapPos(clamped, 1) : clamped;
}

export function storedText(state, from = 0, to = state.doc.length) {
  const ranges = state.field(suggestions, false)?.ranges;
  if (!ranges?.length) return exactText(state, from, to);
  let start = from, text = "";
  for (const range of ranges) {
    if (range.from >= to) break;
    if (range.to <= from) continue;
    text += exactText(state, start, Math.max(start, range.from));
    start = Math.min(to, range.to);
  }
  return text + exactText(state, start, to);
}

export function storedChanges(before, after, edits) {
  const old = omitted(before), next = omitted(after);
  let delta = old && !old.empty ? old.invert(before.doc).compose(edits) : edits;
  if (next && !next.empty) delta = delta.compose(next);
  const result = [];
  function offset(pos) {
    const at = editorPosition(before, pos);
    return pos + fileOffset(before, at) - at;
  }
  delta.iterChangedRanges((from, to, nextFrom, nextTo) => {
    const insert = storedText(after, editorPosition(after, nextFrom), editorPosition(after, nextTo));
    if (from !== to || insert) result.push({ from: offset(from), to: offset(to), insert });
  });
  return result;
}

const hidden = Decoration.replace({});
function hiddenMarkers(state) {
  return Decoration.set((state.field(suggestions, false)?.ranges ?? []).map(({ from, to }) => hidden.range(from, to)));
}
const rawMarkers = StateField.define({
  create: hiddenMarkers,
  update(value, tr) {
    return tr.state.field(suggestions, false) === tr.startState.field(suggestions, false)
      ? value : hiddenMarkers(tr.state);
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
  for (const range of tr.startState.field(suggestions).ranges) {
    const line = tr.startState.doc.lineAt(range.from);
    if (!tr.changes.touchesRange(line.from, line.to)) continue;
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
