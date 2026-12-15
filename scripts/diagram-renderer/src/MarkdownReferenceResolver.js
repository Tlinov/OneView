import { syntaxTree } from "@codemirror/language";
import { referencePresentation, referenceRanges } from "./MarkdownReferencePresentation.js";

const definitionsByState = new WeakMap();

export function markdownReferenceAtPosition(state, position) {
  const link = markdownLinkNodeAt(state, position);
  if (link) {
    const action = markdownLinkAction(state, link);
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

  const line = state.doc.lineAt(position);
  const reference = referenceRanges(line.text).find(
    (candidate) => line.from + candidate.from <= position && position <= line.from + candidate.to
  );
  return reference
    ? {
        from: line.from + reference.from,
        to: line.from + reference.to,
        action: { kind: reference.kind, value: reference.source },
      }
    : null;
}

function markdownReferenceAction(source) {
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

function markdownLinkAction(state, link) {
  const directDestination = directChild(link, "URL");
  if (directDestination) {
    return destinationAction(state.sliceDoc(directDestination.from, directDestination.to));
  }
  if (link.name === "Autolink") return null;

  const label = referenceLabel(state, link);
  if (!label) return null;
  return referenceDefinitions(state).get(label) ?? null;
}

function referenceDefinitions(state) {
  let definitions = definitionsByState.get(state);
  if (definitions) return definitions;
  definitions = new Map();
  syntaxTree(state).iterate({
    enter(node) {
      if (node.name !== "LinkReference") return;
      const definitionLabel = directChild(node.node, "LinkLabel");
      const destination = directChild(node.node, "URL");
      if (!definitionLabel || !destination) return;
      const label = normalizeLabel(state.sliceDoc(definitionLabel.from, definitionLabel.to));
      if (definitions.has(label)) return;
      const action = destinationAction(state.sliceDoc(destination.from, destination.to));
      if (action) definitions.set(label, action);
    },
  });
  definitionsByState.set(state, definitions);
  return definitions;
}

function destinationAction(source) {
  const value = source.trim().replace(/^<(.*)>$/su, '$1');
  if (!value) return null;
  if (value.startsWith("#")) return { kind: "heading", value: value.slice(1) };
  const action = markdownReferenceAction(value);
  if (action?.kind === "url") return action;
  try {
    return { kind: "url", value: new URL(value).href };
  } catch {
    return { kind: "document", value };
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
