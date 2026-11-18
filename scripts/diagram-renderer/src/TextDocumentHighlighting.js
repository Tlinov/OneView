import { HighlightStyle, syntaxHighlighting } from "@codemirror/language";
import { Decoration, EditorView } from "@codemirror/view";
import { highlightTree, styleTags, tagHighlighter, tags } from "@lezer/highlight";

// Fenced code uses the named language's colors; unlabelled examples use plain ink.
// The Markdown parser otherwise assigns the inline-code tag to entire fences.
export const markdownSourceStyles = { props: [styleTags({ CodeText: tags.content })] };

const tokens = HighlightStyle.define([
  { tag: [tags.keyword, tags.modifier], color: "#ff9ed0" },
  { tag: [tags.string, tags.character, tags.regexp], color: "#a6dba0" },
  { tag: [tags.number, tags.atom, tags.bool, tags.null, tags.escape], color: "#efbc86" },
  { tag: [tags.typeName, tags.className, tags.tagName], color: "#8dd2ff" },
  { tag: [tags.propertyName, tags.attributeName, tags.labelName], color: "#c8bff7" },
  { tag: [tags.function(tags.variableName), tags.function(tags.propertyName)], color: "#f1d395" },
  { tag: tags.comment, color: "#acb8c5" },
  { tag: tags.meta, class: "oneview-syntax-mark" },
  { tag: tags.operator, color: "#a7d8de" },
  { tag: tags.separator, color: "#a6b4c6" },
  { tag: tags.invalid, color: "#ffa69d" },
]);

const markupTokens = tagHighlighter([
  { tag: tags.heading, class: "oneview-syntax-heading" },
  { tag: [tags.processingInstruction, tags.contentSeparator], class: "oneview-syntax-mark" },
  { tag: [tags.link, tags.url], class: "oneview-syntax-link" },
  { tag: tags.monospace, class: "oneview-syntax-code" },
  { tag: tags.strong, class: "oneview-syntax-strong" },
  { tag: tags.emphasis, class: "oneview-syntax-emphasis" },
  { tag: tags.strikethrough, class: "oneview-syntax-strike" },
]);

// Reading layout owns the typography of rendered Markdown. Color its literal
// editing blocks with the same roles as the full source editor.
const markup = EditorView.baseTheme({
  ".oneview-syntax-heading": { color: "#8dd2ff" },
  ".oneview-syntax-strong": { color: "#f1d395" },
  ".oneview-syntax-emphasis": { color: "#dfb4e0" },
  ".oneview-syntax-code": { color: "#e9c09b" },
  ".oneview-syntax-link": { color: "#8cdbdb" },
  ".oneview-syntax-strike": { textDecoration: "line-through" },
  ".oneview-syntax-mark": { color: "#b1a9be" },
});

export const documentHighlighting = [syntaxHighlighting(tokens), markup];
export const sourceMarkup = syntaxHighlighting(markupTokens);

export function highlightEditingBlocks(tree, blocks, viewport, decorations) {
  for (const block of blocks) {
    const from = Math.max(block.from, viewport.from), to = Math.min(block.to, viewport.to);
    if (from >= to) continue;
    highlightTree(tree, markupTokens, (start, end, style) => {
      decorations.push(Decoration.mark({ class: style }).range(start, end));
    }, from, to);
  }
}
