import { StateField } from "@codemirror/state";
import { previewMarkers } from "./TextDocumentPreviewIndex.js";
import { syntaxTree } from "@codemirror/language";
import { Decoration, WidgetType } from "@codemirror/view";

const QUICK_MATH_PATTERN = /\$|\\[([\]]|\\begin\{(?:equation|align|gather|multline|displaymath)\*?\}/u;
const LATEX_HEADING_PATTERN = /^\s*\\(title|section\*?|subsection\*?|subsubsection\*?)\{([^{}\n]*)\}\s*$/u;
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
const MAX_CACHE_ENTRIES = 512;

let temmlEngine = null;
let temmlLoading = null;
const mathHTMLCache = new Map();

export function hasMathSyntax(source) {
  return typeof source === "string" && QUICK_MATH_PATTERN.test(source);
}

export function isMathEngineLoaded() {
  return temmlEngine !== null;
}

export async function ensureMathEngine(source) {
  if (!hasMathSyntax(source)) return false;
  if (temmlEngine) return true;
  if (!temmlLoading) {
    temmlLoading = import("temml").then((loaded) => {
      temmlEngine = loaded.default ?? loaded;
      return temmlEngine;
    });
  }
  await temmlLoading;
  return Boolean(temmlEngine);
}

export function renderMathToHTML(tex, displayMode) {
  if (!temmlEngine) return null;
  const trimmed = tex.trim();
  if (!trimmed) return null;
  const key = `${displayMode ? "D:" : "I:"}${trimmed}`;
  const cached = mathHTMLCache.get(key);
  if (cached !== undefined) {
    mathHTMLCache.delete(key);
    mathHTMLCache.set(key, cached);
    return cached;
  }
  const html = temmlEngine.renderToString(trimmed, {
    displayMode,
    throwOnError: false,
    trust: false,
    annotate: false,
  });
  if (mathHTMLCache.size >= MAX_CACHE_ENTRIES) {
    const oldest = mathHTMLCache.keys().next().value;
    if (oldest !== undefined) mathHTMLCache.delete(oldest);
  }
  mathHTMLCache.set(key, html);
  return html;
}

export function overlapsActiveSource(sourceBlocks, from, to) {
  for (const block of sourceBlocks) {
    if (block.from <= to && block.to >= from) return true;
  }
  return false;
}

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

function unescapedCommentIndex(lineText) {
  for (let i = 0; i < lineText.length; i += 1) {
    if (lineText[i] === "\\") {
      i += 1;
      continue;
    }
    if (lineText[i] === "%") return i;
  }
  return -1;
}

function intersectsAny(ranges, from, to) {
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

function scanDisplayMathBlocks(state, isLatex) {
  const lines = state.field(previewMarkers).math;
  if (!lines.size) return [];
  const delimiters = [], environments = [];
  for (let it = lines.iter(); it.value; it.next()) {
    const text = state.doc.sliceString(it.from, it.to);
    for (let i = 0; i < text.length - 1; i++) {
      const from = it.from + i;
      if (text[i] === "\\") {
        const next = text[++i];
        if (next === "[" || next === "]") {
          delimiters.push({ from, to: from + 2, kind: "bracket", opens: next === "[", closes: next === "]" });
        }
      } else if (text[i] === "$" && text[i + 1] === "$") {
        delimiters.push({ from, to: from + 2, kind: "dollar", opens: text[i + 2] !== "$", closes: true });
      }
    }
    for (const match of text.matchAll(/\\(begin|end)\{(equation\*?|align\*?|gather\*?|multline\*?|displaymath)\}/gu)) {
      const from = it.from + match.index;
      environments.push({ from, to: from + match[0].length, kind: match[2], opens: match[1] === "begin", closes: match[1] === "end" });
    }
  }

  const blocks = [];
  function accept({ from, to: innerFrom }, { from: innerTo, to }, includeEnvironment) {
    const firstLine = state.doc.lineAt(from);
    const lastLine = state.doc.lineAt(to);
    if (firstLine.number === lastLine.number &&
        (state.sliceDoc(firstLine.from, from).trim() || state.sliceDoc(to, lastLine.to).trim())) return;
    if (includeEnvironment && blocks.some(block => block.from < to && from < block.to)) return;
    if (intersectsAny(excludedCodeRanges(state, from, to, isLatex), from, to)) return;
    const tex = includeEnvironment ? state.doc.sliceString(from, to) : state.doc.sliceString(innerFrom, innerTo);
    if (tex.trim()) blocks.push({ from, to, tex });
  }
  pairDelimiters(delimiters, (open, close) => accept(open, close, false));
  pairDelimiters(environments, (open, close) => accept(open, close, true));
  return blocks.sort((a, b) => a.from - b.from);
}

function displayMathField(isLatex) {
  return StateField.define({
    create: state => scanDisplayMathBlocks(state, isLatex),
    update(previous, tr) {
      return tr.docChanged || (!isLatex && syntaxTree(tr.startState) !== syntaxTree(tr.state))
        ? scanDisplayMathBlocks(tr.state, isLatex) : previous;
    },
  });
}

export const markdownDisplayMath = displayMathField(false);
export const latexDisplayMath = displayMathField(true);

export function scanInlineMathInLine(lineText, lineFrom, coveredRanges, isLatex = false) {
  if (!lineText.includes("$") && !lineText.includes("\\(") && !lineText.includes("\\[")) {
    return [];
  }
  const limit = isLatex ? unescapedCommentIndex(lineText) : -1;
  const end = limit >= 0 ? limit : lineText.length;
  const results = [];

  for (let i = 0; i < end - 1; i += 1) {
    const absPos = lineFrom + i;
    if (intersectsAny(coveredRanges, absPos, absPos + 1)) continue;

    if (lineText[i] === "\\") {
      const next = lineText[i + 1];
      if (next === "(" || next === "[") {
        const closingChar = next === "(" ? ")" : "]";
        const close = findInlineEscapedClose(lineText, i + 2, end, closingChar);
        if (close > i + 2 && !intersectsAny(coveredRanges, lineFrom + i, lineFrom + close + 2)) {
          results.push({
            from: lineFrom + i,
            to: lineFrom + close + 2,
            tex: lineText.slice(i + 2, close),
            displayMode: next === "[",
          });
          i = close + 1;
          continue;
        }
      }
      i += 1;
      continue;
    }

    if (lineText[i] === "$" && lineText[i + 1] === "$" && lineText[i + 2] !== "$") {
      const close = findSameLineDoubleDollar(lineText, i + 2, end);
      if (close > i + 2 && !intersectsAny(coveredRanges, lineFrom + i, lineFrom + close + 2)) {
        results.push({
          from: lineFrom + i,
          to: lineFrom + close + 2,
          tex: lineText.slice(i + 2, close),
          displayMode: true,
        });
        i = close + 1;
        continue;
      }
    }

    if (lineText[i] === "$" && isValidInlineDollarOpen(lineText, i, end)) {
      const close = findSameLineSingleDollar(lineText, i + 1, end);
      if (close > i + 1 && !intersectsAny(coveredRanges, lineFrom + i, lineFrom + close + 1)) {
        results.push({
          from: lineFrom + i,
          to: lineFrom + close + 1,
          tex: lineText.slice(i + 1, close),
          displayMode: false,
        });
        i = close;
      }
    }
  }
  return results;
}

function findInlineEscapedClose(text, start, end, closingChar) {
  for (let i = start; i < end - 1; i += 1) {
    if (text[i] === "\\") {
      if (text[i + 1] === closingChar) return i;
      i += 1;
    }
  }
  return -1;
}

function findSameLineDoubleDollar(text, start, end) {
  for (let i = start; i < end - 1; i += 1) {
    if (text[i] === "\\") {
      i += 1;
      continue;
    }
    if (text[i] === "$" && text[i + 1] === "$") return i;
  }
  return -1;
}

function isValidInlineDollarOpen(text, index, end) {
  if (index + 1 >= end) return false;
  const prev = index > 0 ? text[index - 1] : "";
  const next = text[index + 1];
  if (prev === "$" || next === "$" || next === " " || next === "\t") return false;
  if (prev && /[\p{L}\p{N}]/u.test(prev)) return false;
  return true;
}

function findSameLineSingleDollar(text, start, end) {
  for (let i = start; i < end; i += 1) {
    if (text[i] === "\\") {
      i += 1;
      continue;
    }
    if (text[i] !== "$") continue;
    const prev = text[i - 1];
    const next = i + 1 < end ? text[i + 1] : "";
    if (prev === " " || prev === "\t" || next === "$") return -1;
    if (next && /\d/u.test(next)) return -1;
    return i;
  }
  return -1;
}

export function decorateLatexHeadingLine(line, sourceBlocks, decorations, covered) {
  if (overlapsActiveSource(sourceBlocks, line.from, line.to)) return false;
  const match = line.text.match(LATEX_HEADING_PATTERN);
  if (!match) return false;
  const kind = match[1];
  const level = kind === "title"
    ? 1
    : (kind.startsWith("section") ? 2 : (kind.startsWith("subsubsection") ? 4 : 3));
  const openBrace = line.text.indexOf("{");
  const closeBrace = line.text.lastIndexOf("}");
  if (openBrace < 0 || closeBrace <= openBrace) return false;
  decorations.push(Decoration.line({ class: `oneview-heading oneview-heading-${level}` }).range(line.from));
  decorations.push(Decoration.replace({}).range(line.from, line.from + openBrace + 1));
  decorations.push(Decoration.replace({}).range(line.from + closeBrace, line.to));
  covered.push({ from: line.from, to: line.from + openBrace + 1 });
  covered.push({ from: line.from + closeBrace, to: line.to });
  return true;
}

class MathWidget extends WidgetType {
  constructor(tex, from, displayMode, blockMode, editor) {
    super();
    this.tex = tex;
    this.from = from;
    this.displayMode = displayMode;
    this.blockMode = blockMode;
    this.editor = editor;
    this.html = renderMathToHTML(tex, displayMode);
  }

  eq(other) {
    return other.tex === this.tex
      && other.from === this.from
      && other.displayMode === this.displayMode
      && other.blockMode === this.blockMode
      && other.html === this.html;
  }

  toDOM() {
    const host = document.createElement(this.blockMode ? "div" : "span");
    host.className = this.blockMode
      ? "oneview-math-block"
      : (this.displayMode ? "oneview-math-inline is-display" : "oneview-math-inline");
    host.dataset.oneviewMathSource = this.tex;
    host.dataset.oneviewSourceFrom = String(this.from);
    if (this.html) {
      host.innerHTML = this.html;
    } else {
      host.textContent = this.tex;
      if (!temmlEngine) {
        ensureMathEngine("$").then((loaded) => {
          if (loaded) this.editor?.refreshPreview?.();
        });
      }
    }
    host.tabIndex = 0;
    host.addEventListener("click", (event) => {
      if (!this.editor?.isEditable) return;
      event.preventDefault();
      event.stopPropagation();
      this.editor.revealSource(this.from);
    });
    host.addEventListener("keydown", (event) => {
      if ((event.key !== "Enter" && event.key !== " ") || !this.editor?.isEditable) return;
      event.preventDefault();
      this.editor.revealSource(this.from);
    });
    return host;
  }

  ignoreEvent() {
    return false;
  }
}

export function makeBlockMathDecoration(block, editor) {
  return Decoration.replace({
    block: true,
    widget: new MathWidget(block.tex, block.from, true, true, editor),
  }).range(block.from, block.to);
}

export function makeInlineMathDecoration(item, editor) {
  return Decoration.replace({
    widget: new MathWidget(item.tex, item.from, item.displayMode, false, editor),
  }).range(item.from, item.to);
}
