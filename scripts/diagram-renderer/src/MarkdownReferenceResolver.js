import { syntaxTree } from "@codemirror/language";
import { EditorState } from "@codemirror/state";
import { GFM } from "@lezer/markdown";
import { markdown } from "@codemirror/lang-markdown";
import { referencePresentation, referenceRanges } from "./MarkdownReferencePresentation.js";

export function markdownReferenceDefinitions(source) {
  if (!source) return new Map();
  const state = EditorState.create({
    doc: source,
    extensions: [markdown({ extensions: [GFM] })],
  });
  const definitions = new Map();
  syntaxTree(state).iterate({
    enter(node) {
      if (node.name !== "LinkReference") return;
      const label = directChild(node.node, "LinkLabel");
      const destination = directChild(node.node, "URL");
      if (!label || !destination) return;
      const action = destinationAction(state.sliceDoc(destination.from, destination.to));
      if (action) definitions.set(normalizeLabel(state.sliceDoc(label.from, label.to)), action);
    },
  });
  return definitions;
}

export function activeMarkdownLinkRange(state) {
  const selection = state.selection.main;
  if (!selection.empty) return null;
  const node = markdownLinkNodeAt(state, selection.head);
  return node ? { from: node.from, to: node.to } : null;
}

export function markdownReferenceAtPosition(state, position, definitions) {
  const link = markdownLinkNodeAt(state, position);
  if (link) {
    const action = markdownLinkAction(state, link, definitions);
    if (action) return { from: link.from, to: link.to, action };
  }

  let node = syntaxTree(state).resolveInner(position, -1);
  while (node) {
    if (node.name === "URL") {
      const action = markdownReferenceAction(state.sliceDoc(node.from, node.to));
      if (action) return { from: node.from, to: node.to, action };
    }
    node = node.parent;
  }

  const reference = referenceRanges(state.sliceDoc(0)).find(
    (candidate) => candidate.from <= position && position <= candidate.to
  );
  return reference
    ? {
        from: reference.from,
        to: reference.to,
        action: { kind: reference.kind, value: reference.source },
      }
    : null;
}

export function markdownReferenceAction(source) {
  const presentation = referencePresentation(source);
  if (!presentation) return null;
  if (presentation.kind === "path") return { kind: "path", value: source };
  const authored = source.startsWith("www.") ? `https://${source}` : source;
  try {
    return { kind: "url", value: new URL(authored).href };
  } catch {
    return { kind: "url", value: authored };
  }
}

function markdownLinkNodeAt(state, position) {
  const tree = syntaxTree(state);
  for (const side of [-1, 1]) {
    let node = tree.resolveInner(position, side);
    while (node) {
      if (node.name === "Link" || node.name === "Autolink") return node;
      node = node.parent;
    }
  }
  return null;
}

function markdownLinkAction(state, link, definitions) {
  const directDestination = directChild(link, "URL");
  if (directDestination) {
    return destinationAction(state.sliceDoc(directDestination.from, directDestination.to));
  }
  if (link.name === "Autolink") return null;

  const label = referenceLabel(state, link);
  if (!label) return null;
  return definitionAction(state, label) ?? definitions?.get(label) ?? null;
}

function definitionAction(state, label) {
  let action = null;
  syntaxTree(state).iterate({
    enter(node) {
      if (action || node.name !== "LinkReference") return;
      const definitionLabel = directChild(node.node, "LinkLabel");
      if (!definitionLabel) return;
      const authoredLabel = state.sliceDoc(definitionLabel.from, definitionLabel.to);
      if (normalizeLabel(authoredLabel) !== label) return;
      const destination = directChild(node.node, "URL");
      if (destination) {
        action = destinationAction(state.sliceDoc(destination.from, destination.to));
      }
    },
  });
  return action;
}

function destinationAction(source) {
  const value = source.trim();
  if (!value || value.startsWith("#")) return null;
  const action = markdownReferenceAction(value);
  if (action) return action;
  try {
    return { kind: "url", value: new URL(value).href };
  } catch {
    return { kind: "path", value };
  }
}

function referenceLabel(state, link) {
  const explicit = directChild(link, "LinkLabel");
  if (explicit) {
    const label = normalizeLabel(state.sliceDoc(explicit.from, explicit.to));
    if (label) return label;
  }
  const visible = linkLabelRange(state, link);
  return visible ? normalizeLabel(state.sliceDoc(visible.from, visible.to)) : null;
}

export function linkLabelRange(state, link) {
  let labelStart = null;
  for (let child = link.firstChild; child; child = child.nextSibling) {
    if (child.name !== "LinkMark") continue;
    const mark = state.sliceDoc(child.from, child.to);
    if (mark === "[" && labelStart === null) labelStart = child.to;
    else if (mark === "]" && labelStart !== null) return { from: labelStart, to: child.from };
  }
  return null;
}

function normalizeLabel(source) {
  return source
    .replace(/^\[|\]$/gu, "")
    .trim()
    .replace(/\s+/gu, " ")
    .toLocaleLowerCase();
}

function directChild(node, name) {
  for (let child = node.firstChild; child; child = child.nextSibling) {
    if (child.name === name) return child;
  }
  return null;
}
