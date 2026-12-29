import { displayMathBlocks, latexDisplayMath, markdownDisplayMath } from "./TextDocumentMathIndex.js";
import { previewMarkers, hasDiagramFence } from "./TextDocumentPreviewIndex.js";
import { syntaxTree } from "@codemirror/language";
import { StateField } from "@codemirror/state";
import { activeSourceBlocks, showsSource, sourceInteraction } from "./TextDocumentSourceBlocks.js";
import { Decoration, EditorView, ViewPlugin } from "@codemirror/view";
import { highlightEditingBlocks } from "./TextDocumentHighlighting.js";
import {
  compactReferenceLabel,
  referenceRanges,
} from "./MarkdownReferencePresentation.js";
import {
  linkLabelRange,
  markdownReferenceAtPosition,
} from "./MarkdownReferenceResolver.js";
import {
  ImageWidget,
  MermaidWidget,
  ReferenceWidget,
  TaskWidget,
} from "./TextDocumentPreviewWidgets.js";
import {
  decorateLatexHeadingLine,
  makeBlockMathDecoration,
  makeInlineMathDecoration,
  overlapsActiveSource,
  scanInlineMathInLine,
} from "./TextDocumentMath.js";

export function livePreviewExtension(editor, vocabulary, standalone = false, isLatex = false) {
  const math = isLatex ? latexDisplayMath : markdownDisplayMath;
  const blockDecorations = StateField.define({
    // The candidate owns its diagrams only after the editor installs its state.
    create: () => Decoration.none,
    update(value, transaction) {
      if (transaction.docChanged && !editor.applyingNativeState) {
        remapDiagramBlocks(editor, transaction.changes);
      }
      if (isLatex && transaction.docChanged && !transaction.reconfigured && !editor.diagramBlocks.length &&
          !transaction.effects.some(effect => effect.is(editor.refreshPreviewEffect))) {
        const previous = transaction.startState.field(math), next = transaction.state.field(math);
        const editing = transaction.state.field(activeSourceBlocks, false) || [];
        if (previous.generation === next.generation && value.size === previous.blocks.size &&
            !editing.some(({ from, to }) => !displayMathBlocks(next, from, to).next().done)) {
          return value.map(transaction.changes);
        }
      }
      if (
        transaction.docChanged || transaction.reconfigured
        || (!standalone && transaction.startState.field(math, false) !== transaction.state.field(math))
        || transaction.effects.some((effect) => effect.is(editor.refreshPreviewEffect))
        || transaction.startState.field(activeSourceBlocks, false) !== transaction.state.field(activeSourceBlocks, false)
        || (standalone && (transaction.startState.readOnly !== transaction.state.readOnly ||
          transaction.startState.field(sourceInteraction).focused !== transaction.state.field(sourceInteraction).focused))
      ) {
        return buildBlockDecorations(transaction.state, editor, vocabulary, standalone, isLatex);
      }
      return value;
    },
    provide: (field) => EditorView.decorations.from(field),
  });
  if (standalone) return blockDecorations;
  const inlineDecorations = ViewPlugin.fromClass(class {
    constructor(view) {
      this.decorations = buildDecorations(view, editor, vocabulary, isLatex);
    }

    update(update) {
      if (
        update.docChanged
        || update.startState.field(activeSourceBlocks, false) !== update.state.field(activeSourceBlocks, false)
        || syntaxTree(update.startState) !== syntaxTree(update.state)
        || update.viewportChanged
        || update.geometryChanged
        || update.transactions.some((transaction) => transaction.effects.some(
          (effect) => effect.is(editor.refreshPreviewEffect)
        ))
      ) {
        this.decorations = buildDecorations(update.view, editor, vocabulary, isLatex);
      }
    }
  }, { decorations: (plugin) => plugin.decorations });
  return [previewMarkers, math, blockDecorations, inlineDecorations];
}

export function mermaidBlocks(state, profile) {
  if (profile.kind === "mermaid") {
    return [{ index: 0, from: 0, to: state.doc.length, source: state.doc.toString() }];
  }
  if (profile.kind !== "markdown" || !hasDiagramFence(state)) return [];

  const blocks = [];
  syntaxTree(state).iterate({
    enter(node) {
      if (node.name !== "FencedCode") return;
      const fence = node.node;
      const info = fence.getChild("CodeInfo");
      if (!info || !/^mermaid(?:\s|$)/iu.test(state.sliceDoc(info.from, info.to).trim())) return false;
      const source = fence.getChildren("CodeText").map(line => state.doc.sliceString(line.from, line.to)).join("");
      blocks.push({ index: blocks.length, from: node.from, to: node.to, source });
      return false;
    },
  });
  return blocks;
}

function buildDecorations(view, editor, vocabulary, isLatex = false) {
  const state = view.state;
  const sourceBlocks = state.field(activeSourceBlocks, false) || [];
  const decorations = [];
  const math = state.field(isLatex ? latexDisplayMath : markdownDisplayMath);
  const visible = mergedVisibleRanges(view);
  const tree = syntaxTree(state);
  const diagramByRange = new Map(editor.diagramBlocks.map((block) => [`${block.from}:${block.to}`, block]));

  for (const viewport of visible) {
    const displayMath = [...displayMathBlocks(math, viewport.from, viewport.to)];
    const covered = [...displayMath], codeCovered = [...displayMath];
    if (!isLatex) {
      tree.iterate({
        from: viewport.from,
        to: viewport.to,
        enter(node) {
          if (["FencedCode", "InlineCode", "CodeBlock", "LinkReference", "WikiLink", "Image", "Link", "Autolink"].includes(node.name)) {
            codeCovered.push({ from: node.from, to: node.to });
            return false;
          }
        },
      });
    }
    const inlineMathItems = [];
    for (let number = state.doc.lineAt(viewport.from).number; number <= state.doc.lineAt(viewport.to).number; number += 1) {
      const line = state.doc.line(number);
      if (showsSource(sourceBlocks, line.from, line.to)) continue;
      for (const item of scanInlineMathInLine(line.text, line.from, codeCovered, isLatex)) {
        inlineMathItems.push(item);
        covered.push({ from: item.from, to: item.to });
      }
    }
    const mathProtected = [...displayMath, ...inlineMathItems];

    if (!isLatex) {
      highlightEditingBlocks(tree, sourceBlocks, viewport, decorations);
      tree.iterate({
      from: viewport.from,
      to: viewport.to,
      enter(node) {
        const level = headingLevel(node.name);
        if (!node.type.isTop && showsSource(sourceBlocks, node.from, node.to)) {
          if (node.name === "FencedCode" || node.name === "CodeBlock") decorateCodeLines(state, node, viewport, decorations);
          if (level) decorations.push(headingLine(level).range(state.doc.lineAt(node.from).from));
          return false;
        }
        if (!node.type.isTop && !node.type.is("Block") && mathProtected.some((range) => overlaps(range, node))) {
          return false;
        }
        const line = state.doc.lineAt(node.from);
        const diagram = diagramByRange.get(`${node.from}:${node.to}`);
        if (diagram) {
          covered.push({ from: node.from, to: node.to });
          return false;
        }
        if (["FencedCode", "InlineCode", "CodeBlock", "LinkReference"].includes(node.name)) {
          covered.push({ from: node.from, to: node.to });
        }
        if (node.name === "WikiLink") {
          const source = state.sliceDoc(node.from, node.to);
          const [value, alias] = source.slice(2, -2).split("|");
          const from = alias === undefined ? node.from + 2 : node.from + 3 + value.length;
          const to = node.to - 2;
          if (from < to) {
            decorations.push(Decoration.mark({ class: "oneview-reference", attributes: {
              role: "link", tabindex: "0",
              "data-oneview-reference-kind": "wiki", "data-oneview-reference-value": value,
              "data-oneview-source-from": String(node.from), title: value,
            }}).range(from, to));
            decorations.push(Decoration.replace({}).range(node.from, from));
            decorations.push(Decoration.replace({}).range(to, node.to));
          }
          covered.push({ from: node.from, to: node.to });
          return false;
        }
        if (node.name === "TaskMarker") {
          const checked = state.sliceDoc(node.from, node.to).toLowerCase() === "[x]";
          decorations.push(Decoration.replace({ widget: new TaskWidget(checked, node.from, node.to, editor, vocabulary) }).range(node.from, node.to));
          return false;
        }
        if (node.name === "Image") {
          decorations.push(Decoration.replace({
            widget: new ImageWidget(
              state.sliceDoc(node.from, node.to),
              node.from,
              editor,
              vocabulary
            ),
          }).range(node.from, node.to));
          covered.push({ from: node.from, to: node.to });
          return false;
        }
        if (level) {
          decorations.push(headingLine(level).range(line.from));
        } else if (node.name === "Blockquote" && !showsSource(sourceBlocks, line.from, line.to)) {
          decorations.push(Decoration.line({ class: "oneview-blockquote" }).range(line.from));
        } else if (node.name === "ListItem" && !showsSource(sourceBlocks, line.from, line.to)) {
          decorations.push(Decoration.line({ class: "oneview-list-line" }).range(line.from));
        } else if (node.name === "FencedCode" || node.name === "CodeBlock") {
          decorateCodeLines(state, node, viewport, decorations);
        }

        if (node.name === "ListMark") {
          decorations.push(Decoration.mark({ class: "oneview-list-marker" }).range(node.from, node.to));
        }
        if (node.name === "StrongEmphasis") {
          decorations.push(Decoration.mark({ class: "oneview-strong" }).range(node.from, node.to));
        } else if (node.name === "Emphasis") {
          decorations.push(Decoration.mark({ class: "oneview-emphasis" }).range(node.from, node.to));
        } else if (node.name === "InlineCode") {
          decorations.push(Decoration.mark({ class: "oneview-inline-code" }).range(node.from, node.to));
        } else if (node.name === "Strikethrough") {
          decorations.push(Decoration.mark({ class: "oneview-strikethrough" }).range(node.from, node.to));
        }

        if (node.name === "Link" || node.name === "Autolink") {
          decorateLink(node.node, state, editor, decorations, covered);
          return false;
        }
        if (isMarkdownMarker(node.name) && node.from < node.to) {
          decorations.push(Decoration.replace({}).range(node.from, markdownMarkerEnd(state, node.node)));
        }
      },
    });
    }

    for (const mathItem of inlineMathItems) {
      decorations.push(makeInlineMathDecoration(mathItem, editor));
    }

    for (let number = state.doc.lineAt(viewport.from).number; number <= state.doc.lineAt(viewport.to).number; number += 1) {
      const line = state.doc.line(number);
      if (showsSource(sourceBlocks, line.from, line.to)) {
        decorations.push(Decoration.line({ class: "oneview-source-block" }).range(line.from));
        continue;
      }
      if (isLatex) {
        decorateLatexHeadingLine(line, sourceBlocks, decorations, covered);
      }
      for (const reference of referenceRanges(line.text)) {
        const from = line.from + reference.from;
        const to = line.from + reference.to;
        if (covered.some((range) => overlaps(range, { from, to }))) continue;
        const action = reference.kind === "url"
          ? { kind: "url", value: normalizedURL(reference.source) }
          : { kind: "path", value: reference.source };
        decorations.push(Decoration.replace({
          widget: new ReferenceWidget(reference.label, action, reference.source, from, editor),
        }).range(from, to));
        covered.push({ from, to });
      }
    }
  }
  return Decoration.set(decorations, true);
}

function buildBlockDecorations(state, editor, vocabulary, standalone, isLatex = false) {
  if (standalone) {
    const diagram = editor.diagramBlocks[0];
    if (!diagram || (!state.readOnly && state.field(sourceInteraction).focused) || diagram.from === diagram.to) {
      return Decoration.none;
    }
    const prepared = editor.diagramResults.get(`${diagram.from}:${diagram.to}`);
    return Decoration.set([
      Decoration.replace({
        block: true,
        widget: new MermaidWidget(diagram, prepared, editor, vocabulary),
      }).range(diagram.from, diagram.to),
    ], true);
  }
  const sourceBlocks = state.field(activeSourceBlocks, false) || [];
  const decorations = [];
  if (editor.diagramBlocks.length) {
    const tree = syntaxTree(state);
    for (const block of editor.diagramBlocks) {
      if (showsSource(sourceBlocks, block.from, block.to)) continue;
      let node = tree.resolve(block.from, 1);
      while (node && node.name !== "FencedCode") node = node.parent;
      if (node?.from !== block.from || node.to !== block.to) continue;
      const key = `${block.from}:${block.to}`;
      decorations.push(Decoration.replace({
        block: true,
        widget: new MermaidWidget(block, editor.diagramResults.get(key), editor, vocabulary),
      }).range(block.from, block.to));
    }
  }
  for (const mathBlock of displayMathBlocks(state.field(isLatex ? latexDisplayMath : markdownDisplayMath))) {
    if (overlapsActiveSource(sourceBlocks, mathBlock.from, mathBlock.to)) continue;
    decorations.push(makeBlockMathDecoration(mathBlock, editor));
  }
  return decorations.length ? Decoration.set(decorations, true) : Decoration.none;
}

function decorateLink(node, state, editor, decorations, covered) {
  const action = markdownReferenceAtPosition(state, Math.min(node.from + 1, node.to), undefined)?.action;
  if (!action) return;
  const label = linkLabelRange(state, node);
  const source = state.sliceDoc(node.from, node.to);
  if (!label) {
    const authored = source.replace(/^<|>$/gu, "");
    decorations.push(Decoration.replace({
      widget: new ReferenceWidget(
        compactReferenceLabel(authored) || authored,
        action,
        authored,
        node.from,
        editor
      ),
    }).range(node.from, node.to));
    covered.push({ from: node.from, to: node.to });
    return;
  }
  const authoredLabel = state.sliceDoc(label.from, label.to);
  const compact = compactReferenceLabel(authoredLabel);
  if (node.from < label.from) decorations.push(Decoration.replace({}).range(node.from, label.from));
  if (compact && compact !== authoredLabel) {
    decorations.push(Decoration.replace({
      widget: new ReferenceWidget(compact, action, source, node.from, editor),
    }).range(label.from, label.to));
  } else {
    decorations.push(Decoration.mark({
      class: "oneview-reference",
      attributes: {
        role: "link", tabindex: "0",
        "data-oneview-reference-kind": action.kind,
        "data-oneview-reference-value": action.value,
        "data-oneview-source-from": String(node.from),
        title: action.value,
      },
    }).range(label.from, label.to));
  }
  if (label.to < node.to) decorations.push(Decoration.replace({}).range(label.to, node.to));
  covered.push({ from: node.from, to: node.to });
}

function decorateCodeLines(state, node, viewport, decorations) {
  const first = state.doc.lineAt(Math.max(node.from, viewport.from)).number;
  const last = state.doc.lineAt(Math.min(node.to, viewport.to)).number;
  for (let number = first; number <= last; number++) {
    decorations.push(Decoration.line({ class: "oneview-code-line" }).range(state.doc.line(number).from));
  }
}

function mergedVisibleRanges(view) {
  return view.visibleRanges.map((range) => ({
    from: view.state.doc.lineAt(range.from).from,
    to: view.state.doc.lineAt(range.to).to,
  }));
}

function remapDiagramBlocks(editor, changes) {
  if (editor.diagramBlocks.length === 0) return;
  const nextResults = new Map();
  editor.diagramBlocks = editor.diagramBlocks.map((block) => {
    const from = changes.mapPos(block.from, 1);
    const to = Math.max(from, changes.mapPos(block.to, -1));
    const previous = editor.diagramResults.get(`${block.from}:${block.to}`);
    if (previous) nextResults.set(`${from}:${to}`, previous);
    return { ...block, from, to };
  });
  editor.diagramResults = nextResults;
}

function headingLine(level) {
  return Decoration.line({ class: `oneview-heading oneview-heading-${level}` });
}

function headingLevel(name) {
  const match = name.match(/^(?:ATX|Setext)Heading([1-6])$/u);
  return match ? Number(match[1]) : 0;
}

export function markdownMarkerEnd(state, node) {
  if (node.name === "HeaderMark" && node.from === node.parent.from && node.parent.name.startsWith("ATXHeading")) {
    const line = state.doc.lineAt(node.to);
    const separator = line.text.slice(node.to - line.from).match(/^[ \t]+/u);
    return node.to + (separator?.[0].length ?? 0);
  }
  return node.to;
}

function isMarkdownMarker(name) {
  return [
    "HeaderMark", "EmphasisMark", "CodeMark", "QuoteMark",
    "LinkMark", "URL", "LabelMark", "StrikethroughMark",
  ].includes(name);
}

function overlaps(first, second) {
  return first.from < second.to && second.from < first.to;
}

function normalizedURL(source) {
  try {
    return new URL(source.startsWith("www.") ? `https://${source}` : source).href;
  } catch {
    return source;
  }
}
