import { syntaxTree } from "@codemirror/language";
import { StateField } from "@codemirror/state";
import { Decoration, EditorView, ViewPlugin } from "@codemirror/view";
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

export function livePreviewExtension(editor, vocabulary) {
  const blockDecorations = StateField.define({
    create(state) {
      return buildBlockDecorations(state, editor, vocabulary);
    },
    update(value, transaction) {
      if (transaction.docChanged && !editor.applyingNativeState) {
        remapDiagramBlocks(editor, transaction.changes);
      }
      if (
        transaction.docChanged
        || transaction.effects.some((effect) => effect.is(editor.refreshPreviewEffect))
        || (!transaction.startState.selection.eq(transaction.state.selection)
          && selectionAffectsBlockDecorations(value, transaction, editor))
      ) {
        return buildBlockDecorations(transaction.state, editor, vocabulary);
      }
      return value;
    },
    provide: (field) => EditorView.decorations.from(field),
  });
  const inlineDecorations = ViewPlugin.fromClass(class {
    constructor(view) {
      this.decorations = buildDecorations(view, editor, vocabulary);
    }

    update(update) {
      if (
        update.docChanged
        || update.selectionSet
        || update.viewportChanged
        || update.geometryChanged
        || update.transactions.some((transaction) => transaction.effects.some(
          (effect) => effect.is(editor.refreshPreviewEffect)
        ))
      ) {
        this.decorations = buildDecorations(update.view, editor, vocabulary);
      }
    }
  }, { decorations: (plugin) => plugin.decorations });
  return [blockDecorations, inlineDecorations];
}

export function mermaidBlocks(state, profile) {
  if (profile.kind === "mermaid") {
    return [{ index: 0, from: 0, to: state.doc.length, source: state.doc.toString() }];
  }
  if (profile.kind !== "markdown") return [];

  const blocks = [];
  syntaxTree(state).iterate({
    enter(node) {
      if (node.name !== "FencedCode") return;
      const authored = state.sliceDoc(node.from, node.to);
      const lines = authored.split(/\r\n?|\n/u);
      const opening = lines[0]?.match(/^\s*(`{3,}|~{3,})\s*([^\s`]*)/u);
      if (opening?.[2]?.toLocaleLowerCase() !== "mermaid") return;
      const source = lines.slice(1, lines.length > 1 ? -1 : undefined).join("\n");
      blocks.push({ index: blocks.length, from: node.from, to: node.to, source });
    },
  });
  return blocks;
}

function buildDecorations(view, editor, vocabulary) {
  if (!editor.isMarkdown && editor.profile.kind !== "mermaid") return Decoration.none;
  const state = view.state;
  const carets = view.hasFocus && !editor.selectingWithPointer
    ? state.selection.ranges.filter(range => range.empty).map(range => range.head) : [];
  const touches = node => carets.some(pos => pos >= node.from && pos <= node.to);
  const decorations = [];
  const covered = [];
  const visible = mergedVisibleRanges(view);
  const diagramByRange = new Map(editor.diagramBlocks.map((block) => [`${block.from}:${block.to}`, block]));

  for (const viewport of visible) {
    syntaxTree(state).iterate({
      from: viewport.from,
      to: viewport.to,
      enter(node) {
        const line = state.doc.lineAt(node.from);
        const active = touches(node);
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
            if (!active) {
              decorations.push(Decoration.replace({}).range(node.from, from));
              decorations.push(Decoration.replace({}).range(to, node.to));
            }
          }
          covered.push({ from: node.from, to: node.to });
          return false;
        }
        if (node.name === "TaskMarker" && !active) {
          const checked = state.sliceDoc(node.from, node.to).toLowerCase() === "[x]";
          decorations.push(Decoration.replace({ widget: new TaskWidget(checked, node.from, node.to, editor, vocabulary) }).range(node.from, node.to));
          return false;
        }
        if (node.name === "Image" && !active) {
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
        if (headingLevel(node.name)) {
          decorations.push(Decoration.line({ class: `oneview-heading oneview-heading-${headingLevel(node.name)}` }).range(line.from));
        } else if (node.name === "Blockquote") {
          decorations.push(Decoration.line({ class: "oneview-blockquote" }).range(line.from));
        } else if (node.name === "ListItem") {
          decorations.push(Decoration.line({ class: "oneview-list-line" }).range(line.from));
        } else if (node.name === "FencedCode") {
          for (let number = line.number; number <= state.doc.lineAt(node.to).number; number += 1) {
            decorations.push(Decoration.line({ class: "oneview-code-line" }).range(state.doc.line(number).from));
          }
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
          if (active) decorateActiveLink(node.node, state, decorations);
          else decorateLink(node.node, state, editor, decorations, covered);
          return false;
        }
        if (isMarkdownMarker(node.name) && !touches(node.node.parent || node) && node.from < node.to) {
          decorations.push(Decoration.replace({}).range(node.from, node.to));
        }
      },
    });

    for (let number = state.doc.lineAt(viewport.from).number; number <= state.doc.lineAt(viewport.to).number; number += 1) {
      const line = state.doc.line(number);
      for (const reference of referenceRanges(line.text)) {
        const from = line.from + reference.from;
        const to = line.from + reference.to;
        if (touches({ from, to }) || covered.some((range) => overlaps(range, { from, to }))) continue;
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

function buildBlockDecorations(state, editor, vocabulary) {
  if (!editor.isMarkdown && editor.profile.kind !== "mermaid") {
    return Decoration.none;
  }
  if (editor.profile.kind === "mermaid") {
    const diagram = editor.diagramBlocks[0];
    if (!diagram || editor.standaloneMermaidSourceRevealed || diagram.from === diagram.to) {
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
  if (!editor.diagramBlocks.length) return Decoration.none;
  const decorations = [];
  const diagramByRange = new Map(editor.diagramBlocks.map((block) => [`${block.from}:${block.to}`, block]));
  syntaxTree(state).iterate({
    enter(node) {
      const key = `${node.from}:${node.to}`;
      const diagram = diagramByRange.get(key);
      const selectionRevealsSource = !editor.selectingWithPointer && editor.view?.hasFocus
        && rangeTouchesSelection(state, node.from, node.to);
      if (diagram && !selectionRevealsSource) {
        decorations.push(Decoration.replace({
          block: true,
          widget: new MermaidWidget(
            diagram,
            editor.diagramResults.get(key),
            editor,
            vocabulary
          ),
        }).range(node.from, node.to));
        return false;
      }

    },
  });
  return Decoration.set(decorations, true);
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

function decorateActiveLink(node, state, decorations) {
  const resolved = markdownReferenceAtPosition(state, Math.min(node.from + 1, node.to), undefined);
  if (!resolved?.action) return;
  const label = linkLabelRange(state, node);
  const range = label || { from: node.from, to: node.to };
  decorations.push(Decoration.mark({
    class: "oneview-reference",
    attributes: {
      role: "link", tabindex: "0",
      "data-oneview-reference-kind": resolved.action.kind,
      "data-oneview-reference-value": resolved.action.value,
      "data-oneview-source-from": String(node.from),
      title: resolved.action.value,
    },
  }).range(range.from, range.to));
}

function mergedVisibleRanges(view) {
  return view.visibleRanges.map((range) => ({
    from: view.state.doc.lineAt(range.from).from,
    to: view.state.doc.lineAt(range.to).to,
  }));
}

function rangeTouchesSelection(state, from, to) {
  return state.selection.ranges.some((range) => range.empty && range.head <= to && range.head >= from);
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

function selectionAffectsBlockDecorations(decorations, transaction, editor) {
  if (!editor.isMarkdown) return false;
  return stateSelectionTouchesBlock(transaction.startState, decorations, editor)
    || stateSelectionTouchesBlock(transaction.state, decorations, editor);
}

function stateSelectionTouchesBlock(state, decorations, editor) {
  const tree = syntaxTree(state);
  for (const range of state.selection.ranges) {
    if (!range.empty) continue;
    let touchesDecoration = false;
    decorations.between(range.from, range.to, () => {
      touchesDecoration = true;
      return false;
    });
    if (touchesDecoration) return true;
    if (editor.diagramBlocks.some((block) => range.from <= block.to && range.to >= block.from)) {
      return true;
    }
    for (const side of [-1, 1]) {
      let node = tree.resolveInner(range.head, side);
      while (node) {
        if (node.name === "FencedCode") return true;
        node = node.parent;
      }
    }
  }
  return false;
}


function headingLevel(name) {
  const match = name.match(/^(?:ATX|Setext)Heading([1-6])$/u);
  return match ? Number(match[1]) : 0;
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
