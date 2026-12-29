import { RangeSet, RangeValue, StateField } from "@codemirror/state";
import { previewMarkers } from "./TextDocumentPreviewIndex.js";
import { syntaxTree } from "@codemirror/language";

const IGNORED_MARKDOWN_NODES = new Set([
  "FencedCode",
  "CodeBlock",
  "InlineCode",
  "HTMLBlock",
  "HTMLTag",
  "Link",
  "Autolink",
  "URL",
]);

function excludedCodeRanges(state, from, to, isLatex) {
  const ranges = [];
  if (isLatex) {
    const startLine = state.doc.lineAt(from).number;
    const endLine = state.doc.lineAt(to).number;
    for (let number = startLine; number <= endLine; number += 1) {
      const line = state.doc.line(number);
      const commentStart = unescapedCommentIndex(line.text);
      if (commentStart >= 0) {
        ranges.push({ from: line.from + commentStart, to: line.to });
      }
    }
    return ranges;
  }
  syntaxTree(state).iterate({
    from,
    to,
    enter(node) {
      if (IGNORED_MARKDOWN_NODES.has(node.name)) {
        ranges.push({ from: node.from, to: node.to });
        return false;
      }
    },
  });
  return ranges;
}

export function unescapedCommentIndex(lineText) {
  for (let i = 0; i < lineText.length; i += 1) {
    if (lineText[i] === "\\") {
      i += 1;
      continue;
    }
    if (lineText[i] === "%") return i;
  }
  return -1;
}

export function intersectsAny(ranges, from, to) {
  for (const range of ranges) {
    if (range.from < to && from < range.to) return true;
  }
  return false;
}

// Pair delimiters from the indexed lines. Looking backwards records the next
// possible close even when an unmatched opener precedes a different formula.
function pairDelimiters(tokens, accept) {
  const next = new Map();
  for (let i = tokens.length - 1; i >= 0; i--) {
    const token = tokens[i];
    if (token.opens) token.end = next.get(token.kind);
    if (token.closes) next.set(token.kind, token);
  }
  let consumed = 0;
  for (const token of tokens) {
    if (!token.end || token.from < consumed) continue;
    consumed = token.end.to;
    accept(token, token.end);
  }
}

// Raw pairs include candidates rejected due to code, comments or whitespace.
// An edit between their delimiters may cause a previously hidden pair to appear.
class MathRange extends RangeValue {
  constructor(environment, tex) { super(); this.environment = environment; this.tex = tex; }
  get startSide() { return 1; }
  get endSide() { return -1; }
}

function tokensIn(lines, doc, start = 0, end = doc.length) {
  const tokens = [];
  for (let it = lines.iter(start); it.value && it.from <= end; it.next()) {
    const text = doc.sliceString(it.from, it.to);
    for (let i = 0; i < text.length - 1; i++) {
      const from = it.from + i;
      if (text[i] === "\\") {
        const next = text[++i];
        if (next === "[" || next === "]") {
          tokens.push({ from, to: from + 2, kind: "bracket", opens: next === "[", closes: next === "]" });
        }
      } else if (text[i] === "$" && text[i + 1] === "$") {
        tokens.push({ from, to: from + 2, kind: "dollar", opens: text[i + 2] !== "$", closes: true });
      }
    }
    for (const match of text.matchAll(/\\(begin|end)\{(equation\*?|align\*?|gather\*?|multline\*?|displaymath)\}/gu)) {
      const from = it.from + match.index;
      tokens.push({ from, to: from + match[0].length, kind: match[2], environment: true,
        opens: match[1] === "begin", closes: match[1] === "end" });
    }
  }
  return tokens;
}

function readFormula(state, isLatex, from, to, environment) {
  const firstLine = state.doc.lineAt(from);
  const lastLine = state.doc.lineAt(to);
  if (firstLine.number === lastLine.number &&
      (state.sliceDoc(firstLine.from, from).trim() || state.sliceDoc(to, lastLine.to).trim())) return null;
  if (intersectsAny(excludedCodeRanges(state, from, to, isLatex), from, to)) return null;
  const tex = environment ? state.doc.sliceString(from, to) : state.doc.sliceString(from + 2, to - 2);
  return tex.trim() ? new MathRange(environment, tex).range(from, to) : null;
}

function scanDisplayMathBlocks(state, isLatex) {
  const tokens = tokensIn(state.field(previewMarkers).math, state.doc);
  const pairs = [], blocks = [];
  let first = 0, delimiterCount = 0;
  function accept({ from, environment }, { to }) {
    pairs.push(new MathRange(environment).range(from, to));
    if (environment) {
      while (first < delimiterCount && blocks[first].to <= from) first++;
      if (first < delimiterCount && blocks[first].from < to) return;
    }
    const block = readFormula(state, isLatex, from, to, environment);
    if (block) blocks.push(block);
  }
  pairDelimiters(tokens.filter(token => !token.environment), accept);
  delimiterCount = blocks.length;
  pairDelimiters(tokens.filter(token => token.environment), accept);
  return { pairs: RangeSet.of(pairs, true), blocks: RangeSet.of(blocks, true), generation: {} };
}

export function* displayMathBlocks(index, from = 0, to = Infinity) {
  for (let it = index.blocks.iter(from); it.value && it.from <= to; it.next()) {
    yield { from: it.from, to: it.to, tex: it.value.tex };
  }
}

// When tokens retain their identity and order, a change cannot affect distant
// pairs. A new/deleted delimiter or changed Markdown code fence may re-pair the
// rest of the document. Rebuild the index in those cases.
function updateLatex(previous, tr) {
  const before = tr.startState.field(previewMarkers).math, after = tr.state.field(previewMarkers).math;
  let rebuild = false;
  const affected = new Map();
  tr.changes.iterChangedRanges((a, b, c, d) => {
    if (rebuild) return;
    const from = tr.startState.doc.lineAt(a).from, to = tr.startState.doc.lineAt(b).to;
    const old = tokensIn(before, tr.startState.doc, from, to);
    const next = tokensIn(after, tr.newDoc, tr.newDoc.lineAt(c).from, tr.newDoc.lineAt(d).to);
    if (old.length !== next.length || old.some((token, i) => {
      const other = next[i];
      return token.kind !== other.kind || token.opens !== other.opens || token.closes !== other.closes ||
        tr.changes.mapPos(token.from, 1) !== other.from || tr.changes.mapPos(token.to, -1) !== other.to;
    })) {
      rebuild = true;
      return;
    }
    previous.pairs.between(from, to, (start, end, pair) => { affected.set(start, { end, pair }); });
  });
  if (rebuild) return scanDisplayMathBlocks(tr.state, true);
  const pairs = previous.pairs.map(tr.changes);
  let blocks = previous.blocks.map(tr.changes);
  if (!affected.size) return { pairs, blocks, generation: previous.generation };
  for (const [a, { end, pair }] of affected) {
    const from = tr.changes.mapPos(a, 1), to = tr.changes.mapPos(end, -1);
    // Nested environments depend on the acceptance of the outer pair.
    pairs.between(from, to, (start, end) => {
      if (start < to && end > from && (start !== from || end !== to)) rebuild = true;
    });
    if (rebuild) return scanDisplayMathBlocks(tr.state, true);
    const block = readFormula(tr.state, true, from, to, pair.environment);
    blocks = blocks.update({
      filterFrom: from, filterTo: to, filter: (start, end) => start !== from || end !== to,
      add: block ? [block] : [],
    });
  }
  return { pairs, blocks, generation: {} };
}

function displayMathField(isLatex) {
  return StateField.define({
    create: state => scanDisplayMathBlocks(state, isLatex),
    update(previous, tr) {
      if (isLatex) return tr.docChanged ? updateLatex(previous, tr) : previous;
      return tr.docChanged || syntaxTree(tr.startState) !== syntaxTree(tr.state)
        ? scanDisplayMathBlocks(tr.state, false) : previous;
    },
  });
}

export const markdownDisplayMath = displayMathField(false);
export const latexDisplayMath = displayMathField(true);
